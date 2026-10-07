import CoreGraphics
import CoreImage
import Foundation
import ImageIO
import UniformTypeIdentifiers

// The layered document behind the image editor (web: static/js/galleryEditor.js
// state.layers + editor/composite-helpers.js, canvas-transforms.js, snap.js,
// stroke-pipeline.js, wire-merge-buttons.js). Pure value types over immutable
// CGImages, so a history snapshot is just a copy of the struct.

/// Bitmap helpers. Every context is sRGB RGBA8 premultiplied with a top-left origin
/// (y down), matching the web canvas; draw images through `drawUpright`.
enum EditorRaster {
    static let space = CGColorSpace(name: CGColorSpace.sRGB)!
    static let ci = CIContext(options: [.workingColorSpace: space, .outputColorSpace: space])

    static func context(_ width: Int, _ height: Int) -> CGContext {
        let w = max(1, width), h = max(1, height)
        let ctx = CGContext(data: nil, width: w, height: h, bitsPerComponent: 8, bytesPerRow: w * 4, space: space,
                            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
        ctx.translateBy(x: 0, y: CGFloat(h))
        ctx.scaleBy(x: 1, y: -1)
        ctx.interpolationQuality = .high
        return ctx
    }

    static func blank(_ width: Int, _ height: Int) -> CGImage { context(width, height).makeImage()! }

    /// A context already holding `image`.
    static func context(with image: CGImage) -> CGContext {
        let ctx = context(image.width, image.height)
        ctx.drawUpright(image, at: .zero)
        return ctx
    }

    /// RGBA bytes (premultiplied), row 0 = top.
    static func pixels(_ image: CGImage) -> [UInt8] {
        let ctx = context(with: image)
        let count = image.width * image.height * 4
        return Array(UnsafeBufferPointer(start: ctx.data!.bindMemory(to: UInt8.self, capacity: count), count: count))
    }

    static func image(pixels: [UInt8], width: Int, height: Int) -> CGImage {
        let provider = CGDataProvider(data: Data(pixels) as CFData)!
        return CGImage(width: width, height: height, bitsPerComponent: 8, bitsPerPixel: 32, bytesPerRow: width * 4,
                       space: space, bitmapInfo: CGBitmapInfo(rawValue: CGImageAlphaInfo.premultipliedLast.rawValue),
                       provider: provider, decode: nil, shouldInterpolate: true, intent: .defaultIntent)!
    }

    /// A white image whose alpha is `alpha` (0–255 per pixel) — the shape every mask uses.
    static func mask(alpha: [UInt8], width: Int, height: Int) -> CGImage {
        var px = [UInt8](repeating: 0, count: width * height * 4)
        for i in 0..<(width * height) where alpha[i] > 0 {
            let a = alpha[i]
            px[i * 4] = a; px[i * 4 + 1] = a; px[i * 4 + 2] = a; px[i * 4 + 3] = a
        }
        return image(pixels: px, width: width, height: height)
    }

    /// Per-pixel alpha, row 0 = top.
    static func alpha(_ image: CGImage) -> [UInt8] {
        let px = pixels(image)
        return (0..<(image.width * image.height)).map { px[$0 * 4 + 3] }
    }

    static func hasPixels(_ image: CGImage) -> Bool {
        let px = pixels(image)
        return stride(from: 3, to: px.count, by: 4).contains { px[$0] > 0 }
    }

    /// `image` keeping only where `mask` (drawn at `maskOrigin` in the image's space) has alpha.
    static func masked(_ image: CGImage, by mask: CGImage, maskOrigin: CGPoint) -> CGImage {
        let ctx = context(with: image)
        ctx.setBlendMode(.destinationIn)
        ctx.drawUpright(mask, at: maskOrigin)
        return ctx.makeImage()!
    }

    /// `image` with the area under `mask` cleared.
    static func erased(_ image: CGImage, by mask: CGImage, maskOrigin: CGPoint) -> CGImage {
        let ctx = context(with: image)
        ctx.setBlendMode(.destinationOut)
        ctx.drawUpright(mask, at: maskOrigin)
        return ctx.makeImage()!
    }

    /// `image` redrawn at `width`×`height` (high-quality resampling).
    static func resized(_ image: CGImage, _ width: Int, _ height: Int) -> CGImage {
        if image.width == width && image.height == height { return image }
        let ctx = context(width, height)
        ctx.saveGState()
        ctx.translateBy(x: 0, y: CGFloat(height))
        ctx.scaleBy(x: 1, y: -1)
        ctx.draw(image, in: CGRect(x: 0, y: 0, width: width, height: height))
        ctx.restoreGState()
        return ctx.makeImage()!
    }

    /// Gaussian blur keeping the image's size. Edges fade to transparent like a canvas `blur()`
    /// filter, unless `clamp` extends the border pixels (for opaque greyscale masks).
    static func blurred(_ image: CGImage, radius: Double, clamp: Bool = false) -> CGImage {
        guard radius > 0.05 else { return image }
        let input = CIImage(cgImage: image)
        let out = (clamp ? input.clampedToExtent() : input).applyingGaussianBlur(sigma: radius).cropped(to: input.extent)
        return ci.createCGImage(out, from: input.extent, format: .RGBA8, colorSpace: space) ?? image
    }

    // MARK: Files

    static func decode(_ data: Data) -> CGImage? {
        guard let src = CGImageSourceCreateWithData(data as CFData, nil) else { return nil }
        // Bake EXIF orientation in so camera photos open upright.
        let opts: [CFString: Any] = [kCGImageSourceCreateThumbnailFromImageAlways: true,
                                     kCGImageSourceCreateThumbnailWithTransform: true,
                                     kCGImageSourceThumbnailMaxPixelSize: 16384]
        guard let img = CGImageSourceCreateThumbnailAtIndex(src, 0, opts as CFDictionary) else { return nil }
        // Normalise to the editor's RGBA8 sRGB format.
        return context(with: img).makeImage()
    }

    static func encode(_ image: CGImage, as type: UTType = .png, quality: Double = 0.92) -> Data {
        let data = NSMutableData()
        guard let dest = CGImageDestinationCreateWithData(data, type.identifier as CFString, 1, nil) else { return Data() }
        var img = image
        if type == .jpeg {  // JPEG has no alpha: flatten over white like a browser does
            let ctx = context(image.width, image.height)
            ctx.setFillColor(CGColor(gray: 1, alpha: 1))
            ctx.fill(CGRect(x: 0, y: 0, width: image.width, height: image.height))
            ctx.drawUpright(image, at: .zero)
            img = ctx.makeImage()!
        }
        CGImageDestinationAddImage(dest, img, [kCGImageDestinationLossyCompressionQuality: quality] as CFDictionary)
        CGImageDestinationFinalize(dest)
        return data as Data
    }
}

extension CGContext {
    /// Draws `image` with its top-left at `point` in this (y-down) context.
    func drawUpright(_ image: CGImage, at point: CGPoint) {
        saveGState()
        translateBy(x: point.x, y: point.y + CGFloat(image.height))
        scaleBy(x: 1, y: -1)
        draw(image, in: CGRect(x: 0, y: 0, width: image.width, height: image.height))
        restoreGState()
    }
}

/// A mask sub-layer (web: layer.masks[]): document-sized, white where masked.
struct EditorMask: Identifiable, Equatable {
    let id: Int
    var name: String
    var image: CGImage
    var visible = true
}

struct EditorLayer: Identifiable, Equatable {
    let id: Int
    var name: String
    var image: CGImage
    var offset: CGPoint = .zero
    var visible = true
    var opacity: Double = 1
    var masks: [EditorMask] = []
    /// Non-destructive FX (web: layer.adjustments), applied when compositing.
    var adjustments = EditorAdjustments()
    /// The mask brush/eraser paint into; nil = paint the layer's pixels.
    var activeMaskID: Int?

    var frame: CGRect { CGRect(origin: offset, size: CGSize(width: image.width, height: image.height)) }
    var activeMaskIndex: Int? { masks.firstIndex { $0.id == activeMaskID } }
}

/// One finished brush / eraser / mask stroke (web: stroke-pipeline.js `strokeTo`).
struct EditorStroke {
    var points: [CGPoint]   // document space
    var size: Double
    var color = CGColor(gray: 1, alpha: 1)
    /// opacity × flow, 0–1.
    var alpha: Double = 1
    /// Edge blur in px (web: softness% × size / 2).
    var blur: Double = 0
    var erase = false

    /// The stroke's coverage in a `width`×`height` image whose origin sits at `origin` in document space.
    func coverage(width: Int, height: Int, origin: CGPoint) -> CGImage {
        let ctx = EditorRaster.context(width, height)
        ctx.setLineCap(.round)
        ctx.setLineJoin(.round)
        ctx.setLineWidth(size)
        ctx.setStrokeColor(erase ? CGColor(gray: 0, alpha: 1) : color)
        ctx.setFillColor(erase ? CGColor(gray: 0, alpha: 1) : color)
        let pts = points.map { CGPoint(x: $0.x - origin.x, y: $0.y - origin.y) }
        if pts.count == 1, let p = pts.first {
            ctx.fillEllipse(in: CGRect(x: p.x - size / 2, y: p.y - size / 2, width: size, height: size))
        } else {
            ctx.addLines(between: pts)
            ctx.strokePath()
        }
        return EditorRaster.blurred(ctx.makeImage()!, radius: blur)
    }

    /// `image` (top-left at `origin`) with this stroke painted or erased.
    func applied(to image: CGImage, origin: CGPoint) -> CGImage {
        let ink = coverage(width: image.width, height: image.height, origin: origin)
        let ctx = EditorRaster.context(with: image)
        ctx.setAlpha(alpha)
        ctx.setBlendMode(erase ? .destinationOut : .normal)
        ctx.drawUpright(ink, at: .zero)
        return ctx.makeImage()!
    }
}

struct EditorDocument: Equatable {
    var width: Int
    var height: Int
    var layers: [EditorLayer] = []   // bottom → top
    var activeLayerID: Int?
    var nextID = 1

    init(width: Int, height: Int) {
        self.width = width
        self.height = height
    }

    /// A document holding `image` as its one base layer.
    init(image: CGImage) {
        self.init(width: image.width, height: image.height)
        addLayer(named: "Background", image: image)
    }

    var size: CGSize { CGSize(width: width, height: height) }
    var activeIndex: Int? { layers.firstIndex { $0.id == activeLayerID } }
    var activeLayer: EditorLayer? { activeIndex.map { layers[$0] } }

    // MARK: Layers (web: layer-panel.js, createLayer)

    @discardableResult
    mutating func addLayer(named name: String, image: CGImage? = nil, offset: CGPoint = .zero) -> Int {
        let layer = EditorLayer(id: nextID, name: name, image: image ?? EditorRaster.blank(width, height), offset: offset)
        nextID += 1
        layers.append(layer)
        activeLayerID = layer.id
        return layer.id
    }

    mutating func duplicateLayer(at index: Int) {
        let src = layers[index]
        let copy = EditorLayer(id: nextID, name: src.name + " copy", image: src.image, offset: src.offset,
                               visible: src.visible, opacity: src.opacity, adjustments: src.adjustments)
        nextID += 1
        layers.insert(copy, at: index + 1)
        activeLayerID = copy.id
    }

    mutating func deleteLayer(at index: Int) {
        layers.remove(at: index)
        activeLayerID = layers.isEmpty ? nil : layers[max(0, index - 1)].id
    }

    /// Moves the layer at `from` so it lands at `to` (both bottom → top indices).
    mutating func moveLayer(from: Int, to: Int) {
        guard layers.indices.contains(from), layers.indices.contains(to), from != to else { return }
        layers.insert(layers.remove(at: from), at: to)
    }

    /// Creates (and activates) a mask on the layer; returns its id.
    @discardableResult
    mutating func addMask(toLayerAt index: Int, image: CGImage? = nil) -> Int {
        let mask = EditorMask(id: nextID, name: "Mask \(layers[index].masks.count + 1)",
                              image: image ?? EditorRaster.blank(width, height))
        nextID += 1
        layers[index].masks.append(mask)
        layers[index].activeMaskID = mask.id
        return mask.id
    }

    /// The active layer's active mask, created when missing (web: ensureActiveMaskLayer).
    mutating func ensureActiveMask() -> (layer: Int, mask: Int)? {
        guard let li = activeIndex else { return nil }
        if layers[li].activeMaskIndex == nil { addMask(toLayerAt: li) }
        return (li, layers[li].activeMaskIndex!)
    }

    // MARK: Painting

    /// Paints `stroke` into the active mask when one is selected, else the active layer.
    mutating func paint(_ stroke: EditorStroke) {
        guard let li = activeIndex else { return }
        if let mi = layers[li].activeMaskIndex {
            var s = stroke
            s.color = CGColor(gray: 1, alpha: 1)
            if !s.erase { s.alpha = 1; s.blur = 0 }
            layers[li].masks[mi].image = s.applied(to: layers[li].masks[mi].image, origin: .zero)
        } else {
            layers[li].image = stroke.applied(to: layers[li].image, origin: layers[li].offset)
        }
    }

    // MARK: Compositing (web: flatten(), composite())

    /// Every visible layer at its opacity and offset, clipped to the document.
    func flattened() -> CGImage { Self.composite(layers.filter(\.visible), width: width, height: height) }

    static func composite(_ layers: [EditorLayer], width: Int, height: Int) -> CGImage {
        let ctx = EditorRaster.context(width, height)
        for layer in layers {
            ctx.setAlpha(layer.opacity)
            ctx.drawUpright(layer.adjustments.apply(to: layer.image), at: layer.offset)
        }
        return ctx.makeImage()!
    }

    /// Union of every visible mask (web: buildMergedMaskCanvas); nil when there are none.
    func mergedMask() -> CGImage? {
        let masks = layers.flatMap(\.masks).filter(\.visible)
        guard !masks.isEmpty else { return nil }
        let ctx = EditorRaster.context(width, height)
        for mask in masks { ctx.drawUpright(mask.image, at: .zero) }
        return ctx.makeImage()
    }

    /// Alpha union of every visible layer above the lowest visible one, drawn white
    /// (web: harmonize-masks.js layerUnionAlpha); nil with nothing pasted over the base.
    func foreground() -> CGImage? {
        let visible = layers.filter(\.visible)
        guard visible.count >= 2 else { return nil }
        let ctx = EditorRaster.context(width, height)
        for layer in visible.dropFirst() { ctx.drawUpright(layer.image, at: layer.offset) }
        let alpha = EditorRaster.alpha(ctx.makeImage()!).map { $0 > 0 ? UInt8(255) : 0 }
        guard alpha.contains(255) else { return nil }
        return EditorRaster.mask(alpha: alpha, width: width, height: height)
    }

    /// Merge the layer into the one beneath it (web: mergeLayerDownAtIndex).
    mutating func mergeDown(at index: Int) {
        guard index >= 1, index < layers.count else { return }
        let upper = layers[index], lower = layers[index - 1]
        layers[index - 1].image = Self.composite([lower, upper].filter(\.visible), width: width, height: height)
        layers[index - 1].opacity = 1
        layers[index - 1].visible = true
        layers[index - 1].offset = .zero
        layers[index - 1].adjustments = EditorAdjustments()  // baked in by the composite
        layers[index - 1].masks += upper.masks
        layers.remove(at: index)
        activeLayerID = lower.id
    }

    /// Merge every visible layer into the lowest visible one; hidden layers are dropped (web: #ge-merge-all).
    mutating func mergeAllVisible() {
        let visible = layers.filter(\.visible)
        guard var base = visible.first, visible.count >= 2 else { return }
        base.image = flattened()
        base.opacity = 1
        base.offset = .zero
        base.adjustments = EditorAdjustments()
        base.masks = visible.flatMap(\.masks)
        layers = [base]
        activeLayerID = base.id
    }

    /// New "Flattened" layer on top, originals kept (web: #ge-flatten).
    mutating func flattenCopy() {
        addLayer(named: "Flattened", image: flattened())
    }

    // MARK: Whole-document transforms (web: canvas-transforms.js, _applyCrop)

    /// Rotate by 90, 180 or 270 degrees clockwise.
    mutating func rotate(degrees: Int) {
        let swap = degrees % 180 != 0
        let (oldW, oldH) = (CGFloat(width), CGFloat(height))
        let (newW, newH) = swap ? (oldH, oldW) : (oldW, oldH)
        let rad = CGFloat(degrees) * .pi / 180
        func rotated(_ image: CGImage) -> CGImage {
            let (lw, lh) = (CGFloat(image.width), CGFloat(image.height))
            let (nw, nh) = swap ? (lh, lw) : (lw, lh)
            let ctx = EditorRaster.context(Int(nw), Int(nh))
            ctx.translateBy(x: nw / 2, y: nh / 2)
            ctx.rotate(by: rad)
            ctx.drawUpright(image, at: CGPoint(x: -lw / 2, y: -lh / 2))
            return ctx.makeImage()!
        }
        for i in layers.indices {
            let frame = layers[i].frame
            let dx = frame.midX - oldW / 2, dy = frame.midY - oldH / 2
            let nx = dx * cos(rad) - dy * sin(rad) + newW / 2
            let ny = dx * sin(rad) + dy * cos(rad) + newH / 2
            layers[i].image = rotated(layers[i].image)
            let size = CGSize(width: layers[i].image.width, height: layers[i].image.height)
            layers[i].offset = CGPoint(x: (nx - size.width / 2).rounded(), y: (ny - size.height / 2).rounded())
            for m in layers[i].masks.indices { layers[i].masks[m].image = rotated(layers[i].masks[m].image) }
        }
        (width, height) = (Int(newW), Int(newH))
    }

    enum Axis { case horizontal, vertical }

    mutating func flip(_ axis: Axis) {
        func flipped(_ image: CGImage) -> CGImage {
            let ctx = EditorRaster.context(image.width, image.height)
            if axis == .horizontal {
                ctx.translateBy(x: CGFloat(image.width), y: 0)
                ctx.scaleBy(x: -1, y: 1)
            } else {
                ctx.translateBy(x: 0, y: CGFloat(image.height))
                ctx.scaleBy(x: 1, y: -1)
            }
            ctx.drawUpright(image, at: .zero)
            return ctx.makeImage()!
        }
        for i in layers.indices {
            let f = layers[i].frame
            layers[i].image = flipped(layers[i].image)
            layers[i].offset = axis == .horizontal
                ? CGPoint(x: CGFloat(width) - f.maxX, y: f.minY)
                : CGPoint(x: f.minX, y: CGFloat(height) - f.maxY)
            for m in layers[i].masks.indices { layers[i].masks[m].image = flipped(layers[i].masks[m].image) }
        }
    }

    /// Crop the document to `rect` (document pixels); every layer is re-rasterised at the new size.
    mutating func crop(to rect: CGRect) {
        let r = rect.integral.intersection(CGRect(origin: .zero, size: size))
        guard r.width >= 1, r.height >= 1 else { return }
        func cropped(_ image: CGImage, origin: CGPoint) -> CGImage {
            let ctx = EditorRaster.context(Int(r.width), Int(r.height))
            ctx.drawUpright(image, at: CGPoint(x: origin.x - r.minX, y: origin.y - r.minY))
            return ctx.makeImage()!
        }
        for i in layers.indices {
            layers[i].image = cropped(layers[i].image, origin: layers[i].offset)
            layers[i].offset = .zero
            for m in layers[i].masks.indices {
                layers[i].masks[m].image = cropped(layers[i].masks[m].image, origin: .zero)
            }
        }
        (width, height) = (Int(r.width), Int(r.height))
    }

    /// Bicubic 2×/4× canvas upscale of every layer (web: ai-tools-misc.js canvasUpscale).
    mutating func scale(by factor: Int) {
        for i in layers.indices {
            let l = layers[i]
            layers[i].image = EditorRaster.resized(l.image, l.image.width * factor, l.image.height * factor)
            layers[i].offset = CGPoint(x: l.offset.x * CGFloat(factor), y: l.offset.y * CGFloat(factor))
            for m in l.masks.indices {
                layers[i].masks[m].image = EditorRaster.resized(l.masks[m].image, width * factor, height * factor)
            }
        }
        (width, height) = (width * factor, height * factor)
    }

    /// Resizes the canvas without touching layer pixels (masks are re-padded to the new size).
    mutating func resizeCanvas(width w: Int, height h: Int) {
        for i in layers.indices {
            for m in layers[i].masks.indices {
                let ctx = EditorRaster.context(w, h)
                ctx.drawUpright(layers[i].masks[m].image, at: .zero)
                layers[i].masks[m].image = ctx.makeImage()!
            }
        }
        (width, height) = (w, h)
    }

    // MARK: Selection actions (web: wire-selection-controls.js)

    /// Clears the selected pixels from the active layer (web: lassoDeleteSelection / #ge-wand-delete).
    mutating func eraseSelection(_ sel: EditorSelection) {
        guard let li = activeIndex else { return }
        let l = layers[li]
        layers[li].image = EditorRaster.erased(l.image, by: sel.mask, maskOrigin: CGPoint(x: -l.offset.x, y: -l.offset.y))
    }

    /// The active layer's selected pixels, document-sized (web: lassoCopyToLayer's source).
    func selectedPixels(_ sel: EditorSelection) -> CGImage? {
        guard let l = activeLayer else { return nil }
        let ctx = EditorRaster.context(width, height)
        ctx.drawUpright(l.image, at: l.offset)
        ctx.setBlendMode(.destinationIn)
        ctx.drawUpright(sel.mask, at: .zero)
        return ctx.makeImage()
    }

    /// Selection added to the active layer's mask, creating one when needed (web: lassoToMask / wandToMask).
    mutating func addToMask(_ sel: EditorSelection) {
        guard let (li, mi) = ensureActiveMask() else { return }
        let ctx = EditorRaster.context(with: layers[li].masks[mi].image)
        ctx.drawUpright(sel.mask, at: .zero)
        layers[li].masks[mi].image = ctx.makeImage()!
        layers[li].masks[mi].visible = true
    }
}

// MARK: - Snapping (web: editor/snap.js)

struct EditorSnapGuide: Equatable {
    var vertical: Bool
    var position: CGFloat
}

enum EditorSnap {
    /// Locks a moving layer's proposed frame to the nearest canvas edge/centre or
    /// other-layer edge/centre within 6 screen px.
    static func compute(frame: CGRect, others: [CGRect], canvas: CGSize, zoom: CGFloat) -> (origin: CGPoint, guides: [EditorSnapGuide]) {
        let threshold = 6 / max(zoom, 0.0001)
        var xs: [CGFloat] = [0, canvas.width, canvas.width / 2]
        var ys: [CGFloat] = [0, canvas.height, canvas.height / 2]
        for o in others {
            xs += [o.minX, o.maxX, o.midX]
            ys += [o.minY, o.maxY, o.midY]
        }
        /// Best (target, shift) pair along one axis.
        func best(_ mine: [CGFloat], _ targets: [CGFloat]) -> (target: CGFloat, shift: CGFloat)? {
            var result: (CGFloat, CGFloat)?
            var bestD = CGFloat.infinity
            for m in mine {
                for t in targets where abs(t - m) < threshold && abs(t - m) < bestD {
                    bestD = abs(t - m)
                    result = (t, t - m)
                }
            }
            return result
        }
        var origin = frame.origin
        var guides: [EditorSnapGuide] = []
        if let x = best([frame.minX, frame.midX, frame.maxX], xs) {
            origin.x += x.shift
            guides.append(EditorSnapGuide(vertical: true, position: x.target))
        }
        if let y = best([frame.minY, frame.midY, frame.maxY], ys) {
            origin.y += y.shift
            guides.append(EditorSnapGuide(vertical: false, position: y.target))
        }
        return (origin, guides)
    }
}

// MARK: - Selection (web: tools/lasso.js, wand.js, _invertSelection)

/// A document-sized alpha mask of the selected pixels, plus the lasso outline when drawn by hand.
struct EditorSelection {
    var mask: CGImage
    var outline: [CGPoint] = []

    enum Mode: String, CaseIterable { case replace, add, subtract }

    static func polygon(_ points: [CGPoint], width: Int, height: Int) -> EditorSelection {
        let ctx = EditorRaster.context(width, height)
        ctx.setFillColor(CGColor(gray: 1, alpha: 1))
        ctx.addLines(between: points)
        ctx.closePath()
        ctx.fillPath()
        return EditorSelection(mask: ctx.makeImage()!, outline: points)
    }

    static func all(width: Int, height: Int) -> EditorSelection {
        let w = CGFloat(width), h = CGFloat(height)
        return polygon([.zero, CGPoint(x: w, y: 0), CGPoint(x: w, y: h), CGPoint(x: 0, y: h)], width: width, height: height)
    }

    func inverted() -> EditorSelection {
        let ctx = EditorRaster.context(mask.width, mask.height)
        ctx.setFillColor(CGColor(gray: 1, alpha: 1))
        ctx.fill(CGRect(x: 0, y: 0, width: mask.width, height: mask.height))
        ctx.setBlendMode(.destinationOut)
        ctx.drawUpright(mask, at: .zero)
        return EditorSelection(mask: ctx.makeImage()!)
    }

    /// `other` combined into this selection (web: wand add / subtract modes).
    func combined(with other: EditorSelection, _ mode: Mode) -> EditorSelection {
        guard mode != .replace else { return other }
        let ctx = EditorRaster.context(with: mask)
        ctx.setBlendMode(mode == .add ? .normal : .destinationOut)
        ctx.drawUpright(other.mask, at: .zero)
        return EditorSelection(mask: ctx.makeImage()!)
    }

    func contains(_ point: CGPoint) -> Bool {
        let x = Int(point.x), y = Int(point.y)
        guard x >= 0, y >= 0, x < mask.width, y < mask.height else { return false }
        let ctx = EditorRaster.context(1, 1)
        ctx.drawUpright(mask, at: CGPoint(x: -x, y: -y))
        return ctx.data!.load(fromByteOffset: 3, as: UInt8.self) > 128
    }

    /// Contiguous flood fill from `seed` over `layer`'s pixels (web: _floodFillMask): every
    /// pixel whose RGBA distance from the seed is within `tolerance` (0–100) × 4.42.
    static func wand(layer: EditorLayer, seed: CGPoint, tolerance: Int, width: Int, height: Int) -> EditorSelection? {
        let img = layer.image
        let (w, h) = (img.width, img.height)
        let sx = Int(seed.x - layer.offset.x), sy = Int(seed.y - layer.offset.y)
        guard sx >= 0, sy >= 0, sx < w, sy < h else { return nil }
        let px = EditorRaster.pixels(img)
        let s = (sy * w + sx) * 4
        let ref = (Int(px[s]), Int(px[s + 1]), Int(px[s + 2]), Int(px[s + 3]))
        let limit = Double(tolerance) * 4.42
        let limit2 = Int(limit * limit)
        func near(_ i: Int) -> Bool {
            let o = i * 4
            let dr = Int(px[o]) - ref.0, dg = Int(px[o + 1]) - ref.1, db = Int(px[o + 2]) - ref.2, da = Int(px[o + 3]) - ref.3
            return dr * dr + dg * dg + db * db + da * da <= limit2
        }
        var hit = [UInt8](repeating: 0, count: w * h)
        var stack = [sy * w + sx]
        hit[stack[0]] = 255
        while let i = stack.popLast() {
            let x = i % w, y = i / w
            if x > 0, hit[i - 1] == 0, near(i - 1) { hit[i - 1] = 255; stack.append(i - 1) }
            if x < w - 1, hit[i + 1] == 0, near(i + 1) { hit[i + 1] = 255; stack.append(i + 1) }
            if y > 0, hit[i - w] == 0, near(i - w) { hit[i - w] = 255; stack.append(i - w) }
            if y < h - 1, hit[i + w] == 0, near(i + w) { hit[i + w] = 255; stack.append(i + w) }
        }
        let ctx = EditorRaster.context(width, height)
        ctx.drawUpright(EditorRaster.mask(alpha: hit, width: w, height: h), at: layer.offset)
        return EditorSelection(mask: ctx.makeImage()!)
    }
}
