import AppKit
import OdysseusKit
import SwiftUI

/// The window background: theme bg, frosted window glass, and the animated
/// background pattern (theme.js applyBgPattern + the _init* canvas effects).
/// Also keeps the theme synced with the server. Sits behind all window content.
struct ThemeBackdrop: View {
    @Environment(ThemeStore.self) private var theme
    let model: AppModel

    var body: some View {
        let p = theme.palette
        ZStack {
            if p.frosted {
                WindowGlass()
                p.bg.opacity(0.62)
            } else {
                p.bg
            }
            PatternLayer(palette: p)
        }
        .ignoresSafeArea()
        .allowsHitTesting(false)
        .accessibilityHidden(true)
        .task(id: model.phase) {
            if model.phase == .ready { await theme.sync(client: model.client) }
        }
        // Pick up a theme chosen in the web app when coming back to this one.
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in
            if model.phase == .ready { Task { await theme.sync(client: model.client) } }
        }
    }
}

/// Behind-window blur for frosted mode (style.css body.theme-frosted's backdrop-filter).
private struct WindowGlass: NSViewRepresentable {
    func makeNSView(context: Context) -> NSVisualEffectView {
        let v = NSVisualEffectView()
        v.material = .underWindowBackground
        v.blendingMode = .behindWindow
        v.state = .active
        return v
    }

    func updateNSView(_ v: NSVisualEffectView, context: Context) {
        DispatchQueue.main.async {
            v.window?.isOpaque = false
            v.window?.backgroundColor = .clear
        }
    }
}

/// Draws the selected pattern. Static patterns render once; animated ones run on
/// a TimelineView, frozen on their first frame when Reduce Motion is on.
struct PatternLayer: View {
    let palette: Palette
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var sim = PatternSim()

    var body: some View {
        let o = palette.options
        let color = palette.effect
        switch o.bgPattern {
        case .none:
            Color.clear
        case .dots:
            Canvas { ctx, size in
                var path = Path()
                for x in stride(from: 10.0, to: size.width, by: 20) {
                    for y in stride(from: 10.0, to: size.height, by: 20) {
                        path.addEllipse(in: CGRect(x: x - 1, y: y - 1, width: 2, height: 2))
                    }
                }
                ctx.fill(path, with: .color(color.opacity(0.05 * o.bgEffectIntensity)))
            }
        default:
            TimelineView(.animation(paused: reduceMotion)) { timeline in
                Canvas { ctx, size in
                    sim.frame(o.bgPattern, at: timeline.date, size: size, intensity: o.bgEffectIntensity,
                              scale: o.bgEffectSize, color: color, ctx: &ctx)
                }
            }
            .id(o.bgPattern)
        }
    }
}

/// Particle state for the canvas effects, stepped once per frame. Speeds are the
/// web's per-frame values at 60 fps, scaled by the real frame time.
final class PatternSim {
    private struct P {
        var x = 0.0, y = 0.0, vx = 0.0, vy = 0.0
        var a = 0.0, b = 0.0, c = 0.0, d = 0.0, e = 0.0
        var trail: [CGPoint] = []
    }
    private var ps: [P] = []
    private var pattern: ThemePattern?
    private var last: Date?
    private var t = 0.0
    private var W = 0.0, H = 0.0

    private func rnd() -> Double { Double.random(in: 0..<1) }

    func frame(_ pattern: ThemePattern, at date: Date, size: CGSize, intensity: Double, scale: Double,
               color: Color, ctx: inout GraphicsContext) {
        if pattern != self.pattern { self.pattern = pattern; ps = []; last = nil; t = 0 }
        W = size.width; H = size.height
        let f = last.map { min(3, max(0, date.timeIntervalSince($0) * 60)) } ?? 1
        let first = last == nil
        last = date

        if pattern == .synapse {
            // CSS grid base (body.bg-pattern-synapse), tinted by intensity, not canvas opacity.
            var grid = Path()
            for x in stride(from: 0.0, through: W, by: 24) { grid.addRect(CGRect(x: x, y: 0, width: 1, height: H)) }
            for y in stride(from: 0.0, through: H, by: 24) { grid.addRect(CGRect(x: 0, y: y, width: W, height: 1)) }
            ctx.fill(grid, with: .color(color.opacity(0.035 * intensity)))
        }
        ctx.opacity = intensity  // canvas opacity: var(--bg-effect-intensity)

        switch pattern {
        case .synapse: synapse(f, color, &ctx)
        case .rain: rain(f, intensity, scale, color, &ctx)
        case .constellations: constellations(f, first, color, &ctx)
        case .perlinFlow: perlin(f, first, color, &ctx)
        case .petals: petals(f, first, scale, color, &ctx)
        case .sparkles: sparkles(f, first, scale, color, &ctx)
        case .embers: embers(f, first, scale, color, &ctx)
        case .none, .dots: break
        }
    }

    private func streak(_ from: CGPoint, _ to: CGPoint, _ color: Color, _ width: Double, _ ctx: inout GraphicsContext) {
        var line = Path()
        line.move(to: from)
        line.addLine(to: to)
        ctx.stroke(line, with: .linearGradient(Gradient(colors: [color.opacity(0), color]), startPoint: from, endPoint: to),
                   lineWidth: width)
    }

    // Pulses running along the 24px grid lines.
    private func synapse(_ f: Double, _ color: Color, _ ctx: inout GraphicsContext) {
        let trail = 12.0
        if ps.count < 20 && rnd() < 0.12 * f {
            let speed = 2 + rnd() * 20
            if rnd() > 0.5 {
                ps.append(P(x: -trail, y: floor(rnd() * (ceil(H / 24) + 1)) * 24, vx: speed))
            } else {
                ps.append(P(x: floor(rnd() * (ceil(W / 24) + 1)) * 24, y: -trail, vy: speed))
            }
        }
        ps.removeAll { $0.x > W + trail || $0.y > H + trail }
        for i in ps.indices {
            ps[i].x += ps[i].vx * f; ps[i].y += ps[i].vy * f
            let p = ps[i]
            let head = CGPoint(x: p.x, y: p.y)
            let tail = CGPoint(x: p.x - (p.vx > 0 ? trail : 0), y: p.y - (p.vy > 0 ? trail : 0))
            streak(tail, head, color.opacity(0.35), 1, &ctx)
            ctx.fill(Path(ellipseIn: CGRect(x: p.x - 1.2, y: p.y - 1.2, width: 2.4, height: 2.4)), with: .color(color.opacity(0.55)))
        }
    }

    // a = length, b = speed, c = alpha.
    private func rain(_ f: Double, _ inten: Double, _ size: Double, _ color: Color, _ ctx: inout GraphicsContext) {
        let speedMult = 0.35 + inten * 0.65
        if Double(ps.count) < 130 * inten && rnd() < 0.6 * inten * f {
            let len = 20 + rnd() * 40
            ps.append(P(x: rnd() * W, y: -len, a: len, b: 4 + rnd() * 8, c: 0.32 + rnd() * 0.28))
        }
        ps.removeAll { $0.y > H + $0.a * size }
        let width = 1.3 * min(2, max(0.6, size))
        for i in ps.indices {
            ps[i].y += ps[i].b * speedMult * f
            let d = ps[i]
            streak(CGPoint(x: d.x, y: d.y - d.a * size), CGPoint(x: d.x, y: d.y), color.opacity(d.c), width, &ctx)
        }
    }

    // a = radius, b = twinkle phase.
    private func constellations(_ f: Double, _ first: Bool, _ color: Color, _ ctx: inout GraphicsContext) {
        if ps.isEmpty {
            ps = (0..<50).map { _ in
                P(x: rnd() * W, y: rnd() * H, vx: (rnd() - 0.5) * 0.15, vy: (rnd() - 0.5) * 0.15, a: 0.8 + rnd() * 0.8, b: rnd() * .pi * 2)
            }
        }
        t += 0.01 * f
        for i in ps.indices {
            ps[i].x += ps[i].vx * f; ps[i].y += ps[i].vy * f
            if ps[i].x < 0 { ps[i].x = W }; if ps[i].x > W { ps[i].x = 0 }
            if ps[i].y < 0 { ps[i].y = H }; if ps[i].y > H { ps[i].y = 0 }
        }
        for i in ps.indices {
            for j in (i + 1)..<ps.count {
                let dist = hypot(ps[i].x - ps[j].x, ps[i].y - ps[j].y)
                guard dist < 120 else { continue }
                var line = Path()
                line.move(to: CGPoint(x: ps[i].x, y: ps[i].y))
                line.addLine(to: CGPoint(x: ps[j].x, y: ps[j].y))
                ctx.stroke(line, with: .color(color.opacity((1 - dist / 120) * 0.15)), lineWidth: 0.5)
            }
        }
        for s in ps {
            let twinkle = 0.5 + 0.5 * sin(t * 2 + s.b)
            ctx.fill(Path(ellipseIn: CGRect(x: s.x - s.a, y: s.y - s.a, width: s.a * 2, height: s.a * 2)),
                     with: .color(color.opacity(0.15 + twinkle * 0.25)))
        }
    }

    // a = life. The web fades its canvas 2% a frame for long trails; here each
    // particle keeps its recent path instead.
    private func perlin(_ f: Double, _ first: Bool, _ color: Color, _ ctx: inout GraphicsContext) {
        if ps.isEmpty { ps = (0..<200).map { _ in P(x: rnd() * W, y: rnd() * H, a: rnd()) } }
        for i in ps.indices {
            var p = ps[i]
            let n = Self.smoothNoise(p.x * 0.004 + t * 0.0008, p.y * 0.004 + 100)
            let angle = n * .pi * 6
            let speed = 1 + Self.smoothNoise(p.x * 0.003, p.y * 0.003 + 50) * 1.5
            p.x += cos(angle) * speed * f; p.y += sin(angle) * speed * f; p.a -= 0.001 * f
            if p.a <= 0 || p.x < 0 || p.x > W || p.y < 0 || p.y > H {
                p = P(x: rnd() * W, y: rnd() * H, a: 1)
            }
            p.trail.append(CGPoint(x: p.x, y: p.y))
            if p.trail.count > 40 { p.trail.removeFirst(p.trail.count - 40) }
            ps[i] = p
            guard p.trail.count > 1 else { continue }
            var line = Path()
            line.addLines(p.trail)
            ctx.stroke(line, with: .color(color.opacity(p.a * 0.12)), lineWidth: 1.6)
        }
        t += f
    }

    // a = size, b = rotation, c = spin, d = drift phase, e = drift speed; vy fall, vx wobble.
    private func makePetal() -> P {
        P(x: rnd() * W, y: -10 - rnd() * 40, vx: 0.3 + rnd() * 0.8, vy: 0.3 + rnd() * 0.6,
          a: 3 + rnd() * 5, b: rnd() * .pi * 2, c: (rnd() - 0.5) * 0.03, d: rnd() * .pi * 2, e: 0.008 + rnd() * 0.012)
    }

    private func petals(_ f: Double, _ first: Bool, _ sz: Double, _ color: Color, _ ctx: inout GraphicsContext) {
        if ps.isEmpty { ps = (0..<30).map { _ in var p = makePetal(); p.y = rnd() * H; return p } }
        for i in ps.indices {
            ps[i].y += ps[i].vy * f; ps[i].b += ps[i].c * f; ps[i].d += ps[i].e * f
            ps[i].x += sin(ps[i].d) * ps[i].vx * f
            if ps[i].y > H + 15 { ps[i] = makePetal() }
            let p = ps[i]
            var c = ctx
            c.translateBy(x: p.x, y: p.y)
            c.rotate(by: .radians(p.b))
            for (dx, tilt, alpha) in [(-0.2, 0.3, 0.2), (0.2, -0.3, 0.15)] {
                let w = p.a * 0.6 * sz, h = p.a * 0.3 * sz
                let ellipse = Path(ellipseIn: CGRect(x: -w, y: -h, width: w * 2, height: h * 2))
                    .applying(CGAffineTransform(rotationAngle: tilt).concatenating(CGAffineTransform(translationX: p.a * dx * sz, y: 0)))
                c.fill(ellipse, with: .color(color.opacity(alpha)))
            }
        }
    }

    // a = size, b = phase, c = speed, d = life.
    private func makeSpark() -> P {
        P(x: rnd() * W, y: rnd() * H, a: 2 + rnd() * 5, b: rnd() * .pi * 2, c: 0.015 + rnd() * 0.03, d: 0.5 + rnd() * 0.5)
    }

    private func sparkles(_ f: Double, _ first: Bool, _ sz: Double, _ color: Color, _ ctx: inout GraphicsContext) {
        if ps.isEmpty { ps = (0..<35).map { _ in makeSpark() } }
        for i in ps.indices {
            ps[i].b += ps[i].c * f
            let s = ps[i]
            let twinkle = max(0, sin(s.b))
            let alpha = twinkle * 0.25 * s.d
            if alpha > 0.01 {
                let r = s.a * (0.5 + twinkle * 0.5) * sz
                var star = Path()  // 4-point star
                star.move(to: CGPoint(x: s.x, y: s.y - r))
                for (to, ctrl) in [((r, 0.0), (0.15, -0.15)), ((0, r), (0.15, 0.15)), ((-r, 0), (-0.15, 0.15)), ((0, -r), (-0.15, -0.15))] {
                    star.addQuadCurve(to: CGPoint(x: s.x + to.0, y: s.y + to.1),
                                      control: CGPoint(x: s.x + r * ctrl.0, y: s.y + r * ctrl.1))
                }
                ctx.fill(star, with: .color(color.opacity(alpha)))
            }
            if s.b > .pi * 6 { ps[i] = makeSpark() }
        }
    }

    // a = radius, b = life, c = max life, d = wobble phase.
    private func makeEmber() -> P {
        P(x: rnd() * W, y: H + rnd() * 40, vx: (rnd() - 0.5) * 0.3, vy: -0.3 - rnd() * 0.8,
          a: 0.3 + rnd() * 0.6, b: 0, c: 220 + rnd() * 220, d: rnd() * .pi * 2)
    }

    private func embers(_ f: Double, _ first: Bool, _ sz: Double, _ color: Color, _ ctx: inout GraphicsContext) {
        if ps.isEmpty { ps = (0..<60).map { _ in var e = makeEmber(); e.y = rnd() * H; e.b = rnd() * e.c; return e } }
        ctx.blendMode = .plusLighter
        var next: [P] = []
        for var e in ps {
            e.d += 0.03 * f
            e.x += (e.vx + sin(e.d) * 0.5) * f
            e.y += e.vy * f
            e.b += f
            if e.b > e.c || e.y < -20 {
                if ps.count < 70 { next.append(makeEmber()) }
                continue
            }
            let spark = rnd() < 0.003 * f
            let ratio = e.b / e.c
            let fade = min(1, min(ratio * 4, (1 - ratio) * 3))
            let r = e.a * (spark ? 2.4 : 1) * sz
            let a = (spark ? 0.9 : 0.55) * fade
            let glow = CGRect(x: e.x - r * 4, y: e.y - r * 4, width: r * 8, height: r * 8)
            ctx.fill(Path(ellipseIn: glow), with: .radialGradient(
                Gradient(stops: [.init(color: color.opacity(a), location: 0), .init(color: color.opacity(a * 0.3), location: 0.4),
                                 .init(color: color.opacity(0), location: 1)]),
                center: CGPoint(x: e.x, y: e.y), startRadius: 0, endRadius: r * 4))
            ctx.fill(Path(ellipseIn: CGRect(x: e.x - r * 0.5, y: e.y - r * 0.5, width: r, height: r)), with: .color(.white.opacity(a * 0.6)))
            next.append(e)
        }
        if rnd() < 0.015 * f {
            let bx = rnd() * W
            for _ in 0..<5 {
                var e = makeEmber()
                e.x = bx + (rnd() - 0.5) * 40; e.y = H - 10; e.vy *= 1.5
                next.append(e)
            }
        }
        ps = next
    }

    // theme.js _bgNoise2d / _bgSmoothNoise.
    private static func noise(_ x: Double, _ y: Double) -> Double {
        let n = sin(x * 12.9898 + y * 78.233) * 43758.5453
        return n - floor(n)
    }

    private static func smoothNoise(_ x: Double, _ y: Double) -> Double {
        let ix = floor(x), iy = floor(y), fx = x - ix, fy = y - iy
        let a = noise(ix, iy), b = noise(ix + 1, iy), c = noise(ix, iy + 1), d = noise(ix + 1, iy + 1)
        let ux = fx * fx * (3 - 2 * fx), uy = fy * fy * (3 - 2 * fy)
        return a + (b - a) * ux + (c - a) * uy + (a - b - c + d) * ux * uy
    }
}
