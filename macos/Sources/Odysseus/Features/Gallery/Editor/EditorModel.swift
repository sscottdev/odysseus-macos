import AppKit
import Observation
import OdysseusKit
import UniformTypeIdentifiers

/// Editor state and actions (web: static/js/galleryEditor.js + editor/state.js and the
/// wire-* modules): the document with undo history, the active tool and its settings,
/// the selection, live AI edge tuners, and load / save / export.
@MainActor @Observable
final class EditorModel {
    let client: OdysseusClient
    /// What the editor opened: a gallery photo, a blank canvas, or a saved project.
    enum Source: Hashable {
        case image(URL)
        case blank(width: Int, height: Int, name: String)
        case draft(id: String, name: String)
    }

    let source: Source
    let imageID: String?
    var imageURL: URL? { if case let .image(u) = source { u } else { nil } }
    @ObservationIgnored var onSaved: (() -> Void)?

    private(set) var state: LoadState<Void> = .loading
    private(set) var doc = EditorDocument(width: 1, height: 1)
    private(set) var history = EditorHistory<EditorDocument>()

    var tool = EditorTool.brush { didSet { if oldValue != tool { toolChanged(from: oldValue) } } }
    var aiTool = EditorAITool.inpaint

    // Brush / eraser / mask brush (web: state.brushSize, brushOpacity…)
    var color = CGColor(srgbRed: 0.878, green: 0.424, blue: 0.459, alpha: 1)
    var brushSize = 8.0
    var brushOpacity = 100.0
    var brushFlow = 100.0
    var brushSoftness = 100.0
    var eraserOpacity = 100.0
    var eraserFlow = 100.0
    var eraserSoftness = 100.0
    var maskErase = false
    var maskVisible = true
    var maskTint: CGColor?

    // Selection (lasso / wand / SAM)
    var selection: EditorSelection?
    var selectionVisible = true
    var wandTolerance = 24.0
    var wandMode = EditorSelection.Mode.replace
    private(set) var samBusy = false

    // In-progress gestures (document space)
    var stroke: EditorStroke?
    private(set) var lassoDraft: [CGPoint] = []
    var cropRect: CGRect?
    private(set) var guides: [EditorSnapGuide] = []
    @ObservationIgnored private var dragStart: (point: CGPoint, offset: CGPoint)?
    /// The document before a live edit (layer drag, opacity drag, edge tuner); one history entry on commit.
    @ObservationIgnored private var liveBase: EditorDocument?

    // View
    var zoom: CGFloat = 1
    var fitRequested = true
    var notice: String?
    private(set) var busy: String?

    // Live edge tuners for the last AI result (web: state.lastInpaintLayerId / rembgLiveLayer)
    struct InpaintTuner { var layerID: Int; var ai: CGImage; var mask: CGImage; var padding: Int }
    struct CutoutTuner { var layerID: Int; var snapshot: CGImage }
    private(set) var inpaintTuner: InpaintTuner?
    private(set) var cutoutTuner: CutoutTuner?
    var inpaintFeather = 0.0
    var inpaintEdge = 0.0
    var cutoutFeather = 0.0
    var cutoutGrow = 0.0

    // Clone stamp (web: state.cloneSource*): the ⌥-clicked point and its layer, and
    // the active stroke's source snapshot and start.
    var cloneSource: (point: CGPoint, layerID: Int)?
    @ObservationIgnored var cloneStroke: (start: CGPoint, image: CGImage, offset: CGPoint)?
    // Selection refinement applied before baking (web: lasso/wand Feather + Edge stroke).
    var selectionFeather = 0.0
    var selectionGrow = 0.0
    /// The active layer as it was when Transform opened, while the popover previews.
    var transformBase: EditorLayer?
    // Drafts / projects (web: state.draftId, persistTimer)
    var draftID: String?
    var draftName = "Untitled"
    @ObservationIgnored var persistTask: Task<Void, Never>?
    @ObservationIgnored var persistGeneration = 0
    @ObservationIgnored var adjCache: [Int: (src: CGImage, adj: EditorAdjustments, out: CGImage)] = [:]

    @ObservationIgnored private var flatCache: CGImage?
    @ObservationIgnored private var maskCache: CGImage??
    @ObservationIgnored private var foregroundCache: CGImage??
    @ObservationIgnored private var internalClipboard: CGImage?

    init(client: OdysseusClient, source: Source, imageID: String?) {
        self.client = client
        self.source = source
        self.imageID = imageID
    }

    // MARK: Loading

    func load() async {
        state = .loading
        do {
            switch source {
            case let .image(url):
                let (data, response) = try await URLSession.shared.data(from: url)
                if let http = response as? HTTPURLResponse, !(200..<300).contains(http.statusCode) {
                    throw OdysseusError.http(status: http.statusCode, body: "")
                }
                guard let image = EditorRaster.decode(data) else { throw CocoaError(.fileReadCorruptFile) }
                doc = EditorDocument(image: image)
                draftName = url.deletingPathExtension().lastPathComponent
                // Unsaved edits of this photo from an earlier session (web `_findDraftForImage`).
                if let imageID, let found = await findDraft(forImage: imageID) {
                    doc = found
                    notice = "Restored your unsaved edits"
                }
            case let .blank(w, h, name):
                doc = EditorDocument(width: w, height: h)
                doc.addLayer(named: "Background")
                draftName = name
            case let .draft(id, name):
                draftID = id
                draftName = name
                doc = try await loadDraft(id)
            }
            history = EditorHistory()
            fitRequested = true
            state = .loaded(())
        } catch {
            state = .failed("Couldn't open this image: \(AppModel.describe(error))")
        }
    }

    // MARK: History (web: _saveState / undo / redo)

    /// Records the current document under `label`, then applies `change`.
    func edit(_ label: String, _ change: (inout EditorDocument) -> Void) {
        if liveBase != nil { commitLive("Adjust") }
        var next = doc
        change(&next)
        guard next != doc else { return }
        history.record(label, doc)
        set(next)
    }

    private func set(_ next: EditorDocument) {
        doc = next
        flatCache = nil
        maskCache = nil
        foregroundCache = nil
        if let t = inpaintTuner, !doc.layers.contains(where: { $0.id == t.layerID }) { inpaintTuner = nil }
        if let t = cutoutTuner, !doc.layers.contains(where: { $0.id == t.layerID }) { cutoutTuner = nil }
        if let s = selection, s.mask.width != doc.width || s.mask.height != doc.height { selection = nil }
        schedulePersist()
    }

    func undo() { commitLive("Adjust"); if let prev = history.undo(current: doc) { set(prev) } }
    func redo() { commitLive("Adjust"); if let next = history.redo(current: doc) { set(next) } }
    func jump(_ offset: Int) { commitLive("Adjust"); set(history.jump(offset, current: doc)) }

    // MARK: Derived images

    var flattened: CGImage {
        if let flatCache { return flatCache }
        let img = doc.flattened()
        flatCache = img
        return img
    }

    /// Union of the visible masks (what inpaint sends), cached per document state.
    var mergedMask: CGImage? {
        if let maskCache { return maskCache }
        let m = doc.mergedMask()
        maskCache = .some(m)
        return m
    }

    /// Pasted-layer shape for Harmonize, cached per document state.
    var foreground: CGImage? {
        if let foregroundCache { return foregroundCache }
        let f = doc.foreground()
        foregroundCache = .some(f)
        return f
    }

    // MARK: Layers

    func selectLayer(_ id: Int, mask: Int? = nil) {
        guard let i = doc.layers.firstIndex(where: { $0.id == id }) else { return }
        var next = doc
        next.activeLayerID = id
        next.layers[i].activeMaskID = mask
        set(next)  // selection changes aren't history entries
    }

    func addLayer() { edit("Add layer") { $0.addLayer(named: "Layer \($0.layers.count)") } }

    func toggleVisible(_ id: Int) {
        edit("Toggle visibility") { d in
            if let i = d.layers.firstIndex(where: { $0.id == id }) { d.layers[i].visible.toggle() }
        }
    }

    /// Live opacity while dragging; `commitLive("Layer opacity")` when the drag ends.
    func setOpacity(_ id: Int, _ value: Double) {
        guard let i = doc.layers.firstIndex(where: { $0.id == id }) else { return }
        var next = doc
        next.layers[i].opacity = value
        live(next)
    }

    /// Applies an in-between state without a history entry; the first one remembers where it started.
    func live(_ next: EditorDocument) {
        if liveBase == nil { liveBase = doc }
        set(next)
    }

    /// Ends a live edit: one undo step back to where it started.
    func commitLive(_ label: String) {
        guard let base = liveBase else { return }
        liveBase = nil
        if base != doc { history.record(label, base) }
    }

    func rename(_ id: Int, to name: String) {
        let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }
        edit("Rename layer") { d in
            if let i = d.layers.firstIndex(where: { $0.id == id }) { d.layers[i].name = trimmed }
        }
    }

    func layerAction(_ id: Int, _ label: String, _ body: (inout EditorDocument, Int) -> Void) {
        guard let i = doc.layers.firstIndex(where: { $0.id == id }) else { return }
        edit(label) { body(&$0, i) }
    }

    func toggleMask(_ layerID: Int, _ maskID: Int) {
        edit("Toggle mask") { d in
            guard let i = d.layers.firstIndex(where: { $0.id == layerID }),
                  let m = d.layers[i].masks.firstIndex(where: { $0.id == maskID }) else { return }
            d.layers[i].masks[m].visible.toggle()
        }
    }

    func deleteMask(_ layerID: Int, _ maskID: Int) {
        edit("Delete mask") { d in
            guard let i = d.layers.firstIndex(where: { $0.id == layerID }) else { return }
            d.layers[i].masks.removeAll { $0.id == maskID }
            if d.layers[i].activeMaskID == maskID { d.layers[i].activeMaskID = nil }
        }
    }

    // MARK: Tools

    private func toolChanged(from old: EditorTool) {
        if old == .crop { cropRect = nil }
        lassoDraft = []
        switch tool {
        case .inpaint:
            aiTool = .inpaint
            // Mask brush paints into the active layer's mask (web: ensureActiveMaskLayer on entry).
            if doc.activeLayer?.activeMaskIndex == nil { edit("Add mask") { _ = $0.ensureActiveMask() } }
            if brushSize < 30 { brushSize = 40 }
        case .brush, .eraser:
            // Leaving inpaint: paint pixels again unless the user picked a mask row.
            if old == .inpaint, let i = doc.activeIndex {
                var next = doc
                next.layers[i].activeMaskID = nil
                set(next)
            }
        case .rembg: aiTool = .removeBackground
        case .sharpen: aiTool = .sharpen
        case .sam: aiTool = .sam
        case .enhance: if [.inpaint, .removeBackground, .sharpen, .sam].contains(aiTool) { aiTool = .upscale }
        default: break
        }
    }

    /// The AI panel's own picker drives the toolbar too.
    func pickAITool(_ t: EditorAITool) {
        aiTool = t
        let mapped: EditorTool = switch t {
        case .inpaint: .inpaint
        case .removeBackground: .rembg
        case .sharpen: .sharpen
        case .sam: .sam
        default: .enhance
        }
        if tool != mapped { tool = mapped }
        aiTool = t
    }

    /// Brush diameter on the web's log slider (0–1000 ↔ 1–800px).
    var brushSlider: Double {
        get { log(max(1, brushSize)) / log(800) * 1000 }
        set { brushSize = max(1, min(800, exp(newValue / 1000 * log(800)).rounded())) }
    }

    func scaleBrush(_ factor: Double) { brushSize = max(1, min(800, (brushSize * factor).rounded())) }

    // MARK: Canvas gestures (web: canvas-events.js + tools/*.js)

    func pointerDown(_ p: CGPoint, modifiers: NSEvent.ModifierFlags) {
        switch tool {
        case .brush, .eraser, .inpaint:
            guard doc.activeLayer != nil else { return }
            stroke = makeStroke(at: p, flip: modifiers.contains([.control, .option]))
        case .clone:
            beginClone(at: p, modifiers: modifiers)
        case .lasso:
            lassoDraft = [p]
        case .move:
            guard let l = doc.activeLayer else { return }
            dragStart = (p, l.offset)
        case .crop:
            cropRect = CGRect(origin: p, size: .zero)
            dragStart = (p, .zero)
        default: break
        }
    }

    func pointerDragged(_ p: CGPoint, modifiers: NSEvent.ModifierFlags) {
        switch tool {
        case .brush, .eraser, .inpaint, .clone:
            if let last = stroke?.points.last, hypot(last.x - p.x, last.y - p.y) >= 0.5 { stroke?.points.append(p) }
        case .lasso:
            if let last = lassoDraft.last, hypot(last.x - p.x, last.y - p.y) >= 1 { lassoDraft.append(p) }
        case .move:
            guard let start = dragStart, let i = doc.activeIndex else { return }
            var origin = CGPoint(x: (start.offset.x + p.x - start.point.x).rounded(),
                                 y: (start.offset.y + p.y - start.point.y).rounded())
            // ⌘ (web: Ctrl) snaps to canvas and other-layer edges / centres.
            if modifiers.contains(.command) {
                let frame = CGRect(origin: origin, size: doc.layers[i].frame.size)
                let others = doc.layers.filter { $0.visible && $0.id != doc.layers[i].id }.map(\.frame)
                let snap = EditorSnap.compute(frame: frame, others: others, canvas: doc.size, zoom: zoom)
                origin = snap.origin
                guides = snap.guides
            } else {
                guides = []
            }
            var next = doc
            next.layers[i].offset = origin
            live(next)
        case .crop:
            guard let start = dragStart?.point else { return }
            let r = CGRect(x: min(start.x, p.x), y: min(start.y, p.y), width: abs(p.x - start.x), height: abs(p.y - start.y))
            cropRect = r.intersection(CGRect(origin: .zero, size: doc.size))
        default: break
        }
    }

    func pointerUp(_ p: CGPoint, modifiers: NSEvent.ModifierFlags, moved: Bool) {
        switch tool {
        case .brush, .eraser, .inpaint:
            guard let s = stroke else { return }
            stroke = nil
            let label = tool == .inpaint ? (s.erase ? "Erase mask" : "Paint mask") : (tool == .eraser ? "Erase" : "Brush stroke")
            edit(label) { $0.paint(s) }
        case .clone:
            endClone()
        case .lasso:
            let pts = lassoDraft
            lassoDraft = []
            if pts.count >= 3 {
                let sel = EditorSelection.polygon(pts, width: doc.width, height: doc.height)
                selection = combine(sel, modifiers)
                selectionVisible = true
            } else if !moved {
                selection = nil
            }
        case .wand:
            wandClick(p, modifiers: modifiers)
        case .sam:
            Task { await samClick(p, modifiers: modifiers) }
        case .move:
            guides = []
            dragStart = nil
            commitLive("Move layer")
        case .crop:
            dragStart = nil
            if let r = cropRect, r.width < 2 || r.height < 2 { cropRect = nil }
        default: break
        }
    }

    private func makeStroke(at p: CGPoint, flip: Bool) -> EditorStroke {
        switch tool {
        case .eraser:
            return EditorStroke(points: [p], size: brushSize, alpha: eraserOpacity / 100 * eraserFlow / 100,
                                blur: eraserSoftness / 100 * brushSize / 2, erase: true)
        case .inpaint:
            return EditorStroke(points: [p], size: brushSize, erase: maskErase != flip)
        default:
            return EditorStroke(points: [p], size: brushSize, color: color, alpha: brushOpacity / 100 * brushFlow / 100,
                                blur: brushSoftness / 100 * brushSize / 2)
        }
    }

    private func mode(_ modifiers: NSEvent.ModifierFlags) -> EditorSelection.Mode {
        modifiers.contains(.shift) ? .add : modifiers.contains(.option) ? .subtract : wandMode
    }

    /// `sel` merged into the current selection by mode (Shift adds, Option subtracts).
    private func combine(_ sel: EditorSelection, _ modifiers: NSEvent.ModifierFlags) -> EditorSelection? {
        guard let current = selection else { return mode(modifiers) == .subtract ? nil : sel }
        return current.combined(with: sel, mode(modifiers))
    }

    private func wandClick(_ p: CGPoint, modifiers: NSEvent.ModifierFlags) {
        guard let layer = doc.activeLayer else { return }
        // Clicking inside the selection with no modifier deselects (web wand.js).
        if mode(modifiers) == .replace, let s = selection, s.contains(p) {
            selection = nil
            return
        }
        guard let hit = EditorSelection.wand(layer: layer, seed: p, tolerance: Int(wandTolerance),
                                             width: doc.width, height: doc.height) else { return }
        selection = combine(hit, modifiers)
        selectionVisible = true
    }

    private func samClick(_ p: CGPoint, modifiers: NSEvent.ModifierFlags) async {
        guard !samBusy, let layer = doc.activeLayer else { return }
        samBusy = true
        defer { samBusy = false }
        let local = CGPoint(x: p.x - layer.offset.x, y: p.y - layer.offset.y)
        do {
            let reply = try await client.imageEditorMask(image: EditorRaster.encode(layer.image),
                                                         points: [(x: local.x, y: local.y, label: 1)])
            guard let png = reply.mask, let img = EditorRaster.decode(png) else {
                notice = "SAM returned an empty mask"
                return
            }
            let ctx = EditorRaster.context(doc.width, doc.height)
            ctx.drawUpright(Self.alphaFromLuminance(EditorRaster.resized(img, layer.image.width, layer.image.height)),
                            at: layer.offset)
            let sel = EditorSelection(mask: ctx.makeImage()!)
            selection = combine(sel, modifiers)
            selectionVisible = true
        } catch {
            notice = "SAM failed: \((error as? ImageEditorAIError)?.message ?? AppModel.describe(error))"
        }
    }

    /// Server masks are white-selected / black-unselected; the editor's are alpha.
    nonisolated static func alphaFromLuminance(_ image: CGImage) -> CGImage {
        // Premultiplied red = luminance × alpha, exactly the coverage wanted.
        let px = EditorRaster.pixels(image)
        let alpha = (0..<(image.width * image.height)).map { px[$0 * 4] }
        return EditorRaster.mask(alpha: alpha, width: image.width, height: image.height)
    }

    // MARK: Selection actions (web: wire-selection-controls.js, keyboard-shortcuts.js)

    func selectAll() {
        selection = .all(width: doc.width, height: doc.height)
        selectionVisible = true
    }

    func deselect() { selection = nil; lassoDraft = [] }

    func invertSelection() {
        guard let s = selection else { return }
        selection = s.inverted()
    }

    func deleteSelection() {
        guard let s = refinedSelection else { return }
        edit("Delete selection") { $0.eraseSelection(s) }
    }

    func copySelectionToLayer() {
        guard let s = refinedSelection, let pixels = doc.selectedPixels(s) else { return }
        edit("Copy to layer") { $0.addLayer(named: "Selection", image: pixels) }
    }

    func selectionToMask() {
        guard let s = refinedSelection else { return }
        edit("Selection to mask") { $0.addToMask(s) }
        selection = nil
        notice = "Selection added to the inpaint mask"
    }

    // MARK: Mask actions (web: wire-inpaint-controls.js)

    func invertMask() {
        edit("Invert mask") { d in
            guard let (li, mi) = d.ensureActiveMask() else { return }
            d.layers[li].masks[mi].image = EditorSelection(mask: d.layers[li].masks[mi].image).inverted().mask
        }
    }

    func clearMask() {
        edit("Clear mask") { d in
            guard let li = d.activeIndex, let mi = d.layers[li].activeMaskIndex else { return }
            d.layers[li].masks[mi].image = EditorRaster.blank(d.width, d.height)
        }
    }

    // MARK: Crop / transforms

    func applyCrop() {
        guard let r = cropRect else { return }
        cropRect = nil
        edit("Crop") { $0.crop(to: r) }
        fitRequested = true
    }

    func rotate(_ degrees: Int) { edit("Rotate \(degrees)°") { $0.rotate(degrees: degrees) }; fitRequested = true }
    func flip(_ axis: EditorDocument.Axis) { edit(axis == .horizontal ? "Flip horizontal" : "Flip vertical") { $0.flip(axis) } }
    func upscaleCanvas(_ factor: Int) {
        edit("Upscale \(factor)×") { $0.scale(by: factor) }
        fitRequested = true
        notice = "Upscaled \(factor)× to \(doc.width)×\(doc.height)"
    }

    // MARK: AI results (web: each tool's result onload)

    func apply(_ out: EditorAIOutput) {
        switch out.kind {
        case .layer:
            edit(out.name) { $0.addLayer(named: out.name, image: EditorRaster.resized(out.image, $0.width, $0.height)) }
        case let .inpaint(mask, padding):
            let layer = EditorAIImaging.featheredInpaint(ai: out.image, mask: mask, feather: 0, edge: 0)
            edit("Inpaint result") { d in
                d.addLayer(named: out.name, image: layer)
                // Hide the masks that fed the run so the tint doesn't cover the result.
                for i in d.layers.indices { for m in d.layers[i].masks.indices { d.layers[i].masks[m].visible = false } }
            }
            inpaintTuner = InpaintTuner(layerID: doc.activeLayerID!, ai: out.image, mask: mask, padding: padding)
            inpaintFeather = 0
            inpaintEdge = 0
        case .cutout:
            let before = Set(doc.layers.filter(\.visible).map(\.id))
            edit(out.name) { d in
                d.addLayer(named: out.name, image: out.image)
                for i in d.layers.indices where before.contains(d.layers[i].id) { d.layers[i].visible = false }
            }
            cutoutTuner = CutoutTuner(layerID: doc.activeLayerID!, snapshot: doc.activeLayer!.image)
            cutoutFeather = 0
            cutoutGrow = 0
        case .upscaled:
            edit(out.name) { d in
                d.resizeCanvas(width: out.image.width, height: out.image.height)
                d.addLayer(named: out.name, image: out.image)
            }
            fitRequested = true
            notice = "AI upscaled to \(doc.width)×\(doc.height)"
            return
        case .selection:
            selection = EditorSelection(mask: Self.alphaFromLuminance(EditorRaster.resized(out.image, doc.width, doc.height)))
            selectionVisible = true
            return
        }
        notice = "\(out.name) complete"
    }

    /// Re-derives the last inpaint layer from its snapshot (Edge feather / Edge stroke sliders).
    func retuneInpaint(commit: Bool) {
        guard let t = inpaintTuner, let i = doc.layers.firstIndex(where: { $0.id == t.layerID }) else { return }
        retune(i, EditorAIImaging.featheredInpaint(ai: t.ai, mask: t.mask, feather: Int(inpaintFeather), edge: Int(inpaintEdge)),
               label: "Inpaint edge", commit: commit)
    }

    /// Re-derives the last cutout from its pristine snapshot (Edge cleanup sliders).
    func retuneCutout(commit: Bool) {
        guard let t = cutoutTuner, let i = doc.layers.firstIndex(where: { $0.id == t.layerID }) else { return }
        retune(i, EditorAIImaging.cutoutEdge(t.snapshot, feather: Int(cutoutFeather), grow: Int(cutoutGrow)),
               label: "Edge cleanup", commit: commit)
    }

    private func retune(_ index: Int, _ image: CGImage, label: String, commit: Bool) {
        var next = doc
        next.layers[index].image = image
        live(next)
        if commit { commitLive(label) }
    }

    // MARK: Clipboard and drop (web: clipboard-and-drop.js)

    func copy(cut: Bool = false) {
        let image: CGImage?
        if let s = selection {
            image = doc.selectedPixels(s)
            if cut { deleteSelection() }
        } else {
            image = doc.activeLayer.map { $0.image }
        }
        guard let image else { return }
        internalClipboard = image
        let pb = NSPasteboard.general
        pb.clearContents()
        pb.setData(EditorRaster.encode(image), forType: .png)
        notice = selection == nil ? "Layer copied to clipboard" : (cut ? "Cut to clipboard" : "Selection copied")
    }

    func paste() {
        let pb = NSPasteboard.general
        if let data = pb.data(forType: .png) ?? pb.data(forType: .tiff), let img = EditorRaster.decode(data) {
            addImported(img, name: "Pasted")
        } else if let url = (pb.readObjects(forClasses: [NSURL.self]) as? [URL])?.first,
                  let data = try? Data(contentsOf: url), let img = EditorRaster.decode(data) {
            addImported(img, name: url.deletingPathExtension().lastPathComponent)
        } else if let internalClipboard {
            addImported(internalClipboard, name: "Pasted Selection")
        } else {
            notice = "Nothing to paste"
        }
    }

    /// Adds an image as a new layer, centred, and switches to Move so it can be placed.
    func addImported(_ image: CGImage, name: String) {
        edit("Import layer") { d in
            let offset = CGPoint(x: ((CGFloat(d.width) - CGFloat(image.width)) / 2).rounded(),
                                 y: ((CGFloat(d.height) - CGFloat(image.height)) / 2).rounded())
            d.addLayer(named: name, image: image, offset: offset)
        }
        tool = .move
        notice = "Added \(name) as a new layer"
    }

    func importFiles(_ urls: [URL]) {
        for url in urls {
            guard let data = try? Data(contentsOf: url), let img = EditorRaster.decode(data) else { continue }
            addImported(img, name: url.deletingPathExtension().lastPathComponent)
        }
    }

    func pickImport() {
        let panel = NSOpenPanel()
        panel.allowedContentTypes = [.image]
        panel.allowsMultipleSelection = true
        guard panel.runModal() == .OK else { return }
        importFiles(panel.urls)
    }

    // MARK: Save / export (web: #ge-save, exportToGallery, #ge-download)

    private var saveAsJPEG: Bool { ["jpg", "jpeg"].contains(imageURL?.pathExtension.lowercased() ?? "") }

    private func writeTemp() throws -> URL {
        let jpeg = saveAsJPEG
        let dir = FileManager.default.temporaryDirectory.appending(path: "odysseus-edit-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let url = dir.appending(path: jpeg ? "edited.jpg" : "edited.png")
        try EditorRaster.encode(flattened, as: jpeg ? .jpeg : .png).write(to: url)
        return url
    }

    func save() async {
        guard let imageID else { return await saveCopy() }
        await saving("Saving…") { [client] url in
            try await client.replaceGalleryImage(id: imageID, file: url)
            return "Saved over original"
        }
    }

    func saveCopy() async {
        await saving("Saving copy…") { [client] url in
            let reply = try await client.uploadGalleryFile(url)
            return reply.duplicate == true ? "That image is already in the gallery" : "Saved copy to gallery"
        }
    }

    private func saving(_ label: String, _ body: @escaping (URL) async throws -> String) async {
        guard busy == nil else { return }
        busy = label
        defer { busy = nil }
        do {
            let url = try writeTemp()
            defer { try? FileManager.default.removeItem(at: url.deletingLastPathComponent()) }
            notice = try await body(url)
            clearDraft()  // saved back to the gallery: the draft has served its purpose
            onSaved?()
        } catch {
            notice = "Save failed: \(AppModel.describe(error))"
        }
    }

    /// Writes the flattened image to a PNG or JPEG the user picks.
    func export() {
        let panel = NSSavePanel()
        panel.allowedContentTypes = [.png, .jpeg]
        panel.nameFieldStringValue = (imageURL?.deletingPathExtension().lastPathComponent ?? draftName) + "-edited.png"
        panel.isExtensionHidden = false
        guard panel.runModal() == .OK, let url = panel.url else { return }
        let type: UTType = ["jpg", "jpeg"].contains(url.pathExtension.lowercased()) ? .jpeg : .png
        do {
            try EditorRaster.encode(flattened, as: type).write(to: url)
            notice = "Exported \(url.lastPathComponent)"
        } catch {
            notice = "Export failed: \(error.localizedDescription)"
        }
    }
}
