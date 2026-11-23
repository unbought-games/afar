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
        XCTAssertTrue(app.staticTexts["Invalid VNC Link"].waitForExistence(timeout: 10))
        app.buttons["Done"].tap()

        try open("vnc://first.invalid:5901")
        let host = app.textFields["review-host"]
        waitForHost("first.invalid:5901")
        let password = app.secureTextFields["review-password"]
        password.tap()
        password.typeText("private")
        host.tap()
        host.typeText("0")
        XCTAssertTrue([nil, "", "Password"].contains(password.value as? String))
        password.tap()
        password.typeText("private")
        try open("vnc://second.invalid:5902")
        waitForHost("second.invalid:5902")
        XCTAssertTrue([nil, "", "Password"].contains(password.value as? String))
        app.buttons["Cancel"].tap()
        XCTAssertTrue(app.textFields["host"].waitForExistence(timeout: 5))
        XCTAssertNotEqual(app.textFields["host"].value as? String, "second.invalid:5902")
    }

    func testLinkConnectsAndCancelKeepsDesktop() throws {
        let env = ProcessInfo.processInfo.environment
        guard let port = env["VNC_E2E_PORT"] else { throw XCTSkip("Run with e2e/test.sh for a live desktop.") }
        let secret = try XCTUnwrap(env["VNC_E2E_PASSWORD"])
        app.terminate()
        try open("vnc://localhost:\(port)")
        waitForHost("localhost:\(port)")
        // x11vnc uses only a password. A previous Mac test may have persisted an account.
        let user = app.textFields["review-username"]
        if let account = user.value as? String, !account.isEmpty, account != user.placeholderValue {
            user.tap()
            user.typeText(String(repeating: XCUIKeyboardKey.delete.rawValue, count: account.count))
        }
        let password = app.secureTextFields["review-password"]
        if [nil, "", "Password"].contains(password.value as? String) {
            password.tap()
            password.typeText(secret)
        }
        app.buttons["review-connect"].tap()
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
        XCTAssertEqual(app.buttons["review-connect"].label, "Disconnect and Connect")
        app.buttons["Cancel"].tap()
        XCTAssertTrue(hotkeys.waitForExistence(timeout: 5))

        // Switch to the same fixture using a distinct Keychain identity.
        try open("vnc://127.0.0.1:\(port)")
        waitForHost("127.0.0.1:\(port)")
        if [nil, "", "Password"].contains(password.value as? String) {
            password.tap()
            password.typeText(secret)
        }
        app.buttons["review-connect"].tap()
        XCTAssertTrue(hotkeys.waitForExistence(timeout: 15))
        dismissFixturePasswordPrompt(in: app)
        hotkeys.tap()
        app.buttons["Disconnect"].tap()
        XCTAssertTrue(app.textFields["host"].waitForExistence(timeout: 10))
        XCTAssertEqual(app.textFields["host"].value as? String, "127.0.0.1:\(port)")
    }
}


@MainActor
func dismissFixturePasswordPrompt(in app: XCUIApplication) {
    // The system may present its password manager over the desktop after login.
    let owners = [app, XCUIApplication(bundleIdentifier: "com.apple.springboard"),
                  XCUIApplication(bundleIdentifier: "com.apple.SafariViewService")]
    let deadline = Date.now.addingTimeInterval(4)
    repeat {
        for owner in owners where owner.state != .notRunning {
            let dismiss = owner.buttons["Not Now"]
            guard dismiss.exists && dismiss.isHittable else { continue }
            dismiss.tap()
            _ = XCTWaiter.wait(for: [XCTNSPredicateExpectation(predicate: NSPredicate(format: "exists == false"), object: dismiss)], timeout: 5)
            return
        }
        RunLoop.current.run(until: Date.now.addingTimeInterval(0.15))
    } while Date.now < deadline
}
