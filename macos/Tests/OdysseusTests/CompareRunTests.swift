import Foundation
import OdysseusKit
import Testing
@testable import Odysseus

@Test func compareSlotLabels() {
    #expect((0..<3).map { CompareRun.slotLabel($0, parallel: true) } == ["A", "B", "C"])
    #expect((0..<3).map { CompareRun.slotLabel($0, parallel: false) } == ["1", "2", "3"])
}

@Test func compareFormatsDurationsLikeTheWeb() {
    #expect(CompareRun.formatMs(120.4) == "120ms")
    #expect(CompareRun.formatMs(1234) == "1.23s")
    #expect(CompareRun.formatMs(14_250) == "14.2s")
}

@Test func compareMetricsLabel() {
    #expect(CompareRun.metricsLabel(["output_tokens": .number(812), "tokens_per_second": .number(41.5)]) == "812 tokens | 41.5 tok/s")
    // tok/s derived from tokens and time; >=100 rounds; trailing zeros trimmed.
    #expect(CompareRun.metricsLabel(["output_tokens": .number(300), "response_time": .number(2)]) == "300 tokens | 150 tok/s")
    #expect(CompareRun.metricsLabel(["output_tokens": .number(30), "response_time": .number(1)]) == "30 tokens | 30 tok/s")
    #expect(CompareRun.metricsLabel(["response_time": .number(1.5)]) == "1.5s")
    #expect(CompareRun.metricsLabel(["output_tokens": .number(5), "tps": .number(5), "context_percent": .number(12)])
            == "5 tokens | 5 tok/s | 12% ctx")
    #expect(CompareRun.metricsLabel([:]) == nil)
}

@Test func compareFastestPicksLowestFinishedPane() {
    #expect(CompareRun.fastest([3.2, nil, 1.1, 2.0]) == 2)
    #expect(CompareRun.fastest([nil, nil]) == nil)
}

@Test func compareSkipsProbingImageModels() {
    #expect(CompareRun.isImageModel("openai/DALL-E-3"))
    #expect(CompareRun.isImageModel("black-forest-labs/FLUX.1"))
    #expect(!CompareRun.isImageModel("apple-foundationmodel"))
}

@Test func compareMarkdownExport() {
    let md = CompareRun.markdown(prompt: "2+2?", mode: .chat, blind: true, entries: [
        .init(name: "qwen3", metrics: "4 tokens | 9 tok/s", text: "4\n"),
        .init(name: "llama", metrics: nil, text: ""),
    ], date: Date(timeIntervalSince1970: 0))
    #expect(md.hasPrefix("# Compare\n\n**When:** 1970-01-01 00:00:00\n**Type:** chat (blind)\n"))
    #expect(md.contains("```\n2+2?\n```"))
    #expect(md.contains("## qwen3\n\n_4 tokens | 9 tok/s_\n\n4\n\n---"))
    #expect(md.contains("## llama\n\n_(no response)_"))
}

@MainActor @Test func compareSyncFollowsSelectionAndCapsAtEight() {
    let run = CompareRun(client: OdysseusClient(baseURL: URL(string: "http://127.0.0.1:1")!))
    let slots = (0..<10).map { CompareSlot(endpointID: "ep", model: "m\($0)") }
    run.sync(slots)
    #expect(run.panes.count == CompareRun.maxPanes)
    run.sync(Array(slots.dropFirst()))
    #expect(run.panes.map(\.slot.model).first == "m1")
    #expect(run.title(0) == "Model A")
    run.reveal()
    #expect(run.title(0) == "m1")
}

@Test func compareDisambiguatesDuplicateModelNames() {
    let a = CompareSlot(endpointID: "e1", model: "org/qwen3")
    let b = CompareSlot(endpointID: "e2", model: "qwen3")
    let eps = try! JSONDecoder.snake.decode([ModelEndpoint].self, from: Data(#"""
    [{"endpoint_id":"e1","endpoint_name":"Box","url":"u","models":[]},{"endpoint_id":"e2","endpoint_name":"Cloud","url":"u","models":[]}]
    """#.utf8))
    #expect(CompareRun.displayNames([a, b], endpoints: eps) == ["qwen3 (Box)", "qwen3 (Cloud)"])
    #expect(CompareRun.displayNames([a], endpoints: eps) == ["qwen3"])
}

private extension JSONDecoder {
    static var snake: JSONDecoder { let d = JSONDecoder(); d.keyDecodingStrategy = .convertFromSnakeCase; return d }
}
