import XCTest

@MainActor
final class DesktopTests: XCTestCase {
    override func setUp() {
        super.setUp()
        continueAfterFailure = false
    }

    private func fixtureApp() -> XCUIApplication {
        let app = XCUIApplication()
        app.launchEnvironment["AFAR_TEST_LIBRARY"] = UUID().uuidString
        return app
    }

    // XCTest crops element screenshots against the primary display on macOS.
    private func positionForPixelChecks(_ app: XCUIApplication) {
        let window = app.windows.firstMatch
        let primary = CGDisplayBounds(CGMainDisplayID())
        guard !primary.contains(window.frame) else { return }
        let title = window.coordinate(withNormalizedOffset: CGVector(dx: 0.45, dy: 0))
            .withOffset(CGVector(dx: 0, dy: 17))
        let target = title.withOffset(CGVector(dx: primary.midX - title.screenPoint.x,
                                               dy: primary.minY + 100 - title.screenPoint.y))
        title.click(forDuration: 0.3, thenDragTo: target)
        XCTAssertTrue(primary.contains(window.frame), "Expected the fixture window on the primary display")
    }

    private func openLink(_ address: String, in app: XCUIApplication) async throws {
        let running = NSRunningApplication.runningApplications(withBundleIdentifier: "com.ethanmick.afar.mac").first(where: \.isActive)
        let bundle = try XCTUnwrap(running?.bundleURL)
        let url = try XCTUnwrap(URL(string: "vnc://" + address))
        _ = try await NSWorkspace.shared.open([url], withApplicationAt: bundle, configuration: .init())
        XCTAssertTrue(app.buttons["review-connect"].waitForExistence(timeout: 10), app.debugDescription)
        app.buttons["review-connect"].click()
    }

    func testHighPerformanceVideo() async throws {
        guard let port = ProcessInfo.processInfo.environment["AFAR_MEDIA_FIXTURE_PORT"] else {
            throw XCTSkip("Requires the synthetic HEVC server.")
        }
        let app = fixtureApp()
        app.launch()
        positionForPixelChecks(app)
        try await openLink("127.0.0.1:\(port)", in: app)
        let user = app.textFields["Username"]
        XCTAssertTrue(user.waitForExistence(timeout: 12))
        user.click()
        user.typeText("afar")
        let password = app.secureTextFields["Password"]
        password.click()
        password.typeText("fixture-only")
        app.checkBoxes["Save password"].click()
        app.buttons["Sign In"].click()
        let screen = app.images["Remote desktop"]
        XCTAssertTrue(screen.waitForExistence(timeout: 18), app.debugDescription)
        // Resize the virtual display on the existing session, then exercise input.
        let window = app.windows.firstMatch
        let initialSize = try XCTUnwrap(screen.value as? String)
        screen.hover()
        try await assertFixtureCursor(true)
        let dimensions = initialSize.components(separatedBy: " × ").compactMap(Double.init)
        XCTAssertEqual(dimensions.count, 2)
        let scale = min(screen.frame.width / dimensions[0], screen.frame.height / dimensions[1])
        let cursor = try XCTUnwrap(NSCursor.currentSystem)
        XCTAssertEqual(cursor.image.size.width, 64 * scale, accuracy: 1)
        XCTAssertEqual(cursor.image.size.height, 64 * scale, accuracy: 1)
        XCTAssertEqual(cursor.hotSpot.x, 6 * scale, accuracy: 0.5)
        XCTAssertEqual(cursor.hotSpot.y, 10 * scale, accuracy: 0.5)
        let finder = XCUIApplication(bundleIdentifier: "com.apple.finder")
        finder.activate()
        XCTAssertTrue(app.wait(for: .runningBackground, timeout: 5))
        try await assertFixtureCursor(false)
        app.activate()
        try await assertFixtureCursor(true)
        let corner = window.coordinate(withNormalizedOffset: CGVector(dx: 1, dy: 1)).withOffset(CGVector(dx: -2, dy: -2))
        corner.click(forDuration: 0.3, thenDragTo: corner.withOffset(window.frame.width < 750 ? CGVector(dx: 140, dy: 110) : CGVector(dx: -140, dy: -110)))
        let resized = XCTNSPredicateExpectation(predicate: NSPredicate(format: "value != %@ AND value != nil", initialSize), object: screen)
        await fulfillment(of: [resized], timeout: 15)
        screen.click()
        // The HEVC color conversion and the display profile both affect the decoded green.
        try await waitForColor(0x22bb55, on: screen, tolerance: 40)
        screen.hover()
        try await assertFixtureCursor(true)
        app.buttons["Disconnect"].hover()
        try await assertFixtureCursor(false)
        let proof = XCTAttachment(screenshot: window.screenshot())
        proof.name = "Resized Mac desktop"
        proof.lifetime = .keepAlways
        add(proof)
        app.buttons["Disconnect"].click()
        app.terminate()
        app.launch()
        try await openLink("127.0.0.1:\(port)", in: app)
        XCTAssertTrue(screen.waitForExistence(timeout: 18), "Matching host key and saved password should open the desktop")
        app.buttons["Disconnect"].click()
        try forget(address: "127.0.0.1:\(port)", in: app)
    }

    private func assertFixtureCursor(_ expected: Bool, file: StaticString = #filePath, line: UInt = #line) async throws {
        let deadline = ContinuousClock.now + .seconds(5)
        repeat {
            if let data = NSCursor.currentSystem?.image.tiffRepresentation,
               let bitmap = NSBitmapImageRep(data: data),
               let center = bitmap.colorAt(x: bitmap.pixelsWide / 2, y: bitmap.pixelsHigh / 2)?.usingColorSpace(.sRGB) {
                let magenta = center.redComponent > 0.8 && center.greenComponent < 0.4 && center.blueComponent > 0.8
                if expected && magenta { return }
                if !expected && !magenta {
                    let visible = (0..<bitmap.pixelsHigh).contains { y in
                        (0..<bitmap.pixelsWide).contains { x in
                            (bitmap.colorAt(x: x, y: y)?.alphaComponent ?? 0) > 0
                        }
                    }
                    if visible { return }
                }
            }
            try await Task.sleep(for: .milliseconds(100))
        } while ContinuousClock.now < deadline
        XCTFail("Expected the system pointer to use the fixture cursor: \(expected)", file: file, line: line)
    }

    func testSavedComputerIdentityAndResume() async throws {
        guard let port = ProcessInfo.processInfo.environment["AFAR_SAVED_MEDIA_PORT"] else {
            throw XCTSkip("Requires a fresh saved-computers fixture.")
        }
        let address = "127.0.0.1:" + port
        let app = fixtureApp()
        app.launch()
        try await openLink(address, in: app)
        let username = app.textFields["Username"]
        XCTAssertTrue(username.waitForExistence(timeout: 10))
        username.click()
        username.typeText("afar")
        let password = app.secureTextFields["Password"]
        password.click()
        password.typeText("fixture-only")
        app.checkBoxes["Save password"].click()
        app.buttons["Sign In"].click()
        let desktop = app.images["Remote desktop"]
        XCTAssertTrue(desktop.waitForExistence(timeout: 15))
        // The peer counts connections, so an extra login here breaks the key rotation sequence.
        app.menuBars.menuBarItems["Afar"].click()
        app.menuItems["Hide Afar"].click()
        XCTAssertTrue(app.wait(for: .runningBackground, timeout: 8))
        app.activate()
        XCTAssertTrue(desktop.waitForExistence(timeout: 15))
        app.buttons["Disconnect"].click()

        let saved = app.buttons["Connect to 127.0.0.1"]
        saved.click()
        XCTAssertTrue(desktop.waitForExistence(timeout: 15))
        app.buttons["Disconnect"].click()
        try await openLink(address, in: app)
        XCTAssertTrue(app.staticTexts["Host key changed"].waitForExistence(timeout: 8))
        XCTAssertFalse(password.exists)
        app.buttons["Cancel Connection"].click()
        saved.click()
        XCTAssertTrue(desktop.waitForExistence(timeout: 15))
        app.buttons["Disconnect"].click()

        saved.click()
        app.buttons["Replace Trusted Key…"].click()
        app.buttons["Replace Key"].click()
        XCTAssertTrue(password.waitForExistence(timeout: 8))
        XCTAssertFalse(app.buttons["Sign In"].isEnabled)
        password.click()
        password.typeText("fixture-only")
        app.buttons["Sign In"].click()
        XCTAssertTrue(desktop.waitForExistence(timeout: 15))
        app.buttons["Disconnect"].click()

        saved.click()
        XCTAssertTrue(app.staticTexts["Identity unavailable"].waitForExistence(timeout: 8))
        XCTAssertFalse(password.exists)
        XCTAssertFalse(app.buttons["Replace Trusted Key…"].exists)
        app.buttons["Cancel Connection"].click()
        try forget(address: address, in: app)
    }

    func testCorrectPasswordAfterRejection() async throws {
        guard let port = ProcessInfo.processInfo.environment["AFAR_MEDIA_FIXTURE_PORT"] else {
            throw XCTSkip("Requires the synthetic HEVC server.")
        }
        let app = fixtureApp()
        app.launch()
        try await openLink("localhost:\(port)", in: app)
        let user = app.textFields["Username"]
        XCTAssertTrue(user.waitForExistence(timeout: 12))
        user.click()
        user.typeText("afar")
        let password = app.secureTextFields["Password"]
        password.click()
        password.typeText("wrong-fixture-password")
        app.buttons["Sign In"].click()
        XCTAssertTrue(app.staticTexts["Sign-in failed"].waitForExistence(timeout: 12))
        XCTAssertEqual(user.value as? String, "afar")
        XCTAssertTrue(app.buttons["error-details"].exists)
        password.click()
        password.typeText("fixture-only")
        app.buttons["Sign In"].click()
        XCTAssertTrue(app.images["Remote desktop"].waitForExistence(timeout: 18))
        app.buttons["Disconnect"].click()
        try forget(address: "localhost:\(port)", in: app)
    }

    func testComputerEditor() throws {
        let app = fixtureApp()
        let name = "Office " + UUID().uuidString.prefix(6)
        app.launch()
        XCTAssertTrue(app.buttons["Add Computer"].waitForExistence(timeout: 10))
        app.buttons["Add Computer"].click()
        let host = app.textFields["host"]
        host.click()
        host.typeText("vnc://user@host")
        XCTAssertTrue(app.staticTexts["Enter credentials in Afar’s login fields."].exists)
        XCTAssertFalse(app.buttons["Save"].isEnabled)
        host.typeKey("a", modifierFlags: .command)
        host.typeText(name.replacingOccurrences(of: " ", with: "-") + ".invalid")
        let field = app.textFields["Computer name"]
        field.click()
        field.typeText(name)
        XCTAssertTrue(app.buttons["Save"].isEnabled)
        app.buttons["Save"].click()
        XCTAssertTrue(app.buttons["Connect to " + name].waitForExistence(timeout: 5), app.debugDescription)
        app.terminate()
        app.launch()
        let animation = app.descendants(matching: .any)["launch-animation"].firstMatch
        XCTAssertTrue(animation.waitForExistence(timeout: 3))
        animation.click()
        app.buttons["Edit " + name].click()
        app.buttons["Forget Computer"].click()
        app.buttons["Forget"].click()
        XCTAssertFalse(app.buttons["Edit " + name].exists)
    }

    func testTailnetPeerConfirmation() async throws {
        let env = ProcessInfo.processInfo.environment
        guard let address = env["AFAR_WATCH_HOST"], let peer = env["AFAR_WATCH_PEER"] else {
            throw XCTSkip("Requires a selected tailnet Mac and its expected peer address.")
        }
        let app = fixtureApp()
        app.launch()
        try await openLink(address, in: app)
        XCTAssertTrue(app.textFields["Username"].waitForExistence(timeout: 35))
        XCTAssertTrue(app.staticTexts[peer].exists)
        app.buttons["Cancel"].click()
    }

    func testControlLocalDesktop() async throws {
        let fixture = try localDesktop()
        let app = fixtureApp()
        app.launchArguments += ["-viewOnly", "YES"]
        app.launch()
        positionForPixelChecks(app)
        try await openLink(fixture.address, in: app)
        signIn(to: app, password: fixture.password)
        let desktop = app.images["Remote desktop"]
        XCTAssertTrue(desktop.waitForExistence(timeout: 15))
        desktop.click()
        app.typeText("afar-input-check\n")
        try await waitForColor(0x773399, on: desktop)
        let center = desktop.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5))
        center.click()
        app.typeText("Afar 42!\n")
        try await waitForColor(0x2277bb, on: desktop)
        let end = desktop.coordinate(withNormalizedOffset: CGVector(dx: 0.65, dy: 0.55))
        center.click(forDuration: 0.3, thenDragTo: end)
        end.rightClick()
        desktop.scroll(byDeltaX: 0, deltaY: 90)
        try await waitForColor(0x22bb55, on: desktop)
        app.typeKey(.escape, modifierFlags: [])
        app.buttons["Disconnect"].click()
        try forget(address: fixture.address, in: app)
    }

    func testCloseConnectedWindow() async throws {
        let fixture = try localDesktop()
        let app = fixtureApp()
        app.launch()
        try await openLink(fixture.address, in: app)
        signIn(to: app, password: fixture.password)
        XCTAssertTrue(app.images["Remote desktop"].waitForExistence(timeout: 15))
        app.typeKey("w", modifierFlags: .command)
        XCTAssertTrue(app.windows.firstMatch.waitForNonExistence(timeout: 5))
        app.terminate()
        app.launch()
        try forget(address: fixture.address, in: app)
    }

    private func forget(address: String, in app: XCUIApplication) throws {
        // The port distinguishes disposable fixtures from other saved loopback computers.
        let edit = app.buttons["edit-" + address]
        XCTAssertTrue(edit.waitForExistence(timeout: 10))
        edit.click()
        let editor = app.sheets.scrollViews.firstMatch
        editor.scroll(byDeltaX: 0, deltaY: -240)
        app.buttons["Forget Computer"].click()
        app.buttons["Forget"].click()
    }

    private func localDesktop() throws -> (address: String, password: String) {
        let env = ProcessInfo.processInfo.environment
        guard let port = env["VNC_E2E_PORT"],
              let password = env["VNC_E2E_PASSWORD"] else {
            throw XCTSkip("Requires the local X11 desktop fixture.")
        }
        return ("127.0.0.1:\(port)", password)
    }

    private func signIn(to app: XCUIApplication, password: String) {
        let secret = app.secureTextFields["Password"]
        XCTAssertTrue(secret.waitForExistence(timeout: 10))
        XCTAssertFalse(app.textFields["Username"].exists)
        secret.click()
        secret.typeText(password)
        app.buttons["Sign In"].click()
    }

    private func waitForColor(_ rgb: Int, on surface: XCUIElement, tolerance: Int = 25) async throws {
        // The fixture fills the background with a distinct color at each step.
        // Sample inside the desktop, away from its center controls and letterboxing.
        let deadline = ContinuousClock.now + .seconds(8)
        repeat {
            if let bitmap = NSBitmapImageRep(data: surface.screenshot().pngRepresentation),
               let color = bitmap.colorAt(x: bitmap.pixelsWide / 3, y: bitmap.pixelsHigh / 3)?.usingColorSpace(.sRGB) {
                let channels = [color.redComponent, color.greenComponent, color.blueComponent]
                let expected = [rgb >> 16, (rgb >> 8) & 255, rgb & 255]
                if zip(channels, expected).allSatisfy({ abs(Int($0.0 * 255) - $0.1) < tolerance }) { return }
            }
            try await Task.sleep(for: .milliseconds(200))
        } while ContinuousClock.now < deadline
        add(XCTAttachment(screenshot: surface.screenshot()))
        throw NSError(domain: "Desktop did not reach fixture color " + String(rgb, radix: 16), code: 1)
    }
}
