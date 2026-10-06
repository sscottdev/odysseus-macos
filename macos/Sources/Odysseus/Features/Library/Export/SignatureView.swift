import AppKit
import OdysseusKit
import SwiftUI

/// Signature pad (static/js/signature.js `capture`): draw with the mouse or
/// trackpad, strokes are smoothed through segment midpoints, then Clear or Save.
/// Ink is black on white like the web pad, since it is stamped onto documents.
struct SignatureView: View {
    @Environment(ThemeStore.self) private var theme
    let onSave: (NSImage) -> Void
    @State private var strokes: [[CGPoint]] = []
    @State private var current: [CGPoint] = []

    static let padSize = CGSize(width: 480, height: 180)

    var body: some View {
        let p = theme.palette
        VStack(alignment: .leading, spacing: 10) {
            Self.ink(strokes + [current])
                .frame(width: Self.padSize.width, height: Self.padSize.height)
                .background(Color.white, in: .rect(cornerRadius: 6))
                .overlay(alignment: .bottomLeading) {
                    Rectangle().fill(Color.black.opacity(0.15)).frame(height: 1).padding(.horizontal, 24).padding(.bottom, 40)
                }
                .overlay(RoundedRectangle(cornerRadius: 6).stroke(p.border))
                .gesture(DragGesture(minimumDistance: 0, coordinateSpace: .local)
                    .onChanged { v in
                        // Jitter floor: skip points closer than 1.5pt to the last one.
                        if let last = current.last, hypot(last.x - v.location.x, last.y - v.location.y) < 1.5 { return }
                        current.append(v.location)
                    }
                    .onEnded { _ in
                        if !current.isEmpty { strokes.append(current) }
                        current = []
                    })
                .accessibilityLabel("Signature pad")
            HStack {
                Text(strokes.isEmpty ? "Sign above" : "\(strokes.count) stroke\(strokes.count == 1 ? "" : "s")")
                    .font(.ody(10)).foregroundStyle(p.muted)
                Spacer()
                OdyButton("Clear") { strokes = [] }
                OdyButton("Save", prominent: true) {
                    let r = ImageRenderer(content: Self.ink(strokes).frame(width: Self.padSize.width, height: Self.padSize.height))
                    r.scale = 2
                    if let img = r.nsImage { onSave(img) }
                }
                .disabled(strokes.isEmpty)
            }
        }
    }

    /// Strokes as quadratic curves anchored at segment midpoints (Catmull-Rom-like, no deps).
    static func ink(_ strokes: [[CGPoint]]) -> some View {
        Canvas { ctx, _ in
            for s in strokes where !s.isEmpty {
                var path = Path()
                path.move(to: s[0])
                if s.count == 1 {
                    path.addEllipse(in: CGRect(x: s[0].x - 1.2, y: s[0].y - 1.2, width: 2.4, height: 2.4))
                } else {
                    for i in 1..<s.count {
                        let mid = CGPoint(x: (s[i - 1].x + s[i].x) / 2, y: (s[i - 1].y + s[i].y) / 2)
                        path.addQuadCurve(to: mid, control: s[i - 1])
                    }
                    path.addLine(to: s[s.count - 1])
                }
                ctx.stroke(path, with: .color(.black), style: StrokeStyle(lineWidth: 2.2, lineCap: .round, lineJoin: .round))
            }
        }
    }

    static func png(_ image: NSImage) -> Data? {
        guard let tiff = image.tiffRepresentation, let rep = NSBitmapImageRep(data: tiff) else { return nil }
        return rep.representation(using: .png, properties: [:])
    }
}

/// Saved signatures (signature.js `pick`): the ones PDF signing stamps, plus a new one.
struct LibSignatureManager: View {
    @Environment(ThemeStore.self) private var theme
    @Environment(\.dismiss) private var dismiss
    let client: OdysseusClient
    @State private var signatures: [SavedSignature] = []
    @State private var drawing = false
    @State private var error: String?

    var body: some View {
        let p = theme.palette
        VStack(alignment: .leading, spacing: 12) {
            HStack {
                Text("Signatures").font(.odySans(15, .semibold)).foregroundStyle(p.accent)
                Spacer()
                OdyIconButton(symbol: "xmark", label: "Close") { dismiss() }
            }
            if drawing {
                SignatureView { image in
                    Task {
                        guard let png = SignatureView.png(image) else { return }
                        do {
                            _ = try await client.saveSignature(png: png, width: Int(image.size.width), height: Int(image.size.height))
                            drawing = false
                            await load()
                        } catch { self.error = AppModel.describe(error) }
                    }
                }
            } else {
                if signatures.isEmpty {
                    Text("No saved signatures yet.").font(.ody(11)).foregroundStyle(p.muted)
                }
                ScrollView {
                    LazyVGrid(columns: [GridItem(.adaptive(minimum: 150), spacing: 10)], spacing: 10) {
                        ForEach(signatures) { s in
                            VStack(spacing: 4) {
                                if let data = s.pngData, let img = NSImage(data: data) {
                                    Image(nsImage: img).resizable().scaledToFit().frame(height: 56)
                                        .padding(6).frame(maxWidth: .infinity)
                                        .background(Color.white, in: .rect(cornerRadius: 6))
                                }
                                HStack {
                                    Text(s.name ?? "Signature").font(.ody(10)).foregroundStyle(p.muted).lineLimit(1)
                                    Spacer()
                                    OdyIconButton(symbol: "trash", label: "Delete signature") {
                                        Task { try? await client.deleteSignature(id: s.id); await load() }
                                    }
                                }
                            }
                            .padding(6)
                            .overlay(RoundedRectangle(cornerRadius: 8).stroke(p.border))
                        }
                    }
                }
                .frame(maxHeight: 260)
                OdyButton("New signature", prominent: true) { drawing = true }
            }
            if let error { Text(error).font(.ody(10)).foregroundStyle(p.accent) }
        }
        .padding(18)
        .frame(width: 520)
        .background(p.panel)
        .task { await load() }
    }

    private func load() async {
        signatures = (try? await client.signatures()) ?? signatures
    }
}

/// Choose a saved signature, or draw a new one and use it (signature.js `pick`).
struct LibSignaturePicker: View {
    @Environment(ThemeStore.self) private var theme
    @Environment(\.dismiss) private var dismiss
    let client: OdysseusClient
    let onPick: (SavedSignature) -> Void
    @State private var signatures: [SavedSignature] = []
    @State private var drawing = false
    @State private var error: String?

    var body: some View {
        let p = theme.palette
        VStack(alignment: .leading, spacing: 12) {
            HStack {
                Text(drawing ? "New signature" : "Choose a signature").font(.odySans(15, .semibold)).foregroundStyle(p.accent)
                Spacer()
                OdyIconButton(symbol: "xmark", label: "Close") { dismiss() }
            }
            if drawing || signatures.isEmpty {
                SignatureView { image in
                    Task {
                        guard let png = SignatureView.png(image) else { return }
                        do {
                            let s = try await client.saveSignature(png: png, width: Int(image.size.width), height: Int(image.size.height))
                            choose(s)
                        } catch { self.error = AppModel.describe(error) }
                    }
                }
            } else {
                ScrollView {
                    LazyVGrid(columns: [GridItem(.adaptive(minimum: 150), spacing: 10)], spacing: 10) {
                        ForEach(signatures) { s in
                            Button { choose(s) } label: {
                                VStack(spacing: 4) {
                                    if let data = s.pngData, let img = NSImage(data: data) {
                                        Image(nsImage: img).resizable().scaledToFit().frame(height: 56)
                                            .padding(6).frame(maxWidth: .infinity)
                                            .background(Color.white, in: .rect(cornerRadius: 6))
                                    }
                                    Text(s.name ?? "Signature").font(.ody(10)).foregroundStyle(p.muted).lineLimit(1)
                                }
                                .padding(6)
                                .overlay(RoundedRectangle(cornerRadius: 8).stroke(p.border))
                                .contentShape(.rect)
                            }
                            .buttonStyle(.plain).accessibilityLabel("Use \(s.name ?? "signature")")
                        }
                    }
                }
                .frame(maxHeight: 260)
                OdyButton("Draw a new signature") { drawing = true }
            }
            if let error { Text(error).font(.ody(10)).foregroundStyle(p.accent) }
        }
        .padding(18)
        .frame(width: 520)
        .background(p.panel)
        .task { signatures = (try? await client.signatures()) ?? [] }
    }

    private func choose(_ s: SavedSignature) {
        onPick(s)
        dismiss()
    }
}
