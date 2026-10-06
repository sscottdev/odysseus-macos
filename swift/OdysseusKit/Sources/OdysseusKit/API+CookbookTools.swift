import Foundation

// Cookbook tooling the serve form and Settings tab share: GPU preflight / kill,
// engine rebuild, SSH key + test, hardware profiles, and the context-fit estimate.
// Web sources: cookbookRunning.js (_gpuPreflightIssues), cookbookServe.js
// (_estimate*ContextFit, _loadContextProfile), cookbook-hwfit.js (_serverKeyCommand).

public enum CookbookTools {
    // MARK: GPU preflight (cookbookRunning.js:1817-1908)

    /// Only real model-server launches get the busy-GPU check.
    public static func needsGPUPreflight(cmd: String, repo: String) -> Bool {
        let c = cmd.lowercased(), r = repo.lowercased()
        if c.isEmpty || "\(r) \(c)".contains(/gpu-cleanup|sglang-kernel|mlx-lm|pip\s+install|python\d*\s+-m\s+pip/) { return false }
        return c.contains(/\b(vllm\s+serve|sglang(?:\.launch_server|\s+serve)|mlx_lm\.server|mlx_image_server\.py|diffusion_server\.py|llama-server|llama_cpp\.server|text-generation-launcher|aphrodite|ollama\s+(?:serve|run))\b/)
    }

    /// "0,2-3" → {0,2,3}; nil when blank (= every GPU).
    public static func selectedGPUIndexes(_ raw: String) -> Set<Int>? {
        var out = Set<Int>()
        for part in raw.split(separator: ",") {
            let p = part.trimmingCharacters(in: .whitespaces)
            if let m = p.wholeMatch(of: /(\d+)\s*-\s*(\d+)/), let a = Int(m.1), let b = Int(m.2) {
                for i in min(a, b)...max(a, b) { out.insert(i) }
            } else if let n = Int(p) {
                out.insert(n)
            }
        }
        return out.isEmpty ? nil : out
    }

    public static func gb(fromMb mb: Double?) -> String {
        guard let n = mb, n > 0 else { return "" }
        if n < 1024 { return "\(Int(n.rounded()))M" }
        return n >= 10240 ? "\(Int((n / 1024).rounded()))G" : String(format: "%.1fG", n / 1024)
    }

    /// Existing load on the selected GPUs that should make the user confirm a launch.
    public static func gpuPreflightIssues(_ probe: ServeGPUProbe, selected: Set<Int>?) -> [String] {
        let backend = (probe.backend ?? probe.source ?? "").lowercased()
        let cuda = backend.contains("cuda") || (probe.source ?? "").lowercased().contains("nvidia")
        var issues: [String] = []
        for g in probe.gpus ?? [] {
            let idx = g.index ?? 0
            if let selected, !selected.contains(idx) { continue }
            let procs = g.processes ?? []
            if !procs.isEmpty {
                for p in procs.prefix(3) {
                    let name = (p.name ?? "process").split(whereSeparator: { $0 == "/" || $0 == "\\" }).last.map(String.init) ?? "process"
                    let used = gb(fromMb: p.usedMb)
                    issues.append("GPU \(idx): \(name)\(p.pid.map { " #\($0)" } ?? "")\(used.isEmpty ? "" : " (\(used))")")
                }
                if procs.count > 3 { issues.append("GPU \(idx): +\(procs.count - 3) more process\(procs.count == 4 ? "" : "es")") }
                continue
            }
            let total = g.totalMb ?? 0, free = g.freeMb ?? 0, used = g.usedMb ?? 0
            let ratio = total > 0 ? free / total : 1
            if cuda && used > 4096 && ratio < 0.9 {
                issues.append("GPU \(idx): \(gb(fromMb: used)) already used (\(gb(fromMb: free)) free)")
            } else if !cuda && total > 0 && ratio < 0.2 {
                issues.append("\(g.name ?? "GPU \(idx)"): low free memory (\(gb(fromMb: free)) free of \(gb(fromMb: total)))")
            } else if !cuda && g.busy == true && total <= 0 {
                issues.append("\(g.name ?? "GPU \(idx)"): GPU device is busy")
            }
        }
        return issues
    }

    // MARK: SSH (cookbook-hwfit.js:2378-2393)

    public static func validSSHHost(_ host: String) -> Bool {
        host.wholeMatch(of: /[A-Za-z0-9._~-]+@[A-Za-z0-9._:-]+/) != nil
    }

    /// The one-liner that appends the Cookbook public key to the server's authorized_keys.
    public static func installKeyCommand(host: String, port: String, publicKey: String) -> String {
        func sq(_ s: String) -> String { "'" + s.replacingOccurrences(of: "'", with: #"'"'"'"#) + "'" }
        let remote = "KEY=\(sq(publicKey)) && mkdir -p ~/.ssh && chmod 700 ~/.ssh && touch ~/.ssh/authorized_keys && "
            + #"(grep -qxF "$KEY" ~/.ssh/authorized_keys || printf "%s\n" "$KEY" >> ~/.ssh/authorized_keys) && chmod 600 ~/.ssh/authorized_keys"#
        let p = port.trimmingCharacters(in: .whitespaces)
        return "ssh -o StrictHostKeyChecking=accept-new \(p.isEmpty || p == "22" ? "" : "-p \(p) ")\(host) \(sq(remote))"
    }

    // MARK: Context fit (cookbookServe.js:374-703)

    public struct Fit: Sendable, Equatable {
        public var ctx: Int?
        public var reason: String
    }

    /// Model facts the estimate needs (from the cached scan + `/api/hwfit/profiles`).
    public struct FitInputs: Sendable {
        public var name: String
        public var weightsGB: Double
        public var ctxMax: Int
        public var balancedProfileCtx: Int?
        public init(name: String, weightsGB: Double, ctxMax: Int, balancedProfileCtx: Int? = nil) {
            self.name = name; self.weightsGB = weightsGB; self.ctxMax = ctxMax; self.balancedProfileCtx = balancedProfileCtx
        }
    }

    static func paramsB(_ text: String) -> Double {
        guard let m = text.firstMatch(of: /(\d+(?:\.\d+)?)\s*([bBmMtT])\b/), let n = Double(m.1), n > 0 else { return 0 }
        switch m.2.lowercased() {
        case "t": return n * 1000
        case "b": return n
        case "m": return n / 1000
        default: return 0
        }
    }

    static func activeParams(_ lower: String, total: Double, moeHint: Regex<Substring>) -> Double {
        if let m = lower.firstMatch(of: /\ba(\d+(?:\.\d+)?)b\b/), let v = Double(m.1) { return v }
        return lower.contains(moeHint) ? min(total, 32) : total
    }

    static func roundDown(_ raw: Double, to step: Int) -> Int { max(1024, Int(raw) / step * step) }

    static func perGPU(_ sys: HWSystem, fallbackCount: Int) -> Double {
        if let v = (sys.activeGroup ?? sys.gpuGroups?.first)?.vramEach, v > 0 { return v }
        return (sys.gpuVramGb ?? 0) / Double(max(1, sys.gpuCount ?? fallbackCount))
    }

    /// Recommended context for the serve form's engine, or a reason it can't be estimated.
    public static func contextFit(_ m: FitInputs, fields f: ServeFields, system: HWSystem?) -> Fit? {
        let backend = f["backend"].isEmpty ? "vllm" : f["backend"]
        let sys = system ?? HWSystem()
        let lower = m.name.lowercased()
        let minimaxM3 = lower.contains("minimax") && lower.contains(/\bm3\b/)
        let modelMax = max(1024, m.ctxMax > 0 ? m.ctxMax : (minimaxM3 ? 1_048_576 : 131_072))
        let modelGB = m.weightsGB > 0 ? m.weightsGB : (minimaxM3 ? 240 : 0)
        let gpuIDs = f["gpus"].split(separator: ",").compactMap { Int($0.trimmingCharacters(in: .whitespaces)) }
        switch backend {
        case "vllm", "sglang":
            let tp = max(1, Int(f["tp"]) ?? (gpuIDs.isEmpty ? 1 : gpuIDs.count))
            let per = perGPU(sys, fallbackCount: max(1, gpuIDs.count))
            guard per > 0 else { return Fit(ctx: nil, reason: "scan hardware first to estimate context from VRAM") }
            guard modelGB > 0 else { return Fit(ctx: nil, reason: "model weight size unknown; scan model files or enter context manually") }
            let util = min(0.99, max(0.1, Double(f["gpu_mem"]) ?? 0.9))
            let budget = per * util, shard = modelGB / Double(tp)
            let free = budget - shard - max(1.5, budget * 0.035)
            if free <= 0 {
                return Fit(ctx: 1024, reason: String(format: "model shard %.1fG exceeds per-GPU usable %.1fG before KV", shard, budget))
            }
            let fp8 = f["vllm_kv_cache_dtype"].lowercased() == "fp8"
            let ctx: Int
            if minimaxM3 {
                let perTok = (29.25 / 1_048_576) * (fp8 ? 1 : 1.8)
                ctx = min(modelMax, max(1024, Int(free / perTok * 0.99) / 128 * 128))
            } else {
                let total = paramsB(m.name) > 0 ? paramsB(m.name) : max(1, modelGB / 0.58)
                let active = activeParams(lower, total: total, moeHint: /\bmoe\b|a\d+b|minimax|deepseek|mixtral|kimi-k2|glm-4\.5/)
                let perTok = max(0.00002, 0.000008 * active * (fp8 ? 0.55 : 1)) / Double(tp)
                ctx = min(modelMax, roundDown(free / perTok, to: 1024))
            }
            return Fit(ctx: ctx, reason: "~\(ctx.formatted()) tokens fits per-GPU KV (\(String(format: "%.1f", free))G free)")
        case "llamacpp", "ollama":
            if let p = m.balancedProfileCtx, p > 0 {
                return Fit(ctx: min(modelMax, p), reason: "profile Balanced fits scanned hardware")
            }
            guard modelGB > 0 else { return Fit(ctx: min(modelMax, 32768), reason: "model weight size unknown; using model limit fallback") }
            let mode = f["llama_mode"].lowercased()
            if backend == "llamacpp" && mode == "cpu" {
                return Fit(ctx: min(modelMax, 131_072), reason: "CPU mode uses system RAM; capped to trained limit")
            }
            let unified = backend == "llamacpp" && mode == "unified"
            let count = max(1, gpuIDs.isEmpty ? (Int(f["tp"]) ?? 1) : gpuIDs.count)
            let each = (sys.activeGroup ?? sys.gpuGroups?.first)?.vramEach ?? 0
            let vram = each > 0 ? each * Double(count) : (sys.gpuVramGb ?? 0)
            guard vram > 0 else { return Fit(ctx: min(modelMax, 32768), reason: "scan hardware first; using model limit fallback") }
            let ram = sys.totalRamGb ?? 0
            let pool = unified ? max(vram, sys.availableRamGb ?? 0, ram * 0.85) : vram
            let gpuUsable = max(1, vram - max(1, Double(count) * 0.6))
            let usable = unified ? max(1, pool - max(2, pool * 0.08)) : gpuUsable
            let free = usable - modelGB
            let kv = f["cache_type"].lowercased()
            let perTok = max(0.00008, modelGB / 7.5 * 0.0007 * (kv == "q4_0" ? 0.55 : kv == "f16" ? 1.9 : 1))
            if free <= 0 {
                return Fit(ctx: min(modelMax, 8192), reason: String(format: "model %.1fG exceeds usable %@ %.1fG before KV",
                                                                    modelGB, unified ? "unified memory" : "VRAM", usable))
            }
            var ctx = min(modelMax, roundDown(free / perTok, to: 1024))
            var suffix = ""
            if unified {
                let cap = min(modelMax, free >= 16 ? 131_072 : free >= 8 ? 65536 : 32768)
                if cap > ctx { ctx = cap; suffix = "; unified can spill into system RAM, slower than pure GPU" }
                if gpuUsable - modelGB > 0 {
                    let g = min(modelMax, roundDown((gpuUsable - modelGB) / perTok, to: 1024))
                    if g > ctx { ctx = g; suffix = "; at least the GPU estimate" }
                }
            }
            return Fit(ctx: ctx, reason: "~\(ctx.formatted()) tokens fits llama.cpp KV (\(String(format: "%.1f", free))G free \(unified ? "unified" : "VRAM")\(suffix))")
        case "mlx":
            let pool = max(sys.availableRamGb ?? 0, (sys.totalRamGb ?? 0) * 0.75)
            guard pool > 0 else { return Fit(ctx: min(modelMax, 32768), reason: "scan Apple memory first; using model limit fallback") }
            guard modelGB > 0 else { return Fit(ctx: min(modelMax, 32768), reason: "model weight size unknown; using MLX fallback") }
            let usable = max(1, pool - max(4, pool * 0.1))
            let free = usable - modelGB
            let total = paramsB(lower) > 0 ? paramsB(lower) : max(1, modelGB / 0.58)
            let perTok = max(0.00002, 0.0000065 * activeParams(lower, total: total, moeHint: /moe|minimax|deepseek|mixtral|kimi-k2/))
            if free <= 0 {
                return Fit(ctx: min(modelMax, 2048), reason: String(format: "model %.1fG exceeds usable unified memory %.1fG before KV", modelGB, usable))
            }
            let ctx = min(modelMax, roundDown(free / perTok, to: 1024))
            return Fit(ctx: ctx, reason: "MLX --max-tokens from unified memory (\(String(format: "%.1f", free))G free)")
        default:
            return nil
        }
    }

    // MARK: Backend install check (cookbook-hwfit.js:43-129)

    /// The Dependencies package a launch engine needs (nil = no check).
    public static func dependencyPackage(backend: String, model: String) -> String? {
        let n = model.lowercased()
        if backend == "diffusers" && n.contains("boogu") { return "boogu" }
        if backend == "diffusers" && n.contains("krea") { return "krea" }
        return ["vllm": "vllm", "sglang": "sglang", "llamacpp": "llama_cpp", "mlx": "mlx_lm",
                "mlx_image": "mflux", "diffusers": "diffusers"][backend]
    }
}

// MARK: - Responses

public struct SSHKeyReply: Decodable, Sendable {
    public var configured: Bool?
    public var ok: Bool?
    public var publicKey: String?
    public var error: String?
}

public struct SSHTestReply: Decodable, Sendable {
    public var stdout: String?
    public var stderr: String?
    public var exitCode: Int?
    public var connected: Bool { exitCode == 0 && (stdout ?? "").trimmingCharacters(in: .whitespacesAndNewlines).hasPrefix("ok") }
    public var failure: String {
        let s = [stderr, stdout].compactMap { $0?.trimmingCharacters(in: .whitespacesAndNewlines) }.first { !$0.isEmpty }
        return String((s ?? "exit \(exitCode ?? -1)").prefix(240))
    }
}

public struct CookbookOKReply: Decodable, Sendable {
    public var ok: Bool?
    public var output: String?
    public var error: String?
    public var platform: String?
}

/// `GET /api/hwfit/profiles` (only the fields the serve form reads).
public struct ServeProfiles: Decodable, Sendable {
    public struct Profile: Decodable, Sendable { public var key: String?; public var label: String?; public var ctx: Int? }
    public var system: HWSystem?
    public var profiles: [Profile]?
    public var modelCtxMax: Int?
    public var modelWeightsGb: Double?
    public var modelProbeError: String?
    public var error: String?
    public var balancedCtx: Int? {
        let ps = profiles ?? []
        return (ps.first { $0.key?.lowercased() == "balanced" } ?? ps.first { ($0.ctx ?? 0) > 0 })?.ctx
    }
}

extension OdysseusClient {
    public func cookbookSSHKey(generate: Bool = false) async throws -> SSHKeyReply {
        if generate {
            var req = request("api/cookbook/ssh-key", method: "POST")
            req.setValue("application/json", forHTTPHeaderField: "Content-Type")
            req.httpBody = Data("{}".utf8)
            return try await send(req)
        }
        return try await getJSON("api/cookbook/ssh-key")
    }

    public func cookbookTestSSH(host: String, sshPort: String) async throws -> SSHTestReply {
        struct Body: Encodable { var host: String; var sshPort: String? }
        return try await sendJSON("api/cookbook/test-ssh", body: Body(host: host, sshPort: sshPort.isEmpty ? nil : sshPort))
    }

    /// Installs tmux + huggingface_hub on a fresh server and reports its platform.
    public func cookbookSetup(host: String, sshPort: String) async throws -> CookbookOKReply {
        struct Body: Encodable { var host: String; var sshPort: String? }
        return try await sendJSON("api/cookbook/setup", body: Body(host: host, sshPort: sshPort.isEmpty ? nil : sshPort))
    }

    public func cookbookKillPID(_ pid: Int, signal: String = "TERM", host: String, sshPort: String) async throws -> CookbookOKReply {
        struct Body: Encodable { var pid: Int; var signal: String; var host: String?; var sshPort: String? }
        return try await sendJSON("api/cookbook/kill-pid", body: Body(pid: pid, signal: signal, host: host.isEmpty ? nil : host,
                                                                     sshPort: sshPort.isEmpty ? nil : sshPort))
    }

    /// Clears the cached llama.cpp build so the next serve recompiles (optionally pulling source first).
    public func cookbookRebuildEngine(host: String, sshPort: String, updateSource: Bool) async throws -> InstallReply {
        struct Body: Encodable { var engine = "llamacpp"; var remoteHost: String?; var sshPort: String?; var updateSource: Bool }
        return try await sendJSON("api/cookbook/rebuild-engine", body: Body(remoteHost: host.isEmpty ? nil : host,
                                                                           sshPort: sshPort.isEmpty ? nil : sshPort, updateSource: updateSource))
    }

    public func serveProfiles(model: String, modelPath: String = "", host: String, sshPort: String) async throws -> ServeProfiles {
        var q = ["model": model]
        if !modelPath.isEmpty, modelPath != model { q["model_path"] = modelPath }
        if !host.isEmpty { q["host"] = host; if !sshPort.isEmpty { q["ssh_port"] = sshPort } }
        return try await getJSON("api/hwfit/profiles", query: q)
    }
}

// MARK: - Background status (cookbookRunning.js:4262-4380)

public struct CookbookActivitySummary: Sendable, Equatable {
    public enum Tone: Sendable { case active, error, done }
    /// Short status for an indicator ("loading 45%", "ready", "cooking", "downloading 12%", "error", "done").
    public var text: String?
    public var tone: Tone?
    /// Running or ready tasks.
    public var active: Int
    public var errors: Int

    /// From `/api/cookbook/tasks/status`, the way the web's background monitor reads it.
    public init(_ tasks: [RunningTaskStatus]) {
        let live = tasks.filter { $0.status == "running" || $0.status == "ready" }
        active = live.count
        errors = tasks.filter { $0.status == "error" }.count
        if let t = live.first {
            tone = .active
            if t.type == "serve" {
                text = (t.progress?.isEmpty == false ? t.progress : nil) ?? (t.status == "ready" ? "ready" : "cooking")
            } else {
                let pct = CookbookDownloads.fraction(fromProgress: t.progress ?? "").map { "\(Int(($0 * 100).rounded()))%" }
                text = pct.map { "downloading \($0)" } ?? "downloading"
            }
        } else if errors > 0 {
            text = "error"; tone = .error
        } else if tasks.contains(where: { $0.status == "completed" }) {
            text = "done"; tone = .done
        } else {
            text = nil; tone = nil
        }
    }
}
