import AppKit
import OdysseusKit
import SwiftUI
import UniformTypeIdentifiers

/// The web theme modal (static/index.html #theme-modal, static/js/theme.js):
/// a Themes tab of preset and saved swatches, and a Customize tab for colours,
/// harmony, font/layout/background, and save/import/export.
struct ThemeView: View {
    @Environment(ThemeStore.self) private var theme
    let model: AppModel

    enum Tab: String, CaseIterable { case themes = "Themes", customize = "Customize" }
    @State private var tab = Tab.themes
    @State private var flash: String?

    var body: some View {
        FeatureScreen(Feature.theme.title, symbol: Feature.theme.symbol) {
            if let flash {
                Label(flash, systemImage: "checkmark").font(.ody(11, .medium))
                    .foregroundStyle(theme.palette.fg.opacity(0.75)).transition(.opacity)
            }
            Picker("Tab", selection: $tab) {
                ForEach(Tab.allCases, id: \.self) { Text($0.rawValue).tag($0) }
            }
            .pickerStyle(.segmented).labelsHidden().fixedSize()
        } content: {
            ScrollView {
                Group {
                    switch tab {
                    case .themes: BrowseTab()
                    case .customize: CustomizeTab(flash: show)
                    }
                }
                .frame(maxWidth: 640, alignment: .topLeading)
                .padding(20)
                .frame(maxWidth: .infinity, alignment: .topLeading)
            }
        }
        // Pick up a theme chosen in the web app since this screen was last open.
        .task(id: tab) { await theme.sync(client: model.client) }
    }

    private func show(_ text: String) {
        withAnimation(Motion.fast) { flash = text }
        Task {
            try? await Task.sleep(for: .milliseconds(1100))
            if flash == text { withAnimation(Motion.fast) { flash = nil } }
        }
    }
}

// MARK: - Themes tab

private struct BrowseTab: View {
    @Environment(ThemeStore.self) private var theme
    @State private var deleting: String?

    private let columns = [GridItem(.adaptive(minimum: 128), spacing: 10)]

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            OdyPanel {
                SectionHeader("Default Themes")
                LazyVGrid(columns: columns, spacing: 10) {
                    ForEach(ThemePresets.all, id: \.name) { preset in
                        ThemeSwatch(name: preset.name, colors: preset.colors) { theme.select(preset.name) }
                    }
                }
            }
            if !theme.customThemes.isEmpty {
                OdyPanel {
                    SectionHeader("Your Themes")
                    LazyVGrid(columns: columns, spacing: 10) {
                        ForEach(theme.customThemes.keys.sorted(), id: \.self) { name in
                            ThemeSwatch(name: name, colors: theme.customThemes[name]!.colors,
                                        onDelete: { deleting = name }) { theme.select(name) }
                        }
                    }
                }
            }
        }
        .confirmationDialog("Delete theme \"\(deleting ?? "")\"?", isPresented: Binding(
            get: { deleting != nil }, set: { if !$0 { deleting = nil } })) {
            Button("Delete", role: .destructive) { if let deleting { theme.deleteCustom(deleting) } }
        }
    }
}

/// A preset preview: a miniature window in the theme's own colours.
private struct ThemeSwatch: View {
    @Environment(ThemeStore.self) private var theme
    let name: String
    let colors: ThemeColors
    var onDelete: (() -> Void)? = nil
    let action: () -> Void
    @State private var hover = false

    private var title: String { name == "dark" ? "original" : (name == "gpt" ? "GPT" : name) }

    var body: some View {
        let p = theme.palette
        let preview = Palette(colors: colors)
        let active = theme.name == name
        Button(action: action) {
            VStack(alignment: .leading, spacing: 6) {
                HStack(spacing: 0) {
                    preview.sidebarBg.frame(width: 26)
                        .overlay(alignment: .top) {
                            VStack(spacing: 3) {
                                ForEach(0..<3, id: \.self) { _ in Capsule().fill(preview.fg.opacity(0.35)).frame(height: 3) }
                            }
                            .padding(5)
                        }
                    VStack(alignment: .trailing, spacing: 5) {
                        Capsule().fill(preview.userBubbleBg).overlay(Capsule().stroke(preview.bubbleBorder, lineWidth: 0.5))
                            .frame(width: 44, height: 9)
                        Capsule().fill(preview.aiBubbleBg).frame(height: 9)
                            .overlay(alignment: .leading) { Capsule().fill(preview.fg.opacity(0.7)).frame(width: 30, height: 2).padding(.leading, 5) }
                            .padding(.trailing, 20)
                        Spacer(minLength: 0)
                        HStack(spacing: 4) {
                            RoundedRectangle(cornerRadius: 3).fill(preview.inputBg)
                                .overlay(RoundedRectangle(cornerRadius: 3).stroke(preview.border, lineWidth: 0.5))
                            Circle().fill(preview.sendBg).frame(width: 9, height: 9)
                        }
                        .frame(height: 11)
                    }
                    .padding(6)
                    .frame(maxWidth: .infinity)
                    .background(preview.bg)
                }
                .frame(height: 62)
                .clipShape(.rect(cornerRadius: 6))
                .overlay(RoundedRectangle(cornerRadius: 6).stroke(preview.border.opacity(0.8)))

                HStack(spacing: 4) {
                    Text(title).font(.ody(11, active ? .semibold : .regular)).lineLimit(1)
                    Spacer(minLength: 0)
                    if let onDelete, hover {
                        Button(action: onDelete) { Image(systemName: "xmark").font(.system(size: 9, weight: .bold)) }
                            .buttonStyle(.plain).foregroundStyle(p.muted)
                            .help("Delete theme").accessibilityLabel("Delete theme \(name)")
                    }
                }
                .foregroundStyle(active ? p.accent : p.fg)
            }
            .padding(7)
            .background(hover || active ? p.tint(6) : .clear, in: .rect(cornerRadius: 8))
            .overlay(RoundedRectangle(cornerRadius: 8).stroke(active ? p.accent : p.border.opacity(0.5), lineWidth: active ? 1.5 : 1))
            .contentShape(.rect)
        }
        .buttonStyle(.plain)
        .onHover { hover = $0 }
        .accessibilityLabel("\(title) theme")
        .accessibilityAddTraits(active ? .isSelected : [])
    }
}

// MARK: - Customize tab

private struct CustomizeTab: View {
    @Environment(ThemeStore.self) private var theme
    let flash: (String) -> Void

    /// What per-colour reset returns to: the preset or saved theme by this name,
    /// or the colours as they were when the tab opened (theme.js refColors).
    @State private var opened: ThemeColors?
    @State private var showAdvanced = false
    @State private var harmonyAccent = "#e06c75"
    @State private var harmonyType = ThemeMath.Harmony.complementary
    @State private var harmonyDark = true
    @State private var saveName = ""
    @State private var error: String?
    @State private var importing = false
    @State private var importText = ""

    private var colors: ThemeColors { theme.saved.colors }
    private var reference: ThemeColors {
        ThemePresets.colors(theme.name) ?? theme.customThemes[theme.name]?.colors ?? opened ?? colors
    }

    var body: some View {
        let p = theme.palette
        VStack(alignment: .leading, spacing: 14) {
            ThemePreview()
            OdyPanel {
                SectionHeader("Colors")
                baseRow("Background", \.bg, zone: "bg")
                baseRow("Text", \.fg, zone: "fg")
                baseRow("Panel", \.panel, zone: "panel")
                advancedRow("Sidebar", "sidebarBg")
                baseRow("Border", \.border, zone: "border")
                baseRow("Accent", \.red, zone: "red")
            }

            Button { withAnimation(Motion.fast) { showAdvanced.toggle() } } label: {
                Label("More Colors", systemImage: "chevron.right")
                    .labelStyle(DisclosureLabel(open: showAdvanced))
                    .font(.ody(12, .medium)).foregroundStyle(p.fg.opacity(0.8)).contentShape(.rect)
            }
            .buttonStyle(.plain)
            .accessibilityLabel(showAdvanced ? "Hide more colors" : "Show more colors")

            if showAdvanced {
                OdyPanel {
                    let groups = ThemePresets.advancedKeys.filter { $0.key != "sidebarBg" }
                    ForEach(Array(Set(groups.map(\.group))).sorted { a, b in
                        groups.firstIndex { $0.group == a }! < groups.firstIndex { $0.group == b }!
                    }, id: \.self) { group in
                        SectionHeader(group)
                        ForEach(groups.filter { $0.group == group }, id: \.key) { advancedRow($0.label, $0.key) }
                    }
                    OdyButton("Clear Advanced Overrides") {
                        var c = colors
                        c.advanced = nil
                        theme.setColors(c)
                    }
                    .disabled(colors.advanced == nil)
                }
            }

            harmony(p)
            fontAndLayout(p)
            saveShare(p)

            OdyButton("Reset to Default") { theme.reset(); opened = nil }
        }
        .onAppear { opened = colors }
        .onDisappear { ThemeZone.shared.key = nil }
        .onChange(of: theme.saved) { flash("Auto-saved") }
    }

    // MARK: Colour rows

    private func baseRow(_ label: String, _ key: WritableKeyPath<ThemeColors, String>, zone: String) -> some View {
        ColorRow(label: label, hex: colors[keyPath: key], changed: !same(colors[keyPath: key], reference[keyPath: key]), zone: zone) { hex in
            var c = colors
            c[keyPath: key] = hex
            theme.setColors(c)
        } reset: {
            var c = colors
            c[keyPath: key] = reference[keyPath: key]
            theme.setColors(c)
        }
    }

    private func effective(_ c: ThemeColors, _ key: String) -> String {
        c.advanced?[key] ?? ThemeMath.advancedDefaults(c)[key] ?? "#000000"
    }

    /// Overrides are kept only while they differ from the derived default, so
    /// untouched ones keep following the base colours (theme.js readAdvanced).
    private func advancedRow(_ label: String, _ key: String) -> some View {
        let set: (String) -> Void = { hex in
            var c = colors
            var adv = c.advanced ?? [:]
            adv[key] = same(hex, ThemeMath.advancedDefaults(c)[key] ?? "") ? nil : hex
            c.advanced = adv.isEmpty ? nil : adv
            theme.setColors(c)
        }
        return ColorRow(label: label, hex: effective(colors, key),
                        changed: !same(effective(colors, key), effective(reference, key)), zone: key,
                        set: set, reset: { set(effective(reference, key)) })
    }

    private func same(_ a: String, _ b: String) -> Bool { a.lowercased() == b.lowercased() }

    // MARK: Harmony

    private func harmony(_ p: Palette) -> some View {
        let generated = ThemeMath.harmony(accent: harmonyAccent, harmonyType, dark: harmonyDark)
        return OdyPanel {
            SectionHeader("Color Harmony")
            HStack(alignment: .bottom, spacing: 14) {
                field("Accent Color") {
                    HStack(spacing: 8) {
                        ColorPicker("Accent color", selection: Binding(get: { Color(hex: harmonyAccent) }, set: { harmonyAccent = $0.hex }),
                                    supportsOpacity: false).labelsHidden()
                        Text(harmonyAccent).font(.ody(11)).foregroundStyle(p.muted)
                    }
                }
                field("Harmony") {
                    Picker("Harmony", selection: $harmonyType) {
                        ForEach(ThemeMath.Harmony.allCases, id: \.self) { Text($0.rawValue.capitalized).tag($0) }
                    }
                }
                field("Mode") {
                    Picker("Mode", selection: $harmonyDark) { Text("Dark").tag(true); Text("Light").tag(false) }
                }
                OdyButton("Generate", prominent: true) { theme.applyGenerated(generated) }
            }
            HStack(spacing: 0) {
                ForEach([generated.bg, generated.panel, generated.fg, generated.border, generated.red], id: \.self) {
                    Color(hex: $0).frame(height: 14)
                }
            }
            .clipShape(.rect(cornerRadius: 4))
            .accessibilityHidden(true)
        }
    }

    // MARK: Font & layout

    private func option<V: Equatable>(_ key: WritableKeyPath<ThemeOptions, V>) -> Binding<V> {
        Binding(get: { theme.saved.options[keyPath: key] }, set: { v in theme.setOptions { $0[keyPath: key] = v } })
    }

    /// A built-in font id or a custom family name (theme.js stores either in `font`).
    private var fontChoice: Binding<String> {
        Binding(get: { theme.saved.options.customFont ?? theme.saved.options.font.rawValue }, set: { v in
            theme.setOptions { o in
                if let f = ThemeFont(rawValue: v) { o.font = f; o.customFont = nil } else { o.customFont = v }
            }
        })
    }

    private func fontAndLayout(_ p: Palette) -> some View {
        let o = theme.saved.options
        return OdyPanel {
            SectionHeader("Font & Layout")
            HStack(alignment: .bottom, spacing: 14) {
                field("Font") {
                    Picker("Font", selection: fontChoice) {
                        Text("Monospace").tag(ThemeFont.mono.rawValue)
                        Text("Sans-serif").tag(ThemeFont.sans.rawValue)
                        Text("Serif").tag(ThemeFont.serif.rawValue)
                        Text("OpenDyslexic (dyslexia-friendly)").tag(ThemeFont.opendyslexic.rawValue)
                        let custom = CustomFonts.shared.families.keys.sorted()
                        if !custom.isEmpty {
                            Divider()
                            ForEach(custom, id: \.self) { Text($0).tag($0) }
                        }
                    }
                    .help("Add fonts by dropping .ttf, .otf, .woff or .woff2 files into static/fonts/custom/ on the server.")
                }
                field("Density") {
                    Picker("Density", selection: option(\.density)) {
                        ForEach(ThemeDensity.allCases, id: \.self) { Text($0.rawValue.capitalized).tag($0) }
                    }
                }
                field("Text size") {
                    Picker("Text size", selection: Binding(get: { theme.uiScale }, set: { theme.uiScale = $0 })) {
                        Text("Default").tag(1.0)
                        Text("Larger").tag(1.25)
                    }
                }
                field("Frosted") {
                    Toggle(isOn: option(\.frosted)) { EmptyView() }.toggleStyle(.ody).fixedSize()
                        .accessibilityLabel("Frosted").frame(height: 22)
                }
            }
            HStack(alignment: .bottom, spacing: 10) {
                field("Background / Effect") {
                    Picker("Background effect", selection: option(\.bgPattern)) {
                        ForEach(ThemePattern.allCases, id: \.self) { Text(Self.patternTitle($0)).tag($0) }
                    }
                }
                ColorPicker("Effect color", selection: Binding(
                    get: { p.effect }, set: { c in theme.setOptions { $0.bgEffectColor = c.hex } }), supportsOpacity: false)
                    .labelsHidden()
                    .onHover { ThemeZone.shared.key = $0 ? "bgEffectColor" : nil }
                ResetButton(visible: o.bgEffectColor != nil, label: "Reset effect color to text color") {
                    theme.setOptions { $0.bgEffectColor = nil }
                }
            }
            if !o.bgPattern.isStatic {
                HStack(spacing: 14) {
                    field("Intensity") {
                        Slider(value: Binding(get: { o.bgEffectIntensity },
                                              set: { v in theme.setOptions { $0.bgEffectIntensity = (v * 20).rounded() / 20 } }),
                               in: 0...1)
                    }
                    field("Size") {
                        Slider(value: Binding(get: { o.bgEffectSize },
                                              set: { v in theme.setOptions { $0.bgEffectSize = (v * 10).rounded() / 10 } }),
                               in: 0.3...2.5)
                    }
                }
            }
        }
    }

    static func patternTitle(_ p: ThemePattern) -> String {
        switch p {
        case .none: "Solid"
        case .perlinFlow: "Perlin Flow"
        default: p.rawValue.capitalized
        }
    }

    // MARK: Save / share

    private func saveShare(_ p: Palette) -> some View {
        OdyPanel {
            SectionHeader("Save / Share")
            HStack(spacing: 8) {
                OdyField("Theme name...", text: $saveName).onSubmit(save)
                    .onChange(of: saveName) { if saveName.count > 32 { saveName = String(saveName.prefix(32)) } }
                OdyButton("Save", prominent: true, action: save)
            }
            if let error { Text(error).font(.ody(11)).foregroundStyle(p.accent) }
            HStack(spacing: 8) {
                OdyButton("Import") { importing.toggle(); importText = ""; error = nil }
                OdyButton("Export", action: export)
            }
            if importing {
                OdyTextArea("Paste theme JSON here...", text: $importText, minHeight: 60)
                HStack(spacing: 8) {
                    OdyButton("Apply", prominent: true, action: importTheme)
                    OdyButton("Cancel") { importing = false; importText = ""; error = nil }
                }
            }
        }
    }

    private func save() {
        error = nil
        do {
            try theme.saveCustom(named: saveName)
            saveName = ""
            flash("Theme saved")
        } catch { self.error = error.localizedDescription }
    }

    /// theme.js import: `{name, colors|…colours, font, density, bgPattern, bgEffectColor}`.
    private func importTheme() {
        error = nil
        guard let parsed = (try? JSONSerialization.jsonObject(with: Data(importText.trimmingCharacters(in: .whitespacesAndNewlines).utf8))) as? [String: Any]
        else { error = "Invalid JSON."; return }
        let raw = parsed["colors"] as? [String: Any] ?? parsed
        let keys = ["bg", "fg", "panel", "border", "red"]
        let missing = keys.filter { (raw[$0] as? String)?.isEmpty ?? true }
        guard missing.isEmpty else { error = "Missing: " + missing.joined(separator: ", "); return }
        let hex = keys.map { raw[$0] as! String }
        if let bad = zip(keys, hex).first(where: { $0.1.count != 7 || !$0.1.hasPrefix("#") || ThemeMath.rgb($0.1) == nil }) {
            error = "Bad hex for " + bad.0
            return
        }
        let c = ThemeColors(bg: hex[0], fg: hex[1], panel: hex[2], border: hex[3], red: hex[4],
                            advanced: (raw["advanced"] as? [String: String]).flatMap { $0.isEmpty ? nil : $0 })
        var o = ThemeOptions()
        if let v = (parsed["font"] as? String).flatMap(ThemeFont.init) { o.font = v }
        if let v = (parsed["density"] as? String).flatMap(ThemeDensity.init) { o.density = v }
        if let v = (parsed["bgPattern"] as? String).flatMap(ThemePattern.init) { o.bgPattern = v }
        if let v = parsed["bgEffectColor"] as? String, !v.isEmpty { o.bgEffectColor = v }
        let name = parsed["name"] as? String ?? "imported"
        do {
            try theme.saveCustom(named: ThemePresets.slug(name).isEmpty ? "imported" : name, colors: c, options: o)
            importing = false
            importText = ""
        } catch { self.error = error.localizedDescription }
    }

    /// theme.js export: name, colours and font/density/pattern/effect colour, as a .json file.
    private func export() {
        var o = ThemeOptions()
        let cur = theme.saved.options
        (o.font, o.density, o.bgPattern, o.bgEffectColor) = (cur.font, cur.density, cur.bgPattern, cur.bgEffectColor)
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .withoutEscapingSlashes]
        guard let data = try? encoder.encode(SavedTheme(name: theme.name, colors: colors, options: o)) else { return }
        let panel = NSSavePanel()
        panel.nameFieldStringValue = "odysseus_\(theme.name).json"
        panel.allowedContentTypes = [.json]
        guard panel.runModal() == .OK, let url = panel.url else { return }
        do {
            try data.write(to: url)
            flash("Exported")
        } catch { self.error = error.localizedDescription }
    }

    private func field(_ label: String, @ViewBuilder _ content: () -> some View) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(label).font(.ody(10, .medium)).foregroundStyle(theme.palette.muted)
            content().font(.ody(12)).labelsHidden()
        }
    }
}

/// One colour row (web .color-row): label, native picker, hex, and a reset
/// arrow shown once the colour differs from the theme it started from.
private struct ColorRow: View {
    @Environment(ThemeStore.self) private var theme
    let label: String
    let hex: String
    let changed: Bool
    var zone: String?
    let set: (String) -> Void
    let reset: () -> Void

    var body: some View {
        HStack(spacing: 10) {
            Text(label).font(.ody(12))
            Spacer()
            Text(hex.lowercased()).font(.ody(11)).foregroundStyle(theme.palette.muted).textSelection(.enabled)
            ColorPicker(label, selection: Binding(get: { Color(hex: hex) }, set: { c in
                let h = c.hex
                if h != hex.lowercased() { set(h) }
            }), supportsOpacity: false)
            .labelsHidden()
            ResetButton(visible: changed, label: "Reset \(label)", action: reset)
        }
        .frame(minHeight: 24)
        .contentShape(.rect)
        .onHover { ThemeZone.shared.key = $0 ? zone : (ThemeZone.shared.key == zone ? nil : ThemeZone.shared.key) }
    }
}

private struct ResetButton: View {
    @Environment(ThemeStore.self) private var theme
    let visible: Bool
    let label: String
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            Image(systemName: "arrow.counterclockwise").font(.system(size: 10, weight: .semibold))
                .frame(width: 18, height: 18)
        }
        .buttonStyle(.plain)
        .foregroundStyle(theme.palette.accent)
        .opacity(visible ? 1 : 0)
        .disabled(!visible)
        .help(label)
        .accessibilityLabel(label)
        .accessibilityHidden(!visible)
    }
}

private struct DisclosureLabel: LabelStyle {
    let open: Bool
    func makeBody(configuration: Configuration) -> some View {
        HStack(spacing: 6) {
            configuration.icon.font(.system(size: 9, weight: .bold)).rotationEffect(.degrees(open ? 90 : 0))
            configuration.title
        }
    }
}
