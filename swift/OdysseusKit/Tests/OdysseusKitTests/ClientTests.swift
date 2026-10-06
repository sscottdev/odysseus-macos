import Foundation
import Synchronization
import Testing
@testable import OdysseusKit

/// Captures every request and answers with whatever `reply` is set to.
final class StubProtocol: URLProtocol {
    struct Reply: Sendable { var status = 200; var headers: [String: String] = [:]; var body = Data() }
    struct Captured: Sendable { var request: URLRequest; var body: Data }

    static let state = Mutex<(reply: Reply, captured: [Captured])>((Reply(), []))

    static func reset(_ reply: Reply) { state.withLock { $0 = (reply, []) } }
    static var last: Captured? { state.withLock { $0.captured.last } }

    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
    override func stopLoading() {}

    override func startLoading() {
        // URLSession moves httpBody into httpBodyStream before protocols see it.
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
        let captured = Captured(request: request, body: body)
        let reply = Self.state.withLock { s in s.captured.append(captured); return s.reply }
        let response = HTTPURLResponse(url: request.url!, statusCode: reply.status, httpVersion: "HTTP/1.1",
                                       headerFields: reply.headers)!
        client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
        client?.urlProtocol(self, didLoad: reply.body)
        client?.urlProtocolDidFinishLoading(self)
    }
}

@Suite(.serialized) struct ClientTests {
    let client: OdysseusClient = {
        let config = URLSessionConfiguration.ephemeral
        config.protocolClasses = [StubProtocol.self]
        return OdysseusClient(baseURL: URL(string: "http://odysseus.test:7860")!, configuration: config)
    }()

    private func form(_ captured: StubProtocol.Captured?) -> [String: String] {
        var out: [String: String] = [:]
        for pair in String(decoding: captured?.body ?? Data(), as: UTF8.self).split(separator: "&") {
            let kv = pair.split(separator: "=", maxSplits: 1).map { String($0).removingPercentEncoding! }
            out[kv[0]] = kv.count > 1 ? kv[1] : ""
        }
        return out
    }

    @Test func createSessionSendsForm() async throws {
        StubProtocol.reset(.init(body: Data(#"{"id":"s1","name":"Trip & plans","model":"qwen3","rag":false,"archived":false}"#.utf8)))
        let s = try await client.createSession(name: "Trip & plans", endpointID: "ep 1", model: "qwen3")
        let req = try #require(StubProtocol.last)
        #expect(req.request.httpMethod == "POST")
        #expect(req.request.url?.path == "/api/session")
        #expect(req.request.value(forHTTPHeaderField: "Content-Type") == "application/x-www-form-urlencoded")
        #expect(String(decoding: req.body, as: UTF8.self) == "name=Trip%20%26%20plans&endpoint_id=ep%201&model=qwen3")
        #expect(s.id == "s1" && s.model == "qwen3")
    }

    @Test func chatStreamSendsFormAndDecodesEvents() async throws {
        let sse = """
        data: {"type": "agent_step", "round": 1}

        : heartbeat 1

        data: {"delta": "Hi"}

        data: {"type": "message_saved", "id": "m1"}

        data: [DONE]


        """
        StubProtocol.reset(.init(headers: ["Content-Type": "text/event-stream", "X-Odysseus-Run-Id": "run-42"],
                                 body: Data(sse.utf8)))
        let (runID, events) = try await client.chatStream(
            sessionID: "s1", message: "héllo + bye", mode: .agent, webSearch: true, attachments: ["u1", "u2"])
        var got: [ChatEvent] = []
        for try await e in events { got.append(e) }

        #expect(runID == "run-42")
        #expect(got == [.agentStep(round: 1), .delta("Hi"), .messageSaved(id: "m1"), .done])
        let req = try #require(StubProtocol.last)
        #expect(req.request.url?.path == "/api/chat_stream")
        #expect(req.request.value(forHTTPHeaderField: "Accept") == "text/event-stream")
        #expect(form(req) == [
            "message": "héllo + bye", "session": "s1", "mode": "agent",
            "allow_web_search": "true", "attachments": #"["u1","u2"]"#,
        ])
    }

    @Test func chatModeWebUsesUseWebAndApprovalFields() async throws {
        StubProtocol.reset(.init(body: Data("data: [DONE]\n\n".utf8)))
        _ = try await client.chatStream(sessionID: "s1", message: "", webSearch: true,
                                        approval: ToolApproval(id: "appr_1", decision: .approveTask))
        #expect(form(StubProtocol.last) == [
            "message": "", "session": "s1", "mode": "chat", "use_web": "true",
            "tool_approval_id": "appr_1", "tool_approval_decision": "approve_task",
        ])
    }

    @Test func stopSendsRunIDHeader() async throws {
        StubProtocol.reset(.init(body: Data(#"{"stopped": true}"#.utf8)))
        #expect(try await client.stop(sessionID: "s1", runID: "run-42"))
        let req = try #require(StubProtocol.last)
        #expect(req.request.url?.path == "/api/chat/stop/s1")
        #expect(req.request.value(forHTTPHeaderField: "X-Odysseus-Run-Id") == "run-42")
    }

    @Test func historyQueryAndDecode() async throws {
        StubProtocol.reset(.init(body: Data(#"{"history": [{"role": "user", "content": "hi", "metadata": {"timestamp": "2026-01-01T00:00:00Z"}}], "model": "qwen3", "endpoint_url": "http://x/v1/chat/completions", "name": "S", "offset": 0, "limit": 50, "total": 1, "has_more_before": false, "has_more_after": false}"#.utf8)))
        let h = try await client.history(sessionID: "s1", limit: 50)
        #expect(StubProtocol.last?.request.url?.absoluteString == "http://odysseus.test:7860/api/history/s1?limit=50")
        #expect(h.history.first?.text == "hi")
        #expect(h.endpointUrl == "http://x/v1/chat/completions")
        #expect(h.hasMoreBefore == false)
    }

    @Test func loginJSONAndTotp() async throws {
        StubProtocol.reset(.init(body: Data(#"{"ok": false, "requires_totp": true, "username": "sean"}"#.utf8)))
        #expect(try await client.login(username: "sean", password: "pw") == .totpRequired)
        let body = try JSONSerialization.jsonObject(with: StubProtocol.last!.body) as? [String: Any]
        #expect(body?["username"] as? String == "sean")
        #expect(body?["remember"] as? Bool == true)
        #expect(body?["totp_code"] == nil)

        StubProtocol.reset(.init(body: Data(#"{"ok": true, "username": "sean"}"#.utf8)))
        #expect(try await client.login(username: "Sean", password: "pw", totp: "123456") == .loggedIn(username: "sean"))
        let body2 = try JSONSerialization.jsonObject(with: StubProtocol.last!.body) as? [String: Any]
        #expect(body2?["totp_code"] as? String == "123456")
    }

    @Test func errorsAreTyped() async throws {
        StubProtocol.reset(.init(status: 401, body: Data(#"{"error": "Not authenticated"}"#.utf8)))
        await #expect(throws: OdysseusError.unauthorized) { try await client.sessions() }

        StubProtocol.reset(.init(status: 404, body: Data(#"{"detail":"No active run for this session"}"#.utf8)))
        await #expect(throws: OdysseusError.http(status: 404, body: #"{"detail":"No active run for this session"}"#)) {
            try await client.resume(sessionID: "s1")
        }
        #expect(try await client.isStreaming(sessionID: "s1") == false)

        StubProtocol.reset(.init(body: Data("[1]".utf8)))
        await #expect { try await client.authStatus() } throws: { ($0 as? OdysseusError).map { if case .decoding = $0 { true } else { false } } ?? false }
    }

    @Test func readyDecodes503() async throws {
        StubProtocol.reset(.init(status: 503, body: Data(#"{"ready": false, "version": "1.0", "checks": {"database": {"ok": false, "error": "x"}}, "timestamp": "t"}"#.utf8)))
        let r = try await client.ready()
        #expect(r.ready == false)
        #expect(r.checks["database"]?["ok"] == .bool(false))
    }

    @Test func modelsUnwrapsItems() async throws {
        StubProtocol.reset(.init(body: Data(#"{"hosts": [], "items": [{"host": "custom", "port": 0, "url": "http://x/v1/chat/completions", "models": ["qwen3"], "models_display": ["Qwen3"], "models_extra": [], "models_extra_display": [], "endpoint_id": "ep1", "endpoint_name": "Local", "category": "local", "endpoint_kind": "openai", "model_type": "llm"}]}"#.utf8)))
        let m = try await client.models()
        #expect(m.map(\.id) == ["ep1"])
        #expect(m.first?.modelsDisplay == ["Qwen3"])
    }

    @Test func eventsStreamIsGeneric() async throws {
        // src/event_bus.py:160-162 framing; payload from src/agent_runs.py:202 (uncommitted, in progress).
        StubProtocol.reset(.init(body: Data(": ping\n\ndata: {\"type\": \"chat_run_started\", \"session_id\": \"s1\", \"run_id\": \"r1\"}\n\n".utf8)))
        var got: [ServerEvent] = []
        for try await e in try await client.events() { got.append(e) }
        #expect(StubProtocol.last?.request.url?.path == "/api/events")
        #expect(got.map(\.type) == ["chat_run_started"])
        #expect(got.first?.payload["run_id"] == .string("r1"))
    }
}
