import Foundation
import OdysseusKit
import SwiftUI
import Testing
@testable import Odysseus

private let client = OdysseusClient(baseURL: URL(string: "http://odysseus.test")!)
private func event(_ json: String) -> ChatEvent { ChatEvent(SSEMessage(data: json)) }

@MainActor @Test func paneRoutesDocEventsToLiveEditors() {
    let pane = DocPaneModel(client: client)
    let e = DocEditorModel(client: client, id: "d1")
    e.text = "a\nb\nc\nd"
    e.lastSynced = e.text
    pane.register(e)

    #expect(!pane.handle(event(#"{"delta":"hi"}"#)))
    #expect(pane.handle(event(#"{"type":"doc_stream_open","title":"Plan","language":"markdown"}"#)))
    #expect(pane.isOpen && pane.stream?.title == "Plan")
    pane.handle(event(##"{"type":"doc_stream_delta","content":"# Pl"}"##))
    #expect(pane.stream?.content == "# Pl")

    // A rewrite of 3+ lines on an open doc opens the review instead of replacing.
    pane.stream = nil
    pane.handle(event(#"{"type":"doc_update","doc_id":"d1","title":"Plan","content":"A\nB\nC\nd","version":4}"#))
    #expect(pane.activeID == "d1" && pane.tabs.map(\.id) == ["d1"] && pane.tabs[0].title == "Plan")
    #expect(e.review?.count == 1 && e.text == "a\nb\nc\nd" && e.lastSynced == "A\nB\nC\nd" && e.version == 4)
    e.resolve(0, accept: true)
    #expect(e.review == nil && e.text == "A\nB\nC\nd")

    // Small edits apply straight away.
    pane.handle(event(#"{"type":"doc_update","doc_id":"d1","content":"A\nB\nC\nD"}"#))
    #expect(e.review == nil && e.text == "A\nB\nC\nD" && !e.dirty)
}

@MainActor @Test func suggestionsQueueAcceptAndPersist() {
    UserDefaults.standard.removeObject(forKey: DocEditorModel.suggestionsKey("d2"))
    let e = DocEditorModel(client: client, id: "d2")
    e.text = "teh cat sat on teh mat"
    e.addSuggestions([DocSuggestion(id: "sugg-1", find: "teh cat", replace: "the cat"),
                      DocSuggestion(id: "sugg-2", find: "teh mat", replace: "the mat")])
    e.addSuggestions([DocSuggestion(id: "sugg-1", find: "teh cat", replace: "the cat")])  // re-sent batch
    #expect(e.suggestions.count == 2 && e.suggestionTotal == 2 && e.suggestionNumber == 1)
    #expect(e.suggestionRange == NSRange(location: 0, length: 7))
    e.acceptSuggestion()
    #expect(e.text == "the cat sat on teh mat" && e.suggestionNumber == 2)
    #expect(UserDefaults.standard.data(forKey: DocEditorModel.suggestionsKey("d2")) != nil)
    e.skipSuggestion()
    #expect(e.suggestions.isEmpty && e.suggestionTotal == 0)
    #expect(UserDefaults.standard.data(forKey: DocEditorModel.suggestionsKey("d2")) == nil)

    // Queued for a doc that isn't open yet, then merged without duplicates.
    DocEditorModel.storeSuggestions([DocSuggestion(id: "x", find: "a", replace: "b")], for: "d2")
    DocEditorModel.storeSuggestions([DocSuggestion(id: "x", find: "a", replace: "b")], for: "d2")
    let stored = try? JSONDecoder().decode([DocSuggestion].self, from: UserDefaults.standard.data(forKey: DocEditorModel.suggestionsKey("d2")) ?? Data())
    #expect(stored?.count == 1)
    UserDefaults.standard.removeObject(forKey: DocEditorModel.suggestionsKey("d2"))
}

@MainActor @Test func reviewRejectKeepsOriginal() {
    let e = DocEditorModel(client: client, id: "d3")
    e.enterReview(old: "1\n2\n3\n4\n5", new: "1\nX\n3\n4\nY")
    #expect(e.review?.count == 2)
    e.resolve(1, accept: true)
    #expect(e.text == "1\n2\n3\n4\nY" && e.review?.resolved == 1)
    e.resolveAll(accept: false)
    #expect(e.review == nil && e.text == "1\n2\n3\n4\nY")
    e.enterReview(old: "a", new: "b")
    e.exitReview(discard: true)
    #expect(e.text == "a")
}

@Test func markdownImageLinesSitOnTheirOwnLines() {
    let files = [(id: "u1", name: "Cat [1].png"), (id: "u 2", name: ".png")]
    #expect(DocEditorModel.imageMarkdown(files, text: "ab", at: NSRange(location: 1, length: 0))
            == "\n![Cat 1](/api/upload/u1)\n\n![image](/api/upload/u%202)\n")
    #expect(DocEditorModel.imageMarkdown([files[0]], text: "a\n", at: NSRange(location: 2, length: 0)) == "![Cat 1](/api/upload/u1)")
}

@Test func markdownHighlighterFindsHeadingsCodeAndMarkers() {
    let c = CodePalette(Palette.presets[0].palette, light: false)
    let text = "# Title\n- item with `code`\n<!-- pdf_source upload_id=\"x\" -->"
    let spans = DocHighlighter.spans(text, language: "markdown", palette: c)
    let ns = text as NSString
    let words = Set(spans.map { ns.substring(with: $0.0) })
    #expect(words.contains("# Title") && words.contains("`code`") && words.contains("- "))
    #expect(words.contains("<!-- pdf_source upload_id=\"x\" -->"))
    #expect(DocHighlighter.spans("plain", language: "text", palette: c).isEmpty)
    #expect(!DocHighlighter.spans("def f(): return 1", language: "python", palette: c).isEmpty)
}
