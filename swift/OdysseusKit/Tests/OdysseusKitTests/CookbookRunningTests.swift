import Foundation
import Synchronization
import Testing
@testable import OdysseusKit

/// Own stub (not ClientTests' StubProtocol) so this suite can run in parallel with it.
final class RunningStub: URLProtocol {
    static let state = Mutex<(reply: Data, bodies: [(String, Data)])>((Data(), []))

    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
    override func stopLoading() {}

    override func startLoading() {
        var body = request.httpBody ?? Data()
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
        let line = "\(request.httpMethod ?? "GET") \(request.url!.path())"
        let reply = Self.state.withLock { s in s.bodies.append((line, body)); return s.reply }
        let response = HTTPURLResponse(url: request.url!, statusCode: 200, httpVersion: "HTTP/1.1", headerFields: [:])!
        client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
        client?.urlProtocol(self, didLoad: reply)
        client?.urlProtocolDidFinishLoading(self)
    }
}

private let stateFixture = #"""
{"env":{"servers":[{"name":"GPU Box","host":"sean@gpu","port":2222,"platform":"linux"}],"hfTokenConfigured":false},
 "presets":[{"label":"keep me"}],
 "tasks":[
  {"id":"serve-abc","sessionId":"serve-abc","name":"Qwen3-8B","type":"serve","status":"running","ts":1700000000000,
   "remoteHost":"sean@gpu","sshPort":2222,
   "payload":{"repo_id":"Qwen/Qwen3-8B","remote_host":"sean@gpu","_cmd":"vllm serve Qwen/Qwen3-8B --port 8001","_env":"venv","_envPath":"/opt/venv/bin/python","_gpus":"0,1"}},
  {"sessionId":"dl-1","name":"bash","type":"download","status":"done","payload":{"repo_id":"org/Model-GGUF","include":"*Q4_K_M*"}},
  {"name":"no session"}
 ],
 "removedTasks":{"old":1}}
"""#

@Suite(.serialized) struct CookbookRunningTests {
    let client: OdysseusClient = {
        let config = URLSessionConfiguration.ephemeral
        config.protocolClasses = [RunningStub.self]
        return OdysseusClient(baseURL: URL(string: "http://odysseus.test:7860")!, configuration: config)
    }()

    private func stub(_ json: String) { RunningStub.state.withLock { $0 = (Data(json.utf8), []) } }
    private var sent: [(String, Data)] { RunningStub.state.withLock { $0.bodies } }

    @Test func decodesStateTasksAndServers() async throws {
        stub(stateFixture)
        let state = try await client.runningCookbookState()
        #expect(state.tasks.map(\.sessionId) == ["serve-abc", "dl-1"])
        let serve = state.tasks[0]
        #expect(serve.sshPort == "2222")
        #expect(serve.remoteHost == "sean@gpu")
        #expect(serve.command == "vllm serve Qwen/Qwen3-8B --port 8001")
        #expect(serve.repoID == "Qwen/Qwen3-8B")
        #expect(serve.isShellSafe)
        #expect(state.servers == [RunningCookbookServer(name: "GPU Box", host: "sean@gpu", port: "2222", platform: "linux")])
    }

    @Test func removingTasksRoundTripsStateWithoutRenamingKeys() async throws {
        stub(stateFixture)
        try await client.runningUpdateTasks(remove: ["dl-1"])
        let post = try #require(sent.last)
        #expect(post.0 == "POST /api/cookbook/state")
        let body = try JSONDecoder().decode(JSONValue.self, from: post.1)
        let tasks = body["tasks"]?.arrayValue ?? []
        #expect(tasks.compactMap { $0["sessionId"]?.stringValue } == ["serve-abc"])
        #expect(tasks.first?["payload"]?["remote_host"]?.stringValue == "sean@gpu")
        #expect(body["removedTasks"]?["dl-1"]?.doubleValue != nil)
        #expect(body["removedTasks"]?["old"] == .number(1))
        #expect(body["presets"]?.arrayValue?.count == 1)
    }

    @Test func statusDecodesBackendShape() async throws {
        stub(#"{"tasks":[{"session_id":"serve-abc","type":"serve","model":"Qwen3-8B","status":"running","progress":"loading 45%","phase":"loading 45%","diagnosis":{"message":"CUDA out of memory"},"output_tail":"Loading...","exit_code":null,"cmd":"vllm serve","tps":12.5,"reqs":2,"pct":45,"remote":"sean@gpu"}]}"#)
        let s = try #require(try await client.runningTaskStatuses().first)
        #expect(s.sessionId == "serve-abc")
        #expect(s.outputTail == "Loading...")
        #expect(s.diagnosisMessage == "CUDA out of memory")
        #expect(s.tps == 12.5 && s.reqs == 2 && s.pct == 45)
    }

    @Test func shellExecSendsCommandAndTimeout() async throws {
        stub(#"{"stdout":"hi","stderr":"","exit_code":0}"#)
        let r = try await client.runningShell("tmux ls", timeout: 15)
        #expect(r.exitCode == 0 && r.stdout == "hi")
        let body = try JSONDecoder().decode([String: JSONValue].self, from: try #require(sent.last).1)
        #expect(body == ["command": .string("tmux ls"), "timeout": .number(15)])
    }

    @Test func serveFailureSurfacesError() async throws {
        stub(#"{"ok":false,"error":"tmux not found"}"#)
        await #expect(throws: OdysseusError.self) { _ = try await client.runningServe(["repo_id": .string("x")]) }
        stub(#"{"ok":true,"session_id":"serve-new"}"#)
        #expect(try await client.runningServe(["repo_id": .string("x")]) == "serve-new")
    }

    // MARK: Commands

    private func task(_ json: String) -> RunningCookbookTask {
        RunningCookbookTask(json: try! JSONDecoder().decode(JSONValue.self, from: Data(json.utf8)))!
    }

    @Test func tmuxCommandsMatchTheWeb() {
        let local = task(#"{"sessionId":"serve-1","type":"serve"}"#)
        #expect(RunningTmux.capture(local) == "tmux capture-pane -t serve-1 -p -S -500 2>/dev/null")
        #expect(RunningTmux.gracefulKill(local) == "tmux send-keys -t serve-1 C-c 2>/dev/null; sleep 2; tmux kill-session -t serve-1 2>/dev/null")
        #expect(RunningTmux.attach(local) == "tmux attach -t serve-1")

        let remote = task(#"{"sessionId":"serve-2","remoteHost":"me@box","sshPort":"2222"}"#)
        #expect(RunningTmux.hasSession(remote)
            == #"ssh -p 2222 me@box 'PATH="$HOME/.local/bin:$HOME/bin:/opt/homebrew/bin:/usr/local/bin:$PATH"; tmux has-session -t serve-2 2>/dev/null'"#)
        #expect(RunningTmux.forceKill(remote).hasPrefix("ssh -p 2222 me@box 'PATH="))
        #expect(RunningTmux.forceKill(remote).contains(##"tmux list-panes -t serve-2 -F "#{pane_pid}""##))

        let win = task(#"{"sessionId":"serve-3","platform":"windows","remoteHost":"pc"}"#)
        #expect(RunningTmux.capture(win).hasPrefix("ssh pc 'powershell -Command"))
        #expect(RunningTmux.capture(win).contains(#"odysseus-sessions\serve-3.log"#))
        #expect(RunningTmux.gracefulKill(win).contains("Stop-Tree"))
    }

    @Test func unsafeValuesAreRejected() {
        #expect(!task(#"{"sessionId":"x; rm -rf ~"}"#).isShellSafe)
        #expect(!task(#"{"sessionId":"ok","remoteHost":"h'$(id)"}"#).isShellSafe)
        #expect(RunningTmux.shQuote("it's") == #"'it'\''s'"#)
    }

    @Test func endpointAndEnvForRelaunch() {
        let vllm = task(#"{"sessionId":"s","remoteHost":"me@box","payload":{"_cmd":"vllm serve m --port 8001","_env":"venv","_envPath":"/opt/venv/bin/python3.11/"}}"#)
        #expect(RunningTmux.endpointURL(vllm, output: "") == "http://box:8001/v1")
        #expect(RunningTmux.envPrefix(vllm) == "source /opt/venv/bin/activate")
        #expect(RunningTmux.ollamaUnload(vllm, output: "") == nil)

        let ollama = task(#"{"sessionId":"s","name":"llama3","payload":{"_cmd":"OLLAMA_HOST=0.0.0.0:11500 ollama serve"}}"#)
        #expect(RunningTmux.endpointURL(ollama, output: "") == "http://127.0.0.1:11500/v1")
        #expect(RunningTmux.ollamaUnload(ollama, output: "")?.contains("http://127.0.0.1:11500/api/generate") == true)
    }

    // MARK: Rules

    private func live(_ status: String, tail: String = "") -> RunningTaskStatus {
        try! JSONDecoder().decode(RunningTaskStatus.self, from: Data(#"{"sessionId":"s","status":"\#(status)","outputTail":"\#(tail)"}"#.utf8))
    }

    @Test func statusReconcilesLiveState() {
        let dl = task(#"{"sessionId":"s","type":"download","status":"running"}"#)
        #expect(RunningTaskRules.status(dl, live: live("stopped")) == "crashed")
        #expect(RunningTaskRules.status(dl, live: live("stopped", tail: "DOWNLOAD_OK")) == "done")
        #expect(RunningTaskRules.status(dl, live: live("completed")) == "done")
        #expect(RunningTaskRules.status(dl, live: nil) == "running")

        let serve = task(#"{"sessionId":"s","type":"serve","status":"running"}"#)
        #expect(RunningTaskRules.status(serve, live: live("running", tail: "INFO: Application startup complete.")) == "ready")
        #expect(RunningTaskRules.status(serve, live: live("stopped")) == "stopped")
        #expect(RunningTaskRules.status(task(#"{"sessionId":"s","type":"serve","status":"done"}"#), live: nil) == "error")

        let pip = task(#"{"sessionId":"s","type":"serve","status":"error","output":"Successfully installed vllm","payload":{"_cmd":"python3 -m pip install vllm"}}"#)
        #expect(RunningTaskRules.status(pip, live: nil) == "done")
    }

    @Test func badgesFollowTheWeb() {
        #expect(RunningTaskRules.badge(type: "download", status: "running", progress: "model.gguf: 42%|####").text == "42%")
        #expect(RunningTaskRules.badge(type: "download", status: "running", progress: "Downloading 'a' to 'b'").text == "downloading")
        #expect(RunningTaskRules.badge(type: "serve", status: "running", progress: "loading 45%") == ("loading 45%", .active))
        #expect(RunningTaskRules.badge(type: "serve", status: "error", progress: "") == ("stopped", .warn))
        #expect(RunningTaskRules.badge(type: "download", status: "done", progress: "") == ("finished", .done))
    }

    @Test func clearRules() {
        let dl = task(#"{"sessionId":"s","type":"download"}"#)
        #expect(RunningTaskRules.canClear(dl, status: "done", output: "DOWNLOAD_OK"))
        #expect(!RunningTaskRules.canClear(dl, status: "crashed", output: "model-00012-of-00082.safetensors:  56%|"))
        #expect(!RunningTaskRules.canClear(dl, status: "running", output: ""))
    }

    @Test func uptimeAndEta() {
        let start = Date(timeIntervalSince1970: 0)
        #expect(RunningTaskRules.uptime(type: "serve", since: start, now: Date(timeIntervalSince1970: 187), pct: nil) == "uptime: 3m 07s")
        #expect(RunningTaskRules.uptime(type: "download", since: start, now: Date(timeIntervalSince1970: 60), pct: 50)
            == "downloading: 1m 00s · ETA 1m 00s")
        #expect(RunningTaskRules.uptime(type: "serve", since: start, now: Date(timeIntervalSince1970: 3720), pct: nil) == "uptime: 1h 02m")
    }

    @Test func ansiIsStripped() {
        #expect(RunningTaskRules.stripANSI("\u{1B}[32mINFO\u{1B}[0m ready\n50%\r100%") == "INFO ready\n100%")
        #expect(RunningTaskRules.stripANSI("\u{1B}]0;title\u{07}plain") == "plain")
    }

    @Test func crashReportRedactsSecrets() {
        let t = task(#"{"sessionId":"serve-9","type":"serve","name":"m","payload":{"repo_id":"o/m","_cmd":"HF_TOKEN=hf_abcdefghijklmnopqrstu vllm serve o/m --port 8002 --api-key sk-abcdefghijklmnopqr"}}"#)
        let r = RunningTaskRules.crashReport(t, status: "crashed", output: "Bearer abcdefghijklmnop\nboom", diagnosis: "OOM")
        #expect(!r.contains("hf_abcdefghijklmnopqrstu"))
        #expect(!r.contains("sk-abcdefghijklmnopqr"))
        #expect(!r.contains("Bearer abcdefghijklmnop"))
        #expect(r.contains("- Port: `8002`"))
        #expect(r.contains("- Diagnosis: OOM"))
        #expect(r.hasSuffix("boom\n```"))
    }
}
