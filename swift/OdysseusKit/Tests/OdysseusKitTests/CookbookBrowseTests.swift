import Foundation
import Testing
@testable import OdysseusKit

struct CookbookBrowseTests {
    let client = OdysseusClient(baseURL: URL(string: "http://odysseus.test:7860")!)

    @Test func decodesHWFitModelsReply() throws {
        let json = #"""
        {"system":{"total_ram_gb":24.0,"available_ram_gb":16.8,"cpu_cores":18,"has_gpu":true,"gpu_name":"Apple M5 Pro",
          "gpu_vram_gb":18.0,"gpu_count":1,"detected_gpu_count":1,"gpus":[{"index":0,"name":"Apple M5 Pro","vram_gb":18.0}],
          "gpu_groups":[{"name":"Apple M5 Pro","vram_each":18.0,"count":1,"indices":[0],"vram_total":18.0}],
          "backend":"metal","unified_memory":true,"hardware_visibility_warning":{"title":"T","message":"M"}},
         "models":[{"name":"google/gemma-4-26B-A4B-it-qat-q4_0-gguf","provider":"Google","parameter_count":"25.2B",
          "params_b":25.2,"is_moe":true,"use_case":"multimodal","fit_level":"good","run_mode":"gpu","quant":"QAT-INT4",
          "context":50000,"required_gb":14.6,"speed_tps":71.1,"score":95.1,
          "scores":{"quality":89.0,"speed":100,"fit":100,"context":100},
          "gguf_sources":[{"repo":"google/gemma-4-26B-A4B-it-qat-q4_0-gguf","provider":"Google"}],
          "context_length":262144,"release_date":null,"target_context":null}]}
        """#
        let r: HWFitResponse = try client.decode(Data(json.utf8))
        #expect(r.system?.gpuGroups?.first?.vramEach == 18)
        #expect(r.system?.hardwareVisibilityWarning?.title == "T")
        #expect(r.system?.totalGPUs == 1)
        let m = try #require(r.models.first)
        #expect(m.fit == .good && m.isMoe == true && m.contextLength == 262_144 && m.releaseDate == nil)
        #expect(m.scores?.quality == 89)
        #expect(HWFit.downloadSource(m, backend: "llamacpp") == ("google/gemma-4-26B-A4B-it-qat-q4_0-gguf", "GGUF"))
    }

    @Test func normalisesImageModels() throws {
        let json = #"{"id":"mlx-community/DDColor-fp16","name":"DDColor","params_b":0.228,"vram_needed":1.3,"quant":"BF16","fit":"perfect","score":80.4,"capabilities":["image-editing"]}"#
        let raw: ImageFitModel = try client.decode(Data(json.utf8))
        let m = raw.normalized
        #expect(m.name == "mlx-community/DDColor-fp16" && m.isImageGen && m.fit == .perfect && m.requiredGb == 1.3)
        #expect(m.runMode == "image-editing" && m.parameterCount == "0.228B")
        #expect(HWFit.backend(for: m, systemBackend: "metal").id == "mlx_image")
    }

    @Test func decodesStateAndServerKeys() throws {
        let json = #"{"env":{"servers":[{"host":"","name":"Local"},{"name":"Box","host":"me@gpu","port":2222,"envPath":"/v","platform":"linux"}],"defaultServer":"me@gpu","hfTokenConfigured":true},"tasks":[{"id":1}]}"#
        let s: CookbookState = try client.decode(Data(json.utf8))
        let servers = try #require(s.env?.servers)
        #expect(servers[0].isLocal && servers[0].key == "local")
        #expect(servers[1].port == "2222")
        #expect(servers[1].key == "srv:Box|me%40gpu|2222|%2Fv|linux")
        #expect(HWTarget(servers[1]) == HWTarget(host: "me@gpu", sshPort: "2222", platform: "linux"))
        #expect(HWTarget(servers[0]) == .local)
        #expect(s.tasks?.count == 1)
    }

    @Test func buildsHWFitQuery() {
        var q = HWFitQuery()
        q.target = HWTarget(host: "me@gpu", sshPort: "2222")
        q.search = " qwen "
        q.quant = "Q8_0"
        q.gpuCount = 2
        q.gpuGroup = 1
        q.fitOnly = true
        var items = q.queryItems
        #expect(items["host"] == "me@gpu" && items["ssh_port"] == "2222" && items["search"] == "qwen")
        #expect(items["gpu_count"] == "2" && items["gpu_group"] == "1" && items["fit_only"] == "1")
        #expect(items["ctx"] == "50000" && items["use_case"] == "general" && items["fresh"] == nil)

        // Manual hardware replaces the pool overrides and forces a fresh probe.
        q.manual = .init(mode: .gpu, gpuCount: 2, vramGb: 24, ramGb: 64, backend: "rocm")
        items = q.queryItems
        #expect(items["gpu_count"] == nil && items["fresh"] == "1")
        #expect(items["manual_mode"] == "gpu" && items["manual_vram_gb"] == "24" && items["manual_ram_gb"] == "64")
        #expect(items["manual_backend"] == "rocm")

        // Image mode drops LLM-only params.
        q.useCase = .imageGen
        items = q.queryItems
        #expect(items["use_case"] == nil && items["quant"] == nil && items["ctx"] == nil && items["fit_only"] == nil)
    }

    @Test func detectsBackends() {
        func b(_ name: String, _ quant: String, _ sys: String = "cuda") -> String {
            HWFit.backend(for: FitModel(name: name, quant: quant), systemBackend: sys).id
        }
        #expect(b("qwen2.5:14b", "Q4_K_M") == "ollama")
        #expect(b("mlx-community/Qwen3-4B-4bit", "mlx-4bit") == "mlx")
        #expect(b("Qwen/Qwen3-32B-AWQ", "AWQ-4bit") == "vllm")
        #expect(b("bartowski/Llama-GGUF", "Q4_K_M") == "llamacpp")
        #expect(b("Qwen/Qwen3-8B", "BF16", "metal") == "mlx")
        #expect(b("Qwen/Qwen3-8B", "BF16", "rocm") == "sglang")
        #expect(b("Qwen/Qwen3-8B", "BF16") == "vllm")
        #expect(HWFit.modeLabel(FitModel(name: "x/y-FP8", quant: "FP8"), systemBackend: "metal") == "vLLM/SGLang")
        #expect(HWFit.quantSuffix(FitModel(name: "QuantTrio/MiniMax-M2-AWQ", quant: "AWQ-4bit")) == "4bit")
        #expect(HWFit.quantSuffix(FitModel(name: "a/b", quant: "FP4-MoE-Mixed")) == "FP4-MoE-M…")
    }

    @Test func sortsLikeTheWeb() {
        let rows = [
            FitModel(name: "a", fitLevel: "good", requiredGb: 9, score: 50, releaseDate: "2025-01-01"),
            FitModel(name: "b", fitLevel: "perfect", requiredGb: 4, score: 40, releaseDate: nil),
            FitModel(name: "c", fitLevel: "perfect", requiredGb: 20, score: 90, releaseDate: "2026-01-01"),
        ]
        #expect(HWFit.sorted(rows, by: .fit, ascending: false).map(\.name) == ["c", "b", "a"])
        #expect(HWFit.sorted(rows, by: .newest, ascending: false).map(\.name) == ["c", "a", "b"])
        #expect(HWFit.sorted(rows, by: .newest, ascending: true).map(\.name) == ["a", "c", "b"])
        #expect(HWFit.sorted(rows, by: .vram, ascending: true).map(\.name) == ["b", "a", "c"])
    }

    @Test func mergesOllamaRows() {
        let lib = [OllamaLibraryModel(name: "qwen3", description: "chat", sizes: ["8b", "8x7b", "135m"]),
                   OllamaLibraryModel(name: "other", sizes: [])]
        let rows = HWFit.ollamaRows(lib, vram: 18, ram: 24, search: "")
        #expect(rows.map(\.name) == ["qwen3:8b", "qwen3:8x7b", "qwen3:135m", "other:latest"])
        #expect(rows.map(\.fitLevel) == ["perfect", "too_tight", "perfect", "no_fit"])
        #expect(rows[0].parameterCount == "8.0B" && rows[2].parameterCount == "135M")
        #expect(HWFit.ollamaRows(lib, vram: 0, ram: 24, search: "CHAT").count == 3)
        #expect(HWFit.filter(rows, engine: "ollama", appleImageTarget: false, systemBackend: "metal").count == 4)
        #expect(HWFit.filter(rows, engine: "vllm", appleImageTarget: false, systemBackend: "metal").isEmpty)
    }

    @Test func helpers() {
        #expect(hwfitValidGPUCounts(poolSize: 6) == [1, 2, 4, 6])
        #expect(hwfitValidGPUCounts(poolSize: 0) == [])
        #expect(HWFit.contextPresets.map(HWFit.contextLabel) == ["8k", "16k", "33k", "50k", "131k", "Max"])
        #expect(HFLatestModel(repoId: "x/Qwen-AWQ").looksAWQLike)
        #expect(!HFLatestModel(repoId: "x/Qwen-8B", tags: ["safetensors"]).looksAWQLike)
    }
}
