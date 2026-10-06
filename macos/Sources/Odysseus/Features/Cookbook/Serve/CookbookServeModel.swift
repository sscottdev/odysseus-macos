import Foundation
import Observation
import OdysseusKit

/// A cookbook server from `state.env.servers` (web `_envState.servers`), plus Local.
struct ServeServer: Identifiable, Hashable {
    var key: String
    var name: String
    var host: String
    var sshPort: String
    var platform: String
    var envPath: String
    var isConda: Bool
    var modelDirs: [String]
    var id: String { key }
    var label: String { host.isEmpty ? name : "\(name) (\(host))" }
}

/// A serve task as the web stores it in `state.tasks` (cookbookRunning.js `_addTask`).
struct ServeTask: Identifiable {
    var sessionId: String
    var name: String
    var repo: String
    var host: String
    var serverKey: String
    var sshPort: String
    var cmd: String
    var endpointId: String?
    var savedStatus: String
    /// The serve form values it was launched with (`payload._fields`).
    var fields: JSONValue?
    var id: String { sessionId }
    var port: String { ServeCommand.port(of: cmd) }

    init?(_ v: JSONValue) {
        guard v["type"]?.stringValue == "serve", let sid = v["sessionId"]?.stringValue, !sid.isEmpty else { return nil }
        let p = v["payload"]
        sessionId = sid
        name = v["name"]?.stringValue ?? sid
        repo = p?["repo_id"]?.stringValue ?? name
        host = v["remoteHost"]?.stringValue ?? p?["remote_host"]?.stringValue ?? ""
        serverKey = v["remoteServerKey"]?.stringValue ?? p?["remote_server_key"]?.stringValue ?? ""
        sshPort = v["sshPort"]?.stringValue ?? p?["ssh_port"]?.stringValue ?? ""
        cmd = p?["_cmd"]?.stringValue ?? ""
        endpointId = p?["_endpointId"]?.stringValue
        fields = p?["_fields"]
        savedStatus = v["status"]?.stringValue ?? ""
    }
}

/// Serve tab state: the cached-model list, servers, hardware per target, the
/// serve tasks from cookbook state and their live status.
@MainActor @Observable
final class CookbookServeModel {
    enum Gate: Equatable {
        case portClash(port: String, names: [String])
        case noGPU(engine: String)
        case busyGPU(issues: [String])
    }

    struct Overrides {
        var stopClashing = false, nextPort = false, ignoreNoGPU = false, ignoreBusyGPU = false
        /// Quick-run: check the engine is installed first (web `_ensureBackendInstalled`).
        var checkBackend = false
        /// Edit & relaunch: the serve this launch replaces, stopped first (web `_replaceTaskId`).
        var replace: ServeTask?
    }

    /// How a hand-off opens a model's serve form (Browse Run/Configure, Edit & relaunch).
    struct FormSeed {
        var repo: String
        var fields: ServeFields?
        var overrides: [String: String] = [:]
        var command: String?
        var launch = false
        var replace: ServeTask?
    }

    let client: OdysseusClient
    private(set) var servers: [ServeServer] = []
    var serverKey = "local" { didSet { if serverKey != oldValue && !quietKeyChange { Task { await targetChanged() } } } }
    @ObservationIgnored private var quietKeyChange = false
    /// Consumed by the `ServeForm` it names.
    var seed: FormSeed?
    private(set) var scan: LoadState<[CachedModel]> = .loading
    private(set) var hwBackend = ""
    private(set) var gpuCount = 0
    private(set) var state: JSONValue = .object([:])
    private(set) var statuses: [String: CookbookTaskStatus] = [:]
    var expanded: String?
    var notice: (text: String, error: Bool)?
    private(set) var stopping: Set<String> = []

    init(client: OdysseusClient) { self.client = client }

    var server: ServeServer {
        servers.first { $0.key == serverKey } ?? ServeServer(key: "local", name: "Local", host: "", sshPort: "", platform: "",
                                                            envPath: "", isConda: false, modelDirs: [])
    }

    var target: ServeTarget {
        let s = server
        let platform = s.host.isEmpty ? (state["env"]?["hostPlatform"]?.stringValue ?? "") : s.platform
        return ServeTarget(host: s.host, sshPort: s.sshPort, platform: platform, hwBackend: hwBackend, isConda: s.isConda)
    }

    var models: [CachedModel] { if case let .loaded(m) = scan { m } else { [] } }

    var tasks: [ServeTask] { (state["tasks"]?.arrayValue ?? []).compactMap(ServeTask.init) }

    var favorites: Set<String> { Set((state["serveFavorites"]?.arrayValue ?? []).compactMap(\.stringValue)) }

    func liveStatus(_ t: ServeTask) -> String { statuses[t.sessionId]?.status ?? t.savedStatus }

    static func isAlive(_ status: String) -> Bool { ["running", "ready", "queued", "loading", "starting", "warming"].contains(status) }

    func isServing(_ repo: String) -> Bool { tasks.contains { $0.repo == repo && Self.isAlive(liveStatus($0)) } }

    // MARK: Loading

    func load() async {
        await reloadState()
        await targetChanged()
    }

    private func targetChanged() async {
        let s = server
        if let hw = try? await client.serveHardware(host: s.host, sshPort: s.sshPort) {
            hwBackend = hw.backend ?? ""
            gpuCount = hw.gpuCount ?? 0
        }
        await refreshModels()
    }

    func refreshModels() async {
        scan = .loading
        let s = server
        let dirs = s.modelDirs.filter { $0 != "~/.cache/huggingface/hub" }
        do {
            let result = try await client.cachedModels(host: s.host, sshPort: s.sshPort, platform: s.platform, modelDirs: dirs)
            scan = result.error.map { .failed($0) }
                ?? .loaded(result.models.filter { $0.status == "ready" || $0.status == "downloading" })
        } catch {
            scan = .failed(AppModel.describe(error))
        }
    }

    func reloadState() async {
        guard let s = try? await client.cookbookStateJSON() else { return }
        state = s
        servers = Self.servers(from: s)
        if !servers.contains(where: { $0.key == serverKey }) { serverKey = "local" }
    }

    /// Live status for serve tasks; the view runs this while it's on screen.
    func poll() async {
        while !Task.isCancelled {
            await reloadState()
            if !tasks.isEmpty, let rows = try? await client.cookbookTaskStatuses() {
                statuses = Dictionary(rows.map { ($0.sessionId, $0) }, uniquingKeysWith: { a, _ in a })
            }
            try? await Task.sleep(for: .seconds(4))
        }
    }

    static func servers(from state: JSONValue) -> [ServeServer] {
        var out: [ServeServer] = []
        for v in state["env"]?["servers"]?.arrayValue ?? [] {
            let host = v["host"]?.stringValue ?? ""
            let local = host.isEmpty || host == "local"
            let dirs = (v["modelDirs"]?.arrayValue?.compactMap(\.stringValue) ?? [v["modelDir"]?.stringValue].compactMap { $0 })
                .map(normalizeDir).filter { !$0.isEmpty }
            let s = ServeServer(
                key: local ? "local" : serverKey(v),
                name: v["name"]?.stringValue ?? (local ? "Local" : host),
                host: local ? "" : host,
                sshPort: v["port"]?.stringValue ?? v["port"]?.intValue.map(String.init) ?? "",
                platform: v["platform"]?.stringValue ?? "",
                envPath: v["envPath"]?.stringValue ?? "",
                isConda: v["env"]?.stringValue == "conda",
                modelDirs: dirs)
            if !out.contains(where: { $0.key == s.key }) { out.append(s) }
        }
        if !out.contains(where: { $0.key == "local" }) {
            out.insert(ServeServer(key: "local", name: "Local", host: "", sshPort: "", platform: "", envPath: "", isConda: false, modelDirs: []), at: 0)
        }
        return out
    }

    /// Web `_serverKey` so tasks written here match the browser's.
    static func serverKey(_ v: JSONValue) -> String {
        let parts = ["name", "host", "port", "envPath", "platform"].map { k -> String in
            let raw = v[k]?.stringValue ?? v[k]?.intValue.map(String.init) ?? ""
            return raw.trimmingCharacters(in: .whitespaces).addingPercentEncoding(withAllowedCharacters: .alphanumerics.union(CharacterSet(charactersIn: "-_.!~*'()"))) ?? ""
        }
        return "srv:" + parts.joined(separator: "|")
    }

    static func normalizeDir(_ d: String) -> String {
        let s = d.replacingOccurrences(of: "✕", with: "").replacingOccurrences(of: "✖", with: "").trimmingCharacters(in: .whitespaces)
        return s.contains(/^(home|mnt|media|data|opt|srv|var)\//) ? "/" + s : s
    }

    // MARK: Hand-offs (web `openServePanelForRepo`, `_openServeEditForTask`)

    func handle(_ request: CookbookHandoff.Request) async {
        switch request {
        case let .serve(repo, key, overrides, launch):
            await open(repo: repo, serverKey: key, seed: FormSeed(repo: repo, overrides: overrides, launch: launch))
        case let .edit(sessionId):
            await reloadState()
            guard let t = tasks.first(where: { $0.sessionId == sessionId }) else {
                notice = ("That serve task is gone.", true); return
            }
            let key = t.serverKey.isEmpty ? (servers.first { $0.host == t.host }?.key ?? "local") : t.serverKey
            await open(repo: t.repo, serverKey: key, seed: FormSeed(
                repo: t.repo, fields: t.fields.map { ServeFields(json: $0) },
                command: t.fields == nil && !t.cmd.isEmpty ? t.cmd : nil, replace: t))
        default:
            break
        }
    }

    /// Selects the server, finds the cached model (exact repo or same short name) and expands its form.
    private func open(repo: String, serverKey key: String, seed s: FormSeed) async {
        if servers.isEmpty { await reloadState() }
        if serverKey != key || !(servers.contains { $0.key == key }) || models.isEmpty {
            quietKeyChange = true
            serverKey = servers.contains { $0.key == key } ? key : "local"
            quietKeyChange = false
            await targetChanged()
        }
        let short = repo.split(separator: "/").last.map(String.init) ?? repo
        guard let m = models.first(where: { $0.repoId == repo })
            ?? models.first(where: { $0.repoId == short || $0.repoId.hasSuffix("/" + short) }) else {
            notice = ("\(short) isn't in \(server.label)'s cached models yet. Download it first, then refresh.", true)
            return
        }
        var seed = s
        seed.repo = m.repoId
        self.seed = seed
        expanded = m.repoId
    }

    // MARK: Form defaults (web panel open)

    /// Saved values for this repo (`serveState._byRepo`), else code defaults.
    func fields(for m: CachedModel) -> ServeFields {
        let repo = m.repoId
        let saved = state["serveState"]?["_byRepo"]?[repo]
        let t = target
        let choices = ServeCommand.backendChoices(for: t)
        let detected = ServeCommand.detectBackend(m, target: t)
        var f = defaults(for: m, backend: choices.contains(detected) ? detected : choices[0])
        if let saved, saved["_forceBackend"]?.boolValue == true || saved["backend"]?.stringValue == f["backend"] {
            let s = ServeFields(json: saved)
            if !s["backend"].isEmpty && !choices.contains(s["backend"]) { return f }
            for (k, v) in s.text where !k.hasPrefix("_") { f[k] = v }
            for k in ServeForm.allFlags { f.set(k, s.on(k)) }
        }
        return f
    }

    func defaults(for m: CachedModel, backend: String) -> ServeFields {
        let repo = m.repoId
        let m3 = ServeCommand.isMiniMaxM3(repo), mSeries = m3 || ServeCommand.isMiniMaxM2(repo)
        let step = ServeCommand.toolParser(repo) == "step3p5"
        let opts = ServeCommand.optimizations(repo)
        let gpuMode = ["cuda", "rocm", "vulkan", "metal", "mps", "apple"].contains(hwBackend.lowercased())
        var f = ServeFields(text: [
            "backend": backend,
            "llama_mode": gpuMode ? "gpu" : "cpu",
            "venv": server.envPath,
            "port": backend == "ollama" ? "11434" : nextAvailablePort(),
            "gpus": backend == "llamacpp" ? "0" : (0..<max(gpuCount, 0)).map(String.init).joined(separator: ","),
            "gguf_file": m.runnableGGUFs.first?.relPath ?? "",
            "dtype": "auto", "tp": backend == "llamacpp" ? "1" : (mSeries ? "8" : "1"),
            "ctx": m3 ? "1048576" : "20000", "max_seqs": "4", "gpu_mem": mSeries ? "0.95" : "0.90",
            "served_model_name": m3 ? repo : "", "model_path": ServeCommand.defaultModelPath(m),
            "vllm_kv_cache_dtype": opts.kvCacheDtype ?? (mSeries ? "fp8" : "auto"),
            "vllm_attn_backend": mSeries ? "TRITON_ATTN" : "", "vllm_block_size": m3 ? "128" : "",
            "vllm_env_preset": m3 ? "minimax_m3_cuda" : "",
            "spec_method": opts.specMethod ?? "mtp", "spec_tokens": String(opts.specTokens ?? 3), "llama_spec_tokens": "3",
            "diff_dtype": "bfloat16", "diff_device_map": "balanced", "diff_steps": "20", "diff_guidance_scale": "3.5",
            "diff_negative_prompt": "low quality, blurry, out of focus, deformed, distorted, disfigured, unfinished, smudged, watermark, artifacts",
        ])
        for (k, on) in [("trust_remote", mSeries), ("auto_tool", mSeries || step), ("reasoning_parser", mSeries || step),
                        ("expert_parallel", mSeries || step), ("language_model_only", m3), ("disable_custom_all_reduce", m3)] {
            f.set(k, on)
        }
        return f
    }

    /// Web `_nextAvailablePort`: first port ≥ 8000 not used by a live serve or a preset.
    func nextAvailablePort() -> String {
        var used = Set(tasks.filter { ["running", "queued"].contains($0.savedStatus) }.compactMap { Int($0.port) })
        for p in state["presets"]?.arrayValue ?? [] {
            if let n = p["port"]?.stringValue.flatMap(Int.init) ?? p["port"]?.intValue { used.insert(n) }
        }
        return ServeCommand.nextFreePort(used)
    }

    // MARK: Launch

    /// Runs the web launch preflights, then POST /api/model/serve. Returns a gate
    /// when the user must confirm first; call again with the chosen override.
    func launch(_ m: CachedModel, fields fIn: ServeFields, command: String, overrides: Overrides = .init()) async -> Gate? {
        var f = fIn
        var cmd = ServeCommand.normalizeForLaunch(command)
        let t = target, backend = f["backend"]
        notice = nil
        if backend == "llamacpp" && f.on("vision") && !cmd.contains(/(?:^|\s)(?:--mmproj|--clip_model_path)\b/.wordBoundaryKind(.simple)) {
            notice = ("Vision is checked, but no mmproj projector is in the launch command. Download an mmproj-*.gguf, refresh, or add --mmproj manually.", true)
            return nil
        }
        if (backend == "diffusers" || backend == "mlx_image") && t.isWindows && !t.host.isEmpty {
            notice = ("Diffusers serving is not supported on remote Windows servers yet. Use local Windows or a Linux server.", true)
            return nil
        }
        if let w = ServeCommand.backendWarning(m, backend: backend, fields: f, target: t) {
            notice = ("\(w.title): \(w.body)", true)
            return nil
        }
        if let old = overrides.replace {
            await stop(old)
            try? await Task.sleep(for: .seconds(2))
        }
        // Port clash with a serve this cookbook already runs on the same target.
        let newPort = ServeCommand.port(of: cmd)
        let clashing = tasks.filter { task in
            (task.host == t.host || task.serverKey == serverKey) && Self.isAlive(liveStatus(task))
                && (newPort.isEmpty || task.port == newPort)
        }
        if !clashing.isEmpty {
            if overrides.stopClashing {
                for task in clashing { await stop(task) }
                try? await Task.sleep(for: .seconds(2.5))
            } else if overrides.nextPort {
                let used = Set(tasks.filter { Self.isAlive(liveStatus($0)) }.compactMap { Int($0.port) })
                let start = Int(newPort) ?? 8000
                let next = ServeCommand.nextFreePort(used.union([start]), start: start + 1)
                cmd = ServeCommand.replacingPort(in: cmd, with: next)
                f["port"] = next
            } else {
                return .portClash(port: newPort, names: clashing.map(\.repo))
            }
        }
        let wantsGPU = ["vllm", "sglang", "diffusers"].contains(backend) && !overrides.ignoreNoGPU
        let wantsBusy = !overrides.ignoreBusyGPU && CookbookTools.needsGPUPreflight(cmd: cmd, repo: m.repoId)
        if wantsGPU || wantsBusy, let probe = try? await client.serveGPUs(host: t.host, sshPort: t.sshPort), probe.ok != false {
            if wantsGPU && (probe.gpus ?? []).isEmpty { return .noGPU(engine: ServeCommand.label(backend)) }
            let issues = CookbookTools.gpuPreflightIssues(probe, selected: CookbookTools.selectedGPUIndexes(f["gpus"]))
            if wantsBusy && !issues.isEmpty {
                return .busyGPU(issues: Array(issues.prefix(6)) + (issues.count > 6 ? ["+\(issues.count - 6) more"] : []))
            }
        }
        if overrides.checkBackend, let pkg = CookbookTools.dependencyPackage(backend: backend, model: m.repoId),
           let pkgs = try? await client.dependencyPackages(server: t.host.isEmpty ? nil : DiagServer(
               host: t.host, name: server.name, port: server.sshPort, envPath: f["venv"], platform: t.platform)),
           pkgs.contains(where: { $0.name == pkg }), !pkgs.contains(where: { $0.name == pkg && $0.installed == true }) {
            notice = ("\(pkg) not installed on \(t.host.isEmpty ? "local" : t.host). Opening Dependencies — pick your model and click Run.", true)
            CookbookHandoff.post(.dependencies(package: pkg, model: m.repoId, host: t.host))
            return nil
        }

        let s = server
        let venv = f["venv"].trimmingCharacters(in: .whitespaces).isEmpty ? s.envPath : f["venv"]
        let gpus = f["gpus"].trimmingCharacters(in: .whitespaces)
        let body = ServeRequest(repoId: m.repoId, cmd: cmd,
                                remoteHost: t.host.isEmpty ? nil : t.host,
                                sshPort: s.sshPort.isEmpty ? nil : s.sshPort,
                                envPrefix: ServeCommand.envPrefix(venv: venv, target: t).nilIfEmpty,
                                gpus: gpus.nilIfEmpty,
                                platform: t.platform.nilIfEmpty)
        do {
            let result = try await client.serveModel(body)
            guard result.ok, let sid = result.sessionId else {
                notice = ("Failed to start: \(String((result.error ?? "unknown error").prefix(300)))", true)
                return nil
            }
            await record(sid: sid, model: m, fields: f, cmd: cmd, venv: venv, endpointId: result.endpointId)
            let port = ServeCommand.port(of: cmd)
            notice = ("Serving \(m.shortName)\(port.isEmpty ? "" : " on port \(port)")" +
                      (result.endpointId == nil ? "." : " — registered as a model endpoint."), false)
            expanded = nil
        } catch {
            notice = ("Failed to start: \(AppModel.describe(error))", true)
        }
        return nil
    }

    /// Adds the task (and the launched form values) to cookbook state, like the
    /// web's `_addTask` + serveState save, so the Running tab and tasks/status see it.
    private func record(sid: String, model m: CachedModel, fields f: ServeFields, cmd: String, venv: String, endpointId: String?) async {
        let s = server, t = target
        var saved = f.json.objectValue ?? [:]
        saved["_forceBackend"] = .bool(true)
        let now = Double(Int(Date().timeIntervalSince1970 * 1000))
        var payload: [String: JSONValue] = [
            "repo_id": .string(m.repoId), "remote_server_key": .string(s.key), "remote_server_name": .string(s.name),
            "_cmd": .string(cmd), "_fields": .object(saved), "_env": .string(s.isConda ? "conda" : "venv"),
            "_envPath": .string(venv), "_gpus": .string(f["gpus"]),
        ]
        if !t.host.isEmpty { payload["remote_host"] = .string(t.host) }
        if !s.sshPort.isEmpty { payload["ssh_port"] = .string(s.sshPort) }
        if let endpointId { payload["_endpointId"] = .string(endpointId) }
        let task: JSONValue = .object([
            "id": .string(sid), "sessionId": .string(sid), "name": .string(m.shortName), "type": .string("serve"),
            "status": .string("running"), "output": .string(""), "ts": .number(now), "payload": .object(payload),
            "remoteHost": .string(t.host), "remoteServerKey": .string(s.key), "remoteServerName": .string(s.name),
            "sshPort": .string(s.sshPort), "platform": .string(t.platform),
        ])
        await mutateState { st in
            var tasks = (st["tasks"]?.arrayValue ?? []).filter { v in
                !(v["type"]?.stringValue == "download" && v["status"]?.stringValue == "done" && v["payload"]?["repo_id"]?.stringValue == m.repoId)
            }
            tasks.append(task)
            st["tasks"] = .array(tasks)
            var serveState = st["serveState"]?.objectValue ?? [:]
            var byRepo = serveState["_byRepo"]?.objectValue ?? [:]
            byRepo[m.repoId] = .object(saved)
            serveState["_byRepo"] = .object(byRepo)
            serveState["_lastUsed"] = .object(saved)
            st["serveState"] = .object(serveState)
        }
    }

    // MARK: Stop

    func stop(_ task: ServeTask) async {
        stopping.insert(task.sessionId)
        defer { stopping.remove(task.sessionId) }
        do {
            try await client.stopServe(sessionId: task.sessionId, host: task.host, sshPort: task.sshPort)
        } catch {
            notice = ("Stop failed: \(AppModel.describe(error))", true)
            return
        }
        await dropEndpoint(task)
        await remove(task)
        notice = ("Stopped \(task.name).", false)
    }

    /// Removes a task card (tombstoned so another client's sync can't resurrect it).
    func remove(_ task: ServeTask) async {
        let now = Double(Int(Date().timeIntervalSince1970 * 1000))
        await mutateState { st in
            st["tasks"] = .array((st["tasks"]?.arrayValue ?? []).filter { $0["sessionId"]?.stringValue != task.sessionId })
            var removed = st["removedTasks"]?.objectValue ?? [:]
            removed[task.sessionId] = .number(now)
            st["removedTasks"] = .object(removed)
        }
        statuses[task.sessionId] = nil
    }

    private func dropEndpoint(_ task: ServeTask) async {
        var id = task.endpointId
        if id == nil, !task.port.isEmpty, let eps = try? await client.models() {
            let host = task.host.split(separator: "@").last.map(String.init) ?? ""
            id = eps.first { ep in
                ep.url.contains(":\(task.port)") && (host.isEmpty ? ep.url.contains("localhost") || ep.url.contains("127.0.0.1") : ep.url.contains(host))
            }?.endpointId
        }
        if let id { try? await client.deleteServeEndpoint(id: id) }
    }

    // MARK: Favorites

    func toggleFavorite(_ repo: String) async {
        await mutateState { st in
            var favs = (st["serveFavorites"]?.arrayValue ?? []).compactMap(\.stringValue)
            if let i = favs.firstIndex(of: repo) { favs.remove(at: i) } else { favs.append(repo) }
            st["serveFavorites"] = .array(favs.map { .string($0) })
        }
    }

    /// Read-modify-write on cookbook state: re-read first so changes another
    /// client made in the meantime aren't clobbered.
    private func mutateState(_ change: (inout [String: JSONValue]) -> Void) async {
        if let fresh = try? await client.cookbookStateJSON() { state = fresh }
        var st = state.objectValue ?? [:]
        change(&st)
        // Server-computed, read-only fields.
        if var env = st["env"]?.objectValue {
            for k in ["hfTokenConfigured", "hfTokenMasked", "hostPlatform"] { env[k] = nil }
            st["env"] = .object(env)
        }
        do {
            try await client.saveCookbookStateJSON(.object(st))
            await reloadState()
        } catch {
            notice = ("Couldn't save cookbook state: \(AppModel.describe(error))", true)
        }
    }
}

fileprivate extension String {
    var nilIfEmpty: String? { isEmpty ? nil : self }
}
