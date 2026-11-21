import Testing
@testable import VNC

struct EndpointTests {
    @Test(arguments: [
        ("mini.forest-tetra.ts.net", "mini.forest-tetra.ts.net", 5900),
        ("vnc://mini.forest-tetra.ts.net", "mini.forest-tetra.ts.net", 5900),
        ("vnc://localhost:5901", "localhost", 5901),
        ("  192.168.1.20:5902\n", "192.168.1.20", 5902),
        ("[::1]:5901", "::1", 5901),
    ])
    func parses(input: String, host: String, port: UInt16) throws {
        let endpoint = try #require(Endpoint(input))
        #expect(endpoint.host == host)
        #expect(endpoint.port == port)
    }

    @Test(arguments: ["", "   ", "http://example.com", "host:0", "host:70000"])
    func rejects(input: String) {
        #expect(Endpoint(input) == nil)
    }
}
