import Foundation
import Testing
@testable import OdysseusKit

private func fields(_ captured: StubProtocol.Captured?) -> [String: String] {
    var out: [String: String] = [:]
    for pair in String(decoding: captured?.body ?? Data(), as: UTF8.self).split(separator: "&") {
        let kv = pair.split(separator: "=", maxSplits: 1).map { String($0).removingPercentEncoding! }
        out[kv[0]] = kv.count > 1 ? kv[1] : ""
    }
    return out
}

private func json(_ captured: StubProtocol.Captured?) -> [String: Any] {
    (try? JSONSerialization.jsonObject(with: captured?.body ?? Data())) as? [String: Any] ?? [:]
}

// An extension of ClientTests so it shares that suite's serialisation of StubProtocol.
extension ClientTests {
    @Test func compareSessionIsTaggedAndSkipsValidation() async throws {
        StubProtocol.reset(.init(body: Data(#"{"id":"c1","name":"[CMP] Model A"}"#.utf8)))
        let s = try await client.createCompareSession(name: "Model A", endpointID: "ep1", model: "apple-foundationmodel")
        #expect(s.id == "c1")
        #expect(StubProtocol.last?.request.url?.path == "/api/session")
        #expect(fields(StubProtocol.last) == [
            "name": "[CMP] Model A", "model": "apple-foundationmodel", "endpoint_id": "ep1", "skip_validation": "true",
        ])
    }

    @Test func compareFieldsPerMode() {
        let common = ["message": "hi", "session": "s1", "no_documents": "true", "no_memory": "true", "compare_mode": "true"]
        func dict(_ mode: CompareMode, _ approval: ToolApproval? = nil) -> [String: String] {
            Dictionary(OdysseusClient.compareFields(sessionID: "s1", message: "hi", mode: mode, approval: approval),
                       uniquingKeysWith: { $1 })
        }
        #expect(dict(.chat) == common.merging(["mode": "chat", "use_rag": "false"]) { $1 })
        #expect(dict(.agent) == common.merging(["mode": "agent", "allow_web_search": "true", "allow_bash": "true"]) { $1 })
        #expect(dict(.research) == common.merging(["use_research": "true"]) { $1 })
        let approved = dict(.agent, ToolApproval(id: "a1", decision: .deny))
        #expect(approved["tool_approval_id"] == "a1" && approved["tool_approval_decision"] == "deny")
    }

    @Test func compareStreamDecodesDeltasAndMetrics() async throws {
        let sse = """
        data: {"delta": "Hel"}

        data: {"delta": "lo"}

        data: {"type": "metrics", "data": {"output_tokens": 2, "tokens_per_second": 40.5, "response_time": 0.4}}

        data: [DONE]


        """
        StubProtocol.reset(.init(headers: ["Content-Type": "text/event-stream"], body: Data(sse.utf8)))
        var got: [ChatEvent] = []
        for try await e in try await client.compareStream(sessionID: "s1", message: "hi", mode: .chat) { got.append(e) }
        #expect(got.prefix(2) == [.delta("Hel"), .delta("lo")])
        guard case let .usage(u) = got[2] else { Issue.record("expected metrics"); return }
        #expect(u.outputTokens == 2 && u.tokensPerSecond == 40.5)
        #expect(fields(StubProtocol.last)["compare_mode"] == "true")
    }

    @Test func probeSelectedSendsJSONAndDecodes() async throws {
        StubProtocol.reset(.init(body: Data(#"{"results":[{"model":"m","status":"fail","latency_ms":12,"error":"HTTP 500"}]}"#.utf8)))
        let r = try #require(try await client.probeSelected(endpointID: "ep1", model: "m"))
        #expect(!r.ok && r.error == "HTTP 500" && r.latencyMs == 12)
        #expect(StubProtocol.last?.request.url?.path == "/api/probe-selected")
        let target = (json(StubProtocol.last)["models"] as? [[String: String]])?.first
        #expect(target == ["endpoint_id": "ep1", "model": "m", "endpoint": ""])
    }

    @Test func recordVoteBody() async throws {
        StubProtocol.reset(.init(body: Data(#"{"status":"ok","id":"v1"}"#.utf8)))
        try await client.recordCompareVote(prompt: "p", models: ["a", "b"], winner: "tie", isBlind: true)
        #expect(StubProtocol.last?.request.url?.path == "/api/compare/record")
        let body = json(StubProtocol.last)
        #expect(body["winner"] as? String == "tie" && body["is_blind"] as? Bool == true)
        #expect(body["models"] as? [String] == ["a", "b"])
    }
}
