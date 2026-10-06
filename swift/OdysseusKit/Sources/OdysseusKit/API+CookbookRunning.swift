import Foundation

// Cookbook "Active" tab (web: static/js/cookbookRunning.js). Tasks live in the
// cookbook state blob (/api/cookbook/state), live status comes from
// /api/cookbook/tasks/status, and output / stop / kill run tmux commands through
// /api/shell/exec — the same split the web uses.
//
// The state blob mixes camelCase task keys with snake_case payload keys, so it is
// read and written with plain JSON coders (the client's snake-case conversion
// would rename `sessionId` → `session_id` on the way back).

/// One row of `state.tasks`.
public struct RunningCookbookTask: Sendable, Hashable, Identifiable {
    public var sessionId: String
    public var name: String
    public var type: String
    public var status: String
    public var progress: String
    public var output: String
    /// Launch time, ms since epoch.
    public var ts: Double?
    public var remoteHost: String
    public var remoteServerKey: String
    public var remoteServerName: String
    public var sshPort: String
    public var platform: String
    /// The raw payload (`repo_id`, `_cmd`, `_env`, `local_dir`, …), kept for restart.
    public var payload: [String: JSONValue]
    public var id: String { sessionId }

    public init?(json: JSONValue) {
        guard let o = json.objectValue, let sid = o["sessionId"]?.stringValue, !sid.isEmpty else { return nil }
        func s(_ v: JSONValue?) -> String {
            switch v {
            case .string(let x): x
            case .number(let n): n == n.rounded() ? String(Int(n)) : String(n)
            default: ""
            }
        }
        let payload = o["payload"]?.objectValue ?? [:]
        sessionId = sid
        name = s(o["name"])
        type = s(o["type"]).isEmpty ? "download" : s(o["type"])
        status = s(o["status"])
        progress = s(o["progress"])
        output = s(o["output"])
        ts = o["ts"]?.doubleValue
        remoteHost = s(o["remoteHost"]).isEmpty ? s(payload["remote_host"]) : s(o["remoteHost"])
        remoteServerKey = s(o["remoteServerKey"]).isEmpty ? s(payload["remote_server_key"]) : s(o["remoteServerKey"])
        remoteServerName = s(o["remoteServerName"]).isEmpty ? s(payload["remote_server_name"]) : s(o["remoteServerName"])
        sshPort = s(o["sshPort"]).isEmpty ? s(payload["ssh_port"]) : s(o["sshPort"])
        platform = s(o["platform"])
        self.payload = payload
    }

    public var command: String { payload["_cmd"]?.stringValue ?? "" }
    public var repoID: String { payload["repo_id"]?.stringValue ?? name }

    /// Values that end up inside shell commands must look like what the backend
    /// accepts (routes/cookbook_helpers.py `_SESSION_ID_RE`, validate_remote_host).
    public var isShellSafe: Bool {
        sessionId.wholeMatch(of: /[A-Za-z0-9_-]{1,64}/) != nil
            && (remoteHost.isEmpty || remoteHost.wholeMatch(of: /[A-Za-z0-9._@:\[\]-]{1,255}/) != nil)
            && (sshPort.isEmpty || sshPort.wholeMatch(of: /\d{1,5}/) != nil)
    }
}

/// A remote server from `state.env.servers`.
public struct RunningCookbookServer: Sendable, Hashable {
    public var name: String
    public var host: String
    public var port: String
    public var platform: String
}

public struct RunningCookbookState: Sendable {
    public var tasks: [RunningCookbookTask]
    public var servers: [RunningCookbookServer]

    public init(tasks: [RunningCookbookTask], servers: [RunningCookbookServer]) {
        self.tasks = tasks
        self.servers = servers
    }
}

/// One entry of `/api/cookbook/tasks/status`.
public struct RunningTaskStatus: Decodable, Sendable, Hashable {
    public var sessionId: String
    public var type: String?
    public var model: String?
    public var status: String
    public var progress: String?
    public var phase: String?
    public var diagnosis: JSONValue?
    public var outputTail: String?
    public var exitCode: Int?
    public var cmd: String?
    public var tps: Double?
    public var reqs: Int?
    public var pct: Int?
    public var remote: String?

    public var diagnosisMessage: String? { diagnosis?["message"]?.stringValue }
}

public struct RunningShellResult: Decodable, Sendable {
    public var stdout: String?
    public var stderr: String?
    public var exitCode: Int?
}

/// One GPU from `/api/cookbook/gpus`.
public struct RunningGPU: Decodable, Sendable, Hashable {
    public var index: Int
    public var name: String?
    public var usedMb: Int?
    public var totalMb: Int?
    public var utilPct: Int?
}

extension OdysseusClient {
    // MARK: State

    /// The raw cookbook state, decoded without key conversion.
    func runningRawState() async throws -> [String: JSONValue] {
        let data = try await raw(request("/api/cookbook/state"), check: true).0
        return (try? JSONDecoder().decode(JSONValue.self, from: data))?.objectValue ?? [:]
    }

    public func runningCookbookState() async throws -> RunningCookbookState {
        let state = try await runningRawState()
        let servers = (state["env"]?["servers"]?.arrayValue ?? []).compactMap { v -> RunningCookbookServer? in
            guard let o = v.objectValue else { return nil }
            func s(_ k: String) -> String {
                if case .number(let n)? = o[k] { return String(Int(n)) }
                return o[k]?.stringValue ?? ""
            }
            return .init(name: s("name"), host: s("host"), port: s("port"), platform: s("platform"))
        }
        return .init(tasks: (state["tasks"]?.arrayValue ?? []).compactMap(RunningCookbookTask.init(json:)),
                     servers: servers)
    }

    /// Read-modify-write of the state blob: the server merges `removedTasks`
    /// tombstones and keeps env/presets we send back untouched.
    public func runningUpdateTasks(remove ids: Set<String> = [], add: [JSONValue] = []) async throws {
        var state = try await runningRawState()
        var tasks = (state["tasks"]?.arrayValue ?? []).filter { t in
            !ids.contains(t["sessionId"]?.stringValue ?? "")
        }
        tasks += add
        state["tasks"] = .array(tasks)
        var removed = state["removedTasks"]?.objectValue ?? [:]
        let now = Date().timeIntervalSince1970 * 1000
        for id in ids { removed[id] = .number(now.rounded()) }
        state["removedTasks"] = .object(removed)
        _ = try await runningPost("/api/cookbook/state", .object(state))
    }

    /// POST a JSON body as-is (no key conversion) and return the reply as JSON.
    func runningPost(_ path: String, _ body: JSONValue) async throws -> JSONValue {
        var req = request(path, method: "POST")
        req.setValue("application/json", forHTTPHeaderField: "Content-Type")
        req.httpBody = try JSONEncoder().encode(body)
        let data = try await raw(req, check: true).0
        return (try? JSONDecoder().decode(JSONValue.self, from: data)) ?? .null
    }

    // MARK: Live status, shell, GPUs

    public func runningTaskStatuses() async throws -> [RunningTaskStatus] {
        struct Reply: Decodable { var tasks: [RunningTaskStatus] }
        let reply: Reply = try await getJSON("/api/cookbook/tasks/status")
        return reply.tasks
    }

    /// `/api/shell/exec` (admin): runs `command` on the backend host.
    public func runningShell(_ command: String, timeout: Int? = nil) async throws -> RunningShellResult {
        struct Body: Encodable { var command: String; var timeout: Int? }
        return try await sendJSON("/api/shell/exec", body: Body(command: command, timeout: timeout))
    }

    public func runningGPUs(host: String, sshPort: String) async throws -> [RunningGPU] {
        struct Reply: Decodable { var gpus: [RunningGPU]? }
        var q: [String: String] = [:]
        if !host.isEmpty { q["host"] = host }
        if !sshPort.isEmpty { q["ssh_port"] = sshPort }
        let reply: Reply = try await getJSON("/api/cookbook/gpus", query: q)
        return reply.gpus ?? []
    }

    // MARK: Relaunch

    /// `/api/model/serve`; returns the new tmux session id.
    public func runningServe(_ body: [String: JSONValue]) async throws -> String {
        try Self.runningSessionID(try await runningPost("/api/model/serve", .object(body)))
    }

    /// `/api/model/download` with the task's original payload; returns the new session id.
    public func runningDownload(_ payload: [String: JSONValue]) async throws -> String {
        try Self.runningSessionID(try await runningPost("/api/model/download", .object(payload)))
    }

    static func runningSessionID(_ reply: JSONValue) throws -> String {
        if reply["ok"]?.boolValue == true, let sid = reply["session_id"]?.stringValue { return sid }
        let err = reply["error"]?.stringValue ?? reply["detail"]?.stringValue ?? "unknown error"
        throw OdysseusError.http(status: 200, body: err)
    }

    // MARK: Endpoints

    /// Deletes the model endpoint registered for `baseURL` (exact match, else same host:port).
    public func runningRemoveEndpoint(baseURL: String) async throws {
        struct EP: Decodable { var id: String; var baseUrl: String }
        let eps: [EP] = try await getJSON("/api/model-endpoints")
        let hostPort = baseURL.replacing(/^https?:\/\//, with: "").split(separator: "/").first.map(String.init) ?? ""
        guard let ep = eps.first(where: { $0.baseUrl == baseURL })
            ?? eps.first(where: { !hostPort.isEmpty && $0.baseUrl.contains(hostPort) }) else { return }
        try await call("/api/model-endpoints/\(ep.id)", method: "DELETE")
    }

    /// Registers `baseURL` as a model endpoint (⋮ → Register endpoint). Returns false if already there.
    public func runningRegisterEndpoint(baseURL: String, name: String, local: Bool) async throws -> Bool {
        struct EP: Decodable { var baseUrl: String }
        let eps: [EP] = try await getJSON("/api/model-endpoints")
        if eps.contains(where: { $0.baseUrl == baseURL }) { return false }
        var fields = [("base_url", baseURL), ("name", name), ("skip_probe", "true")]
        if local { fields.append(("container_local", "true")) }
        try await call("/api/model-endpoints", method: "POST", fields: fields)
        return true
    }
}

// MARK: - tmux / PowerShell commands (web: _tmuxCmd, _tmuxGracefulKill, _tmuxForceKill)

public enum RunningTmux {
    static let remotePath = #"PATH="$HOME/.local/bin:$HOME/bin:/opt/homebrew/bin:/usr/local/bin:$PATH"; "#

    public static func shQuote(_ s: String) -> String { "'" + s.replacing("'", with: #"'\''"#) + "'" }

    static func ssh(_ t: RunningCookbookTask) -> String {
        "ssh " + (t.sshPort.isEmpty || t.sshPort == "22" ? "" : "-p \(t.sshPort) ") + t.remoteHost
    }

    /// Wraps a posix snippet to run locally or on the task's host.
    static func posix(_ t: RunningCookbookTask, _ inner: String) -> String {
        t.remoteHost.isEmpty ? inner : "\(ssh(t)) \(shQuote(remotePath + inner))"
    }

    static func powershell(_ t: RunningCookbookTask, _ ps: String) -> String {
        let cmd = "powershell -Command \"\(ps)\""
        return t.remoteHost.isEmpty ? cmd : "\(ssh(t)) \(shQuote(cmd))"
    }

    static func winFile(_ t: RunningCookbookTask, _ ext: String) -> String {
        t.remoteHost.isEmpty
            ? "(Join-Path $env:TEMP 'odysseus-tmux\\\(t.sessionId).\(ext)')"
            : "'$env:TEMP\\odysseus-sessions\\\(t.sessionId).\(ext)'"
    }

    static func isWindows(_ t: RunningCookbookTask) -> Bool { t.platform == "windows" }

    /// Last `lines` lines of the session's pane (or log on Windows).
    public static func capture(_ t: RunningCookbookTask, lines: Int = 500) -> String {
        if isWindows(t) {
            return powershell(t, "Get-Content \(winFile(t, "log")) -Tail \(lines) -ErrorAction SilentlyContinue")
        }
        return posix(t, "tmux capture-pane -t \(t.sessionId) -p -S -\(lines) 2>/dev/null")
    }

    /// Exits 0 while the session is alive.
    public static func hasSession(_ t: RunningCookbookTask) -> String {
        if isWindows(t) {
            return powershell(t, "$p = Get-Content \(winFile(t, "pid")) -ErrorAction SilentlyContinue; if ($p) { Get-Process -Id $p -ErrorAction SilentlyContinue | Out-Null; if ($?) { exit 0 } else { exit 1 } } else { exit 1 }")
        }
        return posix(t, "tmux has-session -t \(t.sessionId) 2>/dev/null")
    }

    /// Ctrl-C, wait 2s, kill the session.
    public static func gracefulKill(_ t: RunningCookbookTask) -> String {
        if isWindows(t) { return windowsStopTree(t) }
        return posix(t, "tmux send-keys -t \(t.sessionId) C-c 2>/dev/null; sleep 2; tmux kill-session -t \(t.sessionId) 2>/dev/null")
    }

    /// Just drop the session (clearing a finished row).
    public static func killSession(_ t: RunningCookbookTask) -> String {
        isWindows(t) ? windowsStopTree(t) : posix(t, "tmux kill-session -t \(t.sessionId) 2>/dev/null")
    }

    /// SIGKILL the pane's process tree, then the session.
    public static func forceKill(_ t: RunningCookbookTask) -> String {
        if isWindows(t) { return windowsStopTree(t) }
        let sid = t.sessionId
        return posix(t, "PIDS=$(tmux list-panes -t \(sid) -F \"#{pane_pid}\" 2>/dev/null); if [ -n \"$PIDS\" ]; then for P in $PIDS; do pkill -KILL -P \"$P\" 2>/dev/null; kill -9 \"$P\" 2>/dev/null; done; fi; tmux kill-session -t \(sid) 2>/dev/null")
    }

    static func windowsStopTree(_ t: RunningCookbookTask) -> String {
        let stopTree = "function Stop-Tree([int]$Id) { Get-CimInstance Win32_Process -Filter ('ParentProcessId = ' + $Id) -ErrorAction SilentlyContinue | ForEach-Object { Stop-Tree ([int]$_.ProcessId) }; Stop-Process -Id $Id -Force -ErrorAction SilentlyContinue }"
        let all = t.remoteHost.isEmpty
            ? "(Join-Path $env:TEMP 'odysseus-tmux\\\(t.sessionId).*')"
            : "'$env:TEMP\\odysseus-sessions\\\(t.sessionId).*'"
        return powershell(t, "\(stopTree); $p = Get-Content \(winFile(t, "pid")) -ErrorAction SilentlyContinue; if ($p -match '^\\d+$') { Stop-Tree ([int]$p) }; Remove-Item \(all) -Force -ErrorAction SilentlyContinue")
    }

    /// What ⋮ → Copy tmux puts on the clipboard.
    public static func attach(_ t: RunningCookbookTask) -> String {
        isWindows(t) ? capture(t).replacing("-Tail 500", with: "-Wait") : "tmux attach -t \(t.sessionId)"
    }

    // MARK: Serve endpoints (web: _endpointUrlForTask, _ollamaUnloadCommand)

    static func looksOllama(_ t: RunningCookbookTask, _ output: String) -> Bool {
        let fields = t.payload["_fields"]?["backend"]?.stringValue ?? ""
        let hay = "\(t.payload["backend"]?.stringValue ?? "") \(t.command) \(fields) \(output)"
        return hay.contains(/(?i)\bollama\b/) || hay.contains(/(?i)Ollama API ready on port\s+\d+/)
    }

    static func ollamaBase(_ t: RunningCookbookTask, _ output: String) -> String {
        if let m = output.firstMatch(of: /(?i)Ollama API ready on port\s+\d+:\s*(http:\/\/\S+)/) {
            return String(m.1).replacing(/\/+$/, with: "")
        }
        let host = t.command.firstMatch(of: /OLLAMA_HOST=(\S+)/).map { String($0.1) } ?? ""
        let port = host.firstMatch(of: /:(\d+)$/).map { String($0.1) } ?? "11434"
        return "http://127.0.0.1:\(port)"
    }

    /// The `/v1` base URL the serve task's endpoint was registered under.
    public static func endpointURL(_ t: RunningCookbookTask, output: String) -> String {
        if looksOllama(t, output) { return ollamaBase(t, output) + "/v1" }
        let host = t.remoteHost.isEmpty || t.remoteHost == "local"
            ? "localhost" : String(t.remoteHost.split(separator: "@").last ?? "")
        return "http://\(host):\(port(t) ?? "8000")/v1"
    }

    public static func port(_ t: RunningCookbookTask) -> String? {
        t.command.firstMatch(of: /--port[=\s]+(\d+)/).map { String($0.1) }
    }

    /// Asks Ollama to drop the model from memory; nil for non-Ollama tasks.
    public static func ollamaUnload(_ t: RunningCookbookTask, output: String) -> String? {
        guard looksOllama(t, output) else { return nil }
        let model = (t.payload["model"]?.stringValue ?? t.payload["repo_id"]?.stringValue ?? t.name)
            .trimmingCharacters(in: .whitespaces)
        guard !model.isEmpty else { return nil }
        let body = #"{"model":"\#(model.replacing("\"", with: "\\\""))","prompt":"","keep_alive":0,"stream":false}"#
        return posix(t, "curl -sf -X POST \(shQuote(ollamaBase(t, output) + "/api/generate")) -H 'Content-Type: application/json' -d \(shQuote(body)) >/dev/null 2>&1 || true")
    }

    /// `env_prefix` for relaunching a serve with the venv/conda env it used.
    public static func envPrefix(_ t: RunningCookbookTask) -> String? {
        let kind = t.payload["_env"]?.stringValue ?? ""
        var path = t.payload["_envPath"]?.stringValue ?? ""
        guard !path.isEmpty else { return nil }
        if kind == "conda" {
            return isWindows(t) ? "conda activate \(path)" : #"eval "$(conda shell.bash hook)" && conda activate "# + path
        }
        guard kind == "venv" else { return nil }
        if isWindows(t) {
            return "& " + (path.hasSuffix("\\Scripts\\Activate.ps1") ? path : path + "\\Scripts\\Activate.ps1")
        }
        path = path.replacing(/\/+$/, with: "")
            .replacing(/(?i)\/bin\/(?:activate|python(?:3(?:\.\d+)?)?|vllm|pip3?)$/, with: "")
        return "source " + (path.hasSuffix("/bin/activate") ? path : path + "/bin/activate")
    }
}

// MARK: - Display rules (web: _taskBadge, _canClearTask, _pollBackgroundStatus, _buildCrashReport)

public enum RunningTaskRules {
    public enum Tone: Sendable { case active, downloading, warn, error, done, neutral }

    static func isPip(_ t: RunningCookbookTask) -> Bool {
        t.repoID.hasPrefix("pip-") || t.command.contains(/python3? -m pip\b/)
    }

    static func serveLooksReady(_ out: String) -> Bool {
        out.contains(/(?i)Application startup complete/) || out.contains(/(?i)Ollama API ready on port\s+\d+/)
            || out.contains(/(?i)(?:GET|POST)\s+\/\S*\s+HTTP\/[\d.]+"\s*2\d\d/)
    }

    static func depInstallSucceeded(_ out: String) -> Bool {
        if let m = out.firstMatch(of: /=== Process exited with code (-?\d+) ===/) { return m.1 == "0" }
        return out.contains(/\b(?:Successfully installed|Requirement already satisfied)\b/)
            && !out.contains(/\bERROR\b|No matching distribution|Could not find a version|Traceback \(most recent call last\)/)
    }

    /// A "finished" download whose output still shows an in-flight shard.
    public static func downloadLooksActive(_ t: RunningCookbookTask, output: String) -> Bool {
        guard t.type == "download", !output.isEmpty,
              !output.contains("DOWNLOAD_OK"), !output.contains("DOWNLOAD_FAILED") else { return false }
        return output.contains(/(?i)model-\d+-of-\d+\.[a-z]+:\s+(?!100%)\d+%/)
            || output.contains(/(?i)Downloading\s+'[^']+'\s+to\s+'[^']*\.incomplete'/)
    }

    /// The persisted status reconciled with the live tmux status.
    public static func status(_ t: RunningCookbookTask, live: RunningTaskStatus?) -> String {
        var status = t.status
        let out = t.output + "\n" + (live?.outputTail ?? "")
        if let live {
            let depDone = t.payload["_dep"] != nil && t.payload["_dep"] != .null && t.payload["_dep"] != .bool(false)
                && depInstallSucceeded(out)
            let dlDone = t.type == "download" && out.contains("DOWNLOAD_OK")
            if depDone || dlDone { status = "done" }
            else if t.type == "serve", live.status == "ready" || serveLooksReady(out) { status = "ready" }
            else {
                switch live.status {
                case "completed": status = "done"
                case "error": status = "error"
                case "stopped": status = t.type == "download" ? "crashed" : "stopped"
                case "running", "ready": status = live.status
                default: break
                }
            }
        }
        if isPip(t), status != "done", status != "running",
           out.contains(/(?i)Successfully installed|Requirement already (?:satisfied|up-to-date)/),
           !String(out.suffix(1024)).contains(/error:|ERROR:/) {
            return "done"
        }
        if t.type == "serve", status == "done", !serveLooksReady(out) { return "error" }
        return status
    }

    /// Badge text + tone. A coming-up serve shows its phase ("loading 45%"),
    /// a download its percentage; "error" reads as "stopped" like the web.
    public static func badge(type: String, status: String, progress: String) -> (text: String, tone: Tone) {
        if type == "download", status == "running" {
            let raw = progress.trimmingCharacters(in: .whitespaces)
            if let m = raw.firstMatch(of: /\d+%/) { return (String(m.0), .downloading) }
            let generic = raw.isEmpty || raw.contains(/(?i)^(?:Downloading|Fetching|Resuming)\s+'[^']+'\s+to\s+'/)
                || raw.contains(/(?i)^Downloading\s*\(incomplete\b/)
            return (generic ? "downloading" : raw, .downloading)
        }
        if type == "serve", status == "running", !progress.isEmpty { return (progress, .active) }
        switch status {
        case "running", "ready": return (status, .active)
        case "done", "completed": return (type == "download" ? "finished" : status, .done)
        case "error": return ("stopped", .warn)
        case "stopped", "queued": return (status, .warn)
        case "crashed", "failed": return (status, .error)
        default: return (status, .neutral)
        }
    }

    public static func canClear(_ t: RunningCookbookTask, status: String, output: String) -> Bool {
        if status == "running" || status == "ready" { return false }
        if downloadLooksActive(t, output: output) { return false }
        return ["done", "completed", "stopped", "error", "crashed", "failed"].contains(status)
    }

    public static func isLive(_ status: String) -> Bool {
        ["running", "ready", "loading", "warming", "starting", "queued"].contains(status)
    }

    /// "uptime: 3m 07s" / "downloading: 1h 02m · ETA 4m 10s".
    public static func uptime(type: String, since start: Date, now: Date, pct: Int?) -> String {
        let secs = max(0, Int(now.timeIntervalSince(start)))
        func fmt(_ s: Int, short: Bool) -> String {
            let h = s / 3600, m = (s % 3600) / 60, r = s % 60
            if h > 0 { return "\(h)h \(String(format: "%02d", m))m" }
            return short && m == 0 ? "\(r)s" : "\(m)m \(String(format: "%02d", r))s"
        }
        var text = "\(type == "download" ? "downloading" : "uptime"): \(fmt(secs, short: false))"
        if type == "download", let pct, pct >= 3, pct < 100, secs > 5 {
            text += " · ETA \(fmt(max(0, Int((Double(secs) * 100 / Double(pct)).rounded()) - secs), short: true))"
        }
        return text
    }

    /// Drops ANSI escape sequences (colour, cursor) and carriage-return redraws.
    public static func stripANSI(_ s: String) -> String {
        s.replacing(/\x1B\][^\x07\x1B]*(?:\x07|\x1B\\)/, with: "")
            .replacing(/\x1B\[[0-9;?]*[ -\/]*[@-~]/, with: "")
            .replacing(/\x1B[@-Z\\-_]/, with: "")
            .split(separator: "\n", omittingEmptySubsequences: false)
            .map { line in line.split(separator: "\r").last.map(String.init) ?? "" }
            .joined(separator: "\n")
    }

    public static func redact(_ text: String) -> String {
        text.replacing(/(?i)\b(Bearer\s+)[A-Za-z0-9._~+\/=-]{12,}/) { "\($0.1)[redacted]" }
            .replacing(/\bhf_[A-Za-z0-9]{16,}\b/, with: "[redacted-hf-token]")
            .replacing(/\bsk-[A-Za-z0-9_-]{16,}\b/, with: "[redacted-api-key]")
            .replacing(/\bxox[baprs]-[A-Za-z0-9-]{16,}\b/, with: "[redacted-slack-token]")
            .replacing(/\bAIza[0-9A-Za-z_-]{20,}\b/, with: "[redacted-google-key]")
            .replacing(/(?i)\b((?:HF_TOKEN|HUGGING_FACE_HUB_TOKEN|OPENAI_API_KEY|ANTHROPIC_API_KEY|BRAVE_API_KEY|TAVILY_API_KEY|SERPER_API_KEY|GOOGLE_API_KEY|API_KEY|TOKEN|PASSWORD)\s*=\s*)(['"]?)[^\s'"\\]+/) { "\($0.1)\($0.2)[redacted]" }
            .replacing(/(?i)\b(--(?:api-key|token|hf-token|password)\s+)\S+/) { "\($0.1)[redacted]" }
    }

    /// Markdown crash report for ⋮ → Copy crash report.
    public static func crashReport(_ t: RunningCookbookTask, status: String, output: String, diagnosis: String?) -> String {
        func fence(_ s: String) -> String { s.replacing("```", with: "` ` `") }
        let clean = redact(output).trimmingCharacters(in: .whitespacesAndNewlines)
        let tail = clean.isEmpty ? "(no captured output)"
            : clean.split(separator: "\n", omittingEmptySubsequences: false).suffix(160).joined(separator: "\n")
        var r = ["## Odysseus Cookbook crash report", "", "Please review this report for secrets before posting it publicly.", "",
                 "### Task", "- ID: `\(t.sessionId)`", "- Type: `\(t.type)`", "- Status: `\(status)`",
                 "- Model/repo: `\(t.repoID)`",
                 "- Host: `\(t.remoteHost.isEmpty ? "local" : t.remoteHost + (t.sshPort.isEmpty ? "" : ":\(t.sshPort)"))`"]
        if !t.platform.isEmpty { r.append("- Platform: `\(t.platform)`") }
        if let ts = t.ts {
            r.append("- Started: `\(Date(timeIntervalSince1970: ts / 1000).ISO8601Format(.iso8601.year().month().day().time(includingFractionalSeconds: true)))`")
        }
        if let port = RunningTmux.port(t) { r.append("- Port: `\(port)`") }
        if let diagnosis { r.append("- Diagnosis: \(diagnosis)") }
        let cmd = redact(t.command)
        if !cmd.isEmpty { r += ["", "### Command", "```bash", fence(cmd), "```"] }
        r += ["", "### Last captured output", "```text", fence(tail), "```"]
        return r.joined(separator: "\n")
    }
}
