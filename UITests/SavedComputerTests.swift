import XCTest

@MainActor
final class SavedComputerTests: XCTestCase {
    private let app = XCUIApplication()
    private let home = "Home Mac"
    private let studio = "Recording studio · Editing workstation by the window"

    private func shot(_ name: String) {
        let attachment = XCTAttachment(screenshot: XCUIScreen.main.screenshot())
        attachment.name = name
        attachment.lifetime = .keepAlways
        add(attachment)
    }

    private func tap(_ element: XCUIElement) {
        XCTAssertTrue(element.exists || element.waitForExistence(timeout: 10), element.description)
        if !element.isHittable { app.swipeUp() }
        element.tap()
    }

    private func forgetComputer() {
        let forget = app.buttons["Forget Computer"]
        let form = app.collectionViews.firstMatch
        for _ in 0..<4 where !forget.exists || !forget.isHittable {
            if form.exists { form.swipeUp() } else { app.swipeUp() }
        }
        tap(forget)
        tap(app.buttons["Forget"])
    }

    private func input(_ field: XCUIElement, _ value: String) {
        tap(field)
        field.typeText(value)
    }

    private func desktop() {
        XCTAssertTrue(app.descendants(matching: .any)["Remote desktop"].waitForExistence(timeout: 20), app.debugDescription)
    }

    private func relaunchFromDesktop() {
        desktop()
        app.terminate()
        app.launch()
        XCTAssertTrue(app.buttons["Add Computer"].waitForExistence(timeout: 15))
    }

    private func enablePasswordSaving() {
        let toggle = app.switches["Save password"].firstMatch
        if !toggle.isHittable { app.collectionViews.firstMatch.swipeUp() }
        XCTAssertEqual(toggle.value as? String, "0")
        toggle.coordinate(withNormalizedOffset: CGVector(dx: 0.93, dy: 0.5)).tap()
        XCTAssertEqual(toggle.value as? String, "1")
    }

    private func signIn(password: String, save: Bool) {
        let toggle = app.switches["Save password"].firstMatch
        XCTAssertTrue(toggle.waitForExistence(timeout: 10))
        XCTAssertEqual(toggle.value as? String, "0")
        if save { enablePasswordSaving() }
        let field = app.secureTextFields["Password"]
        XCTAssertTrue([field.placeholderValue, "", nil].contains(field.value as? String))
        input(field, password)
        tap(app.buttons["Sign In"])
    }

    func testTwoComputersAndIdentityChanges() throws {
        let env = ProcessInfo.processInfo.environment
        guard let port = env["AFAR_SAVED_MEDIA_PORT"], let legacy = env["AFAR_SAVED_LEGACY_PORT"]
        else { throw XCTSkip("Requires a fresh saved-computers fixture and a disposable simulator.") }
        continueAfterFailure = false
        app.launch()
        XCTAssertTrue(app.staticTexts["Add your first computer"].waitForExistence(timeout: 15))
        shot("01 Empty")
        tap(app.buttons["Add Computer"])
        input(app.descendants(matching: .any)["Computer name"].firstMatch, home)
        input(app.textFields["host"], "127.0.0.1:\(port)")
        input(app.textFields["Username"], "afar")
        enablePasswordSaving()
        input(app.secureTextFields["Password"], "fixture-only")
        tap(app.buttons["Save"])
        app.terminate()
        app.launch()
        tap(app.descendants(matching: .any)["launch-animation"].firstMatch)
        tap(app.buttons[home])
        let trust = app.buttons["Sign In"]
        XCTAssertTrue(trust.waitForExistence(timeout: 10))
        XCTAssertEqual(trust.label, "Trust and Sign In")
        XCTAssertTrue(trust.isEnabled)
        tap(trust)
        relaunchFromDesktop()

        XCUIDevice.shared.system.open(try XCTUnwrap(URL(string: "vnc://localhost:\(legacy)")))
        tap(app.buttons["review-connect"])
        input(app.textFields["Username"], "studio")
        signIn(password: "studio-test", save: false)
        relaunchFromDesktop()
        tap(app.buttons["Edit localhost"])
        input(app.descendants(matching: .any)["Computer name"].firstMatch, studio)
        enablePasswordSaving()
        input(app.secureTextFields["Password"], "studio-test")
        tap(app.buttons["Save"])

        app.terminate()
        app.launch()
        XCTAssertTrue(app.buttons[studio].waitForExistence(timeout: 15))
        XCTAssertEqual(app.buttons[studio].value as? String, "localhost:\(legacy)")
        shot("02 Computers")
        tap(app.buttons[studio])
        tap(app.buttons["Sign In"]) // Legacy peers still require explicit sign-in with the saved login.
        relaunchFromDesktop()
        tap(app.buttons["Edit " + studio])
        XCTAssertTrue(app.navigationBars["Edit computer"].waitForExistence(timeout: 8))
        shot("03 Edit")
        forgetComputer()
        XCTAssertFalse(app.buttons[studio].exists)
        tap(app.buttons[home])
        relaunchFromDesktop() // A single tap reached the pinned desktop.

        // A link to the saved endpoint has exactly the same trust boundary as its row.
        XCUIDevice.shared.system.open(try XCTUnwrap(URL(string: "vnc://127.0.0.1:\(port)")))
        XCTAssertTrue(app.staticTexts[home].waitForExistence(timeout: 10))
        tap(app.buttons["review-connect"])
        XCTAssertTrue(app.staticTexts["Host key changed"].waitForExistence(timeout: 10))
        XCTAssertFalse(app.secureTextFields["Password"].exists)
        shot("04 Host key changed")
        tap(app.buttons["Cancel Connection"])
        tap(app.buttons[home])
        relaunchFromDesktop() // Cancel preserved the original pin and password.

        tap(app.buttons[home])
        tap(app.buttons["Replace Trusted Key…"])
        tap(app.buttons["Replace Key"])
        signIn(password: "fixture-only", save: true)
        relaunchFromDesktop()
        tap(app.buttons[home])
        XCTAssertTrue(app.staticTexts["Identity unavailable"].waitForExistence(timeout: 10))
        XCTAssertFalse(app.buttons["Replace Trusted Key…"].exists)
        XCTAssertFalse(app.secureTextFields["Password"].exists)
        tap(app.buttons["Cancel Connection"])
        tap(app.buttons["Edit " + home])
        let storage = app.switches["Save password"].firstMatch
        XCTAssertEqual(storage.value as? String, "1")
        storage.coordinate(withNormalizedOffset: CGVector(dx: 0.93, dy: 0.5)).tap()
        XCTAssertEqual(storage.value as? String, "0")
        tap(app.buttons["Save"])
        tap(app.buttons[home])
        let password = app.secureTextFields["Password"]
        XCTAssertTrue(password.waitForExistence(timeout: 10))
        XCTAssertTrue([password.placeholderValue, "", nil].contains(password.value as? String))
        tap(app.buttons["Cancel"])
        tap(app.buttons["Edit " + home])
        enablePasswordSaving()
        input(app.secureTextFields["Password"], "wrong-fixture-password")
        tap(app.buttons["Save"])
        dismissFixturePasswordPrompt(in: app)
        tap(app.buttons[home]) // Reject the automatic login for a trusted computer.
        let message = "The Mac rejected the password for this account. Check the username and password and try again."
        let diagnostic = app.staticTexts.matching(NSPredicate(format: "label CONTAINS %@", "MAC-PASSWORD-REJECTED")).firstMatch
        XCTAssertTrue(app.staticTexts[message].waitForExistence(timeout: 10))
        XCTAssertFalse(diagnostic.exists)
        XCTAssertTrue(app.navigationBars["Sign in"].exists)
        XCTAssertTrue(app.secureTextFields["Password"].exists)
        XCTAssertFalse(app.buttons["Add Computer"].exists)
        dismissFixturePasswordPrompt(in: app)
        shot("05 Password rejected")
        XCUIDevice.shared.orientation = .landscapeLeft
        let landscape = NSPredicate { _, _ in
            MainActor.assumeIsolated { self.app.frame.width > self.app.frame.height }
        }
        wait(for: [expectation(for: landscape, evaluatedWith: app)], timeout: 5)
        XCTAssertTrue(app.staticTexts[message].isHittable)
        XCTAssertTrue(password.isHittable)
        XCTAssertLessThanOrEqual(password.frame.maxY, app.frame.maxY)
        shot("05 Landscape password rejected")
        XCUIDevice.shared.orientation = .portrait
        tap(app.buttons["error-details"])
        XCTAssertTrue(diagnostic.waitForExistence(timeout: 5))
        XCTAssertTrue(diagnostic.label.contains("empty type-2 reply"))
        shot("06 Sign-in error details")
        tap(app.buttons["Copy details"])
        XCTAssertTrue(app.buttons["Copied"].exists)
        tap(app.buttons["Done"])
        XCTAssertTrue(diagnostic.waitForNonExistence(timeout: 5))
        XCTAssertEqual(app.switches["Save password"].firstMatch.value as? String, "1")
        XCTAssertTrue([password.placeholderValue, "", nil].contains(password.value as? String))
        input(password, "fixture-only")
        tap(app.buttons["Sign In"])
        dismissFixturePasswordPrompt(in: app)
        relaunchFromDesktop()
        tap(app.buttons[home])
        relaunchFromDesktop() // The corrected Keychain password works on the next visit.
        tap(app.buttons["Edit " + home])
        forgetComputer()
        XCTAssertTrue(app.staticTexts["Add your first computer"].exists)
    }
}
