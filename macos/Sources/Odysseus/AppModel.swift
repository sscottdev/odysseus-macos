import Foundation
import Observation
import OdysseusKit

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
    var endpoints: [ModelEndpoint] = []
    /// Admin feature flags (GET /api/auth/features), loaded by Services/AppServices; read with
    /// `featureOn(_:)`. On the web they end up hiding only what the Appearance toggles don't
    /// cover (app.js:1494-1518): the composer's Deep Research toggle, and gating Sensitive Blur.
    var features: [String: Bool] = [:]
    /// Bumped by the focus_input shortcut; the composer focuses itself on change.
    var focusComposerTick = 0
    /// Bumped by the tts shortcut; the chat plays or stops read-aloud of the last reply.
    var ttsToggleTick = 0

    // MARK: Chat state (Features/Chat/AppModel+Chat.swift drives it)

    var messages: [ChatMessage] = []
    var model: (endpoint: ModelEndpoint, name: String)?
    var mode: ChatMode = ChatMode(rawValue: UserDefaults.standard.string(forKey: "chat.mode") ?? "") ?? .chat {
        didSet { UserDefaults.standard.set(mode.rawValue, forKey: "chat.mode") }
    }
    var webSearch = false
    var allowBash = true
    /// New chats skip history and memory (web incognito toggle; SessionsStore deletes them when left).
    var incognito = false
    var planMode = false
    var isStreaming = false
    /// The composer's text; actions (edit & resend, ask-user, /prompt) write it.
    var draft = ""
    var pending: [PendingAttachment] = []
    var queued: [String] = []
    var toast: String?
    var hasMoreBefore = false
    var preset: CustomPreset?
    var context: ContextInfo?
    var workspace: String? = UserDefaults.standard.string(forKey: "odysseus-workspace") {
        didSet { UserDefaults.standard.set(workspace, forKey: "odysseus-workspace") }
    }
    /// The plan from the last plan-mode reply, sent as `approved_plan` on Execute.
    var activePlan: String? = UserDefaults.standard.string(forKey: "odysseus-active-plan") {
        didSet { UserDefaults.standard.set(activePlan, forKey: "odysseus-active-plan") }
    }

    @ObservationIgnored let client = OdysseusClient(baseURL: BackendSupervisor.baseURL)
    @ObservationIgnored var runID: String?
    @ObservationIgnored var streamTask: Task<Void, Never>?
    @ObservationIgnored var historyOffset = 0
    @ObservationIgnored var pendingApprovedPlan: String?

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

    /// login.html sign-up: create the account (never an admin), then sign in with it.
    @discardableResult
    func signup(username: String, password: String) async -> Bool {
        authError = nil
        do {
            try await client.signup(username: username, password: password)
        } catch {
            authError = Self.describe(error)
            return false
        }
        return await login(username: username, password: password, totp: nil)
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
        if model == nil { await applyDefaultChatModel() }
        preset = try? await client.customPreset()
    }

    /// Settings → AI Defaults' model for new chats (GET /api/default-chat, as chat.js:1395
    /// does), else the first online endpoint.
    func applyDefaultChatModel() async {
        let dc = try? await client.defaultChat()
        if let pick = Self.defaultModel(dc, in: endpoints) { model = pick }
    }

    nonisolated static func defaultModel(_ dc: DefaultChat?, in endpoints: [ModelEndpoint]) -> (endpoint: ModelEndpoint, name: String)? {
        let name = dc?.model ?? ""
        if !name.isEmpty, let ep = endpoints.first(where: { $0.endpointId == dc?.endpointId && ($0.models + ($0.modelsExtra ?? [])).contains(name) })
            ?? endpoints.first(where: { $0.models.contains(name) }) {
            return (ep, name)
        }
        if let id = dc?.endpointId, let ep = endpoints.first(where: { $0.endpointId == id && !$0.models.isEmpty }) {
            return (ep, ep.models[0])
        }
        return endpoints.first(where: { !$0.models.isEmpty && $0.offline != true }).map { ($0, $0.models[0]) }
    }

    /// Admin feature flag; unknown keys count as on.
    func featureOn(_ key: String) -> Bool { features[key] != false }

    // MARK: Sessions

    func refreshSessions() async {
        sessions = (try? await client.sessions()) ?? sessions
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
