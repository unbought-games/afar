import XCTest

@MainActor
final class ConnectionLinkTests: XCTestCase {
    private let app = XCUIApplication()

    private func open(_ address: String) throws {
        XCUIDevice.shared.system.open(try XCTUnwrap(URL(string: address)))
    }

    private func waitForHost(_ address: String) {
        let host = app.textFields["review-host"]
        let reviewed = expectation(for: NSPredicate(format: "value == %@", address), evaluatedWith: host)
        wait(for: [reviewed], timeout: 10)
    }

    func testRejectedLinkAndRepeatedReview() throws {
        app.terminate()
        try open("vnc://user:synthetic@untrusted.invalid")
        XCTAssertTrue(app.staticTexts["Invalid Connection Link"].waitForExistence(timeout: 10))
        app.buttons["Done"].tap()

        try open("vnc://first.invalid:5901")
        let host = app.textFields["review-host"]
        waitForHost("first.invalid:5901")
        XCTAssertFalse(app.secureTextFields.firstMatch.exists)
        host.tap()
        host.typeText("0")
        try open("vnc://second.invalid:5902")
        waitForHost("second.invalid:5902")
        XCTAssertFalse(app.secureTextFields.firstMatch.exists)
        app.buttons["Cancel"].tap()
        XCTAssertTrue(app.buttons["Add Computer"].waitForExistence(timeout: 5))
        XCTAssertFalse(app.buttons["second.invalid"].exists)
    }

    func testUnavailableComputerHasItsOwnRetryScreen() throws {
        guard let port = ProcessInfo.processInfo.environment["AFAR_OFFLINE_PORT"] else {
            throw XCTSkip("Requires an unused loopback port.")
        }
        let address = "127.0.0.1:\(port)"
        app.launch()
        try open("vnc://\(address)")
        waitForHost(address)
        app.buttons["review-connect"].tap()
        for attempt in 1...2 {
            XCTAssertTrue(app.staticTexts["Connection failed"].waitForExistence(timeout: 15))
            XCTAssertTrue(app.staticTexts[address].exists)
            XCTAssertFalse(app.buttons["Add Computer"].exists)
            if attempt == 1 { app.buttons["Try Again"].tap() }
        }
        app.buttons["Done"].tap()
        XCTAssertTrue(app.buttons["Add Computer"].waitForExistence(timeout: 5))
    }

    func testLinkConnectsAndCancelKeepsDesktop() throws {
        let env = ProcessInfo.processInfo.environment
        guard let port = env["VNC_E2E_PORT"] else { throw XCTSkip("Run with e2e/test.sh for a live desktop.") }
        let secret = try XCTUnwrap(env["VNC_E2E_PASSWORD"])
        app.launch()
        app.terminate()
        try open("vnc://localhost:\(port)")
        waitForHost("localhost:\(port)")
        func connect() {
            app.buttons["review-connect"].tap()
            let password = app.secureTextFields["Password"]
            XCTAssertTrue(password.waitForExistence(timeout: 10))
            if [nil, "", "Password"].contains(password.value as? String) {
                password.tap()
                password.typeText(secret)
            }
            app.buttons["Sign In"].tap()
        }
        connect()
        let hotkeys = app.buttons["Hotkeys"]
        XCTAssertTrue(hotkeys.waitForExistence(timeout: 15))
        XCTAssertTrue(app.descendants(matching: .any)["Remote desktop"].waitForExistence(timeout: 10))
        dismissFixturePasswordPrompt(in: app)
        let visibleControls = expectation(for: NSPredicate(format: "hittable == true"), evaluatedWith: hotkeys)
        wait(for: [visibleControls], timeout: 5)
        let desktop = XCTAttachment(screenshot: app.screenshot())
        desktop.name = "Desktop opened from VNC link"
        desktop.lifetime = .keepAlways
        add(desktop)
        try open("vnc://other.invalid")
        XCTAssertTrue(app.buttons["review-connect"].waitForExistence(timeout: 5))
        XCTAssertTrue(app.staticTexts["Connecting will end your current session."].exists)
        app.buttons["Cancel"].tap()
        XCTAssertTrue(hotkeys.waitForExistence(timeout: 5))

        // Switch to the same fixture using a distinct Keychain identity.
        try open("vnc://127.0.0.1:\(port)")
        waitForHost("127.0.0.1:\(port)")
        connect()
        XCTAssertTrue(hotkeys.waitForExistence(timeout: 15))
        dismissFixturePasswordPrompt(in: app)
        hotkeys.tap()
        app.buttons["Disconnect"].tap()
        XCTAssertTrue(app.buttons["Add Computer"].waitForExistence(timeout: 10))
        XCTAssertTrue(app.buttons.matching(NSPredicate(format: "label == %@ AND value == %@",
                                                      "127.0.0.1", "127.0.0.1:\(port)")).firstMatch.exists)
    }
}


@MainActor
func dismissFixturePasswordPrompt(in app: XCUIApplication) {
    // The system may present its password manager over the desktop after login.
    let owners = [app, XCUIApplication(bundleIdentifier: "com.apple.springboard"),
                  XCUIApplication(bundleIdentifier: "com.apple.SafariViewService")]
    let deadline = Date.now.addingTimeInterval(8)
    repeat {
        for owner in owners where owner.state != .notRunning {
            let dismiss = owner.buttons["Not Now"]
            guard dismiss.exists && dismiss.isHittable else { continue }
            // Tapping the transient SafariViewService element directly can
            // activate Safari after the system sheet has already disappeared.
            let frame = dismiss.frame
            guard !frame.isEmpty else { continue }
            let origin = app.coordinate(withNormalizedOffset: .zero)
            origin.withOffset(CGVector(dx: frame.midX - app.frame.minX,
                                       dy: frame.midY - app.frame.minY)).tap()
            // A tap during the sheet animation can leave the dialog on screen.
            if dismiss.waitForNonExistence(timeout: 1) { return }
            // On a multi-display simulator the password service can live on a
            // different screen from the coordinate's default event target.
            if dismiss.exists && dismiss.isHittable {
                dismiss.tap()
                if dismiss.waitForNonExistence(timeout: 1) {
                    if app.state != .runningForeground { app.activate() }
                    return
                }
            }
        }
        RunLoop.current.run(until: Date.now.addingTimeInterval(0.15))
    } while Date.now < deadline
}
