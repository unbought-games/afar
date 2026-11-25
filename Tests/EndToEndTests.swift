import AfarCore
import CoreGraphics
import Foundation
import Testing
@testable import VNC

private let environment = ProcessInfo.processInfo.environment

@MainActor
@Suite(.enabled(if: environment["VNC_E2E_PORT"] != nil), .serialized)
struct EndToEndTests {
    private func checkConnection(port: String, method: DesktopLoginMethod, username: String = "",
                                 password: String, expectedSize: CGSize?) async throws {
        let host = environment["VNC_E2E_HOST"] ?? "localhost"
        let endpoint = try #require(Endpoint("\(host):\(port)"))
        let session = try #require(RustDesktopConnection(endpoint: endpoint))
        defer { session.close() }
        var signedIn = false
        var receivedFrame = false
        var closed = false
        let observation = Task {
            await session.observe { update in
                switch update {
                case let .login(_, offered):
                    #expect(method == offered)
                    signedIn = session.confirm(offered, username: username, password: password)
                case let .frame(image):
                    #expect(CGSize(width: image.image.width, height: image.image.height) == expectedSize)
                    receivedFrame = true
                    session.close()
                case let .failure(code, report) where code == AFAR_CLOSED:
                    #expect(signedIn, "Connection ended before sign-in: \(report.message)")
                    #expect(!report.diagnostic.isEmpty)
                    closed = true
                case let .status(code, reason) where code == AFAR_CLOSED:
                    #expect(signedIn, "Connection ended before sign-in: \(reason)")
                    #expect(!reason.isEmpty)
                    closed = true
                default: break
                }
            }
        }
        defer { observation.cancel() }
        let limit = ContinuousClock.now + .seconds(15)
        while !closed && !receivedFrame && ContinuousClock.now < limit {
            try await Task.sleep(for: .milliseconds(50))
        }
        #expect(signedIn)
        #expect(receivedFrame == (expectedSize != nil))
        #expect(closed == (expectedSize == nil))
    }

    @Test(arguments: [true, false])
    func screenSharingPassword(accepted: Bool) async throws {
        try await checkConnection(port: try #require(environment["VNC_E2E_PORT"]), method: .vncPassword,
                                  password: accepted ? try #require(environment["VNC_E2E_PASSWORD"]) : "wrong",
                                  expectedSize: accepted ? CGSize(width: 1024, height: 768) : nil)
    }

    @Test(arguments: [true, false])
    func accountLogin(accepted: Bool) async throws {
        try await checkConnection(port: try #require(environment["VNC_E2E_ARD_PORT"]), method: .appleAccount,
                                  username: try #require(environment["VNC_E2E_ARD_USERNAME"]),
                                  password: accepted ? try #require(environment["VNC_E2E_ARD_PASSWORD"]) : "wrong",
                                  expectedSize: accepted ? CGSize(width: 64, height: 64) : nil)
    }
}
