import Foundation
import Testing
@testable import OdysseusKit

struct CookbookToolsTests {
    let client = OdysseusClient(baseURL: URL(string: "http://odysseus.test:7860")!)

    // MARK: Fit-list actions

    @Test func downloadTargetPicksTheGGUFQuantForLlamaCpp() {
        var m = FitModel(name: "Qwen/Qwen3-8B", quant: "Q4_K_M")
        #expect(HWFit.downloadTarget(m, backend: "vllm")! == ("Qwen/Qwen3-8B", nil))
        #expect(HWFit.downloadTarget(m, backend: "llamacpp") == nil)
        m.ggufSources = [.init(repo: "unsloth/Qwen3-8B-GGUF", provider: "unsloth", file: nil)]
        #expect(HWFit.downloadTarget(m, backend: "llamacpp")! == ("unsloth/Qwen3-8B-GGUF", "*Q4_K_M*"))
        m.ggufSources = [.init(repo: "unsloth/Qwen3-8B-GGUF", provider: nil, file: "Qwen3-8B-Q8_0.gguf")]
        #expect(HWFit.downloadTarget(m, backend: "llamacpp")!.include == "Qwen3-8B-Q8_0.gguf")
        #expect(HWFit.downloadTarget(FitModel(name: "qwen2.5:14b"), backend: "ollama")! == ("qwen2.5:14b", nil))
        #expect(HWFit.missingGGUFMessage(FitModel(name: "nvidia/X-NVFP4")).contains("NVFP4 checkpoint"))
    }

    @Test func quickRunScalesTPAndContextToThePool() throws {
        let sys: HWSystem = try client.decode(Data(#"""
        {"gpu_vram_gb":96,"gpu_count":4,"has_gpu":true,
         "active_group":{"name":"RTX 4090","vram_each":24,"count":4,"indices":[2,3,4,5],"use_count":4}}
        """#.utf8))
        var m = FitModel(name: "Qwen/Qwen3-32B", requiredGb: 40)
        m.contextLength = 131_072
        // 2×24 = 48 ≥ 40 → TP 2, 8G headroom → 16k ctx, 40/48 > 0.8 → 0.95, pinned to the pool's first two GPUs.
        #expect(HWFit.quickRunFields(m, system: sys) == ["tp": "2", "ctx": "16384", "gpu_mem": "0.95", "gpus": "2,3"])
        m.requiredGb = 10
        #expect(HWFit.quickRunFields(m, system: sys)["ctx"] == "16384")  // 14G headroom
        #expect(HWFit.quickRunFields(FitModel(name: "x", requiredGb: 4), system: nil) == ["tp": "1", "ctx": "8192", "gpu_mem": "0.90"])
    }

    // MARK: GPU preflight

    @Test func gpuPreflightFlagsProcessesAndUsedMemoryOnSelectedGPUs() throws {
        let probe: ServeGPUProbe = try client.decode(Data(#"""
        {"ok":true,"backend":"cuda","gpus":[
          {"index":0,"name":"A","free_mb":2000,"total_mb":24000,"used_mb":22000,"processes":[{"pid":4242,"name":"/usr/bin/python3","used_mb":21000}]},
          {"index":1,"name":"B","free_mb":12000,"total_mb":24000,"used_mb":12000,"processes":[]},
          {"index":2,"name":"C","free_mb":23900,"total_mb":24000,"used_mb":100}]}
        """#.utf8))
        #expect(CookbookTools.gpuPreflightIssues(probe, selected: nil) == [
            "GPU 0: python3 #4242 (21G)", "GPU 1: 12G already used (12G free)",
        ])
        #expect(CookbookTools.gpuPreflightIssues(probe, selected: [2]).isEmpty)
        #expect(CookbookTools.selectedGPUIndexes("0, 2-3") == [0, 2, 3])
        #expect(CookbookTools.selectedGPUIndexes(" ") == nil)
        #expect(CookbookTools.needsGPUPreflight(cmd: "vllm serve x --port 8000", repo: "x"))
        #expect(!CookbookTools.needsGPUPreflight(cmd: "python3 -m pip install vllm", repo: "x"))
    }

    // MARK: SSH

    @Test func installKeyCommandQuotesTheKeyAndPort() {
        let cmd = CookbookTools.installKeyCommand(host: "me@box", port: "2222", publicKey: "ssh-ed25519 AAAA odysseus-cookbook")
        #expect(cmd.hasPrefix("ssh -o StrictHostKeyChecking=accept-new -p 2222 me@box 'KEY='\"'\"'ssh-ed25519 AAAA odysseus-cookbook'\"'\"' && mkdir -p ~/.ssh"))
        #expect(!CookbookTools.installKeyCommand(host: "me@box", port: "22", publicKey: "k").contains("-p 22"))
        #expect(CookbookTools.validSSHHost("me@10.0.0.2") && !CookbookTools.validSSHHost("box; rm -rf"))
    }

    @Test func sshTestReplyClassifiesResult() throws {
        let ok: SSHTestReply = try client.decode(Data(#"{"stdout":"ok\n","stderr":"","exit_code":0}"#.utf8))
        #expect(ok.connected)
        let bad: SSHTestReply = try client.decode(Data(#"{"stdout":"","stderr":"Permission denied (publickey).","exit_code":255}"#.utf8))
        #expect(!bad.connected && bad.failure == "Permission denied (publickey).")
    }

    // MARK: Context fit

    @Test func contextFitForVLLMAndLlamaCpp() throws {
        let sys: HWSystem = try client.decode(Data(#"""
        {"gpu_vram_gb":48,"gpu_count":2,"total_ram_gb":128,"available_ram_gb":100,
         "active_group":{"vram_each":24,"count":2,"indices":[0,1],"use_count":2}}
        """#.utf8))
        let inputs = CookbookTools.FitInputs(name: "Qwen/Qwen3-8B", weightsGB: 16, ctxMax: 40960)
        var f = ServeFields(text: ["backend": "vllm", "tp": "1", "gpu_mem": "0.90", "gpus": "0"])
        // budget 21.6, overhead 1.5, free 4.1G; 8B × 8e-6 = 6.4e-5 G/token → 64,062 → 63,488 capped to 40,960.
        let v = try #require(CookbookTools.contextFit(inputs, fields: f, system: sys))
        #expect(v.ctx == 40960 && v.reason.contains("4.1G free"))
        f["backend"] = "llamacpp"; f["llama_mode"] = "gpu"
        let l = try #require(CookbookTools.contextFit(inputs, fields: f, system: sys))
        #expect(l.ctx == 4096 && l.reason.contains("llama.cpp KV"))
        f["llama_mode"] = "cpu"
        #expect(CookbookTools.contextFit(inputs, fields: f, system: sys)?.reason.hasPrefix("CPU mode") == true)
        let big = CookbookTools.FitInputs(name: "x/70B", weightsGB: 140, ctxMax: 0)
        f = ServeFields(text: ["backend": "vllm", "tp": "1", "gpu_mem": "0.90"])
        #expect(CookbookTools.contextFit(big, fields: f, system: sys)?.ctx == 1024)
        #expect(CookbookTools.contextFit(inputs, fields: f, system: nil)?.ctx == nil)
        f["backend"] = "diffusers"
        #expect(CookbookTools.contextFit(inputs, fields: f, system: sys) == nil)
    }

    @Test func profilesReplyExposesBalancedContext() throws {
        let r: ServeProfiles = try client.decode(Data(#"""
        {"system":{"gpu_vram_gb":24},"profiles":[{"key":"quality","ctx":8192},{"key":"balanced","label":"Balanced","ctx":32768}],
         "model_ctx_max":131072,"model_weights_gb":9.5,"model_probe_error":""}
        """#.utf8))
        #expect(r.balancedCtx == 32768 && r.modelCtxMax == 131_072 && r.modelWeightsGb == 9.5)
    }

    // MARK: Background status

    @Test func activitySummaryMatchesTheWebIndicator() throws {
        func rows(_ json: String) throws -> [RunningTaskStatus] { try client.decode(Data(json.utf8)) }
        let serve = CookbookActivitySummary(try rows(#"[{"session_id":"a","type":"serve","status":"running","progress":"loading 45%"}]"#))
        #expect(serve.text == "loading 45%" && serve.active == 1 && serve.tone == .active)
        let ready = CookbookActivitySummary(try rows(#"[{"session_id":"a","type":"serve","status":"ready"}]"#))
        #expect(ready.text == "ready")
        let dl = CookbookActivitySummary(try rows(#"[{"session_id":"d","type":"download","status":"running","progress":"model.safetensors 37%|███"}]"#))
        #expect(dl.text == "downloading 37%")
        let failed = CookbookActivitySummary(try rows(#"[{"session_id":"a","type":"serve","status":"error"},{"session_id":"b","type":"download","status":"completed"}]"#))
        #expect(failed.text == "error" && failed.tone == .error && failed.errors == 1)
        #expect(CookbookActivitySummary(try rows(#"[{"session_id":"b","type":"download","status":"completed"}]"#)).text == "done")
        #expect(CookbookActivitySummary([]).text == nil)
    }
}
