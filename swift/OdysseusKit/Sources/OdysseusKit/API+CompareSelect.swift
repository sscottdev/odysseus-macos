import Foundation

// Compare votes and the scoreboard (routes/compare/compare_routes.py). Votes are
// recorded with POST /api/compare/record and read back from GET /api/compare/history,
// which is the scoreboard's source of truth.

/// Row of GET /api/compare/history (newest first, the server's last 50).
public struct CompareRecord: Decodable, Sendable, Identifiable, Equatable {
    public var id: String
    public var prompt: String?
    public var modelA: String
    public var modelB: String
    /// A display name or "tie" from /record; "a"/"b"/"tie" from the two-pane /vote flow; nil if never voted.
    public var winner: String?
    public var isBlind: Bool?
    public var votedAt: String?
    public var createdAt: String?

    public init(id: String, prompt: String? = nil, modelA: String, modelB: String, winner: String?,
                isBlind: Bool? = nil, votedAt: String? = nil, createdAt: String? = nil) {
        self.id = id; self.prompt = prompt; self.modelA = modelA; self.modelB = modelB
        self.winner = winner; self.isBlind = isBlind; self.votedAt = votedAt; self.createdAt = createdAt
    }

    /// The winner as a model name or "tie"; nil when the comparison was never voted on.
    public var winnerName: String? {
        switch winner {
        case nil, "": nil
        case "a": modelA
        case "b": modelB
        case let w: w
        }
    }

    /// Models that took part. History only returns the first two, so a 3+ model
    /// vote adds the winner when it was neither of them.
    public var models: [String] {
        var out = [modelA, modelB].filter { !$0.isEmpty }
        if let w = winnerName, w != "tie", !out.contains(w) { out.append(w) }
        return out
    }
}

/// One leaderboard line (web scoreboard.js `stats[m]`).
public struct CompareStanding: Sendable, Equatable, Identifiable {
    public var model: String
    public var wins = 0, losses = 0, ties = 0, games = 0
    public var id: String { model }
    public var winRate: Double { games > 0 ? Double(wins) / Double(games) : 0 }
    public var winPercent: Int { Int((winRate * 100).rounded()) }

    /// Aggregates voted records into standings, best win rate first.
    public static func from(_ records: [CompareRecord]) -> [CompareStanding] {
        var stats: [String: CompareStanding] = [:]
        for r in records {
            guard let winner = r.winnerName else { continue }
            for m in r.models {
                var s = stats[m] ?? CompareStanding(model: m)
                s.games += 1
                if winner == "tie" { s.ties += 1 } else if winner == m { s.wins += 1 } else { s.losses += 1 }
                stats[m] = s
            }
        }
        return stats.values.sorted {
            ($0.winRate, $0.games, $1.model) > ($1.winRate, $1.games, $0.model)
        }
    }
}

/// Which compare tab a model belongs on (web compare/models.js `classifyModel`).
public enum CompareModelKind: String, Sendable {
    case chat, image, other

    public init(modelID: String) {
        let id = modelID.lowercased()
        let starts = { (p: [String]) in p.contains { id.hasPrefix($0) } }
        if starts(["dall-e-2"]) { self = .other }
        else if starts(["dall-e-3", "gpt-image", "chatgpt-image"]) { self = .image }
        else if starts(["tts-", "whisper-", "text-embedding-", "text-moderation-", "moderation-", "embedding"]) { self = .other }
        else if ["deep-research", "-online"].contains(where: id.contains) { self = .other }
        else { self = .chat }
    }
}

public struct CompareRecordResult: Decodable, Sendable {
    public var id: String
}

extension OdysseusClient {
    private struct RecordBody: Encodable { var prompt: String; var models: [String]; var winner: String; var isBlind: Bool }

    /// POST /api/compare/record (JSON). `winner` is one of `models` or "tie". Returns the record id.
    @discardableResult
    public func recordCompareVote(prompt: String, models: [String], winner: String, isBlind: Bool) async throws -> String {
        let r: CompareRecordResult = try await sendJSON("/api/compare/record",
            body: RecordBody(prompt: prompt, models: models, winner: winner, isBlind: isBlind))
        return r.id
    }

    /// GET /api/compare/history — the caller's last 50 comparisons, newest first.
    public func compareHistory() async throws -> [CompareRecord] {
        try await getJSON("/api/compare/history")
    }

    /// DELETE /api/compare/{id}.
    public func deleteComparison(id: String) async throws {
        try await call("/api/compare/\(id)", method: "DELETE")
    }
}
