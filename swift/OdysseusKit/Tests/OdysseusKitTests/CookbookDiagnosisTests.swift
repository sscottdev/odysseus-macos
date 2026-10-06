import Foundation
import Synchronization
import Testing
@testable import OdysseusKit

/// Own stub so this suite never races ClientTests over shared state.
private final class DiagStub: URLProtocol {
    static let state = Mutex<(body: Data, captured: [(URLRequest, Data)])>((Data(), []))
    static func reset(_ json: String) { state.withLock { $0 = (Data(json.utf8), []) } }
    static var last: (URLRequest, Data)? { state.withLock { $0.captured.last } }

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
        let reply = Self.state.withLock { s in s.captured.append((request, body)); return s.body }
        client?.urlProtocol(self, didReceive: HTTPURLResponse(url: request.url!, statusCode: 200, httpVersion: nil, headerFields: nil)!,
                            cacheStoragePolicy: .notAllowed)
        client?.urlProtocol(self, didLoad: reply)
        client?.urlProtocolDidFinishLoading(self)
    }
}

@Suite(.serialized) struct CookbookDiagnosisTests {
    let client: OdysseusClient = {
        let config = URLSessionConfiguration.ephemeral
        config.protocolClasses = [DiagStub.self]
        return OdysseusClient(baseURL: URL(string: "http://odysseus.test:7860")!, configuration: config)
    }()

    private func json(_ data: Data) throws -> [String: JSONValue] {
        try JSONDecoder().decode([String: JSONValue].self, from: data)
    }

    // MARK: Diagnosis engine

    @Test func outOfMemoryOffersTensorParallelRetries() throws {
        let d = try #require(CookbookDiagnoser.diagnose("RuntimeError: CUDA out of memory. Tried to allocate 2 GiB"))
        #expect(d.message.hasPrefix("GPU ran out of memory"))
        #expect(d.suggestion == "Suggested action: Retry with TP=2.")
        #expect(d.actions.first == DiagnosisAction("Retry with TP=2", .adjust(.replace(flag: "--tensor-parallel-size", value: "2"))))
    }

    @Test func gatedRepoLinksToTheModelPage() throws {
        let d = try #require(CookbookDiagnoser.diagnose("403 Forbidden: Access to model meta-llama/Llama-3.1-8B is restricted."))
        #expect(d.actions == [DiagnosisAction("Request access on HF", .open(URL(string: "https://huggingface.co/meta-llama/Llama-3.1-8B")!))])
        let bare = try #require(CookbookDiagnoser.diagnose("401 Unauthorized"))
        #expect(bare.actions.first?.fix == .open(URL(string: "https://huggingface.co/settings/gated-repos")!))
    }

    @Test func buildToolsWinOverTheLlamaServerCatchAll() throws {
        let d = try #require(CookbookDiagnoser.diagnose("cmake: command not found\nllama-server: command not found"))
        #expect(d.message.hasPrefix("cmake is required"))
        #expect(d.actions.first?.fix == .dependency("llama_cpp"))
    }

    @Test func tracebacksAreSuppressedOnceTheServerIsHealthy() {
        let crash = "Traceback (most recent call last):\n  File \"x.py\"\nValueError: boom"
        #expect(CookbookDiagnoser.diagnose(crash)?.message.hasPrefix("Python traceback detected") == true)
        #expect(CookbookDiagnoser.diagnose(crash + "\nvllm.engine failed")?.actions.first?.fix == .run("pkill -f vllm"))
        #expect(CookbookDiagnoser.diagnose(crash + "\nINFO: Application startup complete.") == nil)
        #expect(CookbookDiagnoser.diagnose("all good") == nil)
    }

    @Test func fixesUseTheServeCommandsPython() throws {
        let cmd = "/opt/venv/bin/python3 -m mlx_lm.server --model x --port 8080"
        #expect(CookbookDiagnoser.python(fromServeCommand: cmd) == "/opt/venv/bin/python3")
        #expect(CookbookDiagnoser.python(fromServeCommand: "vllm serve x") == "python3")
        let d = try #require(CookbookDiagnoser.diagnose("No module named 'mlx_lm'", cmd: cmd))
        #expect(d.actions.first?.fix == .run("/opt/venv/bin/python3 -m pip install -U mlx-lm"))
    }

    @Test func commandEditsMatchTheWebRetries() {
        let cmd = "vllm serve m --tensor-parallel-size 1 --swap-space 4 --port 8000"
        #expect(CommandEdit.replace(flag: "--tensor-parallel-size", value: "2").apply(to: cmd)
                == "vllm serve m --tensor-parallel-size 2 --swap-space 4 --port 8000")
        #expect(CommandEdit.replace(flag: "--max-model-len", value: "4096").apply(to: cmd) == cmd + " --max-model-len 4096")
        #expect(CommandEdit.remove("--swap-space").apply(to: cmd) == "vllm serve m --tensor-parallel-size 1 --port 8000")
        #expect(CommandEdit.append("--enforce-eager").apply(to: cmd + " --enforce-eager") == cmd + " --enforce-eager")
        #expect(CommandEdit.prepend("X=1 ").apply(to: "vllm") == "X=1 vllm")
        #expect(CommandEdit.replace(flag: "--cuda-graph-backend-decode", value: "disabled")
                .apply(to: "sglang --cuda-graph-max-bs-decode 8") == "sglang --cuda-graph-backend-decode disabled")
    }

    @Test func backendDiagnosisBecomesActions() async throws {
        let fixture = #"""
        {"tasks":[{"session_id":"serve-1","type":"serve","model":"Qwen3","status":"error","phase":"",
          "diagnosis":{"message":"Port is already in use.","suggestions":[
            {"label":"retry on port 8001","op":"replace","flag":"--port","value":"8001"},
            {"label":"set HF token","op":"manual"}]},
          "output_tail":"OSError: Address already in use","exit_code":1,"cmd":"vllm serve q --port 8000","tps":null,"remote":"local"}]}
        """#
        DiagStub.reset(fixture)
        let task = try #require(try await client.diagnosisTasks().first)
        #expect(DiagStub.last?.0.url?.path == "/api/cookbook/tasks/status")
        #expect(task.sessionId == "serve-1" && task.outputTail?.contains("Address") == true && !task.isRemote)
        let d = CookbookDiagnoser.from(try #require(task.diagnosis))
        #expect(d.actions == [DiagnosisAction("Retry on port 8001", .adjust(.replace(flag: "--port", value: "8001")))])
        #expect(d.suggestion == "Suggested action: set HF token.")
        let bundle = CookbookDiagnoser.bundle(task: task, diagnosis: d, output: task.outputTail ?? "")
        #expect(bundle.contains("- ID: serve-1") && bundle.contains("```bash\nvllm serve q --port 8000\n```"))
    }

    // MARK: Servers, shell, packages

    @Test func serversDecodeNumericPortsAndQuoteSSH() async throws {
        DiagStub.reset(#"{"env":{"servers":[{"name":"gpu","host":"me@box","port":2222,"envPath":"/srv/venv/"},{"host":"mac"}]}}"#)
        let servers = try await client.diagnosisServers()
        #expect(servers.count == 2 && servers[0].port == "2222" && servers[1].label == "mac")
        #expect(servers[0].python == "/srv/venv/bin/python3" && servers[1].python == "python3")
        #expect(servers[0].ssh("echo 'hi'") == #"ssh -o ConnectTimeout=10 -p 2222 me@box 'echo '\''hi'\'''"#)
    }

    @Test func packagesQueryTheSelectedServer() async throws {
        DiagStub.reset(#"{"packages":[{"name":"tmux","pip":"","category":"System","target":"remote","kind":"system","installed":false,"applicable":true},{"name":"APFEL","kind":"system","applicable":false,"installed":false,"install_cmd":"brew install apfel"},{"name":"vllm","pip":"vllm","installed":true,"pip_update_available":true,"build_deps_missing":[]}]}"#)
        let pkgs = try await client.dependencyPackages(server: DiagServer(host: "me@box", port: "2222", envPath: "/v"))
        let url = try #require(DiagStub.last?.0.url)
        #expect(url.path == "/api/cookbook/packages")
        #expect(url.query == "host=me@box&ssh_port=2222&venv=/v")
        #expect(pkgs.map(\.isVisible) == [true, false, true])
        #expect(pkgs[1].installCmd == "brew install apfel" && pkgs[2].pipUpdateAvailable == true)
    }

    @Test func systemDepsPostTheTarget() async throws {
        DiagStub.reset(#"{"ok":true,"exit_code":0,"output":"==> Installing tmux","error":null}"#)
        let reply = try await client.installSystemDeps(["tmux"], server: nil)
        let (req, body) = try #require(DiagStub.last)
        #expect(req.url?.path == "/api/cookbook/install-system-deps" && req.httpMethod == "POST")
        #expect(try json(body) == ["packages": .array([.string("tmux")])])
        #expect(reply.ok && reply.output == "==> Installing tmux")
    }

    @Test func shellLinesParseOutputAndExit() {
        #expect(ShellLine(SSEMessage(data: #"{"stream":"stdout","data":"Collecting vllm"}"#)) == .output("Collecting vllm"))
        #expect(ShellLine(SSEMessage(data: #"{"exit_code":0}"#)) == .exit(0))
        #expect(ShellLine(SSEMessage(data: "nonsense")) == nil)
    }

    // MARK: Scheduled serves

    @Test func windowsBecomeUTCScheduleFields() {
        let weekdays = ServeWindow(start: 9 * 60, end: 17 * 60, days: [0, 1, 2, 3, 4])
        #expect(weekdays.fields(utcOffset: 0) == .init(schedule: "cron", scheduledTime: "09:00", cronExpression: "0 9 * * 1-5"))
        #expect(weekdays.duration == 480)
        // 08:30 in UTC+9 is 23:30 the previous UTC day.
        let early = ServeWindow(start: 8 * 60 + 30, end: 9 * 60, days: [0, 1, 2, 3, 4])
        #expect(early.fields(utcOffset: 540).cronExpression == "30 23 * * 0,1,2,3,4")
        #expect(ServeWindow(start: 60, end: 120, days: Set(0..<7)).fields(utcOffset: 0) == .init(schedule: "daily", scheduledTime: "01:00"))
        #expect(ServeWindow(start: 60, end: 120, days: [6]).fields(utcOffset: -60) == .init(schedule: "weekly", scheduledTime: "02:00", scheduledDay: 6))
        #expect(ServeWindow(start: 22 * 60, end: 2 * 60, days: [5]).duration == 240)
        #expect(early.rrule == "FREQ=WEEKLY;BYDAY=MO,TU,WE,TH,FR")
    }

    @Test func windowsRoundTripThroughTasks() throws {
        for offset in [0, 540, -420] {
            for window in [ServeWindow(start: 8 * 60 + 30, end: 17 * 60, days: [0, 2, 6]),
                           ServeWindow(start: 23 * 60, end: 60, days: [4]),
                           ServeWindow(start: 0, end: 600, days: Set(0..<7))] {
                let f = window.fields(utcOffset: offset)
                let serve = ScheduledServe(id: "t", name: "Serve: x", prompt: #"{"end_after_min":\#(window.duration)}"#,
                                           action: "cookbook_serve", schedule: f.schedule, scheduledTime: f.scheduledTime,
                                           scheduledDay: f.scheduledDay, cronExpression: f.cronExpression)
                #expect(ServeWindow(serve: serve, utcOffset: offset) == window, "offset \(offset) \(window)")
            }
        }
    }

    @Test func createAndEditSendTheTaskShape() async throws {
        DiagStub.reset(#"{"id":"t1","name":"Serve: Qwen3-8B","prompt":"{}","action":"cookbook_serve","schedule":"daily","scheduled_time":"09:00","status":"active"}"#)
        let window = ServeWindow(start: 9 * 60, end: 10 * 60, days: Set(0..<7))
        let created = try await client.saveScheduledServe(existing: nil, repoID: "Qwen/Qwen3-8B", host: "", window: window, utcOffset: 0)
        var (req, body) = try #require(DiagStub.last)
        #expect(req.url?.path == "/api/tasks" && req.httpMethod == "POST")
        var sent = try json(body)
        #expect(sent["name"] == .string("Serve: Qwen3-8B") && sent["action"] == .string("cookbook_serve"))
        #expect(sent["task_type"] == .string("action") && sent["trigger_type"] == .string("schedule"))
        #expect(sent["schedule"] == .string("daily") && sent["scheduled_time"] == .string("09:00") && sent["cron_expression"] == nil)
        #expect(sent["prompt"] == .string(#"{"end_after_min":60,"host":"","preset":"Qwen3-8B","repo_id":"Qwen\/Qwen3-8B"}"#))

        var existing = created
        existing.prompt = #"{"cookbook_event_uid":"ev1","end_after_min":60}"#
        try await client.saveScheduledServe(existing: existing, repoID: "Qwen/Qwen3-8B", host: "me@box",
                                            window: ServeWindow(start: 9 * 60, end: 10 * 60, days: [0]), utcOffset: 0)
        (req, body) = try #require(DiagStub.last)
        sent = try json(body)
        #expect(req.url?.path == "/api/tasks/t1" && req.httpMethod == "PUT")
        #expect(sent["schedule"] == .string("weekly") && sent["scheduled_day"] == .number(0) && sent["cron_expression"] == .string(""))
        #expect(sent["prompt"]?.stringValue?.contains(#""cookbook_event_uid":"ev1""#) == true)
    }

    @Test func listKeepsOnlyCookbookServes() async throws {
        DiagStub.reset(#"{"tasks":[{"id":"a","name":"Daily digest","action":"daily_digest","status":"active"},{"id":"b","name":"Serve: x","action":"cookbook_serve","status":"paused","next_run":"2026-10-07T09:00:00Z"}]}"#)
        let serves = try await client.scheduledServes()
        #expect(serves.map(\.id) == ["b"] && serves[0].isPaused)
    }
}

extension ScheduledServe {
    init(id: String, name: String, prompt: String?, action: String?, schedule: String?, scheduledTime: String?,
         scheduledDay: Int?, cronExpression: String?) {
        let obj: [String: JSONValue] = [
            "id": .string(id), "name": .string(name), "prompt": prompt.map(JSONValue.string) ?? .null,
            "action": action.map(JSONValue.string) ?? .null, "schedule": schedule.map(JSONValue.string) ?? .null,
            "scheduledTime": scheduledTime.map(JSONValue.string) ?? .null,
            "scheduledDay": scheduledDay.map { .number(Double($0)) } ?? .null,
            "cronExpression": cronExpression.map(JSONValue.string) ?? .null,
        ]
        self = try! JSONDecoder().decode(ScheduledServe.self, from: JSONEncoder().encode(obj))
    }
}
