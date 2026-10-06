import Testing
@testable import OdysseusKit

/// Form fields for cross-area context, research and RAG (static/js/chat.js:1830-1931),
/// and the document events of a chat stream.
@Suite struct ChatContextTests {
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
}
