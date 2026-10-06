import Foundation
import OdysseusKit

/// One rendered chat turn. Assistant turns are a list of agent rounds (web: a
/// bubble per round with tool threads between, chatRenderer.js:2576-2762).
struct ChatMessage: Identifiable, Equatable {
    enum Role { case user, assistant }
    let id = UUID()
    var role: Role
    var rounds: [Round] = [Round()]
    /// `_db_id` from history or the `message_saved` event; edit/delete need it.
    var dbID: String?
    var timestamp: Date?
    /// Requested model and the one that actually answered (chatModelProvenance.js).
    var model: String?
    var requestedModel: String?
    var characterName: String?
    var attachments: [Attachment] = []
    var images: [String] = []
    var ask: ChatEvent.AskUser?
    var error: String?
    var notes: [String] = []
    var metrics: Metrics?
    var webSources: [WebSource] = []
    var ragSources: [RagSource] = []
    var memories: [String] = []
    var stopped = false
    var cancelled = false
    var edited = false
    var roundsExhausted: Int?
    var variants: [Variant] = []
    var variantIndex = 0
    /// Set when the reply came back in plan mode (shows Execute / Clear).
    var plan: String?

    struct Round: Equatable {
        var text = ""
        var thinking = ""
        var thinkingTime: Double?
        var tools: [ToolCall] = []
    }

    struct Variant: Equatable { var raw: String; var label: String }

    init(role: Role, text: String = "", model: String? = nil) {
        self.role = role
        self.rounds = [Round(text: text)]
        self.model = model
        self.timestamp = .now
    }

    /// The reply as stored on the server (rounds joined), for copy/edit/TTS.
    var text: String {
        get { rounds.map(\.text).filter { !$0.isEmpty }.joined(separator: "\n\n") }
        set { rounds = [Round(text: newValue, tools: rounds.flatMap(\.tools))] }
    }

    var hasTools: Bool { rounds.contains { !$0.tools.isEmpty } }

    /// Header label: character, then "requested -> actual" when routing changed.
    var label: String {
        if let characterName, !characterName.isEmpty { return characterName }
        let actual = model.map(Self.shortModel) ?? "Assistant"
        if let req = requestedModel.map(Self.shortModel), req.lowercased() != actual.lowercased() {
            return "\(req) -> \(actual)"
        }
        return actual
    }

    /// Basename without quant/shard suffixes, ≤25 chars (chatRenderer.js:592).
    static func shortModel(_ name: String) -> String {
        var s = String(name.split(separator: "/").last ?? Substring(name))
        if s.hasSuffix(".gguf") { s.removeLast(5) }
        if s.count > 25 { s = String(s.prefix(22)) + "…" }
        return s
    }
}

struct ToolCall: Identifiable, Equatable {
    let id = UUID()
    var tool: String
    var command: String?
    var output: String?
    var exitCode: Int?
    var running = true
    var startedAt = Date.now
    var tail: String?
    var diff: Diff?
    var screenshot: String?
    var imageURL: String?

    struct Diff: Equatable { var file: String; var text: String; var added: Int?; var removed: Int?; var newFile: Bool }
}

struct Attachment: Identifiable, Equatable {
    var id: String
    var name: String
    var mime: String?
    var size: Int?
    var width: Int?
    var height: Int?
    var visionModel: String?

    var isImage: Bool {
        if mime?.hasPrefix("image/") == true { return true }
        return ["png", "jpg", "jpeg", "gif", "webp", "svg", "bmp", "heic"].contains((name as NSString).pathExtension.lowercased())
    }

    init(id: String, name: String, mime: String? = nil, size: Int? = nil, width: Int? = nil, height: Int? = nil) {
        self.id = id; self.name = name; self.mime = mime; self.size = size; self.width = width; self.height = height
    }

    init?(_ v: JSONValue) {
        guard let id = v["id"]?.stringValue else { return nil }
        self.init(id: id, name: v["name"]?.stringValue ?? id, mime: v["mime"]?.stringValue, size: v["size"]?.intValue,
                  width: v["width"]?.intValue, height: v["height"]?.intValue)
        visionModel = v["vision_model"]?.stringValue
    }

    static func formatSize(_ n: Int) -> String {
        n < 1024 ? "\(n) B" : n < 1_048_576 ? String(format: "%.1f KB", Double(n) / 1024) : String(format: "%.1f MB", Double(n) / 1_048_576)
    }
}

struct WebSource: Equatable { var url: String; var title: String }
struct RagSource: Equatable { var filename: String; var similarity: Double?; var snippet: String? }

/// The end-of-turn `metrics` payload (chatRenderer.js:2034 displayMetrics).
struct Metrics: Equatable {
    var responseTime: Double?
    var inputTokens: Int?
    var outputTokens: Int?
    var tokensPerSecond: Double?
    var contextPercent: Double?
    var contextLength: Int?
    var model: String?
    var estimated = false
    var prepTime: Double?
    var modelWait: Double?

    init?(_ d: [String: JSONValue]) {
        responseTime = d["response_time"]?.doubleValue
        inputTokens = d["input_tokens"]?.intValue
        outputTokens = d["output_tokens"]?.intValue
        tokensPerSecond = d["tokens_per_second"]?.doubleValue
        contextPercent = d["context_percent"]?.doubleValue
        contextLength = d["context_length"]?.intValue
        model = d["model"]?.stringValue
        estimated = d["usage_source"]?.stringValue.map { $0 != "real" } ?? false
        prepTime = d["agent_prep_time"]?.doubleValue
        modelWait = d["agent_model_wait_time"]?.doubleValue
        if responseTime == nil, inputTokens == nil, outputTokens == nil, tokensPerSecond == nil, contextPercent == nil {
            return nil
        }
    }

    /// One footer label: tok/s, else seconds (cost is web-only; the native app has no pricing table).
    var footer: String? {
        if let t = tokensPerSecond, t > 0 { return String(format: "%.1f tok/s", t) }
        if let r = responseTime { return String(format: "%.1fs", r) }
        return nil
    }
}

// MARK: - Live events

extension ChatMessage {
    /// Folds one stream event into this assistant turn. Returns false for events
    /// the caller handles itself (session-level effects).
    @discardableResult
    mutating func apply(_ event: ChatEvent) -> Bool {
        switch event {
        case let .delta(s):
            rounds[rounds.count - 1].text += s
        case let .thinking(s):
            rounds[rounds.count - 1].thinking += s
        case let .toolStart(t):
            rounds[rounds.count - 1].tools.append(ToolCall(tool: t.tool, command: t.command))
        case let .toolProgress(p):
            if let i = rounds[rounds.count - 1].tools.lastIndex(where: { $0.tool == p.tool && $0.running }) {
                rounds[rounds.count - 1].tools[i].tail = p.tail
            }
        case let .toolOutput(t):
            var call = ToolCall(tool: t.tool, command: t.command, output: t.output, exitCode: t.exitCode, running: false)
            call.diff = Self.diff(t.raw["diff"])
            call.screenshot = t.raw["screenshot"]?.stringValue
            call.imageURL = t.raw["image_url"]?.stringValue
            let r = rounds.count - 1
            if let i = rounds[r].tools.lastIndex(where: { $0.tool == t.tool && $0.running }) {
                call.startedAt = rounds[r].tools[i].startedAt
                call.command = t.command ?? rounds[r].tools[i].command
                rounds[r].tools[i] = call
                rounds[r].tools[i].running = false
            } else {
                rounds[r].tools.append(call)
            }
            if let url = call.imageURL, !images.contains(url) { images.append(url) }
        case let .approvalRequired(ask), let .askUser(ask):
            self.ask = ask
        case let .agentStep(round):
            _ = round
            if !(rounds.last?.text.isEmpty ?? true) || !(rounds.last?.tools.isEmpty ?? true) { rounds.append(Round()) }
        case let .usage(u):
            if let m = Metrics(u.raw) { metrics = m }
            if let name = u.model { model = name }
            if let req = u.raw["requested_model"]?.stringValue { requestedModel = req }
        case let .messageSaved(id):
            dbID = id
        case let .error(message, _):
            error = message
        case let .unknown(type, raw):
            return applyTyped(type, raw)
        case .done:
            break
        }
        return true
    }

    private mutating func applyTyped(_ type: String, _ raw: [String: JSONValue]) -> Bool {
        let data = raw["data"]
        switch type {
        case "model_info":
            requestedModel = raw["model"]?.stringValue
            if model == nil { model = requestedModel }
            if let c = raw["character_name"]?.stringValue { characterName = c }
        case "model_actual":
            model = raw["model"]?.stringValue ?? raw["answered_by"]?.stringValue ?? model
            requestedModel = raw["requested_model"]?.stringValue ?? requestedModel
        case "fallback":
            let selected = raw["selected_model"]?.stringValue ?? "model"
            let answered = raw["answered_by"]?.stringValue ?? "another model"
            notes.append("Fallback: \(Self.shortModel(selected)) failed — answered by \(Self.shortModel(answered))")
            model = answered
        case "web_sources":
            webSources = (data?.arrayValue ?? []).compactMap {
                guard let url = $0["url"]?.stringValue else { return nil }
                return WebSource(url: url, title: $0["title"]?.stringValue ?? url)
            }
        case "rag_sources":
            ragSources = (data?.arrayValue ?? []).map {
                RagSource(filename: $0["filename"]?.stringValue ?? "document",
                          similarity: $0["similarity"]?.doubleValue, snippet: $0["snippet"]?.stringValue)
            }
        case "memories_used":
            memories = (data?.arrayValue ?? []).compactMap { $0["text"]?.stringValue }
        case "generated_image":
            if let url = raw["image_url"]?.stringValue ?? raw["url"]?.stringValue, !images.contains(url) { images.append(url) }
        case "rounds_exhausted":
            roundsExhausted = raw["rounds"]?.intValue ?? 0
        case "budget_exceeded":
            notes.append("Tool budget reached (\(raw["used"]?.intValue ?? 0)/\(raw["limit"]?.intValue ?? 0) calls). Agent stopped.")
        case "loop_breaker_triggered", "intent_nudge_exhausted":
            notes.append("[Agent guard: \(raw["message"]?.stringValue ?? raw["reason"]?.stringValue ?? type)]")
        case "agent_terminal", "chat_terminal":
            if let d = data?.objectValue, let m = Metrics(d) { metrics = m }
            if let msg = data?["failure"]?["message"]?.stringValue { error = msg }
        case "tool_approval_resolved":
            break
        default:
            return false
        }
        return true
    }

    static func diff(_ v: JSONValue?) -> ToolCall.Diff? {
        guard let v, let text = v["text"]?.stringValue else { return nil }
        return .init(file: v["file"]?.stringValue ?? "diff", text: text, added: v["added"]?.intValue,
                     removed: v["removed"]?.intValue, newFile: v["new_file"]?.boolValue ?? false)
    }
}

// MARK: - History

extension ChatMessage {
    /// Synthetic prompts the web hides from the transcript (sessions.js history render).
    static let hiddenPrompts = ["Continue where you left off", "Your message was cut off.",
                                "Your previous response was interrupted.", "[Instruction: Rewrite", "[Instruction: Explain"]

    /// Builds a turn from a /api/history row; nil for rows the web doesn't render.
    init?(history row: HistoryMessage, sessionModel: String?) {
        let meta = row.metadata ?? [:]
        if meta["wake_check_in"]?.boolValue == true || meta["hidden_from_user_view"]?.boolValue == true { return nil }
        let content = row.content.stringValue
            ?? (row.content.arrayValue ?? []).compactMap { $0["text"]?.stringValue }.joined(separator: "\n")
        switch row.role {
        case "user":
            if Self.hiddenPrompts.contains(where: { content.hasPrefix($0) || content.contains("[Instruction: ") && $0.hasPrefix("[Instruction") && content.contains($0) }) {
                return nil
            }
            self.init(role: .user, text: Self.stripAttachmentText(content))
            attachments = (meta["attachments"]?.arrayValue ?? []).compactMap(Attachment.init)
        case "assistant":
            if content.hasPrefix("[Task] Self-check:") { return nil }
            self.init(role: .assistant, model: meta["model"]?.stringValue ?? meta["actual_model"]?.stringValue ?? sessionModel)
            requestedModel = meta["requested_model"]?.stringValue
            characterName = meta["character_name"]?.stringValue ?? meta["group_model"]?.stringValue
            if meta["source"]?.stringValue == "slash" || meta["compacted"] != nil { characterName = "Odysseus" }
            rounds = Self.rounds(content: content, meta: meta)
            metrics = Metrics(meta)
            webSources = ((meta["web_sources"] ?? meta["research_sources"])?.arrayValue ?? []).compactMap {
                guard let url = $0["url"]?.stringValue else { return nil }
                return WebSource(url: url, title: $0["title"]?.stringValue ?? url)
            }
            ragSources = (meta["rag_sources"]?.arrayValue ?? []).map {
                RagSource(filename: $0["filename"]?.stringValue ?? "document",
                          similarity: $0["similarity"]?.doubleValue, snippet: $0["snippet"]?.stringValue)
            }
            memories = (meta["memories_used"]?.arrayValue ?? []).compactMap { $0["text"]?.stringValue }
            stopped = meta["stopped"]?.boolValue == true
            cancelled = meta["cancelled"]?.boolValue == true
            variants = (meta["variants"]?.arrayValue ?? []).compactMap {
                guard let raw = $0["raw"]?.stringValue else { return nil }
                return Variant(raw: raw, label: $0["label"]?.stringValue ?? "")
            }
            variantIndex = meta["variantIndex"]?.intValue ?? max(0, variants.count - 1)
            for ev in meta["tool_events"]?.arrayValue ?? [] {
                if let url = ev["image_url"]?.stringValue, !images.contains(url) { images.append(url) }
                // An unresolved question re-opens its card (cleared by the caller if a user turn follows).
                if let a = ev["ask_user"]?.objectValue, a["resolved"] == nil {
                    ask = ChatEvent.AskUser(payload: a)
                }
            }
        default:
            return nil
        }
        dbID = meta["_db_id"]?.stringValue
        edited = meta["edited"]?.boolValue == true
        timestamp = meta["timestamp"]?.stringValue.flatMap { try? Date($0, strategy: .iso8601) } ?? timestamp
    }

    /// Interleaves `round_texts` with `tool_events` grouped by round.
    static func rounds(content: String, meta: [String: JSONValue]) -> [Round] {
        let (thinkInline, reply) = ThinkSplit.split(content)
        let thinking = meta["thinking"]?.stringValue ?? thinkInline
        let thinkingTime = meta["thinking_time"]?.doubleValue
        let events = meta["tool_events"]?.arrayValue ?? []
        let texts = meta["round_texts"]?.arrayValue?.compactMap(\.stringValue) ?? []
        guard !events.isEmpty || texts.count > 1 else {
            return [Round(text: reply, thinking: thinking, thinkingTime: thinkingTime)]
        }
        let maxRound = max(texts.count - 1, events.compactMap { $0["round"]?.intValue }.max() ?? 0)
        var out: [Round] = []
        for r in 0...maxRound {
            var round = Round(text: r < texts.count ? ThinkSplit.split(texts[r]).reply : "")
            round.tools = events.filter { ($0["round"]?.intValue ?? 1) == r || (r == 0 && $0["round"] == nil) }.map { ev in
                var c = ToolCall(tool: ev["tool"]?.stringValue ?? "tool", command: ev["command"]?.stringValue,
                                 output: ev["output"]?.stringValue, exitCode: ev["exit_code"]?.intValue, running: false)
                c.diff = diff(ev["diff"])
                c.screenshot = ev["screenshot"]?.stringValue
                return c
            }
            if !round.text.isEmpty || !round.tools.isEmpty { out.append(round) }
        }
        // Round texts may be missing (older rows): the content is the final reply.
        if texts.isEmpty || out.allSatisfy({ $0.text.isEmpty }) {
            if out.isEmpty { out = [Round()] }
            out[out.count - 1].text = reply
        }
        out[0].thinking = thinking
        out[0].thinkingTime = thinkingTime
        return out
    }

    /// Drops the vision/file blocks the server inlines into user text (chatRenderer.js:2843-2859).
    static func stripAttachmentText(_ s: String) -> String {
        var out = s
        for pattern in [#"\[Image: [^\]]*\]\n[\s\S]*?(?=\n\n|\z)"#, #"=== File: [\s\S]*?(?:=== End|\z)[^\n]*"#,
                        #"\[PDF content\]:[\s\S]*"#, #"\[Image attached: [^\]]*\]"#, #"\[Attached (?:document|non-text) file[^\]]*\]"#] {
            out = out.replacingOccurrences(of: pattern, with: "", options: .regularExpression)
        }
        return out.trimmingCharacters(in: .whitespacesAndNewlines)
    }
}

/// `<think>…</think>` (and thinking/thought) blocks inline in a reply.
enum ThinkSplit {
    static func split(_ s: String) -> (thinking: String, reply: String) {
        guard s.contains("<think") || s.contains("<thought") else { return ("", s) }
        var thinking: [String] = []
        var reply = s
        let pattern = #"<(think|thinking|thought)(?:\s[^>]*)?>([\s\S]*?)(?:</\1>|\z)"#
        guard let re = try? NSRegularExpression(pattern: pattern) else { return ("", s) }
        let ns = s as NSString
        for m in re.matches(in: s, range: NSRange(location: 0, length: ns.length)) {
            thinking.append(ns.substring(with: m.range(at: 2)).trimmingCharacters(in: .whitespacesAndNewlines))
        }
        reply = re.stringByReplacingMatches(in: s, range: NSRange(location: 0, length: ns.length), withTemplate: "")
        return (thinking.joined(separator: "\n\n"), reply.trimmingCharacters(in: .whitespacesAndNewlines))
    }
}

/// The web's plan extraction (chat.js:916): from the first checklist line, else a
/// "Plan" heading, else the whole reply.
enum PlanText {
    static func extract(_ reply: String) -> String {
        let text = ThinkSplit.split(reply).reply
        let lines = text.components(separatedBy: "\n")
        if let i = lines.firstIndex(where: { $0.trimmingCharacters(in: .whitespaces).hasPrefix("- [ ]") }) {
            return lines[i...].joined(separator: "\n").trimmingCharacters(in: .whitespacesAndNewlines)
        }
        if let i = lines.firstIndex(where: { $0.hasPrefix("#") && $0.lowercased().contains("plan") }) {
            return lines[i...].joined(separator: "\n").trimmingCharacters(in: .whitespacesAndNewlines)
        }
        return text
    }
}
