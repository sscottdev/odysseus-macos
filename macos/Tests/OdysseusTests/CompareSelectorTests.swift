import Foundation
import OdysseusKit
import Testing
@testable import Odysseus

private func endpoints() throws -> [ModelEndpoint] {
    let json = """
    {"items":[
      {"endpoint_id":"e1","endpoint_name":"Local","url":"http://a/v1","models":["org/qwen3","whisper-1"],"models_display":["Qwen 3","whisper-1"]},
      {"endpoint_id":"e2","endpoint_name":"Cloud","url":"http://b/v1","models":["org/qwen3"],"models_extra":["gpt-4o"]}
    ]}
    """
    struct Wrap: Decodable { var items: [ModelEndpoint] }
    let d = JSONDecoder(); d.keyDecodingStrategy = .convertFromSnakeCase
    return try d.decode(Wrap.self, from: Data(json.utf8)).items
}

@Test func candidatesKeepChatModelsInEndpointOrder() throws {
    let list = CompareCandidate.list(try endpoints())
    #expect(list.map(\.model) == ["org/qwen3", "org/qwen3", "gpt-4o"])
    #expect(list.map(\.name) == ["Qwen 3", "qwen3", "gpt-4o"])
    #expect(list[0].label == "Qwen 3 (Local)")
}

@Test func restoreMatchesSavedSlotsAndPadsToTwo() throws {
    let list = CompareCandidate.list(try endpoints())
    let slots = CompareCandidate.restore([["e2", "gpt-4o"], ["gone", "org/qwen3"], ["x", "missing"]], from: list)
    #expect(slots.map(\.endpointID) == ["e2", "e1"])
    #expect(slots.map(\.model) == ["gpt-4o", "org/qwen3"])
    #expect(CompareCandidate.restore([], from: list).count == 2)
    #expect(CompareCandidate.restore([["e1", "org/qwen3"]], from: []).isEmpty)
}

@Test func displayNamesAddEndpointOnlyForDuplicates() throws {
    let list = CompareCandidate.list(try endpoints())
    let slots = [CompareSlot(endpointID: "e2", model: "org/qwen3"), CompareSlot(endpointID: "e1", model: "org/qwen3"),
                 CompareSlot(endpointID: "e2", model: "gpt-4o")]
    #expect(CompareSlot.displayNames(slots, candidates: list) == ["qwen3", "Qwen 3", "gpt-4o"])
    let dup = [CompareSlot(endpointID: "e2", model: "org/qwen3"), CompareSlot(endpointID: "e2", model: "org/qwen3")]
    #expect(CompareSlot.displayNames(dup, candidates: list) == ["qwen3 (Cloud)", "qwen3 (Cloud)"])
    #expect(CompareSlot.letter(0) == "A" && CompareSlot.letter(7) == "H")
}

@Test func voteModeFallsBackToLegacyGuess() {
    let search = CompareRecord(id: "s", modelA: "Brave Search", modelB: "Tavily", winner: "tie")
    let chat = CompareRecord(id: "c", modelA: "qwen3", modelB: "llama", winner: "tie")
    #expect(CompareVoteMode.of(search, modes: [:]) == .search)
    #expect(CompareVoteMode.of(chat, modes: [:]) == .chat)
    #expect(CompareVoteMode.of(chat, modes: ["c": "agent"]) == .agent)
}
