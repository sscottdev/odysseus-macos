import Foundation

// Cookbook → Serve: the cached-model list, the serve form's launch-command
// builder (a port of static/js/cookbook.js `_buildServeCmd` and the
// cookbookServe.js helpers around it), and the serve/stop/status routes.

// MARK: - Cached models (GET /api/model/cached)

public struct CachedModelScan: Decodable, Sendable {
    public var models: [CachedModel]
    public var host: String?
    public var error: String?
}

public struct CachedModel: Decodable, Sendable, Identifiable, Hashable {
    public var repoId: String
    public var size: String?
    public var sizeBytes: Double?
    public var status: String?
    public var path: String?
    public var mtime: Double?
    public var quant: String?
    public var backend: String?
    public var isOllama: Bool?
    public var isDiffusion: Bool?
    public var isVideo: Bool?
    public var isAdapter: Bool?
    public var isGguf: Bool?
    public var isLocalDir: Bool?
    public var hasIncomplete: Bool?
    public var ggufFiles: [GGUFFile]?

    public var id: String { repoId }
    public var shortName: String { repoId.split(separator: "/").last.map(String.init) ?? repoId }

    /// GGUF artifacts that can be served (projectors excluded when a model file exists).
    public var runnableGGUFs: [GGUFFile] {
        let files = ggufFiles ?? []
        let primary = files.filter { ($0.role ?? "model") == "model" }
        return primary.isEmpty ? files : primary
    }

    /// mmproj / CLIP projector files, for llama.cpp vision.
    public var projectorGGUFs: [GGUFFile] {
        (ggufFiles ?? [])
            .filter { $0.role == "projector" || $0.relPath.lowercased().split(separator: "/").last?.hasPrefix("mmproj") == true }
            .sorted { $0.relPath < $1.relPath }
    }

    /// Web `_renderCachedModelsData` type tag.
    public var tag: String {
        let n = repoId.lowercased()
        if backend == "ollama" || isOllama == true { return "llm" }
        if isDiffusion == true || isVideo == true || n.contains(/(?:^|[-_\/])(diffusion|image)(?:[-_\/]|$)/) { return "image" }
        if n.contains(/whisper|stt|asr/) { return "stt" }
        if n.contains(/tts|cosyvoice|parler/) { return "tts" }
        if n.contains(/embed|bge|minilm|e5-/) { return "embedding" }
        if n.contains(/lora|adapter/) { return "lora" }
        return "llm"
    }
}

public struct GGUFFile: Decodable, Sendable, Hashable {
    public var relPath: String
    public var name: String?
    public var sizeBytes: Double?
    public var quant: String?
    public var parts: Int?
    public var role: String?

    /// Web `_ggufFileLabel`: "Q4_K_M model.gguf (4.1 GB)".
    public var label: String {
        let base = (name ?? relPath).split(separator: "/").last.map(String.init) ?? relPath
        var extras: [String] = []
        if let s = sizeBytes, s > 0 {
            extras.append(s >= 1_073_741_824 ? String(format: "%.1f GB", s / 1_073_741_824) : "\(Int((s / 1_048_576).rounded())) MB")
        }
        if let parts, parts > 1 { extras.append("\(parts) parts") }
        let quantPart = quant.map { "\($0) " } ?? ""
        let rolePart = role.map { $0 == "model" ? "" : " \($0)" } ?? ""
        return quantPart + base + (extras.isEmpty ? "" : " (\(extras.joined(separator: ", ")))") + rolePart
    }
}

// MARK: - Serve routes

/// Body of POST /api/model/serve (routes/cookbook_helpers.py `ServeRequest`).
public struct ServeRequest: Encodable, Sendable, Equatable {
    public var repoId: String
    public var cmd: String
    public var remoteHost: String?
    public var sshPort: String?
    public var envPrefix: String?
    public var hfToken: String?
    public var gpus: String?
    public var platform: String?

    public init(repoId: String, cmd: String, remoteHost: String? = nil, sshPort: String? = nil,
                envPrefix: String? = nil, hfToken: String? = nil, gpus: String? = nil, platform: String? = nil) {
        self.repoId = repoId; self.cmd = cmd; self.remoteHost = remoteHost; self.sshPort = sshPort
        self.envPrefix = envPrefix; self.hfToken = hfToken; self.gpus = gpus; self.platform = platform
    }
}

/// `{ok, session_id, remote, endpoint_id}` or `{ok: false, error}`.
public struct ServeResult: Decodable, Sendable {
    public var ok: Bool
    public var sessionId: String?
    public var remote: String?
    public var endpointId: String?
    public var error: String?
}

/// One row of GET /api/cookbook/tasks/status.
public struct CookbookTaskStatus: Decodable, Sendable, Identifiable {
    public struct Diagnosis: Decodable, Sendable { public var message: String? }
    public var sessionId: String
    public var type: String?
    public var model: String?
    public var status: String?
    public var phase: String?
    public var diagnosis: Diagnosis?
    public var outputTail: String?
    public var exitCode: Int?
    public var tps: Double?
    public var reqs: Int?
    public var remote: String?
    public var id: String { sessionId }
}

/// GET /api/hwfit/system — only the accelerator backend matters here.
public struct ServeHardware: Decodable, Sendable {
    public var backend: String?
    public var gpuCount: Int?
}

/// GET /api/cookbook/gpus.
/// `GET /api/cookbook/gpus` (cookbook_routes.py `cookbook_gpus`).
public struct ServeGPUProbe: Decodable, Sendable, Equatable {
    public struct Process: Decodable, Sendable, Equatable, Identifiable {
        public var pid: Int?
        public var name: String?
        public var usedMb: Double?
        public var id: Int { pid ?? 0 }
    }
    public struct GPU: Decodable, Sendable, Equatable {
        public var index: Int?
        public var name: String?
        public var freeMb: Double?
        public var totalMb: Double?
        public var usedMb: Double?
        public var utilPct: Double?
        public var busy: Bool?
        public var processes: [Process]?
        public var gttUsedMb: Double?
        public var unifiedMemory: Bool?
    }
    public var ok: Bool?
    public var gpus: [GPU]?
    public var backend: String?
    public var source: String?
    public var error: String?

    public init(ok: Bool? = nil, gpus: [GPU]? = nil, error: String? = nil) { self.ok = ok; self.gpus = gpus; self.error = error }
}

struct ShellExecResult: Decodable, Sendable { var stdout: String?; var stderr: String?; var exitCode: Int? }

extension OdysseusClient {
    public func cachedModels(host: String = "", sshPort: String = "", platform: String = "",
                             modelDirs: [String] = []) async throws -> CachedModelScan {
        var q: [String: String] = [:]
        if !host.isEmpty {
            q["host"] = host
            if !sshPort.isEmpty { q["ssh_port"] = sshPort }
            if !platform.isEmpty { q["platform"] = platform }
        }
        if !modelDirs.isEmpty { q["model_dir"] = modelDirs.joined(separator: ",") }
        return try await getJSON("/api/model/cached", query: q)
    }

    /// Launches the server in tmux; the backend auto-registers an endpoint for it.
    public func serveModel(_ body: ServeRequest) async throws -> ServeResult {
        try await sendJSON("/api/model/serve", body: body)
    }

    public func cookbookTaskStatuses() async throws -> [CookbookTaskStatus] {
        struct Reply: Decodable { var tasks: [CookbookTaskStatus] }
        let reply: Reply = try await getJSON("/api/cookbook/tasks/status")
        return reply.tasks
    }

    public func serveHardware(host: String = "", sshPort: String = "") async throws -> ServeHardware {
        try await getJSON("/api/hwfit/system", query: Self.hostQuery(host, sshPort))
    }

    public func serveGPUs(host: String = "", sshPort: String = "") async throws -> ServeGPUProbe {
        try await getJSON("/api/cookbook/gpus", query: Self.hostQuery(host, sshPort))
    }

    /// Raw cookbook state (tasks, env.servers, serveState, serveFavorites…). Kept as
    /// JSON so a read-modify-write round-trips fields this area doesn't model.
    public func cookbookStateJSON() async throws -> JSONValue {
        try await getJSON("/api/cookbook/state")
    }

    /// Writes cookbook state back verbatim (camelCase keys preserved).
    public func saveCookbookStateJSON(_ state: JSONValue) async throws {
        var req = request("/api/cookbook/state", method: "POST")
        req.setValue("application/json", forHTTPHeaderField: "Content-Type")
        req.httpBody = try JSONEncoder().encode(state)
        _ = try await raw(req, check: true)
    }

    /// Stops a serve the way the web Running tab does: C-c, then kill the tmux session.
    public func stopServe(sessionId: String, host: String = "", sshPort: String = "") async throws {
        try await shellExec(ServeCommand.gracefulKill(sessionId: sessionId, host: host, sshPort: sshPort))
    }

    /// Drops the auto-registered endpoint so the model picker stops listing it.
    public func deleteServeEndpoint(id: String) async throws {
        try await call("/api/model-endpoints/\(id)", method: "DELETE")
    }

    @discardableResult
    func shellExec(_ command: String) async throws -> ShellExecResult {
        struct Body: Encodable { var command: String }
        return try await sendJSON("/api/shell/exec", body: Body(command: command))
    }

    private static func hostQuery(_ host: String, _ sshPort: String) -> [String: String] {
        var q: [String: String] = [:]
        if !host.isEmpty { q["host"] = host; if !sshPort.isEmpty { q["ssh_port"] = sshPort } }
        return q
    }
}

// MARK: - Serve form values

/// The serve form's fields, keyed like the web's `data-field` names so saved
/// state stays interchangeable with the browser's `serveState._byRepo`.
public struct ServeFields: Sendable, Equatable {
    public var text: [String: String] = [:]
    public var flags: Set<String> = []

    public init(text: [String: String] = [:], flags: Set<String> = []) { self.text = text; self.flags = flags }

    public subscript(_ key: String) -> String {
        get { text[key] ?? "" }
        set { text[key] = newValue }
    }

    public func on(_ key: String) -> Bool { flags.contains(key) }
    public mutating func set(_ key: String, _ value: Bool) { if value { flags.insert(key) } else { flags.remove(key) } }

    /// Trimmed value, or `fallback` when blank.
    func val(_ key: String, _ fallback: String = "") -> String {
        let v = self[key].trimmingCharacters(in: .whitespacesAndNewlines)
        return v.isEmpty ? fallback : v
    }

    /// Web-shaped object (`{port: "8000", trust_remote: true, …}`).
    public var json: JSONValue {
        var o: [String: JSONValue] = text.mapValues { .string($0) }
        for f in flags { o[f] = .bool(true) }
        return .object(o)
    }

    public init(json: JSONValue?) {
        for (k, v) in json?.objectValue ?? [:] {
            switch v {
            case .bool(let b): if b { flags.insert(k) }
            case .string(let s): text[k] = s
            case .number(let n): text[k] = n == n.rounded() ? String(Int(n)) : String(n)
            default: break
            }
        }
    }
}

/// Where the serve runs: local or a remote SSH server from cookbook settings.
public struct ServeTarget: Sendable, Equatable {
    public var host: String = ""
    public var sshPort: String = ""
    public var platform: String = ""   // "linux", "termux", "windows", "" (local default)
    /// hwfit `system.backend` for this target: cuda, rocm, vulkan, metal, cpu…
    public var hwBackend: String = ""
    public var isConda = false
    public init(host: String = "", sshPort: String = "", platform: String = "", hwBackend: String = "", isConda: Bool = false) {
        self.host = host; self.sshPort = sshPort; self.platform = platform; self.hwBackend = hwBackend; self.isConda = isConda
    }
    public var isWindows: Bool { platform == "windows" }
    public var isMetal: Bool { ["metal", "mps", "apple"].contains(hwBackend.lowercased()) }
}

// MARK: - Launch command builder

public enum ServeCommand {
    public static let backends: [(id: String, label: String)] = [
        ("vllm", "vLLM"), ("sglang", "SGLang"), ("llamacpp", "llama.cpp"), ("ollama", "Ollama"),
        ("mlx", "MLX"), ("mlx_image", "MLX Image"), ("diffusers", "Diffusers"),
    ]

    public static func label(_ backend: String) -> String { backends.first { $0.id == backend }?.label ?? backend }

    /// Web `_backendChoicesForTarget`.
    public static func backendChoices(for t: ServeTarget) -> [String] {
        if t.isWindows { return t.host.isEmpty ? ["llamacpp", "diffusers"] : ["llamacpp"] }
        if t.isMetal { return ["mlx", "mlx_image", "llamacpp", "ollama"] }
        return backends.map(\.id)
    }

    /// Web `_detectBackend`.
    public static func detectBackend(_ m: CachedModel, target t: ServeTarget) -> String {
        let name = m.repoId.trimmingCharacters(in: .whitespaces)
        let meta = (m.backend ?? "").lowercased()
        if m.backend == "ollama" || m.isOllama == true || meta.contains("ollama")
            || name.wholeMatch(of: /[A-Za-z0-9][A-Za-z0-9._-]*:[A-Za-z0-9][A-Za-z0-9._-]*/) != nil {
            return "ollama"
        }
        let q = (m.quant ?? "").uppercased()
        let nm = "\(m.repoId) \(m.path ?? "")".lowercased()
        let mlxName = nm.contains(/\bmlx\b|mlx-|_mlx/.wordBoundaryKind(.simple)) || q.hasPrefix("MLX")
        if m.isDiffusion == true { return mlxName || nm.contains("mlx-community/") ? "mlx_image" : "diffusers" }
        if mlxName { return "mlx" }
        let awq = q.contains(/^AWQ|^GPTQ|^NVFP4/)
            || ["FP8", "FP4", "MXFP4", "NF4", "INT4", "INT8", "W4A16", "W8A8", "W8A16"].contains(q)
            || nm.contains(/\b(awq|gptq|fp8|fp4|nvfp4|mxfp4|nf4|int4|int8|w4a16|w8a8|w8a16)\b/.wordBoundaryKind(.simple))
        if awq { return "vllm" }
        let gguf = m.isGguf == true || !(m.ggufFiles ?? []).filter { $0.relPath.lowercased().hasSuffix(".gguf") }.isEmpty
            || q.contains(/^Q[2-8]|^IQ/) || q == "GGUF" || nm.contains("gguf")
        if gguf || t.isWindows { return "llamacpp" }
        if t.isMetal { return "mlx" }
        if t.hwBackend.lowercased() == "rocm" { return "sglang" }
        return "vllm"
    }

    /// Web `_serveBackendWarning`: a format/engine mismatch that blocks the launch.
    public static func backendWarning(_ m: CachedModel, backend: String, fields: ServeFields, target: ServeTarget) -> (title: String, body: String)? {
        let q = (m.quant ?? "").uppercased()
        let n = "\(m.repoId) \(m.path ?? "")".lowercased()
        let awq = q.contains(/^AWQ|^GPTQ/) || q == "FP8" || n.contains(/\b(awq|gptq|fp8)\b/.wordBoundaryKind(.simple))
        let gguf = m.isGguf == true || !(m.ggufFiles ?? []).isEmpty || q.contains(/^Q[2-8]|^IQ/) || q == "GGUF" || n.contains("gguf")
        let gpuEngine = backend == "vllm" || backend == "sglang"
        if awq && (backend == "llamacpp" || backend == "ollama") {
            return ("AWQ needs vLLM or SGLang", "This model looks like AWQ/GPTQ/FP8 safetensors. llama.cpp and Ollama need GGUF files, so this backend cannot serve it. Choose vLLM/SGLang on a CUDA/ROCm GPU server, or download a GGUF version for llama.cpp/Ollama.")
        }
        if awq && (target.isMetal && gpuEngine || fields["llama_mode"] == "unified") {
            return ("AWQ is not a unified-memory path", "This model looks like AWQ/GPTQ/FP8 safetensors. AWQ is for vLLM/SGLang on CUDA/ROCm-style GPU servers, not unified-memory serving. For unified memory, download a GGUF model and use llama.cpp/Ollama.")
        }
        if gguf && gpuEngine {
            return ("GGUF needs llama.cpp or Ollama", "This model looks like GGUF. vLLM/SGLang expect HuggingFace safetensors-style repos. Choose llama.cpp/Ollama for GGUF, or download a safetensors model for vLLM/SGLang.")
        }
        return nil
    }

    // MARK: Model-family detection (cookbook.js)

    static func isStepFun(_ n: String) -> Bool {
        let n = n.lowercased()
        return ["stepfun", "step-3", "step3", "step_3"].contains { n.contains($0) }
    }

    public static func isMiniMaxM3(_ n: String) -> Bool {
        let n = n.lowercased()
        return n.contains("minimax") && n.contains(/\bm3\b/.wordBoundaryKind(.simple)) || n.contains("minimax-m3")
    }

    public static func isMiniMaxM2(_ n: String) -> Bool {
        let n = n.lowercased()
        return n.contains("minimax") && n.contains(/\bm2(?:\.\d+)?\b/.wordBoundaryKind(.simple))
    }

    /// Web `_detectReasoningParser`.
    public static func reasoningParser(_ model: String) -> String? {
        let n = model.lowercased()
        if isStepFun(n) { return "step3p5" }
        if n.contains("minimax") && n.contains(/\bm3\b/.wordBoundaryKind(.simple)) { return "minimax_m3" }
        if n.contains("minimax") && n.contains(/\bm2(?:\.\d)?\b/.wordBoundaryKind(.simple)) { return "minimax_m2" }
        if n.contains("deepseek") && n.contains(/\bv[-_]?4\b/.wordBoundaryKind(.simple)) { return "deepseek-v4" }
        if n.contains("deepseek") && (n.contains("r1") || n.contains("thinking")) { return "deepseek_r1" }
        if n.contains("qwen3") && !n.contains("coder") && !n.contains("instruct") { return "qwen3" }
        if n.contains("glm-4") || n.contains("glm-5") { return "glm45" }
        if n.contains("gpt-oss") { return "gpt_oss" }
        if n.contains("hunyuan") && n.contains("a13b") { return "hunyuan_a13b" }
        if n.contains("granite") && (n.contains("reason") || n.contains("think")) { return "granite" }
        if n.contains("internlm") { return "internlm" }
        return nil
    }

    /// Web `_detectToolParser`.
    public static func toolParser(_ model: String) -> String {
        let n = model.lowercased()
        if isStepFun(n) { return "step3p5" }
        if n.contains("qwen3") && n.contains("coder") { return "qwen3_coder" }
        if n.contains("qwen3") { return "qwen3_xml" }
        if n.contains("qwen") { return "hermes" }
        if n.contains("llama-4") || n.contains("llama4") { return "llama4_json" }
        if n.contains("llama") || n.contains("nemotron") { return "llama3_json" }
        if n.contains("mistral") || n.contains("mixtral") { return "mistral" }
        if n.contains("deepseek") && n.contains(/\bv[-_]?4\b/.wordBoundaryKind(.simple)) { return "deepseekv4" }
        if n.contains("deepseek") { return "deepseek_v3" }
        if n.contains("minimax") && n.contains(/\bm3\b/.wordBoundaryKind(.simple)) { return "minimax_m3" }
        if n.contains("minimax") && n.contains("m2") { return "minimax_m2" }
        if n.contains("minimax") { return "minimax" }
        if n.contains("gemma") { return "pythonic" }
        if n.contains("glm-4") { return "glm45" }
        if n.contains("internlm") { return "internlm" }
        if n.contains("granite") { return "granite" }
        return "hermes"
    }

    /// The parts of web `_detectModelOptimizations` the form uses: MoE env vars,
    /// a required KV dtype, and the speculative-decoding default.
    public struct Optimizations: Sendable, Equatable {
        public var envVars: [String] = []
        public var kvCacheDtype: String?
        public var specMethod: String?
        public var specTokens: Int?
        public var expertParallel = false
    }

    public static func optimizations(_ model: String) -> Optimizations {
        let n = model.lowercased()
        var o = Optimizations()
        let deepseekMoE = n.contains("deepseek") && n.contains(/\b(v[3-9]|v\d{2,}|r[1-9])\b/.wordBoundaryKind(.simple))
        let qwenMoE = n.contains("a10b") || n.contains("a22b") || n.contains("a3b")
        if isStepFun(n) {
            o.expertParallel = true
        } else if n.contains("qwen3.5") || n.contains("qwen3-") && qwenMoE {
            o.envVars = ["VLLM_USE_DEEP_GEMM=0", "VLLM_USE_FLASHINFER_MOE_FP16=1", "VLLM_USE_FLASHINFER_SAMPLER=0", "OMP_NUM_THREADS=4"]
            o.expertParallel = true
        } else if n.contains("qwen3") && qwenMoE {
            o.envVars = ["VLLM_USE_DEEP_GEMM=0", "VLLM_USE_FLASHINFER_MOE_FP16=1"]
            o.expertParallel = true
        } else if deepseekMoE {
            o.expertParallel = true
            o.kvCacheDtype = "fp8"
        } else if n.contains("minimax") {
            o.expertParallel = true
            if n.contains(/\bm3\b/.wordBoundaryKind(.simple)) { o.kvCacheDtype = "fp8" }
        }
        if n.contains("qwen3-next") || n.contains("qwen3.5") && (n.contains("a10b") || n.contains("a22b")) {
            (o.specMethod, o.specTokens) = ("qwen3_next_mtp", 2)
        } else if deepseekMoE || ["kimi-k2", "kimi_k2", "glm-4.5", "glm4.5", "minimax-m1", "minimax_m1"].contains(where: n.contains) {
            (o.specMethod, o.specTokens) = ("mtp", 3)
        }
        return o
    }

    static let gemma4ChatTemplate = "{% for message in messages %}{% if message['role'] == 'system' %}<|turn>system\n<|think|>{{ message['content'] }}<turn|>\n{% elif message['role'] == 'user' %}<|turn>user\n{{ message['content'] }}<turn|>\n{% elif message['role'] == 'assistant' %}<|turn>model\n{{ message['content'] }}<turn|>\n{% endif %}{% endfor %}{% if add_generation_prompt %}<|turn>model\n<|channel>thought{% endif %}"

    // MARK: Shell helpers

    public static func shellQuote(_ s: String) -> String { "'" + s.replacingOccurrences(of: "'", with: "'\\''") + "'" }
    static func psQuote(_ s: String) -> String { "'" + s.replacingOccurrences(of: "'", with: "''") + "'" }

    static func listField(_ s: String) -> [String] {
        s.split(whereSeparator: { $0 == "\n" || $0 == "," }).map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty }
    }

    static func isNumber(_ s: String) -> Bool { s.wholeMatch(of: /-?\d+(?:\.\d+)?/) != nil }
    static func isDigits(_ s: String) -> Bool { s.wholeMatch(of: /\d+/) != nil }

    static func venvRoot(_ path: String) -> String {
        var p = path.trimmingCharacters(in: .whitespaces)
        while p.hasSuffix("/") { p.removeLast() }
        return p.replacing(/\/bin\/(?:activate|python(?:3(?:\.\d+)?)?|vllm|pip(?:3)?)$/.ignoresCase(), with: "")
    }

    static func venvWrongForPlatform(_ path: String, _ platform: String) -> Bool {
        let plat = platform.lowercased()
        if (plat == "darwin" || plat == "macos") && path.contains(/^\/(?:home|usr\/local\/cuda|opt\/conda)\//) { return true }
        if (plat == "linux" || plat == "termux") && path.contains(/^\/(?:Users|opt\/homebrew)\//) { return true }
        return false
    }

    /// GPU-pinning env var for the target's accelerator (none for Metal/Vulkan/CPU).
    static func gpuEnvVar(_ t: ServeTarget) -> String? {
        switch t.hwBackend.lowercased() {
        case "cuda": "CUDA_VISIBLE_DEVICES"
        case "rocm": "HIP_VISIBLE_DEVICES"
        default: nil
        }
    }

    static func gpuEnvPrefix(_ gpus: String, _ t: ServeTarget, windows: Bool = false) -> String {
        let id = gpus.trimmingCharacters(in: .whitespaces)
        guard !id.isEmpty, let name = gpuEnvVar(t) else { return "" }
        return windows ? "$env:\(name)=\"\(id)\"; " : "\(name)=\(id) "
    }

    // MARK: Command

    /// Web `_buildServeCmd(f, modelName, backend)`. `f.venv` is the effective venv
    /// (form field or the server's configured env path).
    public static func build(_ fIn: ServeFields, model: String, backend: String, target t: ServeTarget) -> String {
        var f = fIn
        var venv = f.val("venv")
        if venvWrongForPlatform(venv, t.platform) { venv = "" }
        let root = t.isConda ? "" : venvRoot(venv)
        let bin = root.isEmpty ? "" : root + "/bin/"
        let vllmBin = bin.isEmpty ? "vllm" : bin + "vllm"
        let py3 = bin.isEmpty ? "python3" : bin + "python3"
        let gpus = f.val("gpus")
        var cmd = ""
        let gemmaTemplate = model.lowercased().contains("gemma-4") || model.lowercased().contains("gemma4")
            ? shellQuote(gemma4ChatTemplate) : ""
        let extraEnv = f["extra_env"].replacing(/\s+/, with: " ").trimmingCharacters(in: .whitespaces)
        let reasoning = reasoningParser(model)

        switch backend {
        case "vllm":
            cmd += gpuEnvPrefix(gpus, t)
            if f.on("moe_env") {
                let env = optimizations(model).envVars
                cmd += env.isEmpty ? "VLLM_USE_DEEP_GEMM=0 VLLM_USE_FLASHINFER_MOE_FP16=1 OMP_NUM_THREADS=4 " : env.joined(separator: " ") + " "
            }
            if !extraEnv.isEmpty { cmd += extraEnv + " " }
            cmd += "\(vllmBin) serve \(model) --host 0.0.0.0 --port \(f.val("port", "8000"))"
            if !f.val("served_model_name").isEmpty { cmd += " --served-model-name \(f.val("served_model_name"))" }
            if !f.val("vllm_attn_backend").isEmpty { cmd += " --attention-backend \(f.val("vllm_attn_backend"))" }
            if !gemmaTemplate.isEmpty { cmd += " --chat-template \(gemmaTemplate)" }
            cmd += " --tensor-parallel-size \(f.val("tp", "1"))"
            if isDigits(f.val("vllm_block_size")) { cmd += " --block-size \(f.val("vllm_block_size"))" }
            cmd += " --max-model-len \(f.val("ctx", "8192"))"
            cmd += " --gpu-memory-utilization \(f.val("gpu_mem", "0.90"))"
            let swap = f.val("swap").lowercased()
            if !swap.isEmpty && !["0", "off", "none", "false"].contains(swap) { cmd += " --swap-space \(swap)" }
            cmd += " --dtype \(f.val("dtype", "auto"))"
            if f.val("vllm_kv_cache_dtype") == "fp8" { cmd += " --kv-cache-dtype fp8" }
            if !f.val("max_seqs").isEmpty { cmd += " --max-num-seqs \(f.val("max_seqs"))" }
            let loras = listField(f["vllm_lora_modules"])
            if !loras.isEmpty { cmd += " --enable-lora --lora-modules " + loras.map(shellQuote).joined(separator: " ") }
            if f.on("enforce_eager") { cmd += " --enforce-eager" }
            if f.on("trust_remote") { cmd += " --trust-remote-code" }
            if f.on("prefix_cache") { cmd += " --enable-prefix-caching" }
            if f.on("auto_tool") { cmd += " --enable-auto-tool-choice --tool-call-parser \(toolParser(model))" }
            if f.on("expert_parallel") { cmd += " --enable-expert-parallel" }
            if f.on("language_model_only") { cmd += " --language-model-only" }
            if f.on("disable_custom_all_reduce") { cmd += " --disable-custom-all-reduce" }
            if f.on("reasoning_parser"), let rp = f.text["_reasoning_parser"] ?? reasoning { cmd += " --reasoning-parser \(rp)" }
            if f.on("speculative") {
                let method = f.val("spec_method", "mtp")
                let toks = Int(f.val("spec_tokens")).flatMap { $0 > 0 ? $0 : nil } ?? 3
                cmd += " --speculative-config '{\"method\":\"\(method)\",\"num_speculative_tokens\":\(toks)}'"
            }

        case "sglang":
            cmd += gpuEnvPrefix(gpus, t)
            let dsv4 = model.lowercased().contains("deepseek") && model.lowercased().contains(/\bv[-_]?4\b/.wordBoundaryKind(.simple))
            var env = extraEnv
            if dsv4 && !env.split(separator: " ").contains(where: { $0.hasPrefix("SGLANG_DSV4_COMPRESS_STATE_DTYPE=") }) {
                env = "SGLANG_DSV4_COMPRESS_STATE_DTYPE=bf16 \(env)".trimmingCharacters(in: .whitespaces)
            }
            if !env.isEmpty { cmd += env + " " }
            cmd += "\(py3) -m sglang.launch_server --model-path \(model) --host 0.0.0.0 --port \(f.val("port", "30000"))"
            if !gemmaTemplate.isEmpty { cmd += " --chat-template \(gemmaTemplate)" }
            if !f.val("tp").isEmpty && f.val("tp") != "1" { cmd += " --tp \(f.val("tp"))" }
            if !f.val("ctx").isEmpty { cmd += " --context-length \(f.val("ctx"))" }
            let gm = f.val("gpu_mem")
            let mem = dsv4 && (gm.isEmpty || gm == "0.90") ? "0.80" : gm
            if !mem.isEmpty && mem != "0.90" { cmd += " --mem-fraction-static \(mem)" }
            if !f.val("dtype").isEmpty && f.val("dtype") != "auto" { cmd += " --dtype \(f.val("dtype"))" }
            if !f.val("max_seqs").isEmpty { cmd += " --max-running-requests \(f.val("max_seqs"))" }
            if f.on("trust_remote") { cmd += " --trust-remote-code" }
            if f.on("auto_tool") { cmd += " --enable-auto-tool-choice --tool-call-parser \(toolParser(model))" }
            if f.on("expert_parallel") { cmd += " --enable-expert-parallel" }
            if f.on("reasoning_parser"), let rp = f.text["_reasoning_parser"] ?? reasoning { cmd += " --reasoning-parser \(rp)" }
            if !f.on("prefix_cache") { cmd += " --disable-radix-cache" }
            if f.on("enforce_eager") {
                cmd += " --disable-cuda-graph"
            } else if f.val("sglang_decode_graph") == "disabled" || f.val("sglang_decode_graph").isEmpty && dsv4 {
                cmd += " --cuda-graph-backend-decode disabled"
            } else if f.val("sglang_decode_graph") == "bs16" {
                cmd += " --cuda-graph-max-bs-decode 16"
            }

        case "llamacpp":
            let ggufPath = f.val("_gguf_path", "model.gguf")
            let isWin = t.isWindows
            let localWin = isWin && t.host.isEmpty
            let mode = f.val("llama_mode").lowercased()
            if mode == "unified" { f.set("unified_mem", true) }
            if mode == "cpu" { f["ngl"] = "0" } else if ["gpu", "unified"].contains(mode) && ["", "0"].contains(f.val("ngl")) { f["ngl"] = "99" }
            let cpuOnly = f.val("ngl") == "0"
            let cuda = t.hwBackend.lowercased() == "cuda"
            var prefix = ""
            if f.on("unified_mem") && !cpuOnly && (!isWin || localWin) && cuda { prefix += "GGML_CUDA_ENABLE_UNIFIED_MEMORY=1 " }
            if (!isWin || localWin) && !cpuOnly { prefix += gpuEnvPrefix(gpus, t) }
            if f.on("unified_mem") && !cpuOnly && isWin && !localWin && cuda { cmd += "$env:GGML_CUDA_ENABLE_UNIFIED_MEMORY=\"1\"; " }
            if isWin && !localWin && !cpuOnly { cmd += gpuEnvPrefix(gpus, t, windows: true) }
            let prelude = ggufPath.contains(/^\$\(\{\s*find\s/)
            let modelArg = prelude ? "\"$MODEL_FILE\"" : "\"\(ggufPath)\""
            var lc = "", lcp = ""
            let ncm = f.val("n_cpu_moe")
            if let n = Double(ncm), n > 0 { lc += " --n-cpu-moe \(ncm)"; lcp += " --n_cpu_moe \(ncm)" }
            if f.on("flash_attn") && !cpuOnly { lc += " --flash-attn on"; lcp += " --flash_attn true" } else if !cpuOnly { lc += " --flash-attn auto" }
            let kv = f.val("cache_type")
            if !kv.isEmpty { lc += " --cache-type-k \(kv) --cache-type-v \(kv)"; lcp += " --type_k \(kv) --type_v \(kv)" }
            if ["on", "off"].contains(f.val("llama_fit")) { lc += " --fit \(f.val("llama_fit"))" }
            if f.on("llama_no_mmap") { lc += " --no-mmap" }
            if f.on("llama_no_warmup") { lc += " --no-warmup" }
            if ["none", "layer", "row", "tensor"].contains(f.val("llama_split_mode")) { lc += " --split-mode \(f.val("llama_split_mode"))" }
            let split = f["llama_tensor_split"].replacing(/\s+/, with: "")
            if split.wholeMatch(of: /\d+(?:\.\d+)?(?:,\d+(?:\.\d+)?)*/) != nil { lc += " --tensor-split \(split)" }
            for (key, flag) in [("llama_main_gpu", "--main-gpu"), ("llama_parallel", "--parallel"),
                                ("llama_batch_size", "--batch-size"), ("llama_ubatch_size", "--ubatch-size")] where isDigits(f.val(key)) {
                lc += " \(flag) \(f.val(key))"
            }
            if f.on("llama_speculative_mtp") {
                let n = Int(f.val("llama_spec_tokens")).flatMap { $0 > 0 ? $0 : nil } ?? 3
                lc += " --spec-type draft-mtp --spec-draft-n-max \(n)"
            }
            let mmproj = f.val("_mmproj_path")
            if f.on("vision") && !mmproj.isEmpty {
                lc += " --mmproj \"\(mmproj)\" --image-max-tokens 1024"
                lcp += " --clip_model_path \"\(mmproj)\""
            }
            let port = f.val("port", "8080"), ngl = f.val("ngl", "99"), ctx = f.val("ctx", "8192")
            if isWin && !localWin {
                cmd += "\(prefix)python -m llama_cpp.server --model \(modelArg) --host 0.0.0.0 --port \(port) --n_gpu_layers \(ngl) --n_ctx \(ctx)\(lcp)"
            } else {
                cmd += "\(prefix)llama-server --model \(modelArg) --host 0.0.0.0 --port \(port) -ngl \(ngl) -c \(ctx)\(lc)"
            }
            if prelude {
                cmd = "MODEL_FILE=\(ggufPath) && { [ -n \"$MODEL_FILE\" ] && [ -f \"$MODEL_FILE\" ]; } || { echo \"ERROR: No GGUF found on this host\"; exit 1; } && \(cmd)"
            }

        case "ollama":
            let port = f.val("port", "11434")
            if model.contains("/") && (!f.val("gguf_file").isEmpty || model.lowercased().hasSuffix("-gguf")) {
                var name = (model.split(separator: "/").last.map(String.init) ?? model)
                    .replacing(/-GGUF$/.ignoresCase(), with: "").lowercased()
                    .replacing(/[^a-z0-9._:-]+/, with: "-")
                while name.hasPrefix("-") { name.removeFirst() }
                while name.hasSuffix("-") { name.removeLast() }
                let file = f.val("gguf_file").split(separator: "/").last.map(String.init) ?? ""
                cmd = "docker exec ollama-test ollama-import \(model) \(name) \(f.val("ctx", "8192"))" + (file.isEmpty ? "" : " \(file)")
            } else if !model.contains("/") && !model.isEmpty {
                cmd = "docker exec ollama-rocm ollama show \(model)"
            } else {
                let bind = t.host.isEmpty ? "127.0.0.1" : "0.0.0.0"
                cmd = (port == "11434" ? "" : "OLLAMA_HOST=\(bind):\(port) ") + "ollama serve"
            }

        case "diffusers":
            cmd += gpuEnvPrefix(gpus, t)
            let py = t.isWindows ? "python" : py3
            let bind = t.host.isEmpty ? "127.0.0.1" : "0.0.0.0"
            cmd += "\(py) scripts/diffusion_server.py --model \(model) --host \(bind) --port \(f.val("port", "8100"))"
            if !t.host.isEmpty, let h = t.host.split(separator: "@").last?.split(separator: ":").first, !h.isEmpty {
                cmd += " --allowed-host \(h)"
            }
            if !f.val("diff_dtype").isEmpty && f.val("diff_dtype") != "bfloat16" { cmd += " --dtype \(f.val("diff_dtype"))" }
            if !f.val("diff_device_map").isEmpty && f.val("diff_device_map") != "balanced" { cmd += " --device-map \(f.val("diff_device_map"))" }
            if !f.val("diff_steps").isEmpty { cmd += " --steps \(f.val("diff_steps"))" }
            if !f.val("diff_guidance_scale").isEmpty { cmd += " --guidance-scale \(f.val("diff_guidance_scale"))" }
            if !f.val("diff_negative_prompt").isEmpty { cmd += " --negative-prompt \(shellQuote(f.val("diff_negative_prompt")))" }
            if !f.val("diff_width").isEmpty { cmd += " --width \(f.val("diff_width"))" }
            if !f.val("diff_height").isEmpty { cmd += " --height \(f.val("diff_height"))" }
            let loras = listField(f["diff_lora"])
            if !loras.isEmpty { cmd += " --lora \(shellQuote(loras.joined(separator: ",")))" }
            if isNumber(f.val("diff_lora_scale")) { cmd += " --lora-scale \(f.val("diff_lora_scale"))" }
            if f.on("diff_offload") { cmd += " --cpu-offload" }
            if f.on("diff_attention_slicing") { cmd += " --attention-slicing" }
            if f.on("diff_vae_slicing") { cmd += " --vae-slicing" }
            if !f.val("diff_harmonize_gpu").isEmpty { cmd += " --harmonize-gpu \(f.val("diff_harmonize_gpu"))" }

        case "mlx_image":
            let py = t.isWindows ? "python" : py3
            let bind = t.host.isEmpty ? "127.0.0.1" : "0.0.0.0"
            cmd += "\(py) scripts/mlx_image_server.py --model \(shellQuote(model)) --host \(bind) --port \(f.val("port", "8100"))"
            if !f.val("diff_steps").isEmpty { cmd += " --steps \(f.val("diff_steps"))" }
            if !f.val("diff_width").isEmpty { cmd += " --width \(f.val("diff_width"))" }
            if !f.val("diff_height").isEmpty { cmd += " --height \(f.val("diff_height"))" }
            if !f.val("mlx_base_model").isEmpty { cmd += " --base-model \(shellQuote(f.val("mlx_base_model")))" }
            if !f.val("mlx_lora_style").isEmpty { cmd += " --lora-style \(shellQuote(f.val("mlx_lora_style")))" }
            let paths = listField(f["mlx_lora_paths"])
            if !paths.isEmpty { cmd += " --lora-paths " + paths.map(shellQuote).joined(separator: " ") }
            let scales = listField(f["mlx_lora_scales"]).filter(isNumber)
            if !scales.isEmpty { cmd += " --lora-scales " + scales.map(shellQuote).joined(separator: " ") }

        case "mlx":
            let py = t.isWindows ? "python" : py3
            let bind = t.host.isEmpty ? "127.0.0.1" : "0.0.0.0"
            cmd += "\(py) -m mlx_lm.server --model \(shellQuote(model)) --host \(bind) --port \(f.val("port", "8080"))"
            let maxTokens = f.val("ctx")
            if model.contains(/minimax|mini-max/.ignoresCase()) {
                cmd += " --temp 0.7 --top-p 0.9 --max-tokens \(maxTokens.isEmpty ? "2048" : maxTokens)"
            } else if isDigits(maxTokens) {
                cmd += " --max-tokens \(maxTokens)"
            }

        default: break
        }
        return cmd
    }

    // MARK: GGUF paths (cookbookServe.js)

    static func shellPathExpr(_ p: String) -> String {
        if p == "~" { return "${HOME}" }
        if p.hasPrefix("~/") { return "${HOME}" + shellQuote(String(p.dropFirst())) }
        return shellQuote(p)
    }

    static func trimSlashes(_ s: String) -> String { var s = s; while s.hasSuffix("/") { s.removeLast() }; return s }

    /// Web `_selectedGgufExpr`: a printf expression resolving one cached GGUF file.
    static func selectedGGUFExpr(_ m: CachedModel, relPath: String) -> String {
        var rel = relPath
        while rel.hasPrefix("/") { rel.removeFirst() }
        guard !rel.isEmpty else { return "" }
        let repo = m.repoId
        if m.isLocalDir == true, let base = m.path, !base.isEmpty {
            return "$(printf %s \(shellPathExpr("\(trimSlashes(base))/\(repo)/\(rel)")))"
        }
        if let base = m.path, !base.isEmpty {
            return "$(printf %s \(shellPathExpr("\(trimSlashes(base))/models--\(repo.replacingOccurrences(of: "/", with: "--"))/snapshots/\(rel)")))"
        }
        return "$(printf %s ${HOME}\(shellQuote("/.cache/huggingface/hub/models--\(repo.replacingOccurrences(of: "/", with: "--"))/snapshots/\(rel)")))"
    }

    /// The find-the-first-GGUF fallback when no file is picked.
    static func ggufFindExpr(_ m: CachedModel) -> String {
        let repo = m.repoId, cacheRepo = repo.replacingOccurrences(of: "/", with: "--")
        let dir: String
        if let base = m.path, !base.isEmpty {
            dir = m.isLocalDir == true ? shellQuote("\(trimSlashes(base))/\(repo)") : shellQuote("\(trimSlashes(base))/models--\(cacheRepo)/snapshots")
        } else {
            dir = "\"$HOME/.cache/huggingface/hub/models--\(cacheRepo)/snapshots\""
        }
        return "$({ find \(dir) -name '*-00001-of-*.gguf' 2>/dev/null | sort; find \(dir) -name '*.gguf' 2>/dev/null | sort; } | head -1)"
    }

    /// Default model argument: the repo id, or its folder for a custom model dir.
    public static func defaultModelPath(_ m: CachedModel) -> String {
        if m.isLocalDir == true, let p = m.path, !p.isEmpty { return "\(p)/\(m.repoId)" }
        return m.repoId
    }

    /// The full command the serve panel launches (web `updateCmd`): resolves the
    /// GGUF/projector paths, the env preset, then appends Extra args.
    public static func launchCommand(_ fIn: ServeFields, model m: CachedModel, target: ServeTarget) -> String {
        var f = fIn
        let backend = f.val("backend", "vllm")
        let serveModel = f.val("model_path", defaultModelPath(m))
        if backend == "llamacpp" {
            if let file = m.runnableGGUFs.first(where: { $0.relPath == f.val("gguf_file") }) {
                f["_gguf_path"] = selectedGGUFExpr(m, relPath: file.relPath)
            } else {
                f["_gguf_path"] = ggufFindExpr(m)
            }
            f["_mmproj_path"] = m.projectorGGUFs.first.map { selectedGGUFExpr(m, relPath: $0.relPath) } ?? ""
        }
        if let rp = reasoningParser(m.repoId) { f["_reasoning_parser"] = rp }
        if f.val("vllm_env_preset") == "minimax_m3_cuda" {
            var parts = f.val("extra_env").split(separator: " ").map(String.init)
            if !parts.contains(where: { $0.hasPrefix("VLLM_TARGET_DEVICE=") }) { parts.insert("VLLM_TARGET_DEVICE=cuda", at: 0) }
            if !parts.contains(where: { $0.hasPrefix("VLLM_USE_FLASHINFER_SAMPLER=") }) { parts.append("VLLM_USE_FLASHINFER_SAMPLER=0") }
            f["extra_env"] = parts.joined(separator: " ")
        }
        var cmd = build(f, model: serveModel, backend: backend, target: target)
        if !f.val("extra").isEmpty { cmd += " " + f.val("extra") }
        return cmd
    }

    /// Web `_normalizeServeCmdForLaunch`, simplified: the backend rejects newlines,
    /// so a hand-edited multi-line command is folded onto one line.
    public static func normalizeForLaunch(_ cmd: String) -> String {
        cmd.split(whereSeparator: \.isNewline)
            .map { $0.trimmingCharacters(in: .whitespaces).replacing(/\s*\\$/, with: "") }
            .filter { !$0.isEmpty && !$0.hasPrefix("#") }
            .joined(separator: " ")
            .replacing(/\s+/, with: " ")
            .trimmingCharacters(in: .whitespaces)
    }

    /// venv / conda activation passed as `env_prefix` (web `_launchServeTask`).
    public static func envPrefix(venv: String, target t: ServeTarget) -> String {
        let p = venv.trimmingCharacters(in: .whitespaces)
        guard !p.isEmpty else { return "" }
        if t.isConda { return t.isWindows ? "conda activate \(p)" : "eval \"$(conda shell.bash hook)\" && conda activate \(p)" }
        if t.isWindows { return "& " + psQuote(p.hasSuffix("\\Scripts\\Activate.ps1") ? p : p + "\\Scripts\\Activate.ps1") }
        let root = venvRoot(p)
        return "source " + (root.hasSuffix("/bin/activate") ? root : root + "/bin/activate")
    }

    // MARK: Ports (cookbookPorts.js / cookbookServe.js)

    /// Port in a serve command: --port N, --port=N, -p N, or OLLAMA_HOST=h:N.
    public static func port(of cmd: String) -> String {
        if let m = cmd.firstMatch(of: /--port[=\s]+(\d+)/) { return String(m.1) }
        if let m = cmd.firstMatch(of: /(?:^|\s)-p[=\s]+(\d+)/) { return String(m.1) }
        if let m = cmd.firstMatch(of: /OLLAMA_HOST=[^:\s]+:(\d+)/) { return String(m.1) }
        return ""
    }

    /// Lowest port >= start that isn't used.
    public static func nextFreePort(_ used: Set<Int>, start: Int = 8000) -> String {
        var p = start
        while used.contains(p) { p += 1 }
        return String(p)
    }

    /// Web `_replaceServeCmdPort`.
    public static func replacingPort(in cmd: String, with port: String) -> String {
        guard !cmd.isEmpty, !port.isEmpty else { return cmd }
        if cmd.contains(/(^|\s)--port=\d+/) { return cmd.replacing(/(^|\s)--port=\d+/, maxReplacements: 1) { "\($0.1)--port=\(port)" } }
        if cmd.contains(/(^|\s)--port\s+\d+/) { return cmd.replacing(/(^|\s)--port\s+\d+/, maxReplacements: 1) { "\($0.1)--port \(port)" } }
        if cmd.contains(/(^|\s)-p=\d+/) { return cmd.replacing(/(^|\s)-p=\d+/, maxReplacements: 1) { "\($0.1)-p=\(port)" } }
        if cmd.contains(/(^|\s)-p\s+\d+/) { return cmd.replacing(/(^|\s)-p\s+\d+/, maxReplacements: 1) { "\($0.1)-p \(port)" } }
        if cmd.contains(/OLLAMA_HOST=[^:\s]+:\d+/) { return cmd.replacing(/OLLAMA_HOST=([^:\s]+):\d+/, maxReplacements: 1) { "OLLAMA_HOST=\($0.1):\(port)" } }
        return "\(cmd) --port \(port)"
    }

    // MARK: Stop

    static let remoteTmuxPath = "PATH=\"$HOME/.local/bin:$HOME/bin:/opt/homebrew/bin:/usr/local/bin:$PATH\"; "

    /// Web `_tmuxGracefulKill` (POSIX targets).
    public static func gracefulKill(sessionId: String, host: String, sshPort: String) -> String {
        let inner = "tmux send-keys -t \(sessionId) C-c 2>/dev/null; sleep 2; tmux kill-session -t \(sessionId) 2>/dev/null"
        guard !host.isEmpty else { return inner }
        let portFlag = sshPort.isEmpty || sshPort == "22" ? "" : "-p \(sshPort) "
        return "ssh \(portFlag)\(host) '\(remoteTmuxPath)\(inner)'"
    }
}
