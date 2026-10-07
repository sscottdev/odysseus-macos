import AppKit
import OdysseusKit
import SwiftUI

/// A drawing note's sketch (notes.js `_buildDrawHtml` / `_wireCanvas`): a 600×320
/// white board, optionally over the note's previous image, with brush, eraser,
/// line, circle and text tools, colour, size and undo. Saved as a PNG upload in
/// the note's `image_url` (`_uploadCanvasAsPng`).
@MainActor @Observable
final class NoteSketch {
    enum Tool: String, CaseIterable { case pen, eraser, line, circle, text }

    struct Mark {
        var tool: Tool
        var points: [CGPoint]
        var color: Color
        var width: CGFloat
        var text = ""
    }

    static let size = CGSize(width: 600, height: 320)

    var marks: [Mark] = []
    var tool = Tool.pen
    var color = Color(red: 0x22 / 255, green: 0x22 / 255, blue: 0x22 / 255)
    var width: CGFloat = 3
    var background: NSImage?
    /// Where a text mark is being typed, in board coordinates.
    var typing: CGPoint?
    var draftText = ""

    var isEmpty: Bool { marks.isEmpty && background == nil }

    func begin(at p: CGPoint) {
        if tool == .text { typing = p; draftText = ""; return }
        // Eraser paints the board colour, wider (web: destination-out at 2.5× width).
        marks.append(Mark(tool: tool, points: [p], color: tool == .eraser ? .white : color,
                          width: tool == .eraser ? width * 2.5 : width))
    }

    func extend(to p: CGPoint) {
        guard !marks.isEmpty, tool != .text else { return }
        switch marks[marks.count - 1].tool {
        case .line, .circle: marks[marks.count - 1].points = [marks[marks.count - 1].points[0], p]
        default: marks[marks.count - 1].points.append(p)
        }
    }

    func commitText() {
        defer { typing = nil; draftText = "" }
        guard let at = typing, !draftText.trimmingCharacters(in: .whitespaces).isEmpty else { return }
        marks.append(Mark(tool: .text, points: [at], color: color, width: width, text: draftText))
    }

    func undo() { if !marks.isEmpty { marks.removeLast() } }

    func clearBackground() { background = nil }

    /// Draws the board into a GraphicsContext (screen and export share this).
    func draw(_ ctx: inout GraphicsContext, size: CGSize) {
        ctx.fill(Path(CGRect(origin: .zero, size: size)), with: .color(.white))
        if let background { ctx.draw(Image(nsImage: background).resizable(), in: CGRect(origin: .zero, size: size)) }
        for m in marks {
            let style = StrokeStyle(lineWidth: m.width, lineCap: .round, lineJoin: .round)
            switch m.tool {
            case .pen, .eraser:
                var path = Path()
                path.addLines(m.points)
                if m.points.count == 1, let p = m.points.first {
                    ctx.fill(Path(ellipseIn: CGRect(x: p.x - m.width / 2, y: p.y - m.width / 2, width: m.width, height: m.width)),
                             with: .color(m.color))
                } else {
                    ctx.stroke(path, with: .color(m.color), style: style)
                }
            case .line:
                guard m.points.count == 2 else { continue }
                ctx.stroke(Path { $0.addLines(m.points) }, with: .color(m.color), style: style)
            case .circle:
                guard m.points.count == 2 else { continue }
                let c = m.points[0], r = hypot(m.points[1].x - c.x, m.points[1].y - c.y)
                ctx.stroke(Path(ellipseIn: CGRect(x: c.x - r, y: c.y - r, width: r * 2, height: r * 2)), with: .color(m.color), style: style)
            case .text:
                guard let p = m.points.first else { continue }
                ctx.draw(Text(m.text).font(.system(size: 10 + m.width * 2, weight: .semibold)).foregroundStyle(m.color),
                         at: p, anchor: .leading)
            }
        }
    }

    /// The board as PNG data at 2× (web `canvas.toBlob`).
    func pngData() -> Data? {
        let renderer = ImageRenderer(content: Canvas { ctx, size in self.draw(&ctx, size: size) }
            .frame(width: Self.size.width, height: Self.size.height))
        renderer.scale = 2
        guard let cg = renderer.cgImage else { return nil }
        return NSBitmapImageRep(cgImage: cg).representation(using: .png, properties: [:])
    }

    /// Uploads the PNG (`POST /api/upload`) and returns its `/api/upload/{id}` path.
    func upload(_ client: OdysseusClient) async throws -> String {
        guard let png = pngData() else { throw OdysseusError.decoding("Couldn't render the drawing") }
        let file = FileManager.default.temporaryDirectory.appending(path: "drawing-\(UUID().uuidString).png")
        try png.write(to: file)
        defer { try? FileManager.default.removeItem(at: file) }
        return try await client.uploadNoteImage(file)
    }
}

/// The drawing board and its toolbar.
struct NoteDrawingBoard: View {
    @Environment(ThemeStore.self) private var theme
    let sketch: NoteSketch
    @FocusState private var textFocused: Bool
    @State private var dragging = false

    var body: some View {
        let p = theme.palette
        VStack(alignment: .leading, spacing: 6) {
            Canvas { ctx, size in sketch.draw(&ctx, size: size) }
                .frame(width: NoteSketch.size.width, height: NoteSketch.size.height)
                .clipShape(.rect(cornerRadius: 6))
                .overlay(RoundedRectangle(cornerRadius: 6).stroke(p.border))
                .gesture(DragGesture(minimumDistance: 0)
                    .onChanged { v in
                        if !dragging {
                            dragging = true
                            if sketch.typing != nil { sketch.commitText() }
                            sketch.begin(at: v.startLocation)
                        }
                        sketch.extend(to: v.location)
                    }
                    .onEnded { _ in dragging = false })
                .pointerStyle(sketch.tool == .text ? .horizontalText : .default)
                .overlay(alignment: .topLeading) {
                    if let at = sketch.typing {
                        TextField("Text", text: Binding(get: { sketch.draftText }, set: { sketch.draftText = $0 }))
                            .textFieldStyle(.plain).font(.system(size: 10 + sketch.width * 2, weight: .semibold))
                            .foregroundStyle(sketch.color).frame(width: 220)
                            .background(.white.opacity(0.85))
                            .focused($textFocused)
                            .onSubmit { sketch.commitText() }
                            .onAppear { textFocused = true }
                            .offset(x: at.x, y: at.y - 10)
                    }
                }
                .overlay(alignment: .topTrailing) {
                    if sketch.background != nil {
                        OdyIconButton(symbol: "xmark", label: "Clear photo (regular draw)") { sketch.clearBackground() }
                            .background(p.panel.opacity(0.85), in: .circle).padding(4)
                    }
                }
                .accessibilityLabel("Drawing board")
            HStack(spacing: 6) {
                ColorPicker("", selection: Binding(get: { sketch.color }, set: { sketch.color = $0 }), supportsOpacity: false)
                    .labelsHidden().help("Stroke color")
                Slider(value: Binding(get: { sketch.width }, set: { sketch.width = $0 }), in: 1...24)
                    .frame(width: 110).help("Stroke size")
                ForEach(NoteSketch.Tool.allCases, id: \.self) { t in
                    toolButton(t)
                }
                OdyIconButton(symbol: "arrow.uturn.backward", label: "Undo") { sketch.undo() }
                    .keyboardShortcut("z", modifiers: .command)
                    .disabled(sketch.marks.isEmpty)
            }
        }
    }

    private func toolButton(_ t: NoteSketch.Tool) -> some View {
        let p = theme.palette
        let on = sketch.tool == t
        let symbol = ["pen": "paintbrush.pointed", "eraser": "eraser", "line": "line.diagonal",
                      "circle": "circle", "text": "textformat"][t.rawValue] ?? "pencil"
        return Button { sketch.tool = t } label: {
            Image(systemName: symbol).font(.system(size: 12))
                .frame(width: 26, height: 24)
                .foregroundStyle(on ? p.accent : p.fg.opacity(0.7))
                .background(on ? p.accent.opacity(0.14) : p.tint(4), in: .rect(cornerRadius: 6))
        }
        .buttonStyle(.plain).help(t.rawValue.capitalized).accessibilityLabel(t.rawValue.capitalized)
    }
}

/// Unsaved editor text, kept per note while the editor is open (notes.js "Draft
/// autosave": `odysseus-note-draft-<id>`, debounced, cleared on Save/Cancel), so a
/// crash, quit or navigation away doesn't lose what was typed.
struct NoteDraftSnapshot: Codable, Equatable {
    var type: String
    var title: String
    var content: String
    var items: [NoteItem]
    var color: String
    var tags: String
    var dueDate: String
    var repeatRule: String

    init(_ d: NoteDraft) {
        type = d.type; title = d.title; content = d.content; items = d.items
        color = d.color; tags = d.tags; dueDate = d.dueDate; repeatRule = d.repeatRule
    }

    /// `_isDraftEmpty`: nothing typed.
    var isEmpty: Bool {
        title.trimmingCharacters(in: .whitespaces).isEmpty && content.trimmingCharacters(in: .whitespaces).isEmpty
            && !items.contains { !$0.text.trimmingCharacters(in: .whitespaces).isEmpty }
    }

    func apply(to d: inout NoteDraft) {
        d.type = type; d.title = title; d.content = content; d.items = items.isEmpty ? [NoteItem()] : items
        d.color = color; d.tags = tags; d.dueDate = dueDate; d.repeatRule = repeatRule
    }

    static func key(_ id: String) -> String { "odysseus-note-draft-\(id)" }

    static func load(_ id: String, defaults: UserDefaults = .standard) -> NoteDraftSnapshot? {
        defaults.data(forKey: key(id)).flatMap { try? JSONDecoder().decode(Self.self, from: $0) }.flatMap { $0.isEmpty ? nil : $0 }
    }

    static func save(_ d: NoteDraft, defaults: UserDefaults = .standard) {
        let snap = NoteDraftSnapshot(d)
        if snap.isEmpty { clear(d.id, defaults: defaults); return }
        defaults.set(try? JSONEncoder().encode(snap), forKey: key(d.id))
    }

    static func clear(_ id: String, defaults: UserDefaults = .standard) { defaults.removeObject(forKey: key(id)) }
}
