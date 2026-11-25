import Foundation
import Security
import Testing
@testable import VNC

@MainActor
@Suite(.serialized)
struct ComputerLibraryTests {
    private func defaults() -> UserDefaults {
        UserDefaults(suiteName: "afar.tests." + UUID().uuidString)!
    }

    @Test func migratesLastComputerAndRemovesAllAutomaticPasswordsOnce() throws {
        let defaults = defaults()
        defaults.set("VNC://HOME.invalid:5900", forKey: "host")
        defaults.set("ada", forKey: "username")
        let items = ["home.invalid", "older.invalid"].map { host -> [CFString: Any] in
            [kSecClass: kSecClassInternetPassword, kSecAttrServer: host,
             kSecAttrPort: 5900, kSecAttrAccount: "ada"]
        }
        for item in items {
            SecItemDelete(item as CFDictionary)
            #expect(SecItemAdd(item.merging([kSecValueData: Data("fixture".utf8)]) { _, new in new } as CFDictionary, nil) == errSecSuccess)
        }
        let library = ComputerLibrary(defaults: defaults)
        let home = try #require(library.computers.first)
        #expect(home.endpoint == Endpoint("home.invalid"))
        #expect(home.username == "ada")
        #expect(home.hostKey == nil && !home.savesPassword)
        for item in items {
            #expect(SecItemCopyMatching(item as CFDictionary, nil) == errSecItemNotFound)
        }
        #expect(defaults.object(forKey: "host") == nil)
        #expect(ComputerLibrary(defaults: defaults).computers == [home])
        try library.forget(home)
        #expect(ComputerLibrary(defaults: defaults).computers.isEmpty)
    }

    @Test func scopedEditsAndDeletionSurviveRelaunch() throws {
        let defaults = defaults()
        defaults.set(true, forKey: "removedAutomaticPasswords.v1")
        var library = ComputerLibrary(defaults: defaults)
        let endpoint = Endpoint("library-test.invalid:5941")!
        let otherEndpoint = Endpoint("library-test.invalid:5942")!
        var first = SavedComputer(endpoint: endpoint, name: "Home", username: "ada")
        first.savesPassword = true
        first.hostKey = "first key"
        var other = SavedComputer(endpoint: otherEndpoint, name: "Studio", username: "ada")
        other.savesPassword = true
        try library.save(first, replacing: nil, password: "one")
        try library.save(other, replacing: nil, password: "two")
        defer { try? SavedPassword.remove(for: otherEndpoint, username: "ada") }

        let renamed = first.edited(name: "Home Mac", endpoint: endpoint, username: "ada", savesPassword: true)
        try library.save(renamed, replacing: first)
        #expect(renamed.hostKey == first.hostKey && renamed.savesPassword)
        #expect(SavedPassword.load(for: endpoint, username: "ada") == "one")
        #expect(throws: ComputerLibrary.Conflict.self) { try library.forget(first) }

        let newAccount = renamed.edited(name: "Home Mac", endpoint: endpoint, username: "grace", savesPassword: true)
        try library.save(newAccount, replacing: renamed)
        #expect(!newAccount.savesPassword && newAccount.hostKey == first.hostKey)
        #expect(SavedPassword.load(for: endpoint, username: "ada") == nil)
        #expect(SavedPassword.load(for: endpoint, username: "grace") == nil)
        let optIn = newAccount.edited(name: newAccount.name, endpoint: endpoint, username: "grace",
                                      savesPassword: true, hasNewPassword: true)
        try library.save(optIn, replacing: newAccount, password: "three")
        let optedOut = optIn.edited(name: optIn.name, endpoint: endpoint, username: "grace", savesPassword: false)
        try library.save(optedOut, replacing: optIn)
        #expect(SavedPassword.load(for: endpoint, username: "grace") == nil)
        try library.save(optIn, replacing: optedOut, password: "four")

        let collision = optIn.edited(name: optIn.name, endpoint: otherEndpoint, username: "grace", savesPassword: true)
        #expect(throws: ComputerLibrary.Conflict.self) { try library.save(collision, replacing: optIn) }
        let moved = optIn.edited(name: optIn.name, endpoint: Endpoint("moved.invalid")!, username: "grace",
                                 savesPassword: true, hasNewPassword: true)
        try library.save(moved, replacing: optIn, password: "new destination")
        #expect(moved.hostKey == nil && moved.savesPassword)
        #expect(SavedPassword.load(for: endpoint, username: "grace") == nil)
        #expect(SavedPassword.load(for: moved.endpoint, username: "grace") == "new destination")
        library = ComputerLibrary(defaults: defaults)
        #expect(library.computers == [moved, other])
        try library.forget(moved)
        #expect(SavedPassword.load(for: otherEndpoint, username: "ada") == "two")
        try library.forget(other)
        #expect(SavedPassword.load(for: otherEndpoint, username: "ada") == nil)
        #expect(ComputerLibrary(defaults: defaults).computers.isEmpty)
    }
}
