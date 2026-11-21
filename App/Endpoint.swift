import Foundation

struct Endpoint: Equatable, Sendable {
    static let defaultPort: UInt16 = 5900

    let host: String
    let port: UInt16

    /// Accepts `host`, `host:port`, and `vnc://host[:port]`.
    init?(_ input: String) {
        let trimmed = input.trimmingCharacters(in: .whitespacesAndNewlines)
        let withScheme = trimmed.contains("://") ? trimmed : "vnc://\(trimmed)"

        guard let components = URLComponents(string: withScheme),
              components.scheme?.lowercased() == "vnc",
              let host = components.host, !host.isEmpty else {
            return nil
        }

        if let port = components.port {
            guard let port = UInt16(exactly: port), port > 0 else { return nil }
            self.port = port
        } else {
            self.port = Self.defaultPort
        }

        self.host = host.trimmingCharacters(in: CharacterSet(charactersIn: "[]"))
    }
}
