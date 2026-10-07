import CoreGraphics
import Foundation
import OdysseusKit
import Testing
@testable import Odysseus

private func solid(_ w: Int, _ h: Int, _ rgba: (UInt8, UInt8, UInt8, UInt8)) -> CGImage {
    var px = [UInt8](repeating: 0, count: w * h * 4)
    for i in 0..<(w * h) { px[i * 4] = rgba.0; px[i * 4 + 1] = rgba.1; px[i * 4 + 2] = rgba.2; px[i * 4 + 3] = rgba.3 }
    return EditorRaster.image(pixels: px, width: w, height: h)
}

private func pixel(_ img: CGImage, _ x: Int, _ y: Int) -> [UInt8] {
    let px = EditorRaster.pixels(img)
    let o = (y * img.width + x) * 4
    return Array(px[o..<o + 4])
}

@Test func adjustmentsMatchCSSFilters() {
    let grey = solid(2, 2, (100, 100, 100, 255))
    #expect(EditorAdjustments().apply(to: grey) === grey)  // identity is free
    var a = EditorAdjustments()
    a.brightness = 2
    #expect(pixel(a.apply(to: grey), 0, 0)[0] == 200)
    a = EditorAdjustments()
    a.saturation = 0
    let red = solid(1, 1, (255, 0, 0, 255))
    let g = pixel(a.apply(to: red), 0, 0)
    #expect(g[0] == g[1] && g[1] == g[2] && g[3] == 255)  // greyscale
    a = EditorAdjustments()
    a.inBlack = 100; a.inWhite = 200
    #expect(pixel(a.apply(to: solid(1, 1, (150, 150, 150, 255))), 0, 0)[0] == 128)
    a = EditorAdjustments()
    a.balance[3] = 100  // midtones toward red
    #expect(pixel(a.apply(to: solid(1, 1, (128, 128, 128, 255))), 0, 0)[0] > 170)
    // Transparent pixels stay transparent.
    a = EditorAdjustments(); a.brightness = 2
    #expect(pixel(a.apply(to: solid(1, 1, (0, 0, 0, 0))), 0, 0) == [0, 0, 0, 0])
}

@Test func compositeAppliesLayerFX() {
    var d = EditorDocument(image: solid(4, 4, (100, 100, 100, 255)))
    d.layers[0].adjustments.brightness = 0.5
    #expect(pixel(d.flattened(), 1, 1)[0] == 50)
}

@Test func transformKeepsTheCentreAndScales() {
    let img = solid(10, 4, (255, 0, 0, 255))
    let (scaled, off) = EditorEffects.transformed(img, offset: CGPoint(x: 20, y: 20), sx: 2, sy: 2, degrees: 0)
    #expect(scaled.width == 20 && scaled.height == 8)
    #expect(off == CGPoint(x: 15, y: 18))
    let (rot, _) = EditorEffects.transformed(img, offset: .zero, sx: 1, sy: 1, degrees: 90)
    #expect(rot.width == 4 && rot.height == 10)
}

@Test func selectionGrowsAndShrinks() {
    let sel = EditorSelection.polygon([CGPoint(x: 10, y: 10), CGPoint(x: 20, y: 10), CGPoint(x: 20, y: 20), CGPoint(x: 10, y: 20)],
                                      width: 30, height: 30)
    let grown = EditorEffects.refined(sel.mask, grow: 3, feather: 0)
    #expect(pixel(grown, 8, 15)[3] > 200 && pixel(sel.mask, 8, 15)[3] == 0)
    let shrunk = EditorEffects.refined(sel.mask, grow: -3, feather: 0)
    #expect(pixel(shrunk, 11, 15)[3] == 0 && pixel(shrunk, 15, 15)[3] > 200)
}

@Test func cloneCopiesFromTheSourceOffset() {
    // Left half red, right half blue; clone from the left into the right.
    var px = [UInt8](repeating: 0, count: 20 * 10 * 4)
    for y in 0..<10 { for x in 0..<20 { let o = (y * 20 + x) * 4; px[o + 3] = 255; if x < 10 { px[o] = 255 } else { px[o + 2] = 255 } } }
    let img = EditorRaster.image(pixels: px, width: 20, height: 10)
    let stroke = EditorStroke(points: [CGPoint(x: 15, y: 5)], size: 4)
    let out = EditorEffects.cloned(target: img, targetOffset: .zero, source: img, sourceOffset: .zero,
                                   delta: CGPoint(x: 10, y: 0), stroke: stroke)
    #expect(pixel(out, 15, 5)[0] == 255 && pixel(out, 15, 5)[2] == 0)  // painted red
    #expect(pixel(out, 19, 9)[2] == 255)                                  // outside the stamp: still blue
}

@Test func projectPayloadRoundTripsInTheWebShape() throws {
    var d = EditorDocument(image: solid(6, 4, (10, 20, 30, 255)))
    d.addLayer(named: "Top", image: solid(2, 2, (255, 255, 255, 128)), offset: CGPoint(x: 3, y: 1))
    d.layers[1].opacity = 0.5
    let p = EditorProject.payload(d, imageID: "img-1")
    #expect(p["v"]?.intValue == 2 && p["imgWidth"]?.intValue == 6 && p["imageId"]?.stringValue == "img-1")
    #expect(p["layers"]?.arrayValue?.count == 2)
    #expect(p["layers"]?.arrayValue?[1]["dataUrl"]?.stringValue?.hasPrefix("data:image/png;base64,") == true)
    let back = try #require(EditorProject.document(p))
    #expect(back.width == 6 && back.height == 4 && back.layers.map(\.name) == ["Background", "Top"])
    #expect(back.layers[1].offset == CGPoint(x: 3, y: 1) && back.layers[1].opacity == 0.5)
    #expect(back.activeLayerID == d.activeLayerID && back.nextID >= d.nextID)
    let file = EditorProject.payload(d, imageID: nil, file: true)
    #expect(file["type"]?.stringValue == EditorProject.fileType && file["v"]?.intValue == 1)
    #expect(EditorProject.thumbnail(d.flattened()).hasPrefix("data:image/jpeg;base64,"))
}

@Test func cloneAndTransformShortcuts() {
    #expect(EditorShortcuts.command(key: "k", modifiers: []) == .tool(.clone))
    #expect(EditorShortcuts.command(key: "t", modifiers: [.command, .option]) == .transform)
}
