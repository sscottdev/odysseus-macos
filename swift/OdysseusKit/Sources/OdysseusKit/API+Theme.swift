import Foundation

// The web theme model (static/js/theme.js) and its sync routes
// (routes/prefs_routes.py: GET/PUT /api/prefs/{key} with `{"value": …}`).
// JSON keys stay camelCase exactly as the web writes them, so these requests
// bypass the snake_case helpers in API.swift.

/// The five base colours plus optional per-key overrides (theme.js `ADV_KEYS`).
/// `red` is the web's name for the accent.
public struct ThemeColors: Codable, Sendable, Hashable {
    public var bg, fg, panel, border, red: String
    public var advanced: [String: String]?

    public init(bg: String, fg: String, panel: String, border: String, red: String,
                advanced: [String: String]? = nil) {
        (self.bg, self.fg, self.panel, self.border, self.red, self.advanced) = (bg, fg, panel, border, red, advanced)
    }

    /// Only the colour keys: the web sometimes stores a custom theme's options
    /// inside `colors`; those are ignored on decode and never written back.
    enum CodingKeys: String, CodingKey { case bg, fg, panel, border, red, advanced }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        bg = try c.decode(String.self, forKey: .bg)
        fg = try c.decode(String.self, forKey: .fg)
        panel = try c.decode(String.self, forKey: .panel)
        border = try c.decode(String.self, forKey: .border)
        red = try c.decodeIfPresent(String.self, forKey: .red) ?? "#e06c75"
        let adv = try? c.decodeIfPresent([String: String].self, forKey: .advanced)
        advanced = adv?.isEmpty == false ? adv : nil
    }
}

public enum ThemeFont: String, Codable, Sendable, CaseIterable { case mono, sans, serif, opendyslexic }
public enum ThemeDensity: String, Codable, Sendable, CaseIterable { case compact, comfortable, spacious }
public enum ThemePattern: String, Codable, Sendable, CaseIterable {
    case none, dots, synapse, rain, constellations, perlinFlow = "perlin-flow", petals, sparkles, embers
    /// Patterns where intensity/size do nothing (theme.js `_STATIC_PATTERNS`).
    public var isStatic: Bool { self == .none || self == .dots }
}

/// Everything besides colours that a theme carries, fully resolved.
public struct ThemeOptions: Sendable, Hashable {
    public var font: ThemeFont = .mono
    /// A family from /api/fonts/custom (theme.js stores its name in `font`); wins over `font`.
    public var customFont: String?
    public var density: ThemeDensity = .comfortable
    public var bgPattern: ThemePattern = .none
    /// nil = follow the text colour.
    public var bgEffectColor: String?
    public var bgEffectIntensity: Double = 1
    public var bgEffectSize: Double = 1
    public var frosted = false
    public init() {}
}

/// `/api/prefs/theme` — what theme.js `save()` writes: defaults are omitted.
public struct SavedTheme: Codable, Sendable, Hashable {
    public var name: String
    public var colors: ThemeColors
    public var options: ThemeOptions

    public init(name: String, colors: ThemeColors, options: ThemeOptions = ThemeOptions()) {
        (self.name, self.colors, self.options) = (name, colors, options)
    }

    enum CodingKeys: String, CodingKey {
        case name, colors, font, density, bgPattern, bgEffectColor, bgEffectIntensity, bgEffectSize, frosted
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        var name = try c.decodeIfPresent(String.self, forKey: .name) ?? "custom"
        // theme.js getSaved() migrations.
        if name == "chatgpt" { name = "gpt" }
        if name == "sakura" { name = "ume" }
        self.name = name
        colors = try c.decode(ThemeColors.self, forKey: .colors)
        options = try ThemeOptions.decode(c, name: name)
    }

    public func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        try c.encode(name, forKey: .name)
        try c.encode(colors, forKey: .colors)
        let o = options
        if let custom = o.customFont { try c.encode(custom, forKey: .font) } else if o.font != .mono { try c.encode(o.font, forKey: .font) }
        if o.density != .comfortable { try c.encode(o.density, forKey: .density) }
        if o.bgPattern != .none { try c.encode(o.bgPattern, forKey: .bgPattern) }
        if let ec = o.bgEffectColor, !ec.isEmpty { try c.encode(ec, forKey: .bgEffectColor) }
        if o.bgEffectIntensity != 1 { try c.encode(o.bgEffectIntensity, forKey: .bgEffectIntensity) }
        if o.bgEffectSize != 1 { try c.encode(o.bgEffectSize, forKey: .bgEffectSize) }
        if o.frosted { try c.encode(true, forKey: .frosted) }
    }
}

/// One entry of `/api/prefs/custom-themes` (theme.js `saveCustomTheme`): the
/// colour keys flattened next to every option.
public struct CustomTheme: Codable, Sendable, Hashable {
    public var colors: ThemeColors
    public var options: ThemeOptions

    public init(colors: ThemeColors, options: ThemeOptions) { (self.colors, self.options) = (colors, options) }

    public init(from decoder: Decoder) throws {
        colors = try ThemeColors(from: decoder)
        options = try ThemeOptions.decode(decoder.container(keyedBy: SavedTheme.CodingKeys.self), name: nil)
    }

    public func encode(to encoder: Encoder) throws {
        try colors.encode(to: encoder)
        var c = encoder.container(keyedBy: SavedTheme.CodingKeys.self)
        let o = options
        try c.encode(o.customFont ?? o.font.rawValue, forKey: .font)
        try c.encode(o.density, forKey: .density)
        try c.encode(o.bgPattern, forKey: .bgPattern)
        // The web stores its effect picker's value, which shows the text colour when unset.
        try c.encode(o.bgEffectColor ?? colors.fg, forKey: .bgEffectColor)
        try c.encode(o.bgEffectIntensity, forKey: .bgEffectIntensity)
        try c.encode(o.bgEffectSize, forKey: .bgEffectSize)
        try c.encode(o.frosted, forKey: .frosted)
    }
}

extension ThemeOptions {
    /// Reads options, falling back to the per-preset defaults the web applies
    /// when a preset is picked (THEME_DEFAULT_* in theme.js).
    static func decode(_ c: KeyedDecodingContainer<SavedTheme.CodingKeys>, name: String?) throws -> ThemeOptions {
        var o = name.map(ThemeOptions.defaults(for:)) ?? ThemeOptions()
        if let raw = try? c.decodeIfPresent(String.self, forKey: .font) {
            if let v = ThemeFont(rawValue: raw) { o.font = v } else if !raw.isEmpty { o.customFont = raw }
        }
        if let v = try? c.decodeIfPresent(ThemeDensity.self, forKey: .density) { o.density = v }
        if let v = try? c.decodeIfPresent(ThemePattern.self, forKey: .bgPattern) { o.bgPattern = v }
        if let v = try? c.decodeIfPresent(String.self, forKey: .bgEffectColor) { o.bgEffectColor = v.isEmpty ? nil : v }
        if let v = try? c.decodeIfPresent(Double.self, forKey: .bgEffectIntensity) { o.bgEffectIntensity = min(1, max(0, v)) }
        if let v = try? c.decodeIfPresent(Double.self, forKey: .bgEffectSize) { o.bgEffectSize = min(3, max(0.2, v)) }
        if let v = try? c.decodeIfPresent(Bool.self, forKey: .frosted) { o.frosted = v }
        return o
    }

    /// What picking a preset applies (font/density reset, pattern etc. per theme).
    public static func defaults(for name: String) -> ThemeOptions {
        var o = ThemeOptions()
        o.bgPattern = ThemePresets.defaultPattern[name] ?? .none
        o.bgEffectColor = ThemePresets.defaultEffectColor[name]
        o.bgEffectIntensity = ThemePresets.defaultIntensity[name] ?? 1
        o.frosted = name == "lavender"
        return o
    }
}

public enum ThemePresets {
    /// theme.js THEMES, in display order.
    public static let all: [(name: String, colors: ThemeColors)] = [
        ("dark", .init(bg: "#282c34", fg: "#9cdef2", panel: "#111111", border: "#355a66", red: "#e06c75")),
        ("light", .init(bg: "#f0ebe3", fg: "#5a5248", panel: "#faf6f0", border: "#d4cdc2", red: "#c47d5a")),
        ("midnight", .init(bg: "#0d1117", fg: "#c9d1d9", panel: "#161b22", border: "#30363d", red: "#f85149")),
        ("paper", .init(bg: "#faf8f5", fg: "#3b3836", panel: "#ffffff", border: "#d5d0c8", red: "#c5ac4a")),
        ("cyberpunk", .init(bg: "#0a0a0f", fg: "#0ff0fc", panel: "#12101a", border: "#9b30ff", red: "#e040fb")),
        ("retrowave", .init(bg: "#1a1a2e", fg: "#e94560", panel: "#16213e", border: "#533483", red: "#e94560")),
        ("forest", .init(bg: "#1b2a1b", fg: "#a8d5a2", panel: "#142414", border: "#3d6b3d", red: "#7cb871")),
        ("ocean", .init(bg: "#0b1a2c", fg: "#64d2ff", panel: "#091422", border: "#1e5074", red: "#4facfe")),
        ("ume", .init(bg: "#2b1b2e", fg: "#f5c2e7", panel: "#1e1420", border: "#6c4675", red: "#f5a0c0")),
        ("copper", .init(bg: "#1c1410", fg: "#e8c39e", panel: "#140f0a", border: "#7a5533", red: "#d4764e")),
        ("terminal", .init(bg: "#000000", fg: "#00ff41", panel: "#0a0a0a", border: "#003b00", red: "#00ff41")),
        ("organs", .init(bg: "#0a0406", fg: "#efe1c8", panel: "#15080a", border: "#3a1519", red: "#c83240")),
        ("lavender", .init(bg: "#f3eef8", fg: "#3d3551", panel: "#faf7ff", border: "#cec3de", red: "#9b6dcc")),
        ("gpt", .init(bg: "#212121", fg: "#ececec", panel: "#171717", border: "#424242", red: "#949494",
                      advanced: ["sendBtnBg": "#949494", "sendBtnHover": "#7f7f7f", "userBubbleBg": "#2f2f2f",
                                 "aiBubbleBg": "#171717", "inputBg": "#2f2f2f", "brandColor": "#ffffff",
                                 "brandMixTo": "#ffffff"])),
        ("claude", .init(bg: "#262624", fg: "#f5f4f0", panel: "#30302e", border: "#4a4a47", red: "#c6613f")),
        ("cute", .init(bg: "#fff0f5", fg: "#d4608a", panel: "#fff8fa", border: "#f0c0d0", red: "#ff6b9d")),
    ]
    public static func colors(_ name: String) -> ThemeColors? { all.first { $0.name == name }?.colors }
    public static let maxCustom = 8

    static let defaultPattern: [String: ThemePattern] = [
        "light": .dots, "midnight": .rain, "paper": .dots, "cyberpunk": .synapse, "retrowave": .embers,
        "forest": .petals, "ocean": .constellations, "terminal": .perlinFlow, "organs": .rain,
        "ume": .petals, "cute": .sparkles,
    ]
    static let defaultEffectColor = ["midnight": "#ffffff", "organs": "#451616", "cute": "#ff8cb8", "ume": "#f5a0c0"]
    static let defaultIntensity = ["midnight": 0.5, "terminal": 0.8, "organs": 0.65]

    /// theme.js ADV_KEYS: (key, label, group), in panel order.
    public static let advancedKeys: [(key: String, label: String, group: String)] = [
        ("userBubbleBg", "User Chat Bubble", "Chat Bubbles"),
        ("aiBubbleBg", "AI Chat Bubble", "Chat Bubbles"),
        ("bubbleBorder", "Border Chat Bubble", "Chat Bubbles"),
        ("sidebarBg", "Sidebar Bg", "Sidebar"),
        ("brandColor", "Odysseus Logo", "Sidebar"),
        ("brandMixTo", "Logo Gradient End", "Sidebar"),
        ("hamburgerColor", "Hamburger Menu", "Sidebar"),
        ("inputBg", "Input Bg", "Chat Input / Prompt Area"),
        ("inputBorder", "Input Border", "Chat Input / Prompt Area"),
        ("sendBtnBg", "Send Btn", "Chat Input / Prompt Area"),
        ("sendBtnHover", "Send Hover", "Chat Input / Prompt Area"),
        ("codeBg", "Code Bg", "Code Blocks"),
        ("codeFg", "Code Text", "Code Blocks"),
        ("toggleActive", "Toggle On", "Controls"),
    ]

    /// theme.js slug rule for saved/imported names.
    public static func slug(_ name: String) -> String {
        name.lowercased().split(whereSeparator: \.isWhitespace).joined(separator: "-")
            .filter { $0.isASCII && ($0.isLetter || $0.isNumber || $0 == "-") }
    }
}

// MARK: - Colour maths (theme.js hexToHSL / hslToHex / deriveSyntaxColors / generateHarmonyColors)

public enum ThemeMath {
    /// "#rgb" / "#rrggbb" → 0...255 components; nil if not hex.
    public static func rgb(_ hex: String) -> (r: Int, g: Int, b: Int)? {
        var h = hex.trimmingCharacters(in: .whitespaces)
        if h.hasPrefix("#") { h.removeFirst() }
        if h.count == 3 { h = h.map { "\($0)\($0)" }.joined() }
        guard h.count == 6, let n = UInt32(h, radix: 16) else { return nil }
        return (Int(n >> 16 & 255), Int(n >> 8 & 255), Int(n & 255))
    }

    public static func hex(r: Int, g: Int, b: Int) -> String {
        String(format: "#%02x%02x%02x", min(255, max(0, r)), min(255, max(0, g)), min(255, max(0, b)))
    }

    /// Hue 0..360, saturation and lightness 0..100.
    public static func hsl(_ hex: String) -> (h: Double, s: Double, l: Double) {
        let c = rgb(hex) ?? (0, 0, 0)
        let r = Double(c.r) / 255, g = Double(c.g) / 255, b = Double(c.b) / 255
        let mx = max(r, g, b), mn = min(r, g, b)
        let l = (mx + mn) / 2
        guard mx != mn else { return (0, 0, l * 100) }
        let d = mx - mn
        let s = l > 0.5 ? d / (2 - mx - mn) : d / (mx + mn)
        var h: Double
        if mx == r { h = (g - b) / d + (g < b ? 6 : 0) } else if mx == g { h = (b - r) / d + 2 } else { h = (r - g) / d + 4 }
        h /= 6
        return (h * 360, s * 100, l * 100)
    }

    public static func hex(h: Double, s: Double, l: Double) -> String {
        let h = (h.truncatingRemainder(dividingBy: 360) + 360).truncatingRemainder(dividingBy: 360)
        let s = min(100, max(0, s)) / 100, l = min(100, max(0, l)) / 100
        let a = s * min(l, 1 - l)
        func f(_ n: Double) -> Int {
            let k = (n + h / 30).truncatingRemainder(dividingBy: 12)
            return Int(((l - a * max(-1, min(k - 3, 9 - k, 1))) * 255).rounded())
        }
        return hex(r: f(0), g: f(8), b: f(4))
    }

    public struct Syntax: Sendable, Hashable {
        public var bg, fg, keyword, string, comment, function, number, builtin, variable, params: String
    }

    public static func syntax(_ c: ThemeColors) -> Syntax {
        let fg = hsl(c.fg), bg = hsl(c.bg), red = hsl(c.red)
        let dark = bg.l < 50
        return Syntax(
            bg: hex(h: bg.h, s: bg.s, l: dark ? max(bg.l - 4, 0) : min(bg.l + 4, 100)),
            fg: c.fg,
            keyword: hex(h: (red.h + 280).truncatingRemainder(dividingBy: 360), s: min(red.s + 10, 80), l: dark ? 70 : 45),
            string: hex(h: 40, s: min(fg.s + 20, 70), l: dark ? 72 : 42),
            comment: hex(h: fg.h, s: max(fg.s - 20, 5), l: fg.l * 0.5 + bg.l * 0.5),
            function: hex(h: 210, s: min(fg.s + 20, 75), l: dark ? 70 : 45),
            number: hex(h: 20, s: min(fg.s + 15, 65), l: dark ? 68 : 48),
            builtin: hex(h: 180, s: min(fg.s + 15, 60), l: dark ? 65 : 40),
            variable: hex(h: (fg.h + 30).truncatingRemainder(dividingBy: 360), s: min(fg.s + 5, 60), l: fg.l),
            params: hex(h: fg.h, s: max(fg.s - 5, 10), l: dark ? min(fg.l + 8, 85) : max(fg.l - 8, 25)))
    }

    /// theme.js computeAdvancedDefaults: what each ADV_KEYS entry is when not overridden.
    public static func advancedDefaults(_ c: ThemeColors) -> [String: String] {
        let syn = syntax(c)
        return ["userBubbleBg": c.bg, "aiBubbleBg": c.panel, "bubbleBorder": c.border, "sidebarBg": c.panel,
                "brandColor": c.red, "brandMixTo": c.fg, "hamburgerColor": c.fg, "inputBg": c.panel,
                "inputBorder": c.border, "sendBtnBg": c.red, "sendBtnHover": c.red, "codeBg": syn.bg,
                "codeFg": syn.fg, "toggleActive": c.red]
    }

    public enum Harmony: String, CaseIterable, Sendable { case complementary, analogous, triadic, monochromatic }

    public static func harmony(accent: String, _ type: Harmony, dark: Bool) -> ThemeColors {
        let (h, s, _) = hsl(accent)
        let bgH, bgS, bgL, fgS, fgL, panelL, borderH, borderS, borderL: Double
        switch type {
        case .complementary:
            (bgH, bgS, bgL, fgL, fgS, panelL) = (h, max(s * 0.15, 3), dark ? 13 : 95, dark ? 85 : 15, max(s * 0.2, 5), dark ? 8 : 98)
            (borderH, borderS, borderL) = (h, max(s * 0.25, 8), dark ? 28 : 75)
        case .analogous:
            (bgH, bgS, bgL, fgL, fgS, panelL) = ((h - 30 + 360).truncatingRemainder(dividingBy: 360), max(s * 0.12, 3),
                                                 dark ? 14 : 95, dark ? 84 : 18, max(s * 0.15, 5), dark ? 9 : 97)
            (borderH, borderS, borderL) = ((h + 30).truncatingRemainder(dividingBy: 360), max(s * 0.3, 10), dark ? 30 : 72)
        case .triadic:
            (bgH, bgS, bgL, fgL, fgS, panelL) = ((h + 240).truncatingRemainder(dividingBy: 360), max(s * 0.1, 2),
                                                 dark ? 13 : 96, dark ? 86 : 14, max(s * 0.18, 5), dark ? 8 : 99)
            (borderH, borderS, borderL) = ((h + 120).truncatingRemainder(dividingBy: 360), max(s * 0.2, 8), dark ? 28 : 74)
        case .monochromatic:
            (bgH, bgS, bgL, fgL, fgS, panelL) = (h, max(s * 0.08, 2), dark ? 12 : 96, dark ? 87 : 13, max(s * 0.15, 5), dark ? 7 : 99)
            (borderH, borderS, borderL) = (h, max(s * 0.2, 6), dark ? 26 : 76)
        }
        return ThemeColors(bg: hex(h: bgH, s: bgS, l: bgL), fg: hex(h: h, s: fgS, l: fgL),
                           panel: hex(h: bgH, s: bgS * 0.6, l: panelL),
                           border: hex(h: borderH, s: borderS, l: borderL), red: accent)
    }
}

// MARK: - API

extension OdysseusClient {
    /// The synced theme; nil when the server has none.
    public func themePref() async throws -> SavedTheme? {
        try await pref("theme")
    }

    public func setThemePref(_ theme: SavedTheme) async throws {
        try await setPref("theme", theme)
    }

    /// The user's saved themes by slug; nil when the server has none.
    public func customThemes() async throws -> [String: CustomTheme]? {
        try await pref("custom-themes")
    }

    public func setCustomThemes(_ themes: [String: CustomTheme]) async throws {
        try await setPref("custom-themes", themes)
    }

    private struct PrefReply<T: Decodable>: Decodable { var value: T? }
    private struct PrefBody<T: Encodable>: Encodable { var value: T }

    private func pref<T: Decodable>(_ key: String) async throws -> T? {
        let data = try await raw(request("api/prefs/\(key)"), check: true).0
        do { return try JSONDecoder().decode(PrefReply<T>.self, from: data).value }
        catch { throw OdysseusError.decoding(String(describing: error)) }
    }

    private func setPref(_ key: String, _ value: some Encodable) async throws {
        var req = request("api/prefs/\(key)", method: "PUT")
        req.setValue("application/json", forHTTPHeaderField: "Content-Type")
        req.httpBody = try JSONEncoder().encode(PrefBody(value: value))
        _ = try await raw(req, check: true)
    }
}

// MARK: - Custom fonts (routes/font_routes.py): files dropped into static/fonts/custom/.

public struct CustomFontFile: Decodable, Sendable, Hashable {
    public var file: String
    public var url: String
    public var format: String?
}

extension OdysseusClient {
    /// Family (derived from the file name) → its files.
    public func customFonts() async throws -> [String: [CustomFontFile]] {
        // Plain decoder: family names are dictionary keys and must not be snake-case converted.
        struct Reply: Decodable { var fonts: [String: [CustomFontFile]] }
        let (data, _) = try await raw(request("api/fonts/custom"), check: true)
        return try JSONDecoder().decode(Reply.self, from: data).fonts
    }
}
