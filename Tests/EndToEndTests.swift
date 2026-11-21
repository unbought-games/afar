import CoreGraphics
import Foundation
import Testing
@testable import VNC

private let environment = ProcessInfo.processInfo.environment

/// Runs against the server in `e2e/`. Use `e2e/test.sh`.
@MainActor
@Suite(.enabled(if: environment["VNC_E2E_PORT"] != nil), .serialized)
struct EndToEndTests {
    private func session(password: String) throws -> VNCSession {
        let endpoint = try #require(Endpoint("localhost:\(environment["VNC_E2E_PORT"] ?? "")"))
        return VNCSession(endpoint: endpoint, credentials: Credentials(username: "", password: password))
    }

    private func wait(for condition: () -> Bool) async throws {
        let deadline = ContinuousClock.now + .seconds(15)
        while !condition() {
            try #require(ContinuousClock.now < deadline, "timed out")
            try await Task.sleep(for: .milliseconds(50))
        }
    }

    @Test func connectsAndReceivesTheScreen() async throws {
        let session = try session(password: environment["VNC_E2E_PASSWORD"] ?? "")
        try await wait { session.status == .connected && session.framebufferSize != .zero }

        #expect(session.framebufferSize == CGSize(width: 1024, height: 768))
        #expect(session.pointer == CGPoint(x: 512, y: 384))

        var frame: CGImage?
        try await wait {
            frame = session.takeFrame()
            return frame != nil
        }
        #expect(frame?.width == 1024)

        session.disconnect()
        try await wait { session.status == .disconnected(reason: nil) }
    }

    @Test func typingChangesTheRemoteScreen() async throws {
        let session = try session(password: environment["VNC_E2E_PASSWORD"] ?? "")
        try await wait { session.status == .connected && session.takeFrame() != nil }

        // The terminal is static once drawn, so let pending updates drain first.
        try await Task.sleep(for: .seconds(1))
        _ = session.takeFrame()
        try await Task.sleep(for: .milliseconds(500))
        #expect(session.takeFrame() == nil)

        session.type("x")
        try await wait { session.takeFrame() != nil }

        session.press(.delete)
        try await wait { session.takeFrame() != nil }
        session.disconnect()
    }

    private func appleSession(password: String) throws -> VNCSession {
        let endpoint = try #require(Endpoint("localhost:\(environment["VNC_E2E_ARD_PORT"] ?? "")"))
        let username = environment["VNC_E2E_ARD_USERNAME"] ?? ""
        return VNCSession(endpoint: endpoint, credentials: Credentials(username: username, password: password))
    }

    @Test(arguments: 0..<5)
    func appleRemoteDesktopLoginSucceeds(attempt: Int) async throws {
        let session = try appleSession(password: environment["VNC_E2E_ARD_PASSWORD"] ?? "")
        try await wait { session.status != .connecting }

        #expect(session.status == .connected)
        session.disconnect()
    }

    @Test func appleRemoteDesktopRejectsAWrongPassword() async throws {
        let session = try appleSession(password: "wrong")
        try await wait { session.status != .connecting }

        #expect(session.status == .disconnected(
            reason: "Authentication failed. Security handshaking failed. Reason provided by the Server: Authentication or authorization failure"
        ))
    }

    @Test func wrongPasswordFailsWithAReason() async throws {
        let session = try session(password: "wrong")
        try await wait { session.status != .connecting }

        guard case .disconnected(let reason) = session.status else {
            Issue.record("expected a disconnect, got \(session.status)")
            return
        }
        #expect(reason != nil)
    }
}
