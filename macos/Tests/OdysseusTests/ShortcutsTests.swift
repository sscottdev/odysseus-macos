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

    @Test func nativeOverridesWin() {
        #expect(Shortcuts.shared.combo("new_session") == "ctrl+n")
        #expect(Shortcuts.shared.combo("search") == "ctrl+k")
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
