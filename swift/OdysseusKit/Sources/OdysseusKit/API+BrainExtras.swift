import Foundation

// Built-in skill overrides (routes/skills_routes.py:1250-1348) and the "Import from another
// AI" memory transfer (routes/memory/memory_routes.py `/transfers`, static/js/memory.js:40-130).

/// One agent tool instruction block (`TOOL_SECTIONS`); only its text can be overridden.
public struct BuiltinSkill: Decodable, Sendable, Identifiable, Hashable {
    public var name: String
    public var description: String?
    public var isOverridden: Bool?
    public var id: String { name }
}

/// GET /api/skills/builtin/{name}: the effective text and the shipped default.
public struct BuiltinSkillDetail: Decodable, Sendable {
    public var name: String
    public var text: String
    public var `default`: String?
    public var isOverridden: Bool?
}

/// POST /api/memory/transfers: a one-shot upload slot the other assistant posts to.
public struct MemoryTransferStart: Decodable, Sendable {
    public var id: String
    public var token: String
    public var expiresIn: Double
}

/// GET /api/memory/transfers/{id}: `pending`, or `received` with the suggestions.
public struct MemoryTransferPoll: Decodable, Sendable {
    public var status: String
    public var suggestions: [MemorySuggestion]?
    public var filename: String?
    public var received: Bool { status == "received" }
}

extension OdysseusClient {
    public func builtinSkills() async throws -> [BuiltinSkill] {
        struct Reply: Decodable { var builtin: [BuiltinSkill] }
        let reply: Reply = try await getJSON("api/skills/builtin")
        return reply.builtin
    }

    public func builtinSkill(_ name: String) async throws -> BuiltinSkillDetail {
        try await getJSON("api/skills/builtin/\(name)")
    }

    /// Admin only. Empty text is rejected by the server (400).
    public func overrideBuiltinSkill(_ name: String, text: String) async throws {
        let _: Ignored = try await sendJSON("api/skills/builtin/\(name)", method: "PUT", body: ["text": text])
    }

    /// Admin only. Restores the shipped instructions.
    public func revertBuiltinSkill(_ name: String) async throws {
        try await call("api/skills/builtin/\(name)", method: "DELETE")
    }

    public func startMemoryTransfer() async throws -> MemoryTransferStart {
        try await sendJSON("api/memory/transfers", body: [String: String]())
    }

    /// 404 when the transfer expired or was cancelled.
    public func pollMemoryTransfer(_ id: String) async throws -> MemoryTransferPoll {
        try await getJSON("api/memory/transfers/\(id)")
    }

    public func cancelMemoryTransfer(_ id: String) async throws {
        try await call("api/memory/transfers/\(id)", method: "DELETE")
    }

    /// The URL the other assistant posts its JSON array to.
    public func memoryTransferReceiveURL(_ id: String) -> URL { url("api/memory/transfers/\(id)/receive") }
}
