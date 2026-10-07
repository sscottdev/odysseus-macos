import Foundation

// Cookbook browse: hardware fit (routes/hwfit_routes.py), trending HF models,
// the Ollama library and the shared cookbook state (routes/cookbook_routes.py).
// Ranking/sorting/filter rules mirror static/js/cookbook-hwfit.js and the
// `_detectBackend` helper in static/js/cookbook.js.

// MARK: - Shared cookbook state (GET /api/cookbook/state), used by every Cookbook view

public struct CookbookState: Decodable, Sendable {
    public var env: CookbookEnv?
    /// Running/finished download + serve tasks; shape owned by the Running view.
    public var tasks: [JSONValue]?

    public init(env: CookbookEnv? = nil, tasks: [JSONValue]? = nil) { self.env = env; self.tasks = tasks }
}

public struct CookbookEnv: Decodable, Sendable {
    public var servers: [CookbookServer]?
    public var defaultServer: String?
    public var remoteHost: String?
    public var hfTokenConfigured: Bool?
    public var hfTokenMasked: String?
    public var hostPlatform: String?

    public init(servers: [CookbookServer]? = nil, defaultServer: String? = nil) {
        self.servers = servers
        self.defaultServer = defaultServer
    }
}

/// A Cookbook server entry (Settings tab). Local is the entry with no host.
public struct CookbookServer: Decodable, Sendable, Hashable {
    public var name: String?
    public var host: String?
    public var port: String?
    public var env: String?
    public var envPath: String?
    public var platform: String?
    public var color: String?
    public var modelDir: String?
    public var modelDirs: [String]?
    public var downloadDir: String?

    enum CodingKeys: String, CodingKey { case name, host, port, env, envPath, platform, color, modelDir, modelDirs, downloadDir }

    public init(name: String? = nil, host: String? = nil, port: String? = nil, envPath: String? = nil, platform: String? = nil) {
        self.name = name; self.host = host; self.port = port; self.envPath = envPath; self.platform = platform
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        func str(_ k: CodingKeys) -> String? {
            switch try? c.decodeIfPresent(JSONValue.self, forKey: k) {
            case .string(let s): s
            case .number(let n): n == n.rounded() ? String(Int(n)) : String(n)
            default: nil
            }
        }
        name = str(.name); host = str(.host); port = str(.port); env = str(.env); envPath = str(.envPath)
        platform = str(.platform); color = str(.color); modelDir = str(.modelDir); downloadDir = str(.downloadDir)
        modelDirs = try? c.decodeIfPresent([String].self, forKey: .modelDirs)
    }

    public var isLocal: Bool {
        let h = (host ?? "").trimmingCharacters(in: .whitespaces).lowercased()
        return h.isEmpty || h == "local" || h == "localhost"
    }

    /// Stable selection key, same as the web's `_serverKey` ("local" or "srv:name|host|port|envPath|platform").
    public var key: String {
        if isLocal { return "local" }
        let allowed = CharacterSet(charactersIn: "ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789-_.!~*'()")
        return "srv:" + [name, host, port, envPath, platform]
            .map { ($0 ?? "").trimmingCharacters(in: .whitespaces).addingPercentEncoding(withAllowedCharacters: allowed) ?? "" }
            .joined(separator: "|")
    }

    public var label: String { name.flatMap { $0.isEmpty ? nil : $0 } ?? (isLocal ? "Local" : host ?? "Server") }
}

/// Where a hardware probe runs: this machine or an SSH server.
public struct HWTarget: Sendable, Hashable {
    public var host = ""
    public var sshPort = ""
    public var platform = ""
    public static let local = HWTarget()

    public init(host: String = "", sshPort: String = "", platform: String = "") {
        self.host = host; self.sshPort = sshPort; self.platform = platform
    }

    public init(_ server: CookbookServer?) {
        guard let server, !server.isLocal else { self.init(); return }
        self.init(host: server.host ?? "", sshPort: server.port ?? "", platform: server.platform ?? "")
    }

    var query: [String: String] {
        var q: [String: String] = [:]
        if !host.isEmpty {
            q["host"] = host
            if !sshPort.isEmpty { q["ssh_port"] = sshPort }
            if !platform.isEmpty { q["platform"] = platform }
        }
        return q
    }
}

// MARK: - Hardware

public struct HWSystem: Decodable, Sendable, Equatable {
    public struct GPU: Decodable, Sendable, Equatable { public var index: Int?; public var name: String?; public var vramGb: Double? }
    public struct Group: Decodable, Sendable, Equatable {
        public var name: String?
        public var vramEach: Double?
        public var count: Int?
        public var vramTotal: Double?
        public var indices: [Int]?
        public var useCount: Int?
    }
    public struct Warning: Decodable, Sendable, Equatable { public var title: String?; public var message: String? }

    public var totalRamGb: Double?
    public var availableRamGb: Double?
    public var cpuCores: Int?
    public var cpuName: String?
    public var hasGpu: Bool?
    public var gpuName: String?
    public var gpuError: String?
    public var gpuVramGb: Double?
    public var gpuCount: Int?
    public var detectedGpuCount: Int?
    public var gpus: [GPU]?
    public var gpuGroups: [Group]?
    /// The GPU pool the route picked for this scan (`active_group`), with `use_count`.
    public var activeGroup: Group?
    public var backend: String?
    public var platform: String?
    public var unifiedMemory: Bool?
    public var manualHardware: Bool?
    public var probeScope: String?
    public var containerized: Bool?
    public var hardwareVisibilityWarning: Warning?
    public var error: String?

    public init(totalRamGb: Double? = nil, gpuVramGb: Double? = nil, gpuCount: Int? = nil,
                gpuGroups: [Group]? = nil, backend: String? = nil, hasGpu: Bool? = nil) {
        self.totalRamGb = totalRamGb; self.gpuVramGb = gpuVramGb; self.gpuCount = gpuCount
        self.gpuGroups = gpuGroups; self.backend = backend; self.hasGpu = hasGpu
    }

    /// Box-wide GPU total, independent of the active pool override (web `_renderGpuToggles`).
    public var totalGPUs: Int {
        if let d = detectedGpuCount, d > 0 { return d }
        if let g = gpuGroups, !g.isEmpty { return g.reduce(0) { $0 + ($1.count ?? 0) } }
        return gpuCount ?? 0
    }

    public var isAppleSilicon: Bool { ["metal", "mps", "apple"].contains((backend ?? "").lowercased()) }
}

/// Valid tensor-parallel counts for a pool: powers of two up to its size, plus the size itself.
public func hwfitValidGPUCounts(poolSize: Int) -> [Int] {
    var out = [1, 2, 4, 8, 16].filter { $0 <= poolSize }
    if poolSize > 0, !out.contains(poolSize) { out.append(poolSize) }
    return out
}

/// GPU live state (GET /api/cookbook/gpus).
public struct CookbookGPUs: Decodable, Sendable {
    public struct GPU: Decodable, Sendable, Identifiable {
        public var index: Int
        public var name: String?
        public var freeMb: Double?
        public var totalMb: Double?
        public var usedMb: Double?
        public var utilPct: Double?
        public var id: Int { index }
    }
    public var ok: Bool?
    public var gpus: [GPU]?
    public var error: String?
}

// MARK: - Fit models

public enum FitLevel: String, Sendable, CaseIterable {
    case perfect, good, marginal, tooTight = "too_tight", noFit = "no_fit"
    public var rank: Int { [.perfect: 4, .good: 3, .marginal: 2, .tooTight: 1, .noFit: 0][self] ?? 0 }
    public var label: String { rawValue.replacingOccurrences(of: "_", with: " ") }
}

/// One ranked row (hwfit `/models`, normalised `/image-models`, or a merged Ollama tag).
public struct FitModel: Decodable, Sendable, Identifiable, Equatable {
    public struct Scores: Decodable, Sendable, Equatable { public var quality, speed, fit, context: Double? }
    public struct GGUFSource: Decodable, Sendable, Equatable { public var repo: String?; public var provider: String?; public var file: String? }

    public var name: String
    public var provider: String?
    public var parameterCount: String?
    public var paramsB: Double?
    public var isMoe: Bool?
    public var useCase: String?
    public var fitLevel: String?
    public var runMode: String?
    public var quant: String?
    public var quantRepo: String?
    public var context: Int?
    public var contextLength: Int?
    public var requiredGb: Double?
    public var speedTps: Double?
    public var score: Double?
    public var scores: Scores?
    public var ggufSources: [GGUFSource]?
    public var releaseDate: String?
    public var isGguf: Bool?
    // Image models
    public var capabilities: [String]?
    public var description: String?
    public var mlxOnly: Bool?
    public var appleOk: Bool?
    // Set locally
    public var isImageGen = false
    public var isOllama = false

    enum CodingKeys: String, CodingKey {
        case name, provider, parameterCount, paramsB, isMoe, useCase, fitLevel, runMode, quant, quantRepo, context,
             contextLength, requiredGb, speedTps, score, scores, ggufSources, releaseDate, isGguf, capabilities,
             description, mlxOnly, appleOk
    }

    public var id: String { name + "|" + (quant ?? "") }
    public var fit: FitLevel { FitLevel(rawValue: fitLevel ?? "") ?? .noFit }
    public var shortName: String { name.split(separator: "/").last.map(String.init) ?? name }

    public init(name: String, quant: String? = nil, fitLevel: String? = nil, paramsB: Double? = nil,
                requiredGb: Double? = nil, score: Double? = nil, releaseDate: String? = nil) {
        self.name = name; self.quant = quant; self.fitLevel = fitLevel; self.paramsB = paramsB
        self.requiredGb = requiredGb; self.score = score; self.releaseDate = releaseDate
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        func opt<T: Decodable>(_ k: CodingKeys) -> T? { (try? c.decodeIfPresent(T.self, forKey: k)) ?? nil }
        name = try c.decode(String.self, forKey: .name)
        provider = opt(.provider); parameterCount = opt(.parameterCount); paramsB = opt(.paramsB); isMoe = opt(.isMoe)
        useCase = opt(.useCase); fitLevel = opt(.fitLevel); runMode = opt(.runMode); quant = opt(.quant)
        quantRepo = opt(.quantRepo); requiredGb = opt(.requiredGb); speedTps = opt(.speedTps); score = opt(.score)
        context = opt(.context); contextLength = opt(.contextLength)
        scores = opt(.scores); ggufSources = opt(.ggufSources); releaseDate = opt(.releaseDate); isGguf = opt(.isGguf)
        capabilities = opt(.capabilities); description = opt(.description); mlxOnly = opt(.mlxOnly); appleOk = opt(.appleOk)
    }
}

/// Raw `/api/hwfit/image-models` row; normalised to `FitModel` like the web does.
struct ImageFitModel: Decodable {
    var id: String?
    var name: String?
    var provider: String?
    var paramsB: Double?
    var vramNeeded: Double?
    var quant: String?
    var defaultQuant: String?
    var quantRepo: String?
    var fit: String?
    var score: Double?
    var capabilities: [String]?
    var description: String?
    var mlxOnly: Bool?
    var appleOk: Bool?

    var normalized: FitModel {
        var m = FitModel(name: id ?? name ?? "?", quant: quant ?? defaultQuant ?? "BF16", fitLevel: fit ?? "no_fit",
                         paramsB: paramsB, requiredGb: vramNeeded ?? 0, score: score)
        m.provider = provider
        m.parameterCount = paramsB.map { "\(Self.trim($0))B" } ?? "?"
        m.speedTps = 0
        m.context = 0
        m.runMode = capabilities?.first ?? "image"
        m.quantRepo = quantRepo
        m.capabilities = capabilities
        m.description = description
        m.mlxOnly = mlxOnly
        m.appleOk = appleOk
        m.isImageGen = true
        return m
    }

    static func trim(_ v: Double) -> String { v == v.rounded() ? String(Int(v)) : String(v) }
}

public struct HWFitResponse: Decodable, Sendable {
    public var system: HWSystem?
    public var models: [FitModel]
    public var error: String?
}

struct ImageFitResponse: Decodable {
    var system: HWSystem?
    var models: [ImageFitModel]?
    var error: String?
}

/// Everything that shapes one hwfit query (web `_hwfitFetch` params).
public struct HWFitQuery: Sendable, Hashable {
    public enum UseCase: String, Sendable, CaseIterable { case general, multimodal, imageGen = "image_gen" }
    public struct Manual: Sendable, Hashable, Codable {
        public enum Mode: String, Sendable, Codable, CaseIterable { case gpu, ram }
        public var mode: Mode = .gpu
        public var gpuCount = 1
        public var vramGb: Double = 8
        public var ramGb: Double?
        public var backend = "cuda"
        public init(mode: Mode = .gpu, gpuCount: Int = 1, vramGb: Double = 8, ramGb: Double? = nil, backend: String = "cuda") {
            self.mode = mode; self.gpuCount = gpuCount; self.vramGb = vramGb; self.ramGb = ramGb; self.backend = backend
        }
    }

    public var target = HWTarget.local
    public var useCase = UseCase.general
    public var search = ""
    public var quant = ""
    /// Target context in tokens; 0 = model max.
    public var context = 50_000
    public var gpuCount: Int?
    public var gpuGroup = 0
    public var ignoreGPU = false
    public var ignoreRAM = false
    public var manual: Manual?
    public var fitOnly = false
    public var fresh = false
    public var refreshCatalog = false

    public init() {}

    /// Manual hardware or dismissed chips force a fresh probe and drop the pool overrides.
    public var hasOverrides: Bool { manual != nil || ignoreGPU || ignoreRAM }

    public var queryItems: [String: String] {
        var q = target.query
        q["limit"] = "2500"
        q["sort"] = "score"
        if fresh || hasOverrides { q["fresh"] = "1" }
        let s = search.trimmingCharacters(in: .whitespaces)
        if !s.isEmpty { q["search"] = s }
        if !hasOverrides {
            if let gpuCount { q["gpu_count"] = String(gpuCount) }
            if gpuGroup > 0 { q["gpu_group"] = String(gpuGroup) }
        }
        if ignoreGPU { q["ignore_detected_gpu"] = "true" }
        if ignoreRAM { q["ignore_detected_ram"] = "true" }
        if let m = manual {
            q["manual_mode"] = m.mode.rawValue
            if m.mode == .gpu {
                q["manual_gpu_count"] = String(m.gpuCount)
                q["manual_vram_gb"] = ImageFitModel.trim(m.vramGb)
                q["manual_backend"] = m.backend
            }
            if let r = m.ramGb { q["manual_ram_gb"] = ImageFitModel.trim(r) }
        }
        if useCase != .imageGen {
            if refreshCatalog || fresh { q["refresh_catalog"] = "1" }
            q["use_case"] = useCase.rawValue
            if !quant.isEmpty { q["quant"] = quant }
            if context > 0 { q["ctx"] = String(context) }
            if fitOnly { q["fit_only"] = "1" }
        }
        return q
    }
}

// MARK: - Trending HF + Ollama + cached

public struct HFLatestModel: Decodable, Sendable, Identifiable, Equatable {
    public var repoId: String
    public var downloads: Int?
    public var likes: Int?
    public var createdAt: String?
    public var tags: [String]?
    public var neededVramGb: Double?
    public var id: String { repoId }

    public init(repoId: String, tags: [String]? = nil) { self.repoId = repoId; self.tags = tags }

    /// Safetensors GPU-serving formats that can't run on ROCm/Apple/CPU targets.
    public var looksAWQLike: Bool {
        let text = (repoId + " " + (tags ?? []).joined(separator: " ")).lowercased()
        return text.range(of: #"\b(awq|gptq|fp8|4bit|int4)\b"#, options: .regularExpression) != nil
    }
}

public struct HFLatestResponse: Decodable, Sendable {
    public var models: [HFLatestModel]?
    public var error: String?
}

public struct OllamaLibraryModel: Decodable, Sendable {
    public var name: String
    public var description: String?
    public var sizes: [String]?
    public init(name: String, description: String? = nil, sizes: [String]? = nil) {
        self.name = name; self.description = description; self.sizes = sizes
    }
}

struct OllamaLibraryResponse: Decodable { var models: [OllamaLibraryModel]? }

struct CachedModelsResponse: Decodable {
    struct Row: Decodable { var repoId: String?; var status: String? }
    var models: [Row]?
    var error: String?
}

// MARK: - Calls

extension OdysseusClient {
    public func cookbookState() async throws -> CookbookState {
        try await getJSON("api/cookbook/state")
    }

    public func cookbookGPUs(_ target: HWTarget = .local) async throws -> CookbookGPUs {
        var q: [String: String] = [:]
        if !target.host.isEmpty { q["host"] = target.host; if !target.sshPort.isEmpty { q["ssh_port"] = target.sshPort } }
        return try await getJSON("api/cookbook/gpus", query: q)
    }

    public func hwfitSystem(_ target: HWTarget = .local, fresh: Bool = false) async throws -> HWSystem {
        var q = target.query
        if fresh { q["fresh"] = "true" }
        return try await getJSON("api/hwfit/system", query: q)
    }

    /// Ranked models for the query. Image mode hits `/image-models` and normalises rows.
    public func hwfitModels(_ query: HWFitQuery) async throws -> HWFitResponse {
        if query.useCase == .imageGen {
            let r: ImageFitResponse = try await getJSON("api/hwfit/image-models", query: query.queryItems)
            return HWFitResponse(system: r.system, models: (r.models ?? []).map(\.normalized), error: r.error)
        }
        return try await getJSON("api/hwfit/models", query: query.queryItems)
    }

    public func hfLatest(vramGB: Double, limit: Int = 10) async throws -> HFLatestResponse {
        try await getJSON("api/cookbook/hf-latest", query: ["vram_gb": ImageFitModel.trim(vramGB), "limit": String(limit)])
    }

    public func ollamaLibrary(refresh: Bool = false) async throws -> [OllamaLibraryModel] {
        let r: OllamaLibraryResponse = try await getJSON("api/cookbook/ollama/library", query: refresh ? ["refresh": "1"] : [:])
        return r.models ?? []
    }

    /// Repo ids already downloaded on the target (stalled download shells excluded).
    public func cachedModelIDs(_ target: HWTarget = .local) async throws -> Set<String> {
        let r: CachedModelsResponse = try await getJSON("api/model/cached", query: target.query)
        if let e = r.error { throw OdysseusError.http(status: 200, body: e) }
        return Set((r.models ?? []).filter { $0.status != "stalled" }.compactMap(\.repoId))
    }
}

// MARK: - Ranking rules (pure, mirrored from the web)

public enum HWFit {
    /// Context slider stops; 0 = model max. Default index 3 (50k).
    public static let contextPresets = [8192, 16384, 32768, 50_000, 131_072, 0]

    public static func contextLabel(_ n: Int) -> String { n == 0 ? "Max" : n >= 1000 ? "\(Int((Double(n) / 1000).rounded()))k" : String(n) }

    public enum Sort: String, Sendable, CaseIterable { case fit, newest, vram, params, context, speed, score }

    /// Serving engine the Cookbook would launch this row with (web `_detectBackend`).
    public static func backend(for m: FitModel, systemBackend: String?, windows: Bool = false) -> (id: String, label: String) {
        let ollamaTag = m.name.range(of: #"^[A-Za-z0-9][A-Za-z0-9._-]*:[A-Za-z0-9][A-Za-z0-9._-]*$"#, options: .regularExpression) != nil
        if m.isOllama || ollamaTag { return ("ollama", "Ollama") }
        let q = (m.quant ?? "").uppercased()
        let sys = (systemBackend ?? "").lowercased()
        let nm = m.name.lowercased()
        let mlx = nm.range(of: #"\bmlx\b|mlx-|_mlx"#, options: .regularExpression) != nil || q.hasPrefix("MLX")
        if m.isImageGen {
            return mlx || m.mlxOnly == true ? ("mlx_image", "MLX Image") : ("diffusers", "Diffusers")
        }
        if mlx { return ("mlx", "MLX") }
        let awqQuants: Set = ["FP8", "FP4", "MXFP4", "NF4", "INT4", "INT8", "W4A16", "W8A8", "W8A16"]
        let awqLike = q.range(of: "^(AWQ|GPTQ|NVFP4)", options: .regularExpression) != nil || awqQuants.contains(q)
            || nm.range(of: #"\b(awq|gptq|fp8|fp4|nvfp4|mxfp4|nf4|int4|int8|w4a16|w8a8|w8a16)\b"#, options: .regularExpression) != nil
        if awqLike { return ("vllm", "vLLM") }
        let ggufLike = m.isGguf == true || q.range(of: "^(Q[2-8]|IQ)", options: .regularExpression) != nil || q == "GGUF" || nm.contains("gguf")
        if ggufLike || windows { return ("llamacpp", "llama.cpp") }
        if ["metal", "mps", "apple"].contains(sys) { return ("mlx", "MLX") }
        if sys == "rocm" { return ("sglang", "SGLang") }
        return ("vllm", "vLLM")
    }

    /// AWQ/GPTQ/FP8/NVFP4 rows need vLLM/SGLang on CUDA/ROCm.
    public static func requiresAccelerator(_ m: FitModel) -> Bool {
        let q = (m.quant ?? "").uppercased()
        return q.range(of: "^(AWQ|GPTQ|NVFP4)", options: .regularExpression) != nil || q == "FP8"
            || m.name.lowercased().range(of: #"\b(awq|gptq|fp8|nvfp4)\b"#, options: .regularExpression) != nil
    }

    public static func modeLabel(_ m: FitModel, systemBackend: String?, windows: Bool = false) -> String {
        if m.isImageGen { return "image" }
        if requiresAccelerator(m) { return "vLLM/SGLang" }
        return backend(for: m, systemBackend: systemBackend, windows: windows).label
    }

    /// The repo a Download pulls: llama.cpp prefers the first GGUF source.
    public static func downloadSource(_ m: FitModel, backend: String) -> (repo: String, kind: String) {
        if backend == "llamacpp" {
            if let r = m.ggufSources?.first(where: { !($0.repo ?? "").isEmpty })?.repo { return (r, "GGUF") }
            let hay = "\(m.quantRepo ?? "") \(m.name)".lowercased()
            if m.isGguf == true || hay.contains("gguf") { return (m.quantRepo ?? m.name, "GGUF") }
        }
        return (m.quantRepo ?? m.name, "")
    }

    /// "(4bit)" style suffix: the quant's parts that the repo name doesn't already say.
    public static func quantSuffix(_ m: FitModel) -> String? {
        let tag = (m.quant ?? "").trimmingCharacters(in: .whitespaces)
        guard !tag.isEmpty else { return nil }
        let short = m.shortName.lowercased()
        let parts = tag.split(whereSeparator: { $0 == "-" || $0 == "_" }).map(String.init)
        let remaining = parts.filter { !short.contains($0.lowercased()) }
        guard !remaining.isEmpty else { return nil }
        let display = remaining.joined(separator: "-")
        return display.count > 9 ? String(display.prefix(9)) + "…" : display
    }

    public static func sorted(_ rows: [FitModel], by key: Sort, ascending: Bool) -> [FitModel] {
        switch key {
        case .fit:
            return rows.sorted { a, b in
                if a.fit.rank != b.fit.rank { return ascending ? a.fit.rank < b.fit.rank : a.fit.rank > b.fit.rank }
                return ascending ? (a.score ?? 0) < (b.score ?? 0) : (a.score ?? 0) > (b.score ?? 0)
            }
        case .newest:
            // Undated rows always sink to the bottom.
            return rows.sorted { a, b in
                let ad = a.releaseDate ?? "", bd = b.releaseDate ?? ""
                if ad.isEmpty || bd.isEmpty { return !ad.isEmpty && bd.isEmpty }
                return ascending ? ad < bd : ad > bd
            }
        default:
            func v(_ m: FitModel) -> Double {
                switch key {
                case .vram: m.requiredGb ?? 0
                case .speed: m.speedTps ?? 0
                case .params: m.paramsB ?? 0
                case .context: Double(m.context ?? 0)
                default: m.score ?? 0
                }
            }
            return rows.sorted { ascending ? v($0) < v($1) : v($0) > v($1) }
        }
    }

    /// Client-side Engine filter, plus the Apple-only MLX filter for image models on Macs.
    public static func filter(_ rows: [FitModel], engine: String, appleImageTarget: Bool,
                              systemBackend: String?, windows: Bool = false) -> [FitModel] {
        var out = rows
        if appleImageTarget {
            out = out.filter {
                "\($0.name) \($0.provider ?? "")".lowercased().contains("mlx-community") || $0.mlxOnly == true || $0.appleOk == true
            }
        }
        guard !engine.isEmpty else { return out }
        return out.filter { backend(for: $0, systemBackend: systemBackend, windows: windows).id == engine }
    }

    /// "14b" → 14, "8x7b" → 56, "135m" → 0.135, "latest" → nil.
    public static func ollamaParams(_ size: String) -> Double? {
        let s = size.lowercased()
        func num(_ p: String) -> [Double]? {
            guard let m = s.wholeMatch(of: try! Regex(p)) else { return nil }
            return (1..<m.output.count).compactMap { m.output[$0].substring.flatMap { Double($0) } }
        }
        if let v = num(#"(\d+(?:\.\d+)?)x(\d+(?:\.\d+)?)b"#), v.count == 2 { return v[0] * v[1] }
        if let v = num(#"(\d+(?:\.\d+)?)b"#)?.first { return v }
        if let v = num(#"(\d+(?:\.\d+)?)m"#)?.first { return v / 1000 }
        return nil
    }

    /// Ollama library tags as hwfit rows (~0.6 GB per B at Q4_K_M), filtered by `search`.
    public static func ollamaRows(_ lib: [OllamaLibraryModel], vram: Double, ram: Double, search: String) -> [FitModel] {
        func ramFit(_ need: Double, _ budget: Double) -> String {
            guard need > 0, budget > 0, need <= budget else { return "too_tight" }
            let r = need / budget
            return r <= 0.5 ? "perfect" : r <= 0.78 ? "good" : "marginal"
        }
        let s = search.trimmingCharacters(in: .whitespaces).lowercased()
        var out: [FitModel] = []
        for m in lib {
            if !s.isEmpty, !m.name.lowercased().contains(s), !(m.description ?? "").lowercased().contains(s) { continue }
            for size in (m.sizes?.isEmpty == false ? m.sizes! : ["latest"]) {
                let params = ollamaParams(size)
                let need = (params ?? 0) * 0.6
                var fit = "no_fit"
                if need > 0, vram > 0 {
                    fit = need <= vram * 0.6 ? "perfect" : need <= vram ? "good" : (ram > 0 && need <= ram) ? ramFit(need, ram) : "too_tight"
                } else if need > 0, ram > 0, need <= ram {
                    fit = ramFit(need, ram)
                }
                var row = FitModel(name: "\(m.name):\(size)", quant: "Q4_K_M", fitLevel: fit, paramsB: params ?? 0,
                                   requiredGb: need, score: params.map { min(30 + $0 * 0.3, 60) } ?? 25)
                row.parameterCount = params.map { $0 >= 1 ? String(format: $0 >= 10 ? "%.0fB" : "%.1fB", $0) : String(format: "%.0fM", $0 * 1000) } ?? "?"
                row.speedTps = 0
                row.context = 0
                row.isGguf = true
                row.isOllama = true
                row.description = m.description
                out.append(row)
            }
        }
        return out
    }
}

// MARK: - Fit-list actions (web `_expandModelRow`, cookbookDownload.js `_runModelDownload`)

extension HWFit {
    /// What the fit row's Download pulls. llama.cpp needs a GGUF source and pulls one quant;
    /// nil means there is no GGUF to fetch (show `missingGGUFMessage`).
    public static func downloadTarget(_ m: FitModel, backend: String) -> (repo: String, include: String?)? {
        if backend == "ollama" { return (m.name, nil) }
        guard backend == "llamacpp" else { return (m.quantRepo ?? m.name, nil) }
        if let src = m.ggufSources?.first(where: { !($0.repo ?? "").isEmpty }), let repo = src.repo {
            return (repo, src.file ?? m.quant.map { "*\($0)*" } ?? "*.gguf")
        }
        let hay = "\(m.quantRepo ?? "") \(m.name)".lowercased()
        guard m.isGguf == true || hay.contains("gguf") else { return nil }
        return (m.quantRepo ?? m.name, m.quant.map { "*\($0)*" } ?? "*.gguf")
    }

    public static func missingGGUFMessage(_ m: FitModel) -> String {
        if m.name.range(of: #"\bnvfp4\b"#, options: [.regularExpression, .caseInsensitive]) != nil {
            return "\(m.name) is an NVIDIA NVFP4 checkpoint, not a GGUF download. Pick the base model row with an Unsloth GGUF source, or paste the GGUF repo directly."
        }
        return "No GGUF source is configured for \(m.name). Pick a model with a GGUF source, or paste the GGUF repo in Download."
    }

    /// Quick-run "smart defaults" as serve-form fields (web quick-run, cookbook-hwfit.js:1838-1870):
    /// the smallest TP that holds the model in the active GPU pool, context scaled to the VRAM
    /// headroom, and GPU memory utilisation.
    public static func quickRunFields(_ m: FitModel, system: HWSystem?) -> [String: String] {
        let grp = system?.activeGroup
        let pool = grp?.useCount ?? system?.gpuCount ?? 1
        let count = Double(max(system?.gpuCount ?? 1, 1))
        let perGPU = grp?.vramEach ?? system?.gpuVramGb.map { $0 / count } ?? 20
        let gpuMem = perGPU > 0 ? perGPU : 20
        let need = (m.requiredGb ?? 0) > 0 ? m.requiredGb! : 10
        var opts = [1, 2, 4, 8, 16].filter { $0 <= pool }
        if pool > 0, !opts.contains(pool) { opts.append(pool) }
        let tp = opts.first { Double($0) * gpuMem >= need } ?? opts.last ?? 1
        let headroom = Double(tp) * gpuMem - need
        var ctx = m.contextLength ?? 8192
        if headroom < 4 { ctx = min(ctx, 4096) } else if headroom < 8 { ctx = min(ctx, 8192) } else if headroom < 16 { ctx = min(ctx, 16384) }
        var out = ["tp": String(tp), "ctx": String(ctx),
                   "gpu_mem": need / (Double(tp) * gpuMem) > 0.8 ? "0.95" : "0.90"]
        if let idx = grp?.indices, !idx.isEmpty { out["gpus"] = idx.prefix(tp).map(String.init).joined(separator: ",") }
        return out
    }
}
