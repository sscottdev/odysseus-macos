import Foundation

// Brain: memories (routes/memory/memory_routes.py), skills (routes/skills_routes.py)
// and the per-user prefs the Brain modal toggles (routes/prefs_routes.py).

// MARK: - Memory

public struct Memory: Decodable, Sendable, Identifiable, Hashable {
    public var id: String
    public var text: String
    public var category: String?
    public var source: String?
    public var timestamp: Double?
    public var uses: Int?
    public var pinned: Bool?

    public init(id: String, text: String, category: String? = nil, source: String? = nil,
                timestamp: Double? = nil, uses: Int? = nil, pinned: Bool? = nil) {
        self.id = id; self.text = text; self.category = category; self.source = source
        self.timestamp = timestamp; self.uses = uses; self.pinned = pinned
    }

    enum CodingKeys: String, CodingKey { case id, text, category, source, timestamp, uses, pinned }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        // Ids are uuids today; very old stores used integers.
        if let s = try? c.decode(String.self, forKey: .id) { id = s } else { id = String(try c.decode(Int.self, forKey: .id)) }
        text = (try? c.decode(String.self, forKey: .text)) ?? ""
        category = try? c.decodeIfPresent(String.self, forKey: .category)
        source = try? c.decodeIfPresent(String.self, forKey: .source)
        timestamp = try? c.decodeIfPresent(Double.self, forKey: .timestamp)
        uses = try? c.decodeIfPresent(Int.self, forKey: .uses)
        pinned = try? c.decodeIfPresent(Bool.self, forKey: .pinned)
    }

    /// The categories the web Add/Edit pickers offer (static/js/memory.js:21).
    public static let categories = ["fact", "identity", "preference", "contact", "project", "goal", "task"]
}

/// One candidate memory from `/api/memory/import` (a string or `{text, category}`).
public struct MemorySuggestion: Decodable, Sendable, Hashable {
    public var text: String
    public var category: String

    public init(text: String, category: String = "fact") { self.text = text; self.category = category }

    enum CodingKeys: String, CodingKey { case text, category }

    public init(from decoder: Decoder) throws {
        if let s = try? decoder.singleValueContainer().decode(String.self) {
            self.init(text: s)
            return
        }
        let c = try decoder.container(keyedBy: CodingKeys.self)
        let cat = (try? c.decodeIfPresent(String.self, forKey: .category)) ?? ""
        self.init(text: (try? c.decode(String.self, forKey: .text)) ?? "", category: cat.isEmpty ? "fact" : cat)
    }
}

public struct MemoryImport: Decodable, Sendable {
    public var suggestions: [MemorySuggestion]
    public var filename: String?
}

public struct MemoryTidy: Decodable, Sendable {
    public var before: Int
    public var after: Int
    public var removed: Int
}

extension OdysseusClient {
    public func memories() async throws -> [Memory] {
        struct Reply: Decodable { var memory: [Memory] }
        let reply: Reply = try await getJSON("api/memory")
        return reply.memory
    }

    /// The raw store as JSON (every field the server keeps), for Export.
    public func memoriesExport() async throws -> Data {
        let raw = try await data("api/memory")
        let list = (try JSONSerialization.jsonObject(with: raw) as? [String: Any])?["memory"] ?? []
        return try JSONSerialization.data(withJSONObject: list, options: [.prettyPrinted, .sortedKeys])
    }

    /// Duplicates are accepted silently by the server ("Memory already exists").
    public func addMemory(text: String, category: String) async throws {
        struct Body: Encodable { var text, category: String }
        let _: Ignored = try await sendJSON("api/memory/add", body: Body(text: text, category: category))
    }

    public func updateMemory(id: String, text: String, category: String?) async throws {
        var fields = [("text", text)]
        if let category { fields.append(("category", category)) }
        try await call("api/memory/\(id)", method: "PUT", fields: fields)
    }

    public func deleteMemory(id: String) async throws {
        try await call("api/memory/\(id)", method: "DELETE")
    }

    /// Pinned memories are always in context; unpinned ones are retrieved by relevance.
    public func pinMemory(id: String, pinned: Bool) async throws {
        try await call("api/memory/\(id)/pin", method: "POST", fields: [("pinned", pinned ? "true" : "false")])
    }

    /// AI dedupe/cleanup ("Tidy"). Needs a default or utility model.
    public func tidyMemories() async throws -> MemoryTidy {
        try await sendForm("api/memory/audit", fields: [])
    }

    /// Extracts candidate memories from a file; nothing is saved until `addMemory`.
    public func importMemories(file: URL, sessionID: String?) async throws -> MemoryImport {
        try await upload("api/memory/import", files: [("file", file)],
                         fields: sessionID.map { [("session", $0)] } ?? [])
    }
}

// MARK: - Skills

public struct Skill: Decodable, Sendable, Identifiable, Hashable {
    public struct Necessity: Decodable, Sendable, Hashable {
        public var necessary: Bool?
        public var reason: String?
        public var redundantWith: [String]?

        public init(necessary: Bool?, reason: String?, redundantWith: [String]?) {
            self.necessary = necessary; self.reason = reason; self.redundantWith = redundantWith
        }
    }

    public var name: String
    public var description: String?
    public var category: String?
    public var tags: [String]?
    public var status: String?
    public var confidence: Double?
    public var uses: Int?
    public var source: String?
    public var teacherModel: String?
    public var created: String?
    public var whenToUse: String?
    public var auditVerdict: String?
    public var auditByTeacher: Bool?
    public var auditWorkerModel: String?
    public var auditTeacherModel: String?
    public var necessity: Necessity?

    public var id: String { name }
    public var isPublished: Bool { status == "published" }

    public init(name: String, description: String? = nil, tags: [String]? = nil, status: String? = nil,
                confidence: Double? = nil, uses: Int? = nil) {
        self.name = name; self.description = description; self.tags = tags; self.status = status
        self.confidence = confidence; self.uses = uses
    }
}

/// Fields of `POST /api/skills/add` the web "Add Skill" form sends.
public struct NewSkill: Encodable, Sendable {
    public var name: String?
    public var description: String
    public var category = "general"
    public var whenToUse: String
    public var procedure: [String]
    public var tags: [String]
    public var status = "draft"

    public init(name: String?, description: String, whenToUse: String, procedure: [String], tags: [String]) {
        self.name = name; self.description = description; self.whenToUse = whenToUse
        self.procedure = procedure; self.tags = tags
    }
}

/// A background skill test (`/api/skills/{name}/test-status`).
public struct SkillTest: Decodable, Sendable {
    public struct Event: Decodable, Sendable, Hashable {
        public var type: String
        public var task, model, tool, command, output, text, error: String?
        public var round: Int?

        enum CodingKeys: String, CodingKey { case type, task, model, tool, command, output, text, error, round }

        public init(from decoder: Decoder) throws {
            let c = try decoder.container(keyedBy: CodingKeys.self)
            func s(_ k: CodingKeys) -> String? { try? c.decodeIfPresent(String.self, forKey: k) }
            type = s(.type) ?? ""
            task = s(.task); model = s(.model); tool = s(.tool); command = s(.command)
            output = s(.output); text = s(.text); error = s(.error)
            round = try? c.decodeIfPresent(Int.self, forKey: .round)
        }
    }

    public struct Approval: Decodable, Sendable {
        public struct Action: Decodable, Sendable {
            public var tool, content, workspace, digest: String?
            public var effects: [String]?
        }
        public var approvalId: String
        public var question: String?
        public var action: Action?
    }

    public var status: String
    public var task: String?
    public var model: String?
    public var log: [Event]?
    public var verdict: SkillVerdict?
    public var approval: Approval?
}

public struct SkillVerdict: Decodable, Sendable, Hashable {
    public var verdict: String?
    public var confidence: Double?
    public var summary: String?
    public var issues: [String]?
}

/// The audit-all job (`/api/skills/audit-all/status`).
public struct SkillAudit: Decodable, Sendable {
    public struct Result: Decodable, Sendable {
        public var skill: String?
        public var result: String?
        public var verdict: SkillVerdict?
        public var skillState: Skill?

        enum CodingKeys: String, CodingKey { case skill, result, verdict, skillState }

        public init(from decoder: Decoder) throws {
            let c = try decoder.container(keyedBy: CodingKeys.self)
            skill = try? c.decodeIfPresent(String.self, forKey: .skill)
            result = try? c.decodeIfPresent(String.self, forKey: .result)
            verdict = try? c.decodeIfPresent(SkillVerdict.self, forKey: .verdict)
            skillState = try? c.decodeIfPresent(Skill.self, forKey: .skillState)
        }
    }

    public var status: String
    public var total: Int?
    public var done: Int?
    public var current: String?
    public var model: String?
    public var teacher: String?
    public var results: [Result]?
    public var log: [String]?
}

extension OdysseusClient {
    public func skills() async throws -> [Skill] {
        struct Reply: Decodable { var skills: [Skill] }
        let reply: Reply = try await getJSON("api/skills")
        return reply.skills
    }

    public func skillMarkdown(name: String) async throws -> String {
        struct Reply: Decodable { var markdown: String }
        let reply: Reply = try await getJSON("api/skills/\(name)/markdown")
        return reply.markdown
    }

    /// Replaces SKILL.md; the server parses it and keeps the stored name.
    public func saveSkillMarkdown(name: String, markdown: String) async throws {
        struct Body: Encodable { var markdown: String }
        let _: Ignored = try await sendJSON("api/skills/\(name)/markdown", body: Body(markdown: markdown))
    }

    /// "published" or "draft".
    public func setSkillStatus(name: String, status: String) async throws {
        struct Body: Encodable { var status: String }
        let _: Ignored = try await sendJSON("api/skills/\(name)", method: "PUT", body: Body(status: status))
    }

    public func deleteSkill(name: String) async throws {
        try await call("api/skills/\(name)", method: "DELETE")
    }

    @discardableResult
    public func addSkill(_ skill: NewSkill) async throws -> Skill {
        struct Reply: Decodable { var skill: Skill }
        let reply: Reply = try await sendJSON("api/skills/add", body: skill)
        return reply.skill
    }

    /// Installs a SKILL.md bundle from a GitHub/skills.sh URL (admin only).
    public func importSkill(url: String) async throws -> (name: String, files: Int) {
        struct Body: Encodable { var url: String }
        struct Reply: Decodable { var skill: Skill?; var files: Int? }
        let reply: Reply = try await sendJSON("api/skills/import-from-url", body: Body(url: url))
        return (reply.skill?.name ?? "skill", reply.files ?? 1)
    }

    /// Starts a background test run. The server prefers its Default/Utility model and
    /// only falls back to the passed one.
    public func startSkillTest(name: String, model: String?, endpointURL: String?) async throws {
        struct Body: Encodable { var model, endpointUrl: String }
        let _: Ignored = try await sendJSON("api/skills/\(name)/test",
                                            body: Body(model: model ?? "", endpointUrl: endpointURL ?? ""))
    }

    public func skillTestStatus(name: String) async throws -> SkillTest {
        try await getJSON("api/skills/\(name)/test-status")
    }

    /// Answers a test run's tool-approval prompt: "approve" (once) or "deny".
    public func answerSkillTest(name: String, approvalID: String, decision: String) async throws {
        struct Body: Encodable { var approvalId, decision: String }
        let _: Ignored = try await sendJSON("api/skills/\(name)/test-approval",
                                            body: Body(approvalId: approvalID, decision: decision))
    }

    /// `names` nil audits every skill (scope "all"); otherwise just those (scope "selected").
    public func startSkillAudit(names: [String], selected: Bool, skipAudited: Bool) async throws {
        struct Body: Encodable { var scope: String; var names: [String]; var skipAudited: Bool }
        let _: Ignored = try await sendJSON("api/skills/audit-all",
                                            body: Body(scope: selected ? "selected" : "all", names: names,
                                                       skipAudited: skipAudited))
    }

    public func skillAuditStatus() async throws -> SkillAudit {
        try await getJSON("api/skills/audit-all/status")
    }

    public func cancelSkillAudit() async throws {
        try await call("api/skills/audit-all/cancel", method: "POST")
    }
}

// MARK: - Prefs

extension OdysseusClient {
    /// One per-user pref; `.null` when unset.
    public func pref(_ key: String) async throws -> JSONValue {
        struct Reply: Decodable { var value: JSONValue? }
        let reply: Reply = try await getJSON("api/prefs/\(key)")
        return reply.value ?? .null
    }

    public func setPref(_ key: String, _ value: JSONValue) async throws {
        struct Body: Encodable { var value: JSONValue }
        let _: Ignored = try await sendJSON("api/prefs/\(key)", method: "PUT", body: Body(value: value))
    }
}
