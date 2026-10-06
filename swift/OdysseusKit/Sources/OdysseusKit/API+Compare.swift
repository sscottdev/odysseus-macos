import Foundation

// Compare (static/js/compare/*): one throwaway session per pane, each streamed with
// `compare_mode=true` so the server strips session/document/memory tools and
// streams inline (not as a detached run), so dropping the request stops the pane.

/// Which tools a compare round gets (web: state._compareMode).
public enum CompareMode: String, Sendable, CaseIterable {
    /// `search` panes query one web-search provider each, then an optional model analyses the results.
    case chat, agent, search, research
}

/// One row of `POST /api/probe-selected`.
public struct ProbeResult: Decodable, Sendable, Equatable {
    public var model: String?
    public var status: String
    public var error: String?
    public var latencyMs: Int?
    public var ok: Bool { status == "ok" }
}

extension OdysseusClient {
    /// `POST /api/session` for a compare pane (web: index.js _buildCompareUI). Names start
    /// with `[CMP]`, which also disables document tools server-side; pass the neutral slot
    /// name in blind mode so the session list can't de-anonymise the round (#1285).
    public func createCompareSession(name: String, endpointID: String, model: String) async throws -> SessionSummary {
        try await sendForm("api/session", fields: [
            ("name", "[CMP] " + name), ("model", model),
            ("endpoint_id", endpointID), ("skip_validation", "true"),
        ])
    }

    /// Form fields for a compare turn (web: stream.js streamToPane).
    static func compareFields(sessionID: String, message: String, mode: CompareMode,
                              approval: ToolApproval?) -> [(String, String)] {
        var fields = [("message", message), ("session", sessionID)]
        if let approval {
            fields += [("tool_approval_id", approval.id), ("tool_approval_decision", approval.decision.rawValue)]
        }
        switch mode {
        case .agent: fields += [("mode", "agent"), ("allow_web_search", "true"), ("allow_bash", "true")]
        case .research: fields += [("use_research", "true")]
        case .chat, .search: fields += [("mode", "chat"), ("use_rag", "false")]
        }
        fields += [("no_documents", "true"), ("no_memory", "true"), ("compare_mode", "true")]
        return fields
    }

    /// Streams one pane's turn. Cancelling the consuming task closes the request, which
    /// ends the run (compare streams are not detached, chat_routes.py:2623).
    public func compareStream(sessionID: String, message: String, mode: CompareMode,
                              approval: ToolApproval? = nil) async throws -> AsyncThrowingStream<ChatEvent, Error> {
        let fields = Self.compareFields(sessionID: sessionID, message: message, mode: mode, approval: approval)
        return try await sse(request("api/chat_stream", method: "POST", form: fields)) { ChatEvent($0) }.1
    }

    /// `POST /api/probe-selected` (admin): one tiny completion per model (web: probe.js).
    public func probeSelected(endpointID: String, model: String) async throws -> ProbeResult? {
        struct Target: Encodable { var endpointId: String; var model: String; var endpoint = "" }
        struct Body: Encodable { var models: [Target] }
        struct Reply: Decodable { var results: [ProbeResult] }
        let reply: Reply = try await sendJSON("api/probe-selected",
                                              body: Body(models: [Target(endpointId: endpointID, model: model)]))
        return reply.results.first
    }
}

// MARK: - Eval prompts, grading, HTML preview, search synthesis

/// A preset benchmark prompt (web compare/icons.js `EVAL_PROMPTS`); `answer` enables auto-grading.
public struct CompareEvalPrompt: Sendable, Hashable, Identifiable {
    public var group: String
    public var label: String
    public var prompt: String
    public var answer: String?
    public var id: String { group + "/" + label }
}

public enum CompareEval {
    static func p(_ group: String, _ label: String, _ prompt: String, answer: String? = nil) -> CompareEvalPrompt {
        CompareEvalPrompt(group: group, label: label, prompt: prompt, answer: answer)
    }

    static let chat = [
        p("★ Featured", "Sum digits 2^100", "Compute the sum of the decimal digits of 2^100. Do NOT use code execution — work it out by reasoning about the number. Show every step, then end with the final number on its own line.", answer: "115"),
        p("★ Featured", "Three jugs", "You have three jugs of capacities 7, 5, and 3 liters. The 7-liter jug starts full; the others empty. Using only pouring (no markings), produce the shortest sequence of pours that leaves exactly 2 liters in the 3-liter jug. Output each step as `pour A → B` on its own line. Then state the total number of pours on a final line.", answer: "2 pours: 7→5, 7→3"),
        p("Visual", "Draw SVG", "Output a complete self-contained HTML file (```html block, no explanation, no other text) that centers a single SVG illustration on a simple background. The SVG must use only inline shapes — no <img>, no external assets, no JavaScript. Make it expressive and detailed. The SVG should depict: a friendly robot"),
        p("Visual explain", "Black hole HTML", "Output a complete HTML file (```html block, no explanation outside the code) that visually explains how a black hole forms. Use four labeled \"frames\" laid out left-to-right (or stacked on small screens) showing: 1) a glowing massive star, 2) the star going supernova with shockwave rings, 3) collapse into a singularity, 4) the final black hole with a curved accretion disk and bent light around it. Use only vanilla HTML, CSS, and inline SVG — no JavaScript, no images. Each frame should have a one-sentence caption."),
        p("Visual explain", "Butterfly ASCII", "Explain the butterfly lifecycle using ASCII art. Produce four separate frames in fenced code blocks, in order: egg, caterpillar, chrysalis, adult butterfly. Each frame must be drawn with monospace ASCII characters only and be visually recognizable as the creature/stage. Below each frame add one playful one-line caption (no longer than 15 words) describing what is happening at that stage."),
    ]
    static let agent = [
        p("Web tasks", "Multi-step", "Search the web for the current population of the 3 largest cities in the world, then calculate what percentage of the world's total population lives in those cities."),
        p("Web tasks", "Fact check", "Fact-check these claims: 1) The Great Wall of China is visible from space. 2) Humans only use 10% of their brains. 3) Lightning never strikes the same place twice. Cite sources."),
        p("Web tasks", "Compare prices", "Find and compare the pricing, features, and limitations of the top 3 cloud GPU providers for machine learning training. Create a markdown comparison table."),
        p("Code tasks", "Script + run", "Write a Python script that generates a bar chart of the 5 most common programming languages in 2025 and save it as chart.png. Then run it."),
        p("Math", "Proof + verify", "Prove that the square root of 2 is irrational. Then write a Python program that approximates it using Newton's method to 50 decimal places and verify."),
    ]
    static let search = [
        p("Factual", "Current events", "latest AI regulation news 2025"),
        p("Technical", "Programming", "Rust vs Go performance benchmarks 2025"),
        p("Research", "Academic", "transformer architecture improvements since attention is all you need"),
        p("Comparison", "GPU providers", "cloud GPU providers pricing comparison 2025"),
        p("Factual", "Science", "CRISPR gene therapy breakthroughs"),
    ]

    /// The list the picker shows for a compare type (research falls back to search; index.js:1262).
    public static func prompts(for mode: CompareMode) -> [CompareEvalPrompt] {
        switch mode {
        case .chat: chat
        case .agent: agent
        case .search, .research: search
        }
    }

    /// Web `_stampGradeBadge`: nil = not checkable; else whether the response contains the answer
    /// (case/whitespace-insensitive), falling back to the expected answer's first number standing alone.
    public static func grade(_ response: String, expected: String) -> Bool? {
        func norm(_ s: String) -> String { s.lowercased().split(whereSeparator: \.isWhitespace).joined(separator: " ") }
        let r = norm(response), e = norm(expected)
        guard !r.isEmpty, !e.isEmpty, !e.contains("yourself"), !e.contains("verify"), e.count <= 120 else { return nil }
        if r.contains(e) { return true }
        guard let m = expected.firstMatch(of: /-?\d[\d,]*(?:\.\d+)?/) else { return false }
        let n = m.output.replacingOccurrences(of: ",", with: "")
        let escaped = NSRegularExpression.escapedPattern(for: n)
        return response.range(of: "(?<![\\d.])" + escaped + "(?![\\d.])", options: .regularExpression) != nil
    }

    /// Web `_extractHtmlFromText`: the first fenced block that is a full HTML document, else bare `<html>…</html>`.
    public static func extractHTML(_ text: String) -> String? {
        for m in text.matches(of: /`{3,}(?:html)?[ \t]*\r?\n([\s\S]*?)`{3,}/.ignoresCase()) {
            let code = String(m.1).trimmingCharacters(in: .whitespacesAndNewlines)
            if code.contains(/(?i)<!doctype\s+html|<html[\s>]/) { return code }
        }
        if let m = text.firstMatch(of: /(?i)(<!doctype\s+html[\s\S]*<\/html>)/) ?? text.firstMatch(of: /(?i)(<html[\s>][\s\S]*<\/html>)/) {
            return String(m.1).trimmingCharacters(in: .whitespacesAndNewlines)
        }
        return nil
    }

    /// Chat pre-search: the shared web results put in front of the question. The web fetches
    /// these (index.js:938-957) but never sends them; here every pane actually gets them.
    public static func withSearchContext(_ prompt: String, context: String) -> String {
        "Web search results for the question below (use them where relevant and cite the URLs you rely on):\n\n"
            + context.trimmingCharacters(in: .whitespacesAndNewlines) + "\n\n---\n\nQuestion: " + prompt
    }

    /// The analysis prompt a Search pane's model gets (web index.js:822-858).
    public static func synthesisPrompt(query: String, results: [ProviderSearchReply.Result]) -> String {
        let text = results.enumerated().map { i, r in "[\(i + 1)] \(r.title ?? "")\n\(r.snippet ?? "")\nURL: \(r.url ?? "")" }
            .joined(separator: "\n\n")
        return "Analyze these search results for the query \"\(query)\". Summarize the key findings, note any consensus "
            + "or conflicting information, and provide a brief synthesis.\n\nSearch Results:\n" + text
    }
}
