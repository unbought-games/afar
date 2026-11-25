import AfarCore
import Foundation

enum EndpointError: Error {
    case invalidAddress, embeddedCredentials, unsupportedOptions

    var message: String {
        switch self {
        case .invalidAddress: "Enter a host name or IP address with an optional port."
        case .embeddedCredentials: "Enter credentials in Afar’s login fields."
        case .unsupportedOptions: "Use a VNC link containing only a host and an optional port."
        }
    }
}

struct Endpoint: Codable, Equatable, Sendable {
    let host: String
    let port: UInt16

    init?(_ input: String) {
        guard let endpoint = try? Self.parse(input).get() else { return nil }
        self = endpoint
    }

    private init(host: String, port: UInt16) {
        self.host = host
        self.port = port
    }

    static func parse(_ input: String, requireScheme: Bool = false) -> Result<Self, EndpointError> {
        var text = input
        let result = text.withUTF8 { afar_parse_endpoint($0.baseAddress, $0.count, requireScheme) }
        guard let host = result.host else {
            switch Int(result.error) {
            case AFAR_EMBEDDED_CREDENTIALS: return .failure(.embeddedCredentials)
            case AFAR_UNSUPPORTED_OPTIONS: return .failure(.unsupportedOptions)
            default: return .failure(.invalidAddress)
            }
        }
        defer { afar_free_host(host) }
        return .success(Self(host: String(cString: host), port: result.port))
    }

    var address: String {
        let name = host.contains(":") ? "[\(host.replacingOccurrences(of: "%", with: "%25"))]" : host
        return port == 5900 ? name : "\(name):\(port)"
    }
}
