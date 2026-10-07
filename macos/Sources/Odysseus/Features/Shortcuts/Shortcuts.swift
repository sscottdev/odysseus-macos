import OdysseusKit
import SwiftUI

/// The web's keybinds (keyboard-shortcuts.js `_defaultKeybinds`, user overrides in the
/// `keybinds` setting that Settings → Shortcuts edits), as native key equivalents.
/// "ctrl" means ⌘ here, as it means Ctrl-or-⌘ on the web.
@MainActor @Observable
final class Shortcuts {
    static let shared = Shortcuts()

    private(set) var keybinds = ShortcutsPane.defaults
    /// The help sheet (Help → Keyboard Shortcuts, ⌘/).
    var showSheet = false

    /// Re-read after sign-in and whenever Settings closes; Settings → Shortcuts also pushes edits live.
    func load(_ client: OdysseusClient) async {
        var kb = ShortcutsPane.defaults
        if case let .object(saved)? = try? await client.appSettings()["keybinds"] {
            for (k, v) in saved { if let s = v.stringValue { kb[k] = s } }
        }
        keybinds = kb
    }

    func apply(_ kb: [String: String]) { keybinds = ShortcutsPane.defaults.merging(kb) { $1 } }

    /// macOS conventions used while an action still has its web default (⌃⌥N, Esc); a rebinding wins.
    static let native: [String: String] = ["new_session": "ctrl+n", "settings": "ctrl+,", "cancel": "ctrl+."]

    func combo(_ action: String) -> String { Self.combo(action, keybinds: keybinds) }

    static func combo(_ action: String, keybinds: [String: String]) -> String {
        let bound = keybinds[action] ?? ""
        if let mac = native[action], bound == ShortcutsPane.defaults[action] { return mac }
        return bound
    }

    func shortcut(_ action: String) -> KeyboardShortcut? { Self.shortcut(combo(action)) }

    /// "ctrl+alt+n" → ⌘⌥N. Nil for empty or unmappable combos (and bare Escape, which
    /// would steal Esc from every sheet and field).
    static func shortcut(_ combo: String) -> KeyboardShortcut? {
        let parts = combo.lowercased().split(separator: "+", omittingEmptySubsequences: false).map(String.init)
        guard let key = parts.last, !key.isEmpty || combo.hasSuffix("+") else { return nil }
        var mods: EventModifiers = []
        for p in parts.dropLast() {
            switch p {
            case "ctrl", "meta", "cmd": mods.insert(.command)
            case "alt", "option": mods.insert(.option)
            case "shift": mods.insert(.shift)
            case "": break
            default: return nil
            }
        }
        let equivalent: KeyEquivalent
        switch key {
        case "escape": guard !mods.isEmpty else { return nil }; equivalent = .escape
        case "space": equivalent = .space
        case "enter", "return": equivalent = .return
        case "tab": equivalent = .tab
        case "": equivalent = "+"
        default:
            guard key.count == 1, let c = key.first else { return nil }
            equivalent = KeyEquivalent(c)
        }
        return KeyboardShortcut(equivalent, modifiers: mods)
    }

    /// ⌘⌥N style, for the help sheet.
    static func glyphs(_ combo: String) -> String {
        guard !combo.isEmpty else { return "" }
        let parts = combo.split(separator: "+", omittingEmptySubsequences: false).map(String.init)
        return parts.map { p in
            switch p {
            case "ctrl", "meta", "cmd": "⌘"
            case "alt": "⌥"
            case "shift": "⇧"
            case "escape": "Esc"
            case "space": "Space"
            case "": "+"
            default: p.uppercased()
            }
        }.joined()
    }
}

extension View {
    /// `.keyboardShortcut` that tolerates an unbound action.
    @ViewBuilder func shortcut(_ s: KeyboardShortcut?) -> some View {
        if let s { keyboardShortcut(s) } else { self }
    }
}

/// Native menus for every web shortcut (keyboard-shortcuts.js), plus Go/Chat/View/Help menus.
struct OdysseusCommands: Commands {
    let model: AppModel
    @AppStorage(UIVisibility.blurKey) private var blur = "off"
    private var keys: Shortcuts { Shortcuts.shared }
    private var sessions: SessionsStore { SessionsStore.shared }

    init(model: AppModel) { self.model = model }

    var body: some Commands {
        CommandGroup(replacing: .newItem) {
            Button("New Chat") { MainWindow.show(); model.newChat() }.shortcut(keys.shortcut("new_session"))
            Button(model.incognito ? "Leave Incognito" : "New Incognito Chat") { MainWindow.show(); model.toggleIncognito() }
                .shortcut(keys.shortcut("incognito"))
            Button("Quick Chat") { QuickChatPanel.shared.toggle() }
            Divider()
            Button("Archived Chats…") { MainWindow.show(); sessions.showArchive = true }
        }
        CommandGroup(replacing: .appSettings) {
            Button("Settings…") { MainWindow.show(); model.feature = .settings }.shortcut(keys.shortcut("settings"))
        }
        CommandGroup(before: .sidebar) {
            Button(sessions.layout == .full ? "Collapse Sidebar" : "Expand Sidebar") { sessions.toggleSidebar() }
                .shortcut(keys.shortcut("toggle_sidebar"))
            Button(sessions.layout == .off ? "Show Sidebar" : "Hide Sidebar") {
                sessions.layout = sessions.layout == .off ? .full : .off
            }
            Picker("Sort Chats", selection: Binding(get: { sessions.sort }, set: { sessions.sort = $0 })) {
                ForEach(SessionsStore.Sort.allCases) { Text($0.title).tag($0) }
            }
            Toggle("Sensitive Blur", isOn: Binding(get: { blur == "on" }, set: { blur = $0 ? "on" : "off" }))
            Divider()
        }
        CommandMenu("Go") {
            Button("Chat") { go(.chat) }
            Button("Search") { go(.search) }.shortcut(keys.shortcut("search"))
            Button("Email") { go(.email) }
            Divider()
            ForEach(Feature.tools) { f in
                Button(f.title) { go(f) }.shortcut(keys.shortcut(Self.openAction[f] ?? ""))
            }
        }
        CommandMenu("Chat") {
            let current = model.selectedSession
            Button(current?.isImportant == true ? "Unfavorite Chat" : "Favorite Chat") {
                if let current { Task { await sessions.toggleFavorite(current, model: model) } }
            }
            .shortcut(keys.shortcut("fav_session")).disabled(current == nil)
            Button("Archive Chat") { if let current { Task { await sessions.archive([current.id], model: model) } } }
                .disabled(current == nil)
            Button("Delete Chat…") { deleteCurrent() }
                .shortcut(keys.shortcut("delete_session")).disabled(current == nil)
            Divider()
            Button("Focus Chat Input") {
                go(.chat)
                model.focusComposerTick += 1
            }
            .shortcut(keys.shortcut("focus_input"))
            Button("Read Aloud / Stop") { model.ttsToggleTick += 1 }
                .shortcut(keys.shortcut("tts")).disabled(model.feature != .chat)
            Button("Stop Generating") { model.stopStreaming() }
                .shortcut(keys.shortcut("cancel")).disabled(!model.isStreaming)
        }
        CommandGroup(replacing: .help) {
            // ⌘? (the macOS help key) so ⌘/ stays free for focus_input.
            Button("Keyboard Shortcuts") { MainWindow.show(); Shortcuts.shared.showSheet = true }
                .keyboardShortcut("/", modifiers: [.command, .shift])
            Button("Welcome Tour") { MainWindow.show(); Onboarding.shared.show() }
        }
    }

    /// Feature → its `open_*` keybind (keyboard-shortcuts.js; Brain is "memory").
    static let openAction: [Feature: String] = [
        .brain: "open_memory", .calendar: "open_calendar", .compare: "open_compare", .cookbook: "open_cookbook",
        .research: "open_research", .gallery: "open_gallery", .library: "open_library", .notes: "open_notes",
        .tasks: "open_tasks", .theme: "open_theme",
    ]

    private func go(_ f: Feature) {
        MainWindow.show()
        model.feature = f
    }

    /// keyboard-shortcuts.js delete_session: refuse favourites, confirm, delete.
    private func deleteCurrent() {
        guard let s = model.selectedSession else { return }
        if s.isImportant == true { Toast.show("Unfavorite before deleting"); return }
        guard confirm("Delete this chat?", button: "Delete", destructive: true) else { return }
        Task { await sessions.delete([s.id], model: model) }
    }
}
