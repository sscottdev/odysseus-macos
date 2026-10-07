import AppKit
import OdysseusKit
import SwiftUI

/// Serve failure diagnosis (web: static/js/cookbook-diagnosis.js). Failing Cookbook
/// tasks are matched against the web's error patterns (falling back to the backend's
/// own diagnosis), each with its suggestion and fix buttons; any log can also be pasted
/// in and checked.
struct CookbookDiagnosisView: View {
    let model: AppModel
    @Environment(ThemeStore.self) private var theme
    @State private var tasks: LoadState<[DiagTask]> = .loading
    @State private var servers: [DiagServer] = []
    @State private var dismissed: Set<String> = []
    @State private var pasted = ""
    @State private var pastedCmd = ""
    @State private var checked: (text: String, cmd: String)?
    @State private var dependency: DependencyFocus?

    struct DependencyFocus: Identifiable { let id: String }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 12) {
                HStack {
                    SectionHeader("Serve diagnosis")
                    Spacer()
                    OdyIconButton(symbol: "arrow.clockwise", label: "Refresh") { Task { await load() } }
                }
                Loadable(state: tasks, retry: { Task { await load() } }) { tasks in
                    let failing = diagnosed(tasks)
                    if failing.isEmpty {
                        OdyPanel {
                            Text("No failing serves. When a Cookbook serve or install fails, its diagnosis and fixes appear here.")
                                .font(.ody(11)).foregroundStyle(theme.palette.muted)
                        }
                    } else {
                        ForEach(failing, id: \.task.id) { item in
                            DiagnosisCard(client: model.client, task: item.task, diagnosis: item.diagnosis,
                                          output: item.task.outputTail ?? "", cmd: item.task.cmd ?? "",
                                          server: server(for: item.task),
                                          openDependency: { dependency = DependencyFocus(id: $0) },
                                          relaunch: item.task.type == "serve" ? { await relaunch(item.task, $0) } : nil,
                                          dismiss: { dismissed.insert(key(item.task, item.diagnosis)) })
                        }
                    }
                }
                .frame(minHeight: 60)

                SectionHeader("Check a log").padding(.top, 8)
                OdyPanel {
                    OdyTextArea("Paste serve or install output…", text: $pasted, minHeight: 90)
                    OdyField("Launch command (optional, for adjusted retries)", text: $pastedCmd)
                    HStack {
                        Spacer()
                        OdyButton("Diagnose", prominent: true) { checked = (pasted, pastedCmd) }
                            .disabled(pasted.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                    }
                    if let checked {
                        if let d = CookbookDiagnoser.diagnose(checked.text, cmd: checked.cmd) {
                            DiagnosisCard(client: model.client, task: nil, diagnosis: d, output: checked.text, cmd: checked.cmd,
                                          server: nil, openDependency: { dependency = DependencyFocus(id: $0) },
                                          dismiss: { self.checked = nil })
                        } else {
                            Text("No known problem matched. Read the output for the failing step, or copy it for help.")
                                .font(.ody(11)).foregroundStyle(theme.palette.muted)
                        }
                    }
                }
            }
            .padding(20)
        }
        .task {
            servers = (try? await model.client.diagnosisServers()) ?? []
            while !Task.isCancelled {
                await load()
                try? await Task.sleep(for: .seconds(5))
            }
        }
        .sheet(item: $dependency) { focus in
            VStack(spacing: 0) {
                HStack {
                    Text("Dependencies").font(.odySans(14, .semibold)).foregroundStyle(theme.palette.accent)
                    Spacer()
                    OdyIconButton(symbol: "xmark", label: "Close") { dependency = nil }
                }
                .padding(.horizontal, 16).frame(height: 44)
                CookbookDepsView(model: model, focus: focus.id)
            }
            .frame(minWidth: 760, minHeight: 560)
            .background(theme.palette.bg)
        }
    }

    private func load() async {
        do { tasks = .loaded(try await model.client.diagnosisTasks()) }
        catch { if case .loaded = tasks {} else { tasks = .failed(AppModel.describe(error)) } }
    }

    /// "Retry with …": kill the failed serve and relaunch it with the adjusted command,
    /// replacing its card (web `_serveAutoRetry*`, cookbookRunning.js:1622-1729).
    private func relaunch(_ task: DiagTask, _ cmd: String) async -> String {
        do {
            guard let t = try await model.client.runningCookbookState().tasks.first(where: { $0.sessionId == task.sessionId }) else {
                return "That task is no longer in the Cookbook; copy the command and launch it from Serve."
            }
            _ = try await RunningTasksModel.relaunch(t, command: cmd, client: model.client)
            await load()
            return "Relaunched \(t.name) with the adjusted command."
        } catch {
            return "Relaunch failed: \(AppModel.describe(error))"
        }
    }

    private func key(_ task: DiagTask, _ d: CookbookDiagnosis) -> String { task.sessionId + "|" + d.message }

    /// Failed tasks with a diagnosis. Healthy serve logs are only pattern-matched once
    /// the task has failed, so normal startup chatter never raises a false alarm.
    private func diagnosed(_ tasks: [DiagTask]) -> [(task: DiagTask, diagnosis: CookbookDiagnosis)] {
        tasks.compactMap { task in
            let failed = ["error", "stopped"].contains(task.status ?? "")
            let local = (failed && task.type == "serve")
                ? CookbookDiagnoser.diagnose(task.outputTail ?? "", cmd: task.cmd ?? "") : nil
            guard let d = local ?? task.diagnosis.map(CookbookDiagnoser.from) else { return nil }
            return dismissed.contains(key(task, d)) ? nil : (task, d)
        }
    }

    private func server(for task: DiagTask) -> DiagServer? {
        guard task.isRemote, let host = task.remote else { return nil }
        return servers.first { $0.host == host } ?? DiagServer(host: host)
    }
}

/// One diagnosis (web: .cookbook-diagnosis): message, suggestion, copy/dismiss, fixes.
struct DiagnosisCard: View {
    let client: OdysseusClient
    let task: DiagTask?
    let diagnosis: CookbookDiagnosis
    let output: String
    let cmd: String
    let server: DiagServer?
    let openDependency: (String) -> Void
    /// Relaunches the task with a new command; returns a status line. Nil when not a serve task.
    var relaunch: ((String) async -> String)? = nil
    let dismiss: () -> Void

    @Environment(ThemeStore.self) private var theme
    @State private var adjusted: (label: String, cmd: String)?
    @State private var relaunchNote: String?
    @State private var relaunching = false
    @State private var run: DiagCommandRun?
    @State private var copied = false
    @State private var showOutput = false

    var body: some View {
        let p = theme.palette
        VStack(alignment: .leading, spacing: 8) {
            if let task {
                HStack(spacing: 6) {
                    Text(task.model ?? task.sessionId).font(.ody(12, .semibold)).lineLimit(1)
                    DiagTag(text: task.status ?? "unknown", style: .accent)
                    if let type = task.type { DiagTag(text: type) }
                    Text(task.isRemote ? task.remote ?? "" : "local").font(.ody(10)).foregroundStyle(p.muted)
                    Spacer()
                }
            }
            HStack(alignment: .top, spacing: 8) {
                VStack(alignment: .leading, spacing: 2) {
                    Text(diagnosis.message).font(.ody(11, .semibold))
                    Text(diagnosis.suggestion).font(.ody(11)).opacity(0.75)
                }
                .textSelection(.enabled)
                .frame(maxWidth: .infinity, alignment: .leading)
                OdyIconButton(symbol: copied ? "checkmark" : "doc.on.doc", label: "Copy diagnosis details") {
                    DiagPasteboard.copy(CookbookDiagnoser.bundle(task: task, diagnosis: diagnosis, output: output))
                    copied = true
                    Task { try? await Task.sleep(for: .seconds(1.2)); copied = false }
                }
                OdyIconButton(symbol: "xmark", label: "Dismiss diagnosis", action: dismiss)
            }
            if !diagnosis.actions.isEmpty {
                DiagFlowLayout {
                    ForEach(Array(diagnosis.actions.enumerated()), id: \.offset) { _, action in
                        DiagButton(title: action.label, symbol: Self.symbol(action.label),
                                   busy: (run?.running == true && run?.title == action.label)
                                       || (relaunching && adjusted?.label == action.label)) { perform(action) }
                            .disabled(relaunching)
                    }
                }
            }
            if let adjusted {
                VStack(alignment: .leading, spacing: 4) {
                    Text("Adjusted command — \(adjusted.label)").font(.ody(10, .semibold)).foregroundStyle(p.muted)
                    DiagOutputBox(text: adjusted.cmd, maxHeight: 90, copyable: true)
                    Text(relaunchNote ?? (relaunch == nil ? "Relaunch it from Serve, or paste it into the serve form." : "Relaunching…"))
                        .font(.ody(10)).foregroundStyle(p.muted)
                }
            }
            if let run { DiagRunView(run: run) }
            if task != nil, !output.isEmpty {
                Button { withAnimation(Motion.fast) { showOutput.toggle() } } label: {
                    HStack(spacing: 4) {
                        Image(systemName: "chevron.right").font(.system(size: 8, weight: .bold))
                            .rotationEffect(.degrees(showOutput ? 90 : 0))
                        Text("Captured output").font(.ody(10, .semibold))
                    }
                    .foregroundStyle(p.muted)
                }
                .buttonStyle(.plain)
                if showOutput { DiagOutputBox(text: output, maxHeight: 220) }
            }
        }
        .padding(.horizontal, 12).padding(.vertical, 10)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(p.accent.opacity(0.08), in: .rect(cornerRadius: 6))
        .overlay(RoundedRectangle(cornerRadius: 6).stroke(p.accent.opacity(0.3)))
    }

    private func perform(_ action: DiagnosisAction) {
        switch action.fix {
        case let .copy(text): DiagPasteboard.copy(text)
        case let .open(url): NSWorkspace.shared.open(url)
        case let .dependency(name): openDependency(name)
        case let .adjust(edit):
            let next = edit.apply(to: cmd)
            adjusted = (action.label, next)
            relaunchNote = nil
            if let relaunch {
                relaunching = true
                Task { relaunchNote = await relaunch(next); relaunching = false }
            }
        case let .run(command):
            let r = DiagCommandRun(title: action.label)
            run = r
            Task { await r.stream(client, server?.ssh(command) ?? command) }
        }
    }

    /// cookbook-diagnosis.js `_diagFixIcon`, as SF Symbols.
    static func symbol(_ label: String) -> String {
        let l = label.lowercased()
        if l.hasPrefix("retry") || l.contains("relaunch") || l.contains("restart") { return "arrow.clockwise" }
        if l.hasPrefix("copy") { return "doc.on.doc" }
        if l.hasPrefix("edit") { return "pencil" }
        if l.hasPrefix("open") || l.contains("dependencies") || l.hasPrefix("request") { return "arrow.up.right.square" }
        if l.hasPrefix("install") || l.contains("upgrade") || l.hasPrefix("update") || l.hasPrefix("repair")
            || l.hasPrefix("reinstall") { return "arrow.down.to.line" }
        if l.hasPrefix("kill") || l.hasPrefix("stop") || l.hasPrefix("clear") { return "stop.fill" }
        if l.hasPrefix("switch") || l.contains("use ") { return "arrow.left.arrow.right" }
        return "lightbulb"
    }
}
