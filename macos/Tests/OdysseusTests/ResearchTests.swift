import Foundation
import OdysseusKit
import Testing
@testable import Odysseus

@MainActor @Test func reportMarkdownSplitsBlocks() {
    let md = """
    # Title

    ---

    Intro with `code` and **bold**.

    - one
    - two
      1. nested

    > quoted

    | A | B |
    |---|---|
    | 1 | 2 |

    ```swift
    let x = 1
    ```
    """
    let blocks = ReportMarkdown.parse(md)
    let kinds = blocks.map(\.kind)
    #expect(kinds == [
        .heading(1), .rule, .paragraph, .item(depth: 1, ordinal: nil), .item(depth: 1, ordinal: nil),
        .item(depth: 2, ordinal: 1), .quote, .row(header: true), .row(header: false), .code("swift"),
    ])
    #expect(String(blocks[2].text.characters) == "Intro with code and bold.")
    #expect(String(blocks[8].text.characters) == "1  │  2")
    #expect(ReportMarkdown.parse("plain").map(\.kind) == [.paragraph])
}

@MainActor @Test func synapseGrowsPerRoundAndSource() {
    var g = SynapseGraph()
    g.apply(ResearchProgress(round: 2, totalSources: 9))
    #expect(g.subs.count == 2 && g.subs.map(\.label) == ["R1", "R2"])
    #expect(g.leaves.count == 6)  // at most 6 new leaves per update
    g.apply(ResearchProgress(round: 1, totalSources: 9))  // never goes backwards
    #expect(g.round == 2 && g.leaves.count == 6)
    g.setRound(30)
    #expect(g.subs.count == 10 && g.round == 30)
}

@MainActor @Test func researchLabels() {
    #expect(ResearchStore.elapsed(125) == "2:05")
    #expect(ResearchStore.phase(ResearchProgress(), maxRounds: 0) == "Starting...")
    #expect(ResearchStore.phase(ResearchProgress(phase: "searching", round: 2, queries: 4), maxRounds: 5) == "Round 2/5: Searching (4 queries)")
    #expect(ResearchStore.phase(ResearchProgress(phase: "reading", round: 1, totalSources: 3), maxRounds: 0) == "Round 1: Reading 3 sources")
}

@MainActor @Test func searchHighlightMarksEveryMatch() {
    let p = Palette.presets[0].palette
    let out = SearchView.highlight("Kyoto and kyoto", "kyoto", p)
    #expect(out.runs.filter { $0.backgroundColor != nil }.count == 2)
}
