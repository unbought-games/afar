import Testing
@testable import VNC

@Suite(.serialized)
struct SavedPasswordTests {
    private let endpoint = Endpoint("saved-password-test.invalid:5999")!

    @Test func savedPasswordIsLoadedBackPerAccount() throws {
        defer { try? SavedPassword.remove(for: endpoint, username: "ada") }

        try SavedPassword.save("first", for: endpoint, username: "ada")
        try SavedPassword.save("second", for: endpoint, username: "ada")

        #expect(SavedPassword.load(for: endpoint, username: "ada") == "second")
        #expect(SavedPassword.load(for: endpoint, username: "grace") == nil)
    }

    @Test func removedPasswordIsGone() throws {
        try SavedPassword.save("secret", for: endpoint, username: "ada")
        try SavedPassword.remove(for: endpoint, username: "ada")

        #expect(SavedPassword.load(for: endpoint, username: "ada") == nil)
    }
}
