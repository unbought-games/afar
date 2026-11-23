import XCTest

@MainActor
final class WatchDesktopTests: XCTestCase {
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
