import Foundation
import OdysseusKit
import Testing
@testable import Odysseus

/// Chat stream handling and rendering helpers (static/js/chat.js, emojiShortcodes.js, app.js).
@MainActor @Suite struct ChatTests {
    private func reply(_ events: String...) -> ChatMessage {
        var m = ChatMessage(role: .assistant)
        for e in events { m.apply(ChatEvent(SSEMessage(data: e))) }
        return m
    }

    @Test func teacherTakeoverStartsANewRound() {
        // src/teacher_escalation.py:598-605
        let m = reply(#"{"delta": "I failed"}"#,
                      #"{"type": "teacher_takeover", "teacher_model": "big-model", "student_failure": "no tool call"}"#,
                      #"{"delta": "Teacher answer"}"#)
        #expect(m.rounds.count == 2)
        #expect(m.rounds[1].banner?.title == "Teacher takeover:")
        #expect(m.rounds[1].banner?.text == "escalating to big-model — no tool call")
        #expect(m.rounds[1].text == "Teacher answer")
    }

    @Test func escalationAndSkillNotices() {
        let m = reply(#"{"type": "escalation_failed", "reason": "teacher also failed"}"#,
                      #"{"type": "skill_save_failed", "reason": "teacher said NO_SKILL"}"#,
                      #"{"type": "skill_saved", "name": "fix-imports", "category": "python"}"#)
        #expect(m.notes.map(\.title) == ["Teacher could not solve it:", "Skill not saved:", "Skill learned:"])
        #expect(m.notes[2].text == "fix-imports [python]")
    }

    @Test func agentPrepLabelClearsOnFirstToken() {
        var m = reply(#"{"type": "agent_prep", "data": {"request_setup": 0.1}}"#)
        #expect(m.status == "Preparing agent")
        m.apply(.delta("Hi"))
        #expect(m.status == nil)
    }

    @Test func researchProgressKeepsStartTime() {
        // routes/chat_routes.py:1716-1806
        let m = reply(#"{"type": "research_progress", "data": {"phase": "planning", "started_at": 1700000000, "avg_duration": 90}}"#,
                      #"{"type": "research_progress", "data": {"phase": "searching", "round": 2, "queries": 3, "total_sources": 8}}"#,
                      #"{"type": "research_findings", "data": [{"url": "https://a.example", "title": "A", "summary": "s"}]}"#)
        #expect(m.research?.label == "Round 2: Searching (3 queries) · 8 sources")
        #expect(m.research?.startedAt == Date(timeIntervalSince1970: 1_700_000_000))
        #expect(m.research?.average == 90)
        #expect(m.findings.count == 1)
    }

    @Test func generatedImagesDedupeByURLAndKeepGalleryID() {
        // generated_image then tool_output for the same image (agent_loop.py:6038-6054)
        let m = reply(#"{"type": "tool_output", "tool": "generate_image", "output": "ok", "image_url": "/api/generated-image/a.png", "image_prompt": "a cat"}"#,
                      #"{"type": "generated_image", "url": "/api/generated-image/a.png", "image_url": "/api/generated-image/a.png", "image_id": "g1", "image_prompt": "a cat"}"#)
        #expect(m.images.count == 1)
        #expect(m.images[0].galleryID == "g1")
        #expect(m.images[0].fileName == "acat.png")
    }

    @Test func docUpdateAddsAnOpenableCard() {
        let m = reply(#"{"type": "doc_update", "doc_id": "d1", "title": "Plan", "language": "markdown", "content": "x", "version": 1}"#,
                      #"{"type": "doc_update", "doc_id": "d1", "title": "Plan v2", "content": "y", "version": 2}"#)
        #expect(m.docs == [DocRef(id: "d1", title: "Plan v2")])
    }

    @Test func onlyNetworkErrorsReconnect() {
        #expect(AppModel.isRecoverable(URLError(.networkConnectionLost)))
        #expect(AppModel.isRecoverable(URLError(.timedOut)))
        #expect(!AppModel.isRecoverable(URLError(.cancelled)))
        #expect(!AppModel.isRecoverable(OdysseusError.http(status: 500, body: "")))
    }

    @Test func firstTokenWaitLabels() {
        #expect(WaitingLabel.label(after: 5) == nil)
        #expect(WaitingLabel.label(after: 25) == "Still waiting for first token")
        #expect(WaitingLabel.label(after: 61) == "Large local model is pre-filling context")
        #expect(WaitingLabel.label(after: 130) == "Still working - no tokens yet from the model")
    }

    @Test func emojiShortcodes() {
        // emojiShortcodes.js:414-454
        #expect(Emoji.expand("nice :tada:!") == "nice 🎉!")
        #expect(Emoji.expand(":+1: ok") == "👍 ok")
        #expect(Emoji.expand("1:100:2") == "1:100:2")
        #expect(Emoji.expand("10:30:45") == "10:30:45")
        #expect(Emoji.expand("`:fire:` :fire:") == "`:fire:` 🔥")
        #expect(Emoji.expand(":not_an_emoji:") == ":not_an_emoji:")
    }

    @Test func textEmojis() {
        #expect(Emoji.textify("done 🎉") == "done :tada:")
        #expect(Emoji.textify("plain © text") == "plain © text")
    }

    @Test func detailsBlock() {
        let blocks = Markdown.parse("before\n\n<details>\n<summary>More</summary>\n\n- a\n- b\n</details>\n\nafter")
        #expect(blocks.count == 3)
        guard case let .details(summary, inner) = blocks[1] else { Issue.record("got \(blocks)"); return }
        #expect(summary == "More")
        #expect(inner.count == 1)
        #expect(blocks[2] == .paragraph("after"))
    }

    @Test func inlineMathFollowsPandocRule() {
        #expect(LaTeX.inline("costs $5 to $10 today") == "costs $5 to $10 today")
        #expect(LaTeX.inline("so $x^2$ grows") == "so `x²` grows")
        #expect(LaTeX.inline("$\\hat{x}$ and $\\mathbb{R}$") == "`x\u{0302}` and `ℝ`")
    }

    @Test func displayMathLayout() {
        #expect(LaTeX.pieces("y = \\frac{a}{b}") == [.text("y = "), .frac("a", "b")])
        let g = LaTeX.grid("\\begin{pmatrix} 1 & 0 \\\\ 0 & 1 \\end{pmatrix}")
        #expect(g?.open == "(")
        #expect(g?.rows == [["1", "0"], ["0", "1"]])
    }

    @Test func mermaidFlowchart() {
        let chart = Flowchart("""
        graph TD
          A[Start] --> B{Ok?}
          B -->|yes| C(Done)
          B -- no --> A
          C -.-> D((End))
        """)
        #expect(chart?.horizontal == false)
        #expect(chart?.nodes.map(\.label) == ["Start", "Ok?", "Done", "End"])
        #expect(chart?.nodes[1].shape == .diamond)
        #expect(chart?.edges.count == 4)
        #expect(chart?.edges[1].label == "yes")
        #expect(chart?.edges[2].label == "no")
        #expect(chart?.edges[3].dashed == true)
        #expect(chart?.layers == [["A"], ["B"], ["C"], ["D"]])
        #expect(Flowchart("sequenceDiagram\n A->>B: hi") == nil)
        #expect(Flowchart("flowchart LR\n a-->b")?.horizontal == true)
    }
}
