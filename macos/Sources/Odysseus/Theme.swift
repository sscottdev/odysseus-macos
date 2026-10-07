import AppKit
import CoreText
import Observation
import OdysseusKit
import SwiftUI

/// The resolved look of the active theme (static/js/theme.js `applyColors`): five
/// base colours, the 14 ADV_KEYS overrides (or their web defaults), the derived
/// syntax colours, and the font/density/frosted options. Read it as `theme.palette`.
struct Palette: Equatable {
    /// The hex source this palette was built from.
    var colors: ThemeColors
    var options: ThemeOptions
    var uiScale: Double

    var bg, fg, panel, border, accent: Color
    // ADV_KEYS: the override when set, otherwise theme.js computeAdvancedDefaults.
    var userBubbleBg, aiBubbleBg, bubbleBorder, sidebarBg, brandColor, brandMixTo, hamburgerColor: Color
    var inputBg, inputBorder, sendBg, sendHover, codeBg, codeFg, toggleActive: Color
    /// `--hl-*`: syntax highlighting colours derived from the base colours.
    var syntax: Syntax
    /// The background effect colour (`--bg-effect-color`, else fg).
    var effect: Color

    struct Syntax: Equatable {
        var bg, fg, keyword, string, comment, function, number, builtin, variable, params: Color
    }

    var frosted: Bool { options.frosted }
    var font: ThemeFont { options.font }
    var density: ThemeDensity { options.density }
    /// Light when the background is (deriveSyntaxColors' `bgL >= 50`).
    var isLight: Bool { ThemeMath.hsl(colors.bg).l >= 50 }
    /// Padding multiplier for the density setting (web: .density-* message/list padding).
    var spacing: CGFloat { [.compact: 0.7, .comfortable: 1, .spacious: 1.35][options.density] ?? 1 }

    /// `color-mix(in srgb, var(--fg) N%, transparent)` — the web's fill/hover layers.
    func tint(_ percent: Double) -> Color { fg.opacity(percent / 100) }
    var muted: Color { fg.opacity(0.55) }

    init(colors: ThemeColors, options: ThemeOptions = ThemeOptions(), uiScale: Double = 1) {
        self.colors = colors
        self.options = options
        self.uiScale = uiScale
        let adv = ThemeMath.advancedDefaults(colors).merging(colors.advanced ?? [:]) { $1 }
        func c(_ key: String) -> Color { Color(hex: adv[key] ?? "#000000") }
        bg = Color(hex: colors.bg)
        fg = Color(hex: colors.fg)
        accent = Color(hex: colors.red)
        // Frosted (style.css body.theme-frosted): panels become 32% tinted glass
        // with fg-tinted borders over the window material.
        panel = options.frosted ? Color(hex: colors.panel).opacity(0.32) : Color(hex: colors.panel)
        border = options.frosted ? fg.opacity(0.22) : Color(hex: colors.border)
        userBubbleBg = c("userBubbleBg"); aiBubbleBg = c("aiBubbleBg"); bubbleBorder = c("bubbleBorder")
        sidebarBg = c("sidebarBg"); brandColor = c("brandColor"); brandMixTo = c("brandMixTo")
        hamburgerColor = c("hamburgerColor"); inputBg = c("inputBg"); inputBorder = c("inputBorder")
        sendBg = c("sendBtnBg"); sendHover = c("sendBtnHover"); codeBg = c("codeBg"); codeFg = c("codeFg")
        toggleActive = c("toggleActive")
        if options.frosted {
            aiBubbleBg = aiBubbleBg.opacity(0.32); sidebarBg = sidebarBg.opacity(0.32); inputBg = inputBg.opacity(0.32)
        }
        let s = ThemeMath.syntax(colors)
        syntax = Syntax(bg: Color(hex: s.bg), fg: Color(hex: s.fg), keyword: Color(hex: s.keyword),
                        string: Color(hex: s.string), comment: Color(hex: s.comment), function: Color(hex: s.function),
                        number: Color(hex: s.number), builtin: Color(hex: s.builtin), variable: Color(hex: s.variable),
                        params: Color(hex: s.params))
        effect = Color(hex: options.bgEffectColor ?? colors.fg)
    }

    static let presets: [(name: String, palette: Palette)] = ThemePresets.all.map { ($0.name, Palette(colors: $0.colors)) }
}

/// The active theme, custom themes and UI scale. Cached in UserDefaults for first
/// paint (the web's inline pre-paint script), synced with /api/prefs/theme and
/// /api/prefs/custom-themes in the exact JSON the web writes.
@MainActor @Observable
final class ThemeStore {
    /// The `/api/prefs/theme` value. Every change re-resolves the palette and saves.
    private(set) var saved: SavedTheme
    private(set) var customThemes: [String: CustomTheme]
    /// Web `odysseus-ui-scale` ('100' | '125'): per device, never synced.
    var uiScale: Double {
        didSet { UserDefaults.standard.set(uiScale, forKey: Self.scaleKey); resolve() }
    }
    private(set) var palette: Palette

    var name: String { saved.name }
    var isLight: Bool { palette.isLight }

    @ObservationIgnored private var client: OdysseusClient?
    @ObservationIgnored private var saveTask: Task<Void, Never>?

    private static let themeKey = "themePref", customKey = "customThemes", scaleKey = "uiScale"

    init() {
        let d = UserDefaults.standard
        let cached = d.data(forKey: Self.themeKey).flatMap { try? JSONDecoder().decode(SavedTheme.self, from: $0) }
        // The pre-port app stored just a preset name under "theme".
        let legacy = d.string(forKey: "theme").flatMap { n in ThemePresets.colors(n).map { SavedTheme(name: n, colors: $0, options: .defaults(for: n)) } }
        saved = cached ?? legacy ?? Self.preset("dark")
        customThemes = d.data(forKey: Self.customKey).flatMap { try? JSONDecoder().decode([String: CustomTheme].self, from: $0) } ?? [:]
        let scale = d.object(forKey: Self.scaleKey) as? Double ?? 1
        uiScale = scale
        palette = Palette(colors: (cached ?? legacy ?? Self.preset("dark")).colors)
        resolve()
    }

    static func preset(_ name: String) -> SavedTheme {
        SavedTheme(name: name, colors: ThemePresets.colors(name) ?? ThemePresets.all[0].colors, options: .defaults(for: name))
    }

    // MARK: Changing the theme

    /// theme.js swatch click: preset colours plus that theme's default options,
    /// or a custom theme with its stored options.
    func select(_ name: String) {
        if let ct = customThemes[name] {
            set(SavedTheme(name: name, colors: ct.colors, options: ct.options))
        } else {
            set(Self.preset(name))
        }
    }

    /// Edits the colours. Like theme.js, edits land in the active custom theme
    /// when one is active, otherwise in the transient "custom" slot.
    func setColors(_ colors: ThemeColors) {
        var t = saved
        t.colors = colors
        if customThemes[t.name] != nil {
            customThemes[t.name]?.colors = colors
            pushCustomThemes()
        } else {
            t.name = "custom"
        }
        set(t)
    }

    /// Harmony "Generate": always the transient "custom" slot.
    func applyGenerated(_ colors: ThemeColors) { set(SavedTheme(name: "custom", colors: colors, options: saved.options)) }

    func setOptions(_ edit: (inout ThemeOptions) -> Void) {
        var t = saved
        edit(&t.options)
        set(t)
    }

    func reset() { set(Self.preset("dark")) }

    func set(_ theme: SavedTheme) {
        guard theme != saved else { return }
        saved = theme
        resolve()
        scheduleSave()
    }

    // MARK: Custom themes

    enum SaveError: LocalizedError {
        case emptyName, invalidName, builtIn, limit
        var errorDescription: String? {
            switch self {
            case .emptyName: "Enter a name."
            case .invalidName: "Invalid name."
            case .builtIn: "Cannot overwrite a built-in theme."
            case .limit: "Max \(ThemePresets.maxCustom) custom themes. Delete one first."
            }
        }
    }

    /// theme.js doSave/import: slug the name, store the current look, switch to it.
    func saveCustom(named raw: String, colors: ThemeColors? = nil, options: ThemeOptions? = nil) throws(SaveError) {
        let trimmed = raw.trimmingCharacters(in: .whitespaces)
        guard !trimmed.isEmpty else { throw .emptyName }
        let slug = ThemePresets.slug(trimmed)
        guard !slug.isEmpty else { throw .invalidName }
        guard ThemePresets.colors(slug) == nil else { throw .builtIn }
        guard customThemes[slug] != nil || customThemes.count < ThemePresets.maxCustom else { throw .limit }
        let entry = CustomTheme(colors: colors ?? saved.colors, options: options ?? saved.options)
        customThemes[slug] = entry
        pushCustomThemes()
        set(SavedTheme(name: slug, colors: entry.colors, options: entry.options))
    }

    func deleteCustom(_ name: String) {
        customThemes[name] = nil
        pushCustomThemes()
    }

    // MARK: Sync

    /// Pulls both prefs. The server is the shared store, so its theme wins over
    /// the local cache; server custom themes are merged over local ones.
    func sync(client: OdysseusClient) async {
        self.client = client
        guard saveTask == nil else { return }  // a local edit is still on its way up
        if let server = try? await client.themePref(), saveTask == nil, server != saved {
            saved = server
            resolve()
        }
        if let server = try? await client.customThemes() {
            customThemes.merge(server) { $1 }
            cacheCustomThemes()
        }
    }

    private func scheduleSave() {
        if let data = try? JSONEncoder().encode(saved) { UserDefaults.standard.set(data, forKey: Self.themeKey) }
        saveTask?.cancel()
        // Debounced: ColorPicker drags emit a value per frame.
        saveTask = Task { [weak self] in
            try? await Task.sleep(for: .milliseconds(400))
            guard let self, !Task.isCancelled else { return }
            if let client { try? await client.setThemePref(saved) }
            if !Task.isCancelled { saveTask = nil }
        }
    }

    private func pushCustomThemes() {
        cacheCustomThemes()
        let themes = customThemes
        if let client { Task { try? await client.setCustomThemes(themes) } }
    }

    private func cacheCustomThemes() {
        if let data = try? JSONEncoder().encode(customThemes) { UserDefaults.standard.set(data, forKey: Self.customKey) }
    }

    /// Re-resolve once custom fonts have registered (CustomFonts.load).
    func fontsChanged() { resolve() }

    private func resolve() {
        OdyFont.choice = saved.options.font
        OdyFont.customFamily = saved.options.customFont.flatMap { CustomFonts.shared.families[$0] }
        // style.css density root font-size: compact 13px, comfortable 14px, spacious 16px.
        OdyFont.scale = uiScale * [.compact: 13.0 / 14, .comfortable: 1, .spacious: 16.0 / 14][saved.options.density]!
        palette = Palette(colors: saved.colors, options: saved.options, uiScale: uiScale)
    }
}

// MARK: - Type

enum OdyFont {
    /// The theme's font choice and text scale (density × UI scale). Set by ThemeStore
    /// on the main actor; read by `Font.ody` while views render.
    nonisolated(unsafe) static var choice: ThemeFont = .mono
    nonisolated(unsafe) static var scale: Double = 1
    /// A registered custom family (Theme → Font); wins over `choice`.
    nonisolated(unsafe) static var customFamily: String?

    /// Registers the web app's bundled fonts (Fira Code, Inter, OpenDyslexic).
    /// CoreText reads .woff2 directly, so the files in static/fonts are used as they are.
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
    /// The UI font: Fira Code by default, or the theme's font choice (theme.js FONT_MAP),
    /// scaled by density and the UI text size. Sizes follow the web's dense scale (9–14px).
    static func ody(_ size: CGFloat, _ weight: Font.Weight = .regular) -> Font {
        let s = size * OdyFont.scale
        if let family = OdyFont.customFamily { return .custom(family, size: s).weight(weight) }
        return switch OdyFont.choice {
        case .mono: .custom("Fira Code", size: s).weight(weight)
        case .sans: .system(size: s, weight: weight)
        case .serif: .custom("Georgia", size: s).weight(weight)
        case .opendyslexic: .custom("OpenDyslexic", size: s).weight(weight)
        }
    }
    /// Inter, used by the web app's window chrome.
    static func odySans(_ size: CGFloat, _ weight: Font.Weight = .regular) -> Font {
        .custom("Inter", size: size * OdyFont.scale).weight(weight)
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
    public init(stringLiteral hex: String) { self.init(hex: hex) }

    /// "#rgb" or "#rrggbb"; black when unparseable.
    init(hex: String) {
        let c = ThemeMath.rgb(hex) ?? (0, 0, 0)
        self.init(.sRGB, red: Double(c.r) / 255, green: Double(c.g) / 255, blue: Double(c.b) / 255)
    }

    /// "#rrggbb" in sRGB, for writing picker values back to the theme JSON.
    var hex: String {
        let c = NSColor(self).usingColorSpace(.sRGB) ?? .black
        return ThemeMath.hex(r: Int((c.redComponent * 255).rounded()), g: Int((c.greenComponent * 255).rounded()),
                             b: Int((c.blueComponent * 255).rounded()))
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
