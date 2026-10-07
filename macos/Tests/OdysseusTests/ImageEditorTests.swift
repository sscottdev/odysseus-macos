import CoreGraphics
import Foundation
import OdysseusKit
import Testing
@testable import Odysseus

// Pure logic behind the gallery image editor: history, transforms, compositing,
// selection, strokes, shortcuts and the AI tools' mask maths.

private func solid(_ w: Int, _ h: Int, _ rgba: (UInt8, UInt8, UInt8, UInt8)) -> CGImage {
    var px = [UInt8](repeating: 0, count: w * h * 4)
    for i in 0..<(w * h) { px[i * 4] = rgba.0; px[i * 4 + 1] = rgba.1; px[i * 4 + 2] = rgba.2; px[i * 4 + 3] = rgba.3 }
    return EditorRaster.image(pixels: px, width: w, height: h)
}

/// Premultiplied RGBA at (x, y), y down.
private func pixel(_ img: CGImage, _ x: Int, _ y: Int) -> [UInt8] {
    let px = EditorRaster.pixels(img)
    let o = (y * img.width + x) * 4
    return Array(px[o..<o + 4])
}

private func alpha(_ img: CGImage, _ x: Int, _ y: Int) -> UInt8 { pixel(img, x, y)[3] }

/// 4×2 image: left half red, right half blue.
private func halves() -> CGImage {
    var px = [UInt8](repeating: 0, count: 4 * 2 * 4)
    for y in 0..<2 { for x in 0..<4 { let o = (y * 4 + x) * 4; px[o] = x < 2 ? 255 : 0; px[o + 2] = x < 2 ? 0 : 255; px[o + 3] = 255 } }
    return EditorRaster.image(pixels: px, width: 4, height: 2)
}

@Suite struct ImageEditorHistoryTests {
    @Test func undoRedoAndJump() {
        var h = EditorHistory<Int>()
        h.record("a", 0)
        h.record("b", 1)
        h.record("c", 2)
        #expect(h.undo(current: 3) == 2)
        #expect(h.undo(current: 2) == 1)
        #expect(h.redo(current: 1) == 2)
        #expect(h.undoStack.map(\.label) == ["a", "b"] && h.redoStack.map(\.label) == ["c"])
        #expect(h.jump(-2, current: 2) == 0)
        #expect(h.jump(3, current: 0) == 3)
        h.record("d", 3)
        #expect(!h.canRedo)
    }

    @Test func keepsTheLastTwentySteps() {
        var h = EditorHistory<Int>()
        for i in 0..<25 { h.record("\(i)", i) }
        #expect(h.undoStack.count == 20 && h.undoStack.first?.state == 5)
    }

    @MainActor @Test func liveEditsRecordOneStepAndEditsRecordEach() {
        let m = EditorModel(client: OdysseusClient(baseURL: URL(string: "http://127.0.0.1:9")!),
                            source: .image(URL(string: "http://127.0.0.1:9/x.png")!), imageID: nil)
        m.edit("Add layer") { $0 = EditorDocument(image: solid(8, 8, (255, 0, 0, 255))) }
        let id = m.doc.layers[0].id
        for v in stride(from: 0.9, through: 0.3, by: -0.1) { m.setOpacity(id, v) }
        m.commitLive("Layer opacity")
        #expect(m.history.undoStack.map(\.label) == ["Add layer", "Layer opacity"])
        #expect(abs(m.doc.layers[0].opacity - 0.3) < 0.001)
        m.undo()
        #expect(m.doc.layers[0].opacity == 1)
        m.edit("No-op") { _ in }
        #expect(m.history.undoStack.count == 1)  // unchanged documents aren't recorded
    }
}

@Suite struct ImageEditorDocumentTests {
    @Test func compositeHonoursOffsetOpacityAndVisibility() {
        var d = EditorDocument(image: solid(4, 4, (0, 0, 255, 255)))
        d.addLayer(named: "red", image: solid(2, 2, (255, 0, 0, 255)), offset: CGPoint(x: 2, y: 2))
        d.layers[1].opacity = 0.5
        let flat = d.flattened()
        #expect(pixel(flat, 0, 0) == [0, 0, 255, 255])
        let mixed = pixel(flat, 3, 3)
        #expect(abs(Int(mixed[0]) - 128) <= 2 && abs(Int(mixed[2]) - 127) <= 2)
        d.layers[1].visible = false
        #expect(pixel(d.flattened(), 3, 3) == [0, 0, 255, 255])
    }

    @Test func rotateFlipAndCropMovePixels() {
        var d = EditorDocument(image: halves())
        d.rotate(degrees: 90)  // clockwise: red (left) goes to the top
        #expect(d.width == 2 && d.height == 4)
        #expect(pixel(d.layers[0].image, 0, 0)[0] == 255 && pixel(d.layers[0].image, 0, 3)[2] == 255)
        d.rotate(degrees: 270)
        #expect(d.width == 4 && pixel(d.layers[0].image, 0, 0)[0] == 255)
        d.flip(.horizontal)
        #expect(pixel(d.layers[0].image, 0, 0)[2] == 255 && pixel(d.layers[0].image, 3, 0)[0] == 255)
        d.crop(to: CGRect(x: 2, y: 0, width: 2, height: 2))
        #expect(d.width == 2 && d.height == 2 && pixel(d.layers[0].image, 0, 1)[0] == 255)
    }

    @Test func flipMirrorsLayerOffsets() {
        var d = EditorDocument(image: solid(10, 10, (0, 0, 0, 255)))
        d.addLayer(named: "dot", image: solid(2, 2, (255, 255, 255, 255)), offset: CGPoint(x: 1, y: 3))
        d.flip(.horizontal)
        #expect(d.layers[1].offset == CGPoint(x: 7, y: 3))
        d.flip(.vertical)
        #expect(d.layers[1].offset == CGPoint(x: 7, y: 5))
    }

    @Test func mergeDownAndMergeAll() {
        var d = EditorDocument(image: solid(4, 4, (0, 0, 255, 255)))
        d.addLayer(named: "red", image: solid(2, 2, (255, 0, 0, 255)), offset: CGPoint(x: 1, y: 1))
        d.addLayer(named: "hidden", image: solid(4, 4, (0, 255, 0, 255)))
        d.layers[2].visible = false
        d.mergeDown(at: 1)
        #expect(d.layers.map(\.name) == ["Background", "hidden"])
        #expect(pixel(d.layers[0].image, 1, 1) == [255, 0, 0, 255] && pixel(d.layers[0].image, 0, 0) == [0, 0, 255, 255])
        d.addLayer(named: "top", image: solid(1, 1, (255, 255, 255, 255)))
        d.mergeAllVisible()
        #expect(d.layers.count == 1 && pixel(d.layers[0].image, 0, 0) == [255, 255, 255, 255])
        d.flattenCopy()
        #expect(d.layers.map(\.name) == ["Background", "Flattened"])
    }

    @Test func layerStackOperations() {
        var d = EditorDocument(image: solid(2, 2, (0, 0, 0, 255)))
        let a = d.addLayer(named: "A")
        d.duplicateLayer(at: 1)
        #expect(d.layers.map(\.name) == ["Background", "A", "A copy"])
        d.moveLayer(from: 2, to: 0)
        #expect(d.layers.map(\.name) == ["A copy", "Background", "A"])
        d.deleteLayer(at: 2)
        #expect(d.layers.count == 2 && d.activeLayerID != a)
        d.scale(by: 2)
        #expect(d.width == 4 && d.layers.allSatisfy { $0.image.width == 4 })
    }

    @Test func strokesPaintEraseAndTargetTheActiveMask() {
        var d = EditorDocument(image: solid(20, 20, (0, 0, 255, 255)))
        d.paint(EditorStroke(points: [CGPoint(x: 2, y: 10), CGPoint(x: 18, y: 10)], size: 4,
                             color: CGColor(srgbRed: 1, green: 0, blue: 0, alpha: 1)))
        #expect(pixel(d.layers[0].image, 10, 10) == [255, 0, 0, 255])
        #expect(pixel(d.layers[0].image, 10, 2) == [0, 0, 255, 255])
        d.paint(EditorStroke(points: [CGPoint(x: 10, y: 10)], size: 6, erase: true))
        #expect(alpha(d.layers[0].image, 10, 10) == 0)

        // With a mask selected the brush paints white into the mask, not the pixels.
        _ = d.ensureActiveMask()
        d.paint(EditorStroke(points: [CGPoint(x: 5, y: 5)], size: 4, color: CGColor(srgbRed: 1, green: 0, blue: 0, alpha: 1), alpha: 0.2))
        #expect(pixel(d.layers[0].masks[0].image, 5, 5) == [255, 255, 255, 255])
        #expect(pixel(d.layers[0].image, 5, 5) == [0, 0, 255, 255])
        #expect(d.mergedMask().map { alpha($0, 5, 5) } == 255)
    }

    @Test func selectionActions() {
        var d = EditorDocument(image: solid(10, 10, (0, 255, 0, 255)))
        let sel = EditorSelection.polygon([CGPoint(x: 0, y: 0), CGPoint(x: 5, y: 0), CGPoint(x: 5, y: 10), CGPoint(x: 0, y: 10)],
                                          width: 10, height: 10)
        let copy = d.selectedPixels(sel)!
        #expect(alpha(copy, 2, 5) == 255 && alpha(copy, 7, 5) == 0)
        d.addToMask(sel)
        #expect(alpha(d.layers[0].masks[0].image, 2, 2) == 255)
        d.eraseSelection(sel)
        #expect(alpha(d.layers[0].image, 2, 5) == 0 && alpha(d.layers[0].image, 7, 5) == 255)
    }

    @Test func foregroundIsTheUnionAboveTheBase() {
        var d = EditorDocument(image: solid(6, 6, (0, 0, 0, 255)))
        #expect(d.foreground() == nil)
        d.addLayer(named: "paste", image: solid(2, 2, (9, 9, 9, 255)), offset: CGPoint(x: 3, y: 3))
        let fg = d.foreground()!
        #expect(alpha(fg, 4, 4) == 255 && alpha(fg, 1, 1) == 0)
    }

    @Test func encodeDecodeRoundTrip() throws {
        let img = halves()
        let back = try #require(EditorRaster.decode(EditorRaster.encode(img)))
        #expect(back.width == 4 && pixel(back, 0, 0) == [255, 0, 0, 255])
        let jpeg = try #require(EditorRaster.decode(EditorRaster.encode(solid(2, 2, (0, 0, 0, 0)), as: .jpeg)))
        #expect(pixel(jpeg, 0, 0)[0] > 240)  // transparency flattens to white
    }
}

@Suite struct ImageEditorSelectionTests {
    @Test func wandFloodsContiguousSimilarPixels() throws {
        var px = [UInt8](repeating: 0, count: 6 * 1 * 4)
        let colors: [(UInt8, UInt8, UInt8)] = [(200, 0, 0), (210, 0, 0), (0, 0, 200), (200, 0, 0), (200, 0, 0), (205, 5, 0)]
        for (i, c) in colors.enumerated() { px[i * 4] = c.0; px[i * 4 + 1] = c.1; px[i * 4 + 2] = c.2; px[i * 4 + 3] = 255 }
        let layer = EditorLayer(id: 1, name: "L", image: EditorRaster.image(pixels: px, width: 6, height: 1), offset: CGPoint(x: 1, y: 0))
        let sel = try #require(EditorSelection.wand(layer: layer, seed: CGPoint(x: 1.5, y: 0.5), tolerance: 24, width: 8, height: 1))
        // Layer x 0–1 (doc 1–2) join; the blue pixel stops the fill.
        #expect((0..<8).map { alpha(sel.mask, $0, 0) > 0 } == [false, true, true, false, false, false, false, false])
        let tight = try #require(EditorSelection.wand(layer: layer, seed: CGPoint(x: 1.5, y: 0.5), tolerance: 1, width: 8, height: 1))
        #expect(alpha(tight.mask, 2, 0) == 0)
        #expect(EditorSelection.wand(layer: layer, seed: CGPoint(x: 0, y: 0), tolerance: 24, width: 8, height: 1) == nil)
    }

    @Test func combineInvertAndHitTest() {
        let left = EditorSelection.polygon([.zero, CGPoint(x: 5, y: 0), CGPoint(x: 5, y: 10), CGPoint(x: 0, y: 10)], width: 10, height: 10)
        let all = EditorSelection.all(width: 10, height: 10)
        #expect(left.contains(CGPoint(x: 2, y: 2)) && !left.contains(CGPoint(x: 8, y: 2)))
        #expect(left.inverted().contains(CGPoint(x: 8, y: 2)) && !left.inverted().contains(CGPoint(x: 2, y: 2)))
        let minus = all.combined(with: left, .subtract)
        #expect(!minus.contains(CGPoint(x: 2, y: 2)) && minus.contains(CGPoint(x: 8, y: 2)))
        #expect(left.combined(with: minus, .add).contains(CGPoint(x: 8, y: 8)))
        #expect(!left.contains(CGPoint(x: -1, y: 2)))
    }

    @Test func snapLocksToCanvasAndLayerEdges() {
        let snap = EditorSnap.compute(frame: CGRect(x: 3, y: 50, width: 20, height: 20), others: [CGRect(x: 100, y: 0, width: 10, height: 47)],
                                      canvas: CGSize(width: 200, height: 200), zoom: 1)
        #expect(snap.origin == CGPoint(x: 0, y: 47))
        #expect(snap.guides == [EditorSnapGuide(vertical: true, position: 0), EditorSnapGuide(vertical: false, position: 47)])
        // At 4× zoom the 6px threshold is 1.5 document px, so 3px away no longer snaps.
        #expect(EditorSnap.compute(frame: CGRect(x: 3, y: 50, width: 20, height: 20), others: [], canvas: CGSize(width: 200, height: 200), zoom: 4).guides.isEmpty)
    }

    @Test func serverMasksBecomeAlpha() {
        var px = [UInt8](repeating: 0, count: 2 * 4)
        px[0] = 255; px[1] = 255; px[2] = 255; px[3] = 255  // white
        px[7] = 255                                          // opaque black
        let mask = EditorModel.alphaFromLuminance(EditorRaster.image(pixels: px, width: 2, height: 1))
        #expect(alpha(mask, 0, 0) == 255 && alpha(mask, 1, 0) == 0)
    }
}

@Suite struct ImageEditorShortcutTests {
    @Test func mapsKeysLikeTheWebEditor() {
        typealias M = EditorShortcuts.Modifiers
        #expect(EditorShortcuts.command(key: "z", modifiers: .command) == .undo)
        #expect(EditorShortcuts.command(key: "z", modifiers: [.command, .shift]) == .redo)
        #expect(EditorShortcuts.command(key: "s", modifiers: .command) == .save)
        #expect(EditorShortcuts.command(key: "s", modifiers: [.command, .shift]) == .saveCopy)
        #expect(EditorShortcuts.command(key: "e", modifiers: [.command, .shift]) == .export)
        #expect(EditorShortcuts.command(key: "i", modifiers: [.command, .option]) == .invertSelection)
        #expect(EditorShortcuts.command(key: "j", modifiers: [.command, .option]) == .newLayer)
        #expect(EditorShortcuts.command(key: "d", modifiers: [.command, .shift]) == .deselect)
        #expect(EditorShortcuts.command(key: "m", modifiers: []) == .tool(.inpaint))
        #expect(EditorShortcuts.command(key: "s", modifiers: []) == .tool(.sharpen))
        #expect(EditorShortcuts.command(key: "v", modifiers: []) == .tool(.move))
        #expect(EditorShortcuts.command(key: "v", modifiers: .command) == .paste)
        #expect(EditorShortcuts.command(key: "]", modifiers: []) == .brushBigger)
        #expect(EditorShortcuts.command(key: "?", modifiers: .shift) == .toggleShortcuts)
        #expect(EditorShortcuts.command(key: "escape", modifiers: []) == .cancel)
        #expect(EditorShortcuts.command(key: "b", modifiers: .option) == nil)
        #expect(EditorShortcuts.command(key: "q", modifiers: []) == nil)
    }
}

@Suite struct ImageEditorAIImagingTests {
    private func dot(_ size: Int, _ rect: CGRect) -> CGImage {
        let ctx = EditorRaster.context(size, size)
        ctx.setFillColor(CGColor(gray: 1, alpha: 1))
        ctx.fill(rect)
        return ctx.makeImage()!
    }

    @Test func dilateGrowsAndShrinks() {
        let m = dot(40, CGRect(x: 15, y: 15, width: 10, height: 10))
        let grown = EditorAIImaging.dilate(m, px: 4)
        #expect(alpha(grown, 12, 20) == 255 && alpha(grown, 2, 20) == 0)
        let big = dot(40, CGRect(x: 5, y: 5, width: 30, height: 30))
        let shrunk = EditorAIImaging.dilate(big, px: -3)
        #expect(alpha(shrunk, 20, 20) == 255 && alpha(shrunk, 5, 20) == 0)
        #expect(EditorAIImaging.dilate(m, px: 0) === m)
    }

    @Test func inpaintResultIsClippedToTheMaskThenFeathered() {
        let ai = solid(40, 40, (255, 0, 0, 255))
        let m = dot(40, CGRect(x: 10, y: 10, width: 20, height: 20))
        let hard = EditorAIImaging.featheredInpaint(ai: ai, mask: m, feather: 0, edge: 0)
        #expect(alpha(hard, 20, 20) == 255 && alpha(hard, 5, 5) == 0)
        let wider = EditorAIImaging.featheredInpaint(ai: ai, mask: m, feather: 0, edge: 5)
        #expect(alpha(wider, 7, 20) == 255)
        let soft = EditorAIImaging.featheredInpaint(ai: ai, mask: m, feather: 4, edge: 0)
        #expect(alpha(soft, 10, 20) > 0 && alpha(soft, 10, 20) < 255)
    }

    @Test func outpaintMaskCoversEmptyAreasOnly() {
        let ctx = EditorRaster.context(60, 60)
        ctx.setFillColor(CGColor(gray: 0.5, alpha: 1))
        ctx.fill(CGRect(x: 0, y: 0, width: 30, height: 60))
        let m = EditorAIImaging.outpaintMask(ctx.makeImage()!)!
        #expect(alpha(m, 50, 30) == 255 && alpha(m, 5, 30) == 0)
        #expect(alpha(m, 25, 30) == 255)  // grown into the image for context
        #expect(EditorAIImaging.outpaintMask(solid(4, 4, (1, 1, 1, 255))) == nil)
    }

    @Test func cutoutEdgeGrowsShrinksAndFeathers() {
        let cut = EditorRaster.masked(solid(40, 40, (0, 200, 0, 255)), by: dot(40, CGRect(x: 10, y: 10, width: 20, height: 20)), maskOrigin: .zero)
        let grown = EditorAIImaging.cutoutEdge(cut, feather: 0, grow: 4)
        #expect(alpha(grown, 8, 20) == 255 && pixel(grown, 8, 20)[1] > 150)
        let shrunk = EditorAIImaging.cutoutEdge(cut, feather: 0, grow: -4)
        #expect(alpha(shrunk, 11, 20) == 0 && alpha(shrunk, 20, 20) == 255)
        let soft = EditorAIImaging.cutoutEdge(cut, feather: 3, grow: 0)
        #expect(alpha(soft, 10, 20) < 255 && alpha(soft, 9, 20) > 0)
    }

    @Test func harmonizeMasksAndPadding() {
        let fg = dot(100, CGRect(x: 30, y: 30, width: 40, height: 40))
        let body = EditorAIImaging.bodyMask(fg, feather: 2)
        #expect(pixel(body, 50, 50)[0] == 255 && pixel(body, 5, 5) == [0, 0, 0, 255])
        let seam = EditorAIImaging.seamMask(fg, feather: 6)
        #expect(pixel(seam, 30, 50)[0] > 150 && pixel(seam, 50, 50)[0] < 60 && pixel(seam, 2, 2)[0] < 60)
        #expect(EditorAIImaging.inpaintPadding(width: 900, height: 600) == 24)
        #expect(EditorAIImaging.inpaintPadding(width: 100, height: 100) == 20)
        #expect(EditorAIImaging.inpaintPadding(width: 4000, height: 4000) == 80)
    }
}
