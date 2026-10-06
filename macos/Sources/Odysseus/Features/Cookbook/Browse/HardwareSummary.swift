import OdysseusKit
import SwiftUI

/// "Detected hardware" chip row (web `_hwfitRenderHw`). Clicking a chip turns that
/// resource off for ranking; × hides it until the next rescan.
struct HardwareSummary: View {
    let store: CookbookBrowseStore
    let editManual: () -> Void
    @Environment(ThemeStore.self) private var theme

    var body: some View {
        let p = theme.palette
        if let sys = store.system {
            VStack(alignment: .leading, spacing: 6) {
                HStack(alignment: .top, spacing: 6) {
                    Text("Detected hardware")
                        .font(.ody(10)).foregroundStyle(p.fg.opacity(0.7))
                        .padding(.horizontal, 8).frame(height: 18)
                        .background(p.tint(8), in: .capsule)
                    FlowLayout(spacing: 4) {
                        ForEach(chips(sys), id: \.key) { c in
                            HWChip(chip: c, off: store.dismissed.contains(c.key),
                                   toggle: { c.key == "manual" ? editManual() : store.toggleChip(c.key) },
                                   remove: { store.removeChip(c.key) })
                        }
                    }
                }
                if let w = sys.hardwareVisibilityWarning, sys.manualHardware != true { warning(w, sys) }
            }
        }
    }

    struct Chip { var key: String; var label: String; var help: String; var error = false }

    private func chips(_ sys: HWSystem) -> [Chip] {
        var out: [Chip] = []
        let gpus = sys.gpus ?? []
        let live = store.liveGPUs
        var tip = gpus.map { g in
            var line = "GPU \(g.index ?? 0): \(g.name ?? "GPU") · \(String(format: "%.1f", g.vramGb ?? 0)) GB"
            if let l = live.first(where: { $0.index == g.index }), let used = l.usedMb, let total = l.totalMb, total > 0 {
                line += String(format: " · %.1f/%.1f GB used", used / 1024, total / 1024)
                if let u = l.utilPct { line += " · \(Int(u))% util" }
            }
            return line
        }.joined(separator: "\n")
        if tip.isEmpty { tip = "Click to toggle off (× to hide)" }
        if let name = sys.gpuName {
            let groups = sys.gpuGroups ?? []
            let count = sys.gpuCount ?? 0
            let label = groups.count > 1
                ? groups.map { "\($0.count ?? 0)× \(Self.shortGPUName($0.name))" }.joined(separator: " + ")
                : count > 1 ? "\(count)× \(name)" : name
            out.append(Chip(key: "gpu", label: label, help: tip))
        } else if let err = sys.gpuError {
            out.append(Chip(key: "gpu", label: "GPU driver error", help: err, error: true))
        } else {
            out.append(Chip(key: "gpu", label: "No GPU", help: "Click to toggle off (× to hide)"))
        }
        let off = "Click to toggle off (× to hide)"
        if let v = sys.gpuVramGb, v > 0 { out.append(Chip(key: "vram", label: String(format: "%.1f GB VRAM", v), help: off)) }
        let ram = [sys.availableRamGb, sys.totalRamGb].map { $0.map { String(format: "%.1f", $0) } ?? "?" }
        out.append(Chip(key: "ram", label: "\(ram[0]) / \(ram[1]) GB RAM", help: off))
        out.append(Chip(key: "cores", label: "\(sys.cpuCores.map(String.init) ?? "?") cores", help: sys.cpuName ?? off))
        out.append(Chip(key: "backend", label: sys.backend ?? "", help: off))
        out = out.filter { !store.removed.contains($0.key) }
        if sys.manualHardware == true || store.manual != nil {
            out.append(Chip(key: "manual", label: Self.manualLabel(store.manual), help: "Using manual hardware — click to edit"))
        }
        return out
    }

    static func manualLabel(_ m: HWFitQuery.Manual?) -> String {
        guard let m else { return "Manual hardware" }
        let ram = m.ramGb.map { " · \($0.formatted()) GB RAM" } ?? ""
        if m.mode == .ram { return "Manual: \((m.ramGb ?? 0).formatted()) GB RAM only" }
        return "Manual: \(m.gpuCount) GPU\(m.gpuCount == 1 ? "" : "s") · \(m.vramGb.formatted()) GB VRAM each\(ram)"
    }

    /// "NVIDIA GeForce RTX 4090" → "RTX 4090".
    static func shortGPUName(_ name: String?) -> String {
        var s = name ?? "GPU"
        for prefix in ["NVIDIA GeForce ", "NVIDIA ", "AMD Radeon ", "AMD ", "Intel "] where s.lowercased().hasPrefix(prefix.lowercased()) {
            s = String(s.dropFirst(prefix.count))
            break
        }
        return s.isEmpty ? "GPU" : s
    }

    private func warning(_ w: HWSystem.Warning, _ sys: HWSystem) -> some View {
        let p = theme.palette
        return VStack(alignment: .leading, spacing: 6) {
            Text(w.title ?? "Hardware visibility note").font(.ody(11, .semibold))
            Text(w.message ?? "").font(.ody(11)).foregroundStyle(p.muted)
            HStack(spacing: 4) {
                BrowseChip(title: "Edit manual hardware", action: editManual)
                BrowseChip(title: "Rescan") { store.rescan() }
                BrowseChip(title: "Copy diagnostics") { Pasteboard.copy(Self.diagnostics(sys)) }
            }
        }
        .padding(10)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(p.tint(5), in: .rect(cornerRadius: 6))
        .overlay(RoundedRectangle(cornerRadius: 6).stroke(p.border))
    }

    static func diagnostics(_ s: HWSystem) -> String {
        [
            "Odysseus Cookbook hardware diagnostics",
            "probe_scope=\(s.probeScope ?? "")",
            "containerized=\(s.containerized == true)",
            "backend=\(s.backend ?? "")",
            "has_gpu=\(s.hasGpu == true)",
            "gpu_name=\(s.gpuName ?? "")",
            "gpu_count=\(s.gpuCount ?? 0)",
            "gpu_vram_gb=\(s.gpuVramGb.map { "\($0)" } ?? "")",
            "ram=\(s.availableRamGb.map { "\($0)" } ?? "?") / \(s.totalRamGb.map { "\($0)" } ?? "?") GB",
            "cpu_cores=\(s.cpuCores.map(String.init) ?? "")",
            "cpu_name=\(s.cpuName ?? "")",
            "",
            "Useful checks:",
            "docker compose exec odysseus nvidia-smi -L",
            "docker compose exec odysseus cat /proc/meminfo | head",
            #"docker compose exec odysseus python -c "from services.hwfit.hardware import detect_system; import json; print(json.dumps(detect_system(fresh=True), indent=2))""#,
        ].joined(separator: "\n")
    }
}

private struct HWChip: View {
    let chip: HardwareSummary.Chip
    let off: Bool
    let toggle: () -> Void
    let remove: () -> Void
    @Environment(ThemeStore.self) private var theme

    var body: some View {
        let p = theme.palette
        HStack(spacing: 2) {
            Button(action: toggle) { Text(chip.label).lineLimit(1).truncationMode(.tail) }
                .help(chip.help)
            Button(action: remove) { Text("×") }
                .help(chip.key == "manual" ? "Clear manual hardware" : "Remove this chip")
                .accessibilityLabel(chip.key == "manual" ? "Clear manual hardware" : "Remove \(chip.label)")
        }
        .buttonStyle(.plain)
        .font(.ody(10))
        .foregroundStyle(chip.error || chip.key == "manual" ? p.accent : p.fg)
        .padding(.horizontal, 8).frame(height: 18)
        .background(p.tint(8), in: .rect(cornerRadius: 6))
        .opacity(off ? 0.35 : 0.8)
        .strikethrough(off)
    }
}

/// Wrapping row for chips. ponytail: simple greedy wrap; promote if other areas need it.
struct FlowLayout: Layout {
    var spacing: CGFloat = 4

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        let rows = arrange(proposal.width ?? .infinity, subviews)
        return CGSize(width: proposal.width ?? rows.map(\.width).max() ?? 0,
                      height: rows.reduce(0) { $0 + $1.height } + spacing * CGFloat(max(rows.count - 1, 0)))
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        var y = bounds.minY
        for row in arrange(bounds.width, subviews) {
            var x = bounds.minX
            for i in row.items {
                let s = subviews[i].sizeThatFits(.unspecified)
                subviews[i].place(at: CGPoint(x: x, y: y), proposal: ProposedViewSize(s))
                x += s.width + spacing
            }
            y += row.height + spacing
        }
    }

    private func arrange(_ width: CGFloat, _ subviews: Subviews) -> [(items: [Int], width: CGFloat, height: CGFloat)] {
        var rows: [(items: [Int], width: CGFloat, height: CGFloat)] = []
        var cur: (items: [Int], width: CGFloat, height: CGFloat) = ([], 0, 0)
        for i in subviews.indices {
            let s = subviews[i].sizeThatFits(.unspecified)
            if !cur.items.isEmpty, cur.width + spacing + s.width > width {
                rows.append(cur)
                cur = ([], 0, 0)
            }
            cur.width += (cur.items.isEmpty ? 0 : spacing) + s.width
            cur.height = max(cur.height, s.height)
            cur.items.append(i)
        }
        if !cur.items.isEmpty { rows.append(cur) }
        return rows
    }
}
