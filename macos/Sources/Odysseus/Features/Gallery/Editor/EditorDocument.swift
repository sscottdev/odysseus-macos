import CoreGraphics
import Foundation

// The layered document behind the image editor (web: static/js/galleryEditor.js
// state.layers + editor/composite-helpers.js, canvas-transforms.js, snap.js,
// wire-merge-buttons.js). Pure value types over immutable CGImages, so a history
// snapshot is just a copy of the struct.

/// Bitmap helpers. Every context is sRGB RGBA8 premultiplied with a top-left origin
/// (y down), matching the web canvas; draw images through `drawUpright`.
enum Raster {
    static let space = CGColorSpace(name: CGColorSpace.sRGB)!

    static func context(_ width: Int, _ height: Int) -> CGContext {
        let ctx = CGContext(data: nil, width: max(1, width), height: max(1, height), bitsPerComponent: 8,
                            bytesPerRow: 0, space: space,
                            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
        ctx.translateBy(x: 0, y: CGFloat(max(1, height)))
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
        let count = ctx.bytesPerRow * image.height
        let raw = ctx.data!.bindMemory(to: UInt8.self, capacity: count)
        var out = [UInt8](repeating: 0, count: image.width * image.height * 4)
        for y in 0..<image.height {
            for x in 0..<(image.width * 4) { out[y * image.width * 4 + x] = raw[y * ctx.bytesPerRow + x] }
        }
        return out
    }

    static func image(pixels: [UInt8], width: Int, height: Int) -> CGImage {
        let provider = CGDataProvider(data: Data(pixels) as CFData)!
        return CGImage(width: width, height: height, bitsPerComponent: 8, bitsPerPixel: 32, bytesPerRow: width * 4,
                       space: space, bitmapInfo: CGBitmapInfo(rawValue: CGImageAlphaInfo.premultipliedLast.rawValue),
                       provider: provider, decode: nil, shouldInterpolate: true, intent: .defaultIntent)!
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
    var locked = false
    var masks: [EditorMask] = []
    /// The mask brush/eraser paint into; nil = paint the layer's pixels.
    var activeMaskID: Int?

    var frame: CGRect { CGRect(origin: offset, size: CGSize(width: image.width, height: image.height)) }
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
    mutating func addLayer(named name: String, image: CGImage? = nil, offset: CGPoint = .zero, above index: Int? = nil) -> Int {
        let layer = EditorLayer(id: nextID, name: name, image: image ?? Raster.blank(width, height), offset: offset)
        nextID += 1
        let at = index.map { $0 + 1 } ?? layers.count
        layers.insert(layer, at: min(at, layers.count))
        activeLayerID = layer.id
        return layer.id
    }

    mutating func duplicateLayer(at index: Int) {
        var copy = layers[index]
        copy = EditorLayer(id: nextID, name: copy.name + " copy", image: copy.image, offset: copy.offset,
                           visible: copy.visible, opacity: copy.opacity)
        nextID += 1
        layers.insert(copy, at: index + 1)
        activeLayerID = copy.id
    }

    mutating func deleteLayer(at index: Int) {
        layers.remove(at: index)
        activeLayerID = layers.isEmpty ? nil : layers[max(0, index - 1)].id
    }

    /// Moves a layer one step up (+1) or down (-1) the stack.
    mutating func moveLayer(at index: Int, by step: Int) {
        let to = index + step
        guard layers.indices.contains(to) else { return }
        layers.swapAt(index, to)
    }

    /// Creates (and activates) a blank mask on the layer.
    mutating func addMask(toLayerAt index: Int, image: CGImage? = nil) {
        let mask = EditorMask(id: nextID, name: "Mask \(layers[index].masks.count + 1)",
                              image: image ?? Raster.blank(width, height))
        nextID += 1
        layers[index].masks.append(mask)
        layers[index].activeMaskID = mask.id
    }

    // MARK: Compositing (web: flatten(), composite())

    /// Every visible layer at its opacity and offset, clipped to the document.
    func flattened() -> CGImage { Self.composite(layers.filter(\.visible), width: width, height: height) }

    static func composite(_ layers: [EditorLayer], width: Int, height: Int) -> CGImage {
        let ctx = Raster.context(width, height)
        for layer in layers {
            ctx.setAlpha(layer.opacity)
            ctx.drawUpright(layer.image, at: layer.offset)
        }
        return ctx.makeImage()!
    }

    /// Union of every visible mask (web: buildMergedMaskCanvas); nil when there are none.
    func mergedMask() -> CGImage? {
        let masks = layers.flatMap(\.masks).filter(\.visible)
        guard !masks.isEmpty else { return nil }
        let ctx = Raster.context(width, height)
        for mask in masks { ctx.drawUpright(mask.image, at: .zero) }
        return ctx.makeImage()
    }

    /// Merge the layer into the one beneath it (web: mergeLayerDownAtIndex).
    mutating func mergeDown(at index: Int) {
        guard index >= 1, index < layers.count else { return }
        let upper = layers[index], lower = layers[index - 1]
        layers[index - 1].image = Self.composite([lower, upper], width: width, height: height)
        layers[index - 1].opacity = 1
        layers[index - 1].visible = true
        layers[index - 1].offset = .zero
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
            let ctx = Raster.context(Int(nw), Int(nh))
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
            let ctx = Raster.context(image.width, image.height)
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
            let ctx = Raster.context(Int(r.width), Int(r.height))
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
}

// MARK: - Snapping (web: editor/snap.js)

struct SnapGuide: Equatable {
    var vertical: Bool
    var position: CGFloat
}

/// Locks a moving layer's proposed top-left to the nearest canvas edge/centre or
/// other-layer edge/centre within 6 screen px.
func computeSnap(frame: CGRect, others: [CGRect], canvas: CGSize, zoom: CGFloat) -> (origin: CGPoint, guides: [SnapGuide]) {
    let threshold = 6 / max(zoom, 0.0001)
    var xs: [CGFloat] = [0, canvas.width, canvas.width / 2]
    var ys: [CGFloat] = [0, canvas.height, canvas.height / 2]
    for o in others {
        xs += [o.minX, o.maxX, o.midX]
        ys += [o.minY, o.maxY, o.midY]
    }
    /// Best (target, delta from my edge) pair along one axis.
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
    var guides: [SnapGuide] = []
    if let x = best([frame.minX, frame.midX, frame.maxX], xs) {
        origin.x += x.shift
        guides.append(SnapGuide(vertical: true, position: x.target))
    }
    if let y = best([frame.minY, frame.midY, frame.maxY], ys) {
        origin.y += y.shift
        guides.append(SnapGuide(vertical: false, position: y.target))
    }
    return (origin, guides)
}

// MARK: - Selection (web: tools/lasso.js, wand.js, _invertSelection)

/// A document-sized alpha mask of the selected pixels, plus the lasso outline when drawn by hand.
struct EditorSelection {
    var mask: CGImage
    var outline: [CGPoint] = []

    static func polygon(_ points: [CGPoint], width: Int, height: Int) -> EditorSelection {
        let ctx = Raster.context(width, height)
        ctx.setFillColor(.white)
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
        let ctx = Raster.context(mask.width, mask.height)
        ctx.setFillColor(.white)
        ctx.fill(CGRect(x: 0, y: 0, width: mask.width, height: mask.height))
        ctx.setBlendMode(.destinationOut)
        ctx.drawUpright(mask, at: .zero)
        return EditorSelection(mask: ctx.makeImage()!)
    }

    /// Contiguous flood fill from `seed` over `layer`'s pixels (web: _runMagicWand).
    /// `tolerance` is 0–255 per channel; the result is in document space.
    static func wand(layer: EditorLayer, seed: CGPoint, tolerance: Int, width: Int, height: Int) -> EditorSelection? {
        let img = layer.image
        let (w, h) = (img.width, img.height)
        let sx = Int(seed.x - layer.offset.x), sy = Int(seed.y - layer.offset.y)
        guard sx >= 0, sy >= 0, sx < w, sy < h else { return nil }
        let px = Raster.pixels(img)
        let s = (sy * w + sx) * 4
        let ref = (px[s], px[s + 1], px[s + 2], px[s + 3])
        func near(_ i: Int) -> Bool {
            let o = i * 4
            return abs(Int(px[o]) - Int(ref.0)) <= tolerance && abs(Int(px[o + 1]) - Int(ref.1)) <= tolerance
                && abs(Int(px[o + 2]) - Int(ref.2)) <= tolerance && abs(Int(px[o + 3]) - Int(ref.3)) <= tolerance
        }
        var hit = [UInt8](repeating: 0, count: w * h * 4)
        var seen = [Bool](repeating: false, count: w * h)
        var stack = [sy * w + sx]
        seen[stack[0]] = true
        while let i = stack.popLast() {
            hit.replaceSubrange(i * 4..<i * 4 + 4, with: [255, 255, 255, 255])
            let x = i % w, y = i / w
            for (nx, ny) in [(x - 1, y), (x + 1, y), (x, y - 1), (x, y + 1)] where nx >= 0 && ny >= 0 && nx < w && ny < h {
                let n = ny * w + nx
                if !seen[n] && near(n) { seen[n] = true; stack.append(n) }
            }
        }
        let ctx = Raster.context(width, height)
        ctx.drawUpright(Raster.image(pixels: hit, width: w, height: h), at: layer.offset)
        return EditorSelection(mask: ctx.makeImage()!)
    }
}
