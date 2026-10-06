import SwiftUI
import Testing
@testable import Odysseus

@MainActor struct ShortcutsTests {
    @Test func parsesWebCombos() {
        #expect(Shortcuts.shortcut("ctrl+alt+n") == KeyboardShortcut("n", modifiers: [.command, .option]))
        #expect(Shortcuts.shortcut("ctrl+k") == KeyboardShortcut("k", modifiers: .command))
        #expect(Shortcuts.shortcut("alt+shift+t") == KeyboardShortcut("t", modifiers: [.option, .shift]))
        #expect(Shortcuts.shortcut("ctrl+,") == KeyboardShortcut(",", modifiers: .command))
        #expect(Shortcuts.shortcut("escape") == nil)  // never steal bare Esc
        #expect(Shortcuts.shortcut("") == nil)
        #expect(Shortcuts.shortcut("hyper+x") == nil)
        #expect(Shortcuts.glyphs("ctrl+alt+c") == "⌘⌥C")
    }

    @Test func macDefaultsUntilRebound() {
        let d = ShortcutsPane.defaults
        #expect(Shortcuts.combo("new_session", keybinds: d) == "ctrl+n")
        #expect(Shortcuts.combo("cancel", keybinds: d) == "ctrl+.")
        #expect(Shortcuts.combo("search", keybinds: d) == "ctrl+k")
        var kb = d
        kb["new_session"] = "ctrl+shift+m"
        kb["settings"] = "ctrl+alt+s"
        kb["cancel"] = "ctrl+shift+x"
        #expect(Shortcuts.combo("new_session", keybinds: kb) == "ctrl+shift+m")
        #expect(Shortcuts.combo("settings", keybinds: kb) == "ctrl+alt+s")
        #expect(Shortcuts.combo("cancel", keybinds: kb) == "ctrl+shift+x")
        // focus_input keeps ⌘/; the help sheet moved to ⌘? so they no longer collide.
        #expect(Shortcuts.combo("focus_input", keybinds: d) == "ctrl+/")
    }

    @Test func censorMatchesWebPatterns() {
        #expect(Censor.isSensitive("mail me at a.b@example.com"))
        #expect(Censor.isSensitive("key sk-abcdefghijklmnopqrstuvwx"))
        #expect(Censor.isSensitive("password: hunter22"))
        #expect(Censor.isSensitive("Authorization: Bearer abcdefghijklmnopqrstuvwxyz"))
        #expect(Censor.isSensitive("host 192.168.1.20:8080"))
        #expect(!Censor.isSensitive("The capital of France is Paris."))
    }
}
