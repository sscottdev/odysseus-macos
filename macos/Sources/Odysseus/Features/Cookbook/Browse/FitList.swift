import OdysseusKit
import SwiftUI

// The ranked model table and its inline detail panel (web `_hwfitRenderList`, `_expandModelRow`).

/// Column widths shared by the header and rows. Model takes the rest.
private enum Col {
    static let fit: CGFloat = 70, vram: CGFloat = 50, params: CGFloat = 52, quant: CGFloat = 72
    static let ctx: CGFloat = 40, speed: CGFloat = 62, score: CGFloat = 42, mode: CGFloat = 84
}

extension FitLevel {
    /// Web `_fitColors` (fixed green/yellow/orange/red, not theme colours).
    var color: Color {
        switch self {
        case .perfect: .green
        case .good: .yellow
        case .marginal: .orange
        case .tooTight: .red
        case .noFit: .gray
        }
    }
}

struct FitListHeader: View {
    let store: CookbookBrowseStore
    @Environment(ThemeStore.self) private var theme

    var body: some View {
        let p = theme.palette
        HStack(spacing: 6) {
            HStack(spacing: 3) {
                Button { store.fitOnly.toggle() } label: {
                    Circle().fill(store.fitOnly ? p.accent : p.tint(25)).frame(width: 7, height: 7)
                }
                .buttonStyle(.plain)
                .help(store.fitOnly ? "Showing only models that fit. Click to also show too-tight rows."
                                    : "Click to show only models that fit your hardware.")
                .accessibilityLabel("Only models that fit")
                .accessibilityValue(store.fitOnly ? "On" : "Off")
                column("Fit", .fit, align: .leading)
            }
            .frame(width: Col.fit, alignment: .leading)
            column(store.sort == .newest && store.ascending ? "Model (oldest)" : "Model (latest)", .newest, align: .leading)
                .frame(maxWidth: .infinity, alignment: .leading)
            column("VRAM", .vram).frame(width: Col.vram, alignment: .trailing)
            column("Param", .params).frame(width: Col.params, alignment: .trailing)
            Text("Quant").frame(width: Col.quant, alignment: .trailing)
            column("Ctx", .context).frame(width: Col.ctx, alignment: .trailing)
            column("Speed", .speed).frame(width: Col.speed, alignment: .trailing)
            column("Score", .score).frame(width: Col.score, alignment: .trailing)
            Text("Mode").frame(width: Col.mode, alignment: .trailing)
        }
        .font(.ody(10, .semibold))
        .foregroundStyle(p.muted)
        .padding(.horizontal, 10).padding(.vertical, 6)
        .overlay(alignment: .bottom) { Rectangle().fill(p.tint(8)).frame(height: 1) }
    }

    private func column(_ title: String, _ key: HWFit.Sort, align: HorizontalAlignment = .trailing) -> some View {
        let active = store.sort == key
        return Button { store.clickColumn(key) } label: {
            Text(title + (active ? (store.ascending ? " ▲" : " ▼") : ""))
                .foregroundStyle(active ? theme.palette.fg : theme.palette.muted)
                .lineLimit(1)
        }
        .buttonStyle(.plain)
        .help("Sort by \(title)")
    }
}

struct FitRow: View {
    let store: CookbookBrowseStore
    let row: FitModel
    @Environment(ThemeStore.self) private var theme
    @State private var hover = false

    var body: some View {
        let p = theme.palette
        let selected = store.selectedID == row.id
        Button {
            withAnimation(Motion.fast) { store.selectedID = selected ? nil : row.id }
        } label: {
            HStack(spacing: 6) {
                Text(row.fit.label).foregroundStyle(row.fit.color).frame(width: Col.fit, alignment: .leading)
                HStack(spacing: 4) {
                    Text(row.shortName).lineLimit(1).truncationMode(.middle)
                    if let s = HWFit.quantSuffix(row) {
                        Text("(\(s))").foregroundStyle(p.muted).lineLimit(1).help("\(row.quant ?? "") — full storage format")
                    }
                    if row.isMoe == true { FitBadge(text: "MoE") }
                    if row.isImageGen { FitBadge(text: "IMG", accent: true) }
                    if store.isDownloaded(row) { DownloadedDot() }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                Text(row.requiredGb.flatMap { $0 > 0 ? String(format: "%.1fG", $0) : nil } ?? "?")
                    .frame(width: Col.vram, alignment: .trailing)
                    .help("Estimated loaded footprint for this quant/backend/context, including weights and KV/runtime allowance.")
                Text(row.parameterCount ?? "?").frame(width: Col.params, alignment: .trailing)
                    .help("Original total model parameters, not quantized storage size.")
                Text(truncated(row.quant ?? "?")).frame(width: Col.quant, alignment: .trailing).help(row.quant ?? "")
                Text(row.isImageGen ? "—" : ctx).frame(width: Col.ctx, alignment: .trailing)
                Text(row.isImageGen ? "—" : speed).frame(width: Col.speed, alignment: .trailing)
                Text(String(format: "%.1f", row.score ?? 0)).frame(width: Col.score, alignment: .trailing)
                Text(HWFit.modeLabel(row, systemBackend: store.system?.backend, windows: store.windowsTarget))
                    .lineLimit(1).frame(width: Col.mode, alignment: .trailing)
                    .help(HWFit.requiresAccelerator(row) ? "Requires vLLM or SGLang with a visible CUDA/ROCm accelerator. llama.cpp and Ollama need GGUF files." : "")
            }
            .font(.ody(11))
            .monospacedDigit()
            .padding(.horizontal, 10).padding(.vertical, 5)
            .background(selected ? p.tint(10) : hover ? p.tint(5) : .clear, in: .rect(cornerRadius: 6))
            .contentShape(.rect)
        }
        .buttonStyle(.plain)
        .onHover { hover = $0 }
    }

    private var ctx: String {
        guard let c = row.context, c > 0 else { return "?" }
        return c >= 1024 ? "\(Int((Double(c) / 1024).rounded()))k" : String(c)
    }

    private var speed: String {
        let t = min(row.speedTps ?? 0, 9999)
        guard t > 0 else { return "? t/s" }
        return (t >= 100 ? String(Int(t.rounded())) : String(format: "%.1f", t)) + " t/s"
    }

    private func truncated(_ s: String) -> String { s.count > 9 ? String(s.prefix(9)) + "…" : s }
}

private struct FitBadge: View {
    let text: String
    var accent = false
    @Environment(ThemeStore.self) private var theme

    var body: some View {
        let p = theme.palette
        Text(text).font(.ody(8, .semibold))
            .foregroundStyle(accent ? p.accent : p.fg.opacity(0.75))
            .padding(.horizontal, 4).padding(.vertical, 1)
            .background(accent ? p.accent.opacity(0.2) : p.tint(10), in: .rect(cornerRadius: 3))
    }
}

// MARK: - Detail

/// Expanded row: what the model is, why it fits, and the hand-offs to Download / Serve.
struct ModelDetailPanel: View {
    let store: CookbookBrowseStore
    let row: FitModel
    @Environment(ThemeStore.self) private var theme
    @State private var sent: String?

    var body: some View {
        let p = theme.palette
        let backend = HWFit.backend(for: row, systemBackend: store.system?.backend, windows: store.windowsTarget)
        let source = HWFit.downloadSource(row, backend: backend.id)
        OdyPanel(padding: 12) {
            HStack(spacing: 8) {
                Text(row.name).font(.ody(12, .semibold)).textSelection(.enabled)
                if !source.kind.isEmpty || row.quantRepo != nil {
                    Text("(\([source.kind, row.quant ?? ""].filter { !$0.isEmpty }.joined(separator: " ")))")
                        .font(.ody(10)).foregroundStyle(p.muted)
                }
                FitBadge(text: backend.label)
                if store.isDownloaded(row) { Text("● downloaded").font(.ody(10)).foregroundStyle(p.accent) }
                Spacer()
                OdyIconButton(symbol: "doc.on.doc", label: "Copy repo id") { Pasteboard.copy(source.repo) }
                if !row.isOllama {
                    OdyIconButton(symbol: "link", label: "Copy Hugging Face link") {
                        Pasteboard.copy("https://huggingface.co/\(source.repo)")
                    }
                }
            }
            HStack(spacing: 6) {
                OdyButton("Download", prominent: true) {
                    CookbookHandoff.download(repo: row.isOllama ? row.name : source.repo, model: row.name,
                                             backend: backend.id, quant: row.quant, serverKey: store.serverKey)
                    sent = "Sent to Download"
                }
                OdyButton(row.isImageGen ? "Run Image" : "Run") {
                    // Don't serve what isn't on disk yet: start the download instead (web quick-run).
                    if store.isDownloaded(row) {
                        CookbookHandoff.serve(model: row.name, backend: backend.id, serverKey: store.serverKey,
                                              configure: false, downloaded: true)
                    } else {
                        CookbookHandoff.download(repo: row.isOllama ? row.name : source.repo, model: row.name,
                                                 backend: backend.id, quant: row.quant, serverKey: store.serverKey)
                        sent = "Not downloaded yet — download started. Run again once it finishes."
                    }
                }
                .help(row.isImageGen ? "Download + run as an image endpoint" : "Download + launch with smart defaults")
                if !row.isImageGen {
                    OdyButton("Configure") {
                        CookbookHandoff.serve(model: row.name, backend: backend.id, serverKey: store.serverKey,
                                              configure: true, downloaded: store.isDownloaded(row))
                    }
                    .help("Configure & serve")
                }
                if let sent { Text(sent).font(.ody(10)).foregroundStyle(p.muted).transition(.opacity) }
            }
            if let note { Text(note).font(.ody(10)).foregroundStyle(p.muted) }
            stats
        }
    }

    private var note: String? {
        if row.isImageGen || row.isOllama {
            let caps = (row.capabilities ?? []).joined(separator: " · ")
            let parts = [caps, row.description ?? ""].filter { !$0.isEmpty }
            return parts.isEmpty ? nil : parts.joined(separator: " — ")
        }
        guard HWFit.requiresAccelerator(row) else { return nil }
        let b = (store.system?.backend ?? "").lowercased()
        if store.system?.hasGpu == true, b == "cuda" || b == "rocm" { return nil }
        return "This is a safetensors GPU-serving format. Use vLLM/SGLang with a visible CUDA/ROCm accelerator, or pick a GGUF download for llama.cpp/Ollama."
    }

    private var stats: some View {
        let p = theme.palette
        var items: [(String, String)] = []
        func add(_ k: String, _ v: String?) { if let v, !v.isEmpty { items.append((k, v)) } }
        add("Fit", row.fit.label)
        add("Provider", row.provider)
        add("Params", (row.parameterCount ?? "?") + (row.isMoe == true ? " · MoE" : ""))
        add("Quant", row.quant)
        add("VRAM est.", row.requiredGb.map { String(format: "%.1f GB", $0) })
        if !row.isImageGen {
            add("Context", [row.context.flatMap { $0 > 0 ? "\($0.formatted()) target" : nil },
                            row.contextLength.map { "\($0.formatted()) max" }].compactMap { $0 }.joined(separator: " · "))
            add("Speed", (row.speedTps ?? 0) > 0 ? String(format: "%.1f tok/s", row.speedTps ?? 0) : nil)
        }
        add("Score", row.score.map { s in
            var out = String(format: "%.1f", s)
            if let sc = row.scores {
                out += " (quality \(Int(sc.quality ?? 0)) · speed \(Int(sc.speed ?? 0)) · fit \(Int(sc.fit ?? 0)) · ctx \(Int(sc.context ?? 0)))"
            }
            return out
        })
        add("Run mode", row.runMode?.replacingOccurrences(of: "_", with: " "))
        add("Use case", row.useCase)
        add("Released", row.releaseDate)
        add("GGUF", row.ggufSources?.compactMap(\.repo).joined(separator: ", "))
        return Grid(alignment: .leading, horizontalSpacing: 12, verticalSpacing: 3) {
            ForEach(items, id: \.0) { k, v in
                GridRow {
                    Text(k).foregroundStyle(p.muted)
                    Text(v).textSelection(.enabled)
                }
            }
        }
        .font(.ody(10))
        .padding(.top, 2)
    }
}

/// Browse → Download / Serve hand-offs. The sibling views observe these
/// notifications; the Cookbook container switches to the matching tab.
enum CookbookHandoff {
    static let downloadRequest = Notification.Name("odysseus.cookbook.downloadRequest")
    static let serveRequest = Notification.Name("odysseus.cookbook.serveRequest")

    /// userInfo: repo, model, backend, quant, server (CookbookServer.key).
    static func download(repo: String, model: String? = nil, backend: String? = nil, quant: String? = nil, serverKey: String) {
        var info: [String: Any] = ["repo": repo, "server": serverKey]
        info["model"] = model
        info["backend"] = backend
        info["quant"] = quant
        NotificationCenter.default.post(name: downloadRequest, object: nil, userInfo: info)
    }

    /// userInfo: model, backend, server, configure (Bool), downloaded (Bool).
    static func serve(model: String, backend: String, serverKey: String, configure: Bool, downloaded: Bool) {
        NotificationCenter.default.post(name: serveRequest, object: nil, userInfo: [
            "model": model, "backend": backend, "server": serverKey, "configure": configure, "downloaded": downloaded,
        ])
    }
}
