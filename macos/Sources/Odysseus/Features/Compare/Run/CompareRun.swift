import AppKit
import Foundation
import Observation
import OdysseusKit

/// Compare's run state (web: compare/state.js, stream.js, panes.js, probe.js, vote.js):
/// one pane per selected slot, each with its own `[CMP]` session, all fed the same prompt.
@MainActor @Observable
final class CompareRun {
    static let maxPanes = 8

    enum Status: Equatable { case idle, waiting, streaming, done, stopped, failed, timedOut }
    enum Verdict: Equatable { case winner(UUID), tie }

    struct Pane: Identifiable {
        var slot: CompareSlot
        var id: UUID { slot.id }
        var sessionID: String?
        var messages: [ChatMessage] = []
        var status: Status = .idle
        var startedAt: Date?
        var elapsed: TimeInterval?
        var metrics: [String: JSONValue]?
        var fastest = false
        var timeoutUsed = 0
        var run = UUID()
        /// Search mode: the provider's results for the round.
        var search: ProviderSearchReply?
        /// ✓ / ✗ against the eval prompt's expected answer (nil = not graded).
        var grade: Bool?
        /// A full HTML document found in the response (web `_autoPreviewHtml`).
        var html: String?
        var previewing = false

        var running: Bool { status == .waiting || status == .streaming }
        var lastResponse: String? {
            messages.last { $0.role == .assistant && !$0.text.isEmpty }?.text
        }
    }

    private(set) var panes: [Pane] = []
    var endpoints: [ModelEndpoint] = []
    var mode: CompareMode = .chat
    var blind = true
    var parallel = true
    var timeout = 300
    private(set) var revealed = false
    private(set) var lastPrompt = ""
    private(set) var verdict: Verdict?
    var expandedID: UUID?
    private(set) var probed: Set<String> = []
    private(set) var probing = false
    private(set) var notice: String?
    /// Expected answer from the eval-prompt picker; graded against every finished pane.
    var expected: String?
    /// Chat mode: run one web search first and give every pane its results.
    var preSearch = false
    /// Web-search providers for Search mode (GET /api/search/providers).
    var providers: [SearchProvider] = []

    @ObservationIgnored private let client: OdysseusClient
    @ObservationIgnored private var tasks: [UUID: Task<Void, Never>] = [:]
    @ObservationIgnored private var roundTask: Task<Void, Never>?
    @ObservationIgnored private var lastActivity: [UUID: Date] = [:]
    @ObservationIgnored private var timedOut: Set<UUID> = []
    @ObservationIgnored private var finishOrder = 0
    @ObservationIgnored private var noticeTask: Task<Void, Never>?

    init(client: OdysseusClient) { self.client = client }

    var isStreaming: Bool { panes.contains(where: \.running) }
    var hasUnprobed: Bool { panes.contains { !probed.contains($0.slot.model) } }

    // MARK: Labels

    /// A/B/C side by side, 1/2/3 when panes run one after another (web: _slotChar).
    nonisolated static func slotLabel(_ i: Int, parallel: Bool) -> String {
        parallel ? String(Character(Unicode.Scalar(UInt8(65 + i)))) : String(i + 1)
    }

    /// Short model names, with the endpoint appended when two panes share one (web: _modelDisplayNames).
    nonisolated static func displayNames(_ slots: [CompareSlot], endpoints: [ModelEndpoint]) -> [String] {
        let shorts = slots.map { String($0.model.split(separator: "/").last ?? Substring($0.model)) }
        return zip(slots, shorts).map { slot, short in
            guard shorts.filter({ $0 == short }).count > 1,
                  let ep = endpoints.first(where: { $0.endpointId == slot.endpointID })?.endpointName
            else { return short }
            return "\(short) (\(ep))"
        }
    }

    var names: [String] {
        guard mode == .search else { return Self.displayNames(panes.map(\.slot), endpoints: endpoints) }
        return panes.map { pane in providers.first { $0.id == pane.slot.provider }?.label ?? pane.slot.provider }
    }
    var namesHidden: Bool { blind && !revealed }

    func title(_ i: Int) -> String {
        namesHidden ? "Model " + Self.slotLabel(i, parallel: parallel) : names[i]
    }

    // MARK: Panes

    /// Follows the selector: new slots get panes, removed ones lose theirs (and their session).
    /// Pane order is our own, so shuffling never reorders the selector and leaks the mapping.
    func sync(_ slots: [CompareSlot]) {
        let slots = Array(slots.prefix(Self.maxPanes))
        for pane in panes where slots.first(where: { $0.id == pane.id }) != pane.slot { discard(pane.id) }
        panes.removeAll { pane in slots.first(where: { $0.id == pane.id }) != pane.slot }
        for slot in slots where !panes.contains(where: { $0.id == slot.id }) { panes.append(Pane(slot: slot)) }
        if let id = expandedID, !panes.contains(where: { $0.id == id }) { expandedID = nil }
    }

    private func discard(_ id: UUID) {
        tasks[id]?.cancel()
        if let sid = panes.first(where: { $0.id == id })?.sessionID {
            Task { [client] in try? await client.deleteSession(id: sid) }
        }
    }

    private func index(_ id: UUID) -> Int? { panes.firstIndex { $0.id == id } }

    // MARK: Rounds

    /// Sends `prompt` to every pane (web: index.js _executeCompare). Search panes query their
    /// provider and let their model analyse the results; chat rounds can pre-search the web.
    func send(_ prompt: String) {
        let prompt = prompt.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !prompt.isEmpty, !isStreaming, !panes.isEmpty else { return }
        lastPrompt = prompt
        verdict = nil
        revealed = false
        finishOrder = 0
        for i in panes.indices {
            panes[i].messages.append(ChatMessage(role: .user, text: prompt))
            if mode != .search { panes[i].messages.append(ChatMessage(role: .assistant)) }
            panes[i].status = .waiting
            panes[i].metrics = nil
            panes[i].elapsed = nil
            panes[i].fastest = false
            panes[i].search = nil
            panes[i].grade = nil
            panes[i].html = nil
            panes[i].previewing = false
        }
        // Agent rounds get at least 5 minutes; research has no idle limit (web: runTimeout).
        let limit = mode == .research ? 0 : mode == .agent ? max(timeout, 300) : timeout
        let ids = panes.map(\.id)
        let presearch = mode == .chat && preSearch
        roundTask = Task {
            var message = prompt
            if presearch {
                show("Searching the web…")
                if let r = try? await client.webSearch(prompt), !r.context.isEmpty {
                    message = CompareEval.withSearchContext(prompt, context: r.context)
                    show("Web results shared with every model")
                } else {
                    show("Web search returned nothing — sending without it")
                }
            }
            guard !Task.isCancelled else { return }
            if parallel {
                for id in ids { start(id, message, limit: limit, badge: true) }
                return
            }
            for id in ids where !Task.isCancelled && index(id).map({ panes[$0].status == .waiting }) == true {
                await start(id, message, limit: limit, badge: true).value
            }
            if !Task.isCancelled, let winner = Self.fastest(panes.map { ($0.status == .done ? $0.elapsed : nil) }) {
                panes[winner].fastest = true
            }
        }
    }

    /// Index of the quickest finished pane (sequential rounds; web: stream.js finally).
    nonisolated static func fastest(_ elapsed: [TimeInterval?]) -> Int? {
        elapsed.enumerated().compactMap { i, t in t.map { (i, $0) } }.min { $0.1 < $1.1 }?.0
    }

    @discardableResult
    private func start(_ id: UUID, _ message: String, approval: ToolApproval? = nil,
                       limit: Int, badge: Bool) -> Task<Void, Never> {
        let token = UUID()
        if let i = index(id) { panes[i].run = token; panes[i].timeoutUsed = limit }
        let task = Task { await stream(id, token, message, approval: approval, limit: limit, badge: badge) }
        tasks[id] = task
        return task
    }

    /// The pane's index while `token` is still its current run (a reroll or reset starts a new one).
    private func current(_ id: UUID, _ token: UUID) -> Int? {
        panes.firstIndex { $0.id == id && $0.run == token }
    }

    private func stream(_ id: UUID, _ token: UUID, _ message: String, approval: ToolApproval?,
                        limit: Int, badge: Bool) async {
        var watchdog: Task<Void, Never>?
        defer { watchdog?.cancel(); lastActivity[token] = nil }
        do {
            guard var i = current(id, token) else { return }
            var message = message
            if mode == .search {
                guard let synth = try await searchStep(id, token, query: message) else { return }
                message = synth
                guard let k = current(id, token) else { return }
                i = k
            }
            if panes[i].sessionID == nil {
                let session = try await client.createCompareSession(
                    name: title(i), endpointID: panes[i].slot.endpointID, model: panes[i].slot.model)
                guard let j = current(id, token) else { try? await client.deleteSession(id: session.id); return }
                panes[j].sessionID = session.id
            }
            guard let j = current(id, token), let sid = panes[j].sessionID else { return }
            try Task.checkCancellation()
            panes[j].status = .streaming
            panes[j].startedAt = .now
            lastActivity[token] = .now
            if limit > 0 { watchdog = watch(token, limit: limit) }
            let events = try await client.compareStream(sessionID: sid, message: message, mode: mode, approval: approval)
            for try await event in events {
                lastActivity[token] = .now
                guard let k = current(id, token), let last = panes[k].messages.indices.last else { return }
                if case let .usage(u) = event { panes[k].metrics = u.raw }
                Self.apply(event, to: &panes[k].messages[last])
            }
            try Task.checkCancellation()
            let failed = current(id, token).flatMap { panes[$0].messages.last?.error } != nil
            if mode == .search, let k = current(id, token), let sid = panes[k].sessionID {
                // The analysis session is throwaway (web _runSynthForPane deletes it).
                panes[k].sessionID = nil
                Task { [client] in try? await client.deleteSession(id: sid) }
            }
            finish(id, token, failed ? .failed : .done, badge: badge)
        } catch {
            if timedOut.remove(token) != nil {
                finish(id, token, .timedOut, badge: false)
            } else if Task.isCancelled || error is CancellationError {
                finish(id, token, .stopped, badge: false)
            } else {
                if let k = current(id, token), let last = panes[k].messages.indices.last {
                    panes[k].messages[last].error = AppModel.describe(error)
                }
                finish(id, token, .failed, badge: false)
            }
        }
    }

    /// Search pane: query the provider (web `_searchOne`). Returns the analysis prompt when the
    /// pane has a model and results; nil when the pane is finished (results only, or failed).
    private func searchStep(_ id: UUID, _ token: UUID, query: String) async throws -> String? {
        guard let i = current(id, token) else { return nil }
        let slot = panes[i].slot
        panes[i].status = .streaming
        panes[i].startedAt = .now
        let reply = try await client.searchQuery(query, provider: slot.provider, count: 10)
        guard let k = current(id, token) else { return nil }
        panes[k].search = reply
        if reply.results.isEmpty {
            var m = ChatMessage(role: .assistant)
            m.error = reply.error ?? "No results"
            panes[k].messages.append(m)
            finish(id, token, reply.error == nil ? .done : .failed, badge: false)
            return nil
        }
        guard !slot.endpointID.isEmpty, !slot.model.isEmpty else {
            finish(id, token, .done, badge: true)
            return nil
        }
        panes[k].messages.append(ChatMessage(role: .assistant))
        return CompareEval.synthesisPrompt(query: query, results: reply.results)
    }

    /// Idle timeout: aborts the pane when nothing arrives for `limit` seconds (web: _resetIdleTimeout).
    private func watch(_ token: UUID, limit: Int) -> Task<Void, Never> {
        Task {
            while !Task.isCancelled {
                try? await Task.sleep(for: .seconds(1))
                if let last = lastActivity[token], Date.now.timeIntervalSince(last) > Double(limit),
                   let pane = panes.first(where: { $0.run == token }) {
                    timedOut.insert(token)
                    tasks[pane.id]?.cancel()
                    return
                }
            }
        }
    }

    private func finish(_ id: UUID, _ token: UUID, _ status: Status, badge: Bool) {
        guard let i = current(id, token) else { return }
        tasks[id] = nil
        panes[i].status = status
        if let start = panes[i].startedAt { panes[i].elapsed = Date.now.timeIntervalSince(start) }
        let awaitingChoice = panes[i].messages.last?.ask != nil
        if status == .done, badge, parallel, !awaitingChoice {
            finishOrder += 1
            if finishOrder == 1 { panes[i].fastest = true }
        }
        if status == .done, !awaitingChoice, let text = panes[i].lastResponse {
            panes[i].grade = expected.flatMap { CompareEval.grade(text, expected: $0) }
            panes[i].html = mode == .search ? nil : CompareEval.extractHTML(text)
        }
    }

    static func apply(_ event: ChatEvent, to m: inout ChatMessage) {
        _ = m.apply(event)
    }

    // MARK: Pane actions

    /// Per-pane stop (web: panes.js stopPane). Closing the request ends the server run.
    func stop(_ id: UUID) {
        tasks[id]?.cancel()
        if let i = index(id), panes[i].status == .waiting { panes[i].status = .stopped }
    }

    func stopAll() {
        roundTask?.cancel()
        roundTask = nil
        for id in panes.map(\.id) { stop(id) }
    }

    /// Re-runs the pane's first prompt on a fresh session (web: rerollPane). `timeout`
    /// overrides the idle limit, for "Retry" after a timeout.
    func reroll(_ id: UUID, timeout override: Int? = nil) {
        guard let i = index(id), let first = panes[i].messages.first(where: { $0.role == .user })?.text else { return }
        tasks[id]?.cancel()
        if let sid = panes[i].sessionID { Task { [client] in try? await client.deleteSession(id: sid) } }
        panes[i].sessionID = nil
        panes[i].messages = [ChatMessage(role: .user, text: first)] + (mode == .search ? [] : [ChatMessage(role: .assistant)])
        panes[i].status = .waiting
        panes[i].metrics = nil
        panes[i].elapsed = nil
        panes[i].fastest = false
        panes[i].search = nil
        panes[i].grade = nil
        panes[i].html = nil
        panes[i].previewing = false
        start(id, first, limit: override ?? timeout, badge: false)
    }

    /// Answers a pane's approval card or agent question and continues that pane only.
    func answer(_ id: UUID, ask: ChatEvent.AskUser, option: ChatEvent.AskUser.Option) {
        guard let i = index(id), !panes[i].running else { return }
        if let m = panes[i].messages.lastIndex(where: { $0.ask != nil }) { panes[i].messages[m].ask = nil }
        var approval: ToolApproval?
        var message = option.label
        if let aid = ask.approvalID, let value = option.value, let decision = ToolApproval.Decision(rawValue: value) {
            approval = ToolApproval(id: aid, decision: decision)
            message = ""
        } else {
            panes[i].messages.append(ChatMessage(role: .user, text: message))
        }
        panes[i].messages.append(ChatMessage(role: .assistant))
        panes[i].status = .waiting
        start(id, message, approval: approval, limit: panes[i].timeoutUsed, badge: false)
    }

    /// Swaps the pane between its conversation and the HTML preview (web togglePanePreview).
    func togglePreview(_ id: UUID) {
        guard let i = index(id), panes[i].html != nil else { return }
        panes[i].previewing.toggle()
    }

    func copy(_ id: UUID) {
        guard let text = panes.first(where: { $0.id == id })?.lastResponse else { return }
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(text, forType: .string)
        show("Copied!")
    }

    /// Shuffles pane positions and re-enters blind mode (web: shufflePanePositions).
    func shuffle() {
        guard !isStreaming, panes.count > 1 else { return }
        panes.shuffle()
        blind = true
        revealed = false
    }

    /// Clears every pane for a fresh round (web: resetCompare).
    func reset() {
        stopAll()
        lastPrompt = ""
        verdict = nil
        revealed = false
        for i in panes.indices {
            if let sid = panes[i].sessionID { Task { [client] in try? await client.deleteSession(id: sid) } }
            panes[i] = Pane(slot: panes[i].slot)
        }
    }

    /// Leaving Compare: stop everything and delete the throwaway sessions (web: deactivate).
    func teardown() {
        reset()
        tasks.values.forEach { $0.cancel() }
        tasks = [:]
    }

    // MARK: A/B voting (web: vote.js)

    func reveal() { revealed = true }

    /// Records a vote once per round; `id == nil` is a tie. Reveals the names.
    func vote(_ id: UUID?) {
        guard verdict == nil, !lastPrompt.isEmpty else { return }
        if isStreaming { stopAll() }
        let names = names
        let winner = id.flatMap { id in index(id).map { names[$0] } } ?? "tie"
        verdict = id.map { .winner($0) } ?? .tie
        revealed = true
        let (prompt, wasBlind) = (lastPrompt, blind)
        Task { [client] in
            try? await client.recordCompareVote(prompt: prompt, models: names, winner: winner, isBlind: wasBlind)
        }
    }

    // MARK: Probe (web: probe.js)

    nonisolated static func isImageModel(_ model: String) -> Bool {
        let m = model.lowercased()
        return ["dall-e", "gpt-image", "chatgpt-image", "stable-diffusion", "sdxl", "flux", "midjourney"]
            .contains { m.contains($0) }
    }

    /// Sends one tiny request to each model not yet verified this visit.
    func probe() async {
        let unprobed = panes.enumerated().filter { !probed.contains($0.element.slot.model) }
        guard !unprobed.isEmpty else { show("All models verified"); return }
        probing = true
        defer { probing = false }
        var ok = 0, fail = 0
        for (i, pane) in unprobed {
            let slot = pane.slot
            if Self.isImageModel(slot.model) { probed.insert(slot.model); ok += 1; continue }
            do {
                let result = try await client.probeSelected(endpointID: slot.endpointID, model: slot.model)
                if result?.ok == true {
                    probed.insert(slot.model)
                    ok += 1
                } else {
                    fail += 1
                    let name = blind ? "a model" : (names[safe: i] ?? slot.model)
                    show("\(name) failed: \(result?.error ?? "unknown")")
                }
            } catch {
                fail += 1
                show(AppModel.describe(error))
            }
        }
        if fail == 0 { show("\(ok) model\(ok == 1 ? "" : "s") verified") }
    }

    private func show(_ text: String) {
        notice = text
        noticeTask?.cancel()
        noticeTask = Task {
            try? await Task.sleep(for: .seconds(4))
            if !Task.isCancelled { notice = nil }
        }
    }

    // MARK: Formatting

    /// "120ms", "1.23s", "14.2s" (web: _formatMs).
    nonisolated static func formatMs(_ ms: Double) -> String {
        if ms < 1000 { return "\(Int(ms.rounded()))ms" }
        if ms < 10000 { return String(format: "%.2fs", ms / 1000) }
        return String(format: "%.1fs", ms / 1000)
    }

    /// The pane footer: "812 tokens | 41.5 tok/s | 12% ctx" (web: stream.js metrics footer).
    nonisolated static func metricsLabel(_ m: [String: JSONValue]) -> String? {
        let output = m["output_tokens"]?.doubleValue
        let time = (m["response_time"] ?? m["total_time"])?.doubleValue
        let tps = (m["tokens_per_second"] ?? m["gen_tps"] ?? m["tps"])?.doubleValue
            ?? output.flatMap { o in time.flatMap { $0 > 0 ? o / $0 : nil } }
        var parts: [String] = []
        if let output { parts.append("\(Int(output)) tokens") }
        if let tps {
            let label = tps >= 100 ? String(Int(tps.rounded()))
                : String(format: "%.2f", tps).replacingOccurrences(of: #"\.?0+$"#, with: "", options: .regularExpression)
            parts.append(label + " tok/s")
        }
        if parts.isEmpty, let time { parts.append(String(format: "%gs", time)) }
        if let ctx = m["context_percent"]?.doubleValue, ctx > 0 { parts.append("\(Int(ctx))% ctx") }
        return parts.isEmpty ? nil : parts.joined(separator: " | ")
    }

    // MARK: Export (web: index.js _buildComparisonMarkdown)

    struct ExportEntry { var name: String; var metrics: String?; var text: String; var grade: Bool? = nil }

    var exportEntries: [ExportEntry] {
        let names = names
        return panes.enumerated().map { i, pane in
            ExportEntry(name: names[i], metrics: pane.metrics.flatMap(Self.metricsLabel),
                        text: pane.lastResponse ?? Self.resultsMarkdown(pane.search), grade: pane.grade)
        }
    }

    nonisolated static func markdown(prompt: String, mode: CompareMode, blind: Bool, entries: [ExportEntry],
                                     date: Date = .now) -> String {
        let when = date.formatted(.iso8601.year().month().day().time(includingFractionalSeconds: false).dateTimeSeparator(.space))
        var md = "# Compare\n\n**When:** \(when)\n**Type:** \(mode.rawValue)\(blind ? " (blind)" : "")\n"
        md += "**Prompt:**\n\n```\n\(prompt.isEmpty ? "(no prompt yet — run a comparison first)" : prompt)\n```\n\n"
        for e in entries {
            md += "## \(e.name)\(e.grade.map { $0 ? " ✓" : " ✗" } ?? "")\n\n"
            if let metrics = e.metrics { md += "_\(metrics)_\n\n" }
            md += e.text.isEmpty ? "_(no response)_\n\n" : e.text.trimmingCharacters(in: .whitespacesAndNewlines) + "\n\n"
            md += "---\n\n"
        }
        return md
    }

    /// Search-only panes export their result list.
    nonisolated static func resultsMarkdown(_ reply: ProviderSearchReply?) -> String {
        (reply?.results ?? []).enumerated().map { i, r in "\(i + 1). [\(r.title ?? r.url ?? "")](\(r.url ?? "")) — \(r.snippet ?? "")" }
            .joined(separator: "\n")
    }

    func exportMarkdown() -> String {
        Self.markdown(prompt: lastPrompt, mode: mode, blind: blind, entries: exportEntries)
    }
}
