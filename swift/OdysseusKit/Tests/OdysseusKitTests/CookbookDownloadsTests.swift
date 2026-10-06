import Foundation
import Synchronization
import Testing
@testable import OdysseusKit

/// Own stub so this suite never races ClientTests over StubProtocol's shared state.
final class DownloadsStub: URLProtocol {
    static let state = Mutex<(replies: [String: String], bodies: [String: Data])>(([:], [:]))

    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
    override func stopLoading() {}

    override func startLoading() {
        var body = Data()
        if let stream = request.httpBodyStream {
            stream.open()
            var buf = [UInt8](repeating: 0, count: 4096)
            while stream.hasBytesAvailable {
                let n = stream.read(&buf, maxLength: buf.count)
                if n <= 0 { break }
                body.append(buf, count: n)
            }
            stream.close()
        }
        let key = "\(request.httpMethod ?? "GET") \(request.url!.path)"
        let reply = Self.state.withLock { s in s.bodies[key] = body; return s.replies[key] ?? "{}" }
        let response = HTTPURLResponse(url: request.url!, statusCode: 200, httpVersion: "HTTP/1.1", headerFields: nil)!
        client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
        client?.urlProtocol(self, didLoad: Data(reply.utf8))
        client?.urlProtocolDidFinishLoading(self)
    }
}

@Suite(.serialized) struct CookbookDownloadsTests {
    typealias CD = CookbookDownloads

    let client: OdysseusClient = {
        let config = URLSessionConfiguration.ephemeral
        config.protocolClasses = [DownloadsStub.self]
        return OdysseusClient(baseURL: URL(string: "http://odysseus.test:7860")!, configuration: config)
    }()

    func json(_ key: String) throws -> [String: JSONValue] {
        let data = DownloadsStub.state.withLock { $0.bodies[key] } ?? Data()
        return try JSONDecoder().decode([String: JSONValue].self, from: data)
    }

    // MARK: Input parsing

    @Test func stripsURLsAndCLIPrefixes() {
        #expect(CD.stripHFURL(" https://huggingface.co/Qwen/Qwen3-8B?x=1 ") == "Qwen/Qwen3-8B")
        #expect(CD.stripHFURL("https://huggingface.co/unsloth/Q-GGUF/blob/main/Q4_K_M/m.gguf") == "unsloth/Q-GGUF/Q4_K_M/m.gguf")
        #expect(CD.stripHFURL("hf download org/model") == "org/model")
        #expect(CD.stripHFURL("hf://org/model") == "org/model")
        #expect(CD.stripHFURL("hf.co/org/model:Q8_0") == "org/model:Q8_0")
    }

    @Test func parsesEveryInputShape() {
        #expect(CD.parse("  ") == .empty)
        #expect(CD.parse("llama") == .invalid)
        #expect(CD.parse("qwen2.5:14b") == .ready(.init(repo: "qwen2.5:14b", include: nil, isOllama: true)))
        #expect(CD.parse("org/model") == .ready(.init(repo: "org/model", include: nil, isOllama: false)))
        #expect(CD.parse("org/m-GGUF:Q4_K_M") == .ready(.init(repo: "org/m-GGUF", include: "*Q4_K_M*", isOllama: false)))
        #expect(CD.parse("org/m-GGUF/sub/file-Q8_0.gguf?dl=1")
            == .ready(.init(repo: "org/m-GGUF", include: "file-Q8_0.gguf", isOllama: false)))
        #expect(CD.parse("unsloth/Qwen3-GGUF") == .needsQuant(repo: "unsloth/Qwen3-GGUF"))
        #expect(CD.parse("unsloth/Qwen3-GGUF", picked: "*Q4_K_M*.gguf", pickedRepo: "unsloth/Qwen3-GGUF")
            == .ready(.init(repo: "unsloth/Qwen3-GGUF", include: "*Q4_K_M*.gguf", isOllama: false)))
        // A pick for a different repo is ignored.
        #expect(CD.parse("unsloth/Qwen3-GGUF", picked: "*Q4*", pickedRepo: "other/x") == .needsQuant(repo: "unsloth/Qwen3-GGUF"))
        #expect(CD.scannableRepo("https://huggingface.co/a/b") == "a/b")
        #expect(CD.scannableRepo("a/b:Q4") == nil)
        #expect(CD.scannableRepo("qwen3:8b") == nil)
    }

    @Test func groupsGGUFQuants() {
        #expect(CD.ggufQuant(fromPath: "Q4_K_M/model-Q4_K_M-00001-of-00002.gguf") == "Q4_K_M")
        #expect(CD.ggufQuant(fromPath: "model.iq2_xxs.gguf") == "IQ2_XXS")
        #expect(CD.ggufQuant(fromPath: "UD-Q2_K_XL/x.gguf") == "UD-Q2_K_XL")
        #expect(CD.ggufQuant(fromPath: "README.md") == "")
        let opts = CD.quantOptions(files: [
            "m-Q8_0.gguf", "m-Q4_K_M.gguf", "Q2_K/m-Q2_K-00001-of-00002.gguf", "Q2_K/m-Q2_K-00002-of-00002.gguf", "README.md",
        ])
        #expect(opts.map(\.quant) == ["Q2_K", "Q4_K_M", "Q8_0"])
        #expect(opts[0] == .init(quant: "Q2_K", include: "Q2_K/*Q2_K*.gguf", count: 2))
        #expect(opts[1].include == "*Q4_K_M*.gguf")
        #expect(CD.displayName(.init(repo: "org/m-GGUF", include: "*Q4_K_M*.gguf", isOllama: false)) == "m-GGUF · Q4_K_M")
        #expect(CD.displayName(.init(repo: "org/m", include: nil, isOllama: false)) == "m")
    }

    // MARK: Payloads and commands

    @Test func buildsPayloadsAndCommands() {
        let local = CD.Server(host: "", name: "", port: "", platform: "", downloadDir: "", modelDirs: [],
                              env: "venv", envPath: "/opt/v")
        let p = CD.payload(.init(repo: "org/m", include: "*Q4*", isOllama: false), server: local)
        #expect(p == ["repo_id": .string("org/m"), "include": .string("*Q4*"), "disable_hf_transfer": .bool(true),
                      "env_prefix": .string("source '/opt/v/bin/activate'")])
        let gpu = CD.Server(host: "gpu", name: "Box", port: "2222", platform: "linux", downloadDir: "/data",
                            modelDirs: [], env: "", envPath: "")
        let r = CD.payload(.init(repo: "qwen3:8b", include: nil, isOllama: true), server: gpu)
        #expect(r == ["repo_id": .string("qwen3:8b"), "backend": .string("ollama"), "disable_hf_transfer": .bool(true),
                      "platform": .string("linux"), "remote_host": .string("gpu"), "ssh_port": .string("2222"),
                      "remote_server_name": .string("Box")])

        #expect(CD.cancelCommand(sessionId: "cookbook-ab12", host: "", port: "", platform: "")
            == "tmux send-keys -t 'cookbook-ab12' C-c 2>/dev/null; sleep 2; tmux kill-session -t 'cookbook-ab12' 2>/dev/null")
        #expect(CD.cancelCommand(sessionId: "s", host: "gpu", port: "2222", platform: "")!.hasPrefix("ssh -p 2222 gpu 'PATH="))
        #expect(CD.cancelCommand(sessionId: "s", host: "w", port: "", platform: "windows") == nil)

        let hf = CD.CachedModel(repoId: "org/it's", size: "1.5 GB", path: "/Users/me/.cache/huggingface/hub")
        #expect(CD.deleteCommand(hf, host: "", port: "", platform: "")
            == #"rm -rf '/Users/me/.cache/huggingface/hub/models--org--it'\''s'"#)
        let dir = CD.CachedModel(repoId: "org/m", size: "1 GB", path: "/data", isLocalDir: true)
        #expect(CD.deleteCommand(dir, host: "gpu", port: "22", platform: "") == #"ssh gpu 'rm -rf '\''/data/org/m'\'''"#)
        let ol = CD.CachedModel(repoId: "qwen3:8b", size: "5.2 GB", path: "ollama", isOllama: true)
        #expect(CD.deleteCommand(ol, host: "", port: "", platform: "") == "ollama rm 'qwen3:8b'")
    }

    @Test func parsesSizesAndProgress() {
        #expect(CD.bytes(fromSize: "1.5 GB") == 1.5 * 1_073_741_824)
        #expect(CD.bytes(fromSize: "300 MB") == 300 * 1_048_576)
        #expect(CD.formatBytes(2.25 * 1_073_741_824) == "2.2 GB" || CD.formatBytes(2.25 * 1_073_741_824) == "2.3 GB")
        #expect(CD.fraction(fromProgress: "Downloading 'model.safetensors':  45%|####  | 1.81G/4.02G [00:10<00:12]") == 0.45)
        #expect(CD.fraction(fromProgress: "Fetching 3 files") == nil)
    }

    @Test func readsServersFromState() throws {
        let state = try JSONDecoder().decode([String: JSONValue].self, from: Data(#"""
        {"env": {"env": "conda", "envPath": "base", "servers": [
          {"host": "", "modelDir": "~/.cache/huggingface/hub"},
          {"host": "gpu", "name": "GPU", "port": 2222, "platform": "linux", "modelDirs": ["/m", "/m"], "downloadDir": "/m"}
        ]}}
        """#.utf8))
        let servers = CD.servers(fromState: state)
        #expect(servers.map(\.label) == ["Local", "GPU"])
        #expect(servers[0].env == "conda" && servers[0].modelDirs == ["~/.cache/huggingface/hub"])
        #expect(servers[1].port == "2222" && servers[1].modelDirs == ["/m"])
    }

    // MARK: Requests and decoding

    @Test func decodesCachedAndStatusReplies() async throws {
        DownloadsStub.state.withLock {
            $0.replies["GET /api/model/cached"] = #"""
            {"models":[{"repo_id":"mlx-community/whisper-large-v3-turbo","size":"1.5 GB","nb_files":4,"has_incomplete":false,
            "status":"ready","path":"/Users/sean/.cache/huggingface/hub","is_diffusion":false,"is_video":false,"is_adapter":false,
            "gguf_files":[]}],"host":"local"}
            """#
            $0.replies["GET /api/cookbook/tasks/status"] = #"""
            {"tasks":[{"session_id":"cookbook-1a2b3c4d","type":"download","model":"tiny","status":"running",
            "progress":"Downloading 'config.json': 50%|","phase":"","diagnosis":{"message":"No matching files"},
            "output_tail":"…","exit_code":null,"cmd":"","tps":null,"reqs":null,"pct":null,"remote":"local"}]}
            """#
        }
        let server = CD.Server(host: "gpu", name: "", port: "2222", platform: "linux", downloadDir: "",
                               modelDirs: ["/a", "/b"], env: "", envPath: "")
        let cached = try await client.downloadsCachedModels(server: server)
        #expect(cached.models.first?.repoId == "mlx-community/whisper-large-v3-turbo")
        #expect(cached.models.first?.nbFiles == 4 && cached.models.first?.sizeBytes == 1.5 * 1_073_741_824)

        let tasks = try await client.downloadsTaskStatus()
        #expect(tasks.first?.sessionId == "cookbook-1a2b3c4d")
        #expect(tasks.first?.diagnosisMessage == "No matching files")
        #expect(tasks.first?.outputTail == "…")
    }

    @Test func startsDownloadWithVerbatimKeys() async throws {
        DownloadsStub.state.withLock { $0.replies["POST /api/model/download"] = #"{"ok":true,"session_id":"cookbook-9f","remote":"local"}"# }
        let sid = try await client.downloadsStart(["repo_id": .string("org/m"), "disable_hf_transfer": .bool(true)])
        #expect(sid == "cookbook-9f")
        #expect(try json("POST /api/model/download") == ["repo_id": .string("org/m"), "disable_hf_transfer": .bool(true)])

        DownloadsStub.state.withLock { $0.replies["POST /api/model/download"] = #"{"ok":false,"error":"tmux is required"}"# }
        await #expect(throws: CD.Failure.self) { try await client.downloadsStart(["repo_id": .string("x/y")]) }
    }

    @Test func updatesTasksWithoutRenamingStateKeys() async throws {
        DownloadsStub.state.withLock {
            $0.replies["GET /api/cookbook/state"] = #"{"env":{"hostPlatform":"","servers":[]},"tasks":[{"sessionId":"a","remoteHost":""}],"serveState":{"repo_id":"x"}}"#
        }
        try await client.downloadsUpdateTasks { tasks, removed in
            tasks.removeAll()
            removed["a"] = .number(1)
        }
        let sent = try json("POST /api/cookbook/state")
        #expect(sent["tasks"] == .array([]))
        #expect(sent["removedTasks"] == .object(["a": .number(1)]))
        #expect(sent["serveState"] == .object(["repo_id": .string("x")]))
        #expect(sent["env"]?.objectValue?["hostPlatform"] == .string(""))
    }
}
