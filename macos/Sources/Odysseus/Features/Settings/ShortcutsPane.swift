import AppKit
import OdysseusKit
import SwiftUI

/// Settings → Shortcuts (settings.js 1649-1950): rebindable keybinds saved to the
/// `keybinds` setting. Click a shortcut, press keys, Enter or ✓ to save, Escape to cancel.
struct ShortcutsPane: View {
    @Environment(ThemeStore.self) private var theme
    let store: SettingsStore
    @State private var keybinds: [String: String] = [:]
    @State private var listening: String?
    @State private var pending: String?
    @State private var monitor: Any?
    @State private var status = Status()

    static let defaults: [String: String] = [
        "search": "ctrl+k", "toggle_sidebar": "ctrl+b", "new_session": "ctrl+alt+n",
        "fav_session": "ctrl+alt+f", "delete_session": "ctrl+alt+d", "cancel": "escape",
        "tts": "alt+shift+t", "incognito": "ctrl+alt+i", "settings": "ctrl+,", "focus_input": "ctrl+/",
        "open_calendar": "ctrl+alt+c", "open_compare": "", "open_cookbook": "", "open_research": "",
        "open_gallery": "", "open_library": "", "open_memory": "", "open_notes": "", "open_tasks": "", "open_theme": "",
    ]

    static let labels: [String: (String, String)] = [
        "search": ("Search conversations", "magnifyingglass"), "toggle_sidebar": ("Toggle sidebar", "sidebar.left"),
        "new_session": ("New session", "plus"), "fav_session": ("Favorite session", "bookmark"),
        "delete_session": ("Delete session", "trash"), "cancel": ("Cancel / close", "xmark"),
        "tts": ("Play/stop TTS", "speaker.wave.2"), "incognito": ("Toggle incognito", "eye.slash"),
        "settings": ("Toggle Window", "gearshape"), "focus_input": ("Focus chat input", "text.bubble"),
        "open_calendar": ("Open Calendar", "calendar"), "open_compare": ("Open Compare", "rectangle.split.2x1"),
        "open_cookbook": ("Open Cookbook", "book"), "open_research": ("Open Deep Research", "doc.text.magnifyingglass"),
        "open_gallery": ("Open Gallery", "photo"), "open_library": ("Open Library", "doc"),
        "open_memory": ("Open Memory", "brain"), "open_notes": ("Open Notes", "note.text"),
        "open_tasks": ("Open Tasks", "checklist"), "open_theme": ("Open Theme", "paintpalette"),
    ]

    static let categories: [(String, [String])] = [
        ("Navigation", ["search", "toggle_sidebar", "focus_input", "settings"]),
        ("Sessions", ["new_session", "fav_session", "delete_session"]),
        ("Tools", ["incognito", "tts", "cancel"]),
        ("Open Tools", ["open_calendar", "open_compare", "open_cookbook", "open_research", "open_gallery",
                        "open_library", "open_memory", "open_notes", "open_tasks", "open_theme"]),
    ]

    var body: some View {
        SettingsCard("Keyboard Shortcuts", subtitle: "Click a shortcut to rebind. Press Escape to cancel.") {
            OdyIconButton(symbol: "arrow.counterclockwise", label: "Reset shortcuts to defaults") {
                keybinds = Self.defaults
                save("Shortcuts reset to defaults")
            }
        } content: {
            StatusLine(status)
            let conflicts = Self.conflicts(keybinds)
            ForEach(Self.categories, id: \.0) { name, actions in
                SectionHeader(name).padding(.top, 6)
                ForEach(actions, id: \.self) { action in row(action, conflict: conflicts.contains(action)) }
            }
        }
        .onAppear {
            var kb = Self.defaults
            if case let .object(saved)? = store.settings["keybinds"] {
                for (k, v) in saved { if let s = v.stringValue { kb[k] = s } }
            }
            keybinds = kb
        }
        .onDisappear(perform: stopListening)
    }

    private func row(_ action: String, conflict: Bool) -> some View {
        let p = theme.palette
        let combo = keybinds[action] ?? ""
        let custom = combo != (Self.defaults[action] ?? "")
        let isListening = listening == action
        let (label, symbol) = Self.labels[action] ?? (action, "keyboard")
        return HStack(spacing: 8) {
            Image(systemName: symbol).font(.system(size: 11)).foregroundStyle(p.muted).frame(width: 16)
            Text(label).font(.ody(12))
            if conflict && !combo.isEmpty {
                Text("!").font(.ody(11, .bold)).foregroundStyle(p.accent).help("Duplicate shortcut")
            }
            Spacer()
            if isListening {
                Text(pending == nil ? "press a key" : "↵ Enter to save").font(.ody(10)).foregroundStyle(p.muted)
            }
            Button { startListening(action) } label: {
                Group {
                    if isListening && pending == nil {
                        Text("Press keys...").font(.ody(11)).foregroundStyle(p.accent)
                    } else if let shown = isListening ? pending : (combo.isEmpty ? nil : combo) {
                        KeyCaps(combo: shown)
                    } else {
                        Text("Set").font(.ody(11)).foregroundStyle(p.muted)
                    }
                }
                .padding(.horizontal, 6).padding(.vertical, 3)
                .background(isListening ? p.accent.opacity(0.12) : p.tint(5), in: .rect(cornerRadius: 6))
                .overlay(RoundedRectangle(cornerRadius: 6).stroke(isListening ? p.accent : p.border.opacity(0.6)))
            }
            .buttonStyle(.plain)
            .help("Click to rebind")
            .accessibilityLabel("Rebind \(label)")
            Group {
                if isListening {
                    OdyIconButton(symbol: "checkmark", label: "Confirm", tinted: true) { commit() }
                } else if custom {
                    OdyIconButton(symbol: "arrow.counterclockwise", label: "Reset to default") {
                        keybinds[action] = Self.defaults[action] ?? ""
                        save("Shortcut saved")
                    }
                } else {
                    Color.clear
                }
            }
            .frame(width: 26, height: 26)
        }
        .padding(.vertical, 2)
    }

    static func conflicts(_ kb: [String: String]) -> Set<String> {
        var byCombo: [String: [String]] = [:]
        for (action, combo) in kb where !combo.isEmpty { byCombo[combo, default: []].append(action) }
        return Set(byCombo.values.filter { $0.count > 1 }.flatMap { $0 })
    }

    /// settings.js _comboFromEvent: ⌘ and ⌃ both record as "ctrl", ⌥ as "alt".
    static func combo(_ e: NSEvent) -> String? {
        var parts: [String] = []
        let f = e.modifierFlags
        if f.contains(.control) || f.contains(.command) { parts.append("ctrl") }
        if f.contains(.option) { parts.append("alt") }
        if f.contains(.shift) { parts.append("shift") }
        let key: String
        switch e.keyCode {
        case 53: key = "escape"
        case 49: key = "space"
        case 126: key = "arrowup"
        case 125: key = "arrowdown"
        case 123: key = "arrowleft"
        case 124: key = "arrowright"
        default:
            guard let c = e.charactersIgnoringModifiers?.lowercased(), !c.isEmpty else { return nil }
            key = c
        }
        return (parts + [key]).joined(separator: "+")
    }

    private func startListening(_ action: String) {
        stopListening()
        listening = action
        pending = nil
        monitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { e in
            MainActor.assumeIsolated { handle(e) }
            return nil
        }
    }

    private func handle(_ e: NSEvent) {
        if e.keyCode == 53 { stopListening(); return }              // Escape cancels
        if e.keyCode == 36, pending != nil { commit(); return }     // Enter saves
        if let c = Self.combo(e) { pending = c }
    }

    private func commit() {
        if let action = listening, let pending { keybinds[action] = pending; save("Shortcut saved") }
        stopListening()
    }

    private func stopListening() {
        if let monitor { NSEvent.removeMonitor(monitor) }
        monitor = nil
        listening = nil
        pending = nil
    }

    private func save(_ message: String) {
        let kb = keybinds
        Task {
            let err = await store.save(["keybinds": .object(kb.mapValues(JSONValue.string))])
            if err == nil { Shortcuts.shared.apply(kb) }
            status = err.map { .error($0) } ?? .ok(message)
        }
    }
}

/// "ctrl+alt+n" → [Ctrl][Alt][N] (settings.js _formatKeyCaps).
struct KeyCaps: View {
    @Environment(ThemeStore.self) private var theme
    let combo: String

    var body: some View {
        HStack(spacing: 3) {
            ForEach(Array(combo.split(separator: "+", omittingEmptySubsequences: false).enumerated()), id: \.offset) { _, part in
                Text(Self.label(String(part)))
                    .font(.ody(10, .medium))
                    .padding(.horizontal, 5).padding(.vertical, 1)
                    .background(theme.palette.bg, in: .rect(cornerRadius: 4))
                    .overlay(RoundedRectangle(cornerRadius: 4).stroke(theme.palette.border))
            }
        }
    }

    static func label(_ p: String) -> String {
        switch p {
        case "ctrl": "Ctrl"
        case "alt": "Alt"
        case "shift": "Shift"
        case "meta": "Cmd"
        case "escape": "Esc"
        case "space": "Space"
        case "": "+"
        default: p.prefix(1).uppercased() + p.dropFirst()
        }
    }
}
