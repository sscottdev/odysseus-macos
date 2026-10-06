import AppKit
import OdysseusKit
import SwiftUI

/// Masonry columns (web: `.notes-view-grid` with per-card row spans): each child goes
/// into the currently shortest column. `minColumn: .infinity` gives one column (list).
/// Candidate for DesignSystem: Gallery/Library grids want the same thing.
struct MasonryLayout: Layout {
    var minColumn: CGFloat = 200
    var spacing: CGFloat = 8

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        // SwiftUI also probes with nil/.infinity (ideal and max sizes).
        let width = proposal.width.flatMap { $0.isFinite ? $0 : nil } ?? 600
        return CGSize(width: width, height: frames(width, subviews).map(\.maxY).max() ?? 0)
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        for (f, s) in zip(frames(bounds.width, subviews), subviews) {
            s.place(at: CGPoint(x: bounds.minX + f.minX, y: bounds.minY + f.minY), proposal: ProposedViewSize(f.size))
        }
    }

    private func frames(_ width: CGFloat, _ subviews: Subviews) -> [CGRect] {
        let fit = (width + spacing) / (minColumn + spacing)
        let n = fit.isFinite ? max(1, Int(fit)) : 1
        let w = (width - CGFloat(n - 1) * spacing) / CGFloat(n)
        var heights = Array(repeating: CGFloat(0), count: n)
        return subviews.map { s in
            let col = heights.indices.min { heights[$0] < heights[$1] }!
            let h = s.sizeThatFits(ProposedViewSize(width: w, height: nil)).height
            defer { heights[col] += h + spacing }
            return CGRect(x: CGFloat(col) * (w + spacing), y: heights[col], width: w, height: h)
        }
    }
}

/// Note colours (notes.js COLORS). Preset names map to system hues, mixed into the
/// theme's panel the way style.css's `.note-color-*` does with color-mix.
enum NoteColor {
    static let presets = ["", "red", "orange", "yellow", "green", "blue", "purple"]

    static func hue(_ name: String) -> Color? {
        ["red": .red, "orange": .orange, "yellow": .yellow, "green": .green, "blue": .blue, "purple": .purple][name]
    }
    static func isImage(_ c: String?) -> Bool { c?.hasPrefix("bg:") ?? false }
    static func imagePath(_ c: String?) -> String? { isImage(c) ? String(c!.dropFirst(3)) : nil }
}

/// Image from the notes store: `/api/upload/<id>` paths load through the client (the
/// web also saves absolute `http://host/api/upload/<id>` URLs; those are rebased).
struct NoteImage: View {
    let client: OdysseusClient
    let path: String
    var fill = false
    @State private var image: NSImage?

    var body: some View {
        Group {
            if let image {
                Image(nsImage: image).resizable().aspectRatio(contentMode: fill ? .fill : .fit)
            } else {
                Color.clear
            }
        }
        .task(id: path) { image = await Self.load(client, path) }
    }

    static func load(_ client: OdysseusClient, _ path: String) async -> NSImage? {
        if let r = path.range(of: "/api/upload/") {
            let data = try? await client.data(String(path[r.lowerBound...].dropFirst()))
            return data.flatMap(NSImage.init(data:))
        }
        if path.hasPrefix("data:image/"), let comma = path.firstIndex(of: ","),
           let data = Data(base64Encoded: String(path[path.index(after: comma)...])) {
            return NSImage(data: data)
        }
        guard path.hasPrefix("http"), let url = URL(string: path),
              let (data, _) = try? await URLSession.shared.data(from: url) else { return nil }
        return NSImage(data: data)
    }
}

/// Plain text with http(s)/www links made clickable (notes.js `_linkify`).
func linkified(_ s: String) -> AttributedString {
    var out = AttributedString(s)
    guard let detector = try? NSDataDetector(types: NSTextCheckingResult.CheckingType.link.rawValue) else { return out }
    for m in detector.matches(in: s, range: NSRange(s.startIndex..., in: s)) {
        guard let url = m.url, let r = Range(m.range, in: s), let ar = Range(r, in: out) else { continue }
        out[ar].link = url
        out[ar].underlineStyle = .single
    }
    return out
}

/// Opens an image picker, uploads the choice, and returns its server path.
@MainActor
func pickAndUploadImage(_ client: OdysseusClient) async throws -> String? {
    let panel = NSOpenPanel()
    panel.allowedContentTypes = [.image]
    panel.allowsMultipleSelection = false
    guard panel.runModal() == .OK, let url = panel.url else { return nil }
    return try await client.uploadNoteImage(url)
}

/// Round tick target (web: `.note-check-dot`).
struct CheckDot: View {
    @Environment(ThemeStore.self) private var theme
    let done: Bool
    var size: CGFloat = 15

    var body: some View {
        let p = theme.palette
        Circle()
            .fill(done ? p.accent : p.panel)
            .overlay(Circle().stroke(done ? p.accent : p.fg.opacity(0.35), lineWidth: 1.6))
            .overlay {
                if done { Image(systemName: "checkmark").font(.system(size: size * 0.5, weight: .bold)).foregroundStyle(p.panel) }
            }
            .frame(width: size, height: size)
            .animation(Motion.spring, value: done)
    }
}

/// Small rounded chip (web: `.notes-label-chip`).
struct NoteChip: View {
    @Environment(ThemeStore.self) private var theme
    let title: String
    var symbol: String?
    var count: Int?
    var active = false
    let action: () -> Void

    var body: some View {
        let p = theme.palette
        Button(action: action) {
            HStack(spacing: 4) {
                if let symbol { Image(systemName: symbol).font(.system(size: 9, weight: .semibold)) }
                Text(title)
                if let count { Text("\(count)").foregroundStyle(active ? p.accent.opacity(0.8) : p.muted) }
            }
            .font(.ody(10, active ? .semibold : .regular))
            .foregroundStyle(active ? p.accent : p.fg.opacity(0.65))
            .padding(.horizontal, 10).padding(.vertical, 4)
            .background(active ? p.accent.opacity(0.18) : .clear, in: .capsule)
            .overlay(Capsule().stroke(active ? p.accent.opacity(0.6) : p.border))
            .contentShape(.capsule)
        }
        .buttonStyle(.plain)
    }
}

/// Colour picker row shared by cards and the editor. "custom" uploads a background image.
struct NoteColorDots: View {
    @Environment(ThemeStore.self) private var theme
    let client: OdysseusClient
    let current: String
    var size: CGFloat = 12
    let pick: (String) -> Void

    var body: some View {
        let p = theme.palette
        HStack(spacing: 5) {
            ForEach(NoteColor.presets, id: \.self) { name in
                let active = name == current
                Button { pick(name) } label: {
                    Circle()
                        .fill(NoteColor.hue(name).map { Color.mix($0, .white, 0.55) } ?? p.border)
                        .frame(width: size, height: size)
                        .overlay(Circle().stroke(active ? p.fg : .clear, lineWidth: 1.5).padding(-2))
                }
                .buttonStyle(.plain)
                .help(name.isEmpty ? "Default" : name.capitalized)
                .accessibilityLabel(name.isEmpty ? "Default colour" : "\(name) colour")
            }
            Button {
                Task { if let path = try? await pickAndUploadImage(client) { pick("bg:" + path) } }
            } label: {
                Circle()
                    .fill(AngularGradient(colors: [.red, .orange, .yellow, .green, .blue, .purple, .red], center: .center))
                    .frame(width: size, height: size)
                    .overlay(Circle().stroke(NoteColor.isImage(current) ? p.fg : .clear, lineWidth: 1.5).padding(-2))
            }
            .buttonStyle(.plain)
            .help("Background image")
            .accessibilityLabel("Custom background image")
        }
    }
}

extension View {
    /// Card/editor surface tinted by the note's colour (style.css `.note-card` + `.note-color-*`).
    func noteSurface(_ color: String?, client: OdysseusClient, palette p: Palette, radius: CGFloat = 8) -> some View {
        let hue = NoteColor.hue(color ?? "")
        return self
            .background {
                ZStack {
                    if let path = NoteColor.imagePath(color) {
                        NoteImage(client: client, path: path, fill: true)
                        p.panel.opacity(0.6)
                    } else if let hue {
                        Color.mix(hue, p.panel, 0.18)
                    } else {
                        p.panel
                        p.tint(3)
                    }
                }
                .clipShape(.rect(cornerRadius: radius))
            }
            .overlay(alignment: .top) {
                (hue?.opacity(0.6) ?? p.tint(14)).frame(height: 2)
                    .clipShape(UnevenRoundedRectangle(topLeadingRadius: radius, topTrailingRadius: radius))
            }
            .overlay(RoundedRectangle(cornerRadius: radius)
                .stroke(hue.map { Color.mix($0, p.border, 0.3) } ?? p.border))
    }
}

/// Two/three-way pill switch in theme colours (web: `.note-form-type-seg`); the stock
/// segmented Picker paints the system accent instead of the theme's.
struct NoteTypeToggle: View {
    @Environment(ThemeStore.self) private var theme
    @Binding var type: String
    var options: [(tag: String, title: String?, symbol: String)]

    var body: some View {
        let p = theme.palette
        HStack(spacing: 2) {
            ForEach(options, id: \.tag) { o in
                let on = type == o.tag
                Button { withAnimation(Motion.fast) { type = o.tag } } label: {
                    HStack(spacing: 4) {
                        Image(systemName: o.symbol).font(.system(size: 11))
                        if let t = o.title { Text(t).font(.ody(11, on ? .semibold : .regular)) }
                    }
                    .padding(.horizontal, 8).padding(.vertical, 4)
                    .foregroundStyle(on ? p.accent : p.fg.opacity(0.6))
                    .background(on ? p.accent.opacity(0.16) : .clear, in: .rect(cornerRadius: 5))
                    .contentShape(.rect)
                }
                .buttonStyle(.plain)
                .accessibilityLabel(o.title ?? o.tag)
                .accessibilityAddTraits(on ? .isSelected : [])
            }
        }
        .padding(2)
        .background(p.tint(6), in: .rect(cornerRadius: 7))
    }
}
