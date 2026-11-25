import XCTest

@MainActor
final class DesktopTests: XCTestCase {
    func testHighPerformanceVideo() async throws {
        guard let port = ProcessInfo.processInfo.environment["AFAR_MEDIA_FIXTURE_PORT"] else {
            throw XCTSkip("Requires the synthetic HEVC server.")
        }
        let app = XCUIApplication()
        app.launch()
        app.checkBoxes["High Performance virtual display"].click()
        enterAddress("127.0.0.1:\(port)", in: app)
        let user = app.textFields["Mac username"]
        XCTAssertTrue(user.waitForExistence(timeout: 12))
        user.click()
        user.typeText("afar")
        let password = app.secureTextFields["Mac password"]
        password.click()
        password.typeText("fixture-only")
        app.buttons["Sign In"].click()
        let screen = app.images["Remote desktop"]
        XCTAssertTrue(screen.waitForExistence(timeout: 15), app.debugDescription)
        screen.click()
        try await waitForColor(0x22bb55, on: screen)
        let proof = XCTAttachment(screenshot: screen.screenshot())
        proof.name = "Mac High Performance desktop"
        proof.lifetime = .keepAlways
        add(proof)
    }

    func testCorrectPasswordAfterRejection() throws {
        guard let port = ProcessInfo.processInfo.environment["AFAR_MEDIA_FIXTURE_PORT"] else {
            throw XCTSkip("Requires the synthetic HEVC server.")
        }
        let app = XCUIApplication()
        app.launch()
        app.checkBoxes["High Performance virtual display"].click()
        enterAddress("127.0.0.1:\(port)", in: app)
        let user = app.textFields["Mac username"]
        XCTAssertTrue(user.waitForExistence(timeout: 12))
        user.click()
        user.typeText("afar")
        let password = app.secureTextFields["Mac password"]
        password.click()
        password.typeText("wrong-fixture-password")
        app.buttons["Sign In"].click()
        XCTAssertTrue(app.staticTexts["Sign-in failed"].waitForExistence(timeout: 12))
        XCTAssertEqual(user.value as? String, "afar")
        XCTAssertFalse(app.textFields["Desktop address"].exists)
        password.click()
        password.typeText("fixture-only")
        app.buttons["Sign In"].click()
        XCTAssertTrue(app.images["Remote desktop"].waitForExistence(timeout: 15))
    }

    func testInvalidAddress() {
        let app = XCUIApplication()
        app.launch()
        enterAddress("vnc://user@host", in: app)
        XCTAssertTrue(app.staticTexts["Enter credentials in Afar’s login fields."].exists)
    }

    // Loopback fixtures bypass tunnel binding. Exercise the sandboxed app
    // against a selected tailnet peer up to the credential prompt.
    func testTailnetPeerConfirmation() throws {
        let env = ProcessInfo.processInfo.environment
        guard let address = env["AFAR_WATCH_HOST"], let peer = env["AFAR_WATCH_PEER"] else {
            throw XCTSkip("Requires a selected tailnet Mac and its expected peer address.")
        }
        let app = XCUIApplication()
        app.launch()
        enterAddress(address, in: app)
        XCTAssertTrue(app.staticTexts["Confirm Mac"].waitForExistence(timeout: 35))
        XCTAssertTrue(app.staticTexts[peer].exists)
        app.buttons["Cancel"].click()
    }

    // Uses the same disposable password-only X11 terminal as the iOS suite.
    func testControlLocalDesktop() async throws {
        let fixture = try localDesktop()
        let app = XCUIApplication()
        app.launch()
        enterAddress(fixture.address, in: app)
        XCTAssertTrue(app.staticTexts["Confirm VNC desktop"].waitForExistence(timeout: 10))
        app.buttons["Cancel"].click()
        app.buttons["Connect"].click()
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
        XCTAssertTrue(app.textFields["Desktop address"].waitForExistence(timeout: 5))
    }

    func testViewOnlyWindow() throws {
        let fixture = try localDesktop()
        let app = XCUIApplication()
        app.launch()
        app.radioButtons["View only"].click()
        enterAddress(fixture.address, in: app)
        signIn(to: app, password: fixture.password)
        XCTAssertTrue(app.images["Remote desktop"].waitForExistence(timeout: 15))
        XCTAssertTrue(app.staticTexts["View only"].exists)
        app.typeKey("w", modifierFlags: .command)
        XCTAssertTrue(app.windows.firstMatch.waitForNonExistence(timeout: 5))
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
        let secret = app.secureTextFields["VNC password"]
        XCTAssertTrue(secret.waitForExistence(timeout: 10))
        XCTAssertFalse(app.textFields["Mac username"].exists)
        secret.click()
        secret.typeText(password)
        app.buttons["Sign In"].click()
    }

    private func enterAddress(_ address: String, in app: XCUIApplication) {
        let field = app.textFields["Desktop address"]
        field.click()
        field.typeKey("a", modifierFlags: .command)
        field.typeText(address)
        app.buttons["Connect"].click()
    }

    private func waitForColor(_ rgb: Int, on surface: XCUIElement) async throws {
        // The fixture fills the background with a distinct color at each step.
        // Sample inside the desktop, away from its center controls and letterboxing.
        let deadline = ContinuousClock.now + .seconds(8)
        repeat {
            if let bitmap = NSBitmapImageRep(data: surface.screenshot().pngRepresentation),
               let color = bitmap.colorAt(x: bitmap.pixelsWide / 3, y: bitmap.pixelsHigh / 3)?.usingColorSpace(.sRGB) {
                let channels = [color.redComponent, color.greenComponent, color.blueComponent]
                let expected = [rgb >> 16, (rgb >> 8) & 255, rgb & 255]
                if zip(channels, expected).allSatisfy({ abs(Int($0.0 * 255) - $0.1) < 25 }) { return }
            }
            try await Task.sleep(for: .milliseconds(200))
        } while ContinuousClock.now < deadline
        add(XCTAttachment(screenshot: surface.screenshot()))
        throw NSError(domain: "Desktop did not reach fixture color " + String(rgb, radix: 16), code: 1)
    }
}
