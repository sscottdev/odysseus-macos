import Testing
@testable import OdysseusKit

/// Fixtures are the exact JSON the Python emitters produce (json.dumps default
/// separators), with the emitting line cited next to each.
@Suite struct ChatEventTests {
    private func event(_ data: String, event: String? = nil) -> ChatEvent {
        ChatEvent(SSEMessage(event: event, data: data))
    }

    @Test func delta() {
        // src/llm_core.py:3270
        #expect(event(#"{"delta": "Hello"}"#) == .delta("Hello"))
    }

    @Test func thinking() {
        // src/llm_core.py:3248
        #expect(event(#"{"delta": "let me think", "thinking": true}"#) == .thinking("let me think"))
    }

    @Test func done() {
        // routes/chat_routes.py:1784, src/agent_runs.py:170
        #expect(event("[DONE]") == .done)
    }

    @Test func toolStart() {
        // src/agent_loop.py:5779
        let e = event(#"{"type": "tool_start", "tool": "bash", "command": "ls -la", "full_command": "ls -la /tmp", "round": 2}"#)
        #expect(e == .toolStart(.init(tool: "bash", command: "ls -la", fullCommand: "ls -la /tmp", round: 2)))
    }

    @Test func toolStartImageWithoutRound() {
        // routes/chat_routes.py:1877
        let e = event(#"{"type": "tool_start", "tool": "generate_image", "command": "a cat"}"#)
        #expect(e == .toolStart(.init(tool: "generate_image", command: "a cat", fullCommand: nil, round: nil)))
    }

    @Test func toolProgress() {
        // src/agent_loop.py:5816 spreading src/agent_tools/subprocess_tools.py:166-170
        let e = event(#"{"type": "tool_progress", "tool": "bash", "round": 1, "elapsed_s": 12.5, "tail": "building...", "tmux_session": "ody-abc"}"#)
        #expect(e == .toolProgress(.init(tool: "bash", round: 1, elapsedSeconds: 12.5, tail: "building...")))
    }

    @Test func toolOutput() throws {
        // src/agent_loop.py:6005 (+ diff at :6047)
        let e = event(#"{"type": "tool_output", "tool": "write_file", "command": "notes.txt", "output": "wrote 3 lines", "exit_code": 0, "diff": "+a"}"#)
        guard case .toolOutput(let out) = e else { Issue.record("got \(e)"); return }
        #expect(out.tool == "write_file")
        #expect(out.command == "notes.txt")
        #expect(out.output == "wrote 3 lines")
        #expect(out.exitCode == 0)
        #expect(out.raw["diff"] == .string("+a"))
    }

    @Test func toolOutputAwaitingApprovalHasNullExitCode() {
        // src/agent_loop.py:6005 with result from :5765-5771 (exit_code None)
        guard case .toolOutput(let out) = event(#"{"type": "tool_output", "tool": "bash", "command": "rm x", "output": "Waiting for an exact user approval.", "exit_code": null}"#)
        else { Issue.record("not toolOutput"); return }
        #expect(out.exitCode == nil)
    }

    @Test func approvalRequired() throws {
        // src/agent_loop.py:6148 wrapping src/tool_approvals.py:166-214 (public_payload)
        let json = #"{"type": "ask_user", "data": {"kind": "tool_approval", "approval_id": "appr_123", "session_id": "s1", "question": "Allow this task to continue?", "description": "Untrusted context influenced this run.", "options": [{"label": "Allow for this task", "value": "approve_task", "description": "Execute the sealed action."}, {"label": "Allow for this chat session", "value": "approve", "description": "Stop asking."}, {"label": "Deny", "value": "deny", "description": "Do not execute the proposed action."}], "action": {"tool": "bash", "content": "rm x", "digest": "abcdef0123456789", "effects": ["shell"], "workspace": null, "document_id": null, "document_version": null}}}"#
        guard case .approvalRequired(let ask) = event(json) else { Issue.record("not approval"); return }
        #expect(ask.approvalID == "appr_123")
        #expect(ask.question == "Allow this task to continue?")
        #expect(ask.options.map(\.value) == ["approve_task", "approve", "deny"])
        #expect(ask.raw["action"]?["tool"] == .string("bash"))
        #expect(ToolApproval.Decision(rawValue: ask.options[0].value!) == .approveTask)
    }

    @Test func askUserQuestion() {
        // src/agent_loop.py:6148 wrapping src/agent_tools/interaction_tools.py:51
        let json = #"{"type": "ask_user", "data": {"question": "Which file?", "options": [{"label": "a.txt", "description": ""}, {"label": "b.txt", "description": "newer"}], "multi": false}}"#
        guard case .askUser(let ask) = event(json) else { Issue.record("not askUser"); return }
        #expect(ask.kind == nil)
        #expect(ask.question == "Which file?")
        #expect(ask.options.map(\.label) == ["a.txt", "b.txt"])
        #expect(ask.options[1].value == nil)
        #expect(ask.multi == false)
    }

    @Test func agentStep() {
        // src/agent_loop.py:5330
        #expect(event(#"{"type": "agent_step", "round": 3}"#) == .agentStep(round: 3))
    }

    @Test func usage() {
        // src/llm_core.py:2764 with src/llm_core.py:45-48 (_normalize_usage_counts)
        guard case .usage(let u) = event(#"{"type": "usage", "data": {"input_tokens": 120, "output_tokens": 45}}"#)
        else { Issue.record("not usage"); return }
        #expect(u.inputTokens == 120)
        #expect(u.outputTokens == 45)
    }

    @Test func metricsMapsToUsage() {
        // src/agent_loop.py:6424 with keys from src/agent_loop.py:3177-3181
        let json = #"{"type": "metrics", "data": {"response_time": 4.21, "time_to_first_token": 0.8, "input_tokens": 900, "output_tokens": 300, "tokens_per_second": 71.26, "model": "qwen3", "requested_model": "qwen3", "endpoint_id": "ep1"}}"#
        guard case .usage(let u) = event(json) else { Issue.record("not usage"); return }
        #expect(u.inputTokens == 900)
        #expect(u.outputTokens == 300)
        #expect(u.tokensPerSecond == 71.26)
        #expect(u.model == "qwen3")
        #expect(u.raw["response_time"] == .number(4.21))
    }

    @Test func messageSaved() {
        // routes/chat_routes.py:2196
        #expect(event(#"{"type": "message_saved", "id": "9b2f6c1e-1d2a-4c55-8a39-0f3e2b1c7d10"}"#)
            == .messageSaved(id: "9b2f6c1e-1d2a-4c55-8a39-0f3e2b1c7d10"))
    }

    @Test func errorEvent() {
        // src/llm_core.py:2786
        #expect(event(#"{"error": "Cannot reach api.example.com", "status": 503}"#, event: "error")
            == .error(message: "Cannot reach api.example.com", status: 503))
    }

    @Test func errorEventFromRunFailure() {
        // src/agent_runs.py:167-168
        #expect(event(#"{"error": "Agent run failed before completion.", "status": 500}"#, event: "error")
            == .error(message: "Agent run failed before completion.", status: 500))
    }

    @Test func errorWithTextAndNoEventLine() {
        // src/llm_core.py:422 payload without the `event: error` line (contract says data-only errors occur; all emitters found send the event line)
        #expect(event(#"{"status": 502, "text": "Bad gateway", "error": "Bad gateway", "fallback_eligible": false}"#)
            == .error(message: "Bad gateway", status: 502))
    }

    @Test func unknownTypesNeverFail() {
        // routes/chat_routes.py:1683
        #expect(event(#"{"type": "model_info", "model": "qwen3", "suffix": "Research"}"#)
            == .unknown(type: "model_info", raw: ["type": .string("model_info"), "model": .string("qwen3"), "suffix": .string("Research")]))
        // routes/chat_routes.py:178
        guard case .unknown(type: "tool_approval_resolved", _) = event(#"{"type": "tool_approval_resolved", "decision": "deny"}"#)
        else { Issue.record("expected unknown"); return }
        // Non-JSON data (routes/chat_routes.py:2104-2105 forwards undecodable chunks as-is).
        #expect(event("not json") == .unknown(type: "", raw: ["data": .string("not json")]))
    }
}
