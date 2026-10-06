import OdysseusKit
import SwiftUI

/// Tasks (static/js/tasks.js): scheduled prompts, research and built-in actions.
/// Tabs Tasks / Activity / Completed / Add; the editor and run history open in place.
struct TasksView: View {
    @Environment(ThemeStore.self) private var theme
    let model: AppModel
    @State private var store: TasksStore

    init(model: AppModel) {
        self.model = model
        _store = State(initialValue: TasksStore(client: model.client))
    }

    var body: some View {
        let p = theme.palette
        FeatureScreen(Feature.tasks.title, symbol: Feature.tasks.symbol) {
            TasksTabBar(store: store)
        } content: {
            VStack(spacing: 0) {
                Group {
                    if let editor = store.editor {
                        TaskEditorView(store: store, model: model, state: editor)
                            .id(editor.id)
                    } else if let task = store.history {
                        TaskHistoryView(store: store, task: task)
                    } else {
                        switch store.tab {
                        case .tasks: TaskListView(store: store)
                        case .activity: TaskActivityView(store: store, model: model, completedOnly: false)
                        case .completed: TaskActivityView(store: store, model: model, completedOnly: true)
                        case .add: TaskPresetView(store: store)
                        }
                    }
                }
                .padding(.horizontal, 20).padding(.top, 14)
                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
                TasksClock()
            }
        }
        .overlay(alignment: .bottom) {
            if let toast = store.toast {
                Text(toast.text)
                    .font(.ody(11, .medium))
                    .foregroundStyle(toast.error ? p.accent : p.fg)
                    .padding(.horizontal, 12).padding(.vertical, 7)
                    .background(p.panel, in: .rect(cornerRadius: 6))
                    .overlay(RoundedRectangle(cornerRadius: 6).stroke(toast.error ? p.accent.opacity(0.6) : p.border))
                    .padding(.bottom, 36)
                    .transition(.move(edge: .bottom).combined(with: .opacity))
            }
        }
        .animation(Motion.fast, value: store.toast?.text)
        .alert(store.confirm?.title ?? "", isPresented: Binding(get: { store.confirm != nil }, set: { if !$0 { store.confirm = nil } })) {
            if let c = store.confirm {
                Button(c.button, role: c.destructive ? .destructive : nil) { Task { await c.action() } }
                Button("Cancel", role: .cancel) {}
            }
        }
        .task {
            // ponytail: started here per the porting brief; move to app start so
            // notifications arrive before Tasks is first opened.
            TaskNotifier.shared.start(client: model.client) { model.feature = .tasks }
            await store.firstLoad()
        }
        .onChange(of: TaskNotifier.shared.received) {
            if let n = TaskNotifier.shared.last, !TaskNotifier.shared.posting {
                store.flash("Task \(n.succeeded ? "finished" : "failed"): \(n.taskName)", error: !n.succeeded)
            }
            Task { await store.refresh() }
        }
    }
}

// MARK: - Store

@MainActor @Observable
final class TasksStore {
    enum Tab: String, CaseIterable { case tasks, activity, completed, add }
    enum Sort: String, CaseIterable { case recent = "Recent", name = "A–Z", status = "Status" }

    struct Confirm {
        var title: String
        var button: String
        var destructive = false
        var action: () async -> Void
    }

    let client: OdysseusClient
    var tab: Tab = .tasks { didSet { editor = nil; history = nil } }
    var editor: TaskEditorState?
    var history: ScheduledTask?
    var tasks: LoadState<[ScheduledTask]> = .loading
    var runs: LoadState<[TaskRun]> = .loading
    var runsLimit = 40
    var runsHasMore = false
    var actions: [TaskMetaItem] = []
    var events: [TaskMetaItem] = []
    var outputTargets: [TaskOutputTarget] = []
    var emailAccounts: [TaskEmailAccount] = []
    var toast: (text: String, error: Bool)?
    var confirm: Confirm?

    // List view state (tasks.js `_taskSearch`, `_taskFilter`, `_taskSort`, select mode).
    var search = ""
    var filter: String?
    var sort: Sort = .recent
    var selecting = false
    var selected: Set<String> = []

    @ObservationIgnored private var toastTask: Task<Void, Never>?

    init(client: OdysseusClient) { self.client = client }

    var list: [ScheduledTask] { if case let .loaded(t) = tasks { t } else { [] } }
    var runList: [TaskRun] { if case let .loaded(r) = runs { r } else { [] } }

    func firstLoad() async {
        await load()
        try? await client.markTasksOnboarded()
        actions = (try? await client.taskActions()) ?? []
        events = (try? await client.taskEvents()) ?? []
        outputTargets = (try? await client.taskOutputTargets()) ?? []
        emailAccounts = ((try? await client.taskEmailAccounts()) ?? []).filter { $0.enabled != false }
        await loadRuns()
    }

    func load() async {
        do { tasks = .loaded(try await client.tasks()) } catch {
            if case .loaded = tasks { return }  // keep the list on a transient failure
            tasks = .failed(AppModel.describe(error))
        }
    }

    func loadRuns() async {
        do {
            let r = try await client.recentTaskRuns(limit: runsLimit, maxResultChars: 10000)
            runs = .loaded(r.runs)
            runsHasMore = r.hasMore && runsLimit < 200
        } catch {
            if case .loaded = runs { return }
            runs = .failed(AppModel.describe(error))
        }
    }

    func refresh() async {
        await load()
        await loadRuns()
    }

    func flash(_ text: String, error: Bool = false) {
        toast = (text, error)
        toastTask?.cancel()
        toastTask = Task {
            try? await Task.sleep(for: .seconds(error ? 5 : 3))
            if !Task.isCancelled { toast = nil }
        }
    }

    /// Runs `op`, toasts `done` or the server's error, then reloads the list.
    func perform(_ done: String?, _ op: () async throws -> Void) async {
        do {
            try await op()
            if let done { flash(done) }
        } catch {
            flash(AppModel.describe(error), error: true)
        }
        await refresh()
    }

    // MARK: Actions (tasks.js `_do*`)

    func runNow(_ id: String, force: Bool = false) async {
        do {
            try await client.runTask(id: id, force: force)
            flash(force ? "Task triggered in parallel" : "Task triggered")
        } catch OdysseusError.http(409, _) {
            flash("Task is already running", error: true)
        } catch {
            flash(AppModel.describe(error), error: true)
        }
        try? await Task.sleep(for: .milliseconds(400))
        await loadRuns()
    }

    func setPaused(_ task: ScheduledTask, _ paused: Bool) async {
        await perform(paused ? "Task paused" : "Task resumed") {
            if paused { try await client.pauseTask(id: task.id) } else { try await client.resumeTask(id: task.id) }
        }
    }

    func askDelete(_ task: ScheduledTask) {
        confirm = Confirm(title: "Delete this task and all its run history?", button: "Delete", destructive: true) {
            await self.perform("Task deleted") { try await self.client.deleteTask(id: task.id) }
        }
    }

    func askRevert(_ task: ScheduledTask) {
        confirm = Confirm(title: "Revert this built-in task to its default schedule and settings?", button: "Revert") {
            await self.perform("Reverted to default") { try await self.client.revertTask(id: task.id) }
        }
    }

    func askClearCache(taskID: String, label: String) {
        confirm = Confirm(title: "Clear cached \(label) for this task?", button: "Clear") {
            do {
                let n = try await self.client.clearTaskCache(id: taskID)
                self.flash("Cleared \(label)\(n > 0 ? " (\(n))" : "")")
            } catch {
                self.flash("Clear cache failed: \(AppModel.describe(error))", error: true)
            }
        }
    }

    func askBulkDelete() {
        let ids = selected
        guard !ids.isEmpty else { return }
        confirm = Confirm(title: "Delete \(ids.count) task\(ids.count > 1 ? "s" : "")? This cannot be undone.",
                          button: "Delete", destructive: true) {
            var failed = 0
            await withTaskGroup(of: Bool.self) { group in
                for id in ids { group.addTask { (try? await self.client.deleteTask(id: id)) != nil } }
                for await ok in group where !ok { failed += 1 }
            }
            let deleted = ids.count - failed
            self.flash(failed > 0 ? "Deleted \(deleted), failed \(failed)" : "Deleted \(deleted) task\(deleted > 1 ? "s" : "")",
                       error: failed > 0)
            self.selecting = false
            self.selected = []
            await self.refresh()
        }
    }

    /// "Pause all" when anything is active, else "Resume all" (tasks.js `_doToggleAll`).
    func askToggleAll() {
        let hasActive = list.contains { $0.status == "active" }
        let targets = list.filter { $0.status == (hasActive ? "active" : "paused") }
        guard !targets.isEmpty else { return }
        let verb = hasActive ? "Pause" : "Resume"
        confirm = Confirm(title: "\(verb) all \(targets.count) \(hasActive ? "active" : "paused") task(s)?", button: "\(verb) all") {
            var fails: [String] = []
            for t in targets {
                do {
                    if hasActive { try await self.client.pauseTask(id: t.id) } else { try await self.client.resumeTask(id: t.id) }
                } catch { fails.append(t.name) }
            }
            if fails.isEmpty { self.flash("\(verb)d all \(targets.count) task(s)") }
            else { self.flash("\(verb)d \(targets.count - fails.count)/\(targets.count) — failed: \(fails.prefix(3).joined(separator: ", "))", error: true) }
            await self.refresh()
        }
    }

    func edit(_ task: ScheduledTask) {
        editor = TaskEditorState(draft: TaskDraft(task), taskID: task.id, webhookURL: client.webhookURL(for: task))
    }
}

// MARK: - Tab bar (web: .memory-tabs.tasks-tabs)

private struct TasksTabBar: View {
    @Environment(ThemeStore.self) private var theme
    @Bindable var store: TasksStore

    var body: some View {
        let p = theme.palette
        HStack(spacing: 2) {
            ForEach(TasksStore.Tab.allCases, id: \.self) { tab in
                let on = store.tab == tab && store.editor == nil && store.history == nil
                    || (tab == .add && store.editor != nil && store.editor?.taskID == nil)
                Button { store.tab = tab } label: {
                    HStack(spacing: 5) {
                        Image(systemName: tab.symbol).font(.system(size: 11, weight: .medium))
                        Text(tab.title).font(.ody(11, .semibold))
                        if let n = count(tab) { Text("\(n)").font(.ody(10)).opacity(0.6) }
                    }
                    .foregroundStyle(on ? p.accent : p.fg.opacity(0.7))
                    .padding(.horizontal, 10).padding(.vertical, 5)
                    .background(on ? p.accent.opacity(0.12) : .clear, in: .rect(cornerRadius: 6))
                    .contentShape(.rect)
                }
                .buttonStyle(.plain)
                .accessibilityLabel(tab.title)
                .accessibilityAddTraits(on ? .isSelected : [])
            }
        }
    }

    private func count(_ tab: TasksStore.Tab) -> Int? {
        switch tab {
        case .tasks: store.list.count
        case .completed: store.runList.filter(\.isChatResult).count
        default: nil
        }
    }
}

extension TasksStore.Tab {
    var title: String {
        switch self {
        case .tasks: "Tasks"
        case .activity: "Activity"
        case .completed: "Completed"
        case .add: "Add"
        }
    }

    var symbol: String {
        switch self {
        case .tasks: "checklist"
        case .activity: "waveform.path.ecg"
        case .completed: "checkmark"
        case .add: "plus.circle"
        }
    }
}

// MARK: - Tasks tab

private struct TaskListView: View {
    @Environment(ThemeStore.self) private var theme
    @Bindable var store: TasksStore

    var body: some View {
        let p = theme.palette
        VStack(alignment: .leading, spacing: 10) {
            HStack(alignment: .firstTextBaseline, spacing: 8) {
                Text("Ongoing Tasks").font(.odySans(15, .semibold))
                if !store.list.isEmpty {
                    Text("\(store.list.count) task\(store.list.count == 1 ? "" : "s")").font(.ody(10)).foregroundStyle(p.muted)
                }
                Spacer()
                let hasActive = store.list.contains { $0.status == "active" }
                let hasPaused = store.list.contains { $0.status == "paused" }
                OdyButton(hasActive || !hasPaused ? "Pause all" : "Resume all") { store.askToggleAll() }
                    .disabled(!hasActive && !hasPaused)
                    .opacity(!hasActive && !hasPaused ? 0.4 : 1)
            }
            Text("Scheduled prompts and actions that run automatically. Results appear in a dedicated session.")
                .font(.ody(11)).foregroundStyle(p.muted)

            HStack(spacing: 6) {
                Picker("Sort", selection: $store.sort) {
                    ForEach(TasksStore.Sort.allCases, id: \.self) { Text($0.rawValue) }
                }
                .labelsHidden().pickerStyle(.menu).frame(width: 96).font(.ody(11))
                .accessibilityLabel("Sort tasks")
                OdyButton(store.selecting ? "Cancel" : "Select", prominent: store.selecting) {
                    store.selecting.toggle()
                    store.selected = []
                }
                OdyField("Search tasks…", text: $store.search)
            }

            if store.selecting { bulkBar }
            chips

            Loadable(state: store.tasks, retry: { Task { await store.load() } }) { _ in
                let visible = visibleTasks
                if store.list.isEmpty {
                    EmptyState(symbol: "checklist", title: "No tasks yet", detail: "Create one to get started.")
                } else if visible.isEmpty {
                    EmptyState(symbol: "magnifyingglass", title: "No matching tasks.")
                } else {
                    ScrollView {
                        LazyVStack(spacing: 4) {
                            ForEach(visible) { TaskCard(store: store, task: $0) }
                        }
                        .padding(.bottom, 12)
                    }
                    .scrollIndicators(.automatic)
                }
            }
        }
    }

    private var bulkBar: some View {
        let p = theme.palette
        let all = !store.list.isEmpty && store.list.allSatisfy { store.selected.contains($0.id) }
        return HStack(spacing: 10) {
            Toggle("All", isOn: Binding(get: { all }, set: { store.selected = $0 ? Set(store.list.map(\.id)) : [] }))
                .toggleStyle(.checkbox).font(.ody(11))
            Text("\(store.selected.count) Selected").font(.ody(11)).foregroundStyle(p.muted)
            Spacer()
            OdyButton("Delete", prominent: true) { store.askBulkDelete() }
                .disabled(store.selected.isEmpty).opacity(store.selected.isEmpty ? 0.4 : 1)
        }
        .padding(.horizontal, 10).padding(.vertical, 6)
        .background(p.tint(5), in: .rect(cornerRadius: 6))
    }

    @ViewBuilder private var chips: some View {
        let counts = Dictionary(grouping: store.list, by: TaskStyle.category).mapValues(\.count)
        if counts.count > 1 {
            let cats = counts.keys.sorted { TaskStyle.categoryRank($0) < TaskStyle.categoryRank($1) }
            ScrollView(.horizontal) {
                HStack(spacing: 5) {
                    TaskChip(label: "all (\(store.list.count))", active: store.filter == nil) { store.filter = nil }
                    ForEach(cats, id: \.self) { c in
                        TaskChip(label: "\(c) (\(counts[c] ?? 0))", active: store.filter == c) {
                            store.filter = store.filter == c ? nil : c
                        }
                    }
                }
            }
            .scrollIndicators(.hidden)
        }
    }

    private var visibleTasks: [ScheduledTask] {
        let q = store.search.trimmingCharacters(in: .whitespaces).lowercased()
        let statusRank = ["active": 0, "paused": 1, "completed": 2]
        return store.list
            .filter { t in
                if let f = store.filter, TaskStyle.category(t) != f { return false }
                return q.isEmpty || "\(t.name) \(t.prompt ?? "") \(t.action ?? "")".lowercased().contains(q)
            }
            .sorted { a, b in
                switch store.sort {
                case .name: return a.name.localizedCompare(b.name) == .orderedAscending
                case .status:
                    let sa = statusRank[a.status] ?? 9, sb = statusRank[b.status] ?? 9
                    return sa != sb ? sa < sb : a.name.localizedCompare(b.name) == .orderedAscending
                case .recent:
                    let ia = TaskStyle.categoryRank(TaskStyle.category(a)), ib = TaskStyle.categoryRank(TaskStyle.category(b))
                    return ia != ib ? ia < ib : a.name.localizedCompare(b.name) == .orderedAscending
                }
            }
    }
}

/// Library-style filter chip (web: .memory-cat-chip).
struct TaskChip: View {
    @Environment(ThemeStore.self) private var theme
    let label: String
    let active: Bool
    let action: () -> Void

    var body: some View {
        let p = theme.palette
        Button(action: action) {
            Text(label)
                .font(.ody(10, active ? .semibold : .regular))
                .foregroundStyle(active ? p.accent : p.fg.opacity(0.75))
                .padding(.horizontal, 8).padding(.vertical, 3)
                .background(active ? p.accent.opacity(0.14) : p.tint(5), in: .capsule)
                .overlay(Capsule().stroke(active ? p.accent.opacity(0.5) : p.border.opacity(0.6)))
        }
        .buttonStyle(.plain)
    }
}

/// One task (web: .memory-item.task-card) — click to expand, status pill toggles pause.
private struct TaskCard: View {
    @Environment(ThemeStore.self) private var theme
    let store: TasksStore
    let task: ScheduledTask
    @State private var expanded = false
    @State private var hover = false

    var body: some View {
        let p = theme.palette
        VStack(alignment: .leading, spacing: 3) {
            HStack(spacing: 6) {
                if store.selecting {
                    Toggle("Select \(task.name)", isOn: Binding(
                        get: { store.selected.contains(task.id) },
                        set: { if $0 { store.selected.insert(task.id) } else { store.selected.remove(task.id) } }))
                        .toggleStyle(.checkbox).labelsHidden()
                }
                Image(systemName: TaskStyle.symbol(action: task.action, kind: task.taskType))
                    .font(.system(size: 11)).foregroundStyle(p.fg.opacity(0.45)).frame(width: 14)
                Text(task.name).font(.ody(12, .semibold)).lineLimit(1)
                if TaskStyle.usesModel(kind: task.taskType, action: task.action, model: task.model) { AIMark() }
                if task.isBuiltin {
                    Text(task.isModified ? "built-in · edited" : "built-in")
                        .font(.ody(9)).foregroundStyle(p.muted)
                        .padding(.horizontal, 5).padding(.vertical, 1)
                        .overlay(Capsule().stroke(p.border))
                        .help(task.isModified ? "Built-in task — edited from its default" : "Built-in task")
                }
                Spacer(minLength: 6)
                statusPill
                Menu { menuItems } label: {
                    Image(systemName: "ellipsis").font(.system(size: 12, weight: .medium)).frame(width: 22, height: 22)
                }
                .menuStyle(.borderlessButton).menuIndicator(.hidden).fixedSize()
                .opacity(hover || expanded ? 1 : 0.35)
                .accessibilityLabel("Actions")
            }
            Text(metaLine).font(.ody(10)).foregroundStyle(p.fg.opacity(0.45)).lineLimit(1)
                .padding(.leading, store.selecting ? 42 : 20)

            if expanded { detail.transition(.opacity) }
        }
        .padding(.horizontal, 10).padding(.vertical, 8)
        .background(expanded ? p.tint(6) : (hover ? p.tint(4) : p.panel.opacity(0.5)), in: .rect(cornerRadius: 6))
        .overlay(RoundedRectangle(cornerRadius: 6).stroke(p.border.opacity(0.5)))
        .opacity(task.status == "paused" ? 0.7 : 1)
        .contentShape(.rect)
        .onTapGesture {
            if store.selecting {
                if store.selected.contains(task.id) { store.selected.remove(task.id) } else { store.selected.insert(task.id) }
            } else {
                withAnimation(Motion.fast) { expanded.toggle() }
            }
        }
        .onHover { hover = $0 }
        .contextMenu { menuItems }
        .accessibilityElement(children: .contain)
        .accessibilityAction(named: expanded ? "Collapse" : "Expand") { withAnimation(Motion.fast) { expanded.toggle() } }
    }

    @ViewBuilder private var statusPill: some View {
        if task.status == "active" || task.status == "paused" {
            let active = task.status == "active"
            Button { Task { await store.setPaused(task, active) } } label: {
                HStack(spacing: 3) {
                    Image(systemName: active ? "play.fill" : "pause.fill").font(.system(size: 7))
                    Text(task.status).font(.ody(9, .semibold))
                }
                .foregroundStyle(active ? Color.green : Color.orange)
                .padding(.horizontal, 6).padding(.vertical, 2)
                .background((active ? Color.green : Color.orange).opacity(0.12), in: .capsule)
                .overlay(Capsule().stroke((active ? Color.green : Color.orange).opacity(0.4)))
            }
            .buttonStyle(.plain)
            .help(active ? "Active - click to pause" : "Paused - click to resume")
            .accessibilityLabel(active ? "Active, pause \(task.name)" : "Paused, resume \(task.name)")
        }
    }

    @ViewBuilder private var menuItems: some View {
        if task.status != "completed" {
            Button("Run now", systemImage: "bolt") { Task { await store.runNow(task.id) } }
        }
        Button("Edit", systemImage: "square.and.pencil") { store.edit(task) }
        if task.status == "active" {
            Button("Pause", systemImage: "pause") { Task { await store.setPaused(task, true) } }
        } else if task.status == "paused" {
            Button("Resume", systemImage: "play") { Task { await store.setPaused(task, false) } }
        }
        Button("History", systemImage: "clock.arrow.circlepath") { store.history = task }
        if task.isBuiltin && task.isModified {
            Button("Revert to default", systemImage: "arrow.uturn.backward") { store.askRevert(task) }
        }
        if let label = TaskStyle.cacheLabel(task.action) {
            Button("Clear cache", systemImage: "trash.slash") { store.askClearCache(taskID: task.id, label: label) }
        }
        Divider()
        Button("Delete", systemImage: "trash", role: .destructive) { store.askDelete(task) }
    }

    private var metaLine: String {
        var parts = [TaskStyle.scheduleLabel(task)]
        if task.status == "active", let next = TaskStyle.relative(task.nextRun) { parts.append("Next: \(next)") }
        if task.runCount > 0 { parts.append("\(task.runCount) run\(task.runCount == 1 ? "" : "s")") }
        return parts.joined(separator: " · ")
    }

    private var detail: some View {
        let p = theme.palette
        var extra: [String] = []
        if let last = TaskStyle.relative(task.lastRun) { extra.append("Last: \(last)") }
        if let out = task.outputTarget, out != "session" {
            extra.append("→ " + out.replacingOccurrences(of: "mcp__", with: "").replacingOccurrences(of: "__", with: " › "))
        }
        if let m = task.model, !m.isEmpty { extra.append("model: \(m.split(separator: "/").last.map(String.init) ?? m)") }
        let description = task.taskType == "action"
            ? (store.actions.first { $0.name == task.action }?.description ?? task.action ?? "—")
            : (task.prompt ?? "")
        return VStack(alignment: .leading, spacing: 6) {
            Rectangle().fill(p.border.opacity(0.6)).frame(height: 1)
            if !extra.isEmpty { Text(extra.joined(separator: " · ")).font(.ody(10)).foregroundStyle(p.fg.opacity(0.45)) }
            if let status = task.lastRunStatus {
                let err = status == "error" || status == "failed"
                let result = (task.lastRunResult ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
                Button { store.history = task } label: {
                    HStack(alignment: .top, spacing: 5) {
                        Text(err ? "✗" : "✓").font(.ody(11, .bold)).foregroundStyle(err ? Color.red : Color.green)
                        Text(result.isEmpty ? (err ? "Failed (no detail)" : "Success (no output)")
                             : (result.count > 200 ? result.prefix(200) + "…" : result))
                            .font(.ody(11)).opacity(0.9).multilineTextAlignment(.leading)
                    }
                    .padding(.horizontal, 8).padding(.vertical, 4)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .background((err ? Color.red : Color.green).opacity(0.08), in: .rect(cornerRadius: 2))
                    .overlay(alignment: .leading) { Rectangle().fill(err ? Color.red : Color.green).frame(width: 2) }
                }
                .buttonStyle(.plain)
                .help("Open full history")
            }
            if !description.isEmpty {
                Text(description).font(.ody(11)).opacity(0.6).lineLimit(2)
            }
            HStack(spacing: 6) {
                Spacer()
                if task.status != "completed" {
                    OdyButton("Run") { Task { await store.runNow(task.id) } }.accessibilityLabel("Run \(task.name)")
                }
                OdyButton("Edit") { store.edit(task) }.accessibilityLabel("Edit \(task.name)")
            }
        }
        .padding(.top, 4)
    }
}

/// The four-point "uses a model" star (web: .task-ai-mark).
struct AIMark: View {
    @Environment(ThemeStore.self) private var theme
    var body: some View {
        Image(systemName: "sparkle").font(.system(size: 9)).foregroundStyle(theme.palette.accent.opacity(0.8))
            .help("Uses model").accessibilityLabel("Uses model")
    }
}

/// Live date + time under the tabs (web: .tasks-clock).
private struct TasksClock: View {
    @Environment(ThemeStore.self) private var theme
    var body: some View {
        TimelineView(.periodic(from: .now, by: 1)) { ctx in
            Text(ctx.date.formatted(.dateTime.weekday(.wide).month(.abbreviated).day().year()) + " · "
                 + ctx.date.formatted(.dateTime.hour().minute().second()))
                .font(.ody(10)).foregroundStyle(theme.palette.muted)
                .frame(maxWidth: .infinity).padding(.vertical, 6)
        }
    }
}

// MARK: - Shared presentation rules (tasks.js helpers)

enum TaskStyle {
    static let daysOfWeek = ["Monday", "Tuesday", "Wednesday", "Thursday", "Friday", "Saturday", "Sunday"]

    private static let categories: [String: String] = [
        "tidy_sessions": "Chats", "tidy_documents": "Documents", "consolidate_memory": "Memory",
        "tidy_research": "Research", "tidy_calendar": "Calendar", "classify_events": "Calendar",
        "ping_events": "Calendar", "extract_email_events": "Calendar", "summarize_emails": "Email",
        "draft_email_replies": "Email", "email_auto_translate": "Email", "learn_sender_signatures": "Email",
        "check_email_urgency": "Email", "daily_brief": "Assistant", "test_skills": "Skills",
        "audit_skills": "Skills", "ssh_command": "System", "run_script": "System", "run_local": "System",
        "cookbook_serve": "Cookbook",
    ]
    private static let categoryOrder = ["Cookbook", "Other", "Calendar", "Email", "Chats", "Documents",
                                        "Memory", "Research", "Skills", "Assistant", "System"]

    static func category(_ t: ScheduledTask) -> String {
        if t.taskType == "action", let a = t.action { return categories[a] ?? "Other" }
        if t.taskType == "llm" { return t.crewMemberId != nil ? "Assistant" : "Other" }
        return "Other"
    }

    static func categoryRank(_ c: String) -> Int { categoryOrder.firstIndex(of: c) ?? 99 }

    static func symbol(action: String?, kind: String?) -> String {
        switch action ?? "" {
        case "tidy_sessions": "bubble.left"
        case "tidy_documents": "doc.text"
        case "consolidate_memory": "brain"
        case "tidy_research": "magnifyingglass"
        case "tidy_calendar", "classify_events", "extract_email_events", "ping_events": "calendar"
        case "summarize_emails": "envelope"
        case "draft_email_replies": "arrowshape.turn.up.left"
        case "email_auto_translate": "character.bubble"
        case "learn_sender_signatures": "signature"
        case "check_email_urgency": "bell"
        case "test_skills", "audit_skills": "checkmark.square"
        case "daily_brief": "clock"
        case "cookbook_serve": "book"
        default: kind == "action" ? "gearshape" : kind == "research" ? "magnifyingglass" : "bubble.left"
        }
    }

    private static let modelBackedActions: Set<String> = [
        "summarize_emails", "draft_email_replies", "email_auto_translate", "extract_email_events", "classify_events",
        "learn_sender_signatures", "check_email_urgency", "test_skills", "audit_skills", "consolidate_memory",
    ]

    static func usesModel(kind: String?, action: String?, model: String?) -> Bool {
        kind == "llm" || kind == "research" || !(model ?? "").isEmpty || modelBackedActions.contains(action ?? "")
    }

    static func cacheLabel(_ action: String?) -> String? {
        [
            "summarize_emails": "email summaries", "draft_email_replies": "AI reply drafts",
            "email_auto_translate": "email translations", "extract_email_events": "email calendar cache",
            "learn_sender_signatures": "sender signatures", "check_email_urgency": "email tags",
        ][action ?? ""]
    }

    static let emailAccountActions: Set<String> = [
        "summarize_emails", "draft_email_replies", "email_auto_translate", "extract_email_events", "check_email_urgency",
    ]

    /// tasks.js `_scheduleLabel`.
    static func scheduleLabel(_ t: ScheduledTask) -> String {
        switch t.triggerType {
        case "event":
            let n = t.triggerCount ?? 1
            return "Every \(n) \((t.triggerEvent ?? "event").replacingOccurrences(of: "_", with: " "))\(n > 1 ? "s" : "")"
        case "webhook": return "Webhook"
        default: break
        }
        let (h, m) = TaskSchedule.local(fromUTC: t.scheduledTime ?? "00:00")
        let time = Calendar.current.date(bySettingHour: h, minute: m, second: 0, of: .now)?
            .formatted(date: .omitted, time: .shortened) ?? ""
        switch t.schedule {
        case "cron": return "Cron: \(t.cronExpression ?? "?")"
        case "once":
            guard let d = TaskSchedule.date(t.scheduledDate) else { return "Once" }
            return "Once on \(d.formatted(date: .numeric, time: .omitted)) at \(d.formatted(date: .omitted, time: .shortened))"
        case "daily": return "Daily at \(time)"
        case "weekly": return "Weekly on \(daysOfWeek[min(max(t.scheduledDay ?? 0, 0), 6)]) at \(time)"
        case "monthly":
            let d = t.scheduledDay ?? 1
            return "Monthly on \(d.formatted(.number))\(ordinal(d)) at \(time)"
        default: return t.schedule ?? "—"
        }
    }

    static func ordinal(_ n: Int) -> String {
        if (11...13).contains(n % 100) { return "th" }
        return [1: "st", 2: "nd", 3: "rd"][n % 10] ?? "th"
    }

    /// tasks.js `_relativeTime`: "just now", "5m ago", "in 2h", "3d ago".
    static func relative(_ iso: String?, now: Date = .now) -> String? {
        guard let d = TaskSchedule.date(iso) else { return nil }
        let diff = d.timeIntervalSince(now), abs = Swift.abs(diff), past = diff < 0
        if abs < 60 { return past ? "just now" : "in a moment" }
        let (n, unit): (Int, String) = abs < 3600 ? (Int((abs / 60).rounded()), "m")
            : abs < 86400 ? (Int((abs / 3600).rounded()), "h") : (Int((abs / 86400).rounded()), "d")
        return past ? "\(n)\(unit) ago" : "in \(n)\(unit)"
    }

    /// tasks.js `_absoluteTime`: HH:mm:ss today, MM/dd HH:mm otherwise.
    static func absolute(_ iso: String?) -> String {
        guard let d = TaskSchedule.date(iso) else { return "" }
        let f = DateFormatter()
        f.dateFormat = Calendar.current.isDateInToday(d) ? "HH:mm:ss" : "MM/dd HH:mm"
        return f.string(from: d)
    }
}
