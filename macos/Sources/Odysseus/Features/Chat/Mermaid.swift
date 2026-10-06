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

struct FlowchartView: View {
    @Environment(ThemeStore.self) private var theme
    let chart: Flowchart

    var body: some View {
        let p = theme.palette
        let stack = chart.horizontal ? AnyLayout(HStackLayout(spacing: 40)) : AnyLayout(VStackLayout(spacing: 36))
        let row = chart.horizontal ? AnyLayout(VStackLayout(spacing: 16)) : AnyLayout(HStackLayout(spacing: 20))
        stack {
            ForEach(chart.layers, id: \.self) { layer in
                row {
                    ForEach(layer, id: \.self) { id in
                        if let node = chart.nodes.first(where: { $0.id == id }) { box(node) }
                    }
                }
            }
        }
        .padding(12)
        .backgroundPreferenceValue(NodeBounds.self) { anchors in
            GeometryReader { geo in
                ForEach(Array(chart.edges.enumerated()), id: \.offset) { _, e in
                    if let a = anchors[e.from].map({ geo[$0] }), let b = anchors[e.to].map({ geo[$0] }) {
                        edge(e, from: a, to: b)
                    }
                }
            }
        }
        .foregroundStyle(p.fg)
    }

    private func box(_ n: Flowchart.Node) -> some View {
        let p = theme.palette
        let label = Text(n.label).font(.ody(11)).multilineTextAlignment(.center)
            .padding(.horizontal, n.shape == .diamond ? 22 : 10).padding(.vertical, n.shape == .diamond ? 14 : 6)
            .frame(minWidth: 40)
        return Group {
            switch n.shape {
            case .rect: label.background(p.panel, in: .rect(cornerRadius: 3)).overlay(RoundedRectangle(cornerRadius: 3).stroke(p.accent))
            case .round: label.background(p.panel, in: .rect(cornerRadius: 12)).overlay(RoundedRectangle(cornerRadius: 12).stroke(p.accent))
            case .circle: label.background(p.panel, in: Capsule()).overlay(Capsule().stroke(p.accent))
            case .diamond: label.background(Diamond().fill(p.panel)).overlay(Diamond().stroke(p.accent))
            }
        }
        .anchorPreference(key: NodeBounds.self, value: .bounds) { [n.id: $0] }
    }

    private func edge(_ e: Flowchart.Edge, from a: CGRect, to b: CGRect) -> some View {
        let p = theme.palette
        let start = chart.horizontal ? CGPoint(x: a.maxX, y: a.midY) : CGPoint(x: a.midX, y: a.maxY)
        let end = chart.horizontal ? CGPoint(x: b.minX, y: b.midY) : CGPoint(x: b.midX, y: b.minY)
        let angle = atan2(end.y - start.y, end.x - start.x)
        return ZStack {
            Path { path in
                path.move(to: start)
                path.addLine(to: end)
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
                    .position(x: (start.x + end.x) / 2, y: (start.y + end.y) / 2)
            }
        }
    }
}

private struct NodeBounds: PreferenceKey {
    static let defaultValue: [String: Anchor<CGRect>] = [:]
    static func reduce(value: inout [String: Anchor<CGRect>], nextValue: () -> [String: Anchor<CGRect>]) {
        value.merge(nextValue()) { $1 }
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
