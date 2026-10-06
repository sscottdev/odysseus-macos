import AppKit
import CoreText
import Observation
import SwiftUI

/// The web app's theme model (static/js/theme.js): five editable base colours,
/// everything else mixed from them. Presets are copied from THEMES there.
struct Palette: Equatable {
    var bg, fg, panel, border, accent: Color
    // Per-theme overrides (theme.js `advanced`); nil = derived like the web's defaults.
    var userBubble: Color? = nil
    var aiBubble: Color? = nil
    var input: Color? = nil
    var sendButton: Color? = nil
    var brand: Color? = nil

    /// `color-mix(in srgb, var(--fg) N%, transparent)` — the web's fill/hover layers.
    func tint(_ percent: Double) -> Color { fg.opacity(percent / 100) }
    var muted: Color { fg.opacity(0.55) }
    var userBubbleBg: Color { userBubble ?? Color.mix(fg, bg, 0.08) }
    var aiBubbleBg: Color { aiBubble ?? panel }
    var inputBg: Color { input ?? panel }
    var sendBg: Color { sendButton ?? accent }
    var brandColor: Color { brand ?? accent }
    /// One Dark code background (`--hl-bg`), darkened from bg for light themes too.
    var codeBg: Color { Color.mix(.black, bg, 0.25) }

    static let presets: [(name: String, palette: Palette)] = [
        ("dark", .init(bg: "#282c34", fg: "#9cdef2", panel: "#111111", border: "#355a66", accent: "#e06c75")),
        ("light", .init(bg: "#f0ebe3", fg: "#5a5248", panel: "#faf6f0", border: "#d4cdc2", accent: "#c47d5a")),
        ("midnight", .init(bg: "#0d1117", fg: "#c9d1d9", panel: "#161b22", border: "#30363d", accent: "#f85149")),
        ("paper", .init(bg: "#faf8f5", fg: "#3b3836", panel: "#ffffff", border: "#d5d0c8", accent: "#c5ac4a")),
        ("cyberpunk", .init(bg: "#0a0a0f", fg: "#0ff0fc", panel: "#12101a", border: "#9b30ff", accent: "#e040fb")),
        ("retrowave", .init(bg: "#1a1a2e", fg: "#e94560", panel: "#16213e", border: "#533483", accent: "#e94560")),
        ("forest", .init(bg: "#1b2a1b", fg: "#a8d5a2", panel: "#142414", border: "#3d6b3d", accent: "#7cb871")),
        ("ocean", .init(bg: "#0b1a2c", fg: "#64d2ff", panel: "#091422", border: "#1e5074", accent: "#4facfe")),
        ("ume", .init(bg: "#2b1b2e", fg: "#f5c2e7", panel: "#1e1420", border: "#6c4675", accent: "#f5a0c0")),
        ("copper", .init(bg: "#1c1410", fg: "#e8c39e", panel: "#140f0a", border: "#7a5533", accent: "#d4764e")),
        ("terminal", .init(bg: "#000000", fg: "#00ff41", panel: "#0a0a0a", border: "#003b00", accent: "#00ff41")),
        ("organs", .init(bg: "#0a0406", fg: "#efe1c8", panel: "#15080a", border: "#3a1519", accent: "#c83240")),
        ("lavender", .init(bg: "#f3eef8", fg: "#3d3551", panel: "#faf7ff", border: "#cec3de", accent: "#9b6dcc")),
        ("gpt", .init(bg: "#212121", fg: "#ececec", panel: "#171717", border: "#424242", accent: "#949494",
                      userBubble: "#2f2f2f", aiBubble: "#171717", input: "#2f2f2f",
                      sendButton: "#949494", brand: "#ffffff")),
        ("claude", .init(bg: "#262624", fg: "#f5f4f0", panel: "#30302e", border: "#4a4a47", accent: "#c6613f")),
        ("cute", .init(bg: "#fff0f5", fg: "#d4608a", panel: "#fff8fa", border: "#f0c0d0", accent: "#ff6b9d")),
    ]
}

/// The selected theme, kept per Mac. ponytail: local only; sync with /api/prefs/theme
/// (same JSON as the web) when the native settings screen lands.
@MainActor @Observable
final class ThemeStore {
    var name: String {
        didSet { UserDefaults.standard.set(name, forKey: "theme") }
    }
    var palette: Palette { Palette.presets.first { $0.name == name }?.palette ?? Palette.presets[0].palette }
    var isLight: Bool { ["light", "paper", "lavender", "cute"].contains(name) }

    init() { name = UserDefaults.standard.string(forKey: "theme") ?? "dark" }
}

// MARK: - Type

enum OdyFont {
    /// Registers the web app's bundled fonts (Fira Code, Inter). CoreText reads
    /// .woff2 directly, so the files in static/fonts are used as they are.
    static func register() {
        let fileDir = URL(filePath: #filePath).deletingLastPathComponent()
        let candidates = [
            Bundle.main.resourceURL?.appending(path: "app/static/fonts"),
            fileDir.appending(path: "../../../static/fonts").standardized,  // dev checkout
        ]
        guard let dir = candidates.compactMap({ $0 }).first(where: { FileManager.default.fileExists(atPath: $0.path) }),
              let files = try? FileManager.default.contentsOfDirectory(at: dir, includingPropertiesForKeys: nil)
        else { return }
        for url in files where url.pathExtension == "woff2" {
            CTFontManagerRegisterFontsForURL(url as CFURL, .process, nil)
        }
    }
}

extension Font {
    /// Fira Code, the web app's default UI font. Sizes follow its dense scale (9–14px).
    static func ody(_ size: CGFloat, _ weight: Font.Weight = .regular) -> Font {
        .custom("Fira Code", size: size).weight(weight)
    }
    /// Inter, used by the web app's window chrome.
    static func odySans(_ size: CGFloat, _ weight: Font.Weight = .regular) -> Font {
        .custom("Inter", size: size).weight(weight)
    }
}

/// The web's motion: 0.15s standard, and the `cubic-bezier(0.34,1.56,0.64,1)` overshoot spring.
enum Motion {
    static let fast = Animation.easeOut(duration: 0.15)
    static let spring = Animation.spring(duration: 0.3, bounce: 0.35)
}

// MARK: - Colour helpers

extension Color: @retroactive ExpressibleByStringLiteral {
    /// "#rrggbb"
    public init(stringLiteral hex: String) {
        let v = UInt32(hex.dropFirst(), radix: 16) ?? 0
        self.init(.sRGB, red: Double(v >> 16 & 0xff) / 255, green: Double(v >> 8 & 0xff) / 255,
                  blue: Double(v & 0xff) / 255)
    }

    /// `color-mix(in srgb, a t, b)`: `t` of `a` over `b`, opaque.
    static func mix(_ a: Color, _ b: Color, _ t: Double) -> Color {
        let ca = NSColor(a).usingColorSpace(.sRGB) ?? .black
        let cb = NSColor(b).usingColorSpace(.sRGB) ?? .black
        func m(_ x: CGFloat, _ y: CGFloat) -> Double { Double(x) * t + Double(y) * (1 - t) }
        return Color(.sRGB, red: m(ca.redComponent, cb.redComponent),
                     green: m(ca.greenComponent, cb.greenComponent), blue: m(ca.blueComponent, cb.blueComponent))
    }
}
