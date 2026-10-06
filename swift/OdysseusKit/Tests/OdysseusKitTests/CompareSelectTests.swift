import Foundation
import Testing
@testable import OdysseusKit

// Request tests extend ClientTests so they share its serialized StubProtocol.
extension ClientTests {
    @Test func recordVoteSendsJSON() async throws {
        StubProtocol.reset(.init(body: Data(#"{"status":"ok","id":"c1"}"#.utf8)))
        let id = try await client.recordCompareVote(prompt: "Hi", models: ["qwen3", "llama"], winner: "tie", isBlind: true)
        let req = try #require(StubProtocol.last)
        #expect(id == "c1")
        #expect(req.request.httpMethod == "POST")
        #expect(req.request.url?.path == "/api/compare/record")
        #expect(req.request.value(forHTTPHeaderField: "Content-Type") == "application/json")
        let body = try #require(JSONSerialization.jsonObject(with: req.body) as? [String: Any])
        #expect(body["prompt"] as? String == "Hi")
        #expect(body["models"] as? [String] == ["qwen3", "llama"])
        #expect(body["winner"] as? String == "tie")
        #expect(body["is_blind"] as? Bool == true)
    }

    @Test func historyDecodesServerRows() async throws {
        StubProtocol.reset(.init(body: Data("""
        [{"id":"c2","prompt":"Why?","model_a":"qwen3","model_b":"llama","winner":"llama","is_blind":true,
          "voted_at":"2026-10-06T10:00:00","created_at":"2026-10-06T10:00:00"},
         {"id":"c3","prompt":"x","model_a":"m1","model_b":"m2","winner":null,"is_blind":false,"voted_at":null,"created_at":null}]
        """.utf8)))
        let rows = try await client.compareHistory()
        #expect(StubProtocol.last?.request.url?.path == "/api/compare/history")
        #expect(rows.count == 2)
        #expect(rows[0].modelA == "qwen3" && rows[0].winnerName == "llama" && rows[0].isBlind == true)
        #expect(rows[1].winnerName == nil)
    }

    @Test func deleteUsesDeleteMethod() async throws {
        StubProtocol.reset(.init(body: Data(#"{"status":"deleted"}"#.utf8)))
        try await client.deleteComparison(id: "c9")
        #expect(StubProtocol.last?.request.httpMethod == "DELETE")
        #expect(StubProtocol.last?.request.url?.path == "/api/compare/c9")
    }

}

struct CompareSelectTests {
    @Test func standingsAggregateLikeTheWeb() {
        let rows = [
            CompareRecord(id: "1", modelA: "a", modelB: "b", winner: "a"),
            CompareRecord(id: "2", modelA: "a", modelB: "b", winner: "tie"),
            CompareRecord(id: "3", modelA: "b", modelB: "c", winner: "b"),   // two-pane /vote letter
            CompareRecord(id: "4", modelA: "a", modelB: "b", winner: "d"),   // 3+ models: winner beyond a/b
            CompareRecord(id: "5", modelA: "a", modelB: "b", winner: nil),   // never voted
        ]
        let s = CompareStanding.from(rows)
        #expect(s.map(\.model) == ["c", "d", "a", "b"])
        let a = s.first { $0.model == "a" }!
        #expect((a.wins, a.losses, a.ties, a.games, a.winPercent) == (1, 1, 1, 3, 33))
        let c = s.first { $0.model == "c" }!
        #expect((c.wins, c.losses, c.games) == (1, 0, 1))   // "b" letter resolved to model_b = "c"
    }

    @Test func classifiesModelsLikeTheWeb() {
        #expect(CompareModelKind(modelID: "gpt-4o") == .chat)
        #expect(CompareModelKind(modelID: "dall-e-3") == .image)
        #expect(CompareModelKind(modelID: "dall-e-2") == .other)
        #expect(CompareModelKind(modelID: "text-embedding-3-small") == .other)
        #expect(CompareModelKind(modelID: "o3-deep-research") == .other)
        #expect(CompareModelKind(modelID: "Whisper-1") == .other)
    }
}
