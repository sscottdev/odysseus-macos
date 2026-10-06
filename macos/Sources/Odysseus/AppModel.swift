import Foundation
import Observation
import OdysseusKit

/// One rendered chat turn. Assistant turns accumulate streamed text, reasoning
/// and tool calls as events arrive.
struct ChatMessage: Identifiable {
    enum Role { case user, assistant }
    let id = UUID()
    var role: Role
    var text = ""
    var thinking = ""
    var tools: [ToolCall] = []
    var model: String?
    var approval: ChatEvent.AskUser?
    var error: String?
}

struct ToolCall: Identifiable {
    let id = UUID()
    var tool: String
    var command: String?
    var output: String?
    var exitCode: Int?
    var running = true
}

/// Everything the window shows: sign-in state, sessions, models and the open chat.
@MainActor @Observable
final class AppModel {
    enum Phase: Equatable { case connecting, setup, login, ready }

    private(set) var phase: Phase = .connecting
    private(set) var username: String?
    var authError: String?

    /// The area shown beside the sidebar.
    var feature: Feature = .chat
    private(set) var sessions: [SessionSummary] = []
    var selectedSessionID: String?
    private(set) var messages: [ChatMessage] = []
    private(set) var endpoints: [ModelEndpoint] = []
    var model: (endpoint: ModelEndpoint, name: String)?
    var mode: ChatMode = .chat
    var webSearch = false
    private(set) var isStreaming = false

    @ObservationIgnored let client = OdysseusClient(baseURL: BackendSupervisor.baseURL)
    @ObservationIgnored private var runID: String?
    @ObservationIgnored private var streamTask: Task<Void, Never>?

    var selectedSession: SessionSummary? { sessions.first { $0.id == selectedSessionID } }

    // MARK: Sign-in

    /// Called once the backend answers: decide between setup, login and the app.
    func connect() async {
        guard let status = try? await client.authStatus() else { return }
        // With AUTH_ENABLED=false the server reports unauthenticated (and unconfigured)
        // but serves everything, so "does the API answer" decides.
        let authenticated = status.authenticated ? true : (try? await client.sessions()) != nil
        if authenticated {
            username = status.username
            await enter()
        } else {
            phase = status.configured ? .login : .setup
        }
    }

    func setup(username: String, password: String) async {
        authError = nil
        do {
            try await client.setup(username: username, password: password)
            await login(username: username, password: password, totp: nil)
        } catch { authError = Self.describe(error) }
    }

    /// Returns true when the server asks for a 2FA code.
    @discardableResult
    func login(username: String, password: String, totp: String?) async -> Bool {
        authError = nil
        do {
            switch try await client.login(username: username, password: password, totp: totp) {
            case .totpRequired:
                return true
            case let .loggedIn(name):
                self.username = name
                await enter()
            }
        } catch OdysseusError.unauthorized {
            authError = totp == nil ? "Wrong username or password." : "Wrong code."
        } catch { authError = Self.describe(error) }
        return false
    }

    private func enter() async {
        phase = .ready
        await refreshSessions()
        endpoints = (try? await client.models()) ?? []
        if model == nil, let ep = endpoints.first(where: { !$0.models.isEmpty && $0.offline != true }) {
            model = (ep, ep.models[0])
        }
    }

    // MARK: Sessions

    func refreshSessions() async {
        sessions = (try? await client.sessions()) ?? sessions
    }

    func newChat() {
        feature = .chat
        stopStreaming()
        selectedSessionID = nil
        messages = []
    }

    func open(_ id: String) async {
        feature = .chat
        guard id != selectedSessionID || messages.isEmpty else { return }
        stopStreaming()
        selectedSessionID = id
        messages = []
        guard let history = try? await client.history(sessionID: id, limit: 100) else { return }
        guard selectedSessionID == id else { return }
        messages = history.history.compactMap { row in
            switch row.role {
            case "user": ChatMessage(role: .user, text: row.text)
            case "assistant": ChatMessage(role: .assistant, text: row.text, model: history.model)
            default: nil
            }
        }
        if let name = history.model, let ep = endpoints.first(where: { $0.models.contains(name) }) {
            model = (ep, name)
        }
    }

    func rename(_ id: String, to name: String) async {
        try? await client.renameSession(id: id, name: name)
        await refreshSessions()
    }

    func delete(_ id: String) async {
        try? await client.deleteSession(id: id)
        if id == selectedSessionID { newChat() }
        await refreshSessions()
    }

    // MARK: Chat

    func send(_ text: String, approval: ToolApproval? = nil) {
        let text = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard (!text.isEmpty || approval != nil), !isStreaming else { return }
        if approval == nil { messages.append(ChatMessage(role: .user, text: text)) }
        messages.append(ChatMessage(role: .assistant, model: model?.name))
        isStreaming = true
        streamTask = Task { await stream(text, approval: approval) }
    }

    func answer(_ approval: ChatEvent.AskUser, with value: String) {
        guard let id = approval.approvalID, let decision = ToolApproval.Decision(rawValue: value) else { return }
        if let i = messages.lastIndex(where: { $0.approval != nil }) { messages[i].approval = nil }
        send("", approval: ToolApproval(id: id, decision: decision))
    }

    func stopStreaming() {
        guard isStreaming else { return }
        if let sid = selectedSessionID, let run = runID {
            Task { try? await client.stop(sessionID: sid, runID: run) }
        }
        streamTask?.cancel()
        isStreaming = false
    }

    private func stream(_ text: String, approval: ToolApproval?) async {
        defer { isStreaming = false; runID = nil }
        let last = messages.count - 1
        do {
            if selectedSessionID == nil {
                let session = try await client.createSession(
                    endpointID: model?.endpoint.endpointId, model: model?.name, endpointURL: model?.endpoint.url)
                selectedSessionID = session.id
            }
            guard let sid = selectedSessionID else { return }
            let stream = try await client.chatStream(sessionID: sid, message: text, mode: mode,
                                                     webSearch: webSearch, approval: approval)
            runID = stream.runID
            for try await event in stream.events {
                guard messages.indices.contains(last) else { break }
                apply(event, to: &messages[last])
            }
        } catch is CancellationError {
        } catch {
            if messages.indices.contains(last) { messages[last].error = Self.describe(error) }
        }
        await refreshSessions()
    }

    private func apply(_ event: ChatEvent, to m: inout ChatMessage) {
        switch event {
        case let .delta(s): m.text += s
        case let .thinking(s): m.thinking += s
        case let .toolStart(t): m.tools.append(ToolCall(tool: t.tool, command: t.command))
        case let .toolOutput(t):
            if let i = m.tools.lastIndex(where: { $0.tool == t.tool && $0.running }) {
                m.tools[i].output = t.output
                m.tools[i].exitCode = t.exitCode
                m.tools[i].running = false
            } else {
                m.tools.append(ToolCall(tool: t.tool, command: t.command, output: t.output,
                                        exitCode: t.exitCode, running: false))
            }
        case let .approvalRequired(ask), let .askUser(ask): m.approval = ask
        case let .usage(u): if let name = u.model { m.model = name }
        case let .error(message, _): m.error = message
        case .toolProgress, .agentStep, .messageSaved, .done, .unknown: break
        }
    }

    nonisolated static func describe(_ error: Error) -> String {
        if case let OdysseusError.http(status, body) = error {
            // FastAPI errors are {"detail": "..."}.
            if let data = body.data(using: .utf8),
               let detail = (try? JSONSerialization.jsonObject(with: data) as? [String: Any])?["detail"] as? String {
                return detail
            }
            return "Server error \(status)."
        }
        return error.localizedDescription
    }
}
