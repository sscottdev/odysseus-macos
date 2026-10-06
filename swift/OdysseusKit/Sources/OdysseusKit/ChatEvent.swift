import Foundation

/// One event from `/api/chat_stream` or `/api/chat/resume`.
///
/// Wire format: each SSE `data:` is a JSON object. Typed events carry a `"type"`
/// key; text chunks are untyped `{"delta": "...", "thinking"?: true}`; errors
/// arrive as `event: error` or an untyped `{"error": ..., "status": ...}`.
public enum ChatEvent: Sendable, Equatable {
    case delta(String)
    case thinking(String)
    case toolStart(ToolStart)
    case toolProgress(ToolProgress)
    case toolOutput(ToolOutput)
    /// `ask_user` whose `kind` is `tool_approval`. Answer via `chatStream(..., approval:)`.
    case approvalRequired(AskUser)
    case askUser(AskUser)
    case agentStep(round: Int)
    /// From `usage` or the end-of-turn `metrics` event (the server folds usage into metrics).
    case usage(Usage)
    case messageSaved(id: String)
    case error(message: String, status: Int?)
    case done
    /// Any other `type` (there are ~45: model_info, web_sources, plan_update, doc_update, ...).
    case unknown(type: String, raw: [String: JSONValue])

    public struct ToolStart: Sendable, Equatable {
        public var tool: String
        public var command: String?
        public var fullCommand: String?
        public var round: Int?
    }

    public struct ToolProgress: Sendable, Equatable {
        public var tool: String
        public var round: Int?
        public var elapsedSeconds: Double?
        public var tail: String?
    }

    public struct ToolOutput: Sendable, Equatable {
        public var tool: String
        public var command: String?
        public var output: String?
        public var exitCode: Int?
        /// Full payload: doc_id, image_url, diff, screenshot, ui_event, ...
        public var raw: [String: JSONValue]
    }

    public struct AskUser: Sendable, Equatable {
        public struct Option: Sendable, Equatable {
            public var label: String
            /// Set for tool approvals (`approve`, `approve_task`, `deny`); nil for agent questions.
            public var value: String?
            public var description: String?
        }
        public var kind: String?
        public var approvalID: String?
        public var question: String
        public var description: String?
        public var options: [Option]
        public var multi: Bool
        public var raw: [String: JSONValue]
    }

    public struct Usage: Sendable, Equatable {
        public var inputTokens: Int?
        public var outputTokens: Int?
        public var tokensPerSecond: Double?
        public var model: String?
        public var raw: [String: JSONValue]
    }

    public init(_ message: SSEMessage) {
        if message.data == "[DONE]" { self = .done; return }
        guard let data = message.data.data(using: .utf8),
              let obj = (try? JSONDecoder().decode(JSONValue.self, from: data))?.objectValue
        else {
            self = message.event == "error"
                ? .error(message: message.data, status: nil)
                : .unknown(type: message.event ?? "", raw: ["data": .string(message.data)])
            return
        }
        let type = obj["type"]?.stringValue

        if message.event == "error" || (type == nil && obj["error"] != nil) {
            let text = obj["error"]?.stringValue ?? obj["text"]?.stringValue ?? obj["error"]?["message"]?.stringValue
            self = .error(message: text ?? "Unknown error", status: obj["status"]?.intValue)
            return
        }
        if type == nil, let delta = obj["delta"]?.stringValue {
            self = obj["thinking"]?.boolValue == true ? .thinking(delta) : .delta(delta)
            return
        }

        switch type {
        case "tool_start":
            self = .toolStart(.init(
                tool: obj["tool"]?.stringValue ?? "",
                command: obj["command"]?.stringValue,
                fullCommand: obj["full_command"]?.stringValue,
                round: obj["round"]?.intValue))
        case "tool_progress":
            self = .toolProgress(.init(
                tool: obj["tool"]?.stringValue ?? "",
                round: obj["round"]?.intValue,
                elapsedSeconds: obj["elapsed_s"]?.doubleValue,
                tail: obj["tail"]?.stringValue))
        case "tool_output":
            self = .toolOutput(.init(
                tool: obj["tool"]?.stringValue ?? "",
                command: obj["command"]?.stringValue,
                output: obj["output"]?.stringValue,
                exitCode: obj["exit_code"]?.intValue,
                raw: obj))
        case "ask_user":
            let ask = AskUser(obj["data"]?.objectValue ?? [:])
            self = ask.kind == "tool_approval" ? .approvalRequired(ask) : .askUser(ask)
        case "agent_step":
            self = .agentStep(round: obj["round"]?.intValue ?? 0)
        case "usage", "metrics":
            let d = obj["data"]?.objectValue ?? [:]
            self = .usage(.init(
                inputTokens: d["input_tokens"]?.intValue,
                outputTokens: d["output_tokens"]?.intValue,
                tokensPerSecond: d["tokens_per_second"]?.doubleValue,
                model: d["model"]?.stringValue,
                raw: d))
        case "message_saved":
            // id is ChatMessage.id, a String column (core/database.py:262).
            self = obj["id"]?.stringValue.map { .messageSaved(id: $0) } ?? .unknown(type: "message_saved", raw: obj)
        default:
            self = .unknown(type: type ?? "", raw: obj)
        }
    }
}

extension ChatEvent.AskUser {
    init(_ d: [String: JSONValue]) {
        kind = d["kind"]?.stringValue
        approvalID = d["approval_id"]?.stringValue
        question = d["question"]?.stringValue ?? ""
        description = d["description"]?.stringValue
        options = (d["options"]?.arrayValue ?? []).map {
            Option(label: $0["label"]?.stringValue ?? "",
                   value: $0["value"]?.stringValue,
                   description: $0["description"]?.stringValue)
        }
        multi = d["multi"]?.boolValue ?? false
        raw = d
    }
}

/// Document events inside a chat stream (src/agent_loop.py:2131-2146, 5918-5922, 6153-6166).
/// The web hands these to its doc editor (document.js streamDocOpen / handleDocUpdate /
/// handleDocSuggestions); natively the docs screen subscribes through the chat.
public enum DocStreamEvent: Sendable, Equatable {
    /// A document tool started writing; title and language are empty for `update_document`.
    case open(title: String, language: String)
    /// The full content so far (replaces, never appends: document.js:10485-10517).
    case delta(content: String)
    /// The saved document (`doc_update`, also synthesised from a document tool's `tool_output`).
    case update(Update)
    case suggestions(docID: String, [Suggestion])

    public struct Update: Sendable, Equatable {
        public var docID: String
        public var title: String?
        public var language: String?
        public var content: String?
        public var version: Int?
    }

    public struct Suggestion: Sendable, Equatable {
        public var id: String
        public var find: String
        public var replace: String
        public var reason: String?
    }

    /// Parses one typed event; nil for anything that isn't about a document.
    public init?(type: String, _ raw: [String: JSONValue]) {
        switch type {
        case "doc_stream_open":
            self = .open(title: raw["title"]?.stringValue ?? "", language: raw["language"]?.stringValue ?? "")
        case "doc_stream_delta":
            self = .delta(content: raw["content"]?.stringValue ?? "")
        case "doc_update":
            guard let id = raw["doc_id"]?.stringValue else { return nil }
            self = .update(.init(docID: id, title: raw["title"]?.stringValue, language: raw["language"]?.stringValue,
                                 content: raw["content"]?.stringValue, version: raw["version"]?.intValue))
        case "doc_suggestions":
            guard let id = raw["doc_id"]?.stringValue else { return nil }
            self = .suggestions(docID: id, (raw["suggestions"]?.arrayValue ?? []).compactMap {
                guard let sid = $0["id"]?.stringValue ?? $0["id"]?.intValue.map(String.init) else { return nil }
                return Suggestion(id: sid, find: $0["find"]?.stringValue ?? "", replace: $0["replace"]?.stringValue ?? "",
                                  reason: $0["reason"]?.stringValue)
            })
        case "tool_output":
            // Document tools also carry the result on tool_output (agent_loop.py:6006-6014, chat.js:3750-3763).
            guard let id = raw["doc_id"]?.stringValue else { return nil }
            self = .update(.init(docID: id, title: raw["document_title"]?.stringValue,
                                 language: raw["document_language"]?.stringValue,
                                 content: raw["document_content"]?.stringValue,
                                 version: raw["document_version"]?.intValue))
        default:
            return nil
        }
    }
}

extension ChatEvent {
    /// The document event this is, if any.
    public var docEvent: DocStreamEvent? {
        switch self {
        case let .unknown(type, raw): DocStreamEvent(type: type, raw)
        case let .toolOutput(t): DocStreamEvent(type: "tool_output", t.raw)
        default: nil
        }
    }
}
