import Testing
@testable import VNC

@Suite(.serialized)
struct SavedPasswordTests {
    private let endpoint = Endpoint("saved-password-test.invalid:5999")!

    @Test func savedPasswordIsLoadedBackPerAccount() {
        defer { SavedPassword.remove(for: endpoint, username: "ada") }

        SavedPassword.save("first", for: endpoint, username: "ada")
        SavedPassword.save("second", for: endpoint, username: "ada")

        #expect(SavedPassword.load(for: endpoint, username: "ada") == "second")
        #expect(SavedPassword.load(for: endpoint, username: "grace") == nil)
    }

    @Test func removedPasswordIsGone() {
        SavedPassword.save("secret", for: endpoint, username: "ada")
        SavedPassword.remove(for: endpoint, username: "ada")

        #expect(SavedPassword.load(for: endpoint, username: "ada") == nil)
    }
}
