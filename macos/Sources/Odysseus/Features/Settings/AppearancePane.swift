import SwiftUI

/// Settings → Appearance (index.html APPEARANCE TAB, settings.js initAppearance 1558-1647,
/// ui_visibility.js): per-item show/hide toggles in three sections with per-section reset.
/// Stored like the web's localStorage keys, per Mac: `odysseus-ui-visibility` (JSON map)
/// and `odysseus-sensitive-blur` ("on"/"off").
struct AppearancePane: View {
    let store: SettingsStore
    @State private var vis: [String: Bool] = UIVisibility.load()
    @State private var blur = UserDefaults.standard.string(forKey: UIVisibility.blurKey) == "on"

    struct Item { let key: String; let title: String; var detail: String? = nil }

    static let sections: [(title: String, items: [Item])] = [
        ("Sidebar", [
            Item(key: "sidebar-brand", title: "Odysseus", detail: "Brand name"),
            Item(key: "sidebar-search", title: "Search"),
            Item(key: "sidebar-new-chat", title: "New Chat"),
            Item(key: "sessions-section", title: "Chats", detail: "Chat history list"),
            Item(key: "email-section", title: "Email"),
            Item(key: "tools-section", title: "Tools", detail: "Whole section (header + all tools)"),
            Item(key: "tool-memory", title: "Brain"),
            Item(key: "tool-calendar", title: "Calendar"),
            Item(key: "tool-compare", title: "Compare"),
            Item(key: "tool-cookbook", title: "Cookbook"),
            Item(key: "tool-research", title: "Deep Research"),
            Item(key: "tool-gallery", title: "Gallery"),
            Item(key: "tool-library", title: "Library"),
            Item(key: "tool-notes", title: "Notes"),
            Item(key: "tool-tasks", title: "Tasks"),
            Item(key: "tool-theme", title: "Theme"),
            Item(key: "user-bar", title: "User", detail: "Avatar & name"),
            Item(key: "sidebar-settings-btn", title: "Settings Button", detail: "Cog next to user — re-open with /settings"),
        ]),
        ("Chat Area", [
            Item(key: "chat-meta", title: "Session Header", detail: "Model name & export above chat"),
            Item(key: "chat-fullwidth", title: "Full-width chat", detail: "Use the full window width (desktop)"),
            Item(key: "welcome-text", title: "Welcome Message", detail: "Logo & tips on empty chat"),
            Item(key: "incognito-btn", title: "Incognito Mode", detail: "No memory, no history saved"),
            Item(key: "text-emojis", title: "Text-only Emojis", detail: "Strip emojis from AI replies"),
            Item(key: "show-thinking", title: "Thinking Process", detail: "Show <think> collapsible bars"),
        ]),
        ("Chat Bar", [
            Item(key: "web-toggle-btn", title: "Web Search"),
            Item(key: "doc-toggle-btn", title: "Document Editor"),
            Item(key: "bash-toggle-btn", title: "Shell"),
            Item(key: "overflow-plus-btn", title: "More Tools", detail: "Overflow menu"),
            Item(key: "mode-toggle", title: "Agent / Chat", detail: "Mode switcher"),
            Item(key: "attach-btn", title: "Attach Files"),
            Item(key: "research-btn", title: "Deep Research"),
            Item(key: "preset-mini-btn", title: "Personas", detail: "Persona picker & system prompt"),
        ]),
    ]

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            ForEach(Self.sections, id: \.title) { section in
                SettingsCard(section.title) {
                    OdyIconButton(symbol: "arrow.counterclockwise", label: "Reset \(section.title) to defaults") {
                        for item in section.items { vis.removeValue(forKey: item.key) }
                        if section.title == "Chat Area" { setBlur(false) }
                        UIVisibility.save(vis)
                    }
                } content: {
                    ForEach(section.items, id: \.key) { item in
                        ToggleRow(title: item.title, detail: item.detail, isOn: binding(item.key))
                    }
                    if section.title == "Chat Area" {
                        ToggleRow(title: "Sensitive Blur", detail: "Blur emails, tokens, and secrets in AI output",
                                  isOn: Binding(get: { blur }, set: setBlur))
                    }
                }
            }
        }
    }

    private func binding(_ key: String) -> Binding<Bool> {
        Binding(get: { UIVisibility.isVisible(key, in: vis) }, set: { on in
            // Hiding the cog removes the visible way back in (settings.js 1574-1594).
            if key == "sidebar-settings-btn", !on,
               !confirm("Hide the Settings cog?", detail: "You can re-open this panel any time by typing /settings in the chat input.",
                        button: "Hide") { return }
            vis[key] = on
            UIVisibility.save(vis)
        })
    }

    private func setBlur(_ on: Bool) {
        blur = on
        UserDefaults.standard.set(on ? "on" : "off", forKey: UIVisibility.blurKey)
    }
}

/// The web's UI visibility map (ui_visibility.js), stored per Mac like the web's localStorage.
/// The sidebar reads it (SidebarView.visibility); chat-area and chat-bar keys are for the chat
/// screen to read with `@AppStorage(UIVisibility.key)` + `UIVisibility.isVisible`.
enum UIVisibility {
    static let key = "odysseus-ui-visibility"
    static let blurKey = "odysseus-sensitive-blur"
    static let defaultOff: Set<String> = ["rag-toggle-btn", "text-emojis", "chat-fullwidth"]

    static func load() -> [String: Bool] {
        guard let data = UserDefaults.standard.data(forKey: key),
              let map = try? JSONDecoder().decode([String: Bool].self, from: data) else { return [:] }
        return map
    }

    static func save(_ map: [String: Bool]) {
        UserDefaults.standard.set(try? JSONEncoder().encode(map), forKey: key)
    }

    /// Visible unless stored false; defaults on except `defaultOff`.
    static func isVisible(_ key: String, in map: [String: Bool]) -> Bool {
        map[key] ?? !defaultOff.contains(key)
    }
}
