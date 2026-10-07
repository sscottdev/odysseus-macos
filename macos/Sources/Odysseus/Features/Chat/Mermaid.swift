import SwiftUI

/// Native drawing of Mermaid flowcharts (`graph` / `flowchart`), the common case of
/// the web's mermaid.js fences (markdown.js:629-635, 949-964).
/// ponytail: flowcharts only, layered by longest path with straight edges; sequence,
/// class, gantt and the rest fall back to the source. Add types as they show up in replies.
struct Flowchart: Equatable {
    struct Node: Equatable { var id: String; var label: String; var shape: Shape }
    struct Edge: Equatable { var from: String; var to: String; var label: String?; var dashed: Bool; var arrow: Bool }
    enum Shape: Equatable { case rect, round, diamond, circle }

    var horizontal: Bool
    var nodes: [Node] = []
    var edges: [Edge] = []

    /// Nil unless the source is a flowchart with at least one node.
    init?(_ source: String) {
        var lines = source.split(whereSeparator: { $0 == "\n" || $0 == ";" })
            .map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty && !$0.hasPrefix("%%") }
        guard let head = lines.first?.split(separator: " "), let kind = head.first,
              kind == "graph" || kind == "flowchart" else { return nil }
        horizontal = head.count > 1 && ["LR", "RL"].contains(head[1].uppercased())
        lines.removeFirst()
        let skip = ["classDef", "class ", "style ", "linkStyle", "subgraph", "end", "click ", "direction "]
        for line in lines where !skip.contains(where: { line.hasPrefix($0) }) { parse(line) }
        if nodes.isEmpty { return nil }
    }

    nonisolated(unsafe) private static let nodeRE = /^([A-Za-z0-9_]+)\s*(\(\(.*?\)\)|\[\[.*?\]\]|\[\(.*?\)\]|\(\[.*?\]\)|\[.*?\]|\(.*?\)|\{.*?\}|>.*?\])?/
    nonisolated(unsafe) private static let edgeRE = /^\s*(<?(?:-->|---|-\.->|-\.-|==>|===|--o|--x|-->|--[^->|]+-->|==[^=>|]+==>))\s*(?:\|([^|]*)\|)?\s*/

    private mutating func parse(_ line: String) {
        var rest = Substring(line)
        var previous: String?
        var pending: Edge?
        while !rest.isEmpty {
            guard let n = rest.firstMatch(of: Self.nodeRE) else { return }
            let id = String(n.1)
            add(id, n.2.map(String.init))
            if var e = pending, let from = previous { e.from = from; e.to = id; edges.append(e) }
            previous = id
            rest = rest[n.range.upperBound...]
            guard let m = rest.firstMatch(of: Self.edgeRE) else { return }
            let op = String(m.1)
            var label = m.2.map(String.init)
            // `A -- text --> B` carries its label inside the arrow.
            if label == nil, op.hasPrefix("--") || op.hasPrefix("=="), op.count > 4 {
                label = String(op.dropFirst(2).dropLast(3)).trimmingCharacters(in: .whitespaces)
            }
            pending = Edge(from: "", to: "", label: label, dashed: op.contains("."),
                           arrow: op.hasSuffix(">") || op.hasSuffix("o") || op.hasSuffix("x"))
            rest = rest[m.range.upperBound...]
        }
    }

    private mutating func add(_ id: String, _ shapeText: String?) {
        var shape = Shape.rect, label = id
        if let t = shapeText {
            let strip = { (n: Int) in String(t.dropFirst(n).dropLast(n)).trimmingCharacters(in: CharacterSet(charactersIn: "\"' ")) }
            switch t.first {
            case "(" where t.hasPrefix("(("): shape = .circle; label = strip(2)
            case "(": shape = .round; label = strip(t.hasPrefix("([") ? 2 : 1)
            case "{": shape = .diamond; label = strip(1)
            case ">": shape = .rect; label = String(t.dropFirst().dropLast())
            default: label = strip(t.hasPrefix("[[") || t.hasPrefix("[(") ? 2 : 1)
            }
        }
        label = label.replacingOccurrences(of: #"<br\s*/?>"#, with: "\n", options: .regularExpression)
        if let i = nodes.firstIndex(where: { $0.id == id }) {
            if shapeText != nil { nodes[i] = Node(id: id, label: label, shape: shape) }
        } else {
            nodes.append(Node(id: id, label: label, shape: shape))
        }
    }

    /// Node ids per layer: each node sits one past its deepest parent. Edges that close a
    /// cycle (found by a depth-first walk in source order) don't count.
    var layers: [[String]] {
        var state: [String: Bool] = [:]  // false while on the walk, true once done
        var back = Set<Int>()
        func walk(_ id: String) {
            state[id] = false
            for (k, e) in edges.enumerated() where e.from == id {
                if state[e.to] == false { back.insert(k) } else if state[e.to] == nil { walk(e.to) }
            }
            state[id] = true
        }
        for n in nodes where state[n.id] == nil { walk(n.id) }
        var depth = Dictionary(uniqueKeysWithValues: nodes.map { ($0.id, 0) })
        for _ in 0..<nodes.count {
            var changed = false
            for (k, e) in edges.enumerated() where !back.contains(k) {
                let d = (depth[e.from] ?? 0) + 1
                if d > (depth[e.to] ?? 0) { depth[e.to] = d; changed = true }
            }
            if !changed { break }
        }
        let maxDepth = depth.values.max() ?? 0
        return (0...maxDepth).map { d in nodes.filter { depth[$0.id] == d }.map(\.id) }
    }
}

extension Flowchart {
    /// Node frames from the layers. Sizes come from the label (monospaced 11pt), so the
    /// drawing needs no measuring pass. ponytail: estimated widths; measure if fonts change.
    func frames() -> (frames: [String: CGRect], size: CGSize) {
        let charW: CGFloat = 6.8, lineH: CGFloat = 15, gapMain: CGFloat = 46, gapCross: CGFloat = 22
        var sizes: [String: CGSize] = [:]
        for n in nodes {
            let lines = n.label.components(separatedBy: "\n")
            let w = max(44, CGFloat(lines.map(\.count).max() ?? 1) * charW + (n.shape == .diamond ? 44 : 22))
            let h = CGFloat(lines.count) * lineH + (n.shape == .diamond ? 28 : 12)
            sizes[n.id] = CGSize(width: w, height: h)
        }
        // Each layer is a row (top-down) or a column (left-right), centred on the widest.
        let extents = layers.map { layer -> (main: CGFloat, cross: CGFloat) in
            let s = layer.compactMap { sizes[$0] }
            return horizontal
                ? (s.map(\.width).max() ?? 0, s.map(\.height).reduce(0, +) + gapCross * CGFloat(max(0, s.count - 1)))
                : (s.map(\.height).max() ?? 0, s.map(\.width).reduce(0, +) + gapCross * CGFloat(max(0, s.count - 1)))
        }
        let crossMax = extents.map(\.cross).max() ?? 0
        var frames: [String: CGRect] = [:]
        var main: CGFloat = 0
        for (layer, ext) in zip(layers, extents) {
            var cross = (crossMax - ext.cross) / 2
            for id in layer {
                guard let sz = sizes[id] else { continue }
                frames[id] = horizontal
                    ? CGRect(x: main + (ext.main - sz.width) / 2, y: cross, width: sz.width, height: sz.height)
                    : CGRect(x: cross, y: main + (ext.main - sz.height) / 2, width: sz.width, height: sz.height)
                cross += (horizontal ? sz.height : sz.width) + gapCross
            }
            main += ext.main + gapMain
        }
        main -= gapMain
        // Room on the side for loops that bend back.
        return (frames, horizontal ? CGSize(width: main, height: crossMax + 60) : CGSize(width: crossMax + 70, height: main))
    }
}

struct FlowchartView: View {
    @Environment(ThemeStore.self) private var theme
    let chart: Flowchart

    var body: some View {
        let p = theme.palette
        let (frames, size) = chart.frames()
        ZStack(alignment: .topLeading) {
            ForEach(Array(chart.edges.enumerated()), id: \.offset) { _, e in
                if let a = frames[e.from], let b = frames[e.to] { edge(e, from: a, to: b) }
            }
            ForEach(chart.nodes, id: \.id) { n in
                if let f = frames[n.id] { box(n).frame(width: f.width, height: f.height).position(x: f.midX, y: f.midY) }
            }
        }
        .frame(width: size.width, height: size.height, alignment: .topLeading)
        .padding(12)
        .foregroundStyle(p.fg)
    }

    @ViewBuilder private func box(_ n: Flowchart.Node) -> some View {
        let p = theme.palette
        let label = Text(n.label).font(.ody(11)).multilineTextAlignment(.center).lineLimit(nil)
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        switch n.shape {
        case .rect: label.background(p.panel, in: .rect(cornerRadius: 3)).overlay(RoundedRectangle(cornerRadius: 3).stroke(p.accent))
        case .round: label.background(p.panel, in: .rect(cornerRadius: 12)).overlay(RoundedRectangle(cornerRadius: 12).stroke(p.accent))
        case .circle: label.background(p.panel, in: Capsule()).overlay(Capsule().stroke(p.accent))
        case .diamond: label.background(Diamond().fill(p.panel)).overlay(Diamond().stroke(p.accent))
        }
    }

    private func edge(_ e: Flowchart.Edge, from a: CGRect, to b: CGRect) -> some View {
        let p = theme.palette
        // A link back up the layers (a loop) bends out to the side instead of crossing the forward edges.
        let back = chart.horizontal ? b.minX < a.maxX : b.minY < a.maxY
        var start = chart.horizontal ? CGPoint(x: a.maxX, y: a.midY) : CGPoint(x: a.midX, y: a.maxY)
        var end = chart.horizontal ? CGPoint(x: b.minX, y: b.midY) : CGPoint(x: b.midX, y: b.minY)
        var control = CGPoint(x: (start.x + end.x) / 2, y: (start.y + end.y) / 2)
        if back {
            if chart.horizontal {
                start = CGPoint(x: a.midX, y: a.maxY); end = CGPoint(x: b.midX, y: b.maxY)
                control = CGPoint(x: (start.x + end.x) / 2, y: max(a.maxY, b.maxY) + 50)
            } else {
                start = CGPoint(x: a.maxX, y: a.midY); end = CGPoint(x: b.maxX, y: b.midY)
                control = CGPoint(x: max(a.maxX, b.maxX) + 60, y: (start.y + end.y) / 2)
            }
        }
        let angle = atan2(end.y - control.y, end.x - control.x)
        let mid = CGPoint(x: (start.x + 2 * control.x + end.x) / 4, y: (start.y + 2 * control.y + end.y) / 4)
        return ZStack {
            Path { path in
                path.move(to: start)
                path.addQuadCurve(to: end, control: control)
                if e.arrow {
                    for side in [-0.45, 0.45] {
                        path.move(to: end)
                        path.addLine(to: CGPoint(x: end.x - 8 * cos(angle + side), y: end.y - 8 * sin(angle + side)))
                    }
                }
            }
            .stroke(p.fg.opacity(0.6), style: StrokeStyle(lineWidth: 1.2, dash: e.dashed ? [4, 3] : []))
            if let label = e.label, !label.isEmpty {
                Text(label).font(.ody(10)).padding(.horizontal, 4)
                    .background(p.codeBg)
                    .position(mid)
            }
        }
    }
}

private struct Diamond: Shape {
    func path(in r: CGRect) -> Path {
        Path { p in
            p.move(to: CGPoint(x: r.midX, y: r.minY))
            p.addLine(to: CGPoint(x: r.maxX, y: r.midY))
            p.addLine(to: CGPoint(x: r.midX, y: r.maxY))
            p.addLine(to: CGPoint(x: r.minX, y: r.midY))
            p.closeSubpath()
        }
    }
}
