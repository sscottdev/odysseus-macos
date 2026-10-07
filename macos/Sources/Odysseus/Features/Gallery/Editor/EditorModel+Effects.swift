import AppKit
import OdysseusKit
import UniformTypeIdentifiers

/// Image › Canvas…, Transform, Filter › blurs, per-layer FX, clone stamp,
/// selection refinement, and drafts / projects (static/js/galleryEditor.js and
/// editor/wire-topbar-menus.js, tools/clone.js, tools/transform-session.js,
/// fx/adj-popup.js; persistence at galleryEditor.js:1053 and :3860).
extension EditorModel {
    // MARK: Layer display (adjustments are non-destructive)

    /// The layer's pixels with its FX applied, cached until the pixels or FX change.
    func display(_ layer: EditorLayer) -> CGImage {
        guard !layer.adjustments.isIdentity else { return layer.image }
        if let c = adjCache[layer.id], c.src === layer.image, c.adj == layer.adjustments { return c.out }
        let out = layer.adjustments.apply(to: layer.image)
        adjCache[layer.id] = (layer.image, layer.adjustments, out)
        return out
    }

    /// Live FX change from the popover; `commit` records one undo step.
    func setAdjustments(_ layerID: Int, _ adj: EditorAdjustments, commit: Bool) {
        guard let i = doc.layers.firstIndex(where: { $0.id == layerID }) else { return }
        var next = doc
        next.layers[i].adjustments = adj
        live(next)
        if commit { commitLive("Adjustments") }
    }

    // MARK: Canvas size (Image › Canvas…: the canvas changes, layers keep their pixels)

    func resizeCanvas(width: Int, height: Int) {
        guard width >= 1, height >= 1, width <= 16384, height <= 16384 else { notice = "Invalid size"; return }
        edit("Resize canvas") { $0.resizeCanvas(width: width, height: height) }
        fitRequested = true
        notice = "Canvas resized to \(width)×\(height)"
    }

    // MARK: Free transform (⌥⌘T)

    func beginTransform() {
        guard transformBase == nil, let layer = doc.activeLayer else { return }
        commitLive("Adjust")
        transformBase = layer
    }

    func previewTransform(sx: Double, sy: Double, degrees: Double) {
        guard let base = transformBase, let i = doc.layers.firstIndex(where: { $0.id == base.id }) else { return }
        let (img, offset) = EditorEffects.transformed(base.image, offset: base.offset, sx: sx, sy: sy, degrees: degrees)
        var next = doc
        next.layers[i].image = img
        next.layers[i].offset = offset
        live(next)
    }

    func endTransform(apply: Bool) {
        guard transformBase != nil else { return }
        if apply {
            commitLive("Transform")
        } else if let base = transformBase, let i = doc.layers.firstIndex(where: { $0.id == base.id }) {
            var next = doc
            next.layers[i] = base
            live(next)
            commitLive("Transform")  // no-op: back to the start
        }
        transformBase = nil
    }

    // MARK: Filter › Gaussian / Zoom blur (live preview, one undo step)

    enum Blur { case gaussian(radius: Double), zoom(strength: Double) }

    /// Re-renders the active layer from `base` with the blur, inside the selection if any.
    func previewBlur(_ blur: Blur, base: EditorLayer) {
        guard let i = doc.layers.firstIndex(where: { $0.id == base.id }) else { return }
        let filtered: CGImage = switch blur {
        case let .gaussian(r): EditorRaster.blurred(base.image, radius: r / 2)
        case let .zoom(s): EditorEffects.zoomBlurred(base.image, strength: s)
        }
        var next = doc
        next.layers[i].image = EditorEffects.blend(base.image, filtered, selection: refinedSelection?.mask, offset: base.offset)
        live(next)
    }

    func cancelLive(to base: EditorLayer) {
        guard let i = doc.layers.firstIndex(where: { $0.id == base.id }) else { return }
        var next = doc
        next.layers[i] = base
        live(next)
        commitLive("Filter")
    }

    // MARK: Clone stamp (⌥-click sets the source; strokes copy from it)

    func beginClone(at p: CGPoint, modifiers: NSEvent.ModifierFlags) {
        if modifiers.contains(.option) {
            guard let id = doc.activeLayerID else { return }
            cloneSource = (p, id)
            notice = "Clone source set"
            return
        }
        guard let src = cloneSource else { notice = "⌥-click first to set a clone source"; return }
        guard doc.activeLayer != nil else { return }
        let layer = doc.layers.first { $0.id == src.layerID } ?? doc.activeLayer!
        cloneStroke = (p, layer.image, layer.offset)
        stroke = EditorStroke(points: [p], size: brushSize, color: CGColor(gray: 0.5, alpha: 0.6),
                              alpha: brushOpacity / 100 * brushFlow / 100, blur: brushSoftness / 100 * brushSize / 2)
    }

    func endClone() {
        guard let s = stroke, let c = cloneStroke, let src = cloneSource else { stroke = nil; return }
        stroke = nil
        cloneStroke = nil
        let delta = CGPoint(x: c.start.x - src.point.x, y: c.start.y - src.point.y)
        edit("Clone stroke") { d in
            guard let li = d.activeIndex else { return }
            let l = d.layers[li]
            d.layers[li].image = EditorEffects.cloned(target: l.image, targetOffset: l.offset, source: c.image,
                                                      sourceOffset: c.offset, delta: delta, stroke: s)
        }
    }

    // MARK: Selection refinement

    /// The selection after Edge stroke (grow/shrink) and Feather.
    var refinedSelection: EditorSelection? {
        guard let s = selection else { return nil }
        guard selectionGrow != 0 || selectionFeather != 0 else { return s }
        return EditorSelection(mask: EditorEffects.refined(s.mask, grow: selectionGrow, feather: selectionFeather))
    }

    // MARK: Drafts (debounced server autosave) and project files

    /// Saves the working state to `/api/editor-drafts` 800 ms after the last change.
    func schedulePersist() {
        guard case .loaded = state, !doc.layers.isEmpty else { return }
        // Saves run one after another (a second create before the first returns its id
        // would duplicate the draft); only the newest change actually saves.
        persistGeneration += 1
        let generation = persistGeneration, previous = persistTask
        persistTask = Task { [weak self] in
            try? await Task.sleep(for: .milliseconds(800))
            await previous?.value
            guard let self, generation == self.persistGeneration else { return }
            await self.persistDraft()
        }
    }

    func persistDraft() async {
        let body = EditorDraftBody(name: draftName, sourceImageId: imageID, width: doc.width, height: doc.height,
                                   payload: EditorProject.payload(doc, imageID: imageID), thumbnail: EditorProject.thumbnail(flattened))
        do {
            if let id = draftID {
                do { try await client.updateEditorDraft(id, body) } catch EditorDraftError.notFound {
                    draftID = try await client.createEditorDraft(body)
                }
            } else {
                draftID = try await client.createEditorDraft(body)
            }
        } catch {
            // Best effort, like the web: the next change tries again.
        }
    }

    func loadDraft(_ id: String) async throws -> EditorDocument {
        let (summary, payload) = try await client.editorDraft(id)
        guard let d = EditorProject.document(payload) else { throw CocoaError(.fileReadCorruptFile) }
        if let name = summary.name { draftName = name }
        return d
    }

    func findDraft(forImage imageID: String) async -> EditorDocument? {
        guard let match = try? await client.editorDrafts().first(where: { $0.sourceImageId == imageID }),
              let d = try? await loadDraft(match.id) else { return nil }
        draftID = match.id
        return d
    }

    /// Drops the server draft once the work is saved back to the gallery.
    func clearDraft() {
        persistGeneration += 1
        guard let id = draftID else { return }
        draftID = nil
        Task { try? await client.deleteEditorDraft(id) }
    }

    /// Save project (.json): every layer kept editable (web `_saveProject`).
    func saveProjectFile() {
        let panel = NSSavePanel()
        panel.allowedContentTypes = [.json]
        panel.nameFieldStringValue = "project.geproj.json"
        guard panel.runModal() == .OK, let url = panel.url else { return }
        do {
            try JSONEncoder().encode(EditorProject.payload(doc, imageID: nil, file: true)).write(to: url, options: .atomic)
            notice = "Project saved"
        } catch { notice = "Save failed: \(error.localizedDescription)" }
    }

    /// Load project… (web `_loadProjectPrompt`): only Odysseus editor project files.
    func loadProjectFile() {
        let panel = NSOpenPanel()
        panel.allowedContentTypes = [.json]
        guard panel.runModal() == .OK, let url = panel.url else { return }
        guard let data = try? Data(contentsOf: url), let json = try? JSONDecoder().decode(JSONValue.self, from: data),
              json["type"]?.stringValue == EditorProject.fileType, let d = EditorProject.document(json) else {
            notice = "Not a project file"
            return
        }
        edit("Load project") { $0 = d }
        fitRequested = true
        notice = "Project loaded"
    }
}

/// The web editor's snapshot format (galleryEditor.js `_buildDraftPayload` v2 and
/// `_saveProject` v1): canvas size, ids, and each layer as a PNG data URL with
/// its offset, opacity and visibility. Masks and FX aren't part of it.
enum EditorProject {
    static let fileType = "odysseus-gallery-editor-project"

    static func payload(_ d: EditorDocument, imageID: String?, file: Bool = false) -> JSONValue {
        var out: [String: JSONValue] = [
            "v": .number(file ? 1 : 2),
            "imgWidth": .number(Double(d.width)), "imgHeight": .number(Double(d.height)),
            "activeLayerId": d.activeLayerID.map { .number(Double($0)) } ?? .null,
            "nextLayerId": .number(Double(d.nextID)),
            "layers": .array(d.layers.enumerated().map { i, l in
                .object([
                    "id": .number(Double(l.id)), "name": .string(l.name), "visible": .bool(l.visible),
                    "opacity": .number(l.opacity), "locked": .bool(false), "isBase": .bool(i == 0),
                    "canvasW": .number(Double(l.image.width)), "canvasH": .number(Double(l.image.height)),
                    "offset": .object(["x": .number(Double(l.offset.x)), "y": .number(Double(l.offset.y))]),
                    "dataUrl": .string("data:image/png;base64," + EditorRaster.encode(l.image).base64EncodedString()),
                ])
            }),
        ]
        if file { out["type"] = .string(fileType) } else { out["imageId"] = imageID.map(JSONValue.string) ?? .null }
        return .object(out)
    }

    static func document(_ p: JSONValue) -> EditorDocument? {
        guard let w = p["imgWidth"]?.doubleValue, let h = p["imgHeight"]?.doubleValue, w >= 1, h >= 1,
              let layers = p["layers"]?.arrayValue else { return nil }
        var d = EditorDocument(width: Int(w), height: Int(h))
        for l in layers {
            guard let url = l["dataUrl"]?.stringValue, let comma = url.firstIndex(of: ","),
                  let data = Data(base64Encoded: String(url[url.index(after: comma)...])),
                  let img = EditorRaster.decode(data) else { continue }
            let id = l["id"]?.doubleValue.map { Int($0) } ?? d.nextID
            var layer = EditorLayer(id: id, name: l["name"]?.stringValue ?? "Layer", image: img,
                                    offset: CGPoint(x: l["offset"]?["x"]?.doubleValue ?? 0, y: l["offset"]?["y"]?.doubleValue ?? 0))
            layer.visible = l["visible"]?.boolValue ?? true
            layer.opacity = l["opacity"]?.doubleValue ?? 1
            d.layers.append(layer)
            d.nextID = max(d.nextID, id + 1)
        }
        guard !d.layers.isEmpty else { return nil }
        if let next = p["nextLayerId"]?.doubleValue { d.nextID = max(d.nextID, Int(next)) }
        let active = p["activeLayerId"]?.doubleValue.map { Int($0) }
        d.activeLayerID = d.layers.contains { $0.id == active } ? active : d.layers.last?.id
        return d
    }

    /// 160px JPEG data URL for the projects grid (web `_buildThumbnail`, quality 0.6).
    static func thumbnail(_ flat: CGImage, max: Int = 160) -> String {
        let scale = min(1, Double(max) / Double(Swift.max(flat.width, flat.height)))
        let small = EditorRaster.resized(flat, Swift.max(1, Int(Double(flat.width) * scale)), Swift.max(1, Int(Double(flat.height) * scale)))
        return "data:image/jpeg;base64," + EditorRaster.encode(small, as: .jpeg, quality: 0.6).base64EncodedString()
    }
}
