import Foundation

// Sessions sidebar API (static/js/sessions.js, routes/session_routes.py).
// archiveSession / setImportant / deleteSession / renameSession live elsewhere and are reused.

/// GET /api/sessions/archived (session_routes.py:798).
public struct ArchivedSessions: Decodable, Sendable {
    public var sessions: [SessionSummary]
    public var total: Int
}

extension OdysseusClient {
    /// PATCH /api/session/{sid} with `folder`; "" clears it (folders exist only as session labels).
    public func setFolder(sessionID: String, folder: String?) async throws {
        try await call("api/session/\(sessionID)", method: "PATCH", fields: [("folder", folder ?? "")])
    }

    public func unarchiveSession(id: String) async throws {
        try await call("api/session/\(id)/unarchive", method: "POST")
    }

    /// `sort`: recent | oldest | most-messages | alpha. Needs a signed-in user (403 otherwise).
    public func archivedSessions(search: String = "", sort: String = "recent", model: String = "",
                                 offset: Int = 0, limit: Int = 20) async throws -> ArchivedSessions {
        try await getJSON("api/sessions/archived", query: [
            "search": search, "sort": sort, "model": model, "offset": String(offset), "limit": String(limit),
        ])
    }
}
