import Foundation

// Deep Research (routes/research/research_routes.py, src/research_handler.py).
// The web panel is static/js/research/panel.js + jobs.js.

/// Body of `POST /api/research/start` (ResearchStartRequest). nil fields are omitted.
public struct ResearchOptions: Codable, Sendable, Equatable {
    /// 0 = Auto (the server caps it at 20).
    public var maxRounds: Int = 0
    public var searchProvider: String?
    public var endpointId: String?
    public var model: String?
    /// product, comparison, howto, factcheck; nil = Auto.
    public var category: String?

    public init(maxRounds: Int = 0, searchProvider: String? = nil, endpointId: String? = nil,
                model: String? = nil, category: String? = nil) {
        self.maxRounds = maxRounds
        self.searchProvider = searchProvider
        self.endpointId = endpointId
        self.model = model
        self.category = category
    }
}

/// One progress frame. Running frames carry the researcher's `_emit` kwargs
/// (src/deep_research.py) plus `status`; the last frame has `final: true`.
public struct ResearchProgress: Decodable, Sendable, Equatable {
    /// probing, planning, searching, reading, analyzing, writing, warning, error
    public var phase: String?
    public var round: Int?
    public var queries: Int?
    public var totalSources: Int?
    public var totalFindings: Int?
    public var title: String?
    public var message: String?
    public var model: String?
    /// running, done, error, cancelled, not_found
    public var status: String?
    public var final: Bool?
    public var error: String?

    public init(phase: String? = nil, round: Int? = nil, queries: Int? = nil, totalSources: Int? = nil,
                totalFindings: Int? = nil, title: String? = nil, message: String? = nil, model: String? = nil,
                status: String? = nil, final: Bool? = nil, error: String? = nil) {
        self.phase = phase; self.round = round; self.queries = queries; self.totalSources = totalSources
        self.totalFindings = totalFindings; self.title = title; self.message = message; self.model = model
        self.status = status; self.final = final; self.error = error
    }
}

/// `GET /api/research/active` entry.
public struct ActiveResearch: Decodable, Sendable {
    public var sessionId: String
    public var query: String
    public var progress: ResearchProgress?
    /// Unix seconds.
    public var startedAt: Double?
}

/// `GET /api/research/status/{id}`.
public struct ResearchStatus: Decodable, Sendable {
    public var status: String
    public var progress: ResearchProgress?
    public var avgDuration: Double?
}

/// `GET /api/research/library` row (completed reports on disk).
public struct ResearchItem: Decodable, Sendable, Identifiable {
    public var id: String
    public var query: String
    public var category: String?
    public var sourceCount: Int?
    public var status: String?
    /// e.g. "84s"
    public var duration: JSONValue?
    public var rounds: JSONValue?
    public var startedAt: Double?
    public var completedAt: Double?
    public var archived: Bool?
    public var thumbnail: String?
}

public struct ResearchLibrary: Decodable, Sendable {
    public var research: [ResearchItem]
    public var total: Int
}

/// A source the researcher read. Older reports may store other shapes, so
/// everything is optional.
public struct ResearchSource: Decodable, Sendable, Equatable {
    public var title: String?
    public var url: String?
    public var image: String?
    public var ogImage: String?
}

public struct ResearchFinding: Decodable, Sendable, Equatable {
    public var title: String?
    public var url: String?
    public var summary: String?
}

/// `GET /api/research/detail/{id}` (the saved JSON) and `POST /api/research/result-peek/{id}`.
public struct ResearchReport: Decodable, Sendable {
    public var query: String?
    public var category: String?
    /// Markdown.
    public var result: String?
    public var sources: [ResearchSource]?
    public var rawFindings: [ResearchFinding]?
    /// "Duration", "Rounds", "Sources", … as the researcher wrote them.
    public var stats: [String: JSONValue]?
    public var completedAt: Double?

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        query = try c.decodeIfPresent(String.self, forKey: .query)
        category = try c.decodeIfPresent(String.self, forKey: .category)
        result = try? c.decodeIfPresent(String.self, forKey: .result)
        // Drop entries that aren't objects instead of failing the whole report.
        sources = (try? c.decodeIfPresent([JSONValue].self, forKey: .sources))?
            .compactMap { Self.recode($0) }
        rawFindings = (try? c.decodeIfPresent([JSONValue].self, forKey: .rawFindings))?
            .compactMap { Self.recode($0) }
        stats = try? c.decodeIfPresent([String: JSONValue].self, forKey: .stats)
        completedAt = try? c.decodeIfPresent(Double.self, forKey: .completedAt)
    }

    private enum CodingKeys: String, CodingKey { case query, category, result, sources, rawFindings, stats, completedAt }

    private static func recode<T: Decodable>(_ value: JSONValue) -> T? {
        guard case .object = value, let data = try? JSONEncoder().encode(value) else { return nil }
        let d = JSONDecoder()
        d.keyDecodingStrategy = .convertFromSnakeCase
        return try? d.decode(T.self, from: data)
    }
}

extension OdysseusClient {
    public func startResearch(query: String, options: ResearchOptions) async throws -> String {
        struct Body: Encodable { var query: String; var options: ResearchOptions
            func encode(to encoder: Encoder) throws {
                try options.encode(to: encoder)
                var c = encoder.container(keyedBy: K.self)
                try c.encode(query, forKey: .query)
            }
            enum K: String, CodingKey { case query }
        }
        struct Reply: Decodable { var sessionId: String }
        let reply: Reply = try await sendJSON("api/research/start", body: Body(query: query, options: options))
        return reply.sessionId
    }

    public func activeResearch() async throws -> [ActiveResearch] {
        struct Reply: Decodable { var active: [ActiveResearch] }
        let reply: Reply = try await getJSON("api/research/active")
        return reply.active
    }

    public func researchLibrary(search: String? = nil, sort: String = "recent", limit: Int = 50,
                                archived: Bool = false) async throws -> ResearchLibrary {
        var query = ["sort": sort, "limit": String(limit), "archived": String(archived)]
        if let search, !search.isEmpty { query["search"] = search }
        return try await getJSON("api/research/library", query: query)
    }

    public func researchStatus(_ id: String) async throws -> ResearchStatus {
        try await getJSON("api/research/status/\(id)")
    }

    /// Live progress (`GET /api/research/stream/{id}`): a frame whenever progress
    /// changes, then one `final` frame; the server closes the stream after it.
    public func researchStream(_ id: String) async throws -> AsyncThrowingStream<ResearchProgress, Error> {
        try await sse(request("api/research/stream/\(id)")) { message in
            let d = JSONDecoder()
            d.keyDecodingStrategy = .convertFromSnakeCase
            return try? d.decode(ResearchProgress.self, from: Data(message.data.utf8))
        }.1
    }

    @discardableResult
    public func cancelResearch(_ id: String) async throws -> Bool {
        struct Reply: Decodable { var cancelled: Bool }
        let reply: Reply = try await send(request("api/research/cancel/\(id)", method: "POST"))
        return reply.cancelled
    }

    /// The finished report without consuming it (the panel's endpoint).
    public func researchResult(_ id: String) async throws -> ResearchReport {
        try await send(request("api/research/result-peek/\(id)", method: "POST"))
    }

    /// The saved report JSON, including query, stats and category.
    public func researchDetail(_ id: String) async throws -> ResearchReport {
        try await getJSON("api/research/detail/\(id)")
    }

    public func deleteResearch(_ id: String) async throws {
        try await call("api/research/\(id)", method: "DELETE")
    }

    /// New chat seeded with the report as context; returns its session id.
    public func researchSpinoff(_ id: String) async throws -> String {
        struct Reply: Decodable { var sessionId: String }
        let reply: Reply = try await send(request("api/research/spinoff/\(id)", method: "POST"))
        return reply.sessionId
    }

    /// `GET /api/research/report/{id}`: the self-contained visual report page (src/visual_report.py).
    public func researchVisualReport(_ id: String) async throws -> String {
        String(decoding: try await data("api/research/report/\(id)"), as: UTF8.self)
    }
}
