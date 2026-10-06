import Foundation
import Synchronization
import Testing
@testable import OdysseusKit

/// Own stub (not ClientTests' StubProtocol) so the suites can run in parallel.
final class ServeStub: URLProtocol {
    static let state = Mutex<(reply: Data, captured: [(URLRequest, Data)])>((Data(), []))
    static var last: (URLRequest, Data)? { state.withLock { $0.captured.last } }
    static func reset(_ body: String) { state.withLock { $0 = (Data(body.utf8), []) } }

    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
    override func stopLoading() {}
    override func startLoading() {
        var body = request.httpBody ?? Data()
        if let stream = request.httpBodyStream {
            stream.open()
            var buf = [UInt8](repeating: 0, count: 4096)
            while stream.hasBytesAvailable { let n = stream.read(&buf, maxLength: buf.count); if n <= 0 { break }; body.append(buf, count: n) }
            stream.close()
        }
        let reply = Self.state.withLock { s in s.captured.append((request, body)); return s.reply }
        client?.urlProtocol(self, didReceive: HTTPURLResponse(url: request.url!, statusCode: 200, httpVersion: nil, headerFields: nil)!,
                            cacheStoragePolicy: .notAllowed)
        client?.urlProtocol(self, didLoad: reply)
        client?.urlProtocolDidFinishLoading(self)
    }
}

@Suite(.serialized) struct CookbookServeTests {
    let client: OdysseusClient = {
        let config = URLSessionConfiguration.ephemeral
        config.protocolClasses = [ServeStub.self]
        return OdysseusClient(baseURL: URL(string: "http://odysseus.test")!, configuration: config)
    }()

    static let scanFixture = """
    {"models": [
      {"repo_id": "unsloth/Qwen3-8B-GGUF", "size": "9.1 GB", "size_bytes": 9771000000, "nb_files": 3, "has_incomplete": false,
       "status": "ready", "path": "/Users/me/.cache/huggingface/hub", "is_diffusion": false, "is_video": false, "is_adapter": false,
       "is_gguf": true, "gguf_files": [
         {"name": "Qwen3-8B-Q4_K_M.gguf", "rel_path": "abc123/Qwen3-8B-Q4_K_M.gguf", "size_bytes": 5000000000, "role": "model", "quant": "Q4_K_M"},
         {"name": "mmproj-F16.gguf", "rel_path": "abc123/mmproj-F16.gguf", "size_bytes": 600000000, "role": "projector", "quant": null}
       ]},
      {"repo_id": "qwen2.5:7b", "size_bytes": 4700000000, "nb_files": 1, "has_incomplete": false, "path": "ollama", "backend": "ollama", "is_ollama": true}
    ], "host": "local"}
    """

    static func model(_ repo: String, quant: String? = nil, diffusion: Bool = false) -> CachedModel {
        CachedModel(repoId: repo, quant: quant, isDiffusion: diffusion)
    }

    static let cuda = ServeTarget(host: "gpu@box", sshPort: "2222", platform: "linux", hwBackend: "cuda")
    static let metal = ServeTarget(hwBackend: "metal")

    // MARK: API

    @Test func cachedModelsQueryAndDecode() async throws {
        ServeStub.reset(Self.scanFixture)
        let scan = try await client.cachedModels(host: "gpu@box", sshPort: "2222", platform: "linux", modelDirs: ["/data/models"])
        let url = try #require(ServeStub.last?.0.url)
        let items = Dictionary(uniqueKeysWithValues: URLComponents(url: url, resolvingAgainstBaseURL: false)!.queryItems!.map { ($0.name, $0.value ?? "") })
        #expect(url.path == "/api/model/cached")
        #expect(items == ["host": "gpu@box", "ssh_port": "2222", "platform": "linux", "model_dir": "/data/models"])
        #expect(scan.models.count == 2)
        let gguf = scan.models[0]
        #expect(gguf.runnableGGUFs.map(\.relPath) == ["abc123/Qwen3-8B-Q4_K_M.gguf"])
        #expect(gguf.projectorGGUFs.map(\.relPath) == ["abc123/mmproj-F16.gguf"])
        #expect(gguf.runnableGGUFs[0].label == "Q4_K_M Qwen3-8B-Q4_K_M.gguf (4.7 GB)")
        #expect(ServeCommand.detectBackend(gguf, target: Self.cuda) == "llamacpp")
        #expect(ServeCommand.detectBackend(scan.models[1], target: Self.cuda) == "ollama")
        #expect(scan.models[1].tag == "llm")
    }

    @Test func serveRequestIsSnakeCaseJSONAndDropsNils() async throws {
        ServeStub.reset(#"{"ok": true, "session_id": "serve-1a2b3c4d", "remote": "local", "endpoint_id": "ep9"}"#)
        let result = try await client.serveModel(ServeRequest(repoId: "org/m", cmd: "vllm serve org/m", remoteHost: "gpu@box",
                                                               sshPort: "2222", envPrefix: "source /v/bin/activate", gpus: "0,1"))
        let (req, body) = try #require(ServeStub.last)
        #expect(req.url?.path == "/api/model/serve" && req.httpMethod == "POST")
        let json = try #require(JSONSerialization.jsonObject(with: body) as? [String: String])
        #expect(json == ["repo_id": "org/m", "cmd": "vllm serve org/m", "remote_host": "gpu@box", "ssh_port": "2222",
                         "env_prefix": "source /v/bin/activate", "gpus": "0,1"])
        #expect(result.ok && result.sessionId == "serve-1a2b3c4d" && result.endpointId == "ep9")
    }

    @Test func serveFailureDecodes() async throws {
        ServeStub.reset(#"{"ok": false, "error": "tmux is not installed on local server", "session_id": "serve-x"}"#)
        let result = try await client.serveModel(ServeRequest(repoId: "org/m", cmd: "x"))
        #expect(!result.ok && result.error == "tmux is not installed on local server")
    }

    @Test func stopSendsGracefulTmuxKill() async throws {
        ServeStub.reset(#"{"stdout": "", "stderr": "", "exit_code": 0}"#)
        try await client.stopServe(sessionId: "serve-1a2b3c4d")
        let (req, body) = try #require(ServeStub.last)
        #expect(req.url?.path == "/api/shell/exec")
        let json = try #require(JSONSerialization.jsonObject(with: body) as? [String: String])
        #expect(json["command"] == "tmux send-keys -t serve-1a2b3c4d C-c 2>/dev/null; sleep 2; tmux kill-session -t serve-1a2b3c4d 2>/dev/null")
        #expect(ServeCommand.gracefulKill(sessionId: "s", host: "u@h", sshPort: "2222").hasPrefix("ssh -p 2222 u@h 'PATH="))
    }

    @Test func taskStatusesDecode() async throws {
        ServeStub.reset(#"{"tasks": [{"session_id": "serve-1", "type": "serve", "model": "m", "status": "ready", "phase": "ready", "diagnosis": null, "output_tail": "Uvicorn running", "exit_code": null, "cmd": "x", "tps": 41.5, "reqs": 1, "pct": null, "remote": "local"}]}"#)
        let rows = try await client.cookbookTaskStatuses()
        #expect(rows.count == 1 && rows[0].status == "ready" && rows[0].tps == 41.5 && rows[0].outputTail == "Uvicorn running")
    }

    @Test func stateSaveKeepsCamelCaseKeys() async throws {
        ServeStub.reset("{}")
        try await client.saveCookbookStateJSON(.object(["removedTasks": .object(["serve-1": .number(1)]), "serveFavorites": .array([])]))
        let body = String(decoding: try #require(ServeStub.last?.1), as: UTF8.self)
        #expect(body.contains("\"removedTasks\"") && body.contains("\"serveFavorites\""))
    }

    // MARK: Command builder

    @Test func vllmCommandMatchesWebBuilder() {
        var f = ServeFields(text: ["backend": "vllm", "port": "8001", "tp": "2", "ctx": "32768", "gpu_mem": "0.85", "dtype": "auto",
                                   "max_seqs": "4", "gpus": "0,1", "venv": "/home/u/venv/bin/activate", "swap": "off",
                                   "vllm_kv_cache_dtype": "fp8", "extra": "--seed 1"],
                            flags: ["trust_remote", "auto_tool", "reasoning_parser", "moe_env", "speculative"])
        f["spec_method"] = "mtp"; f["spec_tokens"] = "2"
        let cmd = ServeCommand.launchCommand(f, model: Self.model("Qwen/Qwen3-30B-A3B"), target: Self.cuda)
        #expect(cmd == "CUDA_VISIBLE_DEVICES=0,1 VLLM_USE_DEEP_GEMM=0 VLLM_USE_FLASHINFER_MOE_FP16=1 VLLM_USE_FLASHINFER_SAMPLER=0 OMP_NUM_THREADS=4 /home/u/venv/bin/vllm serve Qwen/Qwen3-30B-A3B --host 0.0.0.0 --port 8001 --tensor-parallel-size 2 --max-model-len 32768 --gpu-memory-utilization 0.85 --dtype auto --kv-cache-dtype fp8 --max-num-seqs 4 --trust-remote-code --enable-auto-tool-choice --tool-call-parser qwen3_xml --reasoning-parser qwen3 --speculative-config '{\"method\":\"mtp\",\"num_speculative_tokens\":2}' --seed 1")
    }

    @Test func sglangCommand() {
        let f = ServeFields(text: ["backend": "sglang", "port": "30000", "tp": "1", "ctx": "8192", "gpu_mem": "0.90", "dtype": "auto"],
                            flags: ["enforce_eager"])
        let cmd = ServeCommand.launchCommand(f, model: Self.model("meta-llama/Llama-3.1-8B-Instruct"), target: ServeTarget(hwBackend: "rocm"))
        #expect(cmd == "python3 -m sglang.launch_server --model-path meta-llama/Llama-3.1-8B-Instruct --host 0.0.0.0 --port 30000 --context-length 8192 --disable-radix-cache --disable-cuda-graph")
    }

    @Test func llamaCppGpuWithPickedGGUFAndVision() throws {
        let scan = try JSONDecoder.snake.decode(CachedModelScan.self, from: Data(Self.scanFixture.utf8))
        let f = ServeFields(text: ["backend": "llamacpp", "llama_mode": "gpu", "port": "8080", "ctx": "16384", "gpus": "0",
                                   "gguf_file": "abc123/Qwen3-8B-Q4_K_M.gguf", "cache_type": "q8_0", "llama_parallel": "2"],
                            flags: ["vision", "flash_attn"])
        let cmd = ServeCommand.launchCommand(f, model: scan.models[0], target: Self.metal)
        let base = "/Users/me/.cache/huggingface/hub/models--unsloth--Qwen3-8B-GGUF/snapshots/abc123"
        #expect(cmd == "llama-server --model \"$(printf %s '\(base)/Qwen3-8B-Q4_K_M.gguf')\" --host 0.0.0.0 --port 8080 -ngl 99 -c 16384 --flash-attn on --cache-type-k q8_0 --cache-type-v q8_0 --parallel 2 --mmproj \"$(printf %s '\(base)/mmproj-F16.gguf')\" --image-max-tokens 1024")
    }

    @Test func llamaCppCpuModeDropsGpuFlagsAndUsesFindPrelude() {
        let f = ServeFields(text: ["backend": "llamacpp", "llama_mode": "cpu", "port": "8081", "ctx": "4096", "gpus": "0"], flags: ["flash_attn"])
        let cmd = ServeCommand.launchCommand(f, model: Self.model("org/Tiny-GGUF"), target: Self.cuda)
        let dir = "\"$HOME/.cache/huggingface/hub/models--org--Tiny-GGUF/snapshots\""
        #expect(cmd == "MODEL_FILE=$({ find \(dir) -name '*-00001-of-*.gguf' 2>/dev/null | sort; find \(dir) -name '*.gguf' 2>/dev/null | sort; } | head -1) && { [ -n \"$MODEL_FILE\" ] && [ -f \"$MODEL_FILE\" ]; } || { echo \"ERROR: No GGUF found on this host\"; exit 1; } && llama-server --model \"$MODEL_FILE\" --host 0.0.0.0 --port 8081 -ngl 0 -c 4096")
    }

    @Test func mlxOllamaAndImageCommands() {
        let mlx = ServeFields(text: ["backend": "mlx", "port": "8082", "ctx": "4096"])
        #expect(ServeCommand.launchCommand(mlx, model: Self.model("mlx-community/Qwen3-4B-4bit"), target: Self.metal)
                == "python3 -m mlx_lm.server --model 'mlx-community/Qwen3-4B-4bit' --host 127.0.0.1 --port 8082 --max-tokens 4096")
        let ollama = ServeFields(text: ["backend": "ollama", "port": "11434", "ctx": "8192", "gguf_file": "abc/Qwen3-8B-Q4_K_M.gguf"])
        #expect(ServeCommand.launchCommand(ollama, model: Self.model("unsloth/Qwen3-8B-GGUF"), target: Self.cuda)
                == "docker exec ollama-test ollama-import unsloth/Qwen3-8B-GGUF qwen3-8b 8192 Qwen3-8B-Q4_K_M.gguf")
        let diff = ServeFields(text: ["backend": "diffusers", "port": "8100", "diff_dtype": "float16", "diff_steps": "20",
                                      "diff_negative_prompt": "it's blurry", "diff_lora": "a.safetensors\nb.safetensors"],
                               flags: ["diff_offload"])
        #expect(ServeCommand.launchCommand(diff, model: Self.model("black-forest-labs/FLUX.1-dev", diffusion: true), target: Self.cuda)
                == "python3 scripts/diffusion_server.py --model black-forest-labs/FLUX.1-dev --host 0.0.0.0 --port 8100 --allowed-host box --dtype float16 --steps 20 --negative-prompt 'it'\\''s blurry' --lora 'a.safetensors,b.safetensors' --cpu-offload")
    }

    @Test func detection() {
        #expect(ServeCommand.detectBackend(Self.model("TheBloke/Llama-2-7B-AWQ"), target: Self.metal) == "vllm")
        #expect(ServeCommand.detectBackend(Self.model("meta-llama/Llama-3.1-8B"), target: Self.metal) == "mlx")
        #expect(ServeCommand.detectBackend(Self.model("meta-llama/Llama-3.1-8B"), target: ServeTarget(hwBackend: "rocm")) == "sglang")
        #expect(ServeCommand.detectBackend(Self.model("mlx-community/FLUX.1-schnell-4bit", diffusion: true), target: Self.metal) == "mlx_image")
        #expect(ServeCommand.backendChoices(for: Self.metal) == ["mlx", "mlx_image", "llamacpp", "ollama"])
        #expect(ServeCommand.reasoningParser("deepseek-ai/DeepSeek-V3.1") == nil)
        #expect(ServeCommand.optimizations("deepseek-ai/DeepSeek-V3.1").kvCacheDtype == "fp8")
        #expect(ServeCommand.toolParser("Qwen/Qwen2.5-7B-Instruct") == "hermes")
        #expect(ServeCommand.backendWarning(Self.model("org/x-GGUF"), backend: "vllm", fields: .init(), target: Self.cuda)?.title == "GGUF needs llama.cpp or Ollama")
    }

    @Test func portsAndPrefixes() {
        #expect(ServeCommand.port(of: "vllm serve m --port 8001 --tp 2") == "8001")
        #expect(ServeCommand.port(of: "llama-server -p=9000") == "9000")
        #expect(ServeCommand.port(of: "OLLAMA_HOST=0.0.0.0:11435 ollama serve") == "11435")
        #expect(ServeCommand.replacingPort(in: "x --port 8000 --y", with: "8001") == "x --port 8001 --y")
        #expect(ServeCommand.replacingPort(in: "OLLAMA_HOST=1.2.3.4:11434 ollama serve", with: "11435") == "OLLAMA_HOST=1.2.3.4:11435 ollama serve")
        #expect(ServeCommand.replacingPort(in: "ollama serve", with: "9") == "ollama serve --port 9")
        #expect(ServeCommand.nextFreePort([8000, 8001, 8003]) == "8002")
        #expect(ServeCommand.normalizeForLaunch("vllm serve m \\\n  --port 1 \\\n# note\n  --tp 2") == "vllm serve m --port 1 --tp 2")
        #expect(ServeCommand.envPrefix(venv: "~/venv/bin/activate", target: Self.cuda) == "source ~/venv/bin/activate")
        #expect(ServeCommand.envPrefix(venv: "llm", target: ServeTarget(isConda: true)) == "eval \"$(conda shell.bash hook)\" && conda activate llm")
    }

    @Test func fieldsRoundTripWebShape() {
        let f = ServeFields(text: ["port": "8000"], flags: ["trust_remote"])
        #expect(ServeFields(json: f.json) == f)
        #expect(ServeFields(json: .object(["tp": .number(2), "vision": .bool(false)])) == ServeFields(text: ["tp": "2"]))
    }
}

fileprivate extension JSONDecoder {
    static var snake: JSONDecoder { let d = JSONDecoder(); d.keyDecodingStrategy = .convertFromSnakeCase; return d }
}
