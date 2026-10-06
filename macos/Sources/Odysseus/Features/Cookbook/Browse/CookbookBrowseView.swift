import AppKit
import OdysseusKit
import SwiftUI

/// Cookbook → Download tab: trending HF models plus the Scan / Download hardware-fit
/// browser (web: cookbook.js `_renderRecipes` Search group + cookbook-hwfit.js).
struct CookbookBrowseView: View {
    let model: AppModel
    @Environment(ThemeStore.self) private var theme
    @State private var store = CookbookBrowseStore.shared
    @State private var showAdvanced = false
    @State private var showManual = false

    static let requestURL = "https://github.com/odysseus-dev/odysseus/discussions/1962"

    var body: some View {
        let p = theme.palette
        ScrollView {
            LazyVStack(alignment: .leading, spacing: 0) {
                TrendingSection(model: model, store: store).padding(.bottom, 10)
                scanPanel.padding(.bottom, 8)
                FitListHeader(store: store)
                content
                if case .loaded = store.phase, !store.visible.isEmpty {
                    HStack(spacing: 6) {
                        Text("Don't see a model?").foregroundStyle(p.muted)
                        Button("Copy request link") { Pasteboard.copy(Self.requestURL) }
                            .buttonStyle(.plain).foregroundStyle(p.accent)
                            .help("Copies the GitHub discussion link for requesting models")
                    }
                    .font(.ody(11))
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 12)
                }
            }
            .padding(16)
        }
        .onExitCommand { store.selectedID = nil }
        .task { await store.loadServers(model.client) }
        .task(id: store.loadKey) { await store.load(model.client, key: store.loadKey) }
    }

    @ViewBuilder private var content: some View {
        let p = theme.palette
        switch store.phase {
        case .idle, .loading:
            if store.visible.isEmpty {
                VStack(spacing: 6) {
                    ProgressView().controlSize(.small)
                    Text(store.phase == .loading(fresh: true) ? "Scanning hardware…" : "Loading models…")
                        .font(.ody(11)).foregroundStyle(p.muted)
                }
                .frame(maxWidth: .infinity).padding(.vertical, 40)
            } else { rows }
        case let .failed(message):
            VStack(spacing: 8) {
                Text("Couldn't scan \(store.target.host.isEmpty ? "this machine" : store.target.host)")
                    .font(.ody(12, .semibold)).foregroundStyle(p.accent)
                Text(message).font(.ody(11)).foregroundStyle(p.muted).multilineTextAlignment(.center).frame(maxWidth: 340)
                OdyButton("↻ Retry") { store.rescan() }
            }
            .frame(maxWidth: .infinity).padding(.vertical, 30)
        case .loaded:
            if store.visible.isEmpty {
                Text(emptyMessage).font(.ody(11)).foregroundStyle(p.muted)
                    .frame(maxWidth: .infinity).padding(.vertical, 30)
            } else { rows }
        }
    }

    private var rows: some View {
        ForEach(store.visible) { m in
            FitRow(store: store, row: m)
            if store.selectedID == m.id {
                ModelDetailPanel(store: store, row: m).padding(.vertical, 6)
            }
        }
    }

    private var emptyMessage: String {
        if !store.search.isEmpty || store.useCase != .general || !store.quant.isEmpty || !store.engine.isEmpty {
            return "No models match these filters — try clearing the search, use-case, quant, or engine."
        }
        let sys = store.system
        if (sys?.gpuVramGb ?? 0) > 0 || (sys?.totalRamGb ?? 0) > 8 {
            return "No models fit — the hardware probe may have under-reported. Try Rescan."
        }
        return "No models fit your hardware"
    }

    // MARK: Scan panel

    private var scanPanel: some View {
        let p = theme.palette
        @Bindable var store = store
        return OdyPanel {
            HStack(alignment: .firstTextBaseline) {
                Text("Scan / Download").font(.ody(13, .semibold))
                if store.busy, store.phase == .loaded { ProgressView().controlSize(.mini) }
            }
            Text("Scans your hardware for what models you can run. Hardware is cached; hit the scan button to re-probe after changing GPUs.")
                .font(.ody(11)).foregroundStyle(p.muted)
            HStack(spacing: 6) {
                if store.servers.count > 1 {
                    BrowseMenu(label: store.server?.label ?? "Local", help: "Server to scan") {
                        ForEach(store.servers, id: \.key) { s in
                            Button(s.label) { store.serverKey = s.key }
                        }
                    }
                }
                OdyField("Search models...", text: $store.search)
            }
            HStack(spacing: 6) {
                BrowseMenu(label: useCaseLabel(store.useCase), symbol: useCaseSymbol(store.useCase), help: "Model type") {
                    ForEach(HWFitQuery.UseCase.allCases, id: \.self) { u in
                        Button { store.useCase = u } label: { Label(useCaseLabel(u), systemImage: useCaseSymbol(u)) }
                    }
                }
                GPUToggles(store: store)
                Spacer(minLength: 0)
                BrowseChip(title: showManual ? "CANCEL" : "EDIT", symbol: "pencil", active: showManual) {
                    withAnimation(Motion.fast) { showManual.toggle() }
                }
                .help("Set hardware manually")
                OdyIconButton(symbol: "gearshape", label: "Scan settings", tinted: showAdvanced) {
                    withAnimation(Motion.fast) { showAdvanced.toggle() }
                }
                OdyIconButton(symbol: "arrow.triangle.2.circlepath", label: "Refresh selected server hardware and cached models") {
                    store.rescan()
                }
            }
            if showAdvanced { AdvancedFilters(store: store) }
            if showManual { ManualHardwarePanel(store: store) { showManual = false } }
            HardwareSummary(store: store) { showManual = true }
        }
    }

    private func useCaseLabel(_ u: HWFitQuery.UseCase) -> String {
        switch u { case .general: "Standard"; case .multimodal: "Vision"; case .imageGen: "Image" }
    }

    private func useCaseSymbol(_ u: HWFitQuery.UseCase) -> String {
        switch u { case .general: "bubble.left"; case .multimodal: "eye"; case .imageGen: "photo" }
    }
}

// MARK: - Trending

/// "Trending models that fit your hardware" (web: #cookbook-hf-latest-*).
private struct TrendingSection: View {
    let model: AppModel
    let store: CookbookBrowseStore
    @Environment(ThemeStore.self) private var theme

    var body: some View {
        let p = theme.palette
        VStack(alignment: .leading, spacing: 4) {
            HStack(spacing: 6) {
                Button {
                    withAnimation(Motion.fast) { store.trendingOpen.toggle() }
                } label: {
                    HStack(spacing: 6) {
                        Image(systemName: "chart.line.uptrend.xyaxis").foregroundStyle(p.accent)
                        Text("Trending models that fit your hardware")
                        Spacer()
                        Image(systemName: "chevron.right").rotationEffect(.degrees(store.trendingOpen ? 90 : 0)).opacity(0.6)
                    }
                    .font(.ody(11))
                    .padding(.horizontal, 10).frame(height: 28)
                    .background(p.tint(5), in: .rect(cornerRadius: 6))
                    .overlay(RoundedRectangle(cornerRadius: 6).stroke(p.border))
                    .contentShape(.rect)
                }
                .buttonStyle(.plain)
                if store.trendingOpen {
                    OdyIconButton(symbol: "arrow.clockwise", label: "Refresh trending models") {
                        Task { await store.loadTrending(model.client, force: true) }
                    }
                }
            }
            if store.trendingOpen {
                Group {
                    switch store.trending {
                    case .none, .loading:
                        VStack(spacing: 6) {
                            ProgressView().controlSize(.small)
                            Text("Scanning models…").font(.ody(11)).foregroundStyle(p.muted)
                        }.frame(maxWidth: .infinity).padding(.vertical, 16)
                    case let .failed(msg):
                        Text(msg).font(.ody(11)).foregroundStyle(p.muted).frame(maxWidth: .infinity).padding(.vertical, 12)
                    case let .loaded(models):
                        VStack(spacing: 4) { ForEach(models) { TrendingCard(store: store, m: $0) } }
                    }
                }
                .task(id: store.serverKey) { await store.loadTrending(model.client) }
            }
        }
    }
}

private struct TrendingCard: View {
    let store: CookbookBrowseStore
    let m: HFLatestModel
    @Environment(ThemeStore.self) private var theme
    @State private var hover = false

    var body: some View {
        let p = theme.palette
        let parts = m.repoId.split(separator: "/", maxSplits: 1).map(String.init)
        Button {
            CookbookHandoff.download(repo: m.repoId, serverKey: store.serverKey)
        } label: {
            VStack(alignment: .leading, spacing: 2) {
                HStack(spacing: 6) {
                    Text(parts.last ?? m.repoId).font(.ody(12, .semibold)).lineLimit(1)
                    if store.cachedIDs.contains(m.repoId) { DownloadedDot() }
                }
                Text(meta(org: parts.count > 1 ? parts[0] : nil)).font(.ody(10)).foregroundStyle(p.muted).lineLimit(1)
            }
            .padding(.horizontal, 10).padding(.vertical, 7)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(hover ? p.tint(6) : p.panel, in: .rect(cornerRadius: 6))
            .overlay(RoundedRectangle(cornerRadius: 6).stroke(p.border.opacity(0.7)))
            .contentShape(.rect)
        }
        .buttonStyle(.plain)
        .onHover { hover = $0 }
        .help("Send \(m.repoId) to Download")
        .contextMenu {
            Button("Copy repo id") { Pasteboard.copy(m.repoId) }
            Button("Copy Hugging Face link") { Pasteboard.copy("https://huggingface.co/\(m.repoId)") }
        }
    }

    private func meta(org: String?) -> String {
        var out: [String] = []
        if let org { out.append(org) }
        if let v = m.neededVramGb, v > 0 { out.append("~\(v.formatted())GB") }
        if let d = m.downloads, d > 0 { out.append("\(d.formatted()) downloads") }
        if let c = m.createdAt, c.count >= 10 { out.append(String(c.prefix(10))) }
        return out.joined(separator: " · ")
    }
}

// MARK: - Toolbar pieces

/// RAM / GPU budget buttons, plus a pool picker on mixed-GPU boxes (web `_renderGpuToggles`).
private struct GPUToggles: View {
    let store: CookbookBrowseStore

    var body: some View {
        if let sys = store.toggleSystem, sys.totalGPUs > 0 || sys.hasGpu == true {
            let groups = sys.gpuGroups ?? []
            HStack(spacing: 4) {
                if groups.count > 1 {
                    BrowseMenu(label: groupLabel(groups[min(store.gpuGroup, groups.count - 1)]),
                               help: "Which GPU pool to serve from — vLLM can only tensor-parallel across identical GPUs") {
                        ForEach(groups.indices, id: \.self) { i in
                            Button(groupLabel(groups[i])) { store.chooseGroup(i) }
                        }
                    }
                }
                BrowseChip(title: "RAM", active: store.gpuChoiceSet && store.gpuChoice == 0) { store.chooseGPU(0) }
                    .help("CPU / RAM only")
                ForEach(hwfitValidGPUCounts(poolSize: store.poolSize(sys)), id: \.self) { n in
                    BrowseChip(title: n == 1 ? "GPU" : "\(n) GPU", active: store.gpuChoiceSet && store.gpuChoice == n) {
                        store.chooseGPU(n)
                    }
                    .help("\(n) GPU\(n > 1 ? "s" : "")")
                }
            }
        }
    }

    private func groupLabel(_ g: HWSystem.Group) -> String {
        "\(g.count ?? 0)× \(HardwareSummary.shortGPUName(g.name)) (\(Int((g.vramTotal ?? 0).rounded())) GB)"
    }
}

/// Engine / Quant / Context (web: cog → #hwfit-advanced-panel).
private struct AdvancedFilters: View {
    @Bindable var store: CookbookBrowseStore
    @Environment(ThemeStore.self) private var theme

    static let engines: [(String, String)] = [("", "All engines"), ("llamacpp", "llama.cpp"), ("ollama", "Ollama"),
                                               ("mlx", "MLX"), ("vllm", "vLLM"), ("sglang", "SGLang"), ("diffusers", "Diffusers")]
    static let quants: [(String, String)] = [("", "All quants"), ("Q4_K_M", "Q4 / AWQ"), ("Q8_0", "Q8"), ("Q6_K", "Q6"),
                                              ("Q5_K_M", "Q5"), ("Q3_K_M", "Q3"), ("Q2_K", "Q2"), ("AWQ-4bit", "AWQ"),
                                              ("FP8", "FP8"), ("FP4", "FP4"), ("NVFP4", "NVFP4")]

    var body: some View {
        let p = theme.palette
        HStack(spacing: 8) {
            BrowseMenu(label: Self.engines.first { $0.0 == store.engine }?.1 ?? "Engine",
                       help: "Rule of thumb: GGUF on single GPU / CPU+RAM → llama.cpp (or Ollama). Safetensors on multi-GPU NVIDIA → vLLM. SGLang is a vLLM-class alternative, sometimes faster on big-MoE / long-context.") {
                ForEach(Self.engines, id: \.0) { e in Button(e.1) { store.engine = e.0 } }
            }
            BrowseMenu(label: Self.quants.first { $0.0 == store.quant }?.1 ?? "Quant",
                       help: "Lower quant tiers (Q2/Q3/Q4 / AWQ-4bit) are smaller and faster at some quality loss. Higher tiers (Q8 / FP8) keep more quality but need more VRAM. All shows the best-scoring quant per model.") {
                ForEach(Self.quants, id: \.0) { q in Button(q.1) { store.quant = q.0 } }
            }
            .disabled(store.useCase == .imageGen)
            Text("Context").font(.ody(11)).foregroundStyle(p.muted)
            Slider(value: Binding(get: { Double(store.contextIndex) }, set: { store.contextIndex = Int($0.rounded()) }),
                   in: 0...Double(HWFit.contextPresets.count - 1), step: 1)
                .tint(p.accent)
                .frame(maxWidth: 160)
                .help("Context length for fit estimates. Lower it to find more models that could fit your hardware.")
                .accessibilityLabel("Target context")
                .accessibilityValue(HWFit.contextLabel(HWFit.contextPresets[store.contextIndex]))
                .disabled(store.useCase == .imageGen)
            Text(HWFit.contextLabel(HWFit.contextPresets[store.contextIndex]))
                .font(.ody(11, .semibold)).monospacedDigit().frame(width: 36, alignment: .leading)
        }
        .padding(8)
        .background(p.tint(4), in: .rect(cornerRadius: 6))
    }
}

/// "What if" hardware simulator; values replace detected hardware (web #hwfit-manual-panel).
private struct ManualHardwarePanel: View {
    let store: CookbookBrowseStore
    let close: () -> Void
    @Environment(ThemeStore.self) private var theme
    @State private var mode = HWFitQuery.Manual.Mode.gpu
    @State private var gpus = ""
    @State private var vram = ""
    @State private var ram = ""
    @State private var backend = "cuda"

    var body: some View {
        let p = theme.palette
        VStack(alignment: .leading, spacing: 6) {
            Text("Simulator — these values REPLACE detected hardware.").font(.ody(10)).foregroundStyle(p.muted)
            HStack(spacing: 6) {
                BrowseMenu(label: mode == .gpu ? "GPU" : "RAM", help: "Simulate GPUs or a RAM-only box") {
                    Button("GPU") { mode = .gpu }
                    Button("RAM") { mode = .ram }
                }
                if mode == .gpu {
                    labeled("GPUs") { OdyField("1", text: $gpus).frame(width: 50) }
                    labeled("VRAM per GPU") { OdyField("8 GB", text: $vram).frame(width: 70) }
                }
                labeled("Total RAM") { OdyField("32 GB", text: $ram).frame(width: 70) }
                if mode == .gpu {
                    BrowseMenu(label: backend == "rocm" ? "ROCm" : "CUDA", help: "Accelerator backend") {
                        Button("CUDA") { backend = "cuda" }
                        Button("ROCm") { backend = "rocm" }
                    }
                }
                Spacer(minLength: 0)
                OdyButton("✓ Apply", prominent: true) {
                    store.applyManual(.init(mode: mode, gpuCount: Int(Self.number(gpus) ?? 1), vramGb: Self.number(vram) ?? 8,
                                            ramGb: Self.number(ram), backend: backend))
                    close()
                }
                OdyButton("× Clear") { store.applyManual(nil); close() }
            }
        }
        .padding(8)
        .background(p.tint(4), in: .rect(cornerRadius: 6))
        .onAppear {
            guard let m = store.manual else { return }
            mode = m.mode; backend = m.backend
            gpus = String(m.gpuCount); vram = m.vramGb.formatted(); ram = m.ramGb?.formatted() ?? ""
        }
    }

    private func labeled(_ title: String, @ViewBuilder _ field: () -> some View) -> some View {
        HStack(spacing: 4) { Text(title).font(.ody(10)).foregroundStyle(theme.palette.muted); field() }
    }

    /// First positive number in free text ("24 GB", "1,5"), like the web's `_manualNumber`.
    static func number(_ s: String) -> Double? {
        let t = s.replacingOccurrences(of: ",", with: ".")
        guard let r = t.range(of: #"\d+(?:\.\d+)?"#, options: .regularExpression), let v = Double(t[r]), v > 0 else { return nil }
        return v
    }
}

// MARK: - Small local components (candidates for DesignSystem)

/// Select-style menu button (web: .cookbook-field-input select).
struct BrowseMenu<Items: View>: View {
    @Environment(ThemeStore.self) private var theme
    let label: String
    var symbol: String?
    var help: String
    @ViewBuilder var items: Items

    var body: some View {
        let p = theme.palette
        Menu { items } label: {
            HStack(spacing: 5) {
                if let symbol { Image(systemName: symbol).font(.system(size: 10)) }
                Text(label).font(.ody(11)).lineLimit(1)
                Image(systemName: "chevron.down").font(.system(size: 8, weight: .semibold)).opacity(0.6)
            }
            .foregroundStyle(p.fg)
            .padding(.horizontal, 8).frame(height: 26)
            .background(p.bg, in: .rect(cornerRadius: 6))
            .overlay(RoundedRectangle(cornerRadius: 6).stroke(p.border))
        }
        .menuStyle(.button)
        .buttonStyle(.plain)
        .menuIndicator(.hidden)
        .fixedSize()
        .help(help)
    }
}

/// Small pill toggle (web: .hwfit-gpu-btn).
struct BrowseChip: View {
    @Environment(ThemeStore.self) private var theme
    let title: String
    var symbol: String?
    var active = false
    let action: () -> Void

    var body: some View {
        let p = theme.palette
        Button(action: action) {
            HStack(spacing: 3) {
                if let symbol { Image(systemName: symbol).font(.system(size: 9, weight: .semibold)) }
                Text(title).font(.ody(10, .semibold))
            }
            .foregroundStyle(active ? p.accent : p.fg.opacity(0.75))
            .padding(.horizontal, 8).frame(height: 22)
            .background(active ? p.accent.opacity(0.15) : p.tint(6), in: .rect(cornerRadius: 6))
            .overlay(RoundedRectangle(cornerRadius: 6).stroke(active ? p.accent.opacity(0.6) : p.border.opacity(0.6)))
        }
        .buttonStyle(.plain)
    }
}

struct DownloadedDot: View {
    @Environment(ThemeStore.self) private var theme
    var body: some View {
        Circle().fill(theme.palette.accent).frame(width: 6, height: 6).help("Downloaded").accessibilityLabel("Downloaded")
    }
}
