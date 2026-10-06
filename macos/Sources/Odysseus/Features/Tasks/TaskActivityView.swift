import AppKit
import OdysseusKit
import SwiftUI

extension TaskRun {
    var kind: String { taskType ?? "llm" }
    var text: String {
        let t = result?.isEmpty == false ? result! : (error ?? "")
        if !t.isEmpty { return t }
        return status == "queued" ? "Queued — waiting for a free slot…" : status == "running" ? "Running…" : ""
    }
    var isLive: Bool { status == "running" || status == "queued" }
    var isFinished: Bool { !["queued", "running", "skipped"].contains(status) }
    /// tasks.js `_isChatResultRun`: the Completed tab's rows.
    var isChatResult: Bool {
        isFinished && (kind == "llm" || kind == "research")
            && !(result ?? error ?? "").trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }
    var timestamp: String? { finishedAt ?? startedAt }
    var displayName: String { taskName ?? (kind == "action" ? (action ?? "Action") : "Task") }

    /// ok / error / info / queued / running / skipped / aborted (tasks.js `_renderActivityEntry`).
    var rowStatus: String {
        switch status {
        case "queued", "running", "skipped", "aborted": return status
        case "error", "failed": return "error"
        case "success": return "ok"
        default: return ActivityRules.classify(text)
        }
    }
}

enum ActivityRules {
    static func classify(_ text: String) -> String {
        let t = text.lowercased()
        if t.contains(/\b(error|failed|failure|exception|traceback|could not|couldn't)\b/) { return "error" }
        if t.contains(/\b(done|completed|success|ok|finished)\b/) { return "ok" }
        return "info"
    }

    private static let groups: [(label: String, hue: Double, kw: String)] = [
        ("email", 210, #"\b(email|inbox|mail|smtp|imap|reply|summary|spam|urgency)\b"#),
        ("research", 280, #"\b(research|web ?search|deep[-_ ]research|sources?|investigate)\b"#),
        ("cookbook", 35, #"\b(cookbook|model[-_ ]?(serve|download)|hf|huggingface|vllm|llama|ollama)\b"#),
        ("calendar", 150, #"\b(calendar|event|meeting|appointment|schedule)\b"#),
        ("reminders", 330, #"\b(reminder|note|notify|alert)\b"#),
        ("check-in", 10, #"\b(check[-_ ]?in|morning|evening|daily|standup)\b"#),
        ("memory", 190, #"\b(memory|memories|remember|recall)\b"#),
    ]

    private static func matches(_ s: String, _ pattern: String) -> Bool {
        s.range(of: pattern, options: [.regularExpression, .caseInsensitive]) != nil
    }

    static func category(_ name: String) -> String {
        let t = name.lowercased()
        return groups.first { matches(t, $0.kw) }?.label ?? "other"
    }

    /// Stable stripe hue per category, else hashed from the name (tasks.js `_categoryHue`).
    static func hue(_ name: String) -> Double {
        let t = name.lowercased()
        if let g = groups.first(where: { matches(t, $0.kw) }) { return g.hue }
        var h: Int32 = 0
        for c in (t.isEmpty ? "task" : t).utf16 { h = h &* 31 &+ Int32(c) }
        return Double(abs(Int(h)) % 360)
    }

    /// Collapse identical consecutive-ish rows (max 8) — tasks.js `_stackActivityEntries`.
    static func stack(_ runs: [TaskRun]) -> [(run: TaskRun, repeats: Int)] {
        var out: [(run: TaskRun, repeats: Int)] = []
        var index: [String: Int] = [:]
        for r in runs {
            let isEmail = r.displayName.range(of: #"^Email\b"#, options: [.regularExpression, .caseInsensitive]) != nil
            var norm = r.text.trimmingCharacters(in: .whitespacesAndNewlines)
            var bucket = ""
            if isEmail {
                let skipped = norm.range(of: #"^skipped\s*[—-]"#, options: [.regularExpression, .caseInsensitive]) != nil
                    || norm.range(of: #"\bNo recent emails\b"#, options: [.regularExpression, .caseInsensitive]) != nil
                norm = skipped ? norm.replacing(/\d+/, with: "#") : "__email_run__"
                if let d = TaskSchedule.date(r.timestamp) { bucket = String(Int(d.timeIntervalSince1970 / 3600)) }
            }
            let key = [r.taskId, r.displayName, r.kind, r.status, r.outputTarget ?? "", norm, bucket].joined(separator: "\u{1}")
            if let i = index[key], !r.isLive, out[i].repeats < 8 {
                out[i].repeats += 1
                continue
            }
            index[key] = out.count
            out.append((r, 1))
        }
        return out
    }

    /// "5s" / "1m 23s" / "2h 14m".
    static func elapsed(_ s: TimeInterval) -> String {
        let s = max(0, Int(s))
        if s < 60 { return "\(s)s" }
        if s < 3600 { return "\(s / 60)m \(s % 60)s" }
        return "\(s / 3600)h \(s / 60 % 60)m"
    }

    /// Inline markdown for result bodies, `<think>` blocks dropped.
    static func markdown(_ raw: String) -> AttributedString {
        let cleaned = raw.replacing(/<think>[\s\S]*?<\/think>/, with: "").replacing(/<think>[\s\S]*$/, with: "")
            .trimmingCharacters(in: .whitespacesAndNewlines)
        return (try? AttributedString(markdown: cleaned, options: .init(interpretedSyntax: .inlineOnlyPreservingWhitespace)))
            ?? AttributedString(cleaned)
    }

    static func copy(_ s: String) {
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(s, forType: .string)
    }
}

// MARK: - Activity / Completed tabs

struct TaskActivityView: View {
    @Environment(ThemeStore.self) private var theme
    let store: TasksStore
    let model: AppModel
    let completedOnly: Bool
    @State private var query = ""
    @State private var solo: String?  // "cat:<label>" | "status:error" | "notifications"

    var body: some View {
        let p = theme.palette
        VStack(alignment: .leading, spacing: 8) {
            HStack(alignment: .firstTextBaseline) {
                Text(completedOnly ? "Completed" : "Activity").font(.odySans(15, .semibold))
                Spacer()
                OdyIconButton(symbol: "arrow.clockwise", label: "Refresh") { Task { await store.loadRuns() } }
            }
            Text(completedOnly ? "Completed assistant/research outputs you can open in chat."
                 : "Recent task runs across all scheduled tasks.")
                .font(.ody(11)).foregroundStyle(p.muted)
            if !completedOnly {
                OdyField("Filter activity…", text: $query)
                chips
            }
            Loadable(state: store.runs, retry: { Task { await store.loadRuns() } }) { runs in
                let rows = completedOnly ? runs.filter(\.isChatResult).map { ($0, 1) } : ActivityRules.stack(filtered(runs))
                if rows.isEmpty {
                    EmptyState(symbol: completedOnly ? "checkmark" : "waveform.path.ecg",
                               title: completedOnly ? "No completed task outputs yet."
                                   : runs.isEmpty ? "No activity yet." : "No matching activity.",
                               detail: runs.isEmpty ? "Scheduled tasks will log here once they run." : nil)
                } else {
                    ScrollView {
                        LazyVStack(spacing: 6) {
                            ForEach(rows, id: \.0.id) { run, repeats in
                                if completedOnly {
                                    CompletedCard(run: run, open: { open(run) })
                                } else {
                                    ActivityRow(store: store, run: run, repeats: repeats, open: { open(run) }, report: { openReport(run) })
                                }
                            }
                            if store.runsHasMore && query.isEmpty {
                                OdyButton("Load more") {
                                    store.runsLimit = min(200, store.runsLimit + 40)
                                    Task { await store.loadRuns() }
                                }
                                .frame(maxWidth: .infinity)
                            }
                        }
                        .padding(.bottom, 12)
                    }
                }
            }
        }
        .task(id: completedOnly) { await store.loadRuns() }
    }

    private func isNotification(_ r: TaskRun) -> Bool { r.outputTarget == "notification" }

    private func filtered(_ runs: [TaskRun]) -> [TaskRun] {
        let q = query.trimmingCharacters(in: .whitespaces).lowercased()
        return runs.filter { r in
            let soloOK: Bool = switch solo {
            case nil: !isNotification(r)  // notification rows only under their own chip
            case "notifications": isNotification(r)
            case "status:error": r.rowStatus == "error"
            case let s?: ActivityRules.category(r.displayName) == s.dropFirst(4)
            }
            return soloOK && (q.isEmpty || "\(r.displayName) \(r.text)".lowercased().contains(q))
        }
    }

    @ViewBuilder private var chips: some View {
        let runs = store.runList.filter { !isNotification($0) }
        let cats = runs.map { ActivityRules.category($0.displayName) }.reduce(into: [String]()) { if !$0.contains($1) { $0.append($1) } }
        let q = query.trimmingCharacters(in: .whitespaces).lowercased()
        let notifCount = store.runList.filter { isNotification($0) && (q.isEmpty || "\($0.displayName) \($0.text)".lowercased().contains(q)) }.count
        if !store.runList.isEmpty {
            ScrollView(.horizontal) {
                HStack(spacing: 5) {
                    TaskChip(label: "all", active: solo == nil) { solo = nil }
                    ForEach(cats, id: \.self) { c in
                        TaskChip(label: c, active: solo == "cat:\(c)") { solo = solo == "cat:\(c)" ? nil : "cat:\(c)" }
                    }
                    if runs.contains(where: { $0.rowStatus == "error" }) {
                        TaskChip(label: "errors", active: solo == "status:error") { solo = solo == "status:error" ? nil : "status:error" }
                    }
                    if notifCount > 0 {
                        TaskChip(label: "notifications \(notifCount)", active: solo == "notifications") {
                            solo = solo == "notifications" ? nil : "notifications"
                        }
                    }
                }
            }
            .scrollIndicators(.hidden)
        }
    }

    /// tasks.js "Visual report": a research run's report, natively, in its own window.
    private func openReport(_ run: TaskRun) {
        guard let id = run.researchId, !id.isEmpty else { return }
        let model = model
        OdyWindows.present("Research — \(run.displayName)", tab: true, size: CGSize(width: 860, height: 760), theme: theme) {
            TaskResearchReportWindow(model: model, id: id)
        }
    }

    /// tasks.js `_openResultInChat`: prefer an online endpoint serving the run's model.
    private func open(_ run: TaskRun) {
        Task {
            var url = run.endpointUrl, id: String?, name = run.model
            if let m = run.model, let ep = model.endpoints.first(where: { $0.offline != true && $0.models.contains(m) }) {
                url = ep.url; id = ep.endpointId
            }
            if (url ?? "").isEmpty, let current = model.model {
                url = current.endpoint.url; id = current.endpoint.endpointId; name = current.name
            }
            do {
                let sid = try await store.client.openTaskResultInChat(
                    taskName: run.displayName, result: run.result ?? run.error ?? "", endpointURL: url, endpointID: id, model: name)
                await model.refreshSessions()
                await model.open(sid)
            } catch {
                store.flash("Open in chat failed: \(AppModel.describe(error))", error: true)
            }
        }
    }
}

/// One Activity log row (web: .task-log-row): status dot, category stripe, live timer for running runs.
private struct ActivityRow: View {
    @Environment(ThemeStore.self) private var theme
    let store: TasksStore
    let run: TaskRun
    let repeats: Int
    let open: () -> Void
    let report: () -> Void
    @State private var expanded = false

    var body: some View {
        let p = theme.palette
        let status = run.rowStatus
        let text = run.text.trimmingCharacters(in: .whitespacesAndNewlines)
        let long = text.count > 600 || text.split(separator: "\n", omittingEmptySubsequences: false).count > 8
        let hasResult = !text.isEmpty && !run.isLive
        let hue = status == "error" ? 0 : ActivityRules.hue(run.displayName)
        VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 6) {
                Circle().fill(dotColor(status)).frame(width: 7, height: 7).help(status)
                Image(systemName: TaskStyle.symbol(action: run.action, kind: run.kind))
                    .font(.system(size: 10)).foregroundStyle(p.fg.opacity(0.45))
                Text(run.displayName).font(.ody(12, .semibold)).lineLimit(1)
                    .foregroundStyle(Color(hue: hue / 360, saturation: 0.45, brightness: 0.9))
                if status == "error" { Text("(failed)").font(.ody(10)).foregroundStyle(Color.red) }
                if TaskStyle.usesModel(kind: run.kind, action: run.action, model: run.model) { AIMark() }
                if repeats > 1 {
                    Text("+\(repeats - 1) repeats").font(.ody(9)).foregroundStyle(p.muted)
                        .padding(.horizontal, 5).padding(.vertical, 1).background(p.tint(6), in: .capsule)
                }
                if status == "skipped" {
                    Text("skipped" + (text.isEmpty ? "" : " — \(text)")).font(.ody(10)).foregroundStyle(p.muted).lineLimit(1)
                }
                Spacer(minLength: 6)
                if run.isLive { liveBadge } else {
                    Text(TaskStyle.relative(run.timestamp) ?? "").font(.ody(10)).foregroundStyle(p.muted)
                        .help(TaskSchedule.date(run.timestamp)?.formatted() ?? "")
                }
            }
            if status != "skipped" {
                if !text.isEmpty && !(run.isLive && run.result == nil) {
                    Text(ActivityRules.markdown(text)).font(.ody(11)).textSelection(.enabled)
                        .lineLimit(expanded || !long ? nil : 6)
                        .frame(maxWidth: .infinity, alignment: .leading)
                }
                if hasResult {
                    HStack(spacing: 6) {
                        if long { OdyButton(expanded ? "Show less" : "Show more") { withAnimation(Motion.fast) { expanded.toggle() } } }
                        Spacer()
                        if run.kind == "llm" || run.kind == "research" {
                            OdyButton("Open in chat", action: open).accessibilityLabel("Open \(run.displayName) in chat")
                            if run.kind == "research", !(run.researchId ?? "").isEmpty {
                                OdyButton("Visual report", action: report).help("Open the research report")
                            }
                        } else {
                            OdyButton("Copy log") { ActivityRules.copy("\(run.displayName)\n\(text)"); store.flash("Log copied") }
                        }
                        if let label = TaskStyle.cacheLabel(run.action) {
                            OdyButton("Clear cache") { store.askClearCache(taskID: run.taskId, label: label) }
                        }
                        OdyButton("Run again") { Task { await store.runNow(run.taskId) } }.accessibilityLabel("Run \(run.displayName) again")
                    }
                }
            }
        }
        .padding(.horizontal, 10).padding(.vertical, status == "skipped" ? 5 : 8)
        .background(p.panel.opacity(0.5), in: .rect(cornerRadius: 6))
        .overlay(alignment: .leading) {
            UnevenRoundedRectangle(topLeadingRadius: 6, bottomLeadingRadius: 6)
                .fill(Color(hue: hue / 360, saturation: 0.55, brightness: 0.8)).frame(width: 2)
        }
        .overlay(RoundedRectangle(cornerRadius: 6).stroke(p.border.opacity(0.5)))
        .opacity(status == "skipped" ? 0.55 : 1)
        .contentShape(.rect)
        .onTapGesture { if long { withAnimation(Motion.fast) { expanded.toggle() } } }
    }

    private var liveBadge: some View {
        let p = theme.palette
        let queued = run.status == "queued"
        let since = TaskSchedule.date(run.startedAt) ?? .now
        return HStack(spacing: 5) {
            TimelineView(.periodic(from: .now, by: 1)) { ctx in
                let secs = ctx.date.timeIntervalSince(since)
                Text(queued ? "Queued" : "\(secs > 1800 ? "Still running" : "Running") \(ActivityRules.elapsed(secs))")
                    .font(.ody(10, .semibold)).foregroundStyle(p.accent).monospacedDigit()
            }
            ProgressView().controlSize(.mini)
            if queued {
                OdyIconButton(symbol: "play.fill", label: "Start now in parallel") { Task { await store.runNow(run.taskId, force: true) } }
            }
            OdyIconButton(symbol: "stop.fill", label: "Stop this task") {
                Task { await store.perform("Task stopped") { try await store.client.stopTask(id: run.taskId) } }
            }
        }
    }

    private func dotColor(_ s: String) -> Color {
        switch s {
        case "ok": .green
        case "error": .red
        case "running", "queued": theme.palette.accent
        default: theme.palette.muted
        }
    }
}

/// Completed tab card (web: .task-completed-preview-row): the output as an assistant bubble.
private struct CompletedCard: View {
    @Environment(ThemeStore.self) private var theme
    let run: TaskRun
    let open: () -> Void

    var body: some View {
        let p = theme.palette
        let raw = (run.result ?? run.error ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 6) {
                Image(systemName: TaskStyle.symbol(action: run.action, kind: run.kind))
                    .font(.system(size: 10)).foregroundStyle(p.fg.opacity(0.45))
                Text(run.displayName).font(.ody(12, .semibold)).lineLimit(1)
                AIMark()
                Spacer()
                Text(TaskStyle.relative(run.timestamp) ?? "").font(.ody(10)).foregroundStyle(p.muted)
                    .help(TaskSchedule.date(run.timestamp)?.formatted() ?? "")
            }
            VStack(alignment: .leading, spacing: 4) {
                if let m = run.model, !m.isEmpty {
                    Text(m.split(separator: "/").last.map(String.init) ?? m).font(.ody(9)).foregroundStyle(p.muted)
                }
                Text(ActivityRules.markdown(raw.count > 1400 ? raw.prefix(1400) + "…" : raw))
                    .font(.ody(12)).textSelection(.enabled)
                    .frame(maxWidth: .infinity, alignment: .leading)
            }
            .padding(10)
            .background(p.aiBubbleBg, in: .rect(cornerRadius: 10))
            HStack(spacing: 6) {
                Spacer()
                OdyButton("Copy") { ActivityRules.copy(raw) }
                OdyButton("Open chat", prominent: true, action: open).accessibilityLabel("Open \(run.displayName) in chat")
            }
        }
        .padding(10)
        .background(p.panel.opacity(0.5), in: .rect(cornerRadius: 10))
        .overlay(RoundedRectangle(cornerRadius: 10).stroke(p.border.opacity(0.5)))
    }
}

// MARK: - Run history (tasks.js `_showRunHistory`)

struct TaskHistoryView: View {
    @Environment(ThemeStore.self) private var theme
    let store: TasksStore
    let task: ScheduledTask
    @State private var runs: LoadState<[TaskRun]> = .loading

    var body: some View {
        let p = theme.palette
        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 10) {
                OdyButton("← Back") { store.history = nil }.accessibilityLabel("Back")
                Text("\(task.name) — Run history").font(.ody(13)).opacity(0.7)
            }
            Loadable(state: runs, retry: { Task { await load() } }) { runs in
                if runs.isEmpty {
                    EmptyState(symbol: "clock.arrow.circlepath", title: "No runs yet.")
                } else {
                    ScrollView {
                        LazyVStack(spacing: 6) {
                            ForEach(runs) { HistoryRow(run: $0) }
                        }
                        .padding(.bottom, 12)
                    }
                }
            }
        }
        .foregroundStyle(p.fg)
        .onExitCommand { store.history = nil }
        .task { await load() }
        .onChange(of: TaskNotifier.shared.received) { Task { await load() } }
    }

    private func load() async {
        do { runs = .loaded(try await store.client.taskRuns(id: task.id)) } catch { runs = .failed(AppModel.describe(error)) }
    }
}

private struct HistoryRow: View {
    @Environment(ThemeStore.self) private var theme
    let run: TaskRun
    @State private var expanded = false

    var body: some View {
        let p = theme.palette
        let text = run.result ?? run.error ?? "—"
        let long = text.count > 300
        let color: Color = run.status == "success" ? .green : (run.status == "error" || run.status == "failed") ? .red : .orange
        VStack(alignment: .leading, spacing: 5) {
            HStack(spacing: 6) {
                Circle().fill(color).frame(width: 7, height: 7).shadow(color: color, radius: 3)
                Text(run.status).font(.ody(11, .semibold))
                if let m = run.model { Text(m.split(separator: "/").last.map(String.init) ?? m).font(.ody(10)).foregroundStyle(p.muted) }
                Spacer()
                Text(TaskStyle.absolute(run.startedAt)).font(.ody(10)).foregroundStyle(p.muted)
                    .help(TaskStyle.relative(run.startedAt) ?? "")
            }
            Text(expanded || !long ? text : text.prefix(300) + "…")
                .font(.ody(11)).opacity(0.85).textSelection(.enabled)
                .frame(maxWidth: .infinity, alignment: .leading)
        }
        .padding(10)
        .background(p.panel.opacity(0.5), in: .rect(cornerRadius: 6))
        .overlay(alignment: .leading) { Rectangle().fill(color.opacity(0.7)).frame(width: 2) }
        .overlay(RoundedRectangle(cornerRadius: 6).stroke(p.border.opacity(0.5)))
        .contentShape(.rect)
        .onTapGesture { if long { withAnimation(Motion.fast) { expanded.toggle() } } }
    }
}

/// The research report a task produced, hosted in its own window.
private struct TaskResearchReportWindow: View {
    @Environment(ThemeStore.self) private var theme
    let model: AppModel
    let id: String
    @State private var host: NSView?

    var body: some View {
        ResearchReportView(model: model, store: ResearchStore.shared(model.client), id: id, close: { OdyWindows.close(host) })
            .background(WindowReader(view: $host))
            .background(theme.palette.bg)
    }
}
