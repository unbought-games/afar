import Foundation
import Security

/// Passwords belong to a canonical endpoint and its case-sensitive login.
enum SavedPassword {
    struct Failure: LocalizedError {
        let operation: String
        let status: OSStatus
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
            let added = SecItemAdd(query.merging(attributes) { _, new in new } as CFDictionary, nil)
            guard added == errSecSuccess else { throw Failure(operation: "SecItemAdd", status: added) }
        } else if status != errSecSuccess { throw Failure(operation: "SecItemUpdate", status: status) }
    }

    static func remove(for endpoint: Endpoint, username: String) throws {
        try delete(item(endpoint, username))
    }

    // Earlier releases used this app's Internet Password class exclusively for
    // automatic VNC saves. Those items can span more hosts than the last address.
    #if os(iOS)
    static func removeLegacyPasswords() throws {
        try delete([kSecClass: kSecClassInternetPassword])
    }

    #endif

    private static func delete(_ query: [CFString: Any]) throws {
        let status = SecItemDelete(query as CFDictionary)
        guard status == errSecSuccess || status == errSecItemNotFound else { throw Failure(operation: "SecItemDelete", status: status) }
    }

    private static func item(_ endpoint: Endpoint, _ username: String) -> [CFString: Any] {
        #if os(macOS)
        var service = "com.ethanmick.afar.mac.login/"
        #if DEBUG
        if let id = ProcessInfo.processInfo.environment["AFAR_TEST_LIBRARY"], UUID(uuidString: id) != nil {
            service += id + "/"
        }
        #endif
        #else
        let service = "com.ethanmick.vnc.login/"
        #endif
        return [kSecClass: kSecClassGenericPassword,
         kSecAttrService: service + endpoint.address,
         kSecAttrAccount: username]
    }
}
