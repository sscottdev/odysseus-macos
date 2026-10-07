import SwiftUI

/// Image › Canvas… (web: `_promptCanvasSize` + wire-topbar-menus.js `applyResize`):
/// new width/height; layers keep their pixels and are clipped by the canvas.
struct EditorCanvasSizeSheet: View {
    let editor: EditorModel
    @Environment(\.dismiss) private var dismiss
    @Environment(ThemeStore.self) private var theme
    @State private var width = 0
    @State private var height = 0
    @State private var locked = false

    var body: some View {
        let ratio = Double(editor.doc.width) / Double(max(1, editor.doc.height))
        VStack(alignment: .leading, spacing: 12) {
            Text("Canvas size").font(.odySans(14, .semibold)).foregroundStyle(theme.palette.accent)
            HStack(spacing: 8) {
                field("Width", $width) { if locked { height = max(1, Int((Double($0) / ratio).rounded())) } }
                Text("×").foregroundStyle(theme.palette.muted)
                field("Height", $height) { if locked { width = max(1, Int((Double($0) * ratio).rounded())) } }
                Toggle(isOn: $locked) { Image(systemName: locked ? "lock" : "lock.open") }
                    .toggleStyle(.button).help("Keep aspect ratio")
            }
            Text("Layers keep their pixels; anything outside the new canvas is clipped.")
                .font(.ody(10)).foregroundStyle(theme.palette.muted)
            HStack {
                Spacer()
                OdyButton("Cancel") { dismiss() }.keyboardShortcut(.cancelAction)
                OdyButton("Apply", prominent: true) {
                    editor.resizeCanvas(width: width, height: height)
                    dismiss()
                }
                .keyboardShortcut(.defaultAction)
            }
        }
        .padding(20)
        .frame(width: 380)
        .onAppear { width = editor.doc.width; height = editor.doc.height }
    }

    private func field(_ label: String, _ value: Binding<Int>, onChange: @escaping (Int) -> Void) -> some View {
        TextField(label, value: Binding(get: { value.wrappedValue }, set: { value.wrappedValue = $0; onChange($0) }), format: .number.grouping(.never))
            .textFieldStyle(.roundedBorder).frame(width: 90).accessibilityLabel(label)
    }
}

/// Free transform of the active layer (web: tools/transform-session.js popup):
/// scale, rotation, live preview; Apply records one undo step.
struct EditorTransformPanel: View {
    let editor: EditorModel
    @Environment(ThemeStore.self) private var theme
    @State private var sx = 100.0
    @State private var sy = 100.0
    @State private var degrees = 0.0
    @State private var linked = true

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            EditorSectionTitle("Transform \(editor.transformBase?.name ?? "layer")")
            EditorSlider(label: "Width", value: Binding(get: { sx }, set: { sx = $0; if linked { sy = $0 }; preview() }),
                         range: 1...400) { "\(Int($0))%" }
            EditorSlider(label: "Height", value: Binding(get: { sy }, set: { sy = $0; if linked { sx = $0 }; preview() }),
                         range: 1...400) { "\(Int($0))%" }
            Toggle("Keep proportions", isOn: $linked).toggleStyle(.ody).font(.ody(11))
            EditorSlider(label: "Rotate", value: Binding(get: { degrees }, set: { degrees = $0; preview() }),
                         range: -180...180) { "\(Int($0))°" }
            HStack(spacing: 4) {
                EditorButton(title: "-90°") { degrees = max(-180, degrees - 90); preview() }
                EditorButton(title: "+90°") { degrees = min(180, degrees + 90); preview() }
                EditorButton(title: "Reset") { sx = 100; sy = 100; degrees = 0; preview() }
                Spacer()
            }
            HStack {
                Spacer()
                OdyButton("Cancel") { editor.endTransform(apply: false) }.keyboardShortcut(.cancelAction)
                OdyButton("Apply", prominent: true) { editor.endTransform(apply: true) }.keyboardShortcut(.defaultAction)
            }
        }
        .padding(16)
        .frame(width: 300)
    }

    private func preview() { editor.previewTransform(sx: sx / 100, sy: sy / 100, degrees: degrees) }
}

/// Filter › Gaussian Blur… / Zoom Blur… (web `_applyLiveBlur`): live on the active
/// layer (inside the selection if there is one); Apply keeps it as one undo step.
struct EditorBlurSheet: View {
    enum Kind: String, Identifiable { case gaussian, zoom; var id: String { rawValue } }
    let editor: EditorModel
    let kind: Kind
    @Environment(\.dismiss) private var dismiss
    @State private var value: Double
    @State private var base: EditorLayer?

    init(editor: EditorModel, kind: Kind) {
        self.editor = editor
        self.kind = kind
        _value = State(initialValue: kind == .gaussian ? 6 : 15)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            EditorSectionTitle(kind == .gaussian ? "Gaussian Blur" : "Zoom Blur")
            if kind == .gaussian {
                EditorSlider(label: "Radius", value: $value, range: 0...100, onEditingChanged: { if !$0 { render() } }) { "\(Int($0))px" }
            } else {
                EditorSlider(label: "Strength", value: $value, range: 1...50, onEditingChanged: { if !$0 { render() } }) { "\(Int($0))" }
            }
            HStack {
                Spacer()
                OdyButton("Cancel") {
                    if let base { editor.cancelLive(to: base) }
                    dismiss()
                }
                .keyboardShortcut(.cancelAction)
                OdyButton("Apply", prominent: true) {
                    editor.commitLive(kind == .gaussian ? "Gaussian blur" : "Zoom blur")
                    dismiss()
                }
                .keyboardShortcut(.defaultAction)
            }
        }
        .padding(20)
        .frame(width: 340)
        .onAppear {
            editor.commitLive("Adjust")
            base = editor.doc.activeLayer
            render()
        }
    }

    private func render() {
        guard let base else { return }
        editor.previewBlur(kind == .gaussian ? .gaussian(radius: value) : .zoom(strength: value), base: base)
    }
}

/// A layer's FX popover (web: fx/adj-popup.js): Brightness / Contrast,
/// Hue / Saturation, Levels and Color Balance, non-destructive.
struct EditorAdjustmentsPopover: View {
    let editor: EditorModel
    let layerID: Int

    private var adj: EditorAdjustments { editor.doc.layers.first { $0.id == layerID }?.adjustments ?? EditorAdjustments() }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 8) {
                EditorSectionTitle("Brightness / Contrast")
                pct("Brightness", \.brightness)
                pct("Contrast", \.contrast)
                EditorSectionTitle("Hue / Saturation")
                pct("Saturation", \.saturation)
                slider("Hue", \.hue, -180...180) { "\(Int($0))°" }
                EditorSectionTitle("Levels")
                slider("Input black", \.inBlack, 0...254) { "\(Int($0))" }
                slider("Input white", \.inWhite, 1...255) { "\(Int($0))" }
                slider("Gamma", \.gamma, 0.1...9.9, step: 0.05) { String(format: "%.2f", $0) }
                slider("Output black", \.outBlack, 0...255) { "\(Int($0))" }
                slider("Output white", \.outWhite, 0...255) { "\(Int($0))" }
                EditorSectionTitle("Color Balance")
                ForEach(Array(["Shadows", "Midtones", "Highlights"].enumerated()), id: \.offset) { tone, name in
                    Text(name).font(.ody(10, .semibold)).opacity(0.7)
                    ForEach(Array(["Cyan ↔ Red", "Magenta ↔ Green", "Yellow ↔ Blue"].enumerated()), id: \.offset) { ch, label in
                        slider(label, \.balance[tone * 3 + ch], -100...100) { ($0 > 0 ? "+" : "") + "\(Int($0))" }
                    }
                }
                HStack {
                    Spacer()
                    EditorButton(title: "Reset all", symbol: "arrow.counterclockwise") {
                        editor.setAdjustments(layerID, EditorAdjustments(), commit: true)
                    }
                    .disabled(adj.isIdentity)
                }
            }
            .padding(14)
        }
        .frame(width: 280, height: 520)
    }

    /// 0…2 multipliers shown as −100…+100 (web `fxFilterToSlider`).
    private func pct(_ label: String, _ key: WritableKeyPath<EditorAdjustments, Double>) -> some View {
        EditorSlider(label: label, value: Binding(get: { (adj[keyPath: key] - 1) * 100 }, set: { set(key, 1 + $0 / 100, commit: false) }),
                     range: -100...100, onEditingChanged: { if !$0 { editor.commitLive("Adjustments") } }) {
            ($0 > 0 ? "+" : "") + "\(Int($0))"
        }
    }

    private func slider(_ label: String, _ key: WritableKeyPath<EditorAdjustments, Double>, _ range: ClosedRange<Double>,
                        step: Double = 1, format: @escaping (Double) -> String) -> some View {
        EditorSlider(label: label, value: Binding(get: { adj[keyPath: key] }, set: { set(key, $0, commit: false) }),
                     range: range, step: step, onEditingChanged: { if !$0 { editor.commitLive("Adjustments") } }, format: format)
    }

    private func set(_ key: WritableKeyPath<EditorAdjustments, Double>, _ v: Double, commit: Bool) {
        var a = adj
        a[keyPath: key] = v
        editor.setAdjustments(layerID, a, commit: commit)
    }
}
