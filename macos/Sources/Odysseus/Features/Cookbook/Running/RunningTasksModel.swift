import AppKit
import Foundation
import Observation
import OdysseusKit

/// State and actions for the Cookbook "Active" tab (web: static/js/cookbookRunning.js).
/// Tasks come from the shared cookbook state; their live status, phase and output
/// tail from /api/cookbook/tasks/status; expanded cards also capture the tmux pane.
@MainActor @Observable
final class RunningTasksModel {
    struct Row: Identifiable {
        let task: RunningCookbookTask
        let live: RunningTaskStatus?
        let status: String
        var id: String { task.sessionId }
        var progress: String { live?.progress ?? task.progress }
    }

    struct Section: Identifiable {
        let key: String
        let name: String
        let host: String
        let sshPort: String
        let rows: [Row]
        var id: String { key.isEmpty ? "local" : key }
    }

    private(set) var load: LoadState<Void> = .loading
    private(set) var state = RunningCookbookState(tasks: [], servers: [])
    private(set) var live: [String: RunningTaskStatus] = [:]
    private(set) var captured: [String: String] = [:]
    private(set) var gpus: [String: [RunningGPU]] = [:]
    /// Per-task transient label while an action runs ("stopping…").
    private(set) var busy: [String: String] = [:]
    /// Sessions whose graceful stop didn't take; offer a force kill.
    private(set) var stuck: Set<String> = []
    var expanded: Set<String> = []
    var collapsedSections: Set<String> = []
    var notice: String?

    @ObservationIgnored private let client: OdysseusClient
    @ObservationIgnored private var tick = 0

    init(client: OdysseusClient) { self.client = client }

    // MARK: Derived

    var sections: [Section] {
        let rows = state.tasks.map { t in
            Row(task: t, live: live[t.sessionId], status: RunningTaskRules.status(t, live: live[t.sessionId]))
        }
        let groups = Dictionary(grouping: rows) { $0.task.remoteServerKey.isEmpty ? $0.task.remoteHost : $0.task.remoteServerKey }
        return groups.map { key, rows in
            let t = rows[0].task
            let server = state.servers.first { !t.remoteHost.isEmpty && $0.host == t.remoteHost }
            let name = key.isEmpty || key == "local" ? "Local"
                : (!t.remoteServerName.isEmpty ? t.remoteServerName : (server?.name ?? t.remoteHost))
            let ordered = rows.filter { $0.task.type == "serve" } + rows.filter { $0.task.type != "serve" }
            return Section(key: key, name: name, host: t.remoteHost, sshPort: t.sshPort.isEmpty ? (server?.port ?? "") : t.sshPort,
                           rows: ordered)
        }
        .sorted { a, b in
            if a.key.isEmpty || a.key == "local" { return true }
            if b.key.isEmpty || b.key == "local" { return false }
            return a.name.localizedCompare(b.name) == .orderedAscending
        }
    }

    var activeCount: Int {
        state.tasks.filter { t in
            let s = RunningTaskRules.status(t, live: live[t.sessionId])
            return s == "running" || s == "queued" || RunningTaskRules.downloadLooksActive(t, output: output(for: t))
        }.count
    }

    /// Best output we have: the live pane capture, else the status tail, else what was persisted.
    func output(for t: RunningCookbookTask) -> String {
        let text = captured[t.sessionId] ?? live[t.sessionId]?.outputTail.flatMap { $0.isEmpty ? nil : $0 } ?? t.output
        // capture-pane pads the visible pane with blank lines.
        return RunningTaskRules.stripANSI(text).replacing(/\s+$/, with: "")
    }

    // MARK: Polling

    /// Polls until the view goes away: state + status every ~3s, panes of expanded
    /// cards each tick, GPU memory every ~12s.
    func run() async {
        // TEMPHACK-BEGIN
        await refresh()
        let env = ProcessInfo.processInfo.environment
        if env["CBRUN_EXPAND"] != nil { expanded = Set(state.tasks.map(\.sessionId)) }
        for item in (env["CBRUN_DO"] ?? "").split(separator: ",") {
            let parts = item.split(separator: ":").map(String.init)
            guard parts.count == 2, let row = sections.flatMap(\.rows).first(where: { $0.id == parts[1] }) else { continue }
            switch parts[0] {
            case "restart": await restart(row)
            case "stop": await stop(row)
            case "kill": await forceKill(row)
            case "clear": await clear(row.task)
            case "crash": copy(RunningTaskRules.crashReport(row.task, status: row.status, output: output(for: row.task), diagnosis: row.live?.diagnosisMessage), "Copied crash report")
            default: break
            }
        }
        // TEMPHACK-END
        while !Task.isCancelled {
            await refresh()
            try? await Task.sleep(for: .seconds(3))
        }
    }

    func refresh() async {
        do {
            async let st = client.runningCookbookState()
            async let statuses = client.runningTaskStatuses()
            state = try await st
            live = Dictionary((try? await statuses)?.map { ($0.sessionId, $0) } ?? [], uniquingKeysWith: { $1 })
            load = .loaded(())
        } catch {
            if case .loading = load { load = .failed(AppModel.describe(error)) }
            return
        }
        await captureExpanded()
        if tick % 4 == 0 { await refreshGPUs() }
        tick += 1
    }

    func retry() {
        load = .loading
        Task { await refresh() }
    }

    private func captureExpanded() async {
        for t in state.tasks where expanded.contains(t.sessionId) && t.isShellSafe {
            guard let r = try? await client.runningShell(RunningTmux.capture(t), timeout: 15) else { continue }
            if r.exitCode == 0, let out = r.stdout, !out.isEmpty { captured[t.sessionId] = out }
        }
    }

    private func refreshGPUs() async {
        for s in sections {
            if let list = try? await client.runningGPUs(host: s.host, sshPort: s.sshPort) { gpus[s.id] = list }
        }
    }

    func toggle(_ t: RunningCookbookTask) {
        if expanded.remove(t.sessionId) == nil {
            expanded.insert(t.sessionId)
            Task { await captureExpanded() }
        }
    }

    // MARK: Actions

    private func say(_ text: String) {
        notice = text
        Task {
            try? await Task.sleep(for: .seconds(5))
            if notice == text { notice = nil }
        }
    }

    private func shell(_ cmd: String) async -> RunningShellResult? {
        try? await client.runningShell(cmd)
    }

    /// Stop (web: ⋮ → Stop and remove / Remove): unload Ollama, Ctrl-C + kill the
    /// session, verify it's gone, drop the serve's endpoint, remove the row.
    func stop(_ row: Row) async {
        let t = row.task
        guard t.isShellSafe else { say("Refusing to run tmux for an unsafe session id or host."); return }
        busy[t.sessionId] = "stopping…"
        defer { busy[t.sessionId] = nil }
        let out = output(for: t)
        if let unload = RunningTmux.ollamaUnload(t, output: out) { _ = await shell(unload) }
        guard await shell(RunningTmux.gracefulKill(t)) != nil else {
            say("Stop failed — could not reach the server.")
            return
        }
        if RunningTaskRules.isLive(row.status), (await shell(RunningTmux.hasSession(t)))?.exitCode == 0 {
            stuck.insert(t.sessionId)
            say("\(t.name) is still running. Use Force kill, or check `tmux ls` on the server.")
            return
        }
        await finishRemoval(t, output: out)
    }

    /// SIGKILL the pane's process tree (vLLM can ignore Ctrl-C during init).
    func forceKill(_ row: Row) async {
        let t = row.task
        guard t.isShellSafe else { return }
        busy[t.sessionId] = "killing…"
        defer { busy[t.sessionId] = nil }
        _ = await shell(RunningTmux.forceKill(t))
        if (await shell(RunningTmux.hasSession(t)))?.exitCode == 0 {
            say("Force kill failed — \(t.sessionId) is still alive.")
            return
        }
        await finishRemoval(t, output: output(for: t))
    }

    private func finishRemoval(_ t: RunningCookbookTask, output: String) async {
        stuck.remove(t.sessionId)
        if t.type == "serve", !t.payload.isEmpty {
            try? await client.runningRemoveEndpoint(baseURL: RunningTmux.endpointURL(t, output: output))
        }
        await remove([t.sessionId])
    }

    private func remove(_ ids: Set<String>) async {
        do {
            try await client.runningUpdateTasks(remove: ids)
            state.tasks.removeAll { ids.contains($0.sessionId) }
            ids.forEach { expanded.remove($0); captured[$0] = nil }
        } catch { say("Could not update tasks: \(AppModel.describe(error))") }
    }

    /// Clear a finished row (kills any leftover session first, like the web's check pill).
    func clear(_ t: RunningCookbookTask) async {
        if t.isShellSafe { _ = await shell(RunningTmux.killSession(t)) }
        await remove([t.sessionId])
    }

    func clearFinished(_ section: Section) async {
        let done = section.rows.filter { RunningTaskRules.canClear($0.task, status: $0.status, output: output(for: $0.task)) }
        guard !done.isEmpty else {
            let running = section.rows.filter { $0.status == "running" }.count
            say(running > 0 ? "No finished tasks on \(section.name) — \(running) still running. Stop them first to clear."
                            : "No finished tasks on \(section.name).")
            return
        }
        await remove(Set(done.map(\.id)))
    }

    func stopAll(_ section: Section) async {
        let running = section.rows.filter { RunningTaskRules.isLive($0.status) }
        guard !running.isEmpty else { say("Nothing running on \(section.name)"); return }
        for row in running { await stop(row) }
        say("Stopped \(running.count) task\(running.count == 1 ? "" : "s") on \(section.name)")
    }

    /// Restart (web: _retryTask): kill, then relaunch the same serve command or
    /// resume the download with the plain (non-hf_transfer) downloader.
    func restart(_ row: Row) async {
        let t = row.task
        guard t.isShellSafe else { return }
        busy[t.sessionId] = "restarting…"
        defer { busy[t.sessionId] = nil }
        do {
            if t.type != "serve" {
                say("Retrying download — HuggingFace reuses cached partial files, so progress may briefly look reset.")
            }
            let sid = try await Self.relaunch(t, client: client)
            expanded.remove(t.sessionId)
            expanded.insert(sid)
            await refresh()
        } catch {
            say("Restart failed: \(AppModel.describe(error))")
        }
    }

    struct RelaunchError: LocalizedError { let errorDescription: String? }

    /// Kills the task's tmux session and starts it again in place of the old card, with
    /// `command` replacing a serve's launch command (web `_retryTask` / `_serveAutoRetry*`).
    /// Returns the new session id.
    static func relaunch(_ t: RunningCookbookTask, command: String? = nil, client: OdysseusClient) async throws -> String {
        guard t.isShellSafe else { throw RelaunchError(errorDescription: "Unsafe task values; not relaunching.") }
        _ = try? await client.runningShell(RunningTmux.gracefulKill(t))
        let sid: String
        var payload = t.payload
        if t.type == "serve" {
            let cmd = command ?? t.command
            guard !cmd.isEmpty else { throw RelaunchError(errorDescription: "No launch command saved for \(t.name).") }
            payload["_cmd"] = .string(cmd)
            var body: [String: JSONValue] = ["repo_id": .string(t.repoID), "cmd": .string(cmd)]
            if !t.remoteHost.isEmpty { body["remote_host"] = .string(t.remoteHost) }
            if !t.sshPort.isEmpty { body["ssh_port"] = .string(t.sshPort) }
            if let env = RunningTmux.envPrefix(t) { body["env_prefix"] = .string(env) }
            if let gpus = t.payload["_gpus"]?.stringValue, !gpus.isEmpty { body["gpus"] = .string(gpus) }
            if !t.platform.isEmpty { body["platform"] = .string(t.platform) }
            sid = try await client.runningServe(body)
        } else {
            payload["disable_hf_transfer"] = .bool(true)
            guard payload["repo_id"] != nil else { throw RelaunchError(errorDescription: "No download info on \(t.name).") }
            sid = try await client.runningDownload(payload)
        }
        var fresh: [String: JSONValue] = [
            "id": .string(sid), "sessionId": .string(sid), "name": .string(t.name), "type": .string(t.type),
            "status": .string("running"), "progress": .string(""), "output": .string(""),
            "ts": .number((Date().timeIntervalSince1970 * 1000).rounded()), "payload": .object(payload),
        ]
        if !t.remoteHost.isEmpty { fresh["remoteHost"] = .string(t.remoteHost) }
        if !t.remoteServerKey.isEmpty { fresh["remoteServerKey"] = .string(t.remoteServerKey) }
        if !t.remoteServerName.isEmpty { fresh["remoteServerName"] = .string(t.remoteServerName) }
        if !t.sshPort.isEmpty { fresh["sshPort"] = .string(t.sshPort) }
        if !t.platform.isEmpty { fresh["platform"] = .string(t.platform) }
        try await client.runningUpdateTasks(remove: [t.sessionId], add: [.object(fresh)])
        return sid
    }

    func registerEndpoint(_ t: RunningCookbookTask) async {
        let url = RunningTmux.endpointURL(t, output: output(for: t))
        do {
            let added = try await client.runningRegisterEndpoint(baseURL: url, name: t.name, local: t.remoteHost.isEmpty)
            say(added ? "Endpoint registered: \(url)" : "Already registered: \(url)")
        } catch { say("Register failed: \(AppModel.describe(error))") }
    }

    // MARK: Copy

    func copy(_ text: String, _ confirmation: String) {
        guard !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { say("No log content available yet"); return }
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(text, forType: .string)
        say(confirmation)
    }
}
