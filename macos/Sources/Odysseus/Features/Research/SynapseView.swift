import OdysseusKit
import SwiftUI

/// The live research graph (web: static/js/researchSynapse.js): the query at the
/// centre, one branch per round, a leaf per source read. Positions live in the
/// web's 520×220 viewBox and are scaled to fit.
struct SynapseGraph {
    struct Node { var x, y: Double; var parentX, parentY: Double; var born: Date }
    struct Sub { var node: Node; var angle: Double; var label: String; var leaves = 0 }

    static let size = CGSize(width: 520, height: 220)
    static let center = (x: 260.0, y: 110.0)

    private(set) var subs: [Sub] = []
    private(set) var leaves: [Node] = []
    private(set) var round = 0
    private(set) var sources = 0
    var completed = false

    mutating func apply(_ p: ResearchProgress) {
        if let r = p.round { setRound(r) }
        if let s = p.totalSources { setSources(s) }
    }

    /// One sub-question node per new round, capped at 10 (researchSynapse.js setRound).
    mutating func setRound(_ r: Int, now: Date = .now) {
        guard r > round else { return }
        for i in round..<r where subs.count < 10 { addSub("R\(i + 1)", now: now) }
        round = r
    }

    /// New sources pop in as leaves, at most 6 per update, 110ms apart.
    mutating func setSources(_ total: Int, now: Date = .now) {
        guard total > sources else { return }
        for i in 0..<min(total - sources, 6) { addLeaf(born: now.addingTimeInterval(Double(i) * 0.11)) }
        sources = total
    }

    private mutating func addSub(_ label: String, now: Date) {
        let c = Self.center
        let angle = Double(subs.count) / Double(max(6, subs.count + 1)) * 2 * .pi - .pi / 2
        let node = Node(x: c.x + cos(angle) * 78, y: c.y + sin(angle) * 78, parentX: c.x, parentY: c.y, born: now)
        subs.append(Sub(node: node, angle: angle, label: label))
    }

    /// Leaves fan out from the latest round's node in rings of 6 across ~140°.
    private mutating func addLeaf(born: Date) {
        if subs.isEmpty { addSub("", now: born) }
        let i = subs.count - 1
        let sub = subs[i].node
        let idx = subs[i].leaves
        subs[i].leaves += 1
        let base = atan2(sub.y - Self.center.y, sub.x - Self.center.x)
        let angle = base + (Double(idx % 6) - 2.5) * (2.4 / 6) + .random(in: -0.05...0.05)
        let r = 26 + Double(idx / 6) * 14 + .random(in: -1.5...1.5)
        leaves.append(Node(x: sub.x + cos(angle) * r, y: sub.y + sin(angle) * r,
                           parentX: sub.x, parentY: sub.y, born: born))
    }
}

struct SynapseView: View {
    @Environment(ThemeStore.self) private var theme
    let graph: SynapseGraph
    let query: String
    let status: String
    let startedAt: Date?

    var body: some View {
        let p = theme.palette
        VStack(spacing: 0) {
            TimelineView(.animation(paused: graph.completed)) { ctx in
                Canvas { gc, size in draw(&gc, size: size, now: ctx.date, p: p) }
            }
            .frame(height: 130)
            .accessibilityLabel("Research graph: \(graph.round) rounds, \(graph.sources) sources")
            Rectangle().fill(p.border.opacity(0.6)).frame(height: 1)
            TimelineView(.periodic(from: .now, by: 1)) { ctx in
                HStack(spacing: 6) {
                    Text(graph.completed ? "complete" : status).foregroundStyle(p.accent).fontWeight(.semibold)
                    Text("·").opacity(0.4)
                    Text("round \(Text("\(graph.round)").fontWeight(.semibold))")
                    Text("·").opacity(0.4)
                    Text("\(Text("\(graph.sources)").fontWeight(.semibold)) sources")
                    Text("·").opacity(0.4)
                    Text(startedAt.map { ResearchStore.elapsed(ctx.date.timeIntervalSince($0)) } ?? "0:00")
                    Spacer(minLength: 0)
                }
                .font(.ody(10)).lineLimit(1)
                .foregroundStyle(p.fg.opacity(0.85))
                .padding(.horizontal, 8).padding(.vertical, 5)
            }
        }
        .background {
            ZStack {
                Color.mix(p.panel, p.bg, 0.5)
                RadialGradient(colors: [p.accent.opacity(0.1), .clear], center: .center, startRadius: 0, endRadius: 220)
            }
        }
        .clipShape(.rect(cornerRadius: 10))
        .overlay(RoundedRectangle(cornerRadius: 10).stroke(p.border))
    }

    private func draw(_ gc: inout GraphicsContext, size: CGSize, now: Date, p: Palette) {
        let s = min(size.width / SynapseGraph.size.width, size.height / SynapseGraph.size.height)
        let ox = (size.width - SynapseGraph.size.width * s) / 2, oy = (size.height - SynapseGraph.size.height * s) / 2
        func pt(_ x: Double, _ y: Double) -> CGPoint { CGPoint(x: ox + x * s, y: oy + y * s) }
        func circle(_ c: CGPoint, _ r: Double) -> Path { Path(ellipseIn: CGRect(x: c.x - r, y: c.y - r, width: 2 * r, height: 2 * r)) }
        // rs-pop: 0 → 1.25 → 1 over 0.6s
        func pop(_ age: Double) -> Double { age >= 0.6 ? 1 : age < 0.36 ? age / 0.36 * 1.25 : 1.25 - (age - 0.36) / 0.24 * 0.25 }

        let all = graph.subs.map(\.node) + graph.leaves
        // Edges: the new ones "fire" in the accent colour, then settle to the border colour.
        for n in all {
            let age = now.timeIntervalSince(n.born)
            guard age >= 0 else { continue }
            let a = pt(n.parentX, n.parentY), b = pt(n.x, n.y)
            let grow = min(1, age / 0.35)
            var path = Path()
            path.move(to: a)
            path.addLine(to: CGPoint(x: a.x + (b.x - a.x) * grow, y: a.y + (b.y - a.y) * grow))
            if age < 1.1 {
                gc.stroke(path, with: .color(p.accent.opacity(1 - age / 1.1 * 0.45)), lineWidth: 2)
            } else {
                gc.stroke(path, with: .color(p.border.opacity(0.55)), lineWidth: 1.2)
            }
        }
        // Nodes
        let subStroke = Color.mix(p.accent, p.fg, 0.7), leafFill = Color.mix(p.accent, p.bg, 0.22)
        for sub in graph.subs {
            let age = now.timeIntervalSince(sub.node.born)
            let c = pt(sub.node.x, sub.node.y), r = 7 * s * pop(age)
            gc.fill(circle(c, r), with: .color(p.bg))
            gc.stroke(circle(c, r), with: .color(subStroke), lineWidth: 1.5)
            guard !sub.label.isEmpty, age >= 0 else { continue }
            let lc = pt(SynapseGraph.center.x + cos(sub.angle) * 96, SynapseGraph.center.y + sin(sub.angle) * 96)
            let anchor: UnitPoint = cos(sub.angle) > 0.15 ? .leading : cos(sub.angle) < -0.15 ? .trailing : .center
            gc.draw(Text(sub.label).font(.ody(8)).foregroundStyle(p.fg.opacity(0.7)), at: lc, anchor: anchor)
        }
        for leaf in graph.leaves {
            let age = now.timeIntervalSince(leaf.born)
            guard age >= 0 else { continue }
            let c = pt(leaf.x, leaf.y), r = 4 * s * pop(age)
            gc.fill(circle(c, r), with: .color(leafFill))
            gc.stroke(circle(c, r), with: .color(p.accent.opacity(0.55)), lineWidth: 1.5)
        }
        // Root + its pulse (rs-pulse: 2.6s, scale 1 → 5, fading out).
        let root = pt(SynapseGraph.center.x, SynapseGraph.center.y)
        let rootColor = graph.completed ? Color.green : p.accent
        if !graph.completed {
            let t = now.timeIntervalSinceReferenceDate.truncatingRemainder(dividingBy: 2.6) / 2.6
            gc.fill(circle(root, 6 * s * (1 + 4 * t)), with: .color(p.accent.opacity(0.65 * (1 - t))))
        }
        gc.fill(circle(root, 11 * s), with: .color(rootColor))
        let label = query.count > 28 ? String(query.prefix(27)) + "…" : query
        gc.draw(Text(label).font(.ody(10)).foregroundStyle(p.fg.opacity(0.85)), at: pt(SynapseGraph.center.x, SynapseGraph.center.y + 28))
    }
}
