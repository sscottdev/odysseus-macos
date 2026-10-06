import Foundation
import Synchronization
import Testing
@testable import OdysseusKit

/// Own stub so these tests never race the shared StubProtocol in other suites.
final class ThemeStub: URLProtocol {
    static let state = Mutex<(reply: Data, captured: [(URLRequest, Data)])>((Data(), []))
    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
    override func stopLoading() {}
    override func startLoading() {
        var body = Data()
        if let s = request.httpBodyStream {
            s.open()
            var buf = [UInt8](repeating: 0, count: 4096)
            while s.hasBytesAvailable { let n = s.read(&buf, maxLength: buf.count); if n <= 0 { break }; body.append(buf, count: n) }
            s.close()
        }
        let reply = Self.state.withLock { $0.captured.append((request, body)); return $0.reply }
        client?.urlProtocol(self, didReceive: HTTPURLResponse(url: request.url!, statusCode: 200, httpVersion: nil, headerFields: nil)!,
                            cacheStoragePolicy: .notAllowed)
        client?.urlProtocol(self, didLoad: reply)
        client?.urlProtocolDidFinishLoading(self)
    }
}

@Suite(.serialized) struct ThemeTests {
    let client: OdysseusClient = {
        let config = URLSessionConfiguration.ephemeral
        config.protocolClasses = [ThemeStub.self]
        return OdysseusClient(baseURL: URL(string: "http://odysseus.test")!, configuration: config)
    }()

    private func json(_ data: Data) throws -> NSDictionary {
        try #require(JSONSerialization.jsonObject(with: data) as? NSDictionary)
    }

    // Expected values come from running theme.js's own functions under node.
    @Test func syntaxColorsMatchWeb() {
        let dark = ThemePresets.colors("dark")!
        let s = ThemeMath.syntax(dark)
        #expect([s.bg, s.keyword, s.string, s.comment, s.function, s.number, s.builtin, s.variable, s.params] ==
                ["#1f2228", "#bd79ec", "#eac886", "#35a0c0", "#79b3ec", "#e29c78", "#70dbdb", "#a5b7e9", "#bde7f4"])
        let l = ThemeMath.syntax(ThemePresets.colors("light")!)
        #expect([l.bg, l.keyword, l.string, l.comment, l.params] == ["#f7f4f0", "#b431b5", "#8c764a", "#a29e98", "#464039"])
        #expect(ThemeMath.advancedDefaults(ThemePresets.colors("light")!)["codeBg"] == "#f7f4f0")
    }

    @Test func harmonyMatchesWeb() {
        let c = ThemeMath.harmony(accent: "#e06c75", .complementary, dark: true)
        #expect([c.bg, c.fg, c.panel, c.border, c.red] == ["#241e1e", "#ded4d5", "#161313", "#533c3e", "#e06c75"])
        let a = ThemeMath.harmony(accent: "#e06c75", .analogous, dark: false)
        #expect([a.bg, a.fg, a.panel, a.border] == ["#f3f1f2", "#32292a", "#f8f7f7", "#c6b5aa"])
        let t = ThemeMath.harmony(accent: "#e06c75", .triadic, dark: true)
        #expect([t.bg, t.fg, t.panel, t.border] == ["#1f1f23", "#dfd7d8", "#141415", "#40513e"])
        let m = ThemeMath.harmony(accent: "#e06c75", .monochromatic, dark: false)
        #expect([m.bg, m.fg, m.panel, m.border] == ["#f5f4f4", "#241e1e", "#fdfcfc", "#cababb"])
    }

    @Test func slugFollowsWebRule() {
        #expect(ThemePresets.slug("  My Cool_Theme! 2 ") == "my-cooltheme-2")
    }

    /// What theme.js writes after clicking the "midnight" swatch.
    @Test func savePresetWritesWebShape() async throws {
        ThemeStub.state.withLock { $0 = (Data(#"{"key":"theme","value":null}"#.utf8), []) }
        let theme = SavedTheme(name: "midnight", colors: ThemePresets.colors("midnight")!, options: .defaults(for: "midnight"))
        try await client.setThemePref(theme)
        let (req, body) = try #require(ThemeStub.state.withLock { $0.captured.last })
        #expect(req.httpMethod == "PUT")
        #expect(req.url?.path == "/api/prefs/theme")
        let expected = #"""
        {"value":{"name":"midnight","colors":{"bg":"#0d1117","fg":"#c9d1d9","panel":"#161b22","border":"#30363d","red":"#f85149"},
        "bgPattern":"rain","bgEffectColor":"#ffffff","bgEffectIntensity":0.5}}
        """#
        #expect(try json(body) == json(Data(expected.utf8)))
    }

    @Test func defaultsAreOmittedAndCamelCaseKept() throws {
        var o = ThemeOptions()
        o.density = .compact
        o.frosted = true
        let colors = ThemeColors(bg: "#000000", fg: "#ffffff", panel: "#111111", border: "#222222", red: "#ff0000",
                                 advanced: ["userBubbleBg": "#123456"])
        let data = try JSONEncoder().encode(SavedTheme(name: "custom", colors: colors, options: o))
        let expected = #"""
        {"name":"custom","colors":{"bg":"#000000","fg":"#ffffff","panel":"#111111","border":"#222222","red":"#ff0000",
        "advanced":{"userBubbleBg":"#123456"}},"density":"compact","frosted":true}
        """#
        #expect(try json(data) == json(Data(expected.utf8)))
    }

    /// The web nests a custom theme's options inside `colors`; tolerate it, and
    /// apply per-preset defaults when the web omitted them.
    @Test func decodesWebQuirksAndMigrations() async throws {
        let reply = #"""
        {"key":"theme","value":{"name":"sakura","colors":{"bg":"#2b1b2e","fg":"#f5c2e7","panel":"#1e1420",
        "border":"#6c4675","red":"#f5a0c0","font":"serif","bgPattern":"none"},"font":"opendyslexic","bgEffectSize":1.5}}
        """#
        ThemeStub.state.withLock { $0 = (Data(reply.utf8), []) }
        let t = try #require(try await client.themePref())
        #expect(t.name == "ume")
        #expect(t.colors.red == "#f5a0c0" && t.colors.advanced == nil)
        #expect(t.options.font == .opendyslexic)
        #expect(t.options.bgPattern == .petals)  // ume's default when the web omits it
        #expect(t.options.bgEffectSize == 1.5)

        ThemeStub.state.withLock { $0 = (Data(#"{"key":"theme","value":null}"#.utf8), []) }
        #expect(try await client.themePref() == nil)
    }

    @Test func customThemesRoundTrip() async throws {
        let reply = #"""
        {"key":"custom-themes","value":{"neon":{"bg":"#000000","fg":"#00ff00","panel":"#050505","border":"#003300",
        "red":"#ff00ff","font":"mono","density":"spacious","bgPattern":"perlin-flow","bgEffectColor":"#00ff00",
        "bgEffectIntensity":0.8,"bgEffectSize":1,"frosted":false}}}
        """#
        ThemeStub.state.withLock { $0 = (Data(reply.utf8), []) }
        let map = try #require(try await client.customThemes())
        let neon = try #require(map["neon"])
        #expect(neon.options.density == .spacious && neon.options.bgPattern == .perlinFlow && neon.options.bgEffectIntensity == 0.8)

        try await client.setCustomThemes(map)
        let (req, body) = try #require(ThemeStub.state.withLock { $0.captured.last })
        #expect(req.url?.path == "/api/prefs/custom-themes")
        let sent = try #require(try json(body)["value"] as? NSDictionary)
        let expected = try json(Data(reply.utf8))["value"] as? NSDictionary
        #expect(sent == expected)
    }
}
