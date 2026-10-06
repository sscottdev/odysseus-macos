import Foundation
import Observation
import OdysseusKit

/// The Settings sidebar (static/js/settings/registry.js): ids, labels, groups,
/// search keywords and admin gating, in the web's order.
enum SettingsTab: String, CaseIterable, Identifiable {
    case services, addedModels = "added-models", ai, search
    case integrations, email, reminders
    case appearance, shortcuts
    case account
    case tools, users, system

    var id: String { rawValue }

    var label: String {
        switch self {
        case .services: "Add Models"
        case .addedModels: "Added Models"
        case .ai: "AI Defaults"
        case .search: "Search"
        case .integrations: "Integrations"
        case .email: "Email"
        case .reminders: "Reminders"
        case .appearance: "Appearance"
        case .shortcuts: "Shortcuts"
        case .account: "Account"
        case .tools: "Agent Tools"
        case .users: "Users"
        case .system: "System"
        }
    }

    var symbol: String {
        switch self {
        case .services: "plus.circle"
        case .addedModels: "cpu"
        case .ai: "sparkles"
        case .search: "magnifyingglass"
        case .integrations: "link"
        case .email: "envelope"
        case .reminders: "bell"
        case .appearance: "eye"
        case .shortcuts: "keyboard"
        case .account: "person.crop.circle"
        case .tools: "wrench.and.screwdriver"
        case .users: "person.2"
        case .system: "server.rack"
        }
    }

    /// SETTINGS_GROUPS ids → labels.
    var group: String {
        switch self {
        case .services, .addedModels, .ai, .search: "Models & AI"
        case .integrations, .email, .reminders: "Communications"
        case .appearance, .shortcuts: "Experience"
        case .account: "Account"
        case .tools, .users, .system: "Administration"
        }
    }

    var adminOnly: Bool { [.tools, .users, .system].contains(self) }

    var keywords: [String] {
        switch self {
        case .services: ["models", "provider", "endpoint"]
        case .addedModels: ["models", "configured", "provider", "endpoint"]
        case .ai: ["ai", "defaults", "model", "vision", "image", "tts", "stt"]
        case .search: ["search", "research", "provider"]
        case .integrations: ["integrations", "connections", "services", "vault", "password", "bitwarden"]
        case .email: ["email", "imap", "smtp", "oauth"]
        case .reminders: ["reminders", "notifications", "alerts"]
        case .appearance: ["appearance", "theme", "font", "density", "peek"]
        case .shortcuts: ["shortcuts", "keyboard", "hotkeys"]
        case .account: ["account", "password", "logout"]
        case .tools: ["agent", "tools"]
        case .users: ["users", "accounts", "admin"]
        case .system: ["system", "admin", "server"]
        }
    }

    /// searchSettingsPanels(): every whitespace-separated term must appear in label + keywords.
    static func search(_ query: String, isAdmin: Bool) -> [SettingsTab] {
        let terms = query.lowercased().split(whereSeparator: \.isWhitespace).map(String.init)
        guard !terms.isEmpty else { return [] }
        return allCases.filter { tab in
            if tab.adminOnly && !isAdmin { return false }
            let hay = ([tab.label] + tab.keywords).joined(separator: " ").lowercased()
            return terms.allSatisfy(hay.contains)
        }
    }
}

/// Shared state for every Settings pane: who is signed in, the settings bag and
/// the endpoint list (the AI pickers and Added Models both read it).
@MainActor @Observable
final class SettingsStore {
    let model: AppModel
    var client: OdysseusClient { model.client }

    /// The open tab survives leaving Settings (the web keeps its modal, so reopening shows the last tab).
    var tab: SettingsTab = SettingsTab(rawValue: UserDefaults.standard.string(forKey: "odysseus-settings-tab") ?? "") ?? .services {
        didSet { UserDefaults.standard.set(tab.rawValue, forKey: "odysseus-settings-tab") }
    }
    private(set) var status: AuthStatus?
    private(set) var settings: AppSettings = [:]
    private(set) var endpoints: [EndpointConfig] = []
    private(set) var loaded = false
    /// Bumped when integrations change so Reminders re-reads channel availability
    /// (web: `odysseus-integrations-changed`).
    var integrationsVersion = 0

    init(model: AppModel) { self.model = model }

    /// web: `window._isAdmin = !!status.is_admin`.
    var isAdmin: Bool { status?.isAdmin ?? false }

    func load() async {
        async let s = try? client.authStatus()
        async let settings = try? client.appSettings()
        status = await s
        self.settings = await settings ?? [:]
        await refreshEndpoints()
        loaded = true
    }

    func refreshEndpoints() async {
        if let eps = try? await client.modelEndpoints() { endpoints = eps }
    }

    func reloadSettings() async {
        if let s = try? await client.appSettings() { settings = s }
    }

    /// POST /api/auth/settings. Returns an error message, or nil when saved.
    @discardableResult
    func save(_ patch: AppSettings) async -> String? {
        do {
            settings = try await client.updateSettings(patch)
            return nil
        } catch {
            return AppModel.describe(error)
        }
    }

    // Typed reads of the settings bag.
    func string(_ key: String) -> String { settings[key]?.stringValue ?? "" }
    func int(_ key: String) -> Int? { settings[key]?.intValue }
    func bool(_ key: String) -> Bool? { settings[key]?.boolValue }

    /// Enabled endpoints, as the web's `_fillEndpointSelect` lists them.
    var enabledEndpoints: [EndpointConfig] { endpoints.filter(\.isEnabled) }

    func endpoint(_ id: String) -> EndpointConfig? { endpoints.first { $0.id == id } }

    /// After any endpoint change: this list and the chat picker's.
    func endpointsChanged() async {
        await refreshEndpoints()
        if let eps = try? await client.models() { model.endpoints = eps }
    }
}

/// "a, b , c" → ["a","b","c"]
func splitList(_ s: String) -> [String] {
    s.split(separator: ",").map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty }
}

/// The web's sortModelIds: case-insensitive by display name.
func sortedModels(_ ids: [String]) -> [String] {
    ids.sorted { ($0.split(separator: "/").last ?? "").lowercased() < ($1.split(separator: "/").last ?? "").lowercased() }
}

func shortModel(_ id: String) -> String { String(id.split(separator: "/").last ?? Substring(id)) }
