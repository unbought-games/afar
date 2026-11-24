import XCTest

@MainActor
final class WatchDesktopTests: XCTestCase {
    func testHighPerformanceVideo() async throws {
        let env = ProcessInfo.processInfo.environment
        guard let port = env["AFAR_MEDIA_FIXTURE_PORT"] else { throw XCTSkip("Requires the synthetic HEVC server.") }
        let app = XCUIApplication()
        app.launch()
        app.terminate()
        XCUIDevice.shared.system.open(try XCTUnwrap(URL(string: "vnc://127.0.0.1:\(port)")))
        let button = app.buttons["review-high-performance"]
        XCTAssertTrue(button.waitForExistence(timeout: 12))
        button.tap()
        let user = app.textFields["Mac username"]
        XCTAssertTrue(user.waitForExistence(timeout: 12))
        try signIn(app, env: ["VNC_E2E_ARD_USERNAME": "afar", "VNC_E2E_ARD_PASSWORD": "fixture-only"])
        dismissFixturePasswordPrompt(in: app)
        let screen = app.descendants(matching: .any)["Remote desktop"]
        XCTAssertTrue(screen.waitForExistence(timeout: 15), app.debugDescription)
        screen.tap()
        try await waitForColor(0x22bb55, on: screen)
        let proof = XCTAttachment(screenshot: screen.screenshot())
        proof.name = "HEVC video decoded in Afar"
        proof.lifetime = .keepAlways
        add(proof)
    }

    func testHighPerformanceOnSelectedMac() throws {
        let env = ProcessInfo.processInfo.environment
        guard let host = env["AFAR_MEDIA_HOST"], let peer = env["AFAR_MEDIA_PEER"], let pin = env["AFAR_MEDIA_PIN"],
              let username = env["AFAR_MEDIA_USERNAME"] else { throw XCTSkip("Requires a selected Mac and its saved account.") }
        let app = XCUIApplication()
        app.launch()
        app.terminate()
        XCUIDevice.shared.system.open(try XCTUnwrap(URL(string: "vnc://\(host)")))
        let button = app.buttons["review-high-performance"]
        XCTAssertTrue(button.waitForExistence(timeout: 12))
        button.tap()
        guard app.staticTexts[peer + "\nSHA-256 " + pin].waitForExistence(timeout: 12) else {
            XCTFail("Expected the selected peer and host fingerprint")
            return
        }
        let user = app.textFields["Mac username"]
        if user.value as? String != username {
            user.tap()
            if let previous = user.value as? String, !previous.isEmpty, previous != user.placeholderValue {
                user.typeText(String(repeating: XCUIKeyboardKey.delete.rawValue, count: previous.count))
            }
            user.typeText(username)
        }
        let login = app.buttons["Sign In"]
        #if targetEnvironment(simulator)
        // A disposable simulator can receive this one login through its test
        // runner's private FIFO. Fetch it only after verifying the live host key.
        if !login.isEnabled, env["AFAR_MEDIA_USE_LOGIN_PIPE"] == "1" {
            let path = URL(fileURLWithPath: NSTemporaryDirectory()).appendingPathComponent("afar-test-login").path
            let fd = open(path, O_RDONLY | O_NOFOLLOW)
            guard fd >= 0 else { throw NSError(domain: "Missing test login pipe", code: 1) }
            let handle = FileHandle(fileDescriptor: fd, closeOnDealloc: true)
            defer { try? handle.close() }
            var info = stat()
            guard fstat(fd, &info) == 0, info.st_mode & S_IFMT == S_IFIFO,
                  info.st_uid == getuid(), info.st_mode & 0o077 == 0 else {
                throw NSError(domain: "Invalid test login pipe", code: 1)
            }
            var secret = try XCTUnwrap(try handle.read(upToCount: 4096))
            defer { secret.resetBytes(in: secret.indices) }
            if secret.last == 10 { secret.removeLast() }
            let field = app.secureTextFields["Mac password"]
            field.tap()
            field.typeText(try XCTUnwrap(String(data: secret, encoding: .utf8)))
        }
        #endif
        guard login.isEnabled else { throw XCTSkip("No saved Screen Sharing login for this account on this device.") }
        login.tap()
        let desktop = app.descendants(matching: .any)["Remote desktop"]
        guard desktop.waitForExistence(timeout: 40) else { return XCTFail("Expected a decoded frame from the selected Mac") }
        if env["AFAR_MEDIA_MOVE_POINTER"] == "1" {
            #if targetEnvironment(simulator)
            dismissFixturePasswordPrompt(in: app)
            #endif
            desktop.swipeRight()
            desktop.swipeLeft()
        }
    }

    func testRustMacLoginAndIncrementalScreen() async throws {
        let env = ProcessInfo.processInfo.environment
        guard let port = env["VNC_E2E_ARD_PORT"] else { throw XCTSkip("Requires the Mac login fixture.") }
        let app = XCUIApplication()
        app.launch() // Install the current build before asking the system to open its URL.
        app.terminate()
        let host = env["VNC_WATCH_HOST"] ?? "127.0.0.1"
        func openWatch() throws {
            XCUIDevice.shared.system.open(try XCTUnwrap(URL(string: "vnc://\(host):\(port)")))
            let watch = app.buttons["review-watch-desktop"]
            XCTAssertTrue(watch.waitForExistence(timeout: 10))
            watch.tap()
            XCTAssertTrue(app.staticTexts["Confirm Mac"].waitForExistence(timeout: 10))
            XCTAssertTrue(app.staticTexts["\(host):\(port)"].exists)
        }
        try openWatch()
        app.buttons["Cancel"].tap()
        try openWatch()
        try signIn(app, env: env)
        let surface = app.descendants(matching: .any)["watch-frame"]
        XCTAssertTrue(surface.waitForExistence(timeout: 15))
        // Sampling the actual presentation proves that the incremental subrectangle
        // landed at the right offset and preserved pixels from the initial frame.
        dismissFixturePasswordPrompt(in: app)
        let deadline = ContinuousClock.now + .seconds(10)
        var screenshot = surface.screenshot()
        while !showsIncrementalUpdate(screenshot.image), ContinuousClock.now < deadline {
            try await Task.sleep(for: .milliseconds(150))
            screenshot = surface.screenshot()
        }
        let proof = XCTAttachment(screenshot: screenshot)
        proof.name = "Rust view after the right half of the desktop changed"
        proof.lifetime = .keepAlways
        add(proof)
        XCTAssertTrue(showsIncrementalUpdate(screenshot.image))
        let disconnect = app.buttons["Disconnect"]
        let hostField = app.textFields["host"]
        // A dismissing system sheet can consume the first tap during its animation.
        for _ in 0..<2 where !hostField.exists {
            let hittable = expectation(for: NSPredicate(format: "hittable == true"), evaluatedWith: disconnect)
            await fulfillment(of: [hittable], timeout: 5)
            disconnect.tap()
            if hostField.waitForExistence(timeout: 2) { break }
        }
        XCTAssertTrue(hostField.exists)
    }

    func testControlLocalDesktop() async throws {
        let env = ProcessInfo.processInfo.environment
        guard let port = env["VNC_E2E_PORT"] else { throw XCTSkip("Requires the local X11 desktop.") }
        let app = XCUIApplication()
        app.launch()
        app.terminate()
        XCUIDevice.shared.system.open(try XCTUnwrap(URL(string: "vnc://127.0.0.1:\(port)")))
        let control = app.buttons["review-control-mac"]
        XCTAssertTrue(control.waitForExistence(timeout: 10))
        control.tap()
        XCTAssertTrue(app.staticTexts["Confirm VNC desktop"].waitForExistence(timeout: 10))
        XCTAssertFalse(app.textFields["Mac username"].exists)
        let secret = app.secureTextFields["VNC password"]
        let value = secret.value as? String
        if value == nil || value == "" || value == secret.placeholderValue {
            secret.tap()
            secret.typeText(try XCTUnwrap(env["VNC_E2E_PASSWORD"]))
        }
        app.buttons["Sign In"].tap()
        let surface = app.descendants(matching: .any)["Remote desktop"]
        XCTAssertTrue(surface.waitForExistence(timeout: 15))
        dismissFixturePasswordPrompt(in: app)
        app.buttons["Show Keyboard"].tap()
        app.typeText("afar-input-check\n")
        try await waitForColor(0x773399, on: surface)
        let usesMouse = UIDevice.current.userInterfaceIdiom == .pad
        if usesMouse {
            surface.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5)).click()
        } else {
            surface.tap()
        }
        app.typeText("Afar 42x" + XCUIKeyboardKey.delete.rawValue + "!\n")
        try await waitForColor(0x2277bb, on: surface)
        app.buttons["Hide Keyboard"].tap()
        let start = surface.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5))
        let end = surface.coordinate(withNormalizedOffset: CGVector(dx: 0.65, dy: 0.55))
        if usesMouse {
            start.click(forDuration: 0.65, thenDragTo: end)
        } else {
            start.press(forDuration: 0.65, thenDragTo: end)
        }
        try await waitForColor(0xdd7711, on: surface)
        if usesMouse { end.rightClick() }
        else { surface.twoFingerTap() }
        try await waitForColor(0xcc3388, on: surface)
        // XCTest exposes wheel events on iPad. Its iPhone driver has no
        // two-finger swipe API and rejects synthetic mouse wheel events.
        if usesMouse {
            surface.scroll(byDeltaX: 0, deltaY: 120)
            try await waitForColor(0x22bb55, on: surface)
        }
        let result = XCTAttachment(screenshot: app.screenshot())
        result.name = "X11 desktop after remote input"
        result.lifetime = .keepAlways
        add(result)
        app.buttons["Escape"].tap()
        app.buttons["Hotkeys"].tap()
        app.buttons["Disconnect"].tap()
        XCTAssertTrue(app.textFields["host"].waitForExistence(timeout: 10))
    }

    func testSilentMacPausesControlsRecoversAndThenDisconnects() throws {
        let env = ProcessInfo.processInfo.environment
        guard let port = env["VNC_E2E_STALL_PORT"] else { throw XCTSkip("Requires the stalled Mac fixture.") }
        let app = XCUIApplication()
        app.launch()
        XCUIDevice.shared.system.open(try XCTUnwrap(URL(string: "vnc://127.0.0.1:\(port)")))
        let connect = app.buttons["review-control-mac"]
        XCTAssertTrue(connect.waitForExistence(timeout: 10))
        connect.tap()
        XCTAssertTrue(app.staticTexts["Confirm Mac"].waitForExistence(timeout: 10))
        try signIn(app, env: env)
        let keyboard = app.buttons["Show Keyboard"]
        XCTAssertTrue(keyboard.waitForExistence(timeout: 10))
        dismissFixturePasswordPrompt(in: app)
        let waiting = app.staticTexts["Waiting for the remote desktop to respond."]
        XCTAssertTrue(waiting.waitForExistence(timeout: 15))
        XCTAssertFalse(keyboard.exists && keyboard.isEnabled)
        let recovered = expectation(for: NSPredicate(format: "exists == false"), evaluatedWith: waiting)
        wait(for: [recovered], timeout: 12)
        XCTAssertTrue(keyboard.isEnabled)
        XCTAssertTrue(waiting.waitForExistence(timeout: 15))
        XCTAssertTrue(app.staticTexts["Connection lost"].waitForExistence(timeout: 20))
        XCTAssertTrue(app.staticTexts["The remote desktop stopped responding."].exists)
        XCTAssertFalse(keyboard.exists)
        app.buttons["Reconnect"].tap()
        XCTAssertTrue(app.staticTexts["Confirm Mac"].waitForExistence(timeout: 10))
        try signIn(app, env: env)
        XCTAssertTrue(keyboard.waitForExistence(timeout: 10))
    }

    /// Opt-in test on an explicitly selected Mac using Afar's saved Screen Sharing
    /// account. The idle observation never types or clicks at the remote console.
    func testIdleMacConsoleOverTailnet() throws {
        let env = ProcessInfo.processInfo.environment
        guard let address = env["VNC_IDLE_MAC_ADDRESS"], let peer = env["VNC_IDLE_MAC_PEER"] else {
            throw XCTSkip("Requires a selected Mac and its saved Screen Sharing account.")
        }
        let app = XCUIApplication()
        app.launch()
        XCUIDevice.shared.system.open(try XCTUnwrap(URL(string: "vnc://\(address)")))
        let control = app.buttons["review-control-mac"]
        XCTAssertTrue(control.waitForExistence(timeout: 12))
        control.tap()
        let confirm = app.staticTexts["Confirm Mac"]
        XCTAssertTrue(confirm.waitForExistence(timeout: 12))
        guard app.staticTexts[peer].exists, app.buttons["Sign In"].isEnabled else {
            XCTFail("Expected the selected tailnet peer and saved account")
            return
        }
        app.buttons["Sign In"].tap()
        let keyboard = app.buttons["Show Keyboard"]
        XCTAssertTrue(keyboard.waitForExistence(timeout: 35))
        let lost = app.staticTexts["Connection lost"]
        let interval = Double(env["VNC_IDLE_MAC_SECONDS"] ?? "") ?? 100
        guard !lost.waitForExistence(timeout: interval) else {
            XCTFail("Idle console disconnected")
            return
        }
        let active = expectation(for: NSPredicate(format: "exists == true AND enabled == true"), evaluatedWith: keyboard)
        wait(for: [active], timeout: 15)
        if env["VNC_IDLE_MAC_MOVE_POINTER"] == "1" {
            // Optional: sample the Mac's pointer externally before and after
            // this gesture to verify host-side input after display recovery.
            app.descendants(matching: .any)["Remote desktop"].swipeRight()
        }
        app.buttons["Hotkeys"].tap()
        app.buttons["Disconnect"].tap()
    }

    private func signIn(_ app: XCUIApplication, env: [String: String]) throws {
        let user = app.textFields["Mac username"]
        let name = try XCTUnwrap(env["VNC_E2E_ARD_USERNAME"])
        if user.value as? String != name {
            user.tap()
            if let previous = user.value as? String, !previous.isEmpty, previous != user.placeholderValue {
                user.typeText(String(repeating: XCUIKeyboardKey.delete.rawValue, count: previous.count))
            }
            user.typeText(name)
        }
        let password = app.secureTextFields["Mac password"]
        let value = password.value as? String
        if value == nil || value == "" || value == "Mac password" {
            password.tap()
            password.typeText(try XCTUnwrap(env["VNC_E2E_ARD_PASSWORD"]))
        }
        app.buttons["Sign In"].tap()
    }

    private func waitForColor(_ rgb: Int, on surface: XCUIElement) async throws {
        let expected = [rgb >> 16, (rgb >> 8) & 255, rgb & 255]
        let deadline = ContinuousClock.now + .seconds(8)
        repeat {
            let screenshot = surface.screenshot()
            if let image = screenshot.image.cgImage,
               let ctx = CGContext(data: nil, width: 16, height: 16, bitsPerComponent: 8,
                                   bytesPerRow: 64, space: CGColorSpaceCreateDeviceRGB(),
                                   bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue),
               let data = ctx.data {
                ctx.draw(image, in: CGRect(x: 0, y: 0, width: 16, height: 16))
                let bytes = data.assumingMemoryBound(to: UInt8.self)
                let matches = (0..<256).filter { pixel in
                    (0..<3).allSatisfy { abs(Int(bytes[4 * pixel + $0]) - expected[$0]) < 28 }
                }
                if matches.count > 15 { return }
            }
            try await Task.sleep(for: .milliseconds(200))
        } while ContinuousClock.now < deadline
        let screenshot = XCTAttachment(screenshot: surface.screenshot())
        screenshot.lifetime = .keepAlways
        add(screenshot)
        throw NSError(domain: "Remote desktop never displayed " + String(rgb, radix: 16), code: 1)
    }

    private func showsIncrementalUpdate(_ image: UIImage) -> Bool {
        guard let cgImage = image.cgImage,
              let context = CGContext(data: nil, width: 2, height: 1, bitsPerComponent: 8,
                                      bytesPerRow: 8, space: CGColorSpaceCreateDeviceRGB(),
                                      bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue),
              let data = context.data else { return false }
        context.interpolationQuality = .none
        context.draw(cgImage, in: CGRect(x: 0, y: 0, width: 2, height: 1))
        let rgba = data.assumingMemoryBound(to: UInt8.self)
        return rgba[0] > 200 && rgba[1] < 50 && rgba[4] < 50 && rgba[5] > 200
    }
}
