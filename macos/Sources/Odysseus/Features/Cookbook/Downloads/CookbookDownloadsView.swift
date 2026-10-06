import AppKit
import OdysseusKit
import SwiftUI

/// Cookbook → Downloads: the web's "Direct Download" card (static/js/cookbook.js), the
/// download task cards with live progress / stop / retry (cookbookRunning.js), and the
/// cached-model list with delete and disk usage (cookbookServe.js).
struct CookbookDownloadsView: View {
    let model: AppModel
    @Binding var handoff: CookbookHandoff.Envelope?
    @Environment(ThemeStore.self) private var theme
    @State private var dl = DownloadsModel()

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 14) {
                DirectDownloadPanel(dl: dl)
                if !dl.tasks.isEmpty { TasksPanel(dl: dl) }
                CachedPanel(dl: dl)
            }
            .padding(20)
        }
        .background(theme.palette.bg)
        .task(id: handoff?.id) {
            guard let env = handoff, !env.request.opensServe else { return }
            dl.client = model.client
            handoff = nil  // changes this task's id, so the work runs detached from it
            Task { await dl.handle(env.request) }
        }
        .task {
            dl.client = model.client
            await dl.loadCached()
            while !Task.isCancelled {
                await dl.poll()
                try? await Task.sleep(for: .seconds(3))
            }
        }
    }
}

// MARK: - Model

/// A download task from cookbook state joined with its live tmux status.
struct DownloadTask: Identifiable {
    var sessionId: String
    var name: String
    var host: String
    var port: String
    var platform: String
    var payload: [String: JSONValue]
    var savedStatus: String
    var live: CookbookDownloads.TaskStatus?

    var id: String { sessionId }
    /// running · completed · error · stopped (web normalises "done" to completed).
    var status: String {
        let s = live?.status ?? savedStatus
        return switch s {
        case "done", "completed", "ready": "completed"
        case "error", "crashed", "failed": "error"
        case "stopped", "killed", "ended": "stopped"
        case "queued": "queued"
        default: "running"
        }
    }
}

@MainActor @Observable
final class DownloadsModel {
    @ObservationIgnored var client: OdysseusClient?

    var servers: [CookbookDownloads.Server] = [.local]
    var serverHost = ""  // "" = Local
    var server: CookbookDownloads.Server { servers.first { $0.host == serverHost } ?? servers[0] }

    var input = ""
    var quants: [CookbookDownloads.QuantOption] = []
    var quantsRepo = ""
    var pickedInclude = ""
    var scanning = false
    var scanNote = ""
    var starting = false
    var message: String?

    var tasks: [DownloadTask] = []
    var busy: Set<String> = []  // session ids / cached ids with an action in flight

    var cached: LoadState<CookbookDownloads.CachedReply> = .loading
    var cachedHost = ""

    // MARK: GGUF quant picker

    /// Debounced from the view (web: 350ms scan on input).
    func scanQuants() async {
        guard let client, let repo = CookbookDownloads.scannableRepo(input) else {
            quants = []; quantsRepo = ""; scanNote = ""; return
        }
        guard repo != quantsRepo else { return }
        scanning = true
        defer { scanning = false }
        do {
            let opts = CookbookDownloads.quantOptions(files: try await client.downloadsGGUFFiles(repo: repo))
            guard CookbookDownloads.scannableRepo(input) == repo else { return }
            quants = opts
            quantsRepo = repo
            pickedInclude = opts.first?.include ?? ""
            scanNote = opts.isEmpty && repo.localizedCaseInsensitiveContains("gguf") ? "No GGUF quants found" : ""
        } catch {
            quants = []; quantsRepo = repo
            scanNote = "GGUF scan failed: \(AppModel.describe(error))"
        }
    }

    // MARK: Start / cancel / retry / remove

    func start() async {
        guard client != nil else { return }
        message = nil
        switch CookbookDownloads.parse(input, picked: pickedInclude, pickedRepo: quantsRepo) {
        case .empty: return
        case .invalid:
            message = #"Enter a full HuggingFace repo ID like "org/model-name", or an Ollama name like "qwen2.5:14b"."#
        case .needsQuant:
            await scanQuants()
            message = quants.isEmpty
                ? "Pick a GGUF quant first. Odysseus will not download the whole GGUF repo without an include pattern."
                : "Pick the GGUF quant, then press Download again."
        case let .ready(target):
            if await submit(target: target, payload: CookbookDownloads.payload(target, server: server), server: server) {
                input = ""; quants = []; quantsRepo = ""; scanNote = ""
            }
        }
    }

    /// Hand-offs from Browse (fit-list Download, trending cards, Ollama rows).
    func handle(_ request: CookbookHandoff.Request) async {
        switch request {
        case let .fill(repo):
            input = repo
        case let .download(repo, include, backend, requiredGB, serverKey, _):
            if servers.count <= 1 { await poll() }
            guard let s = servers.first(where: { $0.key == serverKey }) else {
                message = "That server isn't configured for downloads any more."
                return
            }
            serverHost = s.host
            let target = CookbookDownloads.Target(repo: repo, include: include, isOllama: backend == "ollama")
            var payload = CookbookDownloads.payload(target, server: s)
            payload["backend"] = .string(backend)
            // hf_transfer most often dies near the end of big files (web: required_gb >= 10 or llama.cpp).
            payload["disable_hf_transfer"] = .bool(requiredGB >= 10 || backend == "llamacpp")
            if !s.host.isEmpty { payload["remote_server_key"] = .string(serverKey) }
            _ = await submit(target: target, payload: payload, server: s)
        default:
            break
        }
    }

    /// Starts a download, or queues it behind the one already running on that server
    /// (web `_runModelDownload`: one active download per host). True when accepted.
    private func submit(target: CookbookDownloads.Target, payload: [String: JSONValue], server s: CookbookDownloads.Server) async -> Bool {
        guard let client else { return false }
        let name = CookbookDownloads.displayName(target)
        let active = tasks.filter { ($0.status == "running" || $0.status == "queued") && $0.host == s.host }
        if let dup = active.first(where: { $0.payload["repo_id"]?.stringValue == target.repo }) {
            message = "\(dup.name) is already \(dup.status == "queued" ? "queued" : "downloading")."
            return false
        }
        starting = true
        defer { starting = false }
        do {
            if !active.isEmpty {
                let qid = "queue-" + String(Int(Date().timeIntervalSince1970 * 1000), radix: 36)
                let task = Self.stateTask(sid: qid, name: name, payload: payload, server: s).setting("status", .string("queued"))
                try await client.downloadsUpdateTasks { tasks, _ in tasks.append(task) }
                message = "Queued \(name) — waiting for the current download."
            } else {
                let sid = try await client.downloadsStart(payload)
                let task = Self.stateTask(sid: sid, name: name, payload: payload, server: s)
                try await client.downloadsUpdateTasks { tasks, _ in tasks.append(task) }
                message = "Downloading \(name)…"
            }
            await poll()
            return true
        } catch {
            message = AppModel.describe(error)
            return false
        }
    }

    /// Starts the oldest queued download on each server that has nothing running.
    private func advanceQueue() async {
        for host in Set(tasks.map(\.host)) {
            let onHost = tasks.filter { $0.host == host }
            guard !onHost.contains(where: { $0.status == "running" }),
                  let next = onHost.filter({ $0.status == "queued" }).min(by: { $0.sessionId < $1.sessionId }) else { continue }
            await startQueued(next)
        }
    }

    /// Starts a queued download now (web "Start now" / `_startQueuedDownload`).
    func startQueued(_ t: DownloadTask) async {
        guard let client else { return }
        busy.insert(t.id)
        defer { busy.remove(t.id) }
        do {
            let sid = try await client.downloadsStart(t.payload)
            let old = t.sessionId
            try await client.downloadsUpdateTasks { tasks, _ in
                for i in tasks.indices where tasks[i].objectValue?["sessionId"]?.stringValue == old {
                    tasks[i] = tasks[i].setting("id", .string(sid)).setting("sessionId", .string(sid))
                        .setting("status", .string("running"))
                }
            }
            await poll()
        } catch {
            message = "Couldn't start queued \(t.name): \(AppModel.describe(error))"
            try? await setSaved(t.sessionId, ["status": .string("error")])
        }
    }

    func cancel(_ t: DownloadTask) async {
        guard let client, let cmd = CookbookDownloads.cancelCommand(
            sessionId: t.sessionId, host: t.host, port: t.port, platform: t.platform) else { return }
        busy.insert(t.id)
        defer { busy.remove(t.id) }
        do {
            try await client.downloadsShell(cmd)
            let tail = t.live?.outputTail ?? ""
            try await setSaved(t.sessionId, ["status": .string("stopped"), "output": .string(tail)])
            await poll()
        } catch { message = AppModel.describe(error) }
    }

    /// Relaunch with the same payload; HuggingFace resumes from the cached `.incomplete` blobs.
    func retry(_ t: DownloadTask) async {
        guard let client else { return }
        busy.insert(t.id)
        defer { busy.remove(t.id) }
        var payload = t.payload
        payload["disable_hf_transfer"] = .bool(true)
        do {
            let sid = try await client.downloadsStart(payload)
            let old = t.sessionId, sent = payload
            let ts = Date().timeIntervalSince1970 * 1000
            try await client.downloadsUpdateTasks { tasks, _ in
                for i in tasks.indices where tasks[i].objectValue?["sessionId"]?.stringValue == old {
                    guard var o = tasks[i].objectValue else { continue }
                    o["id"] = .string(sid); o["sessionId"] = .string(sid)
                    o["status"] = .string("running"); o["output"] = .string(""); o["ts"] = .number(ts)
                    o["payload"] = .object(sent)
                    tasks[i] = .object(o)
                }
            }
            message = "Resuming \(t.name)…"
            await poll()
        } catch { message = AppModel.describe(error) }
    }

    func remove(_ t: DownloadTask) async {
        guard let client else { return }
        let sid = t.sessionId
        let ts = Date().timeIntervalSince1970 * 1000
        do {
            try await client.downloadsUpdateTasks { tasks, removed in
                tasks.removeAll { $0.objectValue?["sessionId"]?.stringValue == sid }
                removed[sid] = .number(ts)
            }
            tasks.removeAll { $0.sessionId == sid }
        } catch { message = AppModel.describe(error) }
    }

    // MARK: Polling

    func poll() async {
        guard let client, let state = try? await client.downloadsState() else { return }
        servers = CookbookDownloads.servers(fromState: state)
        if !servers.contains(where: { $0.host == serverHost }) { serverHost = "" }
        let live = (try? await client.downloadsTaskStatus()) ?? []
        let byID = Dictionary(live.map { ($0.sessionId, $0) }, uniquingKeysWith: { a, _ in a })
        let previous = Dictionary(tasks.map { ($0.sessionId, $0.status) }, uniquingKeysWith: { a, _ in a })
        tasks = (state["tasks"]?.arrayValue ?? []).compactMap { raw -> DownloadTask? in
            guard let o = raw.objectValue, o["type"]?.stringValue == "download",
                  let sid = o["sessionId"]?.stringValue,
                  let payload = o["payload"]?.objectValue, payload["repo_id"]?.stringValue != nil else { return nil }
            return DownloadTask(
                sessionId: sid, name: o["name"]?.stringValue ?? payload["repo_id"]?.stringValue ?? sid,
                host: o["remoteHost"]?.stringValue ?? "", port: o["sshPort"]?.stringValue ?? "",
                platform: o["platform"]?.stringValue ?? "", payload: payload,
                savedStatus: o["status"]?.stringValue ?? "running", live: byID[sid])
        }
        .sorted { $0.sessionId < $1.sessionId }

        // Persist finished states so the server stops probing their sessions (web: _updateTask).
        for t in tasks where t.live != nil && ["completed", "error", "stopped"].contains(t.status)
            && !["done", "error", "stopped", "crashed"].contains(t.savedStatus) {
            let saved = t.status == "completed" ? "done" : t.status
            try? await setSaved(t.sessionId, ["status": .string(saved), "output": .string(t.live?.outputTail ?? "")])
        }
        if tasks.contains(where: { $0.status == "completed" && previous[$0.sessionId] == "running" }) {
            await loadCached()
        }
        if tasks.contains(where: { $0.status == "queued" }) { await advanceQueue() }
    }

    private func setSaved(_ sid: String, _ fields: [String: JSONValue]) async throws {
        try await client?.downloadsUpdateTasks { tasks, _ in
            for i in tasks.indices where tasks[i].objectValue?["sessionId"]?.stringValue == sid {
                guard var o = tasks[i].objectValue else { continue }
                o.merge(fields) { _, new in new }
                tasks[i] = .object(o)
            }
        }
    }

    static func stateTask(sid: String, name: String, payload: [String: JSONValue],
                          server: CookbookDownloads.Server) -> JSONValue {
        .object([
            "id": .string(sid), "sessionId": .string(sid), "name": .string(name), "type": .string("download"),
            "status": .string("running"), "output": .string(""), "ts": .number(Date().timeIntervalSince1970 * 1000),
            "payload": .object(payload), "remoteHost": .string(server.host), "remoteServerKey": .string(""),
            "remoteServerName": .string(server.name), "sshPort": .string(server.port), "platform": .string(server.platform),
        ])
    }

    // MARK: Cached models

    func loadCached() async {
        guard let client else { return }
        let s = server
        if cachedHost != s.host { cached = .loading }
        cachedHost = s.host
        do {
            let reply = try await client.downloadsCachedModels(server: s)
            guard s.host == server.host else { return }
            // The scan reports ssh/python failures as `error` with an empty list.
            if reply.models.isEmpty, let err = reply.error, !err.isEmpty { cached = .failed(err); return }
            cached = .loaded(reply)
        } catch {
            cached = .failed(AppModel.describe(error))
        }
    }

    func delete(_ m: CookbookDownloads.CachedModel) async {
        let s = server
        guard let client, let cmd = CookbookDownloads.deleteCommand(m, host: s.host, port: s.port, platform: s.platform)
        else { message = "Deleting on Windows servers isn't supported here yet."; return }
        busy.insert(m.id)
        defer { busy.remove(m.id) }
        do {
            let code = try await client.downloadsShell(cmd, timeout: 600)
            if code != 0 { message = "Delete of \(m.repoId) exited with code \(code)." }
            if case var .loaded(reply) = cached, code == 0 {
                reply.models.removeAll { $0.id == m.id }
                withAnimation(Motion.fast) { cached = .loaded(reply) }
            }
        } catch { message = AppModel.describe(error) }
    }
}

// MARK: - Direct download

private struct DirectDownloadPanel: View {
    @Bindable var dl: DownloadsModel
    @Environment(ThemeStore.self) private var theme

    var body: some View {
        let p = theme.palette
        OdyPanel {
            SectionHeader("Direct download")
            Text("Download from HuggingFace by pasting a repo ID or link, or pull an Ollama model by name.")
                .font(.ody(11)).foregroundStyle(p.muted)
            HStack(spacing: 6) {
                if dl.servers.count > 1 { ServerPicker(dl: dl) }
                OdyField("org/model-name, qwen2.5:14b, or HF URL", text: $dl.input)
                    .onSubmit { Task { await dl.start() } }
                OdyButton(dl.starting ? "Starting…" : "Download", prominent: true) { Task { await dl.start() } }
                    .disabled(dl.starting)
            }
            if dl.scanning || !dl.quants.isEmpty || !dl.scanNote.isEmpty {
                HStack(spacing: 8) {
                    Text("GGUF").font(.ody(10, .semibold)).tracking(0.5).foregroundStyle(p.muted)
                    if dl.scanning {
                        ProgressView().controlSize(.mini)
                        Text("Scanning…").font(.ody(11)).foregroundStyle(p.muted)
                    } else if !dl.quants.isEmpty {
                        MenuPicker(label: "GGUF quant", selection: $dl.pickedInclude,
                                   options: dl.quants.map { ($0.include, "\($0.quant) (\($0.count))") })
                        Text(dl.pickedInclude).font(.ody(10)).foregroundStyle(p.muted).lineLimit(1)
                    } else {
                        Text(dl.scanNote).font(.ody(11)).foregroundStyle(p.muted)
                    }
                }
                .transition(.opacity)
            }
            if let message = dl.message {
                HStack(alignment: .top, spacing: 6) {
                    Text(message).font(.ody(11)).foregroundStyle(p.fg.opacity(0.8)).textSelection(.enabled)
                    Spacer()
                    OdyIconButton(symbol: "xmark", label: "Dismiss message") { dl.message = nil }
                }
            }
        }
        .animation(Motion.fast, value: dl.quants)
        .task(id: dl.input) {
            try? await Task.sleep(for: .milliseconds(350))
            if !Task.isCancelled { await dl.scanQuants() }
        }
    }
}

private struct ServerPicker: View {
    @Bindable var dl: DownloadsModel

    var body: some View {
        MenuPicker(label: "Server", selection: $dl.serverHost, options: dl.servers.map { ($0.host, $0.label) })
            .onChange(of: dl.serverHost) { Task { await dl.loadCached() } }
    }
}

/// Fira-styled menu (a stock menu Picker ignores `.font` on macOS).
private struct MenuPicker: View {
    let label: String
    @Binding var selection: String
    let options: [(value: String, title: String)]
    @Environment(ThemeStore.self) private var theme

    var body: some View {
        let p = theme.palette
        Menu {
            ForEach(options, id: \.value) { o in Button(o.title) { selection = o.value } }
        } label: {
            HStack(spacing: 6) {
                Text(options.first { $0.value == selection }?.title ?? "—").font(.ody(11, .medium))
                Image(systemName: "chevron.up.chevron.down").font(.system(size: 8, weight: .semibold))
            }
            .foregroundStyle(p.fg)
            .padding(.horizontal, 8).padding(.vertical, 5)
            .background(p.tint(6), in: .rect(cornerRadius: 6))
            .overlay(RoundedRectangle(cornerRadius: 6).stroke(p.border))
        }
        .menuStyle(.button).buttonStyle(.plain).menuIndicator(.hidden).fixedSize()
        .accessibilityLabel(label)
    }
}

// MARK: - Download tasks

private struct TasksPanel: View {
    let dl: DownloadsModel

    var body: some View {
        OdyPanel {
            SectionHeader("Downloads")
            ForEach(dl.tasks) { TaskRow(dl: dl, task: $0) }
        }
    }
}

private struct TaskRow: View {
    let dl: DownloadsModel
    let task: DownloadTask
    @Environment(ThemeStore.self) private var theme
    @State private var showLog = false

    var body: some View {
        let p = theme.palette
        let progress = task.live?.progress ?? ""
        VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 8) {
                Image(systemName: "arrow.down.circle").font(.system(size: 12)).foregroundStyle(p.accent)
                Text(task.name).font(.ody(12, .semibold)).lineLimit(1)
                Text(task.host.isEmpty ? "local" : task.host).font(.ody(10)).foregroundStyle(p.muted)
                StatusBadge(status: task.status)
                Spacer()
                if dl.busy.contains(task.id) {
                    ProgressView().controlSize(.small)
                } else {
                    switch task.status {
                    case "queued":
                        OdyIconButton(symbol: "play.circle", label: "Start now") { Task { await dl.startQueued(task) } }
                        OdyIconButton(symbol: "xmark", label: "Remove from list") { Task { await dl.remove(task) } }
                    case "running":
                        OdyIconButton(symbol: "stop.circle", label: "Stop download") { Task { await dl.cancel(task) } }
                    case "error", "stopped":
                        OdyIconButton(symbol: "arrow.clockwise", label: "Resume download") { Task { await dl.retry(task) } }
                        OdyIconButton(symbol: "xmark", label: "Remove from list") { Task { await dl.remove(task) } }
                    default:
                        OdyIconButton(symbol: "xmark", label: "Remove from list") { Task { await dl.remove(task) } }
                    }
                }
                OdyIconButton(symbol: showLog ? "chevron.up" : "chevron.down",
                              label: showLog ? "Hide output" : "Show output") {
                    withAnimation(Motion.fast) { showLog.toggle() }
                }
            }
            if task.status == "running" {
                let f = CookbookDownloads.fraction(fromProgress: progress)
                Capsule().fill(p.tint(10)).frame(height: 4)
                    .overlay(alignment: .leading) {
                        GeometryReader { g in
                            Capsule().fill(p.accent.opacity(f == nil ? 0.35 : 1))
                                .frame(width: g.size.width * (f ?? 1))
                                .animation(Motion.fast, value: f)
                        }
                    }
                    .accessibilityLabel(f.map { "\(Int($0 * 100)) percent" } ?? "In progress")
            }
            if !progress.isEmpty {
                Text(progress).font(.ody(10)).foregroundStyle(p.muted).lineLimit(1).truncationMode(.head)
            }
            if let d = task.live?.diagnosisMessage {
                Text(d).font(.ody(11)).foregroundStyle(p.accent)
            }
            if showLog {
                ScrollView {
                    Text(task.live?.outputTail ?? "(no output yet)")
                        .font(.ody(10)).foregroundStyle(p.fg.opacity(0.85))
                        .frame(maxWidth: .infinity, alignment: .leading).textSelection(.enabled).padding(8)
                }
                .defaultScrollAnchor(.bottom)
                .frame(maxHeight: 180)
                .background(p.codeBg, in: .rect(cornerRadius: 6))
                .overlay(RoundedRectangle(cornerRadius: 6).stroke(p.border))
            }
        }
        .padding(10)
        .background(p.tint(3), in: .rect(cornerRadius: 6))
        .overlay(RoundedRectangle(cornerRadius: 6).stroke(p.border.opacity(0.7)))
    }
}

private struct StatusBadge: View {
    let status: String
    @Environment(ThemeStore.self) private var theme

    var body: some View {
        let p = theme.palette
        let strong = status == "running" || status == "error"
        Text(status == "completed" ? "done" : status)
            .font(.ody(10, .semibold))
            .padding(.horizontal, 6).padding(.vertical, 2)
            .foregroundStyle(strong ? p.accent : p.muted)
            .background(strong ? p.accent.opacity(0.12) : p.tint(6), in: .rect(cornerRadius: 4))
    }
}

// MARK: - Cached models

private struct CachedPanel: View {
    let dl: DownloadsModel
    @Environment(ThemeStore.self) private var theme
    @State private var confirm: CookbookDownloads.CachedModel?

    var body: some View {
        let p = theme.palette
        OdyPanel {
            HStack(spacing: 8) {
                SectionHeader("Downloaded models")
                Spacer()
                if case let .loaded(reply) = dl.cached, !reply.models.isEmpty {
                    let total = reply.models.reduce(0) { $0 + $1.sizeBytes }
                    Text("\(reply.models.count) model\(reply.models.count == 1 ? "" : "s") · \(CookbookDownloads.formatBytes(total))")
                        .font(.ody(11)).foregroundStyle(p.muted)
                }
                OdyIconButton(symbol: "arrow.clockwise", label: "Rescan downloaded models") { Task { await dl.loadCached() } }
            }
            Loadable(state: dl.cached, retry: { Task { await dl.loadCached() } }) { reply in
                if reply.models.isEmpty {
                    EmptyState(symbol: "shippingbox", title: "No downloaded models",
                               detail: "Models you download land in this server's HuggingFace cache.")
                        .frame(height: 140)
                } else {
                    VStack(spacing: 2) {
                        ForEach(reply.models) { m in
                            CachedRow(m: m, busy: dl.busy.contains(m.id)) { confirm = m }
                        }
                    }
                }
            }
            .frame(minHeight: 60)
        }
        .confirmationDialog("Delete \(confirm?.repoId ?? "") from cache?", isPresented: Binding(
            get: { confirm != nil }, set: { if !$0 { confirm = nil } }
        ), presenting: confirm) { m in
            Button("Delete", role: .destructive) { Task { await dl.delete(m) } }
            Button("Cancel", role: .cancel) {}
        } message: { m in
            Text("This removes \(m.size) of files from disk.")
        }
    }
}

private struct CachedRow: View {
    let m: CookbookDownloads.CachedModel
    let busy: Bool
    let onDelete: () -> Void
    @Environment(ThemeStore.self) private var theme
    @State private var hover = false

    var body: some View {
        let p = theme.palette
        HStack(spacing: 8) {
            Image(systemName: m.ollama ? "cube" : "shippingbox").font(.system(size: 12)).foregroundStyle(p.accent.opacity(0.85))
            VStack(alignment: .leading, spacing: 2) {
                Text(m.repoId).font(.ody(12, .medium)).lineLimit(1).textSelection(.enabled)
                HStack(spacing: 6) {
                    ForEach(tags, id: \.self) { tag in
                        Text(tag).font(.ody(9, .semibold)).foregroundStyle(p.muted)
                            .padding(.horizontal, 5).padding(.vertical, 1)
                            .background(p.tint(6), in: .rect(cornerRadius: 4))
                    }
                    if let n = m.nbFiles, !m.ollama {
                        Text("\(n) file\(n == 1 ? "" : "s")").font(.ody(10)).foregroundStyle(p.muted)
                    }
                    if m.hasIncomplete == true {
                        Text("incomplete").font(.ody(10, .semibold)).foregroundStyle(p.accent)
                    }
                }
            }
            Spacer()
            Text(m.size).font(.ody(11)).foregroundStyle(p.fg.opacity(0.8)).monospacedDigit()
            if busy {
                ProgressView().controlSize(.small).frame(width: 26)
            } else {
                OdyIconButton(symbol: "trash", label: "Delete \(m.repoId)", action: onDelete)
                    .opacity(hover ? 1 : 0.5)
            }
        }
        .padding(.horizontal, 10).padding(.vertical, 7)
        .background(hover ? p.tint(5) : .clear, in: .rect(cornerRadius: 6))
        .onHover { hover = $0 }
    }

    private var tags: [String] {
        var t: [String] = []
        if m.ollama { t.append("OLLAMA") }
        if m.isGguf == true { t.append("GGUF") }
        if m.isDiffusion == true { t.append(m.isVideo == true ? "VIDEO" : "IMAGE") }
        if m.isAdapter == true { t.append("ADAPTER") }
        if m.isLocalDir == true { t.append("DIR") }
        return t
    }
}

private extension JSONValue {
    /// Copy of an object value with one key replaced (non-objects pass through).
    func setting(_ key: String, _ value: JSONValue) -> JSONValue {
        guard var o = objectValue else { return self }
        o[key] = value
        return .object(o)
    }
}
