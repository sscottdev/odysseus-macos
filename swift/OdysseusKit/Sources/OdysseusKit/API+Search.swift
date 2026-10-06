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

// MARK: - Web search providers (routes/search/search_routes.py)

/// `GET /api/search/providers` row.
public struct SearchProvider: Decodable, Sendable, Hashable, Identifiable {
    public var id: String
    public var label: String
    /// False when the provider needs a key (or a SearXNG instance) that isn't configured.
    public var available: Bool?
}

/// `POST /api/search/query`: one provider's results (compare Search panes).
public struct ProviderSearchReply: Decodable, Sendable, Equatable {
    public struct Result: Decodable, Sendable, Equatable, Identifiable {
        public var title: String?
        public var url: String?
        public var snippet: String?
        public var id: String { (url ?? "") + (title ?? "") }
    }
    public var results: [Result]
    public var provider: String?
    public var time: Double?
    public var error: String?
}

/// `POST /api/search`: the configured web search as one context block plus sources.
public struct WebSearchReply: Decodable, Sendable {
    public struct Source: Decodable, Sendable { public var url: String?; public var title: String? }
    public var context: String
    public var sources: [Source]?
    public var error: String?
}

extension OdysseusClient {
    public func searchProviders() async throws -> [SearchProvider] {
        try await getJSON("api/search/providers")
    }

    public func searchQuery(_ query: String, provider: String, count: Int = 10) async throws -> ProviderSearchReply {
        try await sendForm("api/search/query", fields: [("query", query), ("provider", provider), ("count", String(count))])
    }

    public func webSearch(_ query: String) async throws -> WebSearchReply {
        try await sendForm("api/search", fields: [("query", query)])
    }
}
