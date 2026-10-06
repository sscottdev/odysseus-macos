import Foundation
import Testing
@testable import Odysseus

private func run(_ f: MarkdownFormat, _ text: String, _ loc: Int, _ len: Int = 0) -> (String, NSRange) {
    let e = f.apply(to: text, selection: NSRange(location: loc, length: len))
    return ((text as NSString).replacingCharacters(in: e.range, with: e.replacement), e.selection)
}

@Test func wrapTogglesBoldInAndOut() {
    #expect(run(.bold, "a word b", 2, 4) == ("a **word** b", NSRange(location: 4, length: 4)))
    #expect(run(.bold, "a **word** b", 4, 4).0 == "a word b")      // markers outside selection
    #expect(run(.bold, "a **word** b", 2, 8).0 == "a word b")      // markers inside selection
    #expect(run(.italic, "x", 1) == ("x**", NSRange(location: 2, length: 0)))  // empty: caret between markers
    #expect(run(.code, "héllo", 0, 5).0 == "`héllo`")
}

@Test func headingSwitchesAndToggles() {
    #expect(run(.h2, "one\ntitle", 6).0 == "one\n## title")
    #expect(run(.h2, "## title", 4).0 == "title")
    #expect(run(.h1, "### title", 5).0 == "# title")
}

@Test func linePrefixesAndOrderedLists() {
    #expect(run(.ul, "a\nb", 0, 3).0 == "- a\n- b")
    #expect(run(.ul, "- a\n- b", 0, 7).0 == "a\nb")
    #expect(run(.quote, "x", 1).0 == "> x")
    #expect(run(.check, "- [ ] x", 7).0 == "x")
    #expect(run(.ol, "a\n\nb", 0, 4).0 == "1. a\n\n2. b")
    #expect(run(.ol, "1. a\nb", 6).0 == "1. a\n2. b")
}

@Test func linkCodeblockAndRule() {
    #expect(run(.link, "go", 0, 2) == ("[go](url)", NSRange(location: 1, length: 2)))
    #expect(run(.codeblock, "x\ny", 2, 1).0 == "x\n```\ny\n```\n")
    #expect(run(.codeblock, "```\ncode\n```\n", 5).0 == "code\n")
    #expect(run(.hr, "text", 4).0 == "text\n---\n")
}

@Test func csvParsingMatchesWeb() {
    #expect(DocEditorModel.parseCSV("a,b\n\"x, y\",\"he said \"\"hi\"\"\"\r\n\n3,") ==
            [["a", "b"], ["x, y", "he said \"hi\""], ["3", ""]])
}

@Test func versionDiffAndExportNames() {
    #expect(DocEditorModel.diffSummary(old: "a\nb\nc", new: "a\nB\nc\nd") == "+2 −1")
    #expect(DocEditorModel.diffSummary(old: "same", new: "same") == "")
    #expect(DocumentExportMenu.fileName("Q3 plan: draft/2", version: 4, ext: "docx") == "Q3 plan_ draft_2_v4.docx")
    #expect(DocumentExportMenu.fileName("", ext: "md") == "document.md")
}
