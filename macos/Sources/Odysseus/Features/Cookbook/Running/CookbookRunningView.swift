import AppKit
import OdysseusKit
import SwiftUI

/// Cookbook "Active" tab (web: cookbookRunning.js `_renderRunningTab`): running
/// downloads, installs and model serves grouped by server, each with a live
/// terminal pane, status badge, uptime, and stop / kill / restart actions.
struct CookbookRunningView: View {
    let model: AppModel
    @State private var store: RunningTasksModel
    @Environment(ThemeStore.self) private var theme

    init(model: AppModel) {
        self.model = model
        _store = State(initialValue: RunningTasksModel(client: model.client))
    }

    var body: some View {
        Loadable(state: store.load, retry: store.retry) { _ in
            if store.state.tasks.isEmpty {
                EmptyState(symbol: "play.circle", title: "Nothing running",
                           detail: "Downloads, installs and model launches show up here.")
            } else {
                list
            }
        }
        .task { await store.run() }
    }

    private var list: some View {
        let p = theme.palette
        return ScrollView {
            VStack(alignment: .leading, spacing: 14) {
                VStack(alignment: .leading, spacing: 4) {
                    HStack(alignment: .firstTextBaseline, spacing: 8) {
                        Text("Active").font(.odySans(15, .semibold))
                        Text("\(store.activeCount)").font(.ody(10)).foregroundStyle(p.muted)
                    }
                    Text("Active downloads, installs and model launches.").font(.ody(11)).foregroundStyle(p.muted)
                }
                if let notice = store.notice {
                    Text(notice).font(.ody(11)).foregroundStyle(p.fg)
                        .padding(.horizontal, 10).padding(.vertical, 6)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .background(p.tint(8), in: .rect(cornerRadius: 6))
                        .transition(.opacity)
                }
                ForEach(store.sections) { RunningSectionView(store: store, section: $0) }
            }
            .padding(16)
            .animation(Motion.fast, value: store.notice)
        }
    }
}

// MARK: - Server section

private struct RunningSectionView: View {
    let store: RunningTasksModel
    let section: RunningTasksModel.Section
    @Environment(ThemeStore.self) private var theme
    @State private var confirm: Confirm?

    enum Confirm: Identifiable {
        case stopAll(Int), clear(Int)
        var id: String { switch self { case .stopAll: "stop"; case .clear: "clear" } }
    }

    private var collapsed: Bool { store.collapsedSections.contains(section.id) }

    var body: some View {
        let p = theme.palette
        let failed = !section.key.isEmpty && section.rows.contains { $0.task.type == "serve" && ["error", "crashed", "failed"].contains($0.status) }
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 8) {
                Button {
                    withAnimation(Motion.fast) {
                        if collapsed { store.collapsedSections.remove(section.id) } else { store.collapsedSections.insert(section.id) }
                    }
                } label: {
                    HStack(spacing: 8) {
                        Image(systemName: "chevron.down").font(.system(size: 10, weight: .semibold))
                            .rotationEffect(.degrees(collapsed ? -90 : 0))
                        Circle().fill(failed ? p.accent : p.fg.opacity(0.6)).frame(width: 7, height: 7)
                            .shadow(color: failed ? p.accent : p.fg.opacity(0.4), radius: 3)
                            .help(section.key.isEmpty ? "Local (this machine)" : (failed ? "Server not responding" : "Reachable"))
                        Text(section.name).font(.ody(12, .semibold))
                    }
                    .contentShape(.rect)
                }
                .buttonStyle(.plain)
                .accessibilityLabel(collapsed ? "Expand \(section.name)" : "Collapse \(section.name)")
                Spacer()
                SmallButton(title: "Stop all", symbol: "stop.fill") {
                    let n = section.rows.filter { RunningTaskRules.isLive($0.status) }.count
                    if n == 0 { Task { await store.stopAll(section) } } else { confirm = .stopAll(n) }
                }
                SmallButton(title: "Clear finished", symbol: "trash") {
                    let n = section.rows.filter { RunningTaskRules.canClear($0.task, status: $0.status, output: store.output(for: $0.task)) }.count
                    if n == 0 { Task { await store.clearFinished(section) } } else { confirm = .clear(n) }
                }
            }
            .foregroundStyle(p.fg)
            if !collapsed {
                if let gpus = store.gpus[section.id], !gpus.isEmpty { GPUStrip(gpus: gpus) }
                ForEach(section.rows) { RunningTaskCard(store: store, row: $0) }
            }
        }
        .confirmationDialog(confirmTitle, isPresented: Binding(get: { confirm != nil }, set: { if !$0 { confirm = nil } }),
                            presenting: confirm) { c in
            switch c {
            case .stopAll: Button("Stop all", role: .destructive) { Task { await store.stopAll(section) } }
            case .clear: Button("Clear") { Task { await store.clearFinished(section) } }
            }
            Button("Cancel", role: .cancel) {}
        }
    }

    private var confirmTitle: String {
        switch confirm {
        case let .stopAll(n)?: "Stop \(n) running task\(n == 1 ? "" : "s") on \(section.name)?"
        case let .clear(n)?: "Clear \(n) finished task\(n == 1 ? "" : "s") on \(section.name)?"
        case nil: ""
        }
    }
}

/// Memory / utilisation per GPU on the section's host (web: the Serve panel's
/// /api/cookbook/gpus monitor), so you can see what the running servers hold.
private struct GPUStrip: View {
    let gpus: [RunningGPU]
    @Environment(ThemeStore.self) private var theme

    var body: some View {
        let p = theme.palette
        VStack(alignment: .leading, spacing: 4) {
            ForEach(gpus, id: \.index) { g in
                let used = Double(g.usedMb ?? 0), total = Double(max(g.totalMb ?? 0, 1))
                HStack(spacing: 8) {
                    Text("GPU\(g.index)").font(.ody(10, .semibold)).foregroundStyle(p.muted)
                    Text(g.name ?? "").font(.ody(10)).lineLimit(1).frame(maxWidth: 160, alignment: .leading)
                    GeometryReader { geo in
                        ZStack(alignment: .leading) {
                            Capsule().fill(p.tint(10))
                            Capsule().fill(used / total > 0.85 ? p.accent : p.fg.opacity(0.6))
                                .frame(width: geo.size.width * min(1, used / total))
                        }
                    }
                    .frame(height: 5)
                    Text(String(format: "%.1f / %.1f GB", used / 1024, total / 1024)).font(.ody(10)).monospacedDigit()
                    if let u = g.utilPct { Text("\(u)%").font(.ody(10)).foregroundStyle(p.muted).frame(width: 34, alignment: .trailing) }
                }
                .accessibilityElement(children: .combine)
            }
        }
        .padding(.horizontal, 10).padding(.vertical, 6)
        .background(p.tint(4), in: .rect(cornerRadius: 6))
    }
}

// MARK: - Task card

private struct RunningTaskCard: View {
    let store: RunningTasksModel
    let row: RunningTasksModel.Row
    @Environment(ThemeStore.self) private var theme
    @State private var hoverClear = false

    private var task: RunningCookbookTask { row.task }
    private var expanded: Bool { store.expanded.contains(task.sessionId) }

    var body: some View {
        let p = theme.palette
        let output = store.output(for: task)
        let badge = RunningTaskRules.badge(type: task.type, status: row.status, progress: row.progress)
        let busy = store.busy[task.sessionId]
        let canClear = RunningTaskRules.canClear(task, status: row.status, output: output)
        let failed = ["error", "crashed", "failed"].contains(row.status)
        VStack(alignment: .leading, spacing: 0) {
            HStack(spacing: 8) {
                let finishedDownload = task.type == "download" && ["done", "completed"].contains(row.status)
                Text((finishedDownload ? "finished" : task.type).uppercased())
                    .font(.ody(9, .semibold)).tracking(0.5)
                    .padding(.horizontal, 5).padding(.vertical, 1)
                    .background(p.tint(10), in: .rect(cornerRadius: 3))
                    .foregroundStyle(finishedDownload ? p.accent : p.fg.opacity(0.8))
                Text(task.name.isEmpty ? task.repoID : task.name).font(.ody(12, .medium)).lineLimit(1).truncationMode(.middle)
                if row.status == "running" { Wave() }
                Spacer(minLength: 6)
                if canClear && busy == nil {
                    Button { Task { await store.clear(task) } } label: {
                        HStack(spacing: 3) {
                            Image(systemName: hoverClear ? "xmark" : "checkmark").font(.system(size: 9, weight: .bold))
                            Text("clear").font(.ody(9, .semibold))
                        }
                        .padding(.horizontal, 6).padding(.vertical, 2)
                        .foregroundStyle(hoverClear ? p.accent : p.fg.opacity(0.8))
                        .background(p.tint(hoverClear ? 10 : 6), in: .capsule)
                    }
                    .buttonStyle(.plain)
                    .onHover { hoverClear = $0 }
                    .help("Clear")
                    .accessibilityLabel("Clear \(task.name)")
                }
                StatusBadge(text: busy ?? badge.text, tone: busy == nil ? badge.tone : .warn)
                    .help(row.live?.diagnosisMessage ?? "")
                actionMenu(output: output, failed: failed)
            }
            .padding(.horizontal, 10).padding(.vertical, 7)
            .background(p.tint(7))
            .contentShape(.rect)
            .onTapGesture { withAnimation(Motion.fast) { store.toggle(task) } }

            subline
            if let diag = row.live?.diagnosisMessage, failed || row.status == "stopped" {
                Label(diag, systemImage: "exclamationmark.triangle")
                    .font(.ody(11)).foregroundStyle(p.accent)
                    .padding(.horizontal, 10).padding(.bottom, 6)
                    .textSelection(.enabled)
            }
            if store.stuck.contains(task.sessionId) {
                HStack(spacing: 8) {
                    Text("Session is still alive after Ctrl-C.").font(.ody(11)).foregroundStyle(p.accent)
                    OdyButton("Force kill") { Task { await store.forceKill(row) } }
                }
                .padding(.horizontal, 10).padding(.bottom, 6)
            }
            if expanded {
                TerminalOutput(text: output, copy: { store.copy(output, "Copied output") })
                    .padding(.horizontal, 8).padding(.bottom, 8)
            }
        }
        .background(p.panel, in: .rect(cornerRadius: 8))
        .overlay(alignment: .leading) {
            UnevenRoundedRectangle(topLeadingRadius: 8, bottomLeadingRadius: 8)
                .fill(failed ? p.accent : (RunningTaskRules.isLive(row.status) ? p.fg.opacity(0.55) : p.tint(30)))
                .frame(width: 3)
        }
        .overlay(RoundedRectangle(cornerRadius: 8).stroke(failed ? p.accent.opacity(0.6) : p.border))
        .clipShape(.rect(cornerRadius: 8))
    }

    private var subline: some View {
        let p = theme.palette
        return HStack(spacing: 10) {
            Text(task.sessionId).font(.ody(9)).foregroundStyle(p.muted).textSelection(.enabled)
            if row.status == "running", let ts = task.ts {
                TimelineView(.periodic(from: .now, by: 1)) { ctx in
                    Text(RunningTaskRules.uptime(type: task.type, since: Date(timeIntervalSince1970: ts / 1000),
                                                 now: ctx.date, pct: downloadPct))
                        .font(.ody(9)).foregroundStyle(p.muted).monospacedDigit()
                }
            }
            if let tps = row.live?.tps { Text(String(format: "%.1f tok/s", tps)).font(.ody(9)).foregroundStyle(p.muted) }
            if let reqs = row.live?.reqs { Text("\(reqs) req\(reqs == 1 ? "" : "s")").font(.ody(9)).foregroundStyle(p.muted) }
            if task.type == "download" {
                Text("Dir: \(task.payload["local_dir"]?.stringValue ?? "~/.cache/huggingface/hub")")
                    .font(.ody(9)).foregroundStyle(p.muted.opacity(0.7)).lineLimit(1).truncationMode(.middle)
            }
            Spacer(minLength: 0)
        }
        .padding(.horizontal, 10).padding(.vertical, 4)
    }

    private var downloadPct: Int? {
        row.progress.firstMatch(of: /(\d+)%/).flatMap { Int($0.1) }
    }

    private func actionMenu(output: String, failed: Bool) -> some View {
        let live = RunningTaskRules.isLive(row.status)
        return Menu {
            Button("Restart", systemImage: "arrow.counterclockwise") { Task { await store.restart(row) } }
            if task.type == "serve", task.payload["repo_id"] != nil {
                // Reopens the serve form with this task's values; Launch replaces it (web _openServeEditForTask).
                Button("Edit & relaunch", systemImage: "slider.horizontal.3") {
                    CookbookHandoff.post(.edit(sessionId: task.sessionId))
                }
            }
            if task.type == "serve", !task.command.isEmpty {
                Button("Register endpoint", systemImage: "plus.circle") { Task { await store.registerEndpoint(task) } }
            }
            Divider()
            Button(task.platform == "windows" ? "Copy log cmd" : "Copy tmux", systemImage: "doc.on.doc") {
                store.copy(RunningTmux.attach(task), "Copied")
            }
            if failed {
                Button("Copy crash report", systemImage: "exclamationmark.triangle") {
                    store.copy(RunningTaskRules.crashReport(task, status: row.status, output: output,
                                                            diagnosis: row.live?.diagnosisMessage), "Copied crash report")
                }
            }
            Button("Copy last 50 lines", systemImage: "text.alignleft") {
                store.copy(output.split(separator: "\n", omittingEmptySubsequences: false).suffix(50).joined(separator: "\n"),
                           "Copied last 50 lines")
            }
            Divider()
            if live {
                Button("Force kill", systemImage: "bolt.slash") { Task { await store.forceKill(row) } }
            }
            Button(live && task.type == "serve" ? "Stop and remove" : (live ? "Stop" : "Remove"),
                   systemImage: "stop.circle", role: .destructive) { Task { await store.stop(row) } }
        } label: {
            Image(systemName: "ellipsis").font(.system(size: 12, weight: .semibold)).rotationEffect(.degrees(90))
                .frame(width: 18, height: 18)
        }
        .menuStyle(.button)
        .buttonStyle(.plain)
        .menuIndicator(.hidden)
        .fixedSize()
        .help("Actions")
        .accessibilityLabel("Actions for \(task.name)")
    }
}

private struct StatusBadge: View {
    let text: String
    let tone: RunningTaskRules.Tone
    @Environment(ThemeStore.self) private var theme

    var body: some View {
        let p = theme.palette
        let (fg, bg): (Color, Color) = switch tone {
        case .active: (p.accent, p.accent.opacity(0.18))
        case .downloading: (p.fg, p.tint(14))
        case .warn: (p.fg.opacity(0.85), p.tint(10))
        case .error: (p.accent, p.accent.opacity(0.12))
        case .done: (p.muted, p.tint(6))
        case .neutral: (p.muted, p.tint(6))
        }
        Text(text).font(.ody(9, .semibold)).lineLimit(1)
            .padding(.horizontal, 6).frame(height: 16)
            .foregroundStyle(fg)
            .background(bg, in: .rect(cornerRadius: 3))
            .overlay { if tone == .error { RoundedRectangle(cornerRadius: 3).stroke(p.accent) } }
    }
}

/// The web's three-bar "wave" running indicator.
private struct Wave: View {
    @Environment(ThemeStore.self) private var theme
    private static let frames = ["▁▂▃", "▂▃▄", "▃▄▅", "▄▅▆", "▅▆▅", "▆▅▄", "▅▄▃", "▄▃▂", "▃▂▁"]

    var body: some View {
        TimelineView(.periodic(from: .now, by: 0.12)) { ctx in
            let i = Int(ctx.date.timeIntervalSinceReferenceDate / 0.12) % Self.frames.count
            Text(Self.frames[i]).font(.ody(10)).foregroundStyle(theme.palette.accent)
        }
        .accessibilityLabel("Running")
    }
}

private struct SmallButton: View {
    let title: String
    let symbol: String
    let action: () -> Void
    @Environment(ThemeStore.self) private var theme
    @State private var hover = false

    var body: some View {
        let p = theme.palette
        Button(action: action) {
            Label(title, systemImage: symbol).font(.ody(10, .medium))
                .padding(.horizontal, 8).padding(.vertical, 3)
                .foregroundStyle(p.fg.opacity(hover ? 1 : 0.75))
                .background(p.tint(hover ? 10 : 5), in: .rect(cornerRadius: 6))
                .overlay(RoundedRectangle(cornerRadius: 6).stroke(p.border))
        }
        .buttonStyle(.plain)
        .onHover { hover = $0 }
    }
}

// MARK: - Terminal pane

/// Monospaced live log (web: .cookbook-output-pre). Follows the tail while
/// you're at the bottom; scrolling up pauses following until you return.
private struct TerminalOutput: View {
    let text: String
    let copy: () -> Void
    @Environment(ThemeStore.self) private var theme
    @State private var position = ScrollPosition(edge: .bottom)
    @State private var atBottom = true

    var body: some View {
        let p = theme.palette
        ScrollView {
            Text(text.isEmpty ? "Waiting for output…" : text)
                .font(.ody(11))
                .foregroundStyle(text.isEmpty ? p.muted : p.fg)
                .textSelection(.enabled)
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(.horizontal, 10).padding(.vertical, 8)
        }
        .scrollPosition($position)
        .defaultScrollAnchor(.bottom, for: .initialOffset)
        .onScrollGeometryChange(for: Bool.self) { g in
            g.contentOffset.y + g.containerSize.height >= g.contentSize.height - 40
        } action: { _, bottom in atBottom = bottom }
        .onChange(of: text) { if atBottom { position.scrollTo(edge: .bottom) } }
        .frame(height: 220)
        .background(p.codeBg, in: .rect(cornerRadius: 6))
        .overlay(RoundedRectangle(cornerRadius: 6).stroke(p.border))
        .overlay(alignment: .topTrailing) {
            OdyIconButton(symbol: "doc.on.doc", label: "Copy output", action: copy).padding(4)
        }
    }
}
