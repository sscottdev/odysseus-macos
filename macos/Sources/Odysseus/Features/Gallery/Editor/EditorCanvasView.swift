import AppKit
import SwiftUI

/// The scrollable, zoomable canvas (web: .ge-canvas-area + editor/canvas-events.js,
/// checkerboard.js, composite()). Two-finger scroll pans, pinch zooms, files drop in as layers.
struct EditorCanvasArea: View {
    let editor: EditorModel
    @Environment(ThemeStore.self) private var theme
    @State private var pinchBase: CGFloat?
    @State private var dropTargeted = false

    var body: some View {
        let p = theme.palette
        GeometryReader { geo in
            ScrollView([.horizontal, .vertical]) {
                EditorCanvas(editor: editor)
                    .padding(24)
                    .frame(minWidth: geo.size.width, minHeight: geo.size.height)
            }
            .scrollIndicators(.automatic)
            .background(p.bg)
            .onChange(of: editor.fitRequested, initial: true) { fit(geo.size) }
            .gesture(MagnifyGesture()
                .onChanged { v in
                    let base = pinchBase ?? editor.zoom
                    pinchBase = base
                    editor.zoom = min(16, max(0.05, base * v.magnification))
                }
                .onEnded { _ in pinchBase = nil })
        }
        .overlay {
            if dropTargeted {
                RoundedRectangle(cornerRadius: 10).stroke(p.accent, style: StrokeStyle(lineWidth: 2, dash: [6, 4]))
                    .overlay(Text("Drop image to add as new layer").font(.ody(12, .medium)).foregroundStyle(p.accent))
                    .padding(8).allowsHitTesting(false)
            }
        }
        .dropDestination(for: URL.self) { urls, _ in
            editor.importFiles(urls)
            return !urls.isEmpty
        } isTargeted: { dropTargeted = $0 }
    }

    private func fit(_ size: CGSize) {
        guard editor.fitRequested, size.width > 0 else { return }
        editor.fitRequested = false
        let w = CGFloat(editor.doc.width), h = CGFloat(editor.doc.height)
        editor.zoom = max(0.05, min(1, (size.width - 48) / w, (size.height - 48) / h))
    }
}

/// The document at the current zoom, with the pointer gestures.
private struct EditorCanvas: View {
    let editor: EditorModel
    @State private var hover: CGPoint?
    @State private var dragging = false

    var body: some View {
        let z = editor.zoom
        ZStack {
            EditorPixels(editor: editor)
            EditorOverlay(editor: editor, hover: hover)
        }
        .frame(width: CGFloat(editor.doc.width) * z, height: CGFloat(editor.doc.height) * z)
        .contentShape(.rect)
        .gesture(DragGesture(minimumDistance: 0)
            .onChanged { v in
                hover = v.location
                if !dragging {
                    dragging = true
                    editor.pointerDown(doc(v.startLocation), modifiers: NSEvent.modifierFlags)
                }
                editor.pointerDragged(doc(v.location), modifiers: NSEvent.modifierFlags)
            }
            .onEnded { v in
                dragging = false
                editor.pointerUp(doc(v.location), modifiers: NSEvent.modifierFlags,
                                 moved: hypot(v.translation.width, v.translation.height) > 2)
            })
        .onContinuousHover { phase in
            if case let .active(p) = phase { hover = p } else { hover = nil }
        }
        .accessibilityElement()
        .accessibilityLabel("Image canvas, \(editor.doc.width) by \(editor.doc.height) pixels")
    }

    private func doc(_ p: CGPoint) -> CGPoint { CGPoint(x: p.x / editor.zoom, y: p.y / editor.zoom) }
}

/// Checkerboard, layers, mask tints and the in-progress stroke (web: composite()).
private struct EditorPixels: View {
    let editor: EditorModel
    @Environment(ThemeStore.self) private var theme

    var body: some View {
        let p = theme.palette
        let doc = editor.doc
        let z = editor.zoom
        let stroke = editor.stroke
        let tint = editor.maskTint.map { Color(cgColor: $0) } ?? p.accent
        let checker = EditorChecker.image(light: p.isLight)
        let pixels = Dictionary(doc.layers.filter(\.visible).map { ($0.id, editor.display($0)) }) { a, _ in a }
        Canvas { ctx, size in
            ctx.fill(Path(CGRect(origin: .zero, size: size)), with: .color(p.bg))
            ctx.fill(Path(CGRect(origin: .zero, size: size)), with: .tiledImage(Image(decorative: checker, scale: 1)))
            let sharp = z >= 2
            for layer in doc.layers where layer.visible {
                let rect = CGRect(x: layer.offset.x * z, y: layer.offset.y * z,
                                  width: CGFloat(layer.image.width) * z, height: CGFloat(layer.image.height) * z)
                let img = Image(decorative: pixels[layer.id] ?? layer.image, scale: 1).interpolation(sharp ? .none : .high)
                let paintsLayer = stroke != nil && layer.id == doc.activeLayerID && layer.activeMaskIndex == nil
                ctx.drawLayer { l in
                    l.opacity = layer.opacity
                    l.draw(img, in: rect)
                    if paintsLayer, let stroke { Self.draw(stroke, in: &l, zoom: z) }
                }
            }
            // Mask sub-layers as a translucent tint (web: maskTintColor at maskTintOpacity).
            guard editor.maskVisible else { return }
            let full = CGRect(origin: .zero, size: size)
            for layer in doc.layers {
                for mask in layer.masks {
                    let painting = stroke != nil && layer.id == doc.activeLayerID && mask.id == layer.activeMaskID
                    guard mask.visible || painting else { continue }
                    ctx.drawLayer { l in
                        l.clipToLayer { m in
                            m.draw(Image(decorative: mask.image, scale: 1).interpolation(sharp ? .none : .high), in: full)
                            if painting, var s = stroke {
                                s.color = CGColor(gray: 1, alpha: 1)
                                if !s.erase { s.alpha = 1; s.blur = 0 }
                                Self.draw(s, in: &m, zoom: z)
                            }
                        }
                        l.fill(Path(full), with: .color(tint.opacity(0.45)))
                    }
                }
            }
        }
    }

    /// Live preview of a stroke: painted, or cleared for erasers.
    static func draw(_ stroke: EditorStroke, in ctx: inout GraphicsContext, zoom z: CGFloat) {
        var path = Path()
        let pts = stroke.points.map { CGPoint(x: $0.x * z, y: $0.y * z) }
        if pts.count == 1, let p = pts.first {
            path.addEllipse(in: CGRect(x: p.x - stroke.size * z / 2, y: p.y - stroke.size * z / 2,
                                       width: stroke.size * z, height: stroke.size * z))
        } else {
            path.addLines(pts)
        }
        let style = StrokeStyle(lineWidth: stroke.size * z, lineCap: .round, lineJoin: .round)
        ctx.opacity = stroke.alpha
        if stroke.erase {
            ctx.blendMode = .destinationOut
            if pts.count == 1 { ctx.fill(path, with: .color(.black)) } else { ctx.stroke(path, with: .color(.black), style: style) }
        } else {
            let color = Color(cgColor: stroke.color)
            if pts.count == 1 { ctx.fill(path, with: .color(color)) } else { ctx.stroke(path, with: .color(color), style: style) }
        }
    }
}

/// Selection, lasso, crop box, snap guides, layer bounds and the brush ring.
private struct EditorOverlay: View {
    let editor: EditorModel
    let hover: CGPoint?
    @Environment(ThemeStore.self) private var theme

    var body: some View {
        let p = theme.palette
        let z = editor.zoom
        Canvas { ctx, size in
            let full = CGRect(origin: .zero, size: size)
            let dash = StrokeStyle(lineWidth: 1, dash: [4, 3])
            if let sel = editor.selection, editor.selectionVisible {
                ctx.drawLayer { l in
                    l.clipToLayer { m in m.draw(Image(decorative: sel.mask, scale: 1), in: full) }
                    l.fill(Path(full), with: .color(p.accent.opacity(0.3)))
                }
                if sel.outline.count >= 3 {
                    var path = Path()
                    path.addLines(sel.outline.map { CGPoint(x: $0.x * z, y: $0.y * z) })
                    path.closeSubpath()
                    ctx.stroke(path, with: .color(p.bg), lineWidth: 1)
                    ctx.stroke(path, with: .color(p.accent), style: dash)
                }
            }
            if editor.lassoDraft.count > 1 {
                var path = Path()
                path.addLines(editor.lassoDraft.map { CGPoint(x: $0.x * z, y: $0.y * z) })
                ctx.stroke(path, with: .color(p.accent), style: dash)
            }
            if editor.tool == .move, let l = editor.doc.activeLayer {
                let r = CGRect(x: l.frame.minX * z, y: l.frame.minY * z, width: l.frame.width * z, height: l.frame.height * z)
                ctx.stroke(Path(r), with: .color(p.accent.opacity(0.7)), style: dash)
            }
            for g in editor.guides {
                var path = Path()
                if g.vertical {
                    path.move(to: CGPoint(x: g.position * z, y: 0)); path.addLine(to: CGPoint(x: g.position * z, y: size.height))
                } else {
                    path.move(to: CGPoint(x: 0, y: g.position * z)); path.addLine(to: CGPoint(x: size.width, y: g.position * z))
                }
                ctx.stroke(path, with: .color(p.accent), lineWidth: 1)
            }
            if let crop = editor.cropRect {
                let r = CGRect(x: crop.minX * z, y: crop.minY * z, width: crop.width * z, height: crop.height * z)
                var shade = Path(full)
                shade.addRect(r)
                ctx.fill(shade, with: .color(.black.opacity(0.5)), style: FillStyle(eoFill: true))
                ctx.stroke(Path(r), with: .color(p.accent), lineWidth: 1.5)
                var thirds = Path()
                for i in 1...2 {
                    let x = r.minX + r.width * CGFloat(i) / 3, y = r.minY + r.height * CGFloat(i) / 3
                    thirds.move(to: CGPoint(x: x, y: r.minY)); thirds.addLine(to: CGPoint(x: x, y: r.maxY))
                    thirds.move(to: CGPoint(x: r.minX, y: y)); thirds.addLine(to: CGPoint(x: r.maxX, y: y))
                }
                ctx.stroke(thirds, with: .color(p.accent.opacity(0.4)), lineWidth: 0.5)
            }
            if editor.tool.paints, let h = hover {
                let d = max(2, editor.brushSize * z)
                let ring = Path(ellipseIn: CGRect(x: h.x - d / 2, y: h.y - d / 2, width: d, height: d))
                ctx.stroke(ring, with: .color(p.bg.opacity(0.8)), lineWidth: 2)
                ctx.stroke(ring, with: .color(p.fg), lineWidth: 1)
            }
        }
        .allowsHitTesting(false)
        .overlay {
            if editor.samBusy { ProgressView().controlSize(.small) }
        }
    }
}

/// The transparency checkerboard tile (web: checkerboard.js, 8px squares): every other
/// square shaded a little toward the theme's foreground, over the canvas background.
private enum EditorChecker {
    nonisolated(unsafe) private static var cache: [Bool: CGImage] = [:]

    @MainActor static func image(light: Bool) -> CGImage {
        if let hit = cache[light] { return hit }
        let ctx = EditorRaster.context(16, 16)
        ctx.setFillColor(CGColor(gray: light ? 0 : 1, alpha: 0.08))
        ctx.fill(CGRect(x: 0, y: 0, width: 8, height: 8))
        ctx.fill(CGRect(x: 8, y: 8, width: 8, height: 8))
        let img = ctx.makeImage()!
        cache[light] = img
        return img
    }
}
