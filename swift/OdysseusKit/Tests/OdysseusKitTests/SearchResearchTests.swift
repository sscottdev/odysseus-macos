import Foundation
import Testing
@testable import OdysseusKit

// An extension of ClientTests so it shares that suite's serialization (StubProtocol is global).
extension ClientTests {
    @Test func searchQueryAndDecode() async throws {
        // Shape from src/session_search.py:34 SessionSearchResult.to_dict.
        StubProtocol.reset(.init(body: Data(#"[{"message_id": "m1", "session_id": "s1", "session_name": "Trip", "role": "assistant", "content_snippet": "...the Kyoto plan...", "timestamp": "2026-10-06T12:30:05.123456", "context_before": [{"message_id": "m0", "role": "user", "content": "plan?", "timestamp": null}], "context_after": []}]"#.utf8)))
        let hits = try await client.searchMessages("kyoto & co")
        let url = try #require(StubProtocol.last?.request.url)
        #expect(url.path == "/api/search")
        let items = URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems ?? []
        #expect(items.contains(URLQueryItem(name: "q", value: "kyoto & co")))
        #expect(items.contains(URLQueryItem(name: "limit", value: "20")))
        #expect(hits.first?.sessionName == "Trip" && hits.first?.contextBefore?.first?.content == "plan?")
        #expect(hits.first?.date == Date(timeIntervalSince1970: 1_791_289_805))
    }

    @Test func hitDateHandlesZones() {
        func hit(_ ts: String?) -> MessageSearchHit {
            MessageSearchHit(messageId: "m", sessionId: "s", sessionName: "", role: "user", contentSnippet: "", timestamp: ts)
        }
        #expect(hit("2026-10-06T12:30:05+02:00").date == Date(timeIntervalSince1970: 1_791_282_605))
        #expect(hit("2026-10-06T12:30:05").date == Date(timeIntervalSince1970: 1_791_289_805))
        #expect(hit(nil).date == nil)
        #expect(hit("garbage").date == nil)
    }

    @Test func startSendsSnakeCaseJSONWithoutNils() async throws {
        StubProtocol.reset(.init(body: Data(#"{"session_id": "rp-abc", "status": "running", "query": "q"}"#.utf8)))
        let id = try await client.startResearch(query: "Rust vs Go", options: .init(maxRounds: 3, endpointId: "ep1", category: "comparison"))
        #expect(id == "rp-abc")
        let req = try #require(StubProtocol.last)
        #expect(req.request.url?.path == "/api/research/start")
        let body = try JSONSerialization.jsonObject(with: req.body) as? [String: Any]
        #expect(body?["query"] as? String == "Rust vs Go")
        #expect(body?["max_rounds"] as? Int == 3)
        #expect(body?["endpoint_id"] as? String == "ep1")
        #expect(body?["category"] as? String == "comparison")
        #expect(body?.keys.sorted() == ["category", "endpoint_id", "max_rounds", "query"])
    }

    @Test func streamDecodesProgressAndFinal() async throws {
        // routes/research/research_routes.py:579 framing.
        let sse = """
        data: {"phase": "searching", "round": 1, "queries": 4, "total_sources": 0, "status": "running"}

        data: {"phase": "reading", "round": 1, "url": "https://x", "title": "X", "total_sources": 3, "status": "running"}

        data: {"status": "error", "final": true, "error": "boom"}


        """
        StubProtocol.reset(.init(headers: ["Content-Type": "text/event-stream"], body: Data(sse.utf8)))
        var got: [ResearchProgress] = []
        for try await p in try await client.researchStream("rp-abc") { got.append(p) }
        #expect(StubProtocol.last?.request.url?.path == "/api/research/stream/rp-abc")
        #expect(got == [
            .init(phase: "searching", round: 1, queries: 4, totalSources: 0, status: "running"),
            .init(phase: "reading", round: 1, totalSources: 3, title: "X", status: "running"),
            .init(status: "error", final: true, error: "boom"),
        ])
    }

    @Test func libraryAndActiveDecode() async throws {
        StubProtocol.reset(.init(body: Data(#"{"research": [{"id": "rp-1", "query": "q", "category": "", "source_count": 7, "status": "done", "duration": "84s", "rounds": 2, "started_at": 1, "completed_at": 2, "archived": false, "thumbnail": ""}], "total": 1}"#.utf8)))
        let lib = try await client.researchLibrary(limit: 20)
        #expect(lib.total == 1 && lib.research.first?.sourceCount == 7 && lib.research.first?.duration == .string("84s"))
        let items = URLComponents(url: StubProtocol.last!.request.url!, resolvingAgainstBaseURL: false)?.queryItems ?? []
        #expect(Set(items) == [.init(name: "sort", value: "recent"), .init(name: "limit", value: "20"), .init(name: "archived", value: "false")])

        StubProtocol.reset(.init(body: Data(#"{"active": [{"session_id": "rp-2", "query": "q2", "status": "running", "progress": {"phase": "planning"}, "started_at": 1700000000.5}]}"#.utf8)))
        let active = try await client.activeResearch()
        #expect(active.first?.sessionId == "rp-2" && active.first?.progress?.phase == "planning")
    }

    @Test func reportToleratesOddSources() async throws {
        StubProtocol.reset(.init(body: Data(##"{"query": "q", "category": "howto", "result": "# Title\n\nBody", "sources": [{"title": "A", "url": "https://a", "og_image": "https://a/i.png"}, "https://bare-string"], "raw_findings": [{"title": "F", "url": "https://f", "summary": "s"}], "stats": {"Duration": "84s", "Rounds": 2}, "owner": ""}"##.utf8)))
        let r = try await client.researchDetail("rp-1")
        #expect(StubProtocol.last?.request.url?.path == "/api/research/detail/rp-1")
        #expect(r.sources == [ResearchSource(title: "A", url: "https://a", ogImage: "https://a/i.png")])
        #expect(r.rawFindings?.first?.summary == "s")
        #expect(r.stats?["Rounds"] == .number(2))
    }

    @Test func cancelSpinoffDelete() async throws {
        StubProtocol.reset(.init(body: Data(#"{"cancelled": true}"#.utf8)))
        #expect(try await client.cancelResearch("rp-1"))
        #expect(StubProtocol.last?.request.httpMethod == "POST")
        #expect(StubProtocol.last?.request.url?.path == "/api/research/cancel/rp-1")

        StubProtocol.reset(.init(body: Data(#"{"session_id": "s9", "name": "Follow-up: q", "source_count": 3}"#.utf8)))
        #expect(try await client.researchSpinoff("rp-1") == "s9")
        #expect(StubProtocol.last?.request.url?.path == "/api/research/spinoff/rp-1")

        StubProtocol.reset(.init(body: Data(#"{"deleted": true}"#.utf8)))
        try await client.deleteResearch("rp-1")
        #expect(StubProtocol.last?.request.httpMethod == "DELETE")
    }
}
