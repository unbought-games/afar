import XCTest

@MainActor
final class DesktopConnectionTests: XCTestCase {
    func testHighPerformanceVideo() async throws {
        let env = ProcessInfo.processInfo.environment
        guard let port = env["AFAR_MEDIA_FIXTURE_PORT"] else { throw XCTSkip("Requires the synthetic HEVC server.") }
        let app = XCUIApplication()
        app.launch()
        app.terminate()
        XCUIDevice.shared.system.open(try XCTUnwrap(URL(string: "vnc://127.0.0.1:\(port)")))
        let button = app.buttons["review-connect"]
        XCTAssertTrue(button.waitForExistence(timeout: 12))
        button.coordinate(withNormalizedOffset: CGVector(dx: 0.12, dy: 0.5)).tap()
        let user = app.textFields["Username"]
        XCTAssertTrue(user.waitForExistence(timeout: 12))
        try signIn(app, env: ["VNC_E2E_ARD_USERNAME": "afar", "VNC_E2E_ARD_PASSWORD": "fixture-only"])
        dismissFixturePasswordPrompt(in: app)
        let screen = app.descendants(matching: .any)["Remote desktop"]
        XCTAssertTrue(screen.waitForExistence(timeout: 15), app.debugDescription)
        try returnToDesktop(app)
        screen.tap()
        if env["AFAR_MEDIA_PAUSE_ON_CLICK"] == "1" {
            let warning = app.staticTexts.containing(NSPredicate(format: "label CONTAINS 'UDP'")).firstMatch
            XCTAssertTrue(warning.waitForExistence(timeout: 30))
            let keyboard = app.buttons["Show Keyboard"]
            XCTAssertFalse(keyboard.exists && keyboard.isEnabled)
            let active = expectation(for: NSPredicate(format: "exists == true AND enabled == true"), evaluatedWith: keyboard)
            await fulfillment(of: [active], timeout: 20)
        }
        // iOS can present its password prompt when the desktop returns to the foreground.
        dismissFixturePasswordPrompt(in: app)
        try await waitForColor(0x22bb55, on: screen)
        let before = try fixtureCursor(on: screen)
        let dimensions = try XCTUnwrap(screen.value as? String).components(separatedBy: " × ")
        let framebufferWidth = try XCTUnwrap(Double(dimensions[0]))
        // The 32-pixel fixture covers 64 framebuffer pixels at the default zoom.
        XCTAssertEqual(before.width, 64 / framebufferWidth, accuracy: 2.0 / 256)
        let proof = XCTAttachment(screenshot: app.screenshot())
        proof.name = "Remote desktop with host cursor"
        proof.lifetime = .keepAlways
        add(proof)
        let start = screen.coordinate(withNormalizedOffset: CGVector(dx: 0.35, dy: 0.5))
        let end = screen.coordinate(withNormalizedOffset: CGVector(dx: 0.65, dy: 0.5))
        if UIDevice.current.userInterfaceIdiom == .pad {
            start.click(forDuration: 0.05, thenDragTo: end)
        } else {
            start.press(forDuration: 0.05, thenDragTo: end)
        }
        var after = try fixtureCursor(on: screen).minX
        let deadline = ContinuousClock.now + .seconds(3)
        while after <= before.minX + 0.08 && ContinuousClock.now < deadline {
            try await Task.sleep(for: .milliseconds(100))
            after = try fixtureCursor(on: screen).minX
        }
        XCTAssertGreaterThan(after, before.minX + 0.08, "The host cursor should follow local trackpad motion")
        screen.pinch(withScale: 2, velocity: 1)
        XCTAssertGreaterThan(try fixtureCursor(on: screen).width, before.width * 1.5,
                             "The host cursor should enlarge with the desktop")
        let zoomed = XCTAttachment(screenshot: app.screenshot())
        zoomed.name = "Zoomed remote desktop with host cursor"
        zoomed.lifetime = .keepAlways
        add(zoomed)
    }

    func testAdaptiveDisplayContinuity() async throws {
        let env = ProcessInfo.processInfo.environment
        guard let port = env["AFAR_ADAPTIVE_PORT"] else { throw XCTSkip("Requires the instrumented display peer.") }
        XCUIDevice.shared.orientation = .portrait
        let app = XCUIApplication()
        app.launch()
        XCUIDevice.shared.system.open(try XCTUnwrap(URL(string: "vnc://127.0.0.1:\(port)")))
        let connect = app.buttons["review-connect"]
        XCTAssertTrue(connect.waitForExistence(timeout: 10))
        connect.tap()
        // Each fixture launch generates a new identity, including on repeat runs
        // against the same saved address. Verify its new key before replacing it.
        if let pin = env["AFAR_ADAPTIVE_PIN"], !app.navigationBars["Sign in"].waitForExistence(timeout: 3),
           app.staticTexts["Host key changed"].waitForExistence(timeout: 3) {
            let key = app.descendants(matching: .any)["New key"].firstMatch
            guard key.value as? String == "SHA-256 " + pin else { return XCTFail("Unexpected fixture identity") }
            app.buttons["Replace Trusted Key…"].tap()
            app.buttons["Replace Key"].tap()
        }
        XCTAssertTrue(app.navigationBars["Sign in"].waitForExistence(timeout: 12))
        try signIn(app, env: ["VNC_E2E_ARD_USERNAME": "afar", "VNC_E2E_ARD_PASSWORD": "fixture-only"])
        let screen = app.descendants(matching: .any)["Remote desktop"]
        XCTAssertTrue(screen.waitForExistence(timeout: 25))
        dismissFixturePasswordPrompt(in: app)
        let portrait = try XCTUnwrap(screen.value as? String)
        let show = app.buttons["Show Keyboard"]
        // Password AutoFill can finish dismissing after the desktop appears.
        let ready = XCTNSPredicateExpectation(predicate: NSPredicate(format: "hittable == true"), object: show)
        await fulfillment(of: [ready], timeout: 8)
        show.tap()
        try await Task.sleep(for: .seconds(1))
        XCTAssertEqual(screen.value as? String, portrait, "Keyboard changed the remote layout")
        app.buttons["Hide Keyboard"].tap()
        let rotations: [UIDeviceOrientation] = env["AFAR_EXTERNAL_ROTATION"] == "1" ? [] : [.landscapeLeft, .portrait]
        for orientation in rotations {
            XCUIDevice.shared.orientation = orientation
            if env["AFAR_IGNORE_RESIZE"] == "1" {
                try await Task.sleep(for: .seconds(1))
                XCTAssertEqual(screen.value as? String, portrait)
            } else {
                let predicate = NSPredicate(format: orientation == .portrait ? "value == %@" : "value != %@ AND value != nil", portrait)
                let granted = XCTNSPredicateExpectation(predicate: predicate, object: screen)
                await fulfillment(of: [granted], timeout: env["AFAR_PAUSED_ENCODER"] == "1" ? 35 : 15)
            }
        }
        if env["AFAR_IPAD_WINDOW"] == "1" {
            let window = app.windows.firstMatch
            let full = window.frame
            let corner = window.coordinate(withNormalizedOffset: CGVector(dx: 0.995, dy: 0.995))
            let smaller = window.coordinate(withNormalizedOffset: CGVector(dx: 0.68, dy: 0.66))
            corner.press(forDuration: 0.15, thenDragTo: smaller)
            try await Task.sleep(for: .seconds(3))
            XCTAssertLessThan(window.frame.width, full.width - 40, "Expected a resized iPad app window")
            print("iPad window \(full.size) to \(window.frame.size), decoded \(String(describing: screen.value))")
        }
        // A host-side driver can move the frontmost app between displays or
        // resize its window here. This press marks the start of that sequence.
        if let seconds = env["AFAR_RESIZE_WINDOW_SECONDS"].flatMap(Int.init) {
            screen.tap()
            try await Task.sleep(for: .seconds(seconds))
        }
        let left = screen.coordinate(withNormalizedOffset: CGVector(dx: 0.1, dy: 0.5))
        let right = screen.coordinate(withNormalizedOffset: CGVector(dx: 0.9, dy: 0.5))
        for _ in 0..<3 { left.press(forDuration: 0.05, thenDragTo: right) }
        screen.tap()
        try await waitForColor(0x22bb55, on: screen, minimumMatches: 180)
        XCTAssertFalse(app.navigationBars["Sign in"].exists)
        XCTAssertFalse(app.buttons["Add Computer"].exists)
        app.buttons["Hotkeys"].tap()
        app.buttons["Disconnect"].tap()
    }

    func testHighPerformanceOnSelectedMac() async throws {
        let env = ProcessInfo.processInfo.environment
        guard let host = env["AFAR_MEDIA_HOST"], let peer = env["AFAR_MEDIA_PEER"], let pin = env["AFAR_MEDIA_PIN"],
              let username = env["AFAR_MEDIA_USERNAME"] else { throw XCTSkip("Requires a selected Mac and its saved account.") }
        XCUIDevice.shared.orientation = .portrait
        let app = XCUIApplication()
        app.launch()
        app.terminate()
        XCUIDevice.shared.system.open(try XCTUnwrap(URL(string: "vnc://\(host)")))
        let button = app.buttons["review-connect"]
        XCTAssertTrue(button.waitForExistence(timeout: 12))
        button.tap()
        guard app.staticTexts[peer].waitForExistence(timeout: 12), app.descendants(matching: .any).matching(NSPredicate(format: "value CONTAINS %@", pin)).firstMatch.exists else {
            XCTFail("Expected the selected peer and host fingerprint")
            return
        }
        let user = app.textFields["Username"]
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
            let field = app.secureTextFields["Password"]
            field.tap()
            field.typeText(try XCTUnwrap(String(data: secret, encoding: .utf8)))
        }
        #endif
        guard login.isEnabled else { throw XCTSkip("No saved Screen Sharing login for this account on this device.") }
        login.tap()
        let desktop = app.descendants(matching: .any)["Remote desktop"]
        guard desktop.waitForExistence(timeout: 40) else { return XCTFail("Expected a decoded frame from the selected Mac") }
        if env["AFAR_MEDIA_ROTATE"] == "1" {
            let original = try XCTUnwrap(desktop.value as? String)
            for orientation: UIDeviceOrientation in [.portrait, .landscapeLeft, .portrait] {
                XCUIDevice.shared.orientation = orientation
                if env["AFAR_EXPECT_LIVE_RESIZE"] == "1" {
                    let predicate = NSPredicate(format: orientation == .portrait ? "value == %@" : "value != %@ AND value != nil", original)
                    await fulfillment(of: [XCTNSPredicateExpectation(predicate: predicate, object: desktop)], timeout: 20)
                } else {
                    try await Task.sleep(for: .seconds(4))
                }
                guard desktop.exists else { return XCTFail("Lost the Mac during rotation") }
                print("Mac decoded canvas \(String(describing: desktop.value)) after \(orientation.rawValue)")
            }
        }
        try returnToDesktop(app, backgroundSeconds: Double(env["AFAR_BACKGROUND_SECONDS"] ?? "") ?? 0)
        if env["AFAR_MEDIA_MOVE_POINTER"] == "1" {
            #if targetEnvironment(simulator)
            dismissFixturePasswordPrompt(in: app)
            #endif
            desktop.swipeRight()
            desktop.swipeLeft()
        }
        app.buttons["Hotkeys"].tap()
        app.buttons["Disconnect"].tap()
    }

    func testRustMacLoginAndIncrementalScreen() async throws {
        let env = ProcessInfo.processInfo.environment
        guard let port = env["VNC_E2E_ARD_PORT"] else { throw XCTSkip("Requires the Mac login fixture.") }
        let app = XCUIApplication()
        app.launch() // Install the current build before asking the system to open its URL.
        app.terminate()
        let host = env["VNC_WATCH_HOST"] ?? "127.0.0.1"
        func openConnection() throws {
            XCUIDevice.shared.system.open(try XCTUnwrap(URL(string: "vnc://\(host):\(port)")))
            let connect = app.buttons["review-connect"]
            XCTAssertTrue(connect.waitForExistence(timeout: 10))
            connect.tap()
            XCTAssertTrue(app.navigationBars["Sign in"].waitForExistence(timeout: 10))
            XCTAssertTrue(app.staticTexts["\(host):\(port)"].exists)
        }
        try openConnection()
        app.buttons["Cancel"].tap()
        try openConnection()
        try signIn(app, env: env)
        let surface = app.descendants(matching: .any)["Remote desktop"]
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
        app.buttons["Hotkeys"].tap()
        app.buttons["Disconnect"].tap()
        XCTAssertTrue(app.buttons["Add Computer"].waitForExistence(timeout: 10))
    }

    private func returnToDesktop(_ app: XCUIApplication, backgroundSeconds: TimeInterval = 0) throws {
        XCUIDevice.shared.press(.home)
        // On a multi-display simulator Home can go to the other display.
        if app.state == .runningForeground && !app.wait(for: .runningBackground, timeout: 2)
            && app.state == .runningForeground {
            XCUIApplication(bundleIdentifier: "com.apple.Preferences").activate()
        }
        XCTAssertTrue(app.state == .runningBackgroundSuspended || app.wait(for: .runningBackground, timeout: 8))
        if backgroundSeconds > 0 { Thread.sleep(forTimeInterval: backgroundSeconds) }
        app.activate()
        let keyboard = app.buttons["Show Keyboard"]
        let active = expectation(for: NSPredicate(format: "exists == true AND enabled == true"), evaluatedWith: keyboard)
        wait(for: [active], timeout: 35)
    }

    func testPocketReturnAndReconnect() throws {
        let env = ProcessInfo.processInfo.environment
        guard let port = env["AFAR_RECOVERY_FIXTURE_PORT"] else { throw XCTSkip("Requires the recovery fixture.") }
        let app = XCUIApplication()
        app.launch()
        app.terminate()
        XCUIDevice.shared.system.open(try XCTUnwrap(URL(string: "vnc://127.0.0.1:\(port)")))
        let connect = app.buttons["review-connect"]
        XCTAssertTrue(connect.waitForExistence(timeout: 10))
        connect.tap()
        guard app.navigationBars["Sign in"].waitForExistence(timeout: 10) else {
            return XCTFail("Expected the fixture login. " + app.debugDescription)
        }
        let credentials = ["VNC_E2E_ARD_USERNAME": "afar", "VNC_E2E_ARD_PASSWORD": "fixture-only"]
        try signIn(app, env: credentials)
        dismissFixturePasswordPrompt(in: app)
        let screen = app.descendants(matching: .any)["Remote desktop"]
        XCTAssertTrue(screen.waitForExistence(timeout: 15))
        let shift = app.buttons["Shift"]
        shift.tap()
        XCTAssertTrue(shift.isSelected)
        try returnToDesktop(app)
        XCTAssertFalse(shift.isSelected)
        XCTAssertTrue(showsIncrementalUpdate(screen.screenshot().image))
        // The fixture closes TCP only after it receives the Escape key-down.
        app.buttons["Escape"].tap()
        XCTAssertTrue(app.navigationBars["Sign in"].waitForExistence(timeout: 10))
        XCTAssertFalse(app.buttons["Sign In"].isEnabled)
        try signIn(app, env: credentials)
        dismissFixturePasswordPrompt(in: app)
        XCTAssertTrue(screen.waitForExistence(timeout: 15))
        app.buttons["Escape"].tap()
        XCTAssertTrue(app.navigationBars["Sign in"].waitForExistence(timeout: 10))
        app.buttons["Cancel"].tap()
        XCTAssertTrue(app.buttons["Add Computer"].waitForExistence(timeout: 5))
    }

    func testDisconnectOnBackgroundPreference() throws {
        let env = ProcessInfo.processInfo.environment
        guard let port = env["AFAR_RECOVERY_FIXTURE_PORT"] else { throw XCTSkip("Requires the recovery fixture.") }
        let app = XCUIApplication()
        app.launch()
        func select(_ title: String) {
            let settings = app.buttons["Settings"]
            XCTAssertTrue(settings.waitForExistence(timeout: 15))
            settings.tap()
            app.buttons["background-connection"].tap()
            app.buttons[title].tap()
            app.navigationBars["Settings"].buttons.firstMatch.tap()
        }
        select("Disconnect immediately")
        app.terminate()
        XCUIDevice.shared.system.open(try XCTUnwrap(URL(string: "vnc://127.0.0.1:\(port)")))
        let connect = app.buttons["review-connect"]
        XCTAssertTrue(connect.waitForExistence(timeout: 10))
        connect.tap()
        XCTAssertTrue(app.navigationBars["Sign in"].waitForExistence(timeout: 10))
        try signIn(app, env: ["VNC_E2E_ARD_USERNAME": "afar", "VNC_E2E_ARD_PASSWORD": "fixture-only"])
        dismissFixturePasswordPrompt(in: app)
        XCTAssertTrue(app.buttons["Show Keyboard"].waitForExistence(timeout: 15))
        XCUIDevice.shared.press(.home)
        XCTAssertTrue(app.wait(for: .runningBackground, timeout: 8))
        app.activate()
        XCTAssertTrue(app.buttons["Add Computer"].waitForExistence(timeout: 8))
        select("Keep connected")
    }

    func testUnavailableVideo() throws {
        let env = ProcessInfo.processInfo.environment
        guard let port = env["AFAR_BLOCKED_VIDEO_PORT"] else { throw XCTSkip("Requires a control-only media fixture.") }
        let app = XCUIApplication()
        app.launch()
        app.terminate()
        XCUIDevice.shared.system.open(try XCTUnwrap(URL(string: "vnc://127.0.0.1:\(port)")))
        let connect = app.buttons["review-connect"]
        XCTAssertTrue(connect.waitForExistence(timeout: 10))
        connect.tap()
        guard app.navigationBars["Sign in"].waitForExistence(timeout: 10) else {
            return XCTFail("Expected the fixture login. " + app.debugDescription)
        }
        try signIn(app, env: ["VNC_E2E_ARD_USERNAME": "afar", "VNC_E2E_ARD_PASSWORD": "fixture-only"])
        dismissFixturePasswordPrompt(in: app)
        XCTAssertTrue(app.staticTexts.containing(NSPredicate(format: "label CONTAINS 'UDP'")).firstMatch.waitForExistence(timeout: 25))
        XCTAssertFalse(app.buttons["Show Keyboard"].exists)
        app.buttons["Cancel"].tap()
        XCTAssertTrue(app.buttons["Add Computer"].waitForExistence(timeout: 5))
    }

    func testKeyboardAvailableWithLegacyPreference() throws {
        let env = ProcessInfo.processInfo.environment
        guard let port = env["VNC_E2E_PORT"], let password = env["VNC_E2E_PASSWORD"] else {
            throw XCTSkip("Requires the local VNC desktop.")
        }
        let app = XCUIApplication()
        app.launchArguments += ["-viewOnly", "YES"]
        app.launch()
        XCUIDevice.shared.system.open(try XCTUnwrap(URL(string: "vnc://localhost:\(port)")))
        let connect = app.buttons["review-connect"]
        XCTAssertTrue(connect.waitForExistence(timeout: 10))
        connect.tap()
        let field = app.secureTextFields["Password"]
        XCTAssertTrue(field.waitForExistence(timeout: 10))
        field.tap()
        field.typeText(password)
        app.buttons["Sign In"].tap()
        XCTAssertTrue(app.buttons["Show Keyboard"].waitForExistence(timeout: 15))
        dismissFixturePasswordPrompt(in: app)
        app.buttons["Hotkeys"].tap()
        app.buttons["Disconnect"].tap()
        XCTAssertTrue(app.buttons["Add Computer"].waitForExistence(timeout: 8))
    }

    func testControlLocalDesktop() async throws {
        let env = ProcessInfo.processInfo.environment
        guard let port = env["VNC_E2E_PORT"] else { throw XCTSkip("Requires the local X11 desktop.") }
        let app = XCUIApplication()
        app.launch()
        let computer = app.buttons.matching(NSPredicate(format: "value == %@", "127.0.0.1:\(port)")).firstMatch
        XCTAssertTrue(app.buttons["Add Computer"].waitForExistence(timeout: 10))
        if !computer.exists {
            app.buttons["Add Computer"].tap()
            let address = app.textFields["host"]
            address.tap()
            address.typeText("127.0.0.1:\(port)")
            app.buttons["Save"].tap()
        }
        computer.tap()
        XCTAssertTrue(app.navigationBars["Sign in"].waitForExistence(timeout: 10))
        XCTAssertFalse(app.textFields["Username"].exists)
        let secret = app.secureTextFields["Password"]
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
        XCTAssertTrue(app.buttons["Add Computer"].waitForExistence(timeout: 10))
    }

    func testSilentMacPausesControlsRecoversAndThenDisconnects() throws {
        let env = ProcessInfo.processInfo.environment
        guard let port = env["VNC_E2E_STALL_PORT"] else { throw XCTSkip("Requires the stalled Mac fixture.") }
        let app = XCUIApplication()
        app.launch()
        app.terminate()
        XCUIDevice.shared.system.open(try XCTUnwrap(URL(string: "vnc://127.0.0.1:\(port)")))
        let connect = app.buttons["review-connect"]
        XCTAssertTrue(connect.waitForExistence(timeout: 10))
        connect.tap()
        XCTAssertTrue(app.navigationBars["Sign in"].waitForExistence(timeout: 10))
        try signIn(app, env: env)
        let keyboard = app.buttons["Show Keyboard"]
        XCTAssertTrue(keyboard.waitForExistence(timeout: 10))
        dismissFixturePasswordPrompt(in: app)
        let waiting = app.staticTexts["Waiting for the computer…"]
        XCTAssertTrue(waiting.waitForExistence(timeout: 15))
        XCTAssertFalse(keyboard.exists && keyboard.isEnabled)
        let recovered = expectation(for: NSPredicate(format: "exists == false"), evaluatedWith: waiting)
        wait(for: [recovered], timeout: 12)
        XCTAssertTrue(keyboard.isEnabled)
        XCTAssertTrue(waiting.waitForExistence(timeout: 15))
        XCTAssertTrue(app.navigationBars["Sign in"].waitForExistence(timeout: 25))
        XCTAssertFalse(keyboard.exists)
        try signIn(app, env: env)
        dismissFixturePasswordPrompt(in: app)
        XCTAssertTrue(keyboard.waitForExistence(timeout: 10))
    }

    /// Opt-in test on an explicitly selected Mac using Afar's saved Screen Sharing
    /// account. The idle observation never types or clicks at the remote console.
    func testIdleDesktop() throws {
        let env = ProcessInfo.processInfo.environment
        guard let address = env["VNC_IDLE_MAC_ADDRESS"], let peer = env["VNC_IDLE_MAC_PEER"] else {
            throw XCTSkip("Requires a selected Mac and its saved Screen Sharing account.")
        }
        let app = XCUIApplication()
        app.launch()
        app.terminate()
        XCUIDevice.shared.system.open(try XCTUnwrap(URL(string: "vnc://\(address)")))
        let control = app.buttons["review-connect"]
        XCTAssertTrue(control.waitForExistence(timeout: 12))
        control.tap()
        let confirm = app.navigationBars["Sign in"]
        XCTAssertTrue(confirm.waitForExistence(timeout: 12))
        guard app.staticTexts[peer].exists, app.buttons["Sign In"].isEnabled else {
            XCTFail("Expected the selected peer and saved account")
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
        let user = app.textFields["Username"]
        let name = try XCTUnwrap(env["VNC_E2E_ARD_USERNAME"])
        if user.value as? String != name {
            user.tap()
            if let previous = user.value as? String, !previous.isEmpty, previous != user.placeholderValue {
                user.typeText(String(repeating: XCUIKeyboardKey.delete.rawValue, count: previous.count))
            }
            user.typeText(name)
        }
        let password = app.secureTextFields["Password"]
        let value = password.value as? String
        if value == nil || value == "" || value == "Password" {
            password.tap()
            password.typeText(try XCTUnwrap(env["VNC_E2E_ARD_PASSWORD"]))
        }
        app.buttons["Sign In"].tap()
    }

    // The fixture's cursor is magenta and its video is solid green after a click.
    private func fixtureCursor(on screen: XCUIElement) throws -> (minX: CGFloat, width: CGFloat) {
        let image = screen.screenshot().image
        let width = 256, height = max(1, Int(256 * image.size.height / image.size.width))
        let ctx = try XCTUnwrap(CGContext(data: nil, width: width, height: height, bitsPerComponent: 8,
                                          bytesPerRow: width * 4, space: CGColorSpaceCreateDeviceRGB(),
                                          bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue))
        // UIImage applies the device orientation. A landscape Duo screenshot
        // can still have a portrait-ordered CGImage underneath.
        UIGraphicsPushContext(ctx)
        image.draw(in: CGRect(x: 0, y: 0, width: width, height: height))
        UIGraphicsPopContext()
        let pixels = try XCTUnwrap(ctx.data).assumingMemoryBound(to: UInt8.self)
        let matches = (0..<width * height).filter { i in
            pixels[4 * i] > 200 && pixels[4 * i + 1] < 70 && pixels[4 * i + 2] > 200
        }
        let columns = matches.map { $0 % width }
        let left = try XCTUnwrap(columns.min(), "Missing host cursor over the remote video")
        let right = try XCTUnwrap(columns.max())
        return (CGFloat(left) / CGFloat(width), CGFloat(right - left + 1) / CGFloat(width))
    }

    private func waitForColor(_ rgb: Int, on surface: XCUIElement, minimumMatches: Int = 15) async throws {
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
                if matches.count > minimumMatches { return }
            }
            try await Task.sleep(for: .milliseconds(200))
        } while ContinuousClock.now < deadline
        let screenshot = XCTAttachment(screenshot: surface.screenshot())
        screenshot.lifetime = .keepAlways
        add(screenshot)
        throw NSError(domain: "Remote desktop never displayed " + String(rgb, radix: 16), code: 1)
    }

    private func showsIncrementalUpdate(_ image: UIImage) -> Bool {
        guard let fullImage = image.cgImage,
              let cgImage = fullImage.cropping(to: CGRect(x: 0, y: fullImage.height / 2, width: fullImage.width, height: 1)),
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
