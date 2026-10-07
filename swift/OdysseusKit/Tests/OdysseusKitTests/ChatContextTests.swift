import Foundation
import Synchronization
import Testing
@testable import OdysseusKit

/// Own stub so this suite runs in parallel with the others.
final class ChatContextStub: URLProtocol {
    static let state = Mutex<(reply: Data, sent: [(String, Data)])>((Data(), []))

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
        let reply = Self.state.withLock { s in s.sent.append((line, body)); return s.reply }
        let response = HTTPURLResponse(url: request.url!, statusCode: 200, httpVersion: "HTTP/1.1", headerFields: [:])!
        client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
        client?.urlProtocol(self, didLoad: reply)
        client?.urlProtocolDidFinishLoading(self)
    }
}

/// Form fields for cross-area context, research and RAG (static/js/chat.js:1830-1931),
/// and the document events of a chat stream.
@Suite(.serialized) struct ChatContextTests {
    private func fields(_ change: (inout ChatRequest) -> Void) -> [String: String] {
        var r = ChatRequest(sessionID: "s1", message: "hi")
        change(&r)
        return Dictionary(r.fields, uniquingKeysWith: { _, b in b })
    }

    @Test func openDocumentEscalatesToAgent() {
        let f = fields { $0.activeDocID = "d7" }
        #expect(f["active_doc_id"] == "d7")
        #expect(f["mode"] == "agent")
    }

    @Test func incognitoKeepsChatModeWithDocument() {
        let f = fields { $0.activeDocID = "d7"; $0.incognito = true }
        #expect(f["mode"] == "chat")
    }

    @Test func activeEmail() {
        let f = fields { $0.activeEmail = (uid: "42", folder: "", account: "acc1") }
        #expect(f["active_email_uid"] == "42")
        #expect(f["active_email_folder"] == "INBOX")
        #expect(f["active_email_account"] == "acc1")
        #expect(fields { $0.activeEmail = (uid: "42", folder: "Sent", account: nil) }["active_email_account"] == nil)
    }

    @Test func researchForcesChatModeAndNoPlan() {
        let f = fields { $0.research = true; $0.mode = .agent; $0.planMode = true }
        #expect(f["use_research"] == "true")
        #expect(f["mode"] == "chat")
        #expect(f["plan_mode"] == "false")
    }

    @Test func researchNotSentOnApproval() {
        let f = fields { $0.research = true; $0.approval = ToolApproval(id: "a", decision: .approve) }
        #expect(f["use_research"] == nil)
    }

    @Test func ragOffPostsFalseOnly() {
        #expect(fields { $0.rag = false }["use_rag"] == "false")
        #expect(fields { $0.rag = true }["use_rag"] == nil)
    }

    private func event(_ json: String) -> ChatEvent { ChatEvent(SSEMessage(data: json)) }

    @Test func docStreamEvents() {
        // src/agent_loop.py:2131-2146
        #expect(event(#"{"type": "doc_stream_open", "title": "Plan", "language": "markdown"}"#).docEvent
            == .open(title: "Plan", language: "markdown"))
        #expect(event(##"{"type": "doc_stream_delta", "content": "# Plan"}"##).docEvent == .delta(content: "# Plan"))
        // src/agent_loop.py:5922
        #expect(event(#"{"type": "doc_update", "doc_id": "d1", "title": "Plan", "language": "markdown", "content": "x", "version": 3}"#).docEvent
            == .update(.init(docID: "d1", title: "Plan", language: "markdown", content: "x", version: 3)))
        // src/agent_loop.py:5918
        #expect(event(#"{"type": "doc_suggestions", "doc_id": "d1", "suggestions": [{"id": "s1", "find": "a", "replace": "b", "reason": "typo"}]}"#).docEvent
            == .suggestions(docID: "d1", [.init(id: "s1", find: "a", replace: "b", reason: "typo")]))
        #expect(event(#"{"type": "model_info", "model": "m"}"#).docEvent == nil)
    }

    @Test func documentToolOutputIsAnUpdate() {
        // src/agent_loop.py:6006-6014
        let e = event(#"{"type": "tool_output", "tool": "create_document", "output": "ok", "exit_code": 0, "doc_id": "d2", "document_title": "T", "document_version": 1}"#)
        #expect(e.docEvent == .update(.init(docID: "d2", title: "T", language: nil, content: nil, version: 1)))
        #expect(event(#"{"type": "tool_output", "tool": "bash", "output": "ok"}"#).docEvent == nil)
    }

    // MARK: Persona templates and vision text

    let client: OdysseusClient = {
        let config = URLSessionConfiguration.ephemeral
        config.protocolClasses = [ChatContextStub.self]
        return OdysseusClient(baseURL: URL(string: "http://odysseus.test:7860")!, configuration: config)
    }()

    private func stub(_ json: String) { ChatContextStub.state.withLock { $0 = (Data(json.utf8), []) } }
    private var sent: [(String, [String: Any])] {
        ChatContextStub.state.withLock { $0.sent }.map { ($0.0, (try? JSONSerialization.jsonObject(with: $0.1) as? [String: Any]) ?? [:]) }
    }

    @Test func saveTemplateSendsSnakeCaseBody() async throws {
        // routes/preset_routes.py:18-23, 56-64
        stub(#"{"success": true, "template": {"id": "user-1"}}"#)
        try await client.savePresetTemplate(id: "", name: "Pirate", systemPrompt: "Arr", temperature: 0.7, maxTokens: 0)
        let (line, body) = try #require(sent.last)
        #expect(line == "POST /api/presets/templates")
        #expect(body["system_prompt"] as? String == "Arr")
        #expect(body["max_tokens"] as? Int == 0)
        #expect(body["id"] as? String == "")
    }

    @Test func templateFailureMessageSurfaces() async {
        stub(#"{"success": false, "message": "Failed to save template"}"#)
        await #expect(throws: ServerMessage.self) {
            try await client.deletePresetTemplate(id: "user-1")
        }
        #expect(sent.last?.0 == "DELETE /api/presets/templates/user-1")
    }

    @Test func expandReturnsPrompt() async throws {
        stub(#"{"success": true, "prompt": "You are a pirate."}"#)
        #expect(try await client.expandPreset(name: "Pirate", prompt: "", model: "m") == "You are a pirate.")
        stub(#"{"success": false, "message": "Nothing to expand"}"#)
        do { _ = try await client.expandPreset(name: "", prompt: "", model: "m"); Issue.record("no throw") }
        catch { #expect(error.localizedDescription == "Nothing to expand") }
    }

    @Test func visionTextRoundTrip() async throws {
        // routes/upload_routes.py:451-524
        stub(#"{"text": "A cat on a mat", "cached": true}"#)
        #expect(try await client.visionText(uploadID: "u1") == "A cat on a mat")
        stub(#"{"ok": true}"#)
        try await client.setVisionText(uploadID: "u1", text: "A dog")
        let (line, body) = try #require(sent.last)
        #expect(line == "PUT /api/upload/u1/vision")
        #expect(body["text"] as? String == "A dog")
    }
}
