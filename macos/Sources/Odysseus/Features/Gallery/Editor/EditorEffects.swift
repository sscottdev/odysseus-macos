import CoreImage
import CoreImage.CIFilterBuiltins
import Foundation

/// A layer's non-destructive adjustments (galleryEditor.js `createLayer().adjustments`,
/// editor/fx/pixel-pass.js, filter-string.js): CSS-style brightness / contrast /
/// saturate / hue-rotate, then Levels, then Color Balance.
struct EditorAdjustments: Equatable, Codable {
    var brightness = 1.0   // 0…2
    var contrast = 1.0     // 0…2
    var saturation = 1.0   // 0…2
    var hue = 0.0          // degrees −180…180
    var inBlack = 0.0, inWhite = 255.0, gamma = 1.0, outBlack = 0.0, outWhite = 255.0
    /// Shadows / midtones / highlights × r,g,b, each −100…100.
    var balance = [Double](repeating: 0, count: 9)

    var isIdentity: Bool { self == EditorAdjustments() }

    /// `src` with the adjustments applied (same size, straight pixel maths).
    func apply(to src: CGImage) -> CGImage {
        guard !isIdentity else { return src }
        var px = EditorRaster.pixels(src)
        let m = colorMatrix()
        let lut = levelsLUT()
        let usesBalance = balance.contains { $0 != 0 }
        var wS = [Double](repeating: 0, count: 256), wM = wS, wH = wS
        if usesBalance {
            let sig2 = 2 * 0.25 * 0.25
            for v in 0..<256 {
                let t = Double(v) / 255
                wS[v] = exp(-(t * t) / sig2); wM[v] = exp(-((t - 0.5) * (t - 0.5)) / sig2); wH[v] = exp(-((1 - t) * (1 - t)) / sig2)
            }
        }
        let b = balance.map { $0 * 0.6 }
        for i in stride(from: 0, to: px.count, by: 4) {
            let a = Double(px[i + 3])
            guard a > 0 else { continue }
            // Unpremultiply to 0…1.
            var r = Double(px[i]) / a, g = Double(px[i + 1]) / a, bl = Double(px[i + 2]) / a
            (r, g, bl) = (m[0] * r + m[1] * g + m[2] * bl + m[3], m[4] * r + m[5] * g + m[6] * bl + m[7],
                          m[8] * r + m[9] * g + m[10] * bl + m[11])
            var R = lut[Self.byte(r)], G = lut[Self.byte(g)], B = lut[Self.byte(bl)]
            if usesBalance {
                let y = Int(0.2126 * R + 0.7152 * G + 0.0722 * B)
                let (s, mid, h) = (wS[y], wM[y], wH[y])
                R += b[0] * s + b[3] * mid + b[6] * h
                G += b[1] * s + b[4] * mid + b[7] * h
                B += b[2] * s + b[5] * mid + b[8] * h
            }
            let k = a / 255
            px[i] = UInt8(max(0, min(255, R)) * k)
            px[i + 1] = UInt8(max(0, min(255, G)) * k)
            px[i + 2] = UInt8(max(0, min(255, B)) * k)
        }
        return EditorRaster.image(pixels: px, width: src.width, height: src.height)
    }

    private static func byte(_ v: Double) -> Int { Int((max(0, min(1, v)) * 255).rounded()) }

    /// brightness · contrast · saturate · hue-rotate as one 3×4 matrix (CSS filter order).
    func colorMatrix() -> [Double] {
        typealias M = [Double]  // 3×4 row-major: r' = m0 r + m1 g + m2 b + m3
        func mul(_ a: M, _ b: M) -> M {  // a ∘ b (apply b, then a)
            var o = M(repeating: 0, count: 12)
            for r in 0..<3 {
                for c in 0..<3 { o[r * 4 + c] = (0..<3).reduce(0) { $0 + a[r * 4 + $1] * b[$1 * 4 + c] } }
                o[r * 4 + 3] = (0..<3).reduce(0) { $0 + a[r * 4 + $1] * b[$1 * 4 + 3] } + a[r * 4 + 3]
            }
            return o
        }
        let bri: M = [brightness, 0, 0, 0, 0, brightness, 0, 0, 0, 0, brightness, 0]
        let off = 0.5 * (1 - contrast)
        let con: M = [contrast, 0, 0, off, 0, contrast, 0, off, 0, 0, contrast, off]
        let s = saturation
        let sat: M = [0.213 + 0.787 * s, 0.715 - 0.715 * s, 0.072 - 0.072 * s, 0,
                      0.213 - 0.213 * s, 0.715 + 0.285 * s, 0.072 - 0.072 * s, 0,
                      0.213 - 0.213 * s, 0.715 - 0.715 * s, 0.072 + 0.928 * s, 0]
        let rad = hue * .pi / 180, c = cos(rad), n = sin(rad)
        let hueM: M = [0.213 + c * 0.787 - n * 0.213, 0.715 - c * 0.715 - n * 0.715, 0.072 - c * 0.072 + n * 0.928, 0,
                       0.213 - c * 0.213 + n * 0.143, 0.715 + c * 0.285 + n * 0.140, 0.072 - c * 0.072 - n * 0.283, 0,
                       0.213 - c * 0.213 - n * 0.787, 0.715 - c * 0.715 + n * 0.715, 0.072 + c * 0.928 + n * 0.072, 0]
        return mul(hueM, mul(sat, mul(con, bri)))
    }

    /// pixel-pass.js levels LUT (0…255 → 0…255, as Double).
    func levelsLUT() -> [Double] {
        let inLow = max(0, min(254, inBlack)), inHigh = max(inLow + 1, min(255, inWhite))
        let g = max(0.1, gamma), outLow = max(0, min(255, outBlack)), outHigh = max(outLow, min(255, outWhite))
        return (0..<256).map { v in
            let t = pow(max(0, min(1, (Double(v) - inLow) / (inHigh - inLow))), 1 / g)
            return (t * (outHigh - outLow) + outLow).rounded()
        }
    }
}

/// Destructive filters, selection refinement, free transform and clone stamping.
enum EditorEffects {
    /// Zoom Blur… (galleryEditor.js `_zoomBlur`): radial blur from the image centre.
    static func zoomBlurred(_ image: CGImage, strength: Double) -> CGImage {
        let input = CIImage(cgImage: image)
        let f = CIFilter.zoomBlur()
        f.inputImage = input.clampedToExtent()
        f.center = CGPoint(x: input.extent.midX, y: input.extent.midY)
        f.amount = Float(strength)
        guard let out = f.outputImage?.cropped(to: input.extent) else { return image }
        return EditorRaster.ci.createCGImage(out, from: input.extent, format: .RGBA8, colorSpace: EditorRaster.space) ?? image
    }

    /// `filtered` where `selection` (document space, layer at `offset`) covers, `original` elsewhere.
    static func blend(_ original: CGImage, _ filtered: CGImage, selection: CGImage?, offset: CGPoint) -> CGImage {
        guard let selection else { return filtered }
        let inside = EditorRaster.masked(filtered, by: selection, maskOrigin: CGPoint(x: -offset.x, y: -offset.y))
        let ctx = EditorRaster.context(with: EditorRaster.erased(original, by: selection, maskOrigin: CGPoint(x: -offset.x, y: -offset.y)))
        ctx.drawUpright(inside, at: .zero)
        return ctx.makeImage()!
    }

    /// Selection "Edge stroke" (grow > 0 expands, < 0 contracts) then "Feather"
    /// (galleryEditor.js lasso/wand refine sliders, applied before baking).
    static func refined(_ mask: CGImage, grow: Double, feather: Double) -> CGImage {
        var out = mask
        if abs(grow) >= 1 {
            let input = CIImage(cgImage: out)
            let filter: CIFilter = grow > 0 ? {
                let f = CIFilter.morphologyMaximum(); f.inputImage = input; f.radius = Float(grow); return f
            }() : {
                let f = CIFilter.morphologyMinimum(); f.inputImage = input; f.radius = Float(-grow); return f
            }()
            if let o = filter.outputImage?.cropped(to: input.extent),
               let cg = EditorRaster.ci.createCGImage(o, from: input.extent, format: .RGBA8, colorSpace: EditorRaster.space) {
                out = cg
            }
        }
        return EditorRaster.blurred(out, radius: feather / 2)
    }

    /// Free transform (galleryEditor.js `_startTransform` popup values): the layer
    /// scaled by `sx`/`sy` and rotated by `degrees` about its centre. Returns the new
    /// pixels and the offset that keeps the centre in place.
    static func transformed(_ image: CGImage, offset: CGPoint, sx: Double, sy: Double, degrees: Double) -> (CGImage, CGPoint) {
        let w = Double(image.width) * sx, h = Double(image.height) * sy
        let rad = degrees * .pi / 180
        let bw = abs(w * cos(rad)) + abs(h * sin(rad)), bh = abs(w * sin(rad)) + abs(h * cos(rad))
        let ow = max(1, Int((bw - 1e-6).rounded(.up))), oh = max(1, Int((bh - 1e-6).rounded(.up)))
        let ctx = EditorRaster.context(ow, oh)
        ctx.translateBy(x: CGFloat(ow) / 2, y: CGFloat(oh) / 2)
        ctx.rotate(by: CGFloat(rad))
        ctx.translateBy(x: CGFloat(-w / 2), y: CGFloat(-h / 2))
        ctx.saveGState()
        ctx.translateBy(x: 0, y: CGFloat(h))
        ctx.scaleBy(x: 1, y: -1)
        ctx.draw(image, in: CGRect(x: 0, y: 0, width: w, height: h))
        ctx.restoreGState()
        let cx = offset.x + CGFloat(image.width) / 2, cy = offset.y + CGFloat(image.height) / 2
        return (ctx.makeImage()!, CGPoint(x: (cx - CGFloat(ow) / 2).rounded(), y: (cy - CGFloat(oh) / 2).rounded()))
    }

    /// Clone stamp (editor/tools/clone.js): paints `source` (a layer snapshot at
    /// `sourceOffset`) shifted by `delta` (stroke start − source point) through the
    /// stroke's coverage onto `target`.
    static func cloned(target: CGImage, targetOffset: CGPoint, source: CGImage, sourceOffset: CGPoint,
                       delta: CGPoint, stroke: EditorStroke) -> CGImage {
        let coverage = stroke.coverage(width: target.width, height: target.height, origin: targetOffset)
        // The source pixels that land under each target pixel.
        let shifted = EditorRaster.context(target.width, target.height)
        shifted.drawUpright(source, at: CGPoint(x: sourceOffset.x - targetOffset.x + delta.x,
                                                y: sourceOffset.y - targetOffset.y + delta.y))
        let ink = EditorRaster.masked(shifted.makeImage()!, by: coverage, maskOrigin: .zero)
        let ctx = EditorRaster.context(with: target)
        ctx.setAlpha(stroke.alpha)
        ctx.drawUpright(ink, at: .zero)
        return ctx.makeImage()!
    }
}
