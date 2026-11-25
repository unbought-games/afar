import Foundation
import SwiftUI

struct SavedComputer: Codable, Equatable, Identifiable {
    let id: UUID
    var name: String
    var endpoint: Endpoint
    var username: String
    var savesPassword = false
    var hostKey: String?
    var importedLastAddress: Bool?

    init(endpoint: Endpoint, name: String = "", username: String = "") {
        id = UUID()
        self.endpoint = endpoint
        self.name = name
        self.username = username
    }

    var title: String { name.isEmpty ? endpoint.host : name }

    func edited(name: String, endpoint: Endpoint, username: String, savesPassword: Bool,
                hasNewPassword: Bool = false) -> Self {
        var next = self
        next.name = name.trimmingCharacters(in: .whitespacesAndNewlines)
        next.endpoint = endpoint
        next.username = username
        next.savesPassword = savesPassword && (hasNewPassword || (self.endpoint == endpoint && self.username == username))
        if hasNewPassword { next.importedLastAddress = nil }
        if self.endpoint != endpoint { next.hostKey = nil }
        return next
    }
}

@MainActor
final class ComputerLibrary: ObservableObject {
    @Published private(set) var computers: [SavedComputer]
    @Published var storageError: AfarErrorReport?
    private var canReadLibrary = true
    private let defaults: UserDefaults
    private let libraryKey: String

    init(defaults: UserDefaults = .standard, libraryKey: String = "savedComputers.v1") {
        self.libraryKey = libraryKey
        self.defaults = defaults
        if let data = defaults.data(forKey: libraryKey) {
            do { computers = try JSONDecoder().decode([SavedComputer].self, from: data) }
            catch {
                computers = []
                canReadLibrary = false
                storageError = AfarErrorReport(message: Conflict.unreadable.localizedDescription, diagnostic: "LIBRARY-DECODE · Decoding savedComputers.v1 failed · \(error)")
                return
            }
        } else {
            computers = []
            #if os(macOS)
            if libraryKey == "savedComputers.v1", let host = defaults.string(forKey: "lastMac"), let endpoint = Endpoint(host) {
                do {
                    try persist([SavedComputer(endpoint: endpoint)])
                    defaults.removeObject(forKey: "lastMac")
                } catch {
                    storageError = AfarErrorReport(message: error.localizedDescription, diagnostic: "LIBRARY-IMPORT-MAC · Importing the last Mac address · \(error)")
                }
            }
            #else
            if let host = defaults.string(forKey: "host"), let endpoint = Endpoint(host) {
                var imported = SavedComputer(endpoint: endpoint, username: defaults.string(forKey: "username") ?? "")
                imported.importedLastAddress = true
                do { try persist([imported]) }
                catch {
                    storageError = AfarErrorReport(message: error.localizedDescription, diagnostic: "LIBRARY-IMPORT-IOS · Importing the last computer · \(error)")
                    return
                }
            }
            #endif
        }
        #if os(iOS)
        migratePasswords()
        #endif
    }

    #if os(iOS)
    func migratePasswords() {
        guard canReadLibrary, !defaults.bool(forKey: "removedAutomaticPasswords.v1") else { return }
        do {
            try SavedPassword.removeLegacyPasswords()
            defaults.set(true, forKey: "removedAutomaticPasswords.v1")
            defaults.removeObject(forKey: "host")
            defaults.removeObject(forKey: "username")
            storageError = nil
        } catch {
            storageError = AfarErrorReport(message: error.localizedDescription, diagnostic: "LIBRARY-KEYCHAIN-MIGRATION · Removing legacy automatic passwords · \(error)")
        }
    }

    #endif

    func computer(at endpoint: Endpoint) -> SavedComputer? {
        computers.first { $0.endpoint == endpoint }
    }

    enum Conflict: LocalizedError {
        case duplicate, modified, unreadable
        var errorDescription: String? {
            switch self {
            case .unreadable: "Afar couldn’t read your saved computers. Reopen Afar before connecting."
            case .duplicate: "A computer with this address is already saved."
            case .modified: "This computer was edited or forgotten. Open it again from Computers."
            }
        }
    }

    func check(_ previous: SavedComputer?, for next: SavedComputer) throws {
        guard canReadLibrary else { throw Conflict.unreadable }
        guard computers.first(where: { $0.id == next.id }) == previous else { throw Conflict.modified }
        if let existing = computer(at: next.endpoint), existing.id != next.id { throw Conflict.duplicate }
    }

    /// Update Keychain before publishing the matching computer details.
    func save(_ next: SavedComputer, replacing previous: SavedComputer?, password: String? = nil) throws {
        try check(previous, for: next)
        let scopeChanged = previous?.endpoint != next.endpoint || previous?.username != next.username
        if next.savesPassword, let password {
            try SavedPassword.save(password, for: next.endpoint, username: next.username)
        } else if scopeChanged || next.savesPassword != previous?.savesPassword || next.hostKey != previous?.hostKey {
            // A new scope or a new opt-in must not adopt an orphaned item.
            try SavedPassword.remove(for: next.endpoint, username: next.username)
        }
        if scopeChanged, let previous, previous.savesPassword {
            do {
                try SavedPassword.remove(for: previous.endpoint, username: previous.username)
            } catch {
                if next.savesPassword { try SavedPassword.remove(for: next.endpoint, username: next.username) }
                throw error
            }
        }
        var updated = computers
        if let index = updated.firstIndex(where: { $0.id == next.id }) {
            updated[index] = next
        } else {
            updated.append(next)
        }
        try persist(updated)
    }

    func forget(_ computer: SavedComputer) throws {
        try check(computer, for: computer)
        try SavedPassword.remove(for: computer.endpoint, username: computer.username)
        try persist(computers.filter { $0.id != computer.id })
    }

    private func persist(_ updated: [SavedComputer]) throws {
        defaults.set(try JSONEncoder().encode(updated), forKey: libraryKey)
        computers = updated
    }
}
