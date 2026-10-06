import SwiftUI

/// Help → Keyboard Shortcuts: the web's shortcut list (Settings → Shortcuts categories)
/// with the keys this app actually binds.
struct ShortcutsSheet: View {
    @Environment(ThemeStore.self) private var theme
    @Environment(\.dismiss) private var dismiss
    private var keys = Shortcuts.shared

    /// Chat-composer actions the web binds that the native chat handles itself.
    static let unbound: Set<String> = ["focus_input", "tts"]
    static let extras: [(String, String, String)] = [
        ("Quick chat (anywhere)", "bolt.horizontal", "alt+space"),
        ("Keyboard shortcuts", "keyboard", "ctrl+/"),
    ]

    var body: some View {
        let p = theme.palette
        FeatureScreen("Keyboard Shortcuts", symbol: "keyboard") {
            OdyIconButton(symbol: "xmark", label: "Close") { dismiss() }
        } content: {
            ScrollView {
                // Two columns, filled top-down so short panels don't leave gaps.
                let cats = ShortcutsPane.categories
                HStack(alignment: .top, spacing: 14) {
                    VStack(spacing: 14) { ForEach(cats.filter { $0.0 != "Open Tools" }, id: \.0) { panel($0.0, $0.1) } }
                    VStack(spacing: 14) {
                        ForEach(cats.filter { $0.0 == "Open Tools" }, id: \.0) { panel($0.0, $0.1) }
                        OdyPanel(padding: 12) {
                            SectionHeader("Mac")
                            ForEach(Self.extras, id: \.0) { row($0.0, $0.1, $0.2) }
                        }
                    }
                }
                .padding(16)
                Text("Rebind keys in Settings → Shortcuts.").font(.ody(10)).foregroundStyle(p.muted).padding(.bottom, 12)
            }
        }
        .frame(width: 640, height: 560)
        .background(p.bg)
    }

    private func panel(_ name: String, _ actions: [String]) -> some View {
        OdyPanel(padding: 12) {
            SectionHeader(name)
            ForEach(actions, id: \.self) { a in
                let (label, symbol) = ShortcutsPane.labels[a] ?? (a, "keyboard")
                row(label, symbol, Self.unbound.contains(a) ? "" : keys.combo(a))
            }
        }
    }

    private func row(_ label: String, _ symbol: String, _ combo: String) -> some View {
        let p = theme.palette
        return HStack(spacing: 8) {
            Image(systemName: symbol).font(.system(size: 11)).foregroundStyle(p.muted).frame(width: 16)
                .accessibilityHidden(true)
            Text(label).font(.ody(11))
            Spacer()
            Text(combo.isEmpty ? "—" : Shortcuts.glyphs(combo))
                .font(.ody(11, .medium)).foregroundStyle(combo.isEmpty ? p.muted : p.fg)
                .padding(.horizontal, 6).padding(.vertical, 2)
                .background(p.tint(6), in: .rect(cornerRadius: 4))
                .overlay(RoundedRectangle(cornerRadius: 4).stroke(p.border))
        }
        .accessibilityElement(children: .combine)
        .accessibilityLabel(combo.isEmpty ? "\(label), no shortcut" : "\(label), \(Shortcuts.glyphs(combo))")
    }
}
