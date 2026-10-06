import Foundation

// Compare (static/js/compare/*): one throwaway session per pane, each streamed with
// `compare_mode=true` so the server strips session/document/memory tools and
// streams inline (not as a detached run), so dropping the request stops the pane.

/// Which tools a compare round gets (web: state._compareMode).
public enum CompareMode: String, Sendable, CaseIterable {
    case chat, agent, research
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
        case .chat: fields += [("mode", "chat"), ("use_rag", "false")]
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

    /// `POST /api/compare/record`: stores a vote for the scoreboard (web: vote.js _saveVote).
    /// `winner` is a model display name or `"tie"`.
    public func recordCompareVote(prompt: String, models: [String], winner: String, isBlind: Bool) async throws {
        struct Body: Encodable { var prompt: String; var models: [String]; var winner: String; var isBlind: Bool }
        let _: Ignored = try await sendJSON("api/compare/record",
                                            body: Body(prompt: prompt, models: models, winner: winner, isBlind: isBlind))
    }
}
