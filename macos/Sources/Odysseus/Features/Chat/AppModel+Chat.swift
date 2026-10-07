import AppKit
import Foundation
import OdysseusKit

/// A file waiting in the composer's attach strip (web: fileHandler.js pending list).
struct PendingAttachment: Identifiable, Equatable {
    let id = UUID()
    var url: URL
    var name: String { url.lastPathComponent }
    var isImage: Bool { ["png", "jpg", "jpeg", "gif", "webp", "bmp", "heic", "tiff"].contains(url.pathExtension.lowercased()) }
}

/// The chat area's behaviour (web: static/js/chat.js, sessions.js, modelPicker.js).
extension AppModel {
    static let historyPage = 50
    static let continuePrompt = "Your previous response was interrupted. It ended with:"
    static let continueSeparator = "\n\n*(continued)*\n\n"

    // MARK: Sessions

    func newChat() {
        feature = .chat
        detachStream()
        selectedSessionID = nil
        messages = []
        context = nil
        hasMoreBefore = false
    }

    func open(_ id: String) async {
        feature = .chat
        guard id != selectedSessionID || messages.isEmpty else { return }
        detachStream()
        selectedSessionID = id
        messages = []
        context = nil
        guard let history = try? await client.history(sessionID: id, limit: Self.historyPage),
              selectedSessionID == id else { return }
        historyOffset = history.offset ?? 0
        hasMoreBefore = history.hasMoreBefore ?? false
        messages = Self.render(history)
        if let name = history.model {
            if let ep = endpoints.first(where: { $0.url == history.endpointUrl && $0.models.contains(name) })
                ?? endpoints.first(where: { $0.models.contains(name) || ($0.modelsExtra ?? []).contains(name) }) {
                model = (ep, name)
            }
        }
        await refreshContext()
        // A run still going server-side (left mid-stream, app relaunched): reattach.
        if (try? await client.isStreaming(sessionID: id)) == true, selectedSessionID == id {
            resume(id)
        }
    }

    /// Older page, prepended (web: scrollTop ≤ 90 loads more, sessions.js:191-250).
    func loadOlder() async {
        guard let sid = selectedSessionID, hasMoreBefore, historyOffset > 0 else { return }
        let offset = max(0, historyOffset - Self.historyPage)
        guard let h = try? await client.history(sessionID: sid, limit: historyOffset - offset, offset: offset),
              sid == selectedSessionID else { return }
        historyOffset = offset
        hasMoreBefore = offset > 0
        messages.insert(contentsOf: Self.render(h), at: 0)
    }

    static func render(_ history: History) -> [ChatMessage] {
        var out = history.history.compactMap { ChatMessage(history: $0, sessionModel: history.model) }
        // A question card stays open only if nothing was said after it.
        for i in out.indices where out[i].ask != nil && i < out.count - 1 { out[i].ask = nil }
        return out
    }

    /// Re-reads the transcript in place (after rich agent turns, compaction).
    func reloadHistory() async {
        guard let sid = selectedSessionID, let h = try? await client.history(sessionID: sid, limit: Self.historyPage),
              sid == selectedSessionID else { return }
        historyOffset = h.offset ?? 0
        hasMoreBefore = h.hasMoreBefore ?? false
        messages = Self.render(h)
    }

    /// Fills in `_db_id`s for turns rendered live, aligning roles from the end.
    func syncIDs() async {
        guard let sid = selectedSessionID, let h = try? await client.history(sessionID: sid, limit: Self.historyPage),
              sid == selectedSessionID else { return }
        let rows = h.history.filter { $0.role == "user" || $0.role == "assistant" }
        var j = rows.count - 1
        for i in messages.indices.reversed() where j >= 0 {
            let role: ChatMessage.Role = rows[j].role == "user" ? .user : .assistant
            guard role == messages[i].role else { continue }
            if messages[i].dbID == nil { messages[i].dbID = rows[j].metadata?["_db_id"]?.stringValue }
            j -= 1
        }
    }

    /// Server-side position of a message, for truncate/fork `keep_count`.
    func serverIndex(of id: UUID) async -> Int? {
        guard let sid = selectedSessionID, let target = messages.first(where: { $0.id == id }) else { return nil }
        if target.dbID == nil { await syncIDs() }
        guard let dbID = messages.first(where: { $0.id == id })?.dbID,
              let full = try? await client.history(sessionID: sid) else {
            return messages.firstIndex { $0.id == id }.map { historyOffset + $0 }
        }
        return full.history.firstIndex { $0.metadata?["_db_id"]?.stringValue == dbID }
    }

    func refreshContext() async {
        guard let sid = selectedSessionID else { context = nil; return }
        context = try? await client.context(sessionID: sid)
    }

    func compact() async {
        guard let sid = selectedSessionID else { return }
        do {
            try await client.compact(sessionID: sid)
            await reloadHistory()
            await refreshContext()
            notify("Context compacted — older messages summarized")
        } catch { notify(Self.describe(error)) }
    }

    func notify(_ text: String) {
        toast = text
        Task { @MainActor in
            try? await Task.sleep(for: .seconds(3))
            if toast == text { toast = nil }
        }
    }

    // MARK: Model picker

    func pick(_ ep: ModelEndpoint, _ name: String) async {
        model = (ep, name)
        var recent = UserDefaults.standard.stringArray(forKey: "odysseus-model-recent") ?? []
        let key = "\(ep.endpointId)::\(name)"
        recent.removeAll { $0 == key }
        recent.insert(key, at: 0)
        UserDefaults.standard.set(Array(recent.prefix(5)), forKey: "odysseus-model-recent")
        if let sid = selectedSessionID {
            do { try await client.switchModel(sessionID: sid, model: name, endpointURL: ep.url, endpointID: ep.endpointId) }
            catch { notify(Self.describe(error)); return }
        }
        notify("Using \(ChatMessage.shortModel(name))")
    }

    func refreshModels(force: Bool) async {
        if let fresh = try? await client.models(refresh: force) { endpoints = fresh }
    }

    // MARK: Composer

    /// Enter in the composer: slash command, queue while streaming, or send.
    func submit() {
        let text = draft.trimmingCharacters(in: .whitespacesAndNewlines)
        if isStreaming {
            guard !text.isEmpty else { return }
            queued.append(text)
            draft = ""
            notify("Queued — sends when this reply finishes")
            return
        }
        guard !text.isEmpty || !pending.isEmpty else { return }
        draft = ""
        if text.hasPrefix("/") || text.hasPrefix("!"), pending.isEmpty {
            Task {
                if await SlashCommands.run(text, model: self) { return }
                send(text)
            }
            return
        }
        send(text)
    }

    func addFiles(_ urls: [URL]) {
        let room = 10 - pending.count
        if urls.count > room { notify("Max 10 files allowed") }
        pending += urls.prefix(max(0, room)).map { PendingAttachment(url: $0) }
    }

    /// Pasted image data goes through a temp file so upload can stream it.
    func addPastedImage(_ data: Data) {
        let url = FileManager.default.temporaryDirectory.appending(path: "paste-\(UUID().uuidString.prefix(8)).png")
        if (try? data.write(to: url)) != nil { addFiles([url]) }
    }

    // MARK: Sending

    /// Starts a turn. `hideUser` re-sends without a new bubble (regenerate, continue).
    func send(_ text: String, attachments carried: [Attachment] = [], hideUser: Bool = false,
              approval: ToolApproval? = nil, approvedPlan: String? = nil,
              variantsFrom previous: ChatMessage? = nil, continuing: UUID? = nil) {
        guard !isStreaming else { return }
        let files = pending
        guard !text.isEmpty || approval != nil || !files.isEmpty || !carried.isEmpty else { return }
        for i in messages.indices { messages[i].ask = nil }
        var userID: UUID?
        if approval == nil, !hideUser {
            chat.recoveries = 0
            var user = ChatMessage(role: .user, text: text)
            user.attachments = carried + files.map { Attachment(id: "", name: $0.name) }
            userID = user.id
            messages.append(user)
        }
        var reply = ChatMessage(role: .assistant, model: model?.name)
        if let previous {
            reply.variants = previous.variants.isEmpty ? [.init(raw: previous.text, label: "original")] : previous.variants
        }
        let replyID = reply.id
        messages.append(reply)
        isStreaming = true
        let plan = planMode
        streamTask = Task {
            var ids = carried.map(\.id)
            if !files.isEmpty {
                do {
                    let up = try await client.uploadFiles(files.map(\.url), sessionID: selectedSessionID)
                    ids += up.map(\.id)
                    pending.removeAll { p in files.contains(p) }
                    if let u = userID, let i = messages.firstIndex(where: { $0.id == u }) {
                        messages[i].attachments = carried + up.map {
                            Attachment(id: $0.id, name: $0.name, mime: $0.mime, size: $0.size, width: $0.width, height: $0.height)
                        }
                    }
                } catch {
                    messages.removeAll { $0.id == replyID || $0.id == userID }
                    isStreaming = false
                    notify("Upload failed: \(Self.describe(error)). Attachment kept so you can retry.")
                    return
                }
            }
            await stream(text, attachments: ids, approval: approval, approvedPlan: approvedPlan,
                         planMode: plan, replyID: replyID, continuing: continuing)
        }
    }

    private func request(_ sid: String, _ text: String) -> ChatRequest {
        var r = ChatRequest(sessionID: sid, message: text)
        r.mode = mode
        r.webSearch = webSearch
        r.workspace = mode == .agent ? workspace : nil
        r.allowBash = allowBash
        r.incognito = incognito
        if !chat.may("can_use_agent") { r.mode = .chat }
        r.activeDocID = chat.activeDocID
        r.activeEmail = chat.activeEmail.map { ($0.uid, $0.folder, $0.account) }
        r.research = chat.research && researchAvailable
        r.rag = chat.rag
        if let m = model {
            r.selectedModel = m.name
            r.selectedEndpointID = m.endpoint.endpointId
            r.selectedEndpointURL = m.endpoint.url
        }
        if let p = preset, p.isActive {
            r.presetID = "custom"
            if !text.isEmpty, !(p.injectPrefix + p.injectSuffix).isEmpty {
                r.message = [p.injectPrefix, text, p.injectSuffix].filter { !$0.isEmpty }.joined(separator: " ")
            }
        }
        return r
    }

    private func stream(_ text: String, attachments: [String], approval: ToolApproval?, approvedPlan: String?,
                        planMode plan: Bool, replyID: UUID, continuing: UUID?) async {
        var recovered = false
        do {
            if selectedSessionID == nil {
                let session = try await client.createSession(name: incognito ? "Nobody" : "",
                    endpointID: model?.endpoint.endpointId, model: model?.name, endpointURL: model?.endpoint.url)
                selectedSessionID = session.id
                await refreshSessions()
            }
            guard let sid = selectedSessionID else { return }
            var r = request(sid, text)
            r.attachments = attachments
            r.approval = approval
            r.planMode = plan && approval == nil
            r.approvedPlan = approvedPlan
            // Research runs once (chat.js:2074-2078).
            if r.research { chat.research = false }
            let s = try await client.chatStream(r)
            runID = s.runID
            try await consume(s.events, into: replyID)
        } catch is CancellationError {
        } catch {
            if await recover(error, replyID: replyID) { recovered = true }
            else { update(replyID) { $0.error = Self.describe(error) } }
        }
        let reload = recovered || messages.first { $0.id == replyID }?.research != nil
        await finish(replyID, planMode: plan, continuing: continuing)
        // A replayed or research turn is rebuilt from the saved transcript (chat.js:3195-3214, 5172-5179).
        if reload { await reloadHistory() }
    }

    /// A dropped connection mid-turn reattaches to the run, which keeps going on the
    /// server: up to 3 times per user turn, 200ms apart (chat.js:4725-4745).
    private func recover(_ error: Error, replyID: UUID) async -> Bool {
        guard let sid = selectedSessionID, Self.isRecoverable(error), chat.recoveries < 3 else { return false }
        chat.recoveries += 1
        try? await Task.sleep(for: .milliseconds(200))
        guard selectedSessionID == sid, !Task.isCancelled else { return true }
        // /api/chat/resume replays the run from its first event.
        update(replyID) { m in
            m.rounds = [.init()]
            m.images = []; m.notes = []; m.docs = []; m.findings = []
            m.webSources = []; m.ragSources = []; m.memories = []
            m.ask = nil; m.error = nil; m.metrics = nil; m.research = nil
            m.status = "Reconnecting"
        }
        do {
            let s = try await client.resume(sessionID: sid)
            runID = s.runID
            try await consume(s.events, into: replyID)
        } catch is CancellationError {
        } catch {
            if await recover(error, replyID: replyID) { return true }
            update(replyID) { $0.error = "Connection lost. The existing run could not be resumed." }
        }
        return true
    }

    /// Network-level failures only; a server error is final (chatStreamErrors.js:17-23).
    nonisolated static func isRecoverable(_ error: Error) -> Bool {
        guard let e = error as? URLError else { return false }
        return e.code != .cancelled
    }

    /// Reattaches to a run still going on the server (GET /api/chat/resume replays it from the start).
    func resume(_ sid: String) {
        guard !isStreaming else { return }
        let reply = ChatMessage(role: .assistant, model: model?.name)
        // The run saves its reply on completion, so history ends at the user turn: replay into a fresh bubble.
        messages.append(reply)
        isStreaming = true
        streamTask = Task {
            do {
                let s = try await client.resume(sessionID: sid)
                runID = s.runID
                try await consume(s.events, into: reply.id)
            } catch is CancellationError {
            } catch {
                messages.removeAll { $0.id == reply.id && $0.text.isEmpty }
            }
            await finish(reply.id, planMode: false, continuing: nil)
            await reloadHistory()
        }
    }

    /// Applies events to the reply, publishing text at most every 50ms so a fast
    /// model doesn't re-layout the transcript per token.
    private func consume(_ events: AsyncThrowingStream<ChatEvent, Error>, into id: UUID) async throws {
        guard var m = messages.first(where: { $0.id == id }) else { return }
        var last = Date.distantPast
        for try await event in events {
            if !m.apply(event) { session(event) }
            if let d = event.docEvent { chat.onDocEvent?(d) }
            let textOnly: Bool = switch event { case .delta, .thinking: true; default: false }
            if !textOnly || Date.now.timeIntervalSince(last) > 0.05 {
                guard messages.contains(where: { $0.id == id }) else { return }
                update(id) { $0 = m }
                last = .now
            }
            if case let .unknown(type, raw) = event, type == "attachments" {
                let atts = (raw["data"]?.arrayValue ?? []).compactMap(Attachment.init)
                if let i = messages.lastIndex(where: { $0.role == .user }), !atts.isEmpty { messages[i].attachments = atts }
            }
        }
        update(id) { $0 = m }
    }

    /// Events that change the session rather than the reply.
    private func session(_ event: ChatEvent) {
        guard case let .unknown(type, raw) = event else { return }
        switch type {
        case "plan_update": activePlan = raw["data"]?["plan"]?.stringValue ?? activePlan
        case "workspace_rejected":
            notify("Workspace \(workspace ?? "") is no longer usable; running without confinement")
            workspace = nil
        case "compacted": notify("Context compacted — older messages summarized")
        case "context_trimmed":
            let d = raw["data"]
            notify("Context trimmed for this model (\(d?["messages_after"]?.intValue ?? 0)/\(d?["messages_before"]?.intValue ?? 0) messages sent)")
        case "ui_control":
            if let d = raw["data"]?.objectValue { uiControl(d) }
        default: break
        }
    }

    /// The agent's `ui_control` tool (src/ai_interaction.py:620-935; web chatStream.js:45-240).
    /// `highlight`/`clear_highlight` target web DOM selectors and have no native meaning.
    func uiControl(_ d: [String: JSONValue]) {
        switch d["ui_event"]?.stringValue {
        case "toggle":
            let on = d["state"]?.boolValue ?? true
            switch d["toggle_name"]?.stringValue {
            case "web": webSearch = on
            case "bash": allowBash = on
            case "rag": chat.rag = on
            case "research": setResearch(on)
            case "incognito": incognito = on
            default: break
            }
        case "set_mode":
            if let m = d["mode"]?.stringValue.flatMap(ChatMode.init) { mode = m }
        case "switch_model":
            // The server already saved the session's model; just reflect it.
            if let name = d["model"]?.stringValue,
               let ep = endpoints.first(where: { $0.url == d["endpoint_url"]?.stringValue && $0.models.contains(name) })
                ?? endpoints.first(where: { $0.models.contains(name) }) {
                model = (ep, name)
            }
        case "set_theme":
            if let name = d["theme_name"]?.stringValue { chat.themeRequest = .select(name) }
        case "create_theme":
            if let name = d["theme_name"]?.stringValue, let raw = d["colors"],
               let data = try? JSONEncoder().encode(raw), let colors = try? JSONDecoder().decode(ThemeColors.self, from: data) {
                chat.themeRequest = .create(name, colors)
            }
        case "open_panel":
            let panels: [String: Feature] = ["documents": .library, "gallery": .gallery, "email": .email,
                                             "notes": .notes, "memories": .brain, "skills": .brain,
                                             "settings": .settings, "cookbook": .cookbook]
            if let f = d["panel"]?.stringValue.flatMap({ panels[$0] }) { feature = f }
        case "open_email_reply":
            guard let uid = d["uid"]?.stringValue else { return }
            let folder = d["folder"]?.stringValue ?? "INBOX", mode = d["mode"]?.stringValue ?? "reply"
            if let open = chat.openEmailReply { open(uid, folder, mode, d["body"]?.stringValue) }
            else { feature = .email }
        default: break
        }
    }

    private func finish(_ id: UUID, planMode plan: Bool, continuing: UUID?) async {
        isStreaming = false
        runID = nil
        streamTask = nil
        guard let sid = selectedSessionID else { return }
        if let i = messages.firstIndex(where: { $0.id == id }) {
            if plan, !messages[i].text.isEmpty {
                let p = PlanText.extract(messages[i].text)
                messages[i].plan = p
                activePlan = p
            }
            // Tools ran but almost no prose: offer Continue (chat.js:4036-4066).
            let m = messages[i]
            if m.hasTools, m.images.isEmpty, m.error == nil, !m.stopped, m.ask == nil, m.roundsExhausted == nil,
               ThinkSplit.split(m.text).reply.trimmingCharacters(in: .whitespacesAndNewlines).count < 24 {
                messages[i].pausedMidTask = true
            }
            messages[i].status = nil
            // Regenerate: the new reply joins its variants.
            if !messages[i].variants.isEmpty, messages[i].error == nil, !messages[i].text.isEmpty {
                messages[i].variants.append(.init(raw: messages[i].text, label: "regen"))
                messages[i].variantIndex = messages[i].variants.count - 1
                try? await client.updateLastMeta(sessionID: sid, metadata: Self.variantMeta(messages[i]))
            }
            // Continue: fold the new text into the interrupted reply (chat.js:4253-4287).
            if let c = continuing, let j = messages.firstIndex(where: { $0.id == c }), !messages[i].text.isEmpty {
                messages[j].text += Self.continueSeparator + messages[i].text
                messages[j].stopped = false
                messages.remove(at: i)
                try? await client.mergeLastAssistant(sessionID: sid, separator: Self.continueSeparator)
            }
        }
        await syncIDs()
        await refreshSessions()
        await refreshContext()
        if !queued.isEmpty {
            draft = queued.removeFirst()
            submit()
        }
    }

    static func variantMeta(_ m: ChatMessage) -> [String: JSONValue] {
        ["variants": .array(m.variants.map { .object(["raw": .string($0.raw), "label": .string($0.label)]) }),
         "variantIndex": .number(Double(m.variantIndex))]
    }

    func update(_ id: UUID, _ change: (inout ChatMessage) -> Void) {
        if let i = messages.firstIndex(where: { $0.id == id }) { change(&messages[i]) }
    }

    // MARK: Run controls

    /// Stop button: the server stops only the run whose id matches (chat.js:684-720).
    func stopStreaming() {
        guard isStreaming else { return }
        let sid = selectedSessionID, run = runID
        streamTask?.cancel()
        isStreaming = false
        guard let sid else { return }
        let reply = messages.last { $0.role == .assistant }
        if let i = messages.lastIndex(where: { $0.role == .assistant }) {
            messages[i].stopped = true
            messages[i].cancelled = messages[i].text.isEmpty && !messages[i].hasTools
            for r in messages[i].rounds.indices {
                for t in messages[i].rounds[r].tools.indices where messages[i].rounds[r].tools[t].running {
                    messages[i].rounds[r].tools[t].running = false
                    messages[i].rounds[r].tools[t].output = "stopped"
                }
            }
        }
        Task {
            if let run { _ = try? await client.stop(sessionID: sid, runID: run) }
            if reply?.text.isEmpty ?? true {
                try? await client.injectMessages(sessionID: sid, messages: [[
                    "role": .string("assistant"), "content": .string(""),
                    "metadata": .object(["stopped": .bool(true), "cancelled": .bool(true),
                                         "model": .string(model?.name ?? "")]),
                ]])
            } else {
                try? await client.markStopped(sessionID: sid)
            }
            await syncIDs()
        }
    }

    /// Leaving a chat keeps its run going server-side (chat.js detachCurrentStream).
    func detachStream() {
        streamTask?.cancel()
        streamTask = nil
        isStreaming = false
        runID = nil
        queued = []
    }

    // MARK: Questions & approvals

    func answer(_ ask: ChatEvent.AskUser, with option: ChatEvent.AskUser.Option) {
        if ask.kind == "tool_approval", let id = ask.approvalID,
           let decision = option.value.flatMap({ ToolApproval.Decision(rawValue: $0.lowercased()) }) {
            send("", approval: ToolApproval(id: id, decision: decision))
        } else {
            send(option.label)
        }
    }

    func dismissAsk() {
        for i in messages.indices { messages[i].ask = nil }
    }

    // MARK: Plan mode

    func executePlan() {
        guard let plan = activePlan else { return }
        planMode = false
        mode = .agent
        send("Execute the approved plan.", approvedPlan: plan)
    }

    func clearPlan() {
        activePlan = nil
        for i in messages.indices { messages[i].plan = nil }
    }

    // MARK: Message actions (chat.js:5519-6420)

    func copy(_ m: ChatMessage) {
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(ThinkSplit.split(m.text).reply, forType: .string)
    }

    func editAssistant(_ id: UUID, to text: String) async {
        guard let sid = selectedSessionID else { return }
        if messages.first(where: { $0.id == id })?.dbID == nil { await syncIDs() }
        guard let dbID = messages.first(where: { $0.id == id })?.dbID else { return notify("Message not saved yet") }
        do {
            try await client.editMessage(sessionID: sid, messageID: dbID, content: text)
            update(id) { $0.text = text; $0.edited = true }
        } catch { notify(Self.describe(error)) }
    }

    /// Truncates to the user turn before `id` and streams a fresh reply under it.
    func regenerate(_ id: UUID) async {
        guard let sid = selectedSessionID, !isStreaming,
              let ai = messages.firstIndex(where: { $0.id == id }),
              let u = messages[..<ai].lastIndex(where: { $0.role == .user }),
              let keep = await serverIndex(of: messages[u].id) else { return }
        let user = messages[u], old = messages[ai]
        do { try await client.truncate(sessionID: sid, keepCount: keep) } catch { return notify(Self.describe(error)) }
        messages.removeSubrange((u + 1)...)
        send(user.text, attachments: user.attachments.filter { !$0.id.isEmpty }, hideUser: true, variantsFrom: old)
    }

    /// Edit & resend: cut the transcript at this user turn and send the new text.
    func editAndResend(_ id: UUID, text: String) async {
        guard let sid = selectedSessionID, !isStreaming, let u = messages.firstIndex(where: { $0.id == id }),
              let keep = await serverIndex(of: id) else { return }
        let atts = messages[u].attachments.filter { !$0.id.isEmpty }
        do { try await client.truncate(sessionID: sid, keepCount: keep) } catch { return notify(Self.describe(error)) }
        messages.removeSubrange(u...)
        send(text, attachments: atts)
    }

    func resend(_ id: UUID) {
        guard let m = messages.first(where: { $0.id == id }) else { return }
        send(m.text, attachments: m.attachments.filter { !$0.id.isEmpty })
    }

    func fork(_ id: UUID) async {
        guard let sid = selectedSessionID, let i = await serverIndex(of: id) else { return }
        do {
            let f = try await client.fork(sessionID: sid, keepCount: i + 1)
            await refreshSessions()
            await open(f.id)
            notify("Forked → \(f.name)")
        } catch { notify(Self.describe(error)) }
    }

    /// Deletes the user/assistant pair the message belongs to (chat.js:6210).
    func deletePair(_ id: UUID) async {
        guard let i = messages.firstIndex(where: { $0.id == id }) else { return }
        var range = i...i
        if messages[i].role == .user, i + 1 < messages.count, messages[i + 1].role == .assistant { range = i...(i + 1) }
        if messages[i].role == .assistant, i > 0, messages[i - 1].role == .user { range = (i - 1)...i }
        if messages[range].contains(where: { $0.dbID == nil }) { await syncIDs() }
        let ids = messages[range].compactMap(\.dbID)
        if let sid = selectedSessionID, !ids.isEmpty {
            do { try await client.deleteMessages(sessionID: sid, ids: ids) } catch { return notify(Self.describe(error)) }
        }
        messages.removeAll { m in messages[range].contains { $0.id == m.id } }
        notify("Message deleted")
    }

    /// Rewrite shorter / explain simpler: streams a replacement for the last reply.
    func rewrite(_ id: UUID, instruction: String, label: String) {
        guard let sid = selectedSessionID, !isStreaming, let old = messages.first(where: { $0.id == id }) else { return }
        isStreaming = true
        streamTask = Task {
            var text = ""
            do {
                for try await e in try await client.rewrite(sessionID: sid, original: old.text, instruction: instruction) {
                    if case let .delta(s) = e { text += s; update(id) { $0.text = text } }
                    if case let .error(msg, _) = e { throw OdysseusError.http(status: 500, body: msg) }
                }
                update(id) { m in
                    if m.variants.isEmpty { m.variants = [.init(raw: old.text, label: "original")] }
                    m.variants.append(.init(raw: ThinkSplit.split(text).reply, label: label))
                    m.variantIndex = m.variants.count - 1
                    m.text = ThinkSplit.split(text).reply
                }
                if let m = messages.first(where: { $0.id == id }) {
                    try? await client.updateLastMeta(sessionID: sid, metadata: Self.variantMeta(m))
                }
            } catch {
                update(id) { $0.text = old.text }
                notify("Rewrite failed: \(Self.describe(error))")
            }
            isStreaming = false
            streamTask = nil
        }
    }

    func showVariant(_ id: UUID, _ index: Int) {
        guard let sid = selectedSessionID else { return }
        update(id) { m in
            guard m.variants.indices.contains(index) else { return }
            m.variantIndex = index
            m.text = m.variants[index].raw
        }
        Task { try? await client.updateLastMeta(sessionID: sid, metadata: ["variantIndex": .number(Double(index))]) }
    }

    /// ▸ Continue on an interrupted reply: hidden prompt, merged on completion.
    func continueReply(_ id: UUID) {
        guard let m = messages.first(where: { $0.id == id }) else { return }
        let tail = String(m.text.suffix(500))
        send("\(Self.continuePrompt)\n\n\(tail)\n\nDo NOT repeat what you already said. Continue exactly from where you were cut off.",
             hideUser: true, continuing: id)
    }

    func continuePausedTask(_ id: UUID) {
        update(id) { $0.pausedMidTask = false }
        send("Continue — you stopped before finishing. Pick up exactly where you left off and complete the task.")
    }

    /// Research excludes web search and the shell (app.js:864-975, 2217-2224).
    func setResearch(_ on: Bool) {
        guard !on || researchAvailable else { return notify("Deep research is turned off") }
        chat.research = on
        if on { webSearch = false; allowBash = false }
    }

    /// Deep research can be offered: admin flag, privilege and Appearance (app.js:1494-1516).
    var researchAvailable: Bool {
        chat.feature("deep_research") && chat.may("can_use_research")
    }

    func continueAfterLimit() {
        send("You hit the step limit before finishing — the task is not complete. Continue from exactly where you left off and complete the task.",
             hideUser: true)
    }

    // MARK: Workspace & presets

    func setWorkspace(_ path: String) async {
        do {
            if let ok = try await client.vetWorkspace(path) {
                workspace = ok
                notify("Workspace set: \((ok as NSString).lastPathComponent)")
            } else {
                notify("This folder cannot be used as a workspace")
            }
        } catch { notify(Self.describe(error)) }
    }

    func savePreset(_ p: CustomPreset) async {
        do {
            try await client.saveCustomPreset(p)
            preset = p
            notify(p.enabled == false ? "Persona off" : "Persona saved")
        } catch { notify(Self.describe(error)) }
    }
}
