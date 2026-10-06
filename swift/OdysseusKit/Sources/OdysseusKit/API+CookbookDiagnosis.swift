import Foundation

// Cookbook diagnosis, scheduled serves and the dependency panel.
// Web spec: static/js/cookbook-diagnosis.js, static/js/cookbookSchedule.js,
// static/js/cookbook.js (_fetchDependencies), routes/shell_routes.py,
// routes/cookbook_routes.py (/api/cookbook/tasks/status), routes/task/task_routes.py.

// MARK: - Diagnosis engine (cookbook-diagnosis.js ERROR_PATTERNS)

/// What a fix button does. The serve-form edits of the web ("Edit serve",
/// "Check HF token") have no counterpart outside the serve panel and are left out.
public enum DiagnosisFix: Sendable, Equatable {
    case copy(String)
    /// External link (HuggingFace model page / gated-repo settings).
    case open(URL)
    /// Jump to the Dependencies panel, focused on this package.
    case dependency(String)
    /// Shell command run on the task's host, output shown inline.
    case run(String)
    /// Change to the serve command (web: _serveAutoRetry*).
    case adjust(CommandEdit)
}

public struct DiagnosisAction: Sendable, Equatable {
    public var label: String
    public var fix: DiagnosisFix
    public init(_ label: String, _ fix: DiagnosisFix) { self.label = label; self.fix = fix }
}

public struct CookbookDiagnosis: Sendable, Equatable {
    public var message: String
    public var suggestion: String
    public var actions: [DiagnosisAction]
}

/// A serve-command rewrite, mirroring cookbookRunning.js `_serveAutoRetry`,
/// `_serveAutoRetryReplace` and `_serveAutoRetryRemove`.
public enum CommandEdit: Sendable, Equatable {
    case replace(flag: String, value: String)
    case append(String)
    case remove(String)
    case prepend(String)

    public func apply(to cmd: String) -> String {
        func flagValue(_ flag: String) -> String { NSRegularExpression.escapedPattern(for: flag) + #"\s+\S+"# }
        switch self {
        case let .replace(flag, value):
            var out = cmd
            // The two decode-graph flags are mutually exclusive in SGLang.
            if flag == "--cuda-graph-backend-decode" {
                out = out.replacingOccurrences(of: #"\s+--cuda-graph-max-bs-decode(?:\s+\S+|=\S+)"#, with: "",
                                               options: .regularExpression)
            }
            if let r = out.range(of: flagValue(flag), options: .regularExpression) {
                out.replaceSubrange(r, with: "\(flag) \(value)")
                return out
            }
            return out.isEmpty ? "\(flag) \(value)" : "\(out) \(flag) \(value)"
        case let .append(arg):
            if cmd.contains(arg) { return cmd }
            return cmd.isEmpty ? arg : "\(cmd) \(arg)"
        case let .remove(flag):
            var out = cmd
            if let r = out.range(of: flagValue(flag), options: .regularExpression) { out.removeSubrange(r) }
            return out.replacingOccurrences(of: #"\s{2,}"#, with: " ", options: .regularExpression)
                .trimmingCharacters(in: .whitespaces)
        case let .prepend(prefix):
            return prefix + cmd
        }
    }
}

public enum CookbookDiagnoser {
    private struct Rule: Sendable {
        var test: @Sendable (String) -> Bool
        var message: String
        var suggestion: String?
        var actions: @Sendable (_ text: String, _ python: String) -> [DiagnosisAction]
    }

    private static func rx(_ pattern: String) -> NSRegularExpression {
        try! NSRegularExpression(pattern: pattern, options: [.caseInsensitive])
    }

    private static func matches(_ pattern: String) -> @Sendable (String) -> Bool {
        let re = rx(pattern)
        return { re.firstMatch(in: $0, range: NSRange($0.startIndex..., in: $0)) != nil }
    }

    static func capture(_ pattern: String, in text: String) -> String? {
        let re = rx(pattern)
        guard let m = re.firstMatch(in: text, range: NSRange(text.startIndex..., in: text)) else { return nil }
        for i in 1..<max(m.numberOfRanges, 1) {
            if let r = Range(m.range(at: i), in: text) { return String(text[r]) }
        }
        return nil
    }

    private static func hf(_ repo: String) -> URL { URL(string: "https://huggingface.co/" + repo)! }
    private static let gatedSettings = URL(string: "https://huggingface.co/settings/gated-repos")!

    /// Same as the healthy-server suppression in the web's traceback rules.
    private static let healthy = matches(#"Application startup complete|"GET \/v1\/[^"]+ HTTP\/[\d.]+" 2\d\d|Uvicorn running on"#)

    private static func tail(_ s: String, _ n: Int) -> String { String(s.suffix(n)) }

    private static func r(_ pattern: String, _ message: String, _ suggestion: String? = nil,
                          _ actions: @escaping @Sendable (String, String) -> [DiagnosisAction] = { _, _ in [] }) -> Rule {
        Rule(test: matches(pattern), message: message, suggestion: suggestion, actions: actions)
    }

    private static func replace(_ label: String, _ flag: String, _ value: String) -> DiagnosisAction {
        DiagnosisAction(label, .adjust(.replace(flag: flag, value: value)))
    }

    private static func append(_ label: String, _ arg: String) -> DiagnosisAction {
        DiagnosisAction(label, .adjust(.append(arg)))
    }

    static let gpuCleanupCommand = """
    set -u
    echo "[odysseus] Clearing GPU compute processes..."
    if command -v nvidia-smi >/dev/null 2>&1; then
      pids="$(nvidia-smi --query-compute-apps=pid --format=csv,noheader,nounits 2>/dev/null | tr -d " " | grep -E "^[0-9]+$" | sort -u)"
      if [ -z "$pids" ]; then
        echo "[odysseus] No NVIDIA compute processes found."
        exit 0
      fi
      echo "[odysseus] GPU PIDs: $pids"
      ps -fp $pids 2>/dev/null || true
      echo "[odysseus] Sending TERM..."
      kill -TERM $pids || true
      sleep 3
      alive=""
      for pid in $pids; do
        if kill -0 "$pid" 2>/dev/null; then alive="$alive $pid"; fi
      done
      if [ -n "$alive" ]; then
        echo "[odysseus] Force killing remaining GPU PIDs:$alive"
        kill -KILL $alive || true
      fi
      sleep 1
      remaining="$(nvidia-smi --query-compute-apps=pid,process_name,used_memory --format=csv,noheader,nounits 2>/dev/null | sed "/^$/d" || true)"
      if [ -n "$remaining" ]; then
        echo "[odysseus] GPU processes still remain:"
        echo "$remaining"
        exit 2
      fi
      echo "[odysseus] GPU cleanup complete. No NVIDIA compute processes remain."
    else
      echo "[odysseus] nvidia-smi not found; falling back to common model-server process cleanup."
      pkill -TERM -f "sglang.launch_server|vllm|llama-server|text-generation-launcher|aphrodite" || true
      sleep 3
      pkill -KILL -f "sglang.launch_server|vllm|llama-server|text-generation-launcher|aphrodite" || true
      echo "[odysseus] Fallback cleanup complete."
    fi
    """

    // First match wins, so order matters exactly as in the web table.
    private static let rules: [Rule] = [
        r(#"tmux is required|tmux.*not found|tmux:\s*command not found|command not found:\s*tmux|No such file or directory:\s*['"]?tmux"#,
          "tmux is missing on this server.",
          "Suggested action: open Dependencies and install tmux on the selected server.") { _, _ in [
            .init("Open tmux dependency", .dependency("tmux")),
            .init("Copy apt install", .copy("sudo apt install -y tmux")),
            .init("Copy pacman install", .copy("sudo pacman -S --needed tmux")),
          ] },
        r(#"Port \d+ is already serving|port is occupied by a different model|choose another port before launching"#,
          "Serve port is already occupied by another model.",
          "Suggested action: stop the old server or choose a different port before relaunching.") { _, _ in [
            .init("Copy check command", .copy("curl http://127.0.0.1:PORT/v1/models")),
          ] },
        r(#"No available memory for the cache blocks|Available KV cache memory:.*-"#,
          "No GPU memory left for KV cache after loading model.") { _, _ in [
            replace("Retry with GPU mem 0.95", "--gpu-memory-utilization", "0.95"),
            replace("Retry with context 2048", "--max-model-len", "2048"),
            replace("Retry with more GPUs (TP=8)", "--tensor-parallel-size", "8"),
          ] },
        r(#"warming up sampler|max_num_seqs.*gpu_memory_utilization"#,
          "OOM during warmup. Lower GPU memory or max sequences.") { _, _ in [
            replace("Retry with GPU mem 0.80", "--gpu-memory-utilization", "0.80"),
            append("Retry with --max-num-seqs 64", "--max-num-seqs 64"),
            append("Retry with --max-num-seqs 32", "--max-num-seqs 32"),
          ] },
        r(#"Loaded weights leave no GPU memory for the KV cache under --mem-fraction-static|Raise --mem-fraction-static above"#,
          "SGLang static memory fraction is too low for the loaded weights.",
          "Suggested action: retry with --mem-fraction-static 0.80 so weights fit and KV cache can still allocate.") { _, _ in [
            replace("Retry mem 0.80", "--mem-fraction-static", "0.80"),
            replace("Retry mem 0.82", "--mem-fraction-static", "0.82"),
          ] },
        r(#"get_paged_mqa_logits_metadata|deepseek_v4_backend\.py|paged_mqa_metadata\.cuh:113.*CUDA error:\s*invalid argument"#,
          "SGLang DeepSeek-V4 attention metadata kernel failed on this GPU/runtime.",
          "Suggested action: stop retrying graph/memory tweaks for this exact FP8 command. SGLang’s RTX PRO 6000 recipe uses the original deepseek-ai/DeepSeek-V4-Flash checkpoint with --moe-runner-backend marlin, not the converted sgl-project FP8 checkpoint. Try that recipe/checkpoint, official SGLang container/nightly, or supported Hopper/Blackwell hardware.") { text, _ in [
            .init("Copy error", .copy(text.trimmingCharacters(in: .whitespacesAndNewlines))),
          ] },
        r(#"Capture cuda graph failed|cuda graph failed|paged_mqa_metadata|cuda-graph-backend-decode|cuda-graph-max-bs-decode|CUDA error:\s*invalid argument"#,
          "SGLang failed while capturing decode CUDA graphs.",
          "Suggested action: disable SGLang decode CUDA graph for this launch. DeepSeek-V4 is reaching graph capture, but this kernel is failing on the target hardware.") { _, _ in [
            replace("Disable decode graph", "--cuda-graph-backend-decode", "disabled"),
            replace("Retry mem 0.80", "--mem-fraction-static", "0.80"),
          ] },
        r(#"CUDA out of memory|torch\.cuda\.OutOfMemoryError|CUDA error: out of memory"#,
          "GPU ran out of memory. Try more GPUs (higher TP) or lower context.") { _, _ in [
            replace("Retry with TP=2", "--tensor-parallel-size", "2"),
            replace("Retry with TP=4", "--tensor-parallel-size", "4"),
            replace("Retry with GPU mem 0.80", "--gpu-memory-utilization", "0.80"),
            replace("Retry with context 4096", "--max-model-len", "4096"),
            append("Retry with --enforce-eager", "--enforce-eager"),
          ] },
        r(#"not divisible by weight quantization|quantization block"#,
          "FP8 MoE quantization is incompatible with this tensor-parallel split.",
          "Suggested action: retry with a lower tensor-parallel size, such as TP=4 or TP=2. If it still fails, use a non-FP8/GGUF version of the model.") { _, _ in [
            replace("Retry with TP=4", "--tensor-parallel-size", "4"),
            replace("Retry with TP=2", "--tensor-parallel-size", "2"),
          ] },
        r(#"There is no module or parameter named ['"]lm_head\.input_scale['"]|lm_head\.input_scale|weight_scale_2"#,
          "vLLM cannot load this ModelOpt LM-head quantized checkpoint with the current runtime.",
          "Suggested action: upgrade vLLM through the environment that provides this CLI (package manager, venv, Docker image, or source checkout), or choose a compatible checkpoint.") { _, _ in [
            .init("Open Dependencies", .dependency("vllm")),
            .init("Copy upgrade hint", .copy("Upgrade the vLLM environment that provides the selected vllm CLI, or use a compatible checkpoint. Do not assume Odysseus owns PATH/system/source/Docker installs.")),
          ] },
        r(#"not divisib|must be divisible|attention heads.*divisible"#,
          "Tensor parallel size incompatible with model dimensions.") { _, _ in [
            replace("Retry with TP=1", "--tensor-parallel-size", "1"),
            replace("Retry with TP=2", "--tensor-parallel-size", "2"),
            replace("Retry with TP=4", "--tensor-parallel-size", "4"),
          ] },
        r(#"Too large swap space|swap space.*total CPU memory"#,
          "Swap space too large for available CPU memory.") { _, _ in [
            .init("Retry without swap", .adjust(.remove("--swap-space"))),
            replace("Retry with swap 1", "--swap-space", "1"),
          ] },
        r(#"swap space|not enough.*memory.*cpu|Cannot allocate memory"#,
          "Not enough CPU RAM or swap space.") { _, _ in [
            .init("Retry without swap", .adjust(.remove("--swap-space"))),
            replace("Lower max context to 4096", "--max-model-len", "4096"),
          ] },
        r(#"unrecognized arguments:\s*--swap-space"#,
          "--swap-space was removed in newer vLLM versions. Remove it from the command.") { _, _ in [
            .init("Retry without swap", .adjust(.remove("--swap-space"))),
          ] },
        r(#"Address already in use|bind.*address.*in use"#,
          "Port is already in use. Another server may be running.") { _, _ in [
            .init("Kill existing vLLM", .run("pkill -f vllm")),
            replace("Use port 8001", "--port", "8001"),
          ] },
        r(#"No CUDA GPUs are available|no GPU.*found|CUDA_VISIBLE_DEVICES.*invalid"#,
          "No GPUs visible. Check your GPU selection or driver.",
          "Suggested action: clear the Cookbook GPU selection (use all GPUs) or check the driver."),
        r(#"403 Forbidden|401 Unauthorized|Access to model.*is restricted|gated repo|not in the authorized list|awaiting a review"#,
          "Gated model. Your HF token IS being sent — but its account must be granted access first: open the model page, accept the license, and wait for approval (Meta models can take a while).") { text, _ in
            let repo = capture(#"Access to model\s+(\S+)\s+is restricted"#, in: text)
                ?? capture(#"huggingface\.co\/([^\s/]+\/[^\s/]+)"#, in: text)
            return [.init("Request access on HF", .open(repo.map(hf) ?? gatedSettings))]
        },
        r(#"Weights for this component appear to be missing|load the component before passing"#,
          "Single-file checkpoint needs a base model for missing components (text encoder, VAE). The base model may be gated — accept the license and set your HF token.") { text, _ in
            let repo = capture(#"Access to model\s+(\S+)\s+is restricted"#, in: text) ?? capture(#"config=([^\s,)]+)"#, in: text)
            if let repo { return [.init("Request access to base model", .open(hf(repo)))] }
            if let model = capture(#"load model from\s+(\S+)"#, in: text) {
                let trimmed = model.hasSuffix(".") ? String(model.dropLast()) : model
                return [.init("Request access to base model", .open(hf(trimmed)))]
            }
            return []
        },
        r(#"OmniGen2Pipeline|module diffusers has no attribute .*Pipeline|custom_pipeline=.*failed"#,
          "This image model uses a custom Diffusers pipeline that your launch environment does not know yet.") { text, _ in [
            .init("Update image dependencies", .dependency("diffusers")),
            .init("Copy diagnosis", .copy(text)),
          ] },
        r(#"Entry Not Found.*model_index\.json|Could not load model.*Check diffusers"#,
          "Single-file model may need an explicit base config. Add --single-file-config <repo_or_path> if the checkpoint is missing components.") { text, _ in
            let repo = capture(#"Access to model\s+(\S+)\s+is restricted"#, in: text)
            return [.init("Request access to base model", .open(repo.map(hf) ?? gatedSettings))]
        },
        r(#"does not appear to have a file named|not a valid model|No such file or directory.*model"#,
          "Model path or ID not found.",
          "Suggested action: check the model name or path in the serve settings."),
        r(#"NCCL error|ncclSystemError|ncclInternalError"#,
          "Multi-GPU communication (NCCL) failed.") { _, _ in [
            replace("Set TP to 1 (single GPU)", "--tensor-parallel-size", "1"),
            append("Enable enforce eager", "--enforce-eager"),
          ] },
        r(#"memory capacity is unbalanced|Some GPUs may be occupied by other processes|pre_model_load_memory=.*local_gpu_memory"#,
          "SGLang refused to start because free GPU memory is uneven across the selected tensor-parallel GPUs.",
          "Suggested action: run Clear GPUs, then relaunch. If it still fails, choose only equally free GPUs or lower TP/context.") { _, _ in [
            .init("Clear GPUs", .run(gpuCleanupCommand)),
            .init("Copy clear command", .copy(gpuCleanupCommand)),
            replace("Set TP to 1", "--tp", "1"),
            replace("Lower context", "--context-length", "32768"),
          ] },
        r(#"KV cache.*too (small|large)|max_model_len.*exceeds|maximum.*context"#,
          "Context length too large for available GPU memory.") { _, _ in [
            replace("Lower to 8192", "--max-model-len", "8192"),
            replace("Lower to 4096", "--max-model-len", "4096"),
            replace("Lower to 2048", "--max-model-len", "2048"),
          ] },
        r(#"vllm.*command not found|No module named vllm"#,
          "vLLM is not installed or not in PATH.") { _, _ in [
            .init("Open Dependencies", .dependency("vllm")),
          ] },
        r(#"sgl_kernel[\s\S]*(Python\.h|libnuma\.so\.1|common_ops|libnvrtc\.so)|(?:Python\.h|libnuma\.so\.1|common_ops|libnvrtc\.so)[\s\S]*sgl_kernel|Could not load any common_ops library|Please ensure sgl_kernel is properly installed"#,
          "SGLang native kernel/runtime is missing or mismatched on this server.",
          "Suggested action: relaunch with Odysseus’ venv CUDA library path fix. If the venv does not contain the matching NVIDIA runtime libs, run Repair sglang-kernel.") { _, py in
            let repair = "\(py) -m pip install -U --force-reinstall --no-cache-dir sglang-kernel"
            return [
                .init("Repair sglang-kernel", .run(repair)),
                .init("Copy repair command", .copy(repair)),
                .init("Copy OS package command", .copy("sudo apt-get install -y libnuma-dev python3.12-dev build-essential")),
                .init("Open Dependencies", .dependency("sglang")),
            ]
        },
        r(#"sglang.*command not found|No module named sglang|SGLang is not installed"#,
          "SGLang is not installed or not in PATH.") { _, _ in [
            .init("Open Dependencies", .dependency("sglang")),
            .init("Copy install command", .copy(#"python3 -m pip install "sglang[all]""#)),
          ] },
        r(#"No module named ['"]?mlx_lm|mlx_lm.*command not found|MLX is not installed|MLX LM is not installed"#,
          "MLX LM is not installed on this server.",
          "Suggested action: install mlx-lm in the selected Python environment. MLX serving is intended for Apple Silicon Macs.") { _, py in [
            .init("Install MLX LM", .run("\(py) -m pip install -U mlx-lm")),
            .init("Open Dependencies", .dependency("mlx_lm")),
            .init("Copy install command", .copy("python3 -m pip install -U mlx-lm")),
          ] },
        r(#"mflux-generate-qwen.*not found|mflux-generate.*not found|MLX image serving requires mflux|No module named ['"]?mflux"#,
          "MLX image serving requires mflux on this Apple Silicon server.",
          "Suggested action: install mflux in the selected Python environment. This is for MLX image generation, not text MLX-LM.") { _, _ in [
            .init("Open Dependencies", .dependency("mflux")),
            .init("Copy install command", .copy("python3 -m pip install -U mflux fastapi uvicorn")),
          ] },
        r(#"Unable to quantize model of type <class ['"]mlx_lm\.models\.switch_layers\.QuantizedSwitchLinear['"]>|QuantizedSwitchLinear"#,
          "MLX-LM tried to quantize an already-quantized DeepSeek switch layer.",
          "Suggested action: relaunch from the cached local snapshot path. Odysseus now rewrites MLX repo-id launches to the newest local Hugging Face snapshot when it exists on the selected Mac.") { text, _ in [
            .init("Open Dependencies", .dependency("mlx_lm")),
            .init("Copy error", .copy(text.trimmingCharacters(in: .whitespacesAndNewlines))),
          ] },
        r(#"No accelerator \(CUDA, XPU, HPU, NPU, MUSA, MPS\) is available|Triton is not supported on current platform"#,
          "SGLang needs a visible GPU/accelerator on this server.",
          "Suggested action: switch this serve config to llama.cpp for CPU/local serving, or choose a GPU server."),
        r(#"flashinfer.*version.*does not match|flashinfer-cubin version"#,
          "FlashInfer version mismatch.") { _, _ in [
            .init("Auto-fix: bypass version check", .adjust(.prepend("FLASHINFER_DISABLE_VERSION_CHECK=1 "))),
          ] },
        r(#"torch\.cuda\.is_available\(\).*False|No CUDA runtime"#,
          "vLLM needs a visible CUDA/ROCm GPU.",
          "Suggested action: switch this serve config to llama.cpp for CPU/local serving, or choose a GPU server."),
        r(#"Engine core initialization failed"#,
          "vLLM engine failed to start. Check the error above.") { _, _ in [
            append("Retry with --enforce-eager", "--enforce-eager"),
            replace("Retry with context 4096", "--max-model-len", "4096"),
            replace("Lower GPU mem to 0.80", "--gpu-memory-utilization", "0.80"),
          ] },
        r(#"weight_loader.*unexpected keyword|Unexpected key.*state_dict"#,
          "Model format incompatible with this vLLM version.") { _, _ in [
            append("Try trust remote code", "--trust-remote-code"),
          ] },
        r(#"enable-auto-tool-choice requires --tool-call-parser"#,
          "Auto tool choice needs a tool call parser.") { _, _ in [
            append("Retry with --tool-call-parser hermes", "--tool-call-parser hermes"),
          ] },
        r(#"Please pass.*trust.remote.code=True|contains custom code which must be executed to correctly load"#,
          "Model requires custom code. Enable --trust-remote-code.") { _, _ in [
            append("Retry with --trust-remote-code", "--trust-remote-code"),
          ] },
        r(#"does not recognize this architecture|model type.*but Transformers does not"#,
          "Model architecture too new for installed vLLM/transformers.") { _, py in [
            append("Try --trust-remote-code", "--trust-remote-code"),
            .init("Update vLLM on server", .run("\(py) -m pip install -U vllm transformers")),
          ] },
        r(#"Either a revision or a version must be specified|transformers\.integrations\.hub_kernels|kernels\/layer"#,
          "Transformers/kernels package mismatch.") { _, py in [
            .init("Repair kernel package", .run(#"\#(py) -m pip install --user --break-system-packages "kernels<0.15""#)),
            .init("Open Dependencies", .dependency("sglang")),
          ] },
        r(#"ollama.*command not found"#,
          "Ollama is not installed on this server. Run: curl -fsSL https://ollama.com/install.sh | sh") { _, _ in [
            .init("Copy install command", .copy("curl -fsSL https://ollama.com/install.sh | sh")),
          ] },
        r(#"cmake: command not found|cmake.*not found.*Could not"#,
          "cmake is required to compile llama.cpp from source, but it is not installed on this server.",
          "Suggested action: install cmake via the OS package manager — apt: cmake build-essential / pacman: cmake base-devel / dnf: cmake gcc-c++ make / brew: cmake. Cookbook can do this automatically on the next launch if your user has passwordless sudo for apt/pacman/dnf.") { _, _ in [
            .init("Open Dependencies", .dependency("llama_cpp")),
            .init("Copy apt install", .copy("sudo apt install -y cmake build-essential git")),
            .init("Copy pacman install", .copy("sudo pacman -Sy --needed cmake base-devel git")),
            .init("Copy dnf install", .copy("sudo dnf install -y cmake gcc gcc-c++ make git")),
          ] },
        r(#"^(make|g\+\+|gcc): command not found|Could not find C\+\+ compiler"#,
          "A C/C++ compiler (build-essential / base-devel) is required to compile llama.cpp.") { _, _ in [
            .init("Open Dependencies", .dependency("llama_cpp")),
            .init("Copy apt install", .copy("sudo apt install -y build-essential")),
          ] },
        r(#"^git: command not found"#,
          "git is required to clone the llama.cpp source tree.") { _, _ in [
            .init("Open Dependencies", .dependency("llama_cpp")),
            .init("Copy apt install", .copy("sudo apt install -y git")),
          ] },
        r(#"llama-server.*command not found|llama\.cpp.*not found|No module named.*llama_cpp|No module named 'starlette_context'"#,
          #"llama-cpp-python server is not installed. Run: pip install "llama-cpp-python[server]""#) { _, _ in [
            .init("Open Dependencies", .dependency("llama_cpp")),
            .init("Copy install command", .copy(#"pip install "llama-cpp-python[server]""#)),
          ] },
        r(#"Windows Error 0xc000001d|Illegal instruction|0xc000001d"#,
          "AVX2 Instruction Set Mismatch: the precompiled llama-cpp-python wheel requires CPU features (AVX2/FMA) that your processor or virtual machine lacks.",
          "Suggested action: switch this serve config to Ollama (highly recommended, has dynamic CPU fallbacks), or choose a remote Linux GPU server."),
        r(#"CUDA Toolkit not found|Unable to find cudart library|missing:\s*CUDA_CUDART"#,
          "llama.cpp found nvcc, but the CUDA runtime library is missing.",
          "Suggested action: relaunch with the updated runner so llama.cpp builds CPU-only, or install a complete CUDA toolkit/runtime on this server for GPU llama.cpp.") { _, _ in [
            .init("Open Dependencies", .dependency("llama_cpp")),
          ] },
        r(#"No module named ['"]?torch|No module named ['"]?torchvision|No module named ['"]?diffusers|No module named ['"]?scipy|install scipy if you want to use beta sigmas|requires the Torchvision library|diffusers.*command not found"#,
          "Diffusion serving needs PyTorch, Torchvision, Diffusers, Accelerate, and SciPy. Install Diffusers image deps from Cookbook → Dependencies.") { _, _ in [
            .init("Open Dependencies", .dependency("diffusers")),
            .init("Copy install command", .copy(#"python3 -m pip install "diffusers[torch]" torchvision accelerate scipy python-multipart"#)),
          ] },
        r(#"Triton kernels.*Failed to import|cannot import name '\w+' from 'triton_kernels"#,
          "Triton kernels version mismatch. Non-fatal warning — model will still run, just without optimized MoE kernels.") { _, py in [
            .init("Update triton on server", .run("\(py) -m pip install -U triton triton-kernels")),
          ] },
        r(#"No space left on device|Disk quota exceeded|ENOSPC"#,
          "Disk full on the server. Free up space before retrying.") { _, _ in [
            .init("Check HF cache size", .run("du -sh ~/.cache/huggingface 2>/dev/null")),
          ] },
        r(#"Connection refused|Could not connect|Connection reset by peer"#,
          "Network connection failed. Server may be unreachable or HuggingFace is down.") { _, _ in [
            .init("Test HF connectivity", .run("curl -sI https://huggingface.co 2>&1 | head -3")),
          ] },
        r(#"attention_sink|sliding.window.*not supported|sliding_window.*incompatible"#,
          "Model uses attention features unsupported in this vLLM version.") { _, py in [
            .init("Update vLLM on server", .run("\(py) -m pip install -U vllm")),
          ] },
        r(#"nvcc fatal\s+:\s+Unsupported gpu architecture 'compute_\d+'"#,
          "FlashInfer is JIT-compiling sampling kernels with an nvcc too old for this GPU (no sm_89 / sm_90 support — pre-CUDA 11.8). Changing the attention backend does not help — flashinfer JITs the SAMPLER too. The clean fix is to set VLLM_USE_FLASHINFER_SAMPLER=0 so vLLM uses its native sampler instead.",
          "Suggested action: relaunch with VLLM_USE_FLASHINFER_SAMPLER=0 prepended. (Confirmed on the QuantTrio/Qwen3.5 model card as the canonical workaround.)") { _, py in [
            .init("Retry with VLLM_USE_FLASHINFER_SAMPLER=0", .adjust(.prepend("VLLM_USE_FLASHINFER_SAMPLER=0 "))),
            .init("Uninstall flashinfer-python", .run("\(py) -m pip uninstall flashinfer-python -y")),
          ] },
        r(#"ImportError: cannot import name '[^']+' from 'torch(\.\w+)+'"#,
          "vLLM was built against a newer torch than what is installed. Reinstall vLLM so pip pulls a compatible torch (or upgrade torch directly).") { _, py in [
            .init("Reinstall vLLM (pulls matching torch)", .run("\(py) -m pip install --force-reinstall vllm")),
            .init("Upgrade torch only", .run("\(py) -m pip install -U torch")),
          ] },
        Rule(test: { text in
            let t = tail(text, 6000)
            if matches(#"Application startup complete|"(?:GET|POST)\s+\/v1\/[^"]+ HTTP\/[\d.]+"\s*2\d\d|Uvicorn running on|server is listening on https?:\/\/"#)(t) { return false }
            return matches(#"Failed to build\b|subprocess-exited-with-error|Could not build wheels|metadata-generation-failed"#)(t)
        }, message: "A dependency failed to build during install — usually an older package whose build breaks on this Python version, not a server problem. The install did not finish.",
           suggestion: "Suggested action: check the captured output for the package that failed to build; it may need a newer release or a patch to install on this Python version.",
           actions: { _, _ in [] }),
        Rule(test: { text in
            let t = tail(text, 4096)
            return matches(#"Traceback \(most recent call last\)"#)(t) && !healthy(t) && matches("vllm")(t)
        }, message: "A vLLM process hit a Python traceback and may be wedged.", suggestion: nil,
           actions: { _, _ in [.init("Kill vLLM processes", .run("pkill -f vllm"))] }),
        Rule(test: { text in
            let t = tail(text, 4096)
            return matches(#"Traceback \(most recent call last\)"#)(t) && !healthy(t)
        }, message: "Python traceback detected — check the captured output below for the underlying error.",
           suggestion: "Suggested action: read the captured output for the failing step; copy the troubleshooting bundle if you need help.",
           actions: { _, _ in [] }),
    ]

    /// The python a fix should use: the serve command's own interpreter when it names one
    /// (cookbook-diagnosis.js `_pythonFromServeCmd`), else `python3`.
    public static func python(fromServeCommand cmd: String) -> String {
        capture(#"(?:^|\s)(\/[^\s]+\/bin\/python3?)(?=\s+-m\s+(?:sglang\.launch_server|mlx_lm\.server))"#, in: cmd)
            ?? capture(#"(?:^|\s)(python3?)(?=\s+-m\s+(?:sglang\.launch_server|mlx_lm\.server))"#, in: cmd)
            ?? "python3"
    }

    public static func diagnose(_ text: String, cmd: String = "") -> CookbookDiagnosis? {
        guard !text.isEmpty, let rule = rules.first(where: { $0.test(text) }) else { return nil }
        let actions = rule.actions(text, python(fromServeCommand: cmd))
        let suggestion = rule.suggestion ?? (actions.first.map { "Suggested action: \($0.label)." }
            ?? "Suggested action: copy the error and adjust the serve settings.")
        return CookbookDiagnosis(message: rule.message, suggestion: suggestion, actions: actions)
    }

    /// Backend diagnosis (`/api/cookbook/tasks/status`) as clickable actions.
    public static func from(_ backend: DiagTask.Diagnosis) -> CookbookDiagnosis {
        var actions: [DiagnosisAction] = []
        var manual: [String] = []
        for s in backend.suggestions ?? [] {
            switch s.op {
            case "replace" where s.flag != nil && s.value != nil:
                actions.append(.init(s.label.prefix(1).uppercased() + s.label.dropFirst(), .adjust(.replace(flag: s.flag!, value: s.value!))))
            case "append" where s.arg != nil:
                actions.append(.init(s.label.prefix(1).uppercased() + s.label.dropFirst(), .adjust(.append(s.arg!))))
            case "dependency":
                actions.append(.init("Open Dependencies", .dependency(String((s.package ?? "").split(separator: " ").first ?? ""))))
            default:
                manual.append(s.label)
            }
        }
        let suggestion = manual.isEmpty
            ? (actions.first.map { "Suggested action: \($0.label)." } ?? "Suggested action: copy the error and adjust the serve settings.")
            : "Suggested action: " + manual.joined(separator: "; ") + "."
        return CookbookDiagnosis(message: backend.message, suggestion: suggestion, actions: actions)
    }

    /// The "copy diagnosis" bundle (cookbook-diagnosis.js `_diagnosisCopyBundle`).
    public static func bundle(task: DiagTask?, diagnosis: CookbookDiagnosis, output: String) -> String {
        var lines = ["## Odysseus Cookbook troubleshooting"]
        if let task {
            lines += ["", "### Task", "- ID: \(task.sessionId)", "- Type: \(task.type ?? "unknown")",
                      "- Status: \(task.status ?? "unknown")", "- Model: \(task.model ?? "unknown")",
                      "- Host: \(task.remote ?? "local")"]
        }
        lines += ["", "### Diagnosis", diagnosis.message]
        lines += ["", "### Suggested action", diagnosis.suggestion.replacingOccurrences(
            of: #"^Suggested action:\s*"#, with: "", options: [.regularExpression, .caseInsensitive])]
        if let cmd = task?.cmd, !cmd.isEmpty { lines += ["", "### Launch command", "```bash", cmd, "```"] }
        let out = output.trimmingCharacters(in: .whitespacesAndNewlines)
        if !out.isEmpty { lines += ["", "### Captured output", "```text", out, "```"] }
        return lines.joined(separator: "\n")
    }
}

// MARK: - Task status (/api/cookbook/tasks/status)

public struct DiagTask: Decodable, Sendable, Identifiable {
    public struct Suggestion: Decodable, Sendable {
        public var label: String
        public var op: String?
        public var flag: String?
        public var value: String?
        public var arg: String?
        public var package: String?
    }
    public struct Diagnosis: Decodable, Sendable {
        public var message: String
        public var suggestions: [Suggestion]?
    }
    public var sessionId: String
    public var type: String?
    public var model: String?
    public var status: String?
    public var phase: String?
    public var diagnosis: Diagnosis?
    public var outputTail: String?
    public var exitCode: Int?
    public var cmd: String?
    public var remote: String?
    public var id: String { sessionId }
    public var isRemote: Bool { (remote ?? "local") != "local" && !(remote ?? "").isEmpty }
}

/// A Cookbook server from `/api/cookbook/state` → `env.servers`.
public struct DiagServer: Decodable, Sendable, Hashable, Identifiable {
    public var name: String?
    public var host: String
    public var port: String?
    public var env: String?
    public var envPath: String?
    public var platform: String?
    public var id: String { host }
    public var label: String { name.flatMap { $0.isEmpty ? nil : $0 } ?? host }
    /// The venv's python when one is configured (cookbook.js `_installDep`).
    public var python: String {
        guard let path = envPath?.trimmingCharacters(in: .whitespaces), !path.isEmpty else { return "python3" }
        var p = path
        while p.hasSuffix("/") { p.removeLast() }
        if p.hasSuffix("/bin/activate") { p.removeLast("/bin/activate".count) }
        return "\(p)/bin/python3"
    }

    public init(host: String, name: String? = nil, port: String? = nil, envPath: String? = nil, platform: String? = nil) {
        self.host = host; self.name = name; self.port = port; self.envPath = envPath; self.platform = platform
    }

    private enum CodingKeys: String, CodingKey { case name, host, port, env, envPath, platform }
    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        host = try c.decode(String.self, forKey: .host)
        name = try? c.decode(String.self, forKey: .name)
        // port is a string in newer state files and a number in older ones.
        port = (try? c.decode(String.self, forKey: .port)) ?? (try? c.decode(Int.self, forKey: .port)).map(String.init)
        env = try? c.decode(String.self, forKey: .env)
        envPath = try? c.decode(String.self, forKey: .envPath)
        platform = try? c.decode(String.self, forKey: .platform)
    }

    /// Wraps a command in ssh for this host (cookbook.js `_sshCmd`).
    public func ssh(_ command: String) -> String {
        let portFlag = (port.map { !$0.isEmpty && $0 != "22" } ?? false) ? "-p \(port!) " : ""
        return "ssh -o ConnectTimeout=10 \(portFlag)\(Self.quote(host)) \(Self.quote(command))"
    }

    /// POSIX single-quoting (cookbook.js `_shellQuote`).
    public static func quote(_ s: String) -> String {
        if !s.isEmpty, s.allSatisfy({ $0.isLetter || $0.isNumber || "@%+=:,./_-".contains($0) }) { return s }
        return "'" + s.replacingOccurrences(of: "'", with: #"'\''"#) + "'"
    }
}



// MARK: - Dependencies (/api/cookbook/packages)

public struct DepPackage: Decodable, Sendable, Identifiable {
    public var name: String
    public var pip: String?
    public var desc: String?
    public var category: String?
    public var target: String?
    public var kind: String?
    public var installCmd: String?
    public var updateCmd: String?
    public var installHint: String?
    public var installed: Bool?
    public var applicable: Bool?
    public var statusNote: String?
    public var updateNote: String?
    public var pipUpdateAvailable: Bool?
    public var partial: Bool?
    public var partialReason: String?
    public var partialAction: String?
    public var buildDepsMissing: [String]?
    public var id: String { name }
    public var isInstalled: Bool { installed == true }
    public var isLocal: Bool { target == "local" }
    public var isSystem: Bool { kind == "system" }
    /// cookbook.js `_visibleDep`.
    public var isVisible: Bool { applicable != false || isInstalled || (isSystem && name != "APFEL") }
}

public struct ShellResult: Decodable, Sendable {
    public var stdout: String?
    public var stderr: String?
    public var exitCode: Int?
    public var output: String { [stdout, stderr].compactMap { $0 }.filter { !$0.isEmpty }.joined(separator: "\n") }
}

/// One line of `/api/shell/stream`: output, or the final exit code.
public enum ShellLine: Sendable, Equatable {
    case output(String)
    case exit(Int)

    init?(_ message: SSEMessage) {
        guard let obj = try? JSONDecoder().decode(JSONValue.self, from: Data(message.data.utf8)) else { return nil }
        if let code = obj["exit_code"]?.intValue { self = .exit(code) }
        else if let line = obj["data"]?.stringValue { self = .output(line) }
        else { return nil }
    }
}

public struct InstallReply: Decodable, Sendable {
    public var ok: Bool
    public var output: String?
    public var error: String?
    public var exitCode: Int?
}

// MARK: - Scheduled serves (/api/tasks, action = cookbook_serve)

public struct ScheduledServe: Decodable, Sendable, Identifiable {
    public var id: String
    public var name: String
    public var prompt: String?
    public var action: String?
    public var schedule: String?
    public var scheduledTime: String?
    public var scheduledDay: Int?
    public var cronExpression: String?
    public var nextRun: String?
    public var lastRun: String?
    public var status: String?
    public var runCount: Int?

    /// The JSON config the action reads (`{preset, repo_id, host, end_after_min, …}`).
    public var config: [String: JSONValue] {
        guard let prompt, let obj = try? JSONDecoder().decode([String: JSONValue].self, from: Data(prompt.utf8)) else { return [:] }
        return obj
    }

    public var isPaused: Bool { status == "paused" }
}

/// A daily window on chosen weekdays, in local wall-clock time. Converts to the
/// task's UTC schedule fields (cookbookSchedule.js save handler) and back.
public struct ServeWindow: Sendable, Equatable {
    /// Minutes after local midnight.
    public var start: Int
    public var end: Int
    /// 0 = Monday … 6 = Sunday.
    public var days: Set<Int>

    public init(start: Int, end: Int, days: Set<Int>) { self.start = start; self.end = end; self.days = days }

    public var duration: Int { let d = end - start; return d <= 0 ? d + 1440 : d }

    public struct Fields: Sendable, Equatable {
        public var schedule: String
        public var scheduledTime: String
        public var scheduledDay: Int?
        public var cronExpression: String?
    }

    /// `utcOffset` is local minus UTC in minutes (e.g. +540 for UTC+9).
    public func fields(utcOffset: Int) -> Fields {
        let shifted = start - utcOffset
        let utcStart = ((shifted % 1440) + 1440) % 1440
        let dayShift = shifted < 0 ? -1 : (shifted >= 1440 ? 1 : 0)
        let utcDays = Set(days.map { (($0 + dayShift) % 7 + 7) % 7 })
        let hhmm = String(format: "%02d:%02d", utcStart / 60, utcStart % 60)
        if utcDays.count == 7 { return Fields(schedule: "daily", scheduledTime: hhmm) }
        if utcDays.count == 1 { return Fields(schedule: "weekly", scheduledTime: hhmm, scheduledDay: utcDays.first) }
        let cronDays = utcDays.map { $0 == 6 ? 0 : $0 + 1 }.sorted()
        let dow = cronDays == [1, 2, 3, 4, 5] ? "1-5" : cronDays.map(String.init).joined(separator: ",")
        return Fields(schedule: "cron", scheduledTime: hhmm,
                      cronExpression: "\(utcStart % 60) \(utcStart / 60) * * \(dow)")
    }

    /// Reads a task back; nil for schedules this form can't express.
    public init?(serve: ScheduledServe, utcOffset: Int) {
        var utcStart: Int
        var utcDays: Set<Int>
        switch serve.schedule {
        case "daily", "weekly":
            let parts = (serve.scheduledTime ?? "").split(separator: ":").compactMap { Int($0) }
            guard parts.count == 2 else { return nil }
            utcStart = parts[0] * 60 + parts[1]
            if serve.schedule == "daily" { utcDays = Set(0..<7) }
            else { guard let d = serve.scheduledDay else { return nil }; utcDays = [d] }
        case "cron":
            let f = (serve.cronExpression ?? "").split(separator: " ").map(String.init)
            guard f.count == 5, let m = Int(f[0]), let h = Int(f[1]) else { return nil }
            utcStart = h * 60 + m
            var cron = Set<Int>()
            if f[4] == "*" { cron = Set(0..<7) }
            for part in f[4].split(separator: ",") where f[4] != "*" {
                let bounds = part.split(separator: "-").compactMap { Int($0) }
                guard let lo = bounds.first, let hi = bounds.last, lo <= hi else { return nil }
                for d in lo...hi { cron.insert(d % 7) }
            }
            utcDays = Set(cron.map { $0 == 0 ? 6 : $0 - 1 })
        default:
            return nil
        }
        let local = utcStart + utcOffset
        let dayShift = local < 0 ? -1 : (local >= 1440 ? 1 : 0)
        start = ((local % 1440) + 1440) % 1440
        days = Set(utcDays.map { (($0 + dayShift) % 7 + 7) % 7 })
        let minutes = serve.config["end_after_min"]?.intValue ?? 480
        end = (start + (minutes > 0 ? minutes : 480)) % 1440
    }

    static let byDay = ["MO", "TU", "WE", "TH", "FR", "SA", "SU"]

    /// RRULE for the calendar mirror.
    public var rrule: String {
        if days.count == 7 { return "FREQ=DAILY" }
        return "FREQ=WEEKLY;BYDAY=" + days.sorted().map { Self.byDay[$0] }.joined(separator: ",")
    }
}

extension OdysseusClient {
    // MARK: Diagnosis

    /// Live cookbook tasks with backend diagnoses (cached 2s server-side).
    public func diagnosisTasks() async throws -> [DiagTask] {
        struct Reply: Decodable { var tasks: [DiagTask] }
        let reply: Reply = try await getJSON("api/cookbook/tasks/status")
        return reply.tasks
    }

    /// Configured Cookbook servers (remote hosts).
    public func diagnosisServers() async throws -> [DiagServer] {
        struct Env: Decodable { var servers: [DiagServer]? }
        struct Reply: Decodable { var env: Env? }
        let reply: Reply = try await getJSON("api/cookbook/state")
        return reply.env?.servers ?? []
    }

    /// Runs a short command (fix buttons). Admin only.
    public func diagnosisShellExec(_ command: String, timeout: Int = 60) async throws -> ShellResult {
        struct Body: Encodable { var command: String; var timeout: Int }
        return try await sendJSON("api/shell/exec", body: Body(command: command, timeout: timeout))
    }

    /// Streams a command's output line by line (installs). Admin only.
    public func diagnosisShellStream(_ command: String, timeout: Int = 1800) async throws -> AsyncThrowingStream<ShellLine, Error> {
        struct Body: Encodable { var command: String; var timeout: Int }
        var req = request("api/shell/stream", method: "POST")
        req.setValue("application/json", forHTTPHeaderField: "Content-Type")
        req.httpBody = try JSONEncoder().encode(Body(command: command, timeout: timeout))
        return try await sse(req) { ShellLine($0) }.1
    }

    // MARK: Dependencies

    public func dependencyPackages(server: DiagServer?) async throws -> [DepPackage] {
        struct Reply: Decodable { var packages: [DepPackage] }
        var query: [String: String] = [:]
        if let server {
            query["host"] = server.host
            if let p = server.port, !p.isEmpty { query["ssh_port"] = p }
            if let v = server.envPath, !v.isEmpty { query["venv"] = v }
            if let p = server.platform, !p.isEmpty { query["platform"] = p }
        }
        let reply: Reply = try await getJSON("api/cookbook/packages", query: query)
        return reply.packages
    }

    /// pip-installs an allowlisted package into the backend's own interpreter.
    public func installAppPackage(pip: String) async throws -> InstallReply {
        struct Body: Encodable { var pip: String }
        return try await sendJSON("api/cookbook/packages/install", body: Body(pip: pip))
    }

    /// OS packages (tmux, cmake, git, build-essential) via brew/apt/pacman/dnf.
    public func installSystemDeps(_ packages: [String], server: DiagServer?) async throws -> InstallReply {
        struct Body: Encodable { var packages: [String]; var remoteHost: String?; var sshPort: String? }
        return try await sendJSON("api/cookbook/install-system-deps",
                                  body: Body(packages: packages, remoteHost: server?.host, sshPort: server?.port))
    }

    /// Downloaded model ids, for the recipe and schedule pickers.
    public func diagnosisCachedModels(server: DiagServer?) async throws -> [String] {
        struct Model: Decodable { var repoId: String }
        struct Reply: Decodable { var models: [Model] }
        var query: [String: String] = [:]
        if let server { query["host"] = server.host; if let p = server.port, !p.isEmpty { query["ssh_port"] = p } }
        let reply: Reply = try await getJSON("api/model/cached", query: query)
        return reply.models.map(\.repoId)
    }

    // MARK: Scheduled serves

    public func scheduledServes() async throws -> [ScheduledServe] {
        struct Reply: Decodable { var tasks: [ScheduledServe] }
        let reply: Reply = try await getJSON("api/tasks")
        return reply.tasks.filter { $0.action == "cookbook_serve" }
    }

    private struct ServeBody: Encodable {
        var name: String
        var prompt: String
        var taskType = "action"
        var action = "cookbook_serve"
        var triggerType = "schedule"
        var schedule: String
        var scheduledTime: String
        var scheduledDay: Int?
        var cronExpression: String?
    }

    static func serveConfig(_ base: [String: JSONValue], repoID: String, host: String, window: ServeWindow) -> String {
        var cfg = base
        let short = repoID.split(separator: "/").last.map(String.init) ?? repoID
        cfg["preset"] = .string(short.isEmpty ? "model" : short)
        cfg["repo_id"] = .string(repoID)
        cfg["host"] = .string(host)
        cfg["end_after_min"] = .number(Double(window.duration))
        let encoder = JSONEncoder()
        encoder.outputFormatting = .sortedKeys
        return String(decoding: (try? encoder.encode(cfg)) ?? Data("{}".utf8), as: UTF8.self)
    }

    static func serveName(_ repoID: String) -> String {
        let short = repoID.split(separator: "/").last.map(String.init) ?? ""
        return "Serve: \(short.isEmpty ? "model" : short)"
    }

    /// Creates the schedule; `existing` updates it in place (keeping other config keys).
    @discardableResult
    public func saveScheduledServe(existing: ScheduledServe?, repoID: String, host: String,
                                   window: ServeWindow, utcOffset: Int) async throws -> ScheduledServe {
        let f = window.fields(utcOffset: utcOffset)
        var body = ServeBody(name: Self.serveName(repoID),
                             prompt: Self.serveConfig(existing?.config ?? [:], repoID: repoID, host: host, window: window),
                             schedule: f.schedule, scheduledTime: f.scheduledTime,
                             scheduledDay: f.scheduledDay, cronExpression: f.cronExpression)
        guard let existing else { return try await sendJSON("api/tasks", body: body) }
        body.cronExpression = f.cronExpression ?? ""  // "" clears a previous cron
        return try await sendJSON("api/tasks/\(existing.id)", method: "PUT", body: body)
    }

    public func deleteScheduledServe(id: String) async throws {
        try await call("api/tasks/\(id)", method: "DELETE")
    }

    public func setScheduledServePaused(id: String, paused: Bool) async throws {
        try await call("api/tasks/\(id)/\(paused ? "pause" : "resume")", method: "POST")
    }

    /// Mirrors a new schedule onto the "Cookbook" calendar, then stamps the event on the
    /// task so deleting the task cascades (cookbookSchedule.js, best effort).
    public func mirrorScheduledServe(_ serve: ScheduledServe, window: ServeWindow, now: Date = .now) async throws {
        struct Cal: Decodable { var href: String?; var name: String? }
        struct Cals: Decodable { var calendars: [Cal]? }
        struct Made: Decodable { var id: String? }
        struct Event: Encodable {
            var summary, dtstart, dtend: String
            var allDay = false
            var description, rrule, color: String
            var calendarHref: String?
        }
        struct EventReply: Decodable { var uid: String?; var id: String? }
        struct PromptBody: Encodable { var prompt: String }

        let cals: Cals = try await getJSON("api/calendar/calendars")
        var href = cals.calendars?.first { ($0.name ?? "").lowercased() == "cookbook" }?.href
        if href == nil {
            let made: Made = try await send(request("api/calendar/calendars", method: "POST", query: [
                URLQueryItem(name: "name", value: "Cookbook"), URLQueryItem(name: "color", value: "#3b82f6")]))
            href = made.id
        }
        let cal = Calendar.current
        let begin = cal.date(bySettingHour: window.start / 60, minute: window.start % 60, second: 0, of: now) ?? now
        let iso = ISO8601DateFormatter()
        let event = Event(summary: serve.name, dtstart: iso.string(from: begin),
                          dtend: iso.string(from: begin.addingTimeInterval(Double(window.duration * 60))),
                          description: "Auto-mirrored from Cookbook schedule task \(serve.id).\n"
                              + "Edit/delete the task in the Tasks tab — this event will follow.\n"
                              + "cookbook_task_id: \(serve.id)",
                          rrule: window.rrule, color: "#3b82f6", calendarHref: href)
        let reply: EventReply = try await sendJSON("api/calendar/events", body: event)
        guard let uid = reply.uid ?? reply.id else { return }
        var cfg = serve.config
        cfg["cookbook_event_uid"] = .string(uid)
        cfg["cookbook_event_calendar"] = .string(href ?? "")
        let encoder = JSONEncoder()
        encoder.outputFormatting = .sortedKeys
        let prompt = String(decoding: try encoder.encode(cfg), as: UTF8.self)
        let _: Ignored = try await sendJSON("api/tasks/\(serve.id)", method: "PUT", body: PromptBody(prompt: prompt))
    }
}
