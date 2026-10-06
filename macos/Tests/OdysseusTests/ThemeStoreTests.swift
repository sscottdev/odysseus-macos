import OdysseusKit
import SwiftUI
import Testing
@testable import Odysseus

/// ThemeStore follows theme.js's editing rules (no server here: client is nil).
@MainActor @Suite(.serialized) struct ThemeStoreTests {
    private func freshStore() -> ThemeStore {
        let store = ThemeStore()
        for name in store.customThemes.keys { store.deleteCustom(name) }
        store.reset()
        return store
    }

    @Test func presetAppliesItsDefaults() {
        let store = freshStore()
        store.select("lavender")
        #expect(store.saved.options.frosted && store.saved.options.bgPattern == .none)
        #expect(store.palette.frosted && store.isLight)
        store.select("terminal")
        #expect(store.saved.options.bgPattern == .perlinFlow && store.saved.options.bgEffectIntensity == 0.8)
        #expect(!store.isLight)
    }

    @Test func editingAPresetMovesToCustomSlot() {
        let store = freshStore()
        var c = store.saved.colors
        c.red = "#00ff00"
        store.setColors(c)
        #expect(store.name == "custom")
        #expect(store.palette.sendBg == Color(hex: "#00ff00"))  // untouched overrides follow the accent
    }

    @Test func customThemeSaveRulesAndEdits() throws {
        let store = freshStore()
        #expect(throws: ThemeStore.SaveError.builtIn) { try store.saveCustom(named: "Light") }
        #expect(throws: ThemeStore.SaveError.emptyName) { try store.saveCustom(named: "  ") }
        #expect(throws: ThemeStore.SaveError.invalidName) { try store.saveCustom(named: "!!!") }
        try store.saveCustom(named: "My Theme")
        #expect(store.name == "my-theme" && store.customThemes["my-theme"] != nil)

        // Edits to the active custom theme land in it, not in "custom".
        var c = store.saved.colors
        c.advanced = ["codeBg": "#123456"]
        store.setColors(c)
        #expect(store.name == "my-theme")
        #expect(store.customThemes["my-theme"]?.colors.advanced == ["codeBg": "#123456"])
        #expect(store.palette.codeBg == Color(hex: "#123456"))

        for i in 1..<ThemePresets.maxCustom { try store.saveCustom(named: "t\(i)") }
        #expect(throws: ThemeStore.SaveError.limit) { try store.saveCustom(named: "one-too-many") }
        try store.saveCustom(named: "t1")  // overwriting is still allowed at the limit
        for name in store.customThemes.keys { store.deleteCustom(name) }
    }
}
