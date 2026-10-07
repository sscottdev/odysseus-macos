import AppKit
import SwiftUI

/// Right-hand panel (web: build/right-panel.js + build/controls.js): the active tool's
/// controls (AI tools host ImageEditorAIPanel), then the layer list.
struct EditorSidePanel: View {
    let model: AppModel
    @Bindable var editor: EditorModel
    @Environment(ThemeStore.self) private var theme

    var body: some View {
        let p = theme.palette
        ScrollView {
            VStack(alignment: .leading, spacing: 0) {
                VStack(alignment: .leading, spacing: 8) { controls }
                    .padding(10)
                Rectangle().fill(p.border).frame(height: 1)
                EditorLayersPanel(editor: editor)
            }
        }
        .background(p.panel)
    }

    // MARK: Per-tool controls

    @ViewBuilder private var controls: some View {
        let p = theme.palette
        switch editor.tool {
        case .move:
            EditorSectionTitle("Move")
            EditorHint("Drag to move the active layer. Hold ⌘ to snap to the canvas and other layers' edges and centres.")
        case .crop:
            EditorSectionTitle("Crop")
            if let r = editor.cropRect {
                Text("\(Int(r.width))×\(Int(r.height))").font(.ody(11, .medium))
                HStack(spacing: 4) {
                    EditorButton(title: "Apply", symbol: "checkmark", prominent: true) { editor.applyCrop() }
                    EditorButton(title: "Cancel") { editor.cropRect = nil }
                }
            }
            EditorHint("Drag a box on the canvas. Return applies, Esc cancels.")
        case .brush:
            EditorSectionTitle("Brush")
            HStack {
                Text("Color").font(.ody(11)).foregroundStyle(p.fg.opacity(0.75))
                Spacer()
                ColorPicker("Brush color", selection: Binding(get: { Color(cgColor: editor.color) },
                                                              set: { editor.color = NSColor($0).cgColor }))
                    .labelsHidden()
            }
            sizeSlider
            percent("Opacity", $editor.brushOpacity, 10...100)
            percent("Flow", $editor.brushFlow, 5...100)
            percent("Softness", $editor.brushSoftness, 0...300, help: "Soft brush edge — blurs the stroke's alpha for a feathered fade at the perimeter.")
            if editor.doc.activeLayer?.activeMaskIndex != nil {
                EditorHint("Painting into the selected mask. Pick the layer row to paint pixels.")
            }
        case .eraser:
            EditorSectionTitle("Eraser")
            sizeSlider
            percent("Opacity", $editor.eraserOpacity, 10...100)
            percent("Flow", $editor.eraserFlow, 5...100)
            percent("Softness", $editor.eraserSoftness, 0...300, help: "Soft brush edge — the eraser fades out at the perimeter.")
        case .clone:
            EditorSectionTitle("Clone Stamp", help: "⌥-click to pick the spot to copy from, then paint: each stroke copies from the source at the same offset.")
            sizeSlider
            percent("Opacity", $editor.brushOpacity, 10...100)
            percent("Softness", $editor.brushSoftness, 0...300)
            EditorHint(editor.cloneSource == nil ? "⌥-click to set a clone source." : "Source set. ⌥-click again to move it.")
        case .lasso:
            EditorSectionTitle("Lasso")
            selectionActions
            EditorHint("Draw a freehand selection. Shift adds, Option subtracts. Esc clears.")
        case .wand:
            EditorSectionTitle("Magic Wand")
            modeRow
            EditorSlider(label: "Tolerance", value: $editor.wandTolerance, range: 0...100) { "\(Int($0))" }
            selectionActions
            EditorHint("Click a region to select similar pixels. Shift+click adds, Option+click subtracts. Esc clears.")
        case .sam:
            modeRow
            aiPanel
            selectionActions
        case .inpaint:
            EditorSectionTitle("Inpaint", help: "Brush the area you want the AI to redraw. Paint adds to the mask, Erase subtracts (or hold ⌃⌥ to flip for one stroke). Generate fills it with your prompt; Remove fills it with the surrounding background.")
            HStack(spacing: 6) {
                SectionHeader("Mask brush")
                ColorPicker("Mask colour", selection: Binding(get: { editor.maskTint.map { Color(cgColor: $0) } ?? p.accent },
                                                               set: { editor.maskTint = NSColor($0).cgColor }))
                    .labelsHidden().help("Mask overlay colour — purely visual")
            }
            EditorSegments(options: [(false, "Paint"), (true, "Erase")], selection: $editor.maskErase)
            sizeSlider
            HStack(spacing: 4) {
                EditorButton(title: editor.maskVisible ? "Hide" : "Show", symbol: editor.maskVisible ? "eye" : "eye.slash") {
                    editor.maskVisible.toggle()
                }
                EditorButton(title: "Invert", symbol: "arrow.left.arrow.right") { editor.invertMask() }
                EditorButton(title: "Clear", symbol: "xmark") { editor.clearMask() }
            }
            Rectangle().fill(p.border).frame(height: 1).padding(.vertical, 2)
            aiPanel
            inpaintTuner
        case .rembg:
            aiPanel
            cutoutTuner
        case .sharpen, .enhance:
            aiPanel
        }
    }

    private var sizeSlider: some View {
        EditorSlider(label: editor.tool == .inpaint ? "Mask brush size" : "Size", value: $editor.brushSlider, range: 0...1000,
                     help: "Brush diameter (log scale 1→800px). [ and ] change it by 10%.") { _ in "\(Int(editor.brushSize))px" }
    }

    private func percent(_ label: String, _ value: Binding<Double>, _ range: ClosedRange<Double>, help: String? = nil) -> some View {
        EditorSlider(label: label, value: value, range: range, help: help) { "\(Int($0))%" }
    }

    private var modeRow: some View {
        EditorSegments(options: [(EditorSelection.Mode.replace, "New"), (.add, "+ Add"), (.subtract, "− Sub")],
                       selection: $editor.wandMode)
    }

    @ViewBuilder private var selectionActions: some View {
        if editor.selection != nil {
            EditorSlider(label: "Feather", value: $editor.selectionFeather, range: 0...200,
                         help: "Soften the selection edge before Erase, Copy Layer, To Mask and filters.") { "\(Int($0))px" }
            EditorSlider(label: "Edge stroke", value: $editor.selectionGrow, range: -40...40,
                         help: "Expand (+) or contract (−) the selection before baking.") { ($0 > 0 ? "+" : "") + "\(Int($0))px" }
            FlowLayout(spacing: 4) {
                EditorButton(title: editor.selectionVisible ? "Hide" : "Show",
                             symbol: editor.selectionVisible ? "eye" : "eye.slash") { editor.selectionVisible.toggle() }
                EditorButton(title: "Clear", symbol: "xmark") { editor.deselect() }
                EditorButton(title: "Invert", symbol: "arrow.left.arrow.right") { editor.invertSelection() }
                EditorButton(title: "Erase", symbol: "trash") { editor.deleteSelection() }
                EditorButton(title: "Copy Layer", symbol: "square.on.square") { editor.copySelectionToLayer() }
                EditorButton(title: "To Mask", symbol: "paintbrush") { editor.selectionToMask() }
            }
        }
    }

    private var aiPanel: some View {
        let doc = editor.doc
        return ImageEditorAIPanel(
            model: model,
            image: NSImage(cgImage: editor.flattened, size: NSSize(width: doc.width, height: doc.height)),
            mask: editor.tool == .inpaint ? editor.mergedMask.map { NSImage(cgImage: $0, size: .zero) } : nil,
            selection: editor.selection.map { NSImage(cgImage: $0.mask, size: .zero) },
            foreground: editor.aiTool == .harmonize ? editor.foreground.map { NSImage(cgImage: $0, size: .zero) } : nil,
            tool: Binding(get: { editor.aiTool }, set: { editor.pickAITool($0) }),
            onResult: { img in
                if let cg = img.editorCG { editor.apply(EditorAIOutput(image: cg, name: editor.aiTool.layerName, kind: .layer)) }
            },
            onOutput: { editor.apply($0) })
    }

    // MARK: Post-run edge tuners

    @ViewBuilder private var inpaintTuner: some View {
        let p = theme.palette
        Rectangle().fill(p.border).frame(height: 1).padding(.vertical, 2)
        EditorSectionTitle("Postprocess", help: "Live edge trimming for the last inpaint result. Edge feather softens the boundary; Edge stroke grows (+) or shrinks (−) it into the AI buffer generated around your brush.")
        if let t = editor.inpaintTuner {
            tuner("Edge feather", $editor.inpaintFeather, 0...200, signed: false) { editor.retuneInpaint(commit: $0) }
            tuner("Edge stroke", $editor.inpaintEdge, Double(-t.padding)...Double(t.padding), signed: true) { editor.retuneInpaint(commit: $0) }
        } else {
            EditorHint("Available after Generate.")
        }
    }

    @ViewBuilder private var cutoutTuner: some View {
        let p = theme.palette
        Rectangle().fill(p.border).frame(height: 1).padding(.vertical, 2)
        EditorSectionTitle("Edge cleanup", help: "Live-applied to the last background-removed layer. Feather softens the edge; Edge nudges it inward (−) or outward (+).")
        if editor.cutoutTuner != nil {
            tuner("Feather", $editor.cutoutFeather, 0...20, signed: false) { editor.retuneCutout(commit: $0) }
            tuner("Edge", $editor.cutoutGrow, -10...10, signed: true) { editor.retuneCutout(commit: $0) }
        } else {
            EditorHint("Available after Bg Remove.")
        }
    }

    /// A slider that re-derives the layer live and records one undo step on release.
    private func tuner(_ label: String, _ value: Binding<Double>, _ range: ClosedRange<Double>, signed: Bool,
                       apply: @escaping (Bool) -> Void) -> some View {
        EditorSlider(label: label, value: Binding(get: { value.wrappedValue }, set: {
            value.wrappedValue = $0
            apply(false)
        }), range: range, onEditingChanged: { editing in if !editing { apply(true) } }) { v in
            (signed && v > 0 ? "+" : "") + "\(Int(v))px"
        }
    }
}

// MARK: - Layers (web: editor/layer-panel.js, wire-merge-buttons.js)

private struct EditorLayersPanel: View {
    @Bindable var editor: EditorModel
    @Environment(ThemeStore.self) private var theme
    @State private var renaming: Int?
    @State private var renameText = ""
    @State private var fxLayer: Int?

    var body: some View {
        let p = theme.palette
        VStack(alignment: .leading, spacing: 4) {
            HStack(spacing: 2) {
                SectionHeader("Layers")
                Spacer()
                OdyIconButton(symbol: "arrow.down.to.line", label: "Merge down") {
                    if let i = editor.doc.activeIndex { editor.edit("Merge down") { $0.mergeDown(at: i) } }
                }
                OdyIconButton(symbol: "square.3.layers.3d.down.right", label: "Merge all visible") {
                    editor.edit("Merge all") { $0.mergeAllVisible() }
                }
                OdyIconButton(symbol: "square.stack.3d.up", label: "Flatten copy (keeps originals)") {
                    editor.edit("Flatten copy") { $0.flattenCopy() }
                }
                EditorButton(title: "Add", symbol: "plus") { editor.addLayer() }.help("Add empty layer")
            }
            ForEach(Array(editor.doc.layers.enumerated().reversed()), id: \.element.id) { index, layer in
                row(layer, index: index)
                ForEach(layer.masks) { mask in maskRow(layer, mask) }
            }
        }
        .padding(10)
        .foregroundStyle(p.fg)
    }

    private func row(_ layer: EditorLayer, index: Int) -> some View {
        let p = theme.palette
        let active = layer.id == editor.doc.activeLayerID && layer.activeMaskID == nil
        let parentOfActiveMask = layer.id == editor.doc.activeLayerID && layer.activeMaskID != nil
        return VStack(alignment: .leading, spacing: 4) {
            HStack(spacing: 6) {
                Button { editor.toggleVisible(layer.id) } label: {
                    Image(systemName: layer.visible ? "eye" : "eye.slash").font(.system(size: 11))
                        .foregroundStyle(layer.visible ? p.fg.opacity(0.8) : p.muted).frame(width: 16)
                }
                .buttonStyle(.plain).accessibilityLabel(layer.visible ? "Hide \(layer.name)" : "Show \(layer.name)")
                Image(decorative: layer.image, scale: 1).resizable().interpolation(.medium).scaledToFit()
                    .frame(width: 28, height: 28)
                    .background(p.tint(8), in: .rect(cornerRadius: 3))
                    .overlay(RoundedRectangle(cornerRadius: 3).stroke(p.border))
                if renaming == layer.id {
                    TextField("Name", text: $renameText).textFieldStyle(.plain).font(.ody(11))
                        .onSubmit { editor.rename(layer.id, to: renameText); renaming = nil }
                        .onExitCommand { renaming = nil }
                } else {
                    Text(layer.name).font(.ody(11, active ? .semibold : .regular)).lineLimit(1).truncationMode(.middle)
                        .onTapGesture(count: 2) { renameText = layer.name; renaming = layer.id }
                }
                Spacer(minLength: 0)
                Button { fxLayer = layer.id } label: {
                    Text("FX").font(.ody(9, .bold))
                        .foregroundStyle(layer.adjustments.isIdentity ? p.muted : p.accent)
                        .padding(.horizontal, 4).padding(.vertical, 2)
                        .background(layer.adjustments.isIdentity ? .clear : p.accent.opacity(0.14), in: .rect(cornerRadius: 4))
                }
                .buttonStyle(.plain).help("Adjustments").accessibilityLabel("Adjustments for \(layer.name)")
                .popover(isPresented: Binding(get: { fxLayer == layer.id }, set: { if !$0 { fxLayer = nil } }), arrowEdge: .leading) {
                    EditorAdjustmentsPopover(editor: editor, layerID: layer.id)
                }
                Menu {
                    Button("Rename") { renameText = layer.name; renaming = layer.id }
                    Button("Duplicate") { editor.layerAction(layer.id, "Duplicate layer") { $0.duplicateLayer(at: $1) } }
                    Button("Add mask") { editor.layerAction(layer.id, "Add mask") { $0.addMask(toLayerAt: $1) } }
                    Divider()
                    Button("Move up") { editor.layerAction(layer.id, "Move layer") { $0.moveLayer(from: $1, to: $1 + 1) } }
                        .disabled(index == editor.doc.layers.count - 1)
                    Button("Move down") { editor.layerAction(layer.id, "Move layer") { $0.moveLayer(from: $1, to: $1 - 1) } }
                        .disabled(index == 0)
                    Button("Merge down") { editor.layerAction(layer.id, "Merge down") { $0.mergeDown(at: $1) } }
                        .disabled(index == 0)
                    Divider()
                    Button("Delete", role: .destructive) { editor.layerAction(layer.id, "Delete layer") { $0.deleteLayer(at: $1) } }
                } label: {
                    Image(systemName: "ellipsis").font(.system(size: 11, weight: .medium)).frame(width: 20, height: 20)
                        .contentShape(.rect)
                }
                .menuStyle(.button).buttonStyle(.plain).menuIndicator(.hidden).fixedSize()
                .accessibilityLabel("Layer actions for \(layer.name)")
            }
            if active {
                HStack(spacing: 6) {
                    Text("Opacity").font(.ody(9)).foregroundStyle(p.muted)
                    Slider(value: Binding(get: { layer.opacity }, set: { editor.setOpacity(layer.id, $0) }), in: 0...1) { editing in
                        if !editing { editor.commitLive("Layer opacity") }
                    }
                    .controlSize(.mini).tint(p.accent).accessibilityLabel("Opacity of \(layer.name)")
                    Text("\(Int(layer.opacity * 100))%").font(.ody(9)).foregroundStyle(p.muted).monospacedDigit().frame(width: 30, alignment: .trailing)
                }
            }
        }
        .padding(.horizontal, 6).padding(.vertical, 5)
        .background(active ? p.accent.opacity(0.14) : (parentOfActiveMask ? p.tint(5) : .clear), in: .rect(cornerRadius: 6))
        .overlay(RoundedRectangle(cornerRadius: 6).stroke(active ? p.accent.opacity(0.4) : .clear))
        .contentShape(.rect)
        .onTapGesture { editor.selectLayer(layer.id) }
        .draggable(String(layer.id))
        .dropDestination(for: String.self) { ids, _ in
            guard let id = ids.first.flatMap(Int.init), let from = editor.doc.layers.firstIndex(where: { $0.id == id }) else { return false }
            editor.edit("Move layer") { $0.moveLayer(from: from, to: index) }
            return true
        }
    }

    private func maskRow(_ layer: EditorLayer, _ mask: EditorMask) -> some View {
        let p = theme.palette
        let active = layer.id == editor.doc.activeLayerID && layer.activeMaskID == mask.id
        return HStack(spacing: 6) {
            Image(systemName: "arrow.turn.down.right").font(.system(size: 9)).foregroundStyle(p.muted)
            Button { editor.toggleMask(layer.id, mask.id) } label: {
                Image(systemName: mask.visible ? "eye" : "eye.slash").font(.system(size: 10))
                    .foregroundStyle(mask.visible ? p.fg.opacity(0.8) : p.muted)
            }
            .buttonStyle(.plain).accessibilityLabel(mask.visible ? "Hide \(mask.name)" : "Show \(mask.name)")
            Image(systemName: "circle.lefthalf.filled").font(.system(size: 10)).foregroundStyle(p.accent)
            Text(mask.name).font(.ody(10, active ? .semibold : .regular)).lineLimit(1)
            Spacer(minLength: 0)
            Button { editor.deleteMask(layer.id, mask.id) } label: {
                Image(systemName: "xmark").font(.system(size: 9, weight: .semibold)).foregroundStyle(p.muted).frame(width: 16, height: 16)
            }
            .buttonStyle(.plain).accessibilityLabel("Delete \(mask.name)")
        }
        .padding(.leading, 14).padding(.trailing, 6).padding(.vertical, 3)
        .background(active ? p.accent.opacity(0.14) : .clear, in: .rect(cornerRadius: 6))
        .contentShape(.rect)
        .onTapGesture { editor.selectLayer(layer.id, mask: mask.id) }
    }
}
