import XCTest

@MainActor
final class SavedComputerTests: XCTestCase {
    private let app = XCUIApplication()
    private let home = "Home Mac"
    private let studio = "Recording studio · Editing workstation by the window"

    private func shot(_ name: String) {
        let attachment = XCTAttachment(screenshot: app.screenshot())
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

    private func signIn(password: String, save: Bool) {
        let toggle = app.switches["Save password"].firstMatch
        XCTAssertTrue(toggle.waitForExistence(timeout: 10))
        XCTAssertEqual(toggle.value as? String, "0")
        if save {
            // XCTest exposes the entire Form row as a switch. Its control is
            // at the trailing edge; the center can be empty space.
            toggle.coordinate(withNormalizedOffset: CGVector(dx: 0.93, dy: 0.5)).tap()
            XCTAssertEqual(toggle.value as? String, "1")
        }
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
        tap(app.buttons["Save"])
        tap(app.buttons[home])
        signIn(password: "fixture-only", save: true)
        relaunchFromDesktop()

        XCUIDevice.shared.system.open(try XCTUnwrap(URL(string: "vnc://localhost:\(legacy)")))
        tap(app.buttons["review-connect"])
        input(app.textFields["Username"], "studio")
        signIn(password: "studio-test", save: false)
        relaunchFromDesktop()
        tap(app.buttons["Edit localhost"])
        input(app.descendants(matching: .any)["Computer name"].firstMatch, studio)
        tap(app.buttons["Save"])

        app.terminate()
        app.launch()
        XCTAssertTrue(app.buttons[studio].waitForExistence(timeout: 15))
        XCTAssertEqual(app.buttons[studio].value as? String, "localhost:\(legacy)")
        shot("02 Computers")
        tap(app.buttons[studio])
        signIn(password: "studio-test", save: false)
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
        forgetComputer()
        XCTAssertTrue(app.staticTexts["Add your first computer"].exists)
    }
}
