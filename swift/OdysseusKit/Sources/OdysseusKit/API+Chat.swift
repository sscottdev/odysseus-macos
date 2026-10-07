import Foundation

// Chat area API: everything the web chat (static/js/chat.js, chatRenderer.js,
// fileHandler.js, presets.js, modelPicker.js) calls beyond the basic stream.

/// Every field the web composer posts to /api/chat_stream (static/js/chat.js:1830-1931).
public struct ChatRequest: Sendable {
    public var sessionID: String
    public var message: String
    public var mode: ChatMode = .chat
    public var webSearch = false
    /// Upload ids from `uploadFiles` (sent as a JSON string array).
    public var attachments: [String] = []
    public var approval: ToolApproval?
    public var planMode = false
    /// Sent once, with "Execute the approved plan." (≤8192 chars).
    public var approvedPlan: String?
    public var presetID: String?
    public var workspace: String?
    public var selectedModel: String?
    public var selectedEndpointURL: String?
    public var selectedEndpointID: String?
    /// Agent shell access; nil leaves it to the user's privileges.
    public var allowBash: Bool?
    /// No memory recall/save and no history (chat.js:1922).
    public var incognito = false
    /// The document open beside the chat (`active_doc_id`); escalates to agent mode
    /// unless incognito (chat.js:1891-1895).
    public var activeDocID: String?
    /// The email open in the reader (`active_email_uid/folder/account`, chat.js:1864-1875).
    public var activeEmail: (uid: String, folder: String, account: String?)?
    /// Deep research for this turn (`use_research`); forces chat mode, no plan (chat.js:1910-1915).
    public var research = false
    /// False posts `use_rag=false`; the server searches documents when the field is absent.
    public var rag = true

    public init(sessionID: String, message: String) {
        self.sessionID = sessionID
        self.message = message
    }

    var fields: [(String, String)] {
        var f = [("message", message), ("session", sessionID)]
        if let approval {
            f.append(("tool_approval_id", approval.id))
            f.append(("tool_approval_decision", approval.decision.rawValue))
        }
        if let selectedModel { f.append(("selected_model", selectedModel)) }
        if let selectedEndpointURL { f.append(("selected_endpoint_url", selectedEndpointURL)) }
        if let selectedEndpointID { f.append(("selected_endpoint_id", selectedEndpointID)) }
        if !attachments.isEmpty, let json = try? JSONEncoder().encode(attachments) {
            f.append(("attachments", String(decoding: json, as: UTF8.self)))
        }
        if let activeDocID { f.append(("active_doc_id", activeDocID)) }
        if let e = activeEmail {
            f.append(("active_email_uid", e.uid))
            f.append(("active_email_folder", e.folder.isEmpty ? "INBOX" : e.folder))
            if let a = e.account, !a.isEmpty { f.append(("active_email_account", a)) }
        }
        let research = research && approval == nil
        let plan = planMode && !research
        // Plan mode, an approved plan and an open document force agent mode (chat.js:1880-1896).
        let agent = mode == .agent || plan || approvedPlan != nil || (activeDocID != nil && !incognito)
        // Research always runs in chat mode (chat.js:1910-1915).
        f.append(("mode", agent && !research ? "agent" : "chat"))
        f.append(("plan_mode", plan ? "true" : "false"))
        if !plan, let approvedPlan { f.append(("approved_plan", String(approvedPlan.prefix(8192)))) }
        if agent {
            f.append(("allow_web_search", webSearch ? "true" : "false"))
        } else if webSearch {
            f.append(("use_web", "true"))
        }
        if research { f.append(("use_research", "true")) }
        if agent, let allowBash { f.append(("allow_bash", allowBash ? "true" : "false")) }
        if !rag { f.append(("use_rag", "false")) }
        if let workspace, !workspace.isEmpty { f.append(("workspace", workspace)) }
        if let presetID { f.append(("preset_id", presetID)) }
        if incognito { f.append(("incognito", "true")) }
        return f
    }
}

/// One file of POST /api/upload (routes/upload_routes.py:293-318).
public struct UploadedFile: Decodable, Sendable, Equatable {
    public var id: String
    public var name: String
    public var mime: String?
    public var size: Int?
    public var width: Int?
    public var height: Int?
}

/// POST /api/session/{sid}/fork (routes/history/history_routes.py:596).
public struct ForkResult: Decodable, Sendable {
    public var id: String
    public var name: String
}

/// GET /api/session/{sid}/context (routes/history/history_routes.py:664).
public struct ContextInfo: Decodable, Sendable {
    public var usedTokens: Int?
    public var contextLength: Int?
    public var contextPercent: Double?
    public var model: String?
    public var messages: Int?
    public var canCompact: Bool?
}

/// A saved persona (GET /api/presets/templates, routes/preset_routes.py:52).
public struct PresetTemplate: Decodable, Sendable, Identifiable, Equatable {
    public var id: String
    public var name: String
    public var systemPrompt: String?
    public var temperature: Double?
    public var maxTokens: Int?
}

/// The `custom` entry of GET /api/presets, the only preset the web UI applies.
public struct CustomPreset: Codable, Sendable, Equatable {
    public var name: String = ""
    public var characterName: String?
    public var enabled: Bool? = true
    public var temperature: Double = 1.0
    public var maxTokens: Int = 0
    public var systemPrompt: String = ""
    public var injectPrefix: String = ""
    public var injectSuffix: String = ""
    public init() {}

    /// Active when enabled and anything differs from the defaults (presets.js:810-819).
    public var isActive: Bool {
        enabled != false && (!name.isEmpty || !systemPrompt.isEmpty || !injectPrefix.isEmpty
            || !injectSuffix.isEmpty || temperature != 1.0 || maxTokens != 0)
    }
}

extension GeneratedImage: Hashable {
    /// From a chat payload: `generated_image`, `tool_output` or a history tool event
    /// (src/agent_loop.py:6038-6054, 6207-6209). Nil when there's no image url.
    public init?(chatEvent raw: [String: JSONValue]) {
        guard let url = raw["image_url"]?.stringValue ?? raw["url"]?.stringValue, !url.isEmpty else { return nil }
        self.url = url
        galleryID = raw["image_id"]?.stringValue ?? raw["image_id"]?.intValue.map(String.init)
        prompt = raw["image_prompt"]?.stringValue
        model = raw["image_model"]?.stringValue
        size = raw["image_size"]?.stringValue
        quality = raw["image_quality"]?.stringValue
    }

    /// Download name: the prompt's first 40 letters and digits (chatRenderer.js:1488).
    public var fileName: String {
        let base = String((prompt ?? "").filter { $0.isLetter || $0.isNumber }.prefix(40))
        return (base.isEmpty ? "image" : base) + ".png"
    }

    public static func == (a: Self, b: Self) -> Bool {
        a.url == b.url && a.galleryID == b.galleryID && a.prompt == b.prompt && a.model == b.model
            && a.size == b.size && a.quality == b.quality
    }

    public func hash(into h: inout Hasher) { h.combine(url); h.combine(galleryID) }
}

/// A route that answered 200 with `{"success": false, "message": ...}`.
public struct ServerMessage: LocalizedError, Sendable {
    public var message: String
    public init(_ message: String) { self.message = message }
    public var errorDescription: String? { message }
}

/// POST /api/shell/exec reply (routes/shell_routes.py:960-976).
public struct CodeRunResult: Decodable, Sendable {
    public var stdout: String?
    public var stderr: String?
    public var exitCode: Int?
}

extension OdysseusClient {
    // MARK: Streaming

    public func chatStream(_ r: ChatRequest) async throws -> ChatStream {
        var req = request("api/chat_stream", method: "POST", form: r.fields)
        let tz = TimeZone.current
        req.setValue(String(tz.secondsFromGMT() / 60), forHTTPHeaderField: "X-Tz-Offset")
        req.setValue(tz.identifier, forHTTPHeaderField: "X-Tz-Name")
        let (response, stream) = try await sse(req) { ChatEvent($0) }
        return (response.value(forHTTPHeaderField: "X-Odysseus-Run-Id"), stream)
    }

    /// "Rewrite shorter" / "Explain simpler" (POST /api/rewrite, chat.js:6420): streams deltas.
    public func rewrite(sessionID: String, original: String, instruction: String) async throws
        -> AsyncThrowingStream<ChatEvent, Error>
    {
        let req = try jsonRequest("api/rewrite", ["session_id": sessionID, "original_text": original,
                                                  "instruction": instruction])
        return try await sse(req) { ChatEvent($0) }.1
    }

    // MARK: Attachments

    /// Multipart POST /api/upload, field `files` (fileHandler.js:295-311).
    public func uploadFiles(_ urls: [URL], sessionID: String?) async throws -> [UploadedFile] {
        struct Reply: Decodable { var files: [UploadedFile] }
        let reply: Reply = try await upload("api/upload", files: urls.map { ("files", $0) },
                                            fields: sessionID.map { [("session_id", $0)] } ?? [])
        return reply.files
    }

    /// Server path of an upload; `thumb` asks for the ≤320px JPEG.
    public func uploadPath(_ id: String, thumb: Bool = false) -> String {
        "api/upload/\(id)" + (thumb ? "?thumb=1" : "")
    }

    // MARK: History edits (routes/history/history_routes.py)

    /// Keeps the first `keepCount` messages (regenerate / edit & resend).
    public func truncate(sessionID: String, keepCount: Int) async throws {
        try await postJSON("api/session/\(sessionID)/truncate", ["keep_count": keepCount])
    }

    public func deleteMessages(sessionID: String, ids: [String]) async throws {
        try await postJSON("api/session/\(sessionID)/delete-messages", ["msg_ids": ids])
    }

    public func editMessage(sessionID: String, messageID: String, content: String) async throws {
        try await postJSON("api/session/\(sessionID)/edit-message", ["msg_id": messageID, "content": content])
    }

    public func fork(sessionID: String, keepCount: Int) async throws -> ForkResult {
        try decode(try await raw(jsonRequest("api/session/\(sessionID)/fork", ["keep_count": keepCount]), check: true).0)
    }

    public func markStopped(sessionID: String) async throws {
        try await postJSON("api/session/\(sessionID)/mark-stopped", [:])
    }

    /// Merges the hidden "continue" turn into the previous reply.
    public func mergeLastAssistant(sessionID: String, separator: String) async throws {
        try await postJSON("api/session/\(sessionID)/merge-last-assistant", ["separator": separator])
    }

    /// Stores regenerate variants: `{"variants": [{"raw", "label"}], "variantIndex": n}`.
    public func updateLastMeta(sessionID: String, metadata: [String: JSONValue]) async throws {
        let data = try JSONEncoder().encode(JSONValue.object(["metadata": .object(metadata)]))
        var req = request("api/session/\(sessionID)/update-last-meta", method: "POST")
        req.setValue("application/json", forHTTPHeaderField: "Content-Type")
        req.httpBody = data
        _ = try await raw(req, check: true)
    }

    /// Appends rows without running the model (cancelled bubbles, group chat).
    public func injectMessages(sessionID: String, messages: [[String: JSONValue]]) async throws {
        let data = try JSONEncoder().encode(JSONValue.object(["messages": .array(messages.map { .object($0) })]))
        var req = request("api/session/\(sessionID)/inject_messages", method: "POST")
        req.setValue("application/json", forHTTPHeaderField: "Content-Type")
        req.httpBody = data
        _ = try await raw(req, check: true)
    }

    // MARK: Session model & context

    /// PATCH /api/session/{sid} with the picked route (modelPicker.js:706-711).
    public func switchModel(sessionID: String, model: String, endpointURL: String, endpointID: String?) async throws {
        var fields = [("model", model), ("endpoint_url", endpointURL)]
        if let endpointID { fields.append(("endpoint_id", endpointID)) }
        try await call("api/session/\(sessionID)", method: "PATCH", fields: fields)
    }

    /// `refresh` re-probes endpoints instead of using the 30s server cache.
    public func models(refresh: Bool) async throws -> [ModelEndpoint] {
        struct Reply: Decodable { var items: [ModelEndpoint] }
        let reply: Reply = try await getJSON("api/models", query: refresh ? ["refresh": "true"] : [:])
        return reply.items
    }

    public func context(sessionID: String) async throws -> ContextInfo {
        try await getJSON("api/session/\(sessionID)/context")
    }

    public func compact(sessionID: String) async throws {
        try await postJSON("api/session/\(sessionID)/compact", [:])
    }

    // MARK: Presets (routes/preset_routes.py)

    public func customPreset() async throws -> CustomPreset? {
        let all: [String: JSONValue] = try await getJSON("api/presets")
        guard let custom = all["custom"] else { return nil }
        let decoder = JSONDecoder()
        decoder.keyDecodingStrategy = .convertFromSnakeCase
        return try? decoder.decode(CustomPreset.self, from: JSONEncoder().encode(custom))
    }

    public func saveCustomPreset(_ p: CustomPreset) async throws {
        let _: Ignored = try await sendJSON("api/presets/custom", body: p)
    }

    public func presetTemplates() async throws -> [PresetTemplate] {
        try await getJSON("api/presets/templates")
    }

    /// Upserts a saved persona (admin only; an empty id makes a new one). preset_routes.py:56-64.
    public func savePresetTemplate(id: String, name: String, systemPrompt: String, temperature: Double,
                                   maxTokens: Int) async throws {
        try await presetReply(jsonRequest("api/presets/templates", [
            "id": id, "name": name, "system_prompt": systemPrompt,
            "temperature": temperature, "max_tokens": maxTokens,
        ]))
    }

    public func deletePresetTemplate(id: String) async throws {
        try await presetReply(request("api/presets/templates/\(id)", method: "DELETE"))
    }

    /// AI expand: turns a name and notes into a full character prompt (preset_routes.py:73-111).
    public func expandPreset(name: String, prompt: String, model: String) async throws -> String {
        struct Reply: Decodable { var success: Bool; var prompt: String?; var message: String? }
        let r: Reply = try decode(try await raw(jsonRequest("api/presets/expand",
            ["name": name, "prompt": prompt, "model": model]), check: true).0)
        guard r.success, let p = r.prompt else { throw ServerMessage(r.message ?? "Expand failed") }
        return p
    }

    /// These routes answer 200 with `{"success": false, "message"}` on failure.
    private func presetReply(_ req: URLRequest) async throws {
        struct Reply: Decodable { var success: Bool?; var message: String? }
        let r: Reply = try decode(try await raw(req, check: true).0)
        if r.success == false { throw ServerMessage(r.message ?? "Failed") }
    }

    // MARK: Vision / OCR text of an image upload (routes/upload_routes.py:451-524)

    /// The cached caption/OCR text, computed on first read; `force` re-runs the vision model.
    public func visionText(uploadID: String, force: Bool = false) async throws -> String {
        struct Reply: Decodable { var text: String? }
        let r: Reply = try await getJSON("api/upload/\(uploadID)/vision", query: force ? ["force": "1"] : [:])
        return r.text ?? ""
    }

    /// Saves a corrected text; later turns treat it as authoritative.
    public func setVisionText(uploadID: String, text: String) async throws {
        var req = try jsonRequest("api/upload/\(uploadID)/vision", ["text": text])
        req.httpMethod = "PUT"
        _ = try await raw(req, check: true)
    }

    // MARK: Workspace, code runner

    /// GET /api/workspace/vet: the canonical path, or nil when the folder can't be used.
    public func vetWorkspace(_ path: String) async throws -> String? {
        struct Reply: Decodable { var ok: Bool; var path: String? }
        let reply: Reply = try await getJSON("api/workspace/vet", query: ["path": path])
        return reply.ok ? reply.path : nil
    }

    /// Code-block Run (static/js/codeRunner.js:311-355): python or bash, run on the
    /// server via /api/shell/exec (admin only, 30s limit). The source travels base64
    /// so quoting can't break the command.
    public func runCode(_ code: String, language: String) async throws -> CodeRunResult {
        let b64 = Data(code.utf8).base64EncodedString()
        let python = ["python", "py", "python3"].contains(language.lowercased())
        let command = python
            ? "python3 -c \"import base64; exec(base64.b64decode('\(b64)').decode('utf-8'))\""
            : "python3 -c \"import base64, subprocess, sys; sys.exit(subprocess.run(['bash','-c',base64.b64decode('\(b64)').decode('utf-8')]).returncode)\""
        return try await shell(command)
    }

    /// POST /api/shell/exec (admin only): `/sh` and the code runner.
    public func shell(_ command: String) async throws -> CodeRunResult {
        try decode(try await raw(jsonRequest("api/shell/exec", ["command": command]), check: true).0)
    }

    // MARK: Slash commands (static/js/slashCommands.js)

    /// Persists a slash-command echo or reply (`metadata.source = "slash"` keeps it out of model context).
    public func addMessage(sessionID: String, role: String, content: String) async throws {
        try await postJSON("api/session/\(sessionID)/message",
                           ["role": role, "content": content, "metadata": ["source": "slash"]])
    }

    public func archiveSession(id: String) async throws {
        try await call("api/session/\(id)/archive", method: "POST")
    }

    public func setImportant(id: String, _ important: Bool) async throws {
        try await call("api/session/\(id)/important", method: "POST", fields: [("important", important ? "true" : "false")])
    }

    /// GET /api/session/{sid}/export?fmt=md|json|txt|html
    public func exportSession(id: String, format: String) async throws -> Data {
        try await data("api/session/\(id)/export", query: ["fmt": format])
    }

    public func autoSortSessions() async throws -> JSONValue {
        try await sendJSON("api/sessions/auto-sort", body: [String: String]())
    }

    public struct SlashSkill: Decodable, Sendable { public var token: String; public var name: String; public var category: String?; public var help: String?; public var usage: String? }

    public func skillsCatalog() async throws -> [SlashSkill] {
        struct Reply: Decodable { var skills: [SlashSkill] }
        let r: Reply = try await getJSON("api/skills/slash-catalog")
        return r.skills
    }

    /// Returns the prompt to send as the next chat message.
    public func invokeSkill(_ name: String, request: String) async throws -> String {
        struct Reply: Decodable { var message: String? }
        let r: Reply = try decode(try await raw(jsonRequest("api/skills/\(name)/invoke", ["request": request]), check: true).0)
        return r.message ?? request
    }

    /// GET /api/search: message hits across chats.
    public func searchChats(_ q: String) async throws -> [JSONValue] {
        try await getJSON("api/search", query: ["q": q, "limit": "20"])
    }

    public func addMemory(_ text: String) async throws {
        try await postJSON("api/memory/add", ["text": text, "category": "fact", "source": "user"])
    }

    public func searchMemories(_ q: String) async throws -> [JSONValue] {
        let r: JSONValue = try await sendForm("api/memory/search", fields: [("query", q)])
        return r["memories"]?.arrayValue ?? []
    }

    public func addNote(_ title: String, label: String? = nil) async throws {
        var body: [String: Any] = ["title": title, "content": "", "note_type": "note", "source": "slash"]
        if let label { body["label"] = label }
        try await postJSON("api/notes", body)
    }

    /// Loosely shaped GETs the slash commands print (/api/ping, /api/mcp/servers, /api/db/stats).
    public func slashInfo(_ path: String) async throws -> JSONValue {
        try await getJSON(path)
    }

    // MARK: Plumbing

    func jsonRequest(_ path: String, _ body: [String: Any]) throws -> URLRequest {
        var req = request(path, method: "POST")
        req.setValue("application/json", forHTTPHeaderField: "Content-Type")
        req.httpBody = try JSONSerialization.data(withJSONObject: body)
        return req
    }

    /// JSON POST with keys sent verbatim (the history routes read `keep_count`, `msg_ids`, …).
    func postJSON(_ path: String, _ body: [String: Any]) async throws {
        _ = try await raw(jsonRequest(path, body), check: true)
    }
}

extension ChatEvent.AskUser {
    /// An `ask_user` payload read back from history (`metadata.tool_events[].ask_user`).
    public init(payload: [String: JSONValue]) { self.init(payload) }
}
