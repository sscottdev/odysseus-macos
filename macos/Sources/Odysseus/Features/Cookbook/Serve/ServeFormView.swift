import AppKit
import OdysseusKit
import SwiftUI

/// The serve panel for one cached model (web cookbookServe.js `.hwfit-serve-panel`):
/// engine + target settings, per-engine options, the live launch command and Launch.
struct ServeForm: View {
    @Environment(ThemeStore.self) private var theme
    let model: CookbookServeModel
    let cached: CachedModel
    @State private var f: ServeFields
    @State private var manualCommand: String?
    @State private var advanced = false
    @State private var showCommand = false
    @State private var launching = false
    @State private var gate: CookbookServeModel.Gate?
    /// Gates the user already confirmed for this launch attempt.
    @State private var confirmed = CookbookServeModel.Overrides()
    @State private var replaceTask: ServeTask?
    @State private var autoLaunch = false
    @State private var probe: ServeGPUProbe?
    @State private var probing = false
    @State private var profile: ServeProfiles?
    @State private var fitNote: String?
    @State private var estimating = false

    /// Every checkbox field, so saved state can turn flags off as well as on.
    static let allFlags = [
        "trust_remote", "auto_tool", "reasoning_parser", "enforce_eager", "prefix_cache", "expert_parallel",
        "language_model_only", "disable_custom_all_reduce", "speculative", "moe_env", "flash_attn", "llama_cpu_overflow",
        "vision", "llama_no_mmap", "llama_no_warmup", "llama_speculative_mtp", "diff_offload", "diff_attention_slicing",
        "diff_vae_slicing",
    ]

    init(model: CookbookServeModel, cached: CachedModel) {
        self.model = model
        self.cached = cached
        var initial = model.fields(for: cached)
        var manual: String?
        if let seed = model.seed, seed.repo == cached.repoId {
            if let b = seed.overrides["backend"] ?? seed.fields?["backend"], !b.isEmpty, b != initial["backend"],
               ServeCommand.backendChoices(for: model.target).contains(b) {
                initial = model.defaults(for: cached, backend: b)
            }
            if let saved = seed.fields {
                for (k, v) in saved.text where !k.hasPrefix("_") { initial[k] = v }
                for k in Self.allFlags { initial.set(k, saved.on(k)) }
            }
            for (k, v) in seed.overrides { initial[k] = v }
            manual = seed.command
            _replaceTask = State(initialValue: seed.replace)
            _autoLaunch = State(initialValue: seed.launch)
        }
        _f = State(initialValue: initial)
        _manualCommand = State(initialValue: manual)
    }

    private var backend: String { f["backend"] }
    private var llamaCPU: Bool { backend == "llamacpp" && f["llama_mode"] == "cpu" }
    private var generated: String { ServeCommand.launchCommand(f, model: cached, target: model.target) }
    private var command: String { manualCommand ?? generated }
    private func on(_ backends: String...) -> Bool { backends.contains(backend) }

    var body: some View {
        let p = theme.palette
        VStack(alignment: .leading, spacing: 12) {
            if let replaceTask {
                HStack(spacing: 8) {
                    Text("Editing \(replaceTask.name) — Launch stops it and starts this configuration.")
                        .font(.ody(11)).foregroundStyle(p.accent)
                    Spacer()
                    OdyButton("Launch as new") { self.replaceTask = nil }
                }
            }
            if cached.status != "ready" || cached.hasIncomplete == true {
                warning("This model's download isn't complete yet (\(cached.size ?? "partial")). The serve will start but is likely to crash on a missing shard.")
            }
            if backend == "llamacpp" && f.on("vision") && cached.projectorGGUFs.isEmpty {
                warning("Vision is enabled, but no mmproj GGUF projector was found in the cached model scan. Download an mmproj-*.gguf for this model, then refresh.")
            }
            grid {
                field("Engine", "Inference engine: MLX, vLLM, SGLang, llama.cpp, Ollama, or Diffusers") {
                    menu("backend", ServeCommand.backendChoices(for: model.target).map { ($0, ServeCommand.label($0)) })
                }
                if on("llamacpp") {
                    field("Inference", "CPU = -ngl 0. GPU = -ngl 99. Unified = GPU offload plus GGML_CUDA_ENABLE_UNIFIED_MEMORY=1.") {
                        Picker("", selection: bind("llama_mode")) {
                            Text("CPU").tag("cpu"); Text("GPU").tag("gpu"); Text("Unified").tag("unified")
                        }
                        .pickerStyle(.segmented).labelsHidden().font(.ody(11))
                    }
                }
                field(model.server.isConda ? "conda env" : "venv / conda", "Path to a Python venv, or a Conda env name/path when the selected server uses Conda.") {
                    OdyField("~/venv or conda-env", text: bind("venv"))
                }
                field("Port", "HTTP port for the API server") { OdyField("8000", text: bind("port")) }
                if !llamaCPU {
                    field("GPUs", "Toggle which GPUs to use") {
                        HStack(spacing: 6) {
                            gpuButtons
                            if probing { ProgressView().controlSize(.mini) } else {
                                OdyIconButton(symbol: "gauge.with.dots.needle.50percent", label: "Probe GPUs") {
                                    Task { await probeGPUs() }
                                }
                                .help("Probe GPU memory and the processes using it")
                            }
                        }
                    }
                }
            }
            if let probe, !llamaCPU {
                GPUProbeList(probe: probe, target: model.target, client: model.client) { await probeGPUs() }
            }
            if on("llamacpp", "ollama") && cached.runnableGGUFs.count > 1 {
                field("GGUF File", "Choose the exact GGUF artifact to serve from this cached model folder.") {
                    menu("gguf_file", cached.runnableGGUFs.map { ($0.relPath, $0.label) })
                }
            }
            if on("vllm", "sglang", "llamacpp", "ollama", "mlx") {
                grid {
                    if on("vllm", "sglang", "llamacpp") {
                        field("Dtype", "Data type for weights. auto picks best for GPU") { menu("dtype", ["auto", "float16", "bfloat16"].map { ($0, $0) }) }
                    }
                    if on("vllm", "sglang") {
                        field("TP", "Tensor Parallelism — split model across N GPUs") { menu("tp", ["1", "2", "4", "8"].map { ($0, $0) }) }
                    }
                    field("Context", backend == "mlx" ? "MLX-LM has no context flag; this maps to --max-tokens." : "Max tokens per request.") {
                        HStack(spacing: 4) {
                            OdyField("8192", text: bind("ctx"))
                            if estimating { ProgressView().controlSize(.mini) } else {
                                OdyIconButton(symbol: "wand.and.stars", label: "Estimate the context that fits") {
                                    Task { await estimateContext() }
                                }
                                .help("Size the context to this model and the selected GPUs' memory")
                            }
                        }
                    }
                    if on("vllm", "sglang") {
                        field("Max Seqs", "Maximum concurrent requests. Lower = less memory.") { OdyField("4", text: bind("max_seqs")) }
                        field("GPU Mem", "Fraction of GPU memory (0.0–1.0). Lower if OOM") { OdyField("0.90", text: bind("gpu_mem")) }
                    }
                }
            }
            if let fitNote { Text(fitNote).font(.ody(10)).foregroundStyle(p.muted).fixedSize(horizontal: false, vertical: true) }
            if on("diffusers", "mlx_image") { diffusionSettings }

            disclosure("Advanced", isOn: $advanced) { advancedSection }
            disclosure(manualCommand == nil ? "Launch command" : "Launch command (edited)", isOn: $showCommand) { commandSection }

            HStack(spacing: 8) {
                OdyButton("Cancel") { withAnimation(Motion.fast) { model.expanded = nil } }
                ServePresetsControl(model: model, cached: cached, fields: f, command: command,
                                    manual: manualCommand != nil, apply: applyPreset)
                Spacer()
                if launching { ProgressView().controlSize(.small) }
                OdyButton(launching ? "Launching…" : (replaceTask == nil ? "Launch" : "Relaunch"), prominent: true) {
                    Task { await launch() }
                }
                .disabled(launching)
            }
        }
        .padding(14)
        .background(p.bg.opacity(0.6), in: .rect(cornerRadius: 10))
        .overlay(RoundedRectangle(cornerRadius: 10).stroke(p.border.opacity(0.6)))
        .task {
            if model.seed?.repo == cached.repoId { model.seed = nil }
            if autoLaunch { autoLaunch = false; await launch { $0.checkBackend = true } }
        }
        .onChange(of: model.target) { _, t in
            let choices = ServeCommand.backendChoices(for: t)
            if !choices.contains(backend) { f["backend"] = choices[0] }
        }
        .confirmationDialog(gateTitle, isPresented: Binding(get: { gate != nil }, set: { if !$0 { gate = nil } }), titleVisibility: .visible) {
            switch gate {
            case .portClash:
                Button("Stop & launch") { Task { await launch { $0.stopClashing = true } } }
                Button("Launch on next free port") { Task { await launch { $0.nextPort = true } } }
            case .noGPU:
                Button("Launch anyway", role: .destructive) { Task { await launch { $0.ignoreNoGPU = true } } }
            case .busyGPU:
                Button("Launch anyway", role: .destructive) { Task { await launch { $0.ignoreBusyGPU = true } } }
            case nil: EmptyView()
            }
            Button("Cancel", role: .cancel) { confirmed = .init() }
        } message: {
            Text(gateMessage)
        }
    }

    // MARK: Sections

    @ViewBuilder private var diffusionSettings: some View {
        grid {
            if on("diffusers") {
                field("Dtype", "Precision. bfloat16 recommended for Flux, float16 for SD") { menu("diff_dtype", ["bfloat16", "float16", "float32"].map { ($0, $0) }) }
                field("Device Map", "How to place model on GPUs. balanced = split evenly") { menu("diff_device_map", ["balanced", "auto", "sequential"].map { ($0, $0) }) }
            }
            field("Steps", "Default inference steps.") { OdyField("20", text: bind("diff_steps")) }
            if on("diffusers") { field("Guidance", "Classifier-free guidance scale.") { OdyField("3.5", text: bind("diff_guidance_scale")) } }
            field("Width", "Default output width") { OdyField("1024", text: bind("diff_width")) }
            field("Height", "Default output height") { OdyField("1024", text: bind("diff_height")) }
        }
    }

    @ViewBuilder private var advancedSection: some View {
        VStack(alignment: .leading, spacing: 12) {
            if on("vllm") {
                field("Served Name", "vLLM --served-model-name. Keeps the OpenAI model id stable when serving from a local path.") {
                    OdyField(cached.repoId, text: bind("served_model_name"))
                }
                field("Model Path", "Argument passed after `vllm serve`.") { OdyField(cached.repoId, text: bind("model_path")) }
                grid {
                    field("KV Cache", "vLLM --kv-cache-dtype. fp8 reduces KV memory for long context.") { menu("vllm_kv_cache_dtype", [("auto", "auto"), ("fp8", "fp8")]) }
                    field("Attention", "vLLM attention backend. auto = vLLM picks; FLASH_ATTN skips the FlashInfer JIT.") {
                        menu("vllm_attn_backend", [("", "auto")] + ["TRITON_ATTN", "FLASH_ATTN", "XFORMERS", "FLASHINFER", "TORCH_SDPA"].map { ($0, $0) })
                    }
                    field("Block Size", "vLLM --block-size. Blank = runtime default.") { OdyField("auto", text: bind("vllm_block_size")) }
                    field("Swap", "vLLM CPU swap space in GB. Blank/off omits the flag.") { OdyField("off", text: bind("swap")) }
                    field("Env Preset", "CUDA native sampler adds VLLM_TARGET_DEVICE=cuda and disables the FlashInfer sampler JIT.") {
                        menu("vllm_env_preset", [("", "None"), ("minimax_m3_cuda", "CUDA native sampler")])
                    }
                }
                adapterField("vllm_lora_modules", "LoRA Modules", "name=path, one per line or comma-separated. Adds --enable-lora --lora-modules.",
                             placeholder: "style=/path/to/lora or style=org/repo")
            }
            if on("vllm", "sglang") {
                field("Env", "Extra KEY=VALUE env-var pairs prepended to the launch (space-separated).") { OdyField("NCCL_P2P_DISABLE=1", text: bind("extra_env")) }
                checks {
                    check("trust_remote", "Trust Remote Code")
                    check("auto_tool", "Auto Tool Choice")
                    check("reasoning_parser", "Reasoning Parser" + (ServeCommand.reasoningParser(cached.repoId).map { " (\($0))" } ?? ""))
                    check("enforce_eager", "Disable CUDA Graphs")
                    check("prefix_cache", backend == "sglang" ? "Radix Cache" : "Prefix Caching")
                    check("expert_parallel", "Expert Parallel")
                    if on("vllm") {
                        check("language_model_only", "Language Model Only")
                        check("disable_custom_all_reduce", "Disable Custom All Reduce")
                        check("moe_env", "MoE Env Vars")
                        check("speculative", "Speculative")
                    }
                }
                grid {
                    if on("sglang") {
                        field("Decode Graph", "SGLang decode CUDA graph capture. off is safest but slower.") {
                            menu("sglang_decode_graph", [("", "auto"), ("bs16", "bs 16"), ("disabled", "off")])
                        }
                    }
                    if on("vllm") && f.on("speculative") {
                        field("Spec Method", "vLLM --speculative-config method") {
                            menu("spec_method", ["mtp", "qwen3_next_mtp", "eagle", "medusa", "ngram"].map { ($0, $0) })
                        }
                        field("Spec Tokens", "num_speculative_tokens") { OdyField("3", text: bind("spec_tokens")) }
                    }
                }
            }
            if on("llamacpp") { llamaAdvanced }
            if on("diffusers") {
                field("Negative", "Default negative prompt. Adds --negative-prompt.") { OdyField("", text: bind("diff_negative_prompt")) }
                adapterField("diff_lora", "LoRA", "Diffusers LoRA file/path(s), comma or newline separated. Adds --lora.",
                             placeholder: "/path/adapter.safetensors or org/repo")
                grid {
                    field("LoRA Scale", "Adds --lora-scale.") { OdyField("1.0", text: bind("diff_lora_scale")) }
                    field("Harmonize GPU", "Separate GPU for img2img/harmonize. Empty = same GPU") { OdyField("auto", text: bind("diff_harmonize_gpu")) }
                }
                checks {
                    check("diff_offload", "CPU Offload")
                    check("diff_attention_slicing", "Attention Slicing")
                    check("diff_vae_slicing", "VAE Slicing")
                }
            }
            if on("mlx_image") {
                grid {
                    field("Base model", "Optional runtime base model override. Adds --base-model.") { OdyField("auto", text: bind("mlx_base_model")) }
                    field("Style", "mflux built-in LoRA style. Adds --lora-style.") {
                        menu("mlx_lora_style", [("", "none")] + ["couple", "font", "home", "identity", "illustration", "portrait", "ppt",
                                                                  "sandstorm", "sparklers", "storyboard"].map { ($0, $0) })
                    }
                }
                adapterField("mlx_lora_paths", "LoRA Paths", "mflux LoRA paths/repos, comma or newline separated.",
                             placeholder: "org/lora or repo:file.safetensors")
                field("LoRA Scales", "Scales matching the paths. Adds --lora-scales.") { OdyField("0.8, 1.0", text: bind("mlx_lora_scales")) }
            }
            field("Extra args", "Appended verbatim to the launch command.") { OdyField("--flag value", text: bind("extra")) }
        }
    }

    @ViewBuilder private var llamaAdvanced: some View {
        grid {
            if !llamaCPU {
                field("Split Mode", "llama.cpp GPU placement. layer = default; tensor splits weights and KV across GPUs.") {
                    menu("llama_split_mode", [("", "default")] + ["layer", "tensor", "row", "none"].map { ($0, $0) })
                }
                field("Tensor Split", "GPU proportions, e.g. 50,50. Blank = auto.") { OdyField("auto", text: bind("llama_tensor_split")) }
                field("Main GPU", "--main-gpu index inside the visible GPU set.") { OdyField("auto", text: bind("llama_main_gpu")) }
            }
            field("KV Cache", "cache-type-k/v: q4_0 = smallest, q8_0 = long-context, f16 = full.") {
                menu("cache_type", [("", "default")] + ["q4_0", "q8_0", "f16"].map { ($0, $0) })
            }
            if !llamaCPU { field("CPU MoE", "n-cpu-moe: MoE expert layers to keep on CPU. 0 = all on GPU.") { OdyField("0", text: bind("n_cpu_moe")) } }
            field("Fit", "llama.cpp --fit.") { menu("llama_fit", [("", "default"), ("off", "off"), ("on", "on")]) }
            field("Batch", "Prompt batch size. Blank = default.") { OdyField("2048", text: bind("llama_batch_size")) }
            field("UBatch", "Physical micro-batch size. Blank = default.") { OdyField("512", text: bind("llama_ubatch_size")) }
            field("Parallel", "Parallel slots. Blank = default.") { OdyField("1", text: bind("llama_parallel")) }
            if f.on("llama_speculative_mtp") { field("MTP Tokens", "--spec-draft-n-max") { OdyField("3", text: bind("llama_spec_tokens")) } }
        }
        checks {
            if !llamaCPU {
                check("flash_attn", "Flash Attn")
                check("vision", "Vision")
            }
            check("llama_no_mmap", "No mmap")
            check("llama_no_warmup", "Skip warmup")
            check("llama_speculative_mtp", "MTP Spec")
        }
    }

    @ViewBuilder private var commandSection: some View {
        let p = theme.palette
        VStack(alignment: .leading, spacing: 6) {
            TextField("", text: Binding(get: { command }, set: { manualCommand = $0 == generated ? nil : $0 }), axis: .vertical)
                .textFieldStyle(.plain)
                .font(.ody(11))
                .lineLimit(2...12)
                .padding(8)
                .background(p.codeBg, in: .rect(cornerRadius: 6))
                .overlay(RoundedRectangle(cornerRadius: 6).stroke(p.border))
                .accessibilityLabel("Launch command")
            HStack(spacing: 6) {
                Text(manualCommand == nil ? "Built from the form. Edit to override." : "Edited by hand — form changes no longer apply.")
                    .font(.ody(10)).foregroundStyle(p.muted)
                Spacer()
                if manualCommand != nil { OdyButton("Reset") { manualCommand = nil } }
                OdyIconButton(symbol: "doc.on.doc", label: "Copy launch command") {
                    NSPasteboard.general.clearContents()
                    NSPasteboard.general.setString(command, forType: .string)
                }
            }
        }
    }

    private var gpuButtons: some View {
        let p = theme.palette
        let selected = Set(f["gpus"].split(separator: ",").map { $0.trimmingCharacters(in: .whitespaces) })
        let count = max(model.gpuCount, (selected.compactMap { Int($0) }.max() ?? -1) + 1, 1)
        return HStack(spacing: 4) {
            ForEach(0..<count, id: \.self) { i in
                let isOn = selected.contains(String(i))
                Button {
                    var s = selected
                    if isOn { s.remove(String(i)) } else { s.insert(String(i)) }
                    f["gpus"] = s.compactMap(Int.init).sorted().map(String.init).joined(separator: ",")
                } label: {
                    Text("\(i)").font(.ody(11, .semibold))
                        .frame(width: 24, height: 24)
                        .foregroundStyle(isOn ? p.accent : p.fg.opacity(0.7))
                        .background(isOn ? p.accent.opacity(0.15) : p.tint(6), in: .rect(cornerRadius: 6))
                        .overlay(RoundedRectangle(cornerRadius: 6).stroke(isOn ? p.accent.opacity(0.6) : p.border))
                }
                .buttonStyle(.plain)
                .accessibilityLabel("GPU \(i)")
                .accessibilityAddTraits(isOn ? .isSelected : [])
            }
        }
    }

    // MARK: GPU probe, context fit, presets

    private func probeGPUs() async {
        probing = true
        defer { probing = false }
        let t = model.target
        do { probe = try await model.client.serveGPUs(host: t.host, sshPort: t.sshPort) }
        catch { probe = ServeGPUProbe(ok: false, gpus: [], error: AppModel.describe(error)) }
    }

    /// Web `_runContextAuto`: fetch the model/hardware profile, estimate, apply, clamp to the trained limit.
    private func estimateContext() async {
        estimating = true
        defer { estimating = false }
        let t = model.target
        if profile == nil {
            profile = try? await model.client.serveProfiles(model: cached.repoId, modelPath: f["model_path"], host: t.host, sshPort: t.sshPort)
        }
        let fit = CookbookTools.contextFit(Self.fitInputs(cached, fields: f, profile: profile), fields: f,
                                           system: profile?.system?.error == nil ? profile?.system : nil)
        if let ctx = fit?.ctx {
            f["ctx"] = String(ctx)
            fitNote = "Auto \(ctx.formatted()) · \(fit?.reason ?? "")"
        } else {
            fitNote = fit?.reason ?? profile?.modelProbeError.flatMap { $0.isEmpty ? nil : $0 }
                ?? "No context estimate for this engine."
        }
        if let cap = profile?.modelCtxMax, cap > 0, let v = Int(f["ctx"]), v > cap { f["ctx"] = String(cap) }
    }

    private func applyPreset(_ p: ServePreset) {
        var next = p.fields["backend"].isEmpty || p.fields["backend"] == f["backend"] ? f
            : model.defaults(for: cached, backend: p.fields["backend"])
        for (k, v) in p.fields.text where !k.hasPrefix("_") { next[k] = v }
        for k in Self.allFlags { next.set(k, p.fields.on(k)) }
        f = next
        manualCommand = p.manualCommand
        model.notice = ("Loaded \"\(p.label)\"", false)
    }

    // MARK: Launch

    private func launch(_ confirm: (inout CookbookServeModel.Overrides) -> Void = { _ in }) async {
        launching = true
        defer { launching = false }
        confirm(&confirmed)
        confirmed.replace = replaceTask
        gate = await model.launch(cached, fields: f, command: command, overrides: confirmed)
        if gate == nil { confirmed = .init() }
    }

    private var gateTitle: String {
        switch gate {
        case let .portClash(port, _): port.isEmpty ? "Server already running" : "Port \(port) in use"
        case .noGPU: "No GPU detected"
        case .busyGPU: "GPU already in use"
        case nil: ""
        }
    }

    private var gateMessage: String {
        let where_ = model.target.host.isEmpty ? "local" : model.target.host
        switch gate {
        case let .portClash(port, names):
            return "\(names.count) model\(names.count == 1 ? "" : "s") already serving on \(where_) (\(names.joined(separator: ", ")))\(port.isEmpty ? "" : " on port \(port)"). Stop it first, or launch on the next free port?"
        case let .noGPU(engine):
            return "No GPU detected on \(where_). \(engine) needs a visible CUDA/ROCm accelerator to start — launching now will most likely crash early."
        case let .busyGPU(issues):
            return "GPU preflight found existing load on \(where_): \(issues.joined(separator: "; ")). Launch \(cached.shortName) anyway?"
        case nil: return ""
        }
    }

    // MARK: Building blocks

    private func bind(_ key: String) -> Binding<String> { Binding(get: { f[key] }, set: { f[key] = $0 }) }

    private func grid<C: View>(@ViewBuilder _ content: () -> C) -> some View {
        LazyVGrid(columns: [GridItem(.adaptive(minimum: 120, maximum: 240), spacing: 10, alignment: .topLeading)],
                  alignment: .leading, spacing: 10, content: content)
    }

    private func checks<C: View>(@ViewBuilder _ content: () -> C) -> some View {
        LazyVGrid(columns: [GridItem(.adaptive(minimum: 190, maximum: 260), spacing: 16, alignment: .leading)],
                  alignment: .leading, spacing: 8, content: content)
    }

    private func field<C: View>(_ title: String, _ help: String, @ViewBuilder _ content: () -> C) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(title).font(.ody(10, .semibold)).foregroundStyle(theme.palette.muted)
            content()
        }
        .help(help)
    }

    private func check(_ key: String, _ title: String) -> some View {
        Toggle(title, isOn: Binding(get: { f.on(key) }, set: { f.set(key, $0) })).toggleStyle(.ody)
    }

    private func menu(_ key: String, _ options: [(String, String)]) -> some View {
        let p = theme.palette
        let current = options.first { $0.0 == f[key] }?.1 ?? (f[key].isEmpty ? options.first?.1 ?? "" : f[key])
        return Menu {
            ForEach(options, id: \.0) { value, label in
                Button(label) { f[key] = value }
            }
        } label: {
            HStack(spacing: 6) {
                Text(current).font(.ody(12)).lineLimit(1).truncationMode(.middle)
                Spacer(minLength: 4)
                Image(systemName: "chevron.down").font(.system(size: 9, weight: .semibold)).foregroundStyle(p.muted)
            }
            .padding(.horizontal, 8).padding(.vertical, 6)
            .background(p.bg, in: .rect(cornerRadius: 6))
            .overlay(RoundedRectangle(cornerRadius: 6).stroke(p.border))
            .contentShape(.rect)
        }
        .menuStyle(.button)
        .buttonStyle(.plain)
        .menuIndicator(.hidden)
    }

    /// A list field with a "pick a cached adapter" menu (web `_cachedAdapterSelectHtml`).
    private func adapterField(_ key: String, _ title: String, _ help: String, placeholder: String) -> some View {
        let adapters = model.models.filter { $0.status == "ready" && $0.repoId != cached.repoId }
        return field(title, help) {
            HStack(spacing: 6) {
                OdyField(placeholder, text: bind(key))
                Menu {
                    if adapters.isEmpty { Text("No cached adapters found") }
                    ForEach(adapters) { a in
                        Button(a.shortName) { addAdapter(key, a) }
                    }
                } label: {
                    Image(systemName: "plus.circle").font(.system(size: 13))
                }
                .menuStyle(.button).buttonStyle(.plain).menuIndicator(.hidden)
                .help("Add a cached adapter")
                .accessibilityLabel("Add a cached adapter")
            }
        }
    }

    private func addAdapter(_ key: String, _ a: CachedModel) {
        let path = a.isLocalDir == true && !(a.path ?? "").isEmpty ? "\(a.path!)/\(a.repoId)" : a.repoId
        var next = path
        if key == "vllm_lora_modules" {
            let name = a.shortName.replacing(/[^A-Za-z0-9_.-]+/, with: "_")
            next = "\(name.isEmpty ? "adapter" : name)=\(path)"
        }
        var lines = f[key].split(whereSeparator: { $0 == "\n" || $0 == "," }).map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty }
        if !lines.contains(next) { lines.append(next) }
        f[key] = lines.joined(separator: ", ")
    }

    private func warning(_ text: String) -> some View {
        let p = theme.palette
        return HStack(alignment: .top, spacing: 6) {
            Image(systemName: "exclamationmark.triangle").font(.system(size: 11))
            Text(text).font(.ody(11)).fixedSize(horizontal: false, vertical: true)
        }
        .foregroundStyle(p.accent)
        .padding(8)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(p.accent.opacity(0.1), in: .rect(cornerRadius: 6))
        .overlay(RoundedRectangle(cornerRadius: 6).stroke(p.accent.opacity(0.4)))
    }

    private func disclosure<C: View>(_ title: String, isOn: Binding<Bool>, @ViewBuilder _ content: () -> C) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            Button { withAnimation(Motion.fast) { isOn.wrappedValue.toggle() } } label: {
                HStack(spacing: 6) {
                    Image(systemName: "chevron.right").font(.system(size: 9, weight: .semibold))
                        .rotationEffect(.degrees(isOn.wrappedValue ? 90 : 0))
                    Text(title).font(.ody(11, .semibold))
                }
                .foregroundStyle(theme.palette.fg.opacity(0.8))
                .contentShape(.rect)
            }
            .buttonStyle(.plain)
            if isOn.wrappedValue { content() }
        }
    }
}
