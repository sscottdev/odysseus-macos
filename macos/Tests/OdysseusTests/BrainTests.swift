import Foundation
import OdysseusKit
import Testing
@testable import Odysseus

@Test func memoryFilterSearchesSortsAndFloatsPinned() {
    let list = [
        Memory(id: "1", text: "Banana bread", category: "fact", timestamp: 100, uses: 1),
        Memory(id: "2", text: "apple pie", category: "preference", timestamp: 300, uses: 5),
        Memory(id: "3", text: "Cherry", timestamp: 200, pinned: true),
    ]
    #expect(Brain.filter(list, search: "", category: "all", sort: .newest).map(\.id) == ["3", "2", "1"])
    #expect(Brain.filter(list, search: "", category: "all", sort: .oldest).map(\.id) == ["3", "1", "2"])
    #expect(Brain.filter(list, search: "", category: "all", sort: .alpha).map(\.id) == ["3", "2", "1"])
    #expect(Brain.filter(list, search: "", category: "all", sort: .uses).map(\.id) == ["3", "2", "1"])
    #expect(Brain.filter(list, search: "PIE", category: "all", sort: .newest).map(\.id) == ["2"])
    // A memory without a category counts as "fact".
    #expect(Brain.filter(list, search: "", category: "fact", sort: .newest).map(\.id) == ["3", "1"])
    #expect(Brain.categories(in: list) == ["all", "fact", "preference"])
    #expect(Brain.categories(in: []) == [])
}

@Test func relativeTimeMatchesWeb() {
    #expect(Brain.relativeTime(1000, now: 1030) == "just now")
    #expect(Brain.relativeTime(0, now: 7200) == "2h ago")
    #expect(Brain.relativeTime(0, now: 86400 * 3) == "3d ago")
    #expect(Brain.relativeTime(0, now: 86400 * 400) == "1y ago")
}

@Test func skillFilterAndSort() {
    let list = [
        Skill(name: "zeta", status: "published", confidence: 0.95, uses: 1),
        Skill(name: "alpha", description: "Build wheels", tags: ["python"], status: "draft", confidence: 0.6, uses: 9),
        Skill(name: "mid", confidence: 0.8),
    ]
    #expect(Brain.filter(list, search: "", sort: .confidence, filter: .all).map(\.name) == ["zeta", "mid", "alpha"])
    #expect(Brain.filter(list, search: "", sort: .uses, filter: .all).map(\.name) == ["alpha", "zeta", "mid"])
    #expect(Brain.filter(list, search: "", sort: .alpha, filter: .drafts).map(\.name) == ["alpha", "mid"])
    #expect(Brain.filter(list, search: "", sort: .alpha, filter: .published).map(\.name) == ["zeta"])
    #expect(Brain.filter(list, search: "", sort: .alpha, filter: .maxConfidence(80)).map(\.name) == ["alpha", "mid"])
    #expect(Brain.filter(list, search: "PYTHON", sort: .alpha, filter: .all).map(\.name) == ["alpha"])
}

@Test func duplicatesGroupAndPickKeeper() {
    let list = [
        Skill(name: "deploy-app", description: "Deploy the web app", status: "draft", confidence: 0.9),
        Skill(name: "deploy-app-2", description: "Deploy the web app", status: "published", confidence: 0.5),
        Skill(name: "grill-fish", description: "Cook salmon on a grill"),
    ]
    let dups = Brain.duplicates(list)
    #expect(dups["grill-fish"] == nil)
    #expect(dups["deploy-app-2"]?.keep == true && dups["deploy-app"]?.keep == false)
    #expect(dups["deploy-app"]?.keepName == "deploy-app-2" && dups["deploy-app"]?.group == 1)

    // Non-passing: the duplicate loser, anything unaudited, but never the recommended keeper when it passes.
    var keeper = list[1]
    keeper.auditVerdict = "pass"
    keeper.confidence = 0.9
    let all = [list[0], keeper, list[2]]
    let bad = Brain.nonPassing(all, selected: Set(all.map(\.name)), threshold: 0.85, duplicates: Brain.duplicates(all))
    #expect(bad.map(\.name) == ["deploy-app", "grill-fish"])
}

@Test func necessityKinds() {
    var s = Skill(name: "x")
    #expect(Brain.necessity(s, duplicate: nil) == nil)
    s.necessity = .init(necessary: false, reason: "Too generic for a capable assistant", redundantWith: nil)
    #expect(Brain.necessity(s, duplicate: nil) == .trivial)
    s.necessity = .init(necessary: false, reason: "Unrelated", redundantWith: ["y"])
    #expect(Brain.necessity(s, duplicate: nil) == .duplicate)
    s.necessity = .init(necessary: false, reason: "Unrelated", redundantWith: [])
    #expect(Brain.necessity(s, duplicate: nil) == .irrelevant)
}

@Test func addSkillParsesStepsAndTags() {
    #expect(Brain.procedure(from: "1. clone\n- build\n\n  3) test  \n* ship") == ["clone", "build", "test", "ship"])
    #expect(Brain.tags(from: " python, build ,, vllm") == ["python", "build", "vllm"])
}
