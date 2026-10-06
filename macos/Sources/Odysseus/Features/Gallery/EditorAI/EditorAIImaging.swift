import CoreGraphics
import Foundation

// Mask maths behind the AI tools, kept pure for tests (web: editor/mask-utils.js
// dilateMask, galleryEditor.js applyInpaintFeather, ai-inpaint.js outpaint mask,
// ai-rembg.js rembgApplyEdgeNow, harmonize-masks.js).
enum EditorAIImaging {
    /// Grows (+px) or shrinks (−px) a white-on-transparent mask by blur + threshold.
    static func dilate(_ mask: CGImage, px: Int) -> CGImage {
        guard px != 0 else { return mask }
        let blurred = EditorRaster.blurred(mask, radius: Double(abs(px)))
        let alpha = EditorRaster.alpha(blurred).map { a -> UInt8 in
            (px > 0 ? a > 8 : a >= 247) ? 255 : 0
        }
        return EditorRaster.mask(alpha: alpha, width: mask.width, height: mask.height)
    }

    /// The inpaint result clipped to the user's mask, with its edge shifted by `edge`
    /// px into the AI buffer and softened by `feather` px.
    static func featheredInpaint(ai: CGImage, mask: CGImage, feather: Int, edge: Int) -> CGImage {
        let shaped = dilate(mask, px: edge)
        let soft = EditorRaster.blurred(shaped, radius: Double(feather))
        return EditorRaster.masked(ai, by: EditorRaster.resized(soft, ai.width, ai.height), maskOrigin: .zero)
    }

    /// Live edge cleanup for a background-removed cutout: grow/shrink the alpha
    /// (RGB kept), then blur the whole layer to feather the edge.
    static func cutoutEdge(_ snapshot: CGImage, feather: Int, grow: Int) -> CGImage {
        var out = snapshot
        if grow != 0 {
            let threshold: UInt8 = grow > 0 ? 32 : 200
            let src = EditorRaster.pixels(snapshot)
            // The blur's colour fills pixels the edge grows into (premultiplied storage keeps none).
            let blur = EditorRaster.pixels(EditorRaster.blurred(snapshot, radius: Double(abs(grow))))
            var px = [UInt8](repeating: 0, count: src.count)
            for o in stride(from: 0, to: src.count, by: 4) where blur[o + 3] >= threshold {
                let from = src[o + 3] > 0 ? src : blur
                let a = Int(from[o + 3])
                for c in 0..<3 { px[o + c] = UInt8(min(255, Int(from[o + c]) * 255 / a)) }
                px[o + 3] = 255
            }
            out = EditorRaster.image(pixels: px, width: snapshot.width, height: snapshot.height)
        }
        return EditorRaster.blurred(out, radius: Double(feather))
    }

    /// White over every fully transparent pixel of the composite, grown 12px into the
    /// image so the model sees context (web: #ge-inpaint-outpaint). Nil when nothing is empty.
    static func outpaintMask(_ flattened: CGImage) -> CGImage? {
        let alpha = EditorRaster.alpha(flattened)
        guard alpha.contains(0) else { return nil }
        let raw = EditorRaster.mask(alpha: alpha.map { $0 == 0 ? 255 : 0 }, width: flattened.width, height: flattened.height)
        let grown = EditorRaster.alpha(EditorRaster.blurred(raw, radius: 12)).map { $0 > 6 ? UInt8(255) : 0 }
        return EditorRaster.mask(alpha: grown, width: flattened.width, height: flattened.height)
    }

    /// Opaque greyscale version of a white-on-transparent mask (what PIL reads as "L").
    static func opaque(_ mask: CGImage) -> CGImage {
        let ctx = EditorRaster.context(mask.width, mask.height)
        ctx.setFillColor(CGColor(gray: 0, alpha: 1))
        ctx.fill(CGRect(x: 0, y: 0, width: mask.width, height: mask.height))
        ctx.drawUpright(mask, at: .zero)
        return ctx.makeImage()!
    }

    /// Feathered full shape of the pasted layers: where harmonize may shift colour.
    static func bodyMask(_ foreground: CGImage, feather: Int) -> CGImage {
        EditorRaster.blurred(opaque(foreground), radius: Double(feather), clamp: true)
    }

    /// Feathered band along the pasted layers' edges: where harmonize's seam fix redraws.
    static func seamMask(_ foreground: CGImage, feather: Int) -> CGImage {
        let blurred = EditorRaster.pixels(EditorRaster.blurred(opaque(foreground), radius: Double(feather), clamp: true))
        let (w, h) = (foreground.width, foreground.height)
        var px = [UInt8](repeating: 255, count: w * h * 4)
        for i in 0..<(w * h) {
            let wt = UInt8(max(0, 255 - abs(Int(blurred[i * 4]) - 128) * 2))
            px[i * 4] = wt; px[i * 4 + 1] = wt; px[i * 4 + 2] = wt
        }
        return EditorRaster.blurred(EditorRaster.image(pixels: px, width: w, height: h), radius: Double(max(2, feather / 4)), clamp: true)
    }

    /// Inpaint buffer the model fills around the brush (web padPx).
    static func inpaintPadding(width: Int, height: Int) -> Int {
        min(80, max(20, Int((Double(min(width, height)) * 0.04).rounded())))
    }
}
