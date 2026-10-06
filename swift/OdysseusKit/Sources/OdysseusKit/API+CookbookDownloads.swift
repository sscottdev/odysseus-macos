import Foundation

// Cookbook → Downloads (web: static/js/cookbook.js direct-download input,
// static/js/cookbookDownload.js, cookbookRunning.js task tracking, cookbookServe.js
// cached-model delete; routes/cookbook_routes.py /api/model/download,
// /api/model/cached, /api/cookbook/hf-gguf-files, /api/cookbook/tasks/status,
// /api/cookbook/state).

/// Namespace so the cookbook areas porting in parallel never collide on type names.
public enum CookbookDownloads {
    /// A reply with `ok: false`; the message is the server's own.
    public struct Failure: LocalizedError, Sendable {
        public var message: String
        public init(message: String) { self.message = message }
        public var errorDescription: String? { message }
    }

    /// One entry of `/api/model/cached`.
    public struct CachedModel: Decodable, Sendable, Hashable, Identifiable {
        public var repoId: String
        public var size: String
        public var nbFiles: Int?
        public var hasIncomplete: Bool?
        public var path: String?
        public var isDiffusion: Bool?
        public var isVideo: Bool?
        public var isAdapter: Bool?
        public var isLocalDir: Bool?
        public var isGguf: Bool?
        public var isOllama: Bool?
        public var backend: String?

        public var id: String { repoId + "|" + (path ?? "") }
        public var ollama: Bool { isOllama == true || backend == "ollama" }
        /// The server only sends a formatted size ("1.5 GB", "300 MB").
        public var sizeBytes: Double { CookbookDownloads.bytes(fromSize: size) }
    }

    public struct CachedReply: Decodable, Sendable {
        public var models: [CachedModel]
        public var host: String?
        public var error: String?
    }

    /// One entry of `/api/cookbook/tasks/status`.
    public struct TaskStatus: Decodable, Sendable, Hashable {
        public var sessionId: String
        public var type: String?
        public var model: String?
        public var status: String
        public var progress: String?
        public var outputTail: String?
        public var exitCode: Int?
        public var diagnosis: JSONValue?

        public var diagnosisMessage: String? { diagnosis?.objectValue?["message"]?.stringValue }
    }

    /// A configured server from cookbook state `env.servers` (empty host = this machine).
    public struct Server: Sendable, Hashable, Identifiable {
        public var host: String
        public var name: String
        public var port: String
        public var platform: String
        public var downloadDir: String
        public var modelDirs: [String]
        public var env: String
        public var envPath: String

        public static let local = Server(host: "", name: "", port: "", platform: "", downloadDir: "",
                                         modelDirs: [], env: "", envPath: "")
        public var id: String { host }
        public var label: String { host.isEmpty ? "Local" : (name.isEmpty ? host : name) }
        /// Same selection key as `CookbookServer.key` (web `_serverKey`).
        public var key: String { CookbookServer(name: name, host: host, port: port, envPath: envPath, platform: platform).key }
    }

    /// A GGUF quant offered by the picker (web: _scanGgufRepo).
    public struct QuantOption: Sendable, Hashable, Identifiable {
        public var quant: String
        public var include: String
        public var count: Int
        public var id: String { include }
    }

    public struct Target: Sendable, Equatable {
        public var repo: String
        public var include: String?
        public var isOllama: Bool
        public init(repo: String, include: String?, isOllama: Bool) { self.repo = repo; self.include = include; self.isOllama = isOllama }
    }

    public enum Parsed: Sendable, Equatable {
        case empty
        case invalid
        /// A `*gguf*` repo with no quant picked: the web refuses to pull the whole repo.
        case needsQuant(repo: String)
        case ready(Target)
    }

    // MARK: Input parsing (static/js/cookbook.js triggerDownload & helpers)

    static func re(_ pattern: String) -> Regex<AnyRegexOutput> {
        (try! Regex(pattern)).ignoresCase()
    }

    static func replacing(_ s: String, _ pattern: String) -> String {
        s.replacing(re(pattern), maxReplacements: 1, with: { _ in "" })
    }

    static func group(_ m: Regex<AnyRegexOutput>.Match, _ i: Int) -> String {
        m.output[i].substring.map(String.init) ?? ""
    }

    /// Accepts `org/repo`, HF URLs (incl. blob/resolve file links), `hf download …`, `hf://`, `hf.co/`.
    public static func stripHFURL(_ input: String) -> String {
        var repo = input.trimmingCharacters(in: .whitespacesAndNewlines)
        repo = replacing(repo, #"^(?:huggingface-cli|hf-cli|hf)\s+(?:download|d)\s+"#)
        repo = replacing(repo, #"^(?:hf|huggingface)://"#)
        if repo.hasPrefix("hf.co/") { repo.removeFirst(6) }
        if let m = repo.firstMatch(of: re(#"^https?://huggingface\.co/([^/]+/[^/?#]+)/(?:blob|resolve)/[^/?#]+/([^?#]+)"#)) {
            return group(m, 1) + "/" + group(m, 2)
        }
        if let m = repo.firstMatch(of: re(#"^https?://huggingface\.co/([^/]+/[^/?#]+(?::[^/?#\s]+)?)"#)) {
            repo = group(m, 1)
        }
        return repo
    }

    /// Ollama library names like `qwen2.5:14b` (no slash, has a tag).
    public static func ollamaName(_ raw: String) -> String? {
        let s = raw.hasPrefix("library/") ? String(raw.dropFirst(8)) : raw
        return s.wholeMatch(of: re(#"[A-Za-z0-9][A-Za-z0-9._-]{0,200}:[A-Za-z0-9][A-Za-z0-9._-]{0,200}"#)) != nil ? s : nil
    }

    /// `org/repo/path/file.gguf` → repo + exact file include.
    static func splitRepoFile(_ raw: String) -> (repo: String, include: String)? {
        let parts = raw.split(separator: "/", omittingEmptySubsequences: false).map(String.init)
        guard parts.count >= 3, let file = parts.last,
              file.firstMatch(of: re(#"\.(gguf|safetensors|bin|pt|pth|onnx|mlx)(\?[^?]*)?$"#)) != nil else { return nil }
        return (parts[0...1].joined(separator: "/"), String(file.split(separator: "?", maxSplits: 1)[0]))
    }

    /// `org/repo:Q4_K_M` → repo + `*Q4_K_M*`.
    static func splitRepoTag(_ raw: String) -> (repo: String, include: String?) {
        guard let m = raw.wholeMatch(of: re(#"([^\s/:]+/[^\s/:]+):([^\s/]+)"#)) else { return (raw, nil) }
        return (group(m, 1), "*\(group(m, 2))*")
    }

    static func isRepoID(_ s: String) -> Bool { s.wholeMatch(of: re(#"[^\s/]+/[^\s/]+"#)) != nil }

    /// The plain `org/repo` worth scanning for GGUF quants, or nil (Ollama, file path, tag, junk).
    public static func scannableRepo(_ raw: String) -> String? {
        let s = stripHFURL(raw)
        guard ollamaName(s) == nil, splitRepoFile(s) == nil else { return nil }
        let split = splitRepoTag(s)
        return split.include == nil && isRepoID(split.repo) ? split.repo : nil
    }

    /// What the Download button would fetch. `picked` is the GGUF picker's include for `pickedRepo`.
    public static func parse(_ raw: String, picked: String? = nil, pickedRepo: String? = nil) -> Parsed {
        let s = stripHFURL(raw)
        if s.isEmpty { return .empty }
        if let name = ollamaName(s) { return .ready(Target(repo: name, include: nil, isOllama: true)) }
        let file = splitRepoFile(s)
        let (repo, auto) = file.map { ($0.repo, Optional($0.include)) } ?? splitRepoTag(s)
        guard isRepoID(repo) else { return .invalid }
        if let auto { return .ready(Target(repo: repo, include: auto, isOllama: false)) }
        let pick = (pickedRepo == repo ? picked : nil).flatMap { $0.isEmpty ? nil : $0 }
        if pick == nil, repo.firstMatch(of: re(#"\bgguf\b"#)) != nil { return .needsQuant(repo: repo) }
        return .ready(Target(repo: repo, include: pick, isOllama: false))
    }

    /// Quant label of a GGUF path, e.g. `Q4_K_M/model-Q4_K_M-00001-of-00002.gguf` → `Q4_K_M`.
    public static func ggufQuant(fromPath path: String) -> String {
        let clean = String(path.split(separator: "?", maxSplits: 1, omittingEmptySubsequences: false).first ?? "")
        let parts = clean.split(separator: "/").map(String.init)
        let dir = parts.count > 1 ? parts[0] : ""
        let file = parts.last ?? clean
        if let m = dir.wholeMatch(of: re(#"I?Q\d(?:_[A-Z0-9]+){0,3}|UD-[A-Z0-9_]+"#)) { return String(m.0).uppercased() }
        if let m = file.firstMatch(of: re(#"(?:^|[-_./])((?:I?Q\d(?:_[A-Z0-9]+){0,3})|(?:UD-[A-Z0-9_]+))(?=(?:[-_.]|\.gguf|$))"#)) {
            return group(m, 1).uppercased()
        }
        return ""
    }

    /// Groups a repo's files into quant choices, smallest bit-width first.
    public static func quantOptions(files: [String]) -> [QuantOption] {
        let ggufs = files.filter { $0.lowercased().hasSuffix(".gguf") }
        var byQuant: [String: [String]] = [:]
        for f in ggufs { let q = ggufQuant(fromPath: f); if !q.isEmpty { byQuant[q, default: []].append(f) } }
        func rank(_ q: String) -> Int { q.firstMatch(of: re(#"^I?Q(\d)"#)).flatMap { Int(group($0, 1)) } ?? 99 }
        return byQuant.keys.sorted { (rank($0), $0) < (rank($1), $1) }.map { q in
            let matches = byQuant[q]!
            let dirs = Set(matches.map { $0.contains("/") ? $0.split(separator: "/").dropLast().joined(separator: "/") : "" })
            let include = dirs.count == 1 ? "\(dirs.first!.isEmpty ? "" : dirs.first! + "/")*\(q)*.gguf" : "*\(q)*.gguf"
            return QuantOption(quant: q, include: include, count: matches.count)
        }
    }

    /// Task name the web shows: `model-name · Q4_K_M`.
    public static func displayName(_ target: Target) -> String {
        let short = target.repo.split(separator: "/").last.map(String.init) ?? target.repo
        guard let include = target.include else { return short }
        let bare = include.replacingOccurrences(of: "*", with: "")
        let quant = ggufQuant(fromPath: bare)
        return "\(short) · \(quant.isEmpty ? replacing(bare, #"\.gguf$"#) : quant)"
    }

    // MARK: Payloads and shell commands

    /// Body for `POST /api/model/download` (web: triggerDownload → _retryDownload).
    /// Remote servers get their env prefix from the backend; local uses `env`/`envPath`.
    public static func payload(_ target: Target, server: Server) -> [String: JSONValue] {
        var p: [String: JSONValue] = ["repo_id": .string(target.repo), "disable_hf_transfer": .bool(true)]
        if target.isOllama { p["backend"] = .string("ollama") }
        if let include = target.include { p["include"] = .string(include) }
        if !server.platform.isEmpty { p["platform"] = .string(server.platform) }
        if !server.downloadDir.isEmpty, !target.isOllama { p["local_dir"] = .string(server.downloadDir) }
        if server.host.isEmpty {
            let path = server.envPath
            if server.env == "venv", !path.isEmpty {
                p["env_prefix"] = .string("source " + shq(path.hasSuffix("/bin/activate") ? path : path + "/bin/activate"))
            } else if server.env == "conda", !path.isEmpty {
                p["env_prefix"] = .string(#"eval "$(conda shell.bash hook)" && conda activate "# + shq(path))
            }
        } else {
            p["remote_host"] = .string(server.host)
            if !server.port.isEmpty { p["ssh_port"] = .string(server.port) }
            if !server.name.isEmpty { p["remote_server_name"] = .string(server.name) }
        }
        return p
    }

    static func shq(_ s: String) -> String { "'" + s.replacingOccurrences(of: "'", with: #"'\''"#) + "'" }

    static func ssh(_ host: String, _ port: String, _ cmd: String) -> String {
        host.isEmpty ? cmd : "ssh \(port.isEmpty || port == "22" ? "" : "-p \(port) ")\(host) \(shq(cmd))"
    }

    /// Ctrl-C then kill the download's tmux session (web: _tmuxGracefulKill). Nil on Windows hosts.
    public static func cancelCommand(sessionId: String, host: String, port: String, platform: String) -> String? {
        guard platform != "windows" else { return nil }
        let sid = shq(sessionId)
        let path = host.isEmpty ? "" : #"PATH="$HOME/.local/bin:$HOME/bin:/opt/homebrew/bin:/usr/local/bin:$PATH"; "#
        return ssh(host, port, "\(path)tmux send-keys -t \(sid) C-c 2>/dev/null; sleep 2; tmux kill-session -t \(sid) 2>/dev/null")
    }

    /// Removes a cached model from disk (web: _deleteCachedModel; Ollama models via `ollama rm`).
    public static func deleteCommand(_ m: CachedModel, host: String, port: String, platform: String) -> String? {
        guard platform != "windows" else { return nil }
        if m.ollama { return ssh(host, port, "ollama rm \(shq(m.repoId))") }
        let path = m.path ?? ""
        let target: String
        if path.isEmpty {
            target = #""$HOME/.cache/huggingface/hub/models--"# + m.repoId.replacingOccurrences(of: "/", with: "--") + "\""
        } else if m.isLocalDir == true {
            target = shq("\(path)/\(m.repoId)")
        } else {
            target = shq("\(path)/models--\(m.repoId.replacingOccurrences(of: "/", with: "--"))")
        }
        return ssh(host, port, "rm -rf \(target)")
    }

    // MARK: Formatting

    static func bytes(fromSize size: String) -> Double {
        let parts = size.split(separator: " ")
        guard let n = parts.first.flatMap({ Double($0) }) else { return 0 }
        switch parts.dropFirst().first?.uppercased() {
        case "TB": return n * pow(1024, 4)
        case "GB": return n * pow(1024, 3)
        case "MB": return n * pow(1024, 2)
        case "KB": return n * 1024
        default: return n
        }
    }

    public static func formatBytes(_ bytes: Double) -> String {
        bytes >= pow(1024, 3) ? String(format: "%.1f GB", bytes / pow(1024, 3)) : String(format: "%.0f MB", bytes / pow(1024, 2))
    }

    /// Last percentage in an HF/tqdm progress line, 0...1.
    public static func fraction(fromProgress text: String) -> Double? {
        guard let m = text.matches(of: re(#"(\d{1,3}(?:\.\d+)?)%"#)).last, let v = Double(group(m, 1)) else { return nil }
        return min(v, 100) / 100
    }

    /// Servers from cookbook state; always includes Local first.
    public static func servers(fromState state: [String: JSONValue]) -> [Server] {
        let env = state["env"]?.objectValue ?? [:]
        func str(_ o: [String: JSONValue], _ k: String) -> String {
            if let s = o[k]?.stringValue { return s }
            if let d = o[k]?.doubleValue { return String(Int(d)) }
            return ""
        }
        var local = Server(host: "", name: "", port: "", platform: "", downloadDir: "", modelDirs: [],
                           env: str(env, "env"), envPath: str(env, "envPath"))
        var remotes: [Server] = []
        for raw in env["servers"]?.arrayValue ?? [] {
            guard let o = raw.objectValue else { continue }
            let host = str(o, "host")
            let dirs = (o["modelDirs"]?.arrayValue?.compactMap(\.stringValue) ?? []) + [str(o, "modelDir")].filter { !$0.isEmpty }
            let s = Server(host: host.lowercased() == "local" ? "" : host, name: str(o, "name"), port: str(o, "port"),
                           platform: str(o, "platform"), downloadDir: str(o, "downloadDir"),
                           modelDirs: dirs.reduce(into: []) { if !$0.contains($1) { $0.append($1) } },
                           env: str(o, "env"), envPath: str(o, "envPath"))
            if s.host.isEmpty {
                local = Server(host: "", name: "", port: "", platform: s.platform, downloadDir: s.downloadDir,
                               modelDirs: s.modelDirs, env: s.env.isEmpty ? local.env : s.env,
                               envPath: s.envPath.isEmpty ? local.envPath : s.envPath)
            } else if !remotes.contains(where: { $0.host == s.host }) {
                remotes.append(s)
            }
        }
        return [local] + remotes
    }
}

extension OdysseusClient {
    /// `GET /api/model/cached` for a server (model dirs as the web sends them).
    public func downloadsCachedModels(server: CookbookDownloads.Server) async throws -> CookbookDownloads.CachedReply {
        var q: [String: String] = [:]
        if !server.host.isEmpty {
            q["host"] = server.host
            if !server.port.isEmpty { q["ssh_port"] = server.port }
            if !server.platform.isEmpty { q["platform"] = server.platform }
        }
        if !server.modelDirs.isEmpty { q["model_dir"] = server.modelDirs.joined(separator: ",") }
        return try await getJSON("api/model/cached", query: q)
    }

    /// GGUF filenames in a HuggingFace repo; throws the server's message when the scan fails.
    public func downloadsGGUFFiles(repo: String) async throws -> [String] {
        struct Reply: Decodable { var ok: Bool; var files: [String]?; var error: String? }
        let r: Reply = try await getJSON("api/cookbook/hf-gguf-files", query: ["repo_id": repo])
        guard r.ok else { throw CookbookDownloads.Failure(message: r.error ?? "scan failed") }
        return r.files ?? []
    }

    /// Starts a download in a tmux session; returns its session id.
    public func downloadsStart(_ payload: [String: JSONValue]) async throws -> String {
        struct Reply: Decodable { var ok: Bool; var sessionId: String?; var error: String? }
        var req = request("api/model/download", method: "POST")
        req.setValue("application/json", forHTTPHeaderField: "Content-Type")
        req.httpBody = try JSONEncoder().encode(payload)  // keys are already snake_case
        let r: Reply = try await send(req)
        guard r.ok, let sid = r.sessionId else {
            throw CookbookDownloads.Failure(message: "Download failed: " + (r.error ?? "no session"))
        }
        return sid
    }

    public func downloadsTaskStatus() async throws -> [CookbookDownloads.TaskStatus] {
        struct Reply: Decodable { var tasks: [CookbookDownloads.TaskStatus] }
        let r: Reply = try await getJSON("api/cookbook/tasks/status")
        return r.tasks
    }

    /// Cookbook state, keys verbatim (it mixes camelCase and snake_case, so no key conversion).
    public func downloadsState() async throws -> [String: JSONValue] {
        let (data, _) = try await raw(request("api/cookbook/state"), check: true)
        return try JSONDecoder().decode([String: JSONValue].self, from: data)
    }

    /// Read-modify-write of the state's task list (same as src/tools/cookbook.py does for the agent).
    /// `mutate` also gets the tombstone map so removals don't come back on the next sync.
    public func downloadsUpdateTasks(_ mutate: @Sendable (inout [JSONValue], inout [String: JSONValue]) -> Void) async throws {
        var state = try await downloadsState()
        var tasks = state["tasks"]?.arrayValue ?? []
        var removed = state["removedTasks"]?.objectValue ?? [:]
        mutate(&tasks, &removed)
        state["tasks"] = .array(tasks)
        state["removedTasks"] = .object(removed)
        var req = request("api/cookbook/state", method: "POST")
        req.setValue("application/json", forHTTPHeaderField: "Content-Type")
        req.httpBody = try JSONEncoder().encode(state)
        _ = try await raw(req, check: true)
    }

    /// `POST /api/shell/exec`; returns the exit code.
    @discardableResult
    public func downloadsShell(_ command: String, timeout: Int? = nil) async throws -> Int {
        struct Body: Encodable { var command: String; var timeout: Int? }
        struct Reply: Decodable { var exitCode: Int? }
        let r: Reply = try await sendJSON("api/shell/exec", body: Body(command: command, timeout: timeout))
        return r.exitCode ?? 0
    }
}
