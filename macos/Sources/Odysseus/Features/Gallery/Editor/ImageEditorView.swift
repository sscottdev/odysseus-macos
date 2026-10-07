import AppKit
import OdysseusKit
import SwiftUI

/// The gallery's Edit tab (web: static/js/galleryEditor.js `_buildEditor`): top bar,
/// tool palette, zoomable canvas, and the controls + layers panel. `imageID` enables
/// "Save over original"; without it Save adds a copy to the gallery.
struct ImageEditorView: View {
    let model: AppModel
    let source: EditorModel.Source
    var imageID: String? = nil
    var onSaved: (() -> Void)? = nil

    @State private var editor: EditorModel?

    var body: some View {
        Group {
            if let editor {
                Loadable(state: editor.state, retry: { Task { await editor.load() } }) { _ in
                    EditorScreen(model: model, editor: editor)
                }
            } else {
                Color.clear
            }
        }
        .task(id: source) {
            let e = EditorModel(client: model.client, source: source, imageID: imageID)
            e.onSaved = onSaved
            editor = e
            await e.load()
        }
    }
}

private struct EditorScreen: View {
    let model: AppModel
    @Bindable var editor: EditorModel
    @Environment(ThemeStore.self) private var theme
    @State private var showHistory = false
    @State private var showShortcuts = false
    @State private var keyMonitor: Any?
    @State private var canvasSize = false
    @State private var blur: EditorBlurSheet.Kind?

    var body: some View {
        let p = theme.palette
        VStack(spacing: 0) {
            topbar
            Rectangle().fill(p.border).frame(height: 1)
            HStack(spacing: 0) {
                EditorToolbar(editor: editor)
                Rectangle().fill(p.border).frame(width: 1)
                EditorCanvasArea(editor: editor)
                Rectangle().fill(p.border).frame(width: 1)
                EditorSidePanel(model: model, editor: editor).frame(width: 256)
            }
        }
        .background(p.bg)
        .overlay(alignment: .bottom) { toast }
        .onAppear(perform: installKeys)
        .onDisappear(perform: removeKeys)
        .sheet(isPresented: $canvasSize) { EditorCanvasSizeSheet(editor: editor) }
        .sheet(item: $blur) { EditorBlurSheet(editor: editor, kind: $0) }
    }

    // MARK: Top bar (web: build/topbar.js)

    private var topbar: some View {
        let p = theme.palette
        return HStack(spacing: 4) {
            Text("ALPHA").font(.ody(9, .bold)).tracking(1).foregroundStyle(p.accent)
                .padding(.horizontal, 6).padding(.vertical, 3)
                .background(p.accent.opacity(0.16), in: .rect(cornerRadius: 4))
                .overlay(RoundedRectangle(cornerRadius: 4).stroke(p.accent.opacity(0.4)))
                .help("This editor is in active development — expect rough edges")
            EditorStackedButton(glyph: "arrow.uturn.backward", label: "Undo") { editor.undo() }
                .disabled(!editor.history.canUndo).opacity(editor.history.canUndo ? 1 : 0.4)
            EditorStackedButton(glyph: "arrow.uturn.forward", label: "Redo") { editor.redo() }
                .disabled(!editor.history.canRedo).opacity(editor.history.canRedo ? 1 : 0.4)
            EditorStackedButton(glyph: "clock.arrow.circlepath", label: "History") { showHistory.toggle() }
                .popover(isPresented: $showHistory, arrowEdge: .bottom) { EditorHistoryList(editor: editor) }
            separator
            EditorStackedButton(glyph: "minus", label: "Out") { zoom(by: 1 / 1.25) }
            Text("\(Int((editor.zoom * 100).rounded()))%").font(.ody(11, .medium)).monospacedDigit()
                .foregroundStyle(p.fg.opacity(0.8)).frame(minWidth: 44)
                .accessibilityLabel("Zoom \(Int((editor.zoom * 100).rounded())) percent")
            EditorStackedButton(glyph: "plus", label: "In") { zoom(by: 1.25) }
            separator
            EditorStackedButton(glyph: "arrow.down.right.and.arrow.up.left", label: "Fit") { editor.fitRequested = true }
            EditorStackedButton(glyph: "1.magnifyingglass", label: "Scale") { editor.zoom = 1 }
            Spacer(minLength: 8)
            Text(verbatim: "\(editor.doc.width)×\(editor.doc.height)").font(.ody(10)).foregroundStyle(p.muted).help("Canvas size")
            Menu {
                Button("Canvas…") { canvasSize = true }
                Button("Transform layer…") { editor.beginTransform() }
                    .disabled(editor.doc.activeLayer == nil)
                Divider()
                Button("Rotate 90° CW") { editor.rotate(90) }
                Button("Rotate 90° CCW") { editor.rotate(270) }
                Button("Rotate 180°") { editor.rotate(180) }
                Button("Flip horizontal") { editor.flip(.horizontal) }
                Button("Flip vertical") { editor.flip(.vertical) }
                Divider()
                Button("Upscale canvas 2×") { editor.upscaleCanvas(2) }
                Button("Upscale canvas 4×") { editor.upscaleCanvas(4) }
            } label: { menuLabel("Image") }
                .menuStyle(.button).buttonStyle(.plain).menuIndicator(.hidden).fixedSize()
                .accessibilityLabel("Image actions")
                .popover(isPresented: Binding(get: { editor.transformBase != nil }, set: { if !$0 { editor.endTransform(apply: false) } }),
                         arrowEdge: .bottom) { EditorTransformPanel(editor: editor) }
            Menu {
                Section("Blur") {
                    Button("Gaussian Blur…") { blur = .gaussian }
                    Button("Zoom Blur…") { blur = .zoom }
                }
            } label: { menuLabel("Filter") }
                .menuStyle(.button).buttonStyle(.plain).menuIndicator(.hidden).fixedSize()
                .accessibilityLabel("Filters")
                .disabled(editor.doc.activeLayer == nil)
            separator
            OdyIconButton(symbol: "keyboard", label: "Keyboard shortcuts (?)") { showShortcuts.toggle() }
                .popover(isPresented: $showShortcuts, arrowEdge: .bottom) { EditorShortcutsList() }
            EditorButton(title: "Import", symbol: "plus") { editor.pickImport() }.help("Import image as layer")
            Menu {
                Button(editor.imageID == nil ? "Save to gallery" : "Save over original") { Task { await editor.save() } }
                    .keyboardShortcut("s", modifiers: .command)
                Button("Save as copy") { Task { await editor.saveCopy() } }
                    .keyboardShortcut("s", modifiers: [.command, .shift])
                Divider()
                Button("Export PNG or JPEG…") { editor.export() }
                    .keyboardShortcut("e", modifiers: [.command, .shift])
                Section("Project") {
                    Button("Save project (.json)…") { editor.saveProjectFile() }
                    Button("Load project…") { editor.loadProjectFile() }
                }
            } label: {
                HStack(spacing: 4) {
                    if editor.busy != nil { ProgressView().controlSize(.mini).scaleEffect(0.7).frame(width: 10, height: 10) }
                    Text(editor.busy ?? "Save").font(.ody(11, .semibold))
                    Image(systemName: "chevron.down").font(.system(size: 8, weight: .bold)).opacity(0.7)
                }
                .foregroundStyle(p.accent)
                .padding(.horizontal, 10).frame(height: 26)
                .background(p.accent.opacity(0.15), in: .rect(cornerRadius: 6))
                .overlay(RoundedRectangle(cornerRadius: 6).stroke(p.accent.opacity(0.6)))
                .contentShape(.rect)
            }
            .menuStyle(.button).buttonStyle(.plain).menuIndicator(.hidden).fixedSize()
            .accessibilityLabel("Save options")
        }
        .padding(.horizontal, 10).padding(.vertical, 5)
        .background(p.panel)
    }

    private var separator: some View {
        Rectangle().fill(theme.palette.border).frame(width: 1, height: 16).padding(.horizontal, 4)
    }

    private func menuLabel(_ title: String) -> some View {
        let p = theme.palette
        return HStack(spacing: 4) {
            Text(title).font(.ody(11, .medium))
            Image(systemName: "chevron.down").font(.system(size: 8, weight: .bold)).opacity(0.6)
        }
        .foregroundStyle(p.fg.opacity(0.85))
        .padding(.horizontal, 8).frame(height: 24)
        .background(p.tint(6), in: .rect(cornerRadius: 6))
        .overlay(RoundedRectangle(cornerRadius: 6).stroke(p.border))
        .contentShape(.rect)
    }

    private func zoom(by factor: CGFloat) { editor.zoom = min(16, max(0.05, editor.zoom * factor)) }

    @ViewBuilder private var toast: some View {
        if let notice = editor.notice {
            Text(notice).font(.ody(12)).foregroundStyle(theme.palette.fg)
                .padding(.horizontal, 14).padding(.vertical, 8)
                .background(theme.palette.panel, in: .capsule)
                .overlay(Capsule().stroke(theme.palette.border))
                .padding(.bottom, 16)
                .transition(.move(edge: .bottom).combined(with: .opacity))
                .task(id: notice) {
                    try? await Task.sleep(for: .seconds(3))
                    withAnimation(Motion.fast) { editor.notice = nil }
                }
        }
    }

    // MARK: Keyboard (web: editor/keyboard-shortcuts.js)

    private func installKeys() {
        guard keyMonitor == nil else { return }
        let editor = editor
        let toggleShortcuts = { showShortcuts.toggle() }
        keyMonitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { event in
            let code = event.keyCode, chars = event.charactersIgnoringModifiers, flags = event.modifierFlags
            let consumed = MainActor.assumeIsolated { () -> Bool in
                // Typing in a field (prompt, layer rename) keeps its keys.
                if NSApp.keyWindow?.firstResponder is NSText { return false }
                let key: String = switch code {
                case 51, 117: "delete"
                case 36, 76: "return"
                case 53: "escape"
                default: chars?.lowercased() ?? ""
                }
                var mods = EditorShortcuts.Modifiers()
                if flags.contains(.command) { mods.insert(.command) }
                if flags.contains(.shift) { mods.insert(.shift) }
                if flags.contains(.option) { mods.insert(.option) }
                guard let command = EditorShortcuts.command(key: key, modifiers: mods) else { return false }
                return Self.perform(command, editor: editor, toggleShortcuts: toggleShortcuts)
            }
            return consumed ? nil : event
        }
    }

    private func removeKeys() {
        if let keyMonitor { NSEvent.removeMonitor(keyMonitor) }
        keyMonitor = nil
    }

    /// Runs a shortcut; false lets the key through.
    static func perform(_ command: EditorCommand, editor: EditorModel, toggleShortcuts: () -> Void) -> Bool {
        switch command {
        case .undo: editor.undo()
        case .redo: editor.redo()
        case .deselect: editor.deselect()
        case .selectAll: editor.selectAll()
        case .invertSelection: editor.invertSelection()
        case .newLayer: editor.addLayer()
        case .copy: editor.copy()
        case .cut: editor.copy(cut: true)
        case .paste: editor.paste()
        case .deleteSelection:
            guard editor.selection != nil else { return false }
            editor.deleteSelection()
        case .save: Task { await editor.save() }
        case .saveCopy: Task { await editor.saveCopy() }
        case .export: editor.export()
        case let .tool(t): editor.tool = t
        case .brushSmaller: editor.scaleBrush(0.9)
        case .brushBigger: editor.scaleBrush(1.1)
        case .confirm:
            if editor.transformBase != nil { editor.endTransform(apply: true); return true }
            guard editor.cropRect != nil else { return false }
            editor.applyCrop()
        case .cancel:
            if editor.transformBase != nil { editor.endTransform(apply: false) }
            else if editor.cropRect != nil { editor.cropRect = nil } else if editor.selection != nil { editor.deselect() } else { return false }
        case .zoomIn: editor.zoom = min(16, editor.zoom * 1.25)
        case .zoomOut: editor.zoom = max(0.05, editor.zoom / 1.25)
        case .zoomFit: editor.fitRequested = true
        case .zoomActual: editor.zoom = 1
        case .toggleShortcuts: toggleShortcuts()
        case .transform: editor.beginTransform()
        }
        return true
    }
}

/// Glyph over a tiny caps label (web: .ge-stacked-btn).
private struct EditorStackedButton: View {
    @Environment(ThemeStore.self) private var theme
    let glyph: String
    let label: String
    let action: () -> Void
    @State private var hover = false

    var body: some View {
        let p = theme.palette
        Button(action: action) {
            VStack(spacing: 1) {
                Image(systemName: glyph).font(.system(size: 11, weight: .medium))
                Text(label.uppercased()).font(.ody(7, .semibold)).tracking(0.4)
            }
            .foregroundStyle(p.fg.opacity(hover ? 1 : 0.75))
            .frame(minWidth: 34).frame(height: 30)
            .background(hover ? p.tint(8) : .clear, in: .rect(cornerRadius: 6))
            .contentShape(.rect)
        }
        .buttonStyle(.plain)
        .help(label)
        .accessibilityLabel(label)
        .onHover { hover = $0 }
    }
}

// MARK: - Tool palette (web: build/toolbar.js)

private struct EditorToolbar: View {
    let editor: EditorModel
    @Environment(ThemeStore.self) private var theme

    var body: some View {
        let p = theme.palette
        ScrollView(.vertical, showsIndicators: false) {
            VStack(spacing: 2) {
                ForEach(Array(EditorTool.groups.enumerated()), id: \.offset) { index, group in
                    if index > 0 { Rectangle().fill(p.border).frame(height: 1).padding(.vertical, 4).padding(.horizontal, 6) }
                    ForEach(group) { tool in toolButton(tool) }
                }
            }
            .padding(.vertical, 8).padding(.horizontal, 4)
        }
        .frame(width: 60)
        .background(p.panel)
    }

    private func toolButton(_ tool: EditorTool) -> some View {
        let p = theme.palette
        let active = editor.tool == tool
        return Button { editor.tool = tool } label: {
            VStack(spacing: 2) {
                Image(systemName: tool.symbol).font(.system(size: 15, weight: .regular)).frame(height: 18)
                Text(tool.label).font(.ody(9)).lineLimit(1).truncationMode(.tail)
            }
            .frame(maxWidth: .infinity).frame(height: 42)
            .foregroundStyle(active ? p.accent : p.fg.opacity(0.6))
            .background(active ? p.accent.opacity(0.18) : .clear, in: .rect(cornerRadius: 6))
            .overlay(alignment: .topLeading) {
                if tool.isAI {
                    Text("✦").font(.system(size: 10, weight: .bold)).opacity(active ? 1 : 0.7).padding(.leading, 3).padding(.top, 1)
                        .foregroundStyle(active ? p.accent : p.fg.opacity(0.6))
                }
            }
            .overlay(alignment: .topTrailing) {
                if (tool == .lasso || tool == .wand || tool == .sam) && editor.selection != nil && active {
                    Circle().fill(p.accent).frame(width: 5, height: 5).padding(4)
                }
            }
            .contentShape(.rect)
        }
        .buttonStyle(.plain)
        .help(tool.label + (tool.key.map { " (\($0.uppercased()))" } ?? ""))
        .accessibilityLabel(tool.label)
        .accessibilityAddTraits(active ? .isSelected : [])
    }
}

// MARK: - Popovers

/// History panel (web: editor/history-panel.js): every undo step, the current state,
/// then redo steps; click one to jump there.
struct EditorHistoryList: View {
    let editor: EditorModel
    @Environment(ThemeStore.self) private var theme

    var body: some View {
        let p = theme.palette
        let undo = editor.history.undoStack, redo = editor.history.redoStack
        VStack(alignment: .leading, spacing: 2) {
            SectionHeader("History").padding(.bottom, 4)
            if undo.isEmpty && redo.isEmpty {
                Text("No edits yet").font(.ody(11)).foregroundStyle(p.muted)
            }
            ForEach(Array(undo.enumerated()), id: \.offset) { i, entry in
                row(entry.label, entry.date, state: .past) { editor.jump(i - undo.count) }
            }
            row("Current", nil, state: .current) {}
            ForEach(Array(redo.reversed().enumerated()), id: \.offset) { i, entry in
                row(entry.label, entry.date, state: .future) { editor.jump(i + 1) }
            }
        }
        .padding(12)
        .frame(width: 240, alignment: .leading)
        .background(p.panel)
    }

    private enum RowState { case past, current, future }

    private func row(_ label: String, _ date: Date?, state: RowState, action: @escaping () -> Void) -> some View {
        let p = theme.palette
        return OdyRow(selected: state == .current, action: action) {
            Image(systemName: state == .current ? "circle.inset.filled" : "circle").font(.system(size: 8))
                .foregroundStyle(state == .current ? p.accent : p.muted)
            Text(label).font(.ody(11)).foregroundStyle(state == .future ? p.muted : p.fg).lineLimit(1)
            Spacer()
            if let date { Text(date, style: .relative).font(.ody(9)).foregroundStyle(p.muted).lineLimit(1) }
        }
    }
}

/// Keyboard cheatsheet (web: editor/shortcuts-popover.js).
struct EditorShortcutsList: View {
    @Environment(ThemeStore.self) private var theme

    var body: some View {
        let p = theme.palette
        VStack(alignment: .leading, spacing: 6) {
            SectionHeader("Keyboard shortcuts").padding(.bottom, 2)
            ForEach(EditorShortcuts.cheatsheet, id: \.keys) { item in
                HStack(alignment: .firstTextBaseline) {
                    Text(item.keys).font(.ody(11, .semibold)).foregroundStyle(p.accent).frame(width: 120, alignment: .leading)
                    Text(item.action).font(.ody(11)).foregroundStyle(p.fg.opacity(0.85))
                }
            }
        }
        .padding(14)
        .background(p.panel)
    }
}
