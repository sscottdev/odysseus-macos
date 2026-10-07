// Response shapes. Decoded with .convertFromSnakeCase; only fields a client needs.

/// GET /api/health (app.py:956)
public struct Health: Decodable, Sendable {
    public var status: String
    public var timestamp: String
}

/// GET /api/ready (app.py:988, src/readiness.py). 200 when ready, 503 otherwise.
public struct Readiness: Decodable, Sendable {
    public var ready: Bool
    public var version: String?
    public var checks: [String: JSONValue]
    public var timestamp: String?
}

/// GET /api/auth/status (routes/auth_routes.py:205, core/auth.py:669).
/// There is no "auth enabled" flag: with AUTH_ENABLED=false the API just doesn't 401.
public struct AuthStatus: Decodable, Sendable {
    /// False until the first admin account exists (POST /api/auth/setup).
    public var configured: Bool
    public var authenticated: Bool
    public var username: String?
    public var isAdmin: Bool
    public var signupEnabled: Bool?
    public var privileges: [String: JSONValue]?
}

public enum LoginResult: Sendable, Equatable {
    case loggedIn(username: String)
    /// Password was right; call login again with `totp:`.
    case totpRequired
}

/// Row of GET /api/sessions (routes/session_routes.py:337) and the
/// SessionResponse of POST /api/session (src/request_models.py:123).
public struct SessionSummary: Decodable, Sendable, Identifiable {
    public var id: String
    public var name: String?
    public var model: String?
    public var endpointUrl: String?
    public var folder: String?
    public var mode: String?
    public var isImportant: Bool?
    public var messageCount: Int?
    public var createdAt: String?
    public var updatedAt: String?
    public var lastMessageAt: String?
    public var hasDocuments: Bool?
    public var hasImages: Bool?
}

/// GET /api/history/{sid} (routes/history/history_routes.py:144).
/// Paging fields are present only when `limit` was sent.
public struct History: Decodable, Sendable {
    public var history: [HistoryMessage]
    public var model: String?
    public var endpointUrl: String?
    public var name: String?
    public var offset: Int?
    public var limit: Int?
    public var total: Int?
    public var hasMoreBefore: Bool?
    public var hasMoreAfter: Bool?
}

public struct HistoryMessage: Decodable, Sendable {
    public var role: String
    /// Usually a string; older multimodal rows may be other JSON.
    public var content: JSONValue
    /// timestamp, tool_events, metrics, attachments, ...
    public var metadata: [String: JSONValue]?

    public var text: String { content.stringValue ?? "" }
}

/// One entry of GET /api/models `items` (routes/model_routes.py:1584).
public struct ModelEndpoint: Decodable, Sendable, Identifiable {
    public var endpointId: String
    public var endpointName: String?
    public var url: String
    public var models: [String]
    public var modelsDisplay: [String]?
    public var modelsExtra: [String]?
    public var category: String?
    public var modelType: String?
    public var offline: Bool?

    public var id: String { endpointId }
}
