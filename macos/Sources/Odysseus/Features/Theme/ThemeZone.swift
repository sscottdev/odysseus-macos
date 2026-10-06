import Observation
import SwiftUI

/// Colour-zone highlight (theme.js:1360-1460): hovering a colour row outlines, with a dashed
/// pulsing box, the parts of the UI that colour paints. The chat isn't on screen while Theme
/// is open, so the Customize tab carries a live preview; the real sidebar is marked too.
@MainActor @Observable
final class ThemeZone {
    static let shared = ThemeZone()
    /// The hovered colour key: a ThemeColors field ("bg", "red", …) or an ADV_KEYS key.
    var key: String?
}

extension View {
    /// Outlines this view while a colour that paints it is hovered.
    func themeZone(_ keys: Set<String>) -> some View { modifier(ThemeZoneMark(keys: keys)) }
}

private struct ThemeZoneMark: ViewModifier {
    @Environment(ThemeStore.self) private var theme
    let keys: Set<String>

    func body(content: Content) -> some View {
        content.overlay {
            if let key = ThemeZone.shared.key, keys.contains(key) {
                RoundedRectangle(cornerRadius: 6)
                    .stroke(theme.palette.accent, style: StrokeStyle(lineWidth: 2, dash: [5, 4]))
                    .padding(-2)
                    .phaseAnimator([0.35, 1]) { v, phase in v.opacity(phase) } animation: { _ in .easeInOut(duration: 0.6) }
                    .allowsHitTesting(false)
            }
        }
    }
}

/// A miniature of the app in the current palette (sidebar, bubbles, code, composer), each part
/// tagged with the colours from theme.js `_THEME_ZONE_MAP`.
struct ThemePreview: View {
    @Environment(ThemeStore.self) private var theme

    var body: some View {
        let p = theme.palette
        HStack(spacing: 0) {
            VStack(alignment: .leading, spacing: 8) {
                HStack(spacing: 6) {
                    Image(systemName: "line.3.horizontal").foregroundStyle(p.hamburgerColor).themeZone(["hamburgerColor"])
                    Text("Odysseus").font(.ody(12, .semibold)).foregroundStyle(p.brandColor).themeZone(["brandColor"])
                }
                ForEach(["Chat", "Notes", "Theme"], id: \.self) { t in
                    Text(t).font(.ody(10)).foregroundStyle(p.fg.opacity(0.8))
                }
                Spacer()
            }
            .padding(10)
            .frame(width: 110)
            .background(p.sidebarBg)
            .overlay(alignment: .trailing) { Rectangle().fill(p.border).frame(width: 1) }
            .themeZone(["panel", "sidebarBg", "border"])

            VStack(spacing: 8) {
                Text("How do I list files?").font(.ody(10)).padding(8)
                    .background(p.userBubbleBg, in: .rect(cornerRadius: 10))
                    .overlay(RoundedRectangle(cornerRadius: 10).stroke(p.bubbleBorder))
                    .frame(maxWidth: .infinity, alignment: .trailing)
                    .themeZone(["userBubbleBg", "bubbleBorder", "fg", "border"])
                VStack(alignment: .leading, spacing: 6) {
                    Text("Use ls:").font(.ody(10))
                    Text("ls -la ~/projects").font(.ody(10)).foregroundStyle(p.codeFg).padding(6)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .background(p.codeBg, in: .rect(cornerRadius: 6))
                        .themeZone(["codeBg", "codeFg"])
                }
                .padding(8)
                .background(p.aiBubbleBg, in: .rect(cornerRadius: 10))
                .overlay(RoundedRectangle(cornerRadius: 10).stroke(p.bubbleBorder))
                .themeZone(["aiBubbleBg", "bubbleBorder", "fg", "border"])
                Spacer(minLength: 0)
                HStack(spacing: 6) {
                    Capsule().fill(p.toggleActive).frame(width: 26, height: 14).themeZone(["toggleActive"])
                    Text("Message…").font(.ody(10)).foregroundStyle(p.muted)
                    Spacer()
                    Image(systemName: "arrow.up").font(.system(size: 9, weight: .bold)).foregroundStyle(.white)
                        .frame(width: 20, height: 20).background(p.sendBg, in: .circle)
                        .themeZone(["red", "sendBtnBg", "sendBtnHover"])
                }
                .padding(6)
                .background(p.inputBg, in: .rect(cornerRadius: 10))
                .overlay(RoundedRectangle(cornerRadius: 10).stroke(p.inputBorder))
                .themeZone(["inputBg", "inputBorder", "fg", "border"])
            }
            .padding(10)
            .frame(maxWidth: .infinity)
            .background(p.bg)
            .themeZone(["bg", "bgEffectColor"])
        }
        .frame(height: 190)
        .clipShape(.rect(cornerRadius: 10))
        .overlay(RoundedRectangle(cornerRadius: 10).stroke(p.border))
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("Theme preview")
    }
}
