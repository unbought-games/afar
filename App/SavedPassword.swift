import Foundation
import Security

/// Keychain storage for the password of one account on one server.
enum SavedPassword {
    static func load(for endpoint: Endpoint, username: String) -> String? {
        var query = item(endpoint, username)
        query[kSecReturnData] = true

        var result: CFTypeRef?
        guard SecItemCopyMatching(query as CFDictionary, &result) == errSecSuccess,
              let data = result as? Data else {
            return nil
        }
        return String(data: data, encoding: .utf8)
    }

    static func save(_ password: String, for endpoint: Endpoint, username: String) {
        remove(for: endpoint, username: username)

        var item = item(endpoint, username)
        item[kSecValueData] = Data(password.utf8)
        SecItemAdd(item as CFDictionary, nil)
    }

    static func remove(for endpoint: Endpoint, username: String) {
        SecItemDelete(item(endpoint, username) as CFDictionary)
    }

    private static func item(_ endpoint: Endpoint, _ username: String) -> [CFString: Any] {
        [
            kSecClass: kSecClassInternetPassword,
            kSecAttrServer: endpoint.host,
            kSecAttrPort: Int(endpoint.port),
            kSecAttrAccount: username,
        ]
    }
}
