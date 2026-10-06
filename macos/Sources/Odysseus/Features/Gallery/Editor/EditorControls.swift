import SwiftUI

// Small controls shared by the editor's side panels and the AI panel
// (web: .ge-control-row / .ge-eraser-row sliders, .ge-btn, .ge-btn-ai, section titles).

/// Label + value chip over a mini slider (web: .ge-eraser-row).
struct EditorSlider: View {
    @Environment(ThemeStore.self) private var theme
    let label: String
    @Binding var value: Double
    let range: ClosedRange<Double>
    var step: Double = 1
    var help: String? = nil
    var onEditingChanged: (Bool) -> Void = { _ in }
    let format: (Double) -> String

    var body: some View {
        let p = theme.palette
        VStack(alignment: .leading, spacing: 2) {
            HStack(spacing: 4) {
                Text(label).font(.ody(11)).foregroundStyle(p.fg.opacity(0.75))
                if let help {
                    Image(systemName: "questionmark.circle").font(.system(size: 9)).foregroundStyle(p.muted).help(help)
                }
                Spacer(minLength: 4)
                Text(format(value)).font(.ody(10, .medium)).foregroundStyle(p.fg.opacity(0.8)).monospacedDigit()
                    .padding(.horizontal, 5).padding(.vertical, 1)
                    .background(p.tint(7), in: .rect(cornerRadius: 4))
            }
            Slider(value: Binding(get: { value }, set: { value = step > 0 ? ($0 / step).rounded() * step : $0 }),
                   in: range, onEditingChanged: onEditingChanged).controlSize(.mini).tint(p.accent)
                .accessibilityLabel(label).accessibilityValue(format(value))
        }
    }
}

/// Compact text button (web: .ge-btn.ge-btn-sm), optionally with an SF Symbol, the
/// AI ✦ marker, a busy spinner, or the "active" accent look.
struct EditorButton: View {
    @Environment(ThemeStore.self) private var theme
    let title: String
    var symbol: String? = nil
    var ai = false
    var prominent = false
    var active = false
    var busy = false
    var wide = false
    let action: () -> Void
    @State private var hover = false

    var body: some View {
        let p = theme.palette
        let accent = prominent || active
        Button(action: action) {
            HStack(spacing: 4) {
                if busy {
                    ProgressView().controlSize(.mini).scaleEffect(0.7).frame(width: 10, height: 10)
                } else if ai {
                    Text("✦").font(.system(size: 10, weight: .bold)).opacity(0.75)
                }
                if let symbol, !busy { Image(systemName: symbol).font(.system(size: 10, weight: .medium)) }
                Text(title).font(.ody(11, .medium)).lineLimit(1)
            }
            .foregroundStyle(accent ? p.accent : p.fg.opacity(hover ? 1 : 0.85))
            .padding(.horizontal, 8).frame(height: 24)
            .frame(maxWidth: prominent || wide ? .infinity : nil)
            .background(accent ? p.accent.opacity(prominent ? 0.15 : 0.12) : p.tint(hover ? 10 : 6), in: .rect(cornerRadius: 6))
            .overlay(RoundedRectangle(cornerRadius: 6).stroke(accent ? p.accent.opacity(0.55) : p.border))
            .contentShape(.rect)
        }
        .buttonStyle(.plain)
        .onHover { hover = $0 }
        .animation(Motion.fast, value: hover)
    }
}

/// Section title with optional help bubble (web: .ge-section-title-with-help).
struct EditorSectionTitle: View {
    @Environment(ThemeStore.self) private var theme
    let title: String
    var help: String? = nil

    init(_ title: String, help: String? = nil) {
        self.title = title
        self.help = help
    }

    var body: some View {
        HStack(spacing: 4) {
            SectionHeader(title)
            if let help {
                Image(systemName: "questionmark.circle").font(.system(size: 9)).foregroundStyle(theme.palette.muted)
                    .help(help).accessibilityLabel("Help: \(help)")
            }
        }
    }
}

/// A muted hint line under a section (web: .ge-section-hint, 9–10px at 40–50% opacity).
struct EditorHint: View {
    @Environment(ThemeStore.self) private var theme
    let text: String
    init(_ text: String) { self.text = text }

    var body: some View {
        Text(text).font(.ody(10)).foregroundStyle(theme.palette.muted).fixedSize(horizontal: false, vertical: true)
    }
}

/// Design-system drop-down (OdyField look over a native menu).
struct EditorPicker<Value: Hashable>: View {
    @Environment(ThemeStore.self) private var theme
    let label: String
    @Binding var selection: Value
    let options: [Value]
    var disabled: (Value) -> Bool = { _ in false }
    let title: (Value) -> String
    /// Extra menu items under a divider (web: "+ Serve a model in Cookbook…").
    var footer: (title: String, action: () -> Void)? = nil

    var body: some View {
        let p = theme.palette
        Menu {
            ForEach(options, id: \.self) { option in
                Button { selection = option } label: {
                    if option == selection { Label(title(option), systemImage: "checkmark") } else { Text(title(option)) }
                }
                .disabled(disabled(option))
            }
            if let footer {
                Divider()
                Button(footer.title, action: footer.action)
            }
        } label: {
            HStack(spacing: 6) {
                Text(title(selection)).lineLimit(1).truncationMode(.middle)
                Spacer(minLength: 4)
                Image(systemName: "chevron.up.chevron.down").font(.system(size: 8, weight: .bold)).foregroundStyle(p.muted)
            }
            .font(.ody(11)).foregroundStyle(p.fg)
            .padding(.horizontal, 8).frame(height: 26)
            .background(p.bg, in: .rect(cornerRadius: 6))
            .overlay(RoundedRectangle(cornerRadius: 6).stroke(p.border))
            .contentShape(.rect)
        }
        .menuStyle(.button).buttonStyle(.plain).menuIndicator(.hidden)
        .accessibilityLabel("\(label): \(title(selection))")
    }
}

/// Row of mutually exclusive buttons (web: New / + Add / − Subtract, Paint / Erase).
struct EditorSegments<Value: Hashable>: View {
    let options: [(Value, String)]
    @Binding var selection: Value

    var body: some View {
        HStack(spacing: 4) {
            ForEach(Array(options.enumerated()), id: \.offset) { _, option in
                EditorButton(title: option.1, active: selection == option.0, wide: true) { selection = option.0 }
            }
        }
    }
}
