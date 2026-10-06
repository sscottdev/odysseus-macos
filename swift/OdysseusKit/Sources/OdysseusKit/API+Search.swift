import Foundation

/// A transcript message mentioned by `GET /api/search` (routes/chat_routes.py:2705,
/// src/session_search.py:34). The web's Ctrl+K palette (static/js/search-chat.js) renders these.
public struct MessageSearchHit: Decodable, Sendable, Identifiable, Equatable {
    public struct Context: Decodable, Sendable, Equatable {
        public var role: String
        public var content: String
    }

    public var messageId: String
    public var sessionId: String
    public var sessionName: String
    /// "user" or "assistant"
    public var role: String
    /// ~60 chars around the first match, with "..." where it was cut.
    public var contentSnippet: String
    /// Python `isoformat()`, usually without a zone.
    public var timestamp: String?
    public var contextBefore: [Context]?
    public var contextAfter: [Context]?

    public var id: String { messageId }

    /// `timestamp` as a Date; zone-less values are read as UTC (the DB stores utcnow()).
    public var date: Date? {
        guard let s = timestamp, s.count >= 19 else { return nil }
        var zone = String(s.dropFirst(19))
        if zone.hasPrefix(".") { zone = String(zone.drop { $0 == "." || $0.isNumber }) }
        return try? Date(String(s.prefix(19)) + (zone.isEmpty ? "Z" : zone), strategy: .iso8601)
    }
}

extension OdysseusClient {
    /// Full-text search across the caller's chat transcripts (FTS5, LIKE fallback).
    public func searchMessages(_ query: String, limit: Int = 20) async throws -> [MessageSearchHit] {
        try await getJSON("api/search", query: ["q": query, "limit": String(limit)])
    }
}
