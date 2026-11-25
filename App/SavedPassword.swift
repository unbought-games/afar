import Foundation
import Security

/// Passwords belong to a canonical endpoint and its case-sensitive login.
enum SavedPassword {
    struct Failure: LocalizedError {
        var errorDescription: String? { "Afar couldn’t update Keychain. Unlock this device and try again." }
    }

    static func load(for endpoint: Endpoint, username: String) -> String? {
        var query = item(endpoint, username)
        query[kSecReturnData] = true
        var result: CFTypeRef?
        guard SecItemCopyMatching(query as CFDictionary, &result) == errSecSuccess,
              let data = result as? Data else { return nil }
        return String(data: data, encoding: .utf8)
    }

    static func save(_ password: String, for endpoint: Endpoint, username: String) throws {
        let query = item(endpoint, username)
        let attributes: [CFString: Any] = [
            kSecValueData: Data(password.utf8),
            kSecAttrAccessible: kSecAttrAccessibleWhenUnlockedThisDeviceOnly,
        ]
        let status = SecItemUpdate(query as CFDictionary, attributes as CFDictionary)
        if status == errSecItemNotFound {
            guard SecItemAdd(query.merging(attributes) { _, new in new } as CFDictionary, nil) == errSecSuccess
            else { throw Failure() }
        } else if status != errSecSuccess { throw Failure() }
    }

    static func remove(for endpoint: Endpoint, username: String) throws {
        try delete(item(endpoint, username))
    }

    // Earlier releases used this app's Internet Password class exclusively for
    // automatic VNC saves. Those items can span more hosts than the last address.
    static func removeLegacyPasswords() throws {
        try delete([kSecClass: kSecClassInternetPassword])
    }

    private static func delete(_ query: [CFString: Any]) throws {
        let status = SecItemDelete(query as CFDictionary)
        guard status == errSecSuccess || status == errSecItemNotFound else { throw Failure() }
    }

    private static func item(_ endpoint: Endpoint, _ username: String) -> [CFString: Any] {
        [kSecClass: kSecClassGenericPassword,
         kSecAttrService: "com.ethanmick.vnc.login/" + endpoint.address,
         kSecAttrAccount: username]
    }
}
