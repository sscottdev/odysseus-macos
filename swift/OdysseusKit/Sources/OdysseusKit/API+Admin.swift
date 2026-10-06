import Foundation

// Admin-side API used by Settings: users, model endpoints, provider sign-in,
// built-in tools, MCP servers, API tokens, webhooks, features, RAG docs,
// logs, backup and wipes. Mirrors static/js/admin.js; routes cited per call.

// MARK: - Users (routes/auth_routes.py:301-690)

public struct AdminUser: Decodable, Sendable, Identifiable {
    public var username: String
    public var isAdmin: Bool
    /// can_use_agent…, max_messages_per_day, allowed_models, allowed_models_restricted, block_all_models.
    public var privileges: [String: JSONValue]?
    public var id: String { username }
}

/// GET /api/auth/policy (core/auth.py:242)
public struct AuthPolicy: Decodable, Sendable {
    public var passwordMinLength: Int
    public var reservedUsernames: [String]?
    public var signupEnabled: Bool?
}

// MARK: - Model endpoints (routes/model_routes.py:1932-2690)

/// Row of GET /api/model-endpoints.
public struct EndpointConfig: Decodable, Sendable, Identifiable {
    public var id: String
    public var name: String
    public var baseUrl: String
    public var hasKey: Bool?
    public var apiKeyFingerprint: String?
    public var isEnabled: Bool
    /// The picker-visible models.
    public var models: [String]
    public var modelCount: Int?
    public var pickerRequiresPinning: Bool?
    public var pinnedModels: [String]?
    public var hiddenCount: Int?
    public var online: Bool
    /// online | empty | offline
    public var status: String?
    public var modelType: String?
    public var endpointKind: String?
    /// local | api
    public var category: String?
}

/// POST /api/model-endpoints and /api/model-endpoints/test replies.
public struct EndpointProbe: Decodable, Sendable {
    public var id: String?
    public var name: String?
    public var models: [String]?
    public var online: Bool?
    public var status: String?
    public var pingError: String?
    public var existing: Bool?
    public var detail: String?
}

/// Row of GET /api/model-endpoints/{id}/models.
public struct EndpointModel: Decodable, Sendable, Identifiable {
    public var id: String
    public var display: String
    public var isHidden: Bool
    public var isPinned: Bool
    public var pickerRequiresPinning: Bool
}

/// GET /api/discover item (src/model_discovery.py).
public struct DiscoveredServer: Decodable, Sendable {
    public var url: String
    public var provider: String?
    public var models: [String]?
}

/// Field set for POST /api/model-endpoints (Form fields).
public struct NewEndpoint: Sendable {
    public var baseURL: String
    public var name: String?
    public var apiKey: String?
    public var endpointKind: String
    public var modelRefreshMode: String?
    public var modelRefreshTimeout: String?
    public var modelType: String?
    public var requireModels = false

    public init(baseURL: String, name: String? = nil, apiKey: String? = nil, endpointKind: String,
                modelRefreshMode: String? = nil, modelRefreshTimeout: String? = nil, modelType: String? = nil,
                requireModels: Bool = false) {
        self.baseURL = baseURL; self.name = name; self.apiKey = apiKey; self.endpointKind = endpointKind
        self.modelRefreshMode = modelRefreshMode; self.modelRefreshTimeout = modelRefreshTimeout
        self.modelType = modelType; self.requireModels = requireModels
    }

    var fields: [(String, String)] {
        var f = [("base_url", baseURL), ("endpoint_kind", endpointKind)]
        if let name, !name.isEmpty { f.append(("name", name)) }
        if let apiKey, !apiKey.isEmpty { f.append(("api_key", apiKey)) }
        if let modelRefreshMode, !modelRefreshMode.isEmpty { f.append(("model_refresh_mode", modelRefreshMode)) }
        if let modelRefreshTimeout { f.append(("model_refresh_timeout", modelRefreshTimeout)) }
        if let modelType { f.append(("model_type", modelType)) }
        f.append(requireModels ? ("require_models", "true") : ("skip_probe", "false"))
        return f
    }
}

// MARK: - Provider device sign-in (routes/device_flow.py, static/js/providerDeviceFlow.js)

public enum DeviceFlowProvider: String, Sendable, CaseIterable {
    case copilot
    case chatgptSubscription = "chatgpt-subscription"

    public var label: String { self == .copilot ? "GitHub Copilot" : "ChatGPT Subscription" }
    var prefix: String { "api/\(rawValue)/device" }
}

public struct DeviceFlowStart: Decodable, Sendable {
    public var pollId: String
    public var userCode: String?
    public var verificationUri: String?
    public var verificationUriComplete: String?
    public var interval: Int?
    public var expiresIn: Int?

    /// Copilot prefers the pre-filled URI; ChatGPT only sends verification_uri.
    public func authURL(for provider: DeviceFlowProvider) -> URL? {
        let s = provider == .copilot ? (verificationUriComplete ?? verificationUri) : verificationUri
        return s.flatMap(URL.init(string:))
    }
}

public struct DeviceFlowPoll: Decodable, Sendable {
    /// pending | authorized | failed
    public var status: String
    public var error: String?
    public var interval: Int?
    public var endpoint: EndpointProbe?
}

// MARK: - Tools, MCP, tokens, webhooks

/// GET /api/tools item (routes/model_routes.py:2694)
public struct BuiltinTool: Decodable, Sendable, Identifiable {
    public var id: String
    public var enabled: Bool
}

/// GET /api/mcp/servers item (routes/mcp/mcp_routes.py:120)
public struct MCPServer: Decodable, Sendable, Identifiable {
    public var id: String
    public var name: String
    public var transport: String?
    public var url: String?
    public var isEnabled: Bool
    /// connected | disconnected | error | needs_auth
    public var status: String
    public var toolCount: Int?
    public var enabledToolCount: Int?
    public var error: String?
    public var authUrl: String?
    public var needsOauth: Bool?
}

public struct MCPAddResult: Decodable, Sendable {
    public var id: String
    public var connected: Bool?
    public var status: String?
    public var toolCount: Int?
    public var error: String?
    public var needsOauth: Bool?
    public var needsAuth: Bool?
    public var authUrl: String?
}

public struct MCPReconnect: Decodable, Sendable {
    public var connected: Bool?
    public var toolCount: Int?
    public var error: String?
}

public struct MCPTool: Decodable, Sendable, Identifiable {
    public var name: String
    public var description: String?
    public var isDisabled: Bool?
    public var id: String { name }
}

/// GET /api/tokens item (routes/api_token_routes.py:79)
public struct APIToken: Decodable, Sendable, Identifiable {
    public var id: String
    public var name: String
    public var owner: String?
    public var tokenPrefix: String
    public var scopes: [String]
    public var lastUsedAt: String?
    public var createdAt: String?
}

/// POST /api/tokens reply: the only time the raw token is visible.
public struct CreatedAPIToken: Decodable, Sendable {
    public var id: String
    public var name: String
    public var token: String
    public var scopes: [String]
}

/// GET /api/webhooks item (routes/webhook/webhook_routes.py:71)
public struct Webhook: Decodable, Sendable, Identifiable {
    public var id: String
    public var name: String
    public var url: String
    public var hasSecret: Bool
    public var events: [String]
    public var isActive: Bool
    public var lastTriggeredAt: String?
    public var lastStatusCode: Int?
    public var lastError: String?
}

/// GET /api/personal (routes/personal_routes.py:184)
public struct PersonalDocs: Decodable, Sendable {
    public struct File: Decodable, Sendable, Identifiable {
        public var name: String
        public var size: Int?
        public var path: String?
        public var id: String { path?.isEmpty == false ? path! : name }
    }
    public var files: [File]
    public var directories: [String]
}

// MARK: - Calls

extension OdysseusClient {
    // Users
    public func authPolicy() async throws -> AuthPolicy { try await getJSON("api/auth/policy") }

    public func adminUsers() async throws -> [AdminUser] {
        struct Reply: Decodable { var users: [AdminUser] }
        let reply: Reply = try await getJSON("api/auth/users")
        return reply.users
    }

    public func createUser(username: String, password: String, isAdmin: Bool) async throws {
        struct Body: Encodable { var username, password: String; var isAdmin: Bool }
        let _: Ignored = try await sendJSON("api/auth/users", body: Body(username: username, password: password, isAdmin: isAdmin))
    }

    public func setPrivileges(username: String, _ patch: [String: JSONValue]) async throws {
        let _: Ignored = try await sendJSON("api/auth/users/\(username)/privileges", method: "PUT", body: patch)
    }

    /// Returns true when the caller renamed themselves.
    public func renameUser(_ username: String, to newName: String) async throws -> Bool {
        struct Reply: Decodable { var renamedSelf: Bool? }
        let reply: Reply = try await sendJSON("api/auth/users/\(username)/rename", method: "PUT", body: ["username": newName])
        return reply.renamedSelf ?? false
    }

    /// Returns true when the caller changed their own role.
    public func setAdmin(_ username: String, _ isAdmin: Bool) async throws -> Bool {
        let reply: [String: JSONValue] = try await sendJSON("api/auth/users/\(username)/admin", method: "PUT", body: ["is_admin": isAdmin])
        return reply["self"]?.boolValue ?? false
    }

    public func deleteUser(_ username: String) async throws {
        let _: Ignored = try await sendJSON("api/auth/users", method: "DELETE", body: ["username": username])
    }

    /// PUT /api/auth/open-signup (the non-deprecated form of signup-toggle).
    public func setOpenSignup(_ enabled: Bool) async throws -> Bool {
        struct Reply: Decodable { var signupEnabled: Bool }
        let reply: Reply = try await sendJSON("api/auth/open-signup", method: "PUT", body: ["enabled": enabled])
        return reply.signupEnabled
    }

    // Model endpoints
    public func modelEndpoints() async throws -> [EndpointConfig] { try await getJSON("api/model-endpoints") }

    public func testEndpoint(baseURL: String, apiKey: String?, endpointKind: String? = nil,
                             refreshTimeout: String? = nil) async throws -> EndpointProbe {
        var f = [("base_url", baseURL)]
        if let endpointKind { f.append(("endpoint_kind", endpointKind)) }
        if let refreshTimeout { f.append(("model_refresh_timeout", refreshTimeout)) }
        if let apiKey, !apiKey.isEmpty { f.append(("api_key", apiKey)) }
        return try await send(probeRequest("api/model-endpoints/test", f))
    }

    public func addEndpoint(_ ep: NewEndpoint) async throws -> EndpointProbe {
        try await send(probeRequest("api/model-endpoints", ep.fields))
    }

    /// Test and add probe the server synchronously: an unreachable host takes the server
    /// ~60s (several model-list URLs, each with its own timeout), which would hit URLSession's
    /// default 60s idle timeout first and report an error for an endpoint that was in fact saved.
    private func probeRequest(_ path: String, _ fields: [(String, String)]) -> URLRequest {
        var req = request(path, method: "POST", form: fields)
        req.timeoutInterval = 180
        return req
    }

    /// PATCH with no body toggles is_enabled.
    public func toggleEndpoint(id: String) async throws { try await call("api/model-endpoints/\(id)", method: "PATCH") }

    public func deleteEndpoint(id: String) async throws { try await call("api/model-endpoints/\(id)", method: "DELETE") }

    public func endpointDependents(id: String) async throws -> [String] {
        struct Reply: Decodable { var dependents: [String] }
        let reply: Reply = try await getJSON("api/model-endpoints/\(id)/dependents")
        return reply.dependents
    }

    /// With `refresh`, re-probes the server; `warning` is X-Model-Refresh-Warning when it failed.
    public func endpointModels(id: String, refresh: Bool = false, timeout: Int = 60)
        async throws -> (models: [EndpointModel], warning: String?, failed: Bool)
    {
        let query = refresh ? [URLQueryItem(name: "refresh", value: "true"),
                               URLQueryItem(name: "refresh_timeout", value: String(timeout))] : []
        let (data, response) = try await session.data(for: request("api/model-endpoints/\(id)/models", query: query))
        let http = response as? HTTPURLResponse
        let status = http?.statusCode ?? 0
        guard (200..<300).contains(status) else { throw Self.error(status, data) }
        return (try decode(data), http?.value(forHTTPHeaderField: "X-Model-Refresh-Warning"),
                http?.value(forHTTPHeaderField: "X-Model-Refresh-Status") == "failed")
    }

    /// Pinned-picker endpoints (API providers) take `pinned`; the rest take `hidden`.
    public func setEndpointModels(id: String, hidden: [String]? = nil, pinned: [String]? = nil) async throws {
        var body: [String: [String]] = [:]
        if let hidden { body["hidden"] = hidden }
        if let pinned { body["pinned_models"] = pinned }
        let _: Ignored = try await sendJSON("api/model-endpoints/\(id)/models", method: "PATCH", body: body)
    }

    public func probeLocalEndpoints() async throws { _ = try await raw(request("api/model-endpoints/probe-local")) }

    public func discoverServers() async throws -> [DiscoveredServer] {
        struct Reply: Decodable { var items: [DiscoveredServer]? }
        let reply: Reply = try await getJSON("api/discover")
        return reply.items ?? []
    }

    /// GET /api/runtime (app.py:1023): the Ollama URL this backend can reach.
    public func ollamaBaseURL() async -> String {
        struct Reply: Decodable { var ollamaBaseUrl: String? }
        let reply: Reply? = try? await getJSON("api/runtime")
        return reply?.ollamaBaseUrl ?? "http://127.0.0.1:11434/v1"
    }

    public func deviceFlowStart(_ provider: DeviceFlowProvider) async throws -> DeviceFlowStart {
        try await sendForm("\(provider.prefix)/start", fields: [])
    }

    public func deviceFlowPoll(_ provider: DeviceFlowProvider, pollID: String) async throws -> DeviceFlowPoll {
        try await sendForm("\(provider.prefix)/poll", fields: [("poll_id", pollID)])
    }

    public func deviceFlowCancel(_ provider: DeviceFlowProvider, pollID: String) async {
        try? await call("\(provider.prefix)/cancel", method: "POST", fields: [("poll_id", pollID)])
    }

    // Built-in tools
    public func builtinTools() async throws -> [BuiltinTool] {
        struct Reply: Decodable { var tools: [BuiltinTool] }
        let reply: Reply = try await getJSON("api/tools")
        return reply.tools
    }

    /// Replaces the whole disabled list; merge onto a fresh `builtinTools()` first.
    public func setDisabledTools(_ disabled: [String]) async throws {
        let _: Ignored = try await sendJSON("api/tools", body: ["disabled": disabled])
    }

    // MCP servers (Form fields, routes/mcp/mcp_routes.py:158)
    public func mcpServers() async throws -> [MCPServer] { try await getJSON("api/mcp/servers") }

    public func addMCPServer(name: String, transport: String, command: String? = nil, args: String = "[]",
                             env: String = "{}", url: String? = nil) async throws -> MCPAddResult {
        var f = [("name", name), ("transport", transport)]
        if transport == "stdio" {
            f += [("command", command ?? ""), ("args", args), ("env", env)]
        } else {
            f.append(("url", url ?? ""))
        }
        return try await sendForm("api/mcp/servers", fields: f)
    }

    public func reconnectMCPServer(id: String) async throws -> MCPReconnect {
        try await sendForm("api/mcp/servers/\(id)/reconnect", fields: [])
    }

    public func setMCPServerEnabled(id: String, _ enabled: Bool) async throws {
        try await call("api/mcp/servers/\(id)", method: "PATCH", fields: [("is_enabled", enabled ? "true" : "false")])
    }

    public func deleteMCPServer(id: String) async throws { try await call("api/mcp/servers/\(id)", method: "DELETE") }

    public func mcpTools(serverID: String) async throws -> [MCPTool] { try await getJSON("api/mcp/servers/\(serverID)/tools") }

    public func setMCPDisabledTools(serverID: String, _ disabled: [String]) async throws {
        let _: Ignored = try await sendJSON("api/mcp/servers/\(serverID)/tools", method: "PATCH", body: ["disabled": disabled])
    }

    /// Paste-back for OAuth redirects that could not reach the server.
    public func exchangeMCPOAuth(serverID: String, callbackURL: String) async throws {
        try await call("api/mcp/oauth/exchange/\(serverID)", method: "POST", fields: [("callback_url", callbackURL)])
    }

    // API tokens
    public func apiTokens() async throws -> [APIToken] { try await getJSON("api/tokens") }

    public func createAPIToken(name: String, scopes: [String]) async throws -> CreatedAPIToken {
        var f = [("name", name)]
        if !scopes.isEmpty { f.append(("scopes", scopes.joined(separator: ","))) }
        return try await sendForm("api/tokens", fields: f)
    }

    public func updateAPIToken(id: String, name: String? = nil, scopes: [String]? = nil) async throws {
        var body: [String: JSONValue] = [:]
        if let name { body["name"] = .string(name) }
        if let scopes { body["scopes"] = .array(scopes.map(JSONValue.string)) }
        let _: Ignored = try await sendJSON("api/tokens/\(id)", method: "PATCH", body: body)
    }

    public func deleteAPIToken(id: String) async throws { try await call("api/tokens/\(id)", method: "DELETE") }

    // Webhooks
    public func webhooks() async throws -> [Webhook] { try await getJSON("api/webhooks") }

    public func createWebhook(name: String, url: String, secret: String, events: [String]) async throws {
        try await call("api/webhooks", method: "POST",
                       fields: [("name", name), ("url", url), ("secret", secret), ("events", events.joined(separator: ","))])
    }

    public func testWebhook(id: String) async throws { try await call("api/webhooks/\(id)/test", method: "POST") }
    public func toggleWebhook(id: String) async throws { try await call("api/webhooks/\(id)", method: "PATCH") }
    public func deleteWebhook(id: String) async throws { try await call("api/webhooks/\(id)", method: "DELETE") }

    // Feature visibility (routes/auth_routes.py:694)
    public func features() async throws -> [String: Bool] { try await getJSON("api/auth/features") }

    public func setFeature(_ key: String, _ on: Bool) async throws -> [String: Bool] {
        try await sendJSON("api/auth/features", body: [key: on])
    }

    // RAG / personal documents (routes/personal_routes.py)
    public func personalDocs() async throws -> PersonalDocs { try await getJSON("api/personal") }

    public func addPersonalDirectory(_ dir: String) async throws -> JSONValue {
        try await sendJSON("api/personal/add_directory", body: ["directory": dir])
    }

    public func removePersonalDirectory(_ dir: String) async throws {
        _ = try await raw(request("api/personal/remove_directory", method: "DELETE",
                                  query: [URLQueryItem(name: "directory", value: dir)]), check: true)
    }

    public func deletePersonalFile(_ path: String) async throws {
        _ = try await raw(request("api/personal/file", method: "DELETE",
                                  query: [URLQueryItem(name: "filepath", value: path)]), check: true)
    }

    public func reloadPersonalIndex() async throws -> Int {
        struct Reply: Decodable { var count: Int? }
        let reply: Reply = try await sendForm("api/personal/reload", fields: [])
        return reply.count ?? 0
    }

    public func uploadPersonalDocs(_ files: [URL]) async throws -> JSONValue {
        try await upload("api/personal/upload", files: files.map { (field: "files", url: $0) })
    }

    // System
    public func diagnosticLogs(limit: Int) async throws -> [String] {
        struct Reply: Decodable { var logs: [String]? }
        let reply: Reply = try await getJSON("api/diagnostics/logs", query: ["limit": String(limit)])
        return reply.logs ?? []
    }

    /// GET /api/export; filename from Content-Disposition.
    public func exportData() async throws -> (data: Data, filename: String) {
        let (data, response) = try await session.data(for: request("api/export"))
        let http = response as? HTTPURLResponse
        guard let http, (200..<300).contains(http.statusCode) else { throw Self.error(http?.statusCode ?? 0, data) }
        let disposition = http.value(forHTTPHeaderField: "Content-Disposition") ?? ""
        let name = disposition.components(separatedBy: "filename=").dropFirst().first?
            .trimmingCharacters(in: CharacterSet(charactersIn: "\"; ")) ?? ""
        return (data, name.isEmpty ? "odysseus_backup.json" : name)
    }

    /// POST /api/import with a backup file's JSON. Returns the server message.
    public func importData(_ json: Data) async throws -> String {
        struct Reply: Decodable { var ok: Bool?; var message: String?; var detail: String? }
        var req = request("api/import", method: "POST")
        req.setValue("application/json", forHTTPHeaderField: "Content-Type")
        req.httpBody = json
        let (data, status) = try await raw(req)
        let reply: Reply? = try? decode(data)
        guard (200..<300).contains(status), reply?.ok == true else {
            let detail = reply?.message ?? reply?.detail ?? "Import failed (HTTP \(status))"
            throw OdysseusError.http(status: status, body: String(decoding: try JSONEncoder().encode(["detail": detail]), as: UTF8.self))
        }
        return reply?.message ?? "Import successful."
    }

    /// DELETE /api/admin/wipe/{kind}; returns how many rows went.
    public func wipe(_ kind: String) async throws -> Int {
        struct Reply: Decodable { var count: Int? }
        var req = request("api/admin/wipe/\(kind)", method: "DELETE")
        req.setValue("application/json", forHTTPHeaderField: "Accept")
        let reply: Reply = try await send(req)
        return reply.count ?? 0
    }
}

// MARK: - Endpoint URL clean-up (static/js/admin.js:966 _normalizeBaseUrl)

public enum EndpointURL {
    /// Fixes protocol typos, strips pasted API paths/query, and adds /v1 to a bare host:port.
    public static func normalize(_ raw: String) -> String {
        var u = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        func sub(_ pattern: String, _ with: String, _ opts: NSRegularExpression.Options = []) {
            guard let re = try? NSRegularExpression(pattern: pattern, options: opts) else { return }
            u = re.stringByReplacingMatches(in: u, range: NSRange(u.startIndex..., in: u), withTemplate: with)
        }
        sub("^(https?):/(?!/)", "$1://")
        sub("^htp:", "http:")
        sub("^htps:", "https:")
        sub("^(https?)://+", "$1://")
        if u.range(of: "^https?://", options: .regularExpression) == nil { u = "http://" + u }
        u = u.components(separatedBy: "?")[0].components(separatedBy: "#")[0]
        sub("/+$", "")
        sub("/v1/(models|chat/completions|completions|messages)/?$", "/v1", .caseInsensitive)
        sub("/(models|chat/completions|completions|v1/messages)/?$", "", .caseInsensitive)
        sub("/api/(chat|tags|generate)/?$", "/api", .caseInsensitive)
        sub("/v1/v1$", "/v1")
        let host = URL(string: u)?.host()?.lowercased() ?? ""
        if host.hasSuffix("ollama.com") { return "https://ollama.com/api" }
        let cloud = ["api.", "openrouter", "opencode.ai", "ollama.com"].contains { u.contains($0) }
        if !cloud, !u.hasSuffix("/v1"), let path = URL(string: u)?.path(), path.isEmpty || path == "/" {
            u += "/v1"
        }
        return u
    }

    /// admin.js _isLocalEndpoint: loopback, .local, RFC1918, Tailscale CGNAT, single-label hosts.
    public static func isLocal(_ url: String) -> Bool {
        guard let h = URL(string: url)?.host()?.lowercased() else { return false }
        if ["localhost", "127.0.0.1", "0.0.0.0"].contains(h) || h.hasSuffix(".local") { return true }
        let o = h.split(separator: ".").compactMap { Int($0) }
        if o.count == 4 {
            if o[0] == 10 || (o[0] == 192 && o[1] == 168) || (o[0] == 172 && (16...31).contains(o[1])) { return true }
            if o[0] == 100 && (64...127).contains(o[1]) { return true }
        }
        return !h.contains(".")
    }
}
