import Foundation

// Companion pairing (companion/routes.py, companion/pairing.py). Paired devices are
// chat-scoped API tokens: list and revoke them with `apiTokens()` / `deleteAPIToken(id:)`.

/// POST /api/companion/pair?format=json. `token` is shown once.
public struct CompanionPairing: Decodable, Sendable {
    public var host: String
    public var port: Int
    public var token: String
    public var tokenId: String
    /// LAN addresses the server found (or the configured COMPANION_BASE_URL host).
    public var hosts: [String]

    /// What the phone scans: `{"v":1,"host":…,"port":…,"token":…}` (pairing.py `pairing_payload`).
    public func payload(host: String? = nil) -> String {
        struct P: Encodable { var v = 1; var host: String; var port: Int; var token: String }
        let data = (try? JSONEncoder().encode(P(host: host ?? self.host, port: port, token: token))) ?? Data()
        return String(decoding: data, as: UTF8.self).replacingOccurrences(of: "\\/", with: "/")
    }
}

extension OdysseusClient {
    /// Admin only. Mints a chat-scoped token named "companion".
    public func pairCompanion() async throws -> CompanionPairing {
        try await send(request("api/companion/pair", method: "POST", query: [URLQueryItem(name: "format", value: "json")]))
    }

    /// True when `host:port` answers at all (any HTTP status), i.e. the server is reachable on that address.
    public func reachable(host: String, port: Int, timeout: TimeInterval = 2) async -> Bool {
        guard let url = URL(string: "http://\(host):\(port)/api/companion/ping") else { return false }
        var req = URLRequest(url: url, timeoutInterval: timeout)
        req.httpMethod = "GET"
        return (try? await URLSession.shared.data(for: req)) != nil
    }
}
