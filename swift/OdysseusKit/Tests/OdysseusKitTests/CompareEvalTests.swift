import Foundation
import Testing
@testable import OdysseusKit

struct CompareEvalTests {
    let client = OdysseusClient(baseURL: URL(string: "http://odysseus.test:7860")!)

    @Test func gradesLikeTheWeb() {
        #expect(CompareEval.grade("So the total is **115**.", expected: "115") == true)
        #expect(CompareEval.grade("The   ANSWER is 2 Pours: 7→5, 7→3", expected: "2 pours: 7→5, 7→3") == true)
        // Numeric fallback must match the number standing alone.
        #expect(CompareEval.grade("It comes to 1115 overall", expected: "115 in total") == false)
        #expect(CompareEval.grade("answer: 3.5", expected: "about 3.5 litres") == true)
        #expect(CompareEval.grade("anything", expected: "count the words yourself") == nil)
        #expect(CompareEval.grade("", expected: "115") == nil)
    }

    @Test func extractsAFullHTMLDocument() {
        let fenced = "Here you go:\n```html\n<!DOCTYPE html>\n<html><body>Hi</body></html>\n```\nEnjoy"
        #expect(CompareEval.extractHTML(fenced) == "<!DOCTYPE html>\n<html><body>Hi</body></html>")
        #expect(CompareEval.extractHTML("```html\n<div>just a fragment</div>\n```") == nil)
        #expect(CompareEval.extractHTML("text <html lang=\"en\"><p>x</p></html> more") == "<html lang=\"en\"><p>x</p></html>")
    }

    @Test func promptsFollowTheCompareType() {
        #expect(CompareEval.prompts(for: .chat).first?.answer == "115")
        #expect(CompareEval.prompts(for: .research) == CompareEval.prompts(for: .search))
        #expect(CompareEval.prompts(for: .agent).count == 5)
        #expect(CompareMode.search.rawValue == "search")
    }

    @Test func buildsSearchPromptsAndDecodesProviderReplies() throws {
        let reply: ProviderSearchReply = try client.decode(Data(#"""
        {"results":[{"title":"Rust vs Go","url":"https://ex.com/a","snippet":"Bench"},{"title":"B","url":"https://ex.com/b"}],
         "provider":"duckduckgo","time":0.42}
        """#.utf8))
        let prompt = CompareEval.synthesisPrompt(query: "rust vs go", results: reply.results)
        #expect(prompt.hasPrefix("Analyze these search results for the query \"rust vs go\"."))
        #expect(prompt.hasSuffix("[1] Rust vs Go\nBench\nURL: https://ex.com/a\n\n[2] B\n\nURL: https://ex.com/b"))
        let providers: [SearchProvider] = try client.decode(Data(#"[{"id":"brave","label":"Brave","available":false}]"#.utf8))
        #expect(providers.first?.available == false)
        let web: WebSearchReply = try client.decode(Data(#"{"context":"ctx","sources":[{"url":"u","title":"t"}]}"#.utf8))
        #expect(CompareEval.withSearchContext("Q?", context: web.context).hasSuffix("ctx\n\n---\n\nQuestion: Q?"))
    }
}
