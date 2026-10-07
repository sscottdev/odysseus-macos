import OdysseusKit
import SwiftUI

/// Deep Research (web: static/js/research/panel.js, jobs.js, researchSynapse.js).
/// Compose a query with options, queue or start it, watch live progress over SSE,
/// and open finished reports natively.
struct ResearchView: View {
    @Environment(ThemeStore.self) private var theme
    let model: AppModel

    private var store: ResearchStore { ResearchStore.shared(model.client) }

    // panel.js _SETTINGS_KEY: provider/endpoint/model/category persist; rounds reset to Auto.
    @AppStorage("research.provider") private var provider = ""
    @AppStorage("research.endpoint") private var endpointID = ""
    @AppStorage("research.model") private var modelName = ""
    @AppStorage("research.category") private var category = ""
    @AppStorage("research.settingsCollapsed") private var settingsCollapsed = false
    @AppStorage("research.synapseMinimized") private var synapseMinimized = false
    @State private var rounds = 0
    @State private var query = ""
    @State private var hint = Self.hints.randomElement()!
    @State private var collapsed: Set<String> = []
    @State private var report: String?
    @State private var confirmClear = false

    static let hints = [
        "e.g. Trace Odysseus's ten-year journey home from Troy — every island, monster, and detour, and why each one cost him",
        "e.g. Compare Rust and Go for building a high-throughput web API in 2026",
        "e.g. Fact-check whether honey actually never spoils",
        "e.g. How to roast a duck so the skin stays crispy",
        "e.g. The collapse of Bronze Age civilizations — leading theories and the evidence behind each",
        "e.g. Best M.2 NVMe SSDs under $200 for a home AI workstation",
        "e.g. Why do cats knead with their paws? Cover the leading behavioural explanations",
        "e.g. Side effects and benefits of long-term creatine supplementation",
        "e.g. How does end-to-end encryption work in Signal, step by step",
        "e.g. The history of the printing press in East Asia, 700 CE → 1600 CE",
    ]
    /// Fallback until GET /api/search/providers answers.
    static let providers = ["", "searxng", "duckduckgo", "tavily", "brave", "google", "serper"]
    @State private var searchProviders: [SearchProvider] = []
    static let formats = [("", "Auto"), ("product", "Product"), ("comparison", "Compare"), ("howto", "How-to"), ("factcheck", "Fact-check")]

    private var llmEndpoints: [ModelEndpoint] {
        model.endpoints.filter { ($0.modelType ?? "llm") == "llm" && !$0.models.isEmpty }
    }

    var body: some View {
        let p = theme.palette
        let jobs = store.jobs
        let done = jobs.filter { $0.status == .done }
        FeatureScreen(Feature.research.title, symbol: Feature.research.symbol) {
            Text("\(max(store.libraryTotal, done.count)) research").font(.ody(11)).foregroundStyle(p.muted)
        } content: {
            if let report {
                ResearchReportView(model: model, store: store, id: report) { self.report = nil }
            } else {
                ScrollView {
                    VStack(alignment: .leading, spacing: 16) {
                        compose
                        section("active", "Active", jobs.filter { $0.status != .done })
                        // Session-finished first (newest on top), then the library.
                        section("past", "Past research", done.filter { !$0.fromLibrary }.reversed() + done.filter(\.fromLibrary))
                    }
                    .padding(20)
                    .frame(maxWidth: 720)
                    .frame(maxWidth: .infinity)
                }
            }
        }
        // jobs.js polls /api/research/active every 20s to adopt jobs started elsewhere.
        .task {
            await store.refresh()
            store.monitor()
        }
        .onChange(of: store.pendingReport, initial: true) { _, id in
            guard let id else { return }
            report = id
            store.pendingReport = nil
        }
        .confirmationDialog("Clear all research from this list? Reports stay in the library.", isPresented: $confirmClear) {
            Button("Clear all", role: .destructive) { withAnimation(Motion.fast) { store.clearAll() } }
        }
    }

    // MARK: Compose (panel.js .research-new-job)

    private var compose: some View {
        let p = theme.palette
        return OdyPanel {
            HStack(spacing: 6) {
                Image(systemName: "flask").foregroundStyle(p.accent)
                Text("Research").font(.ody(14, .semibold))
            }
            Text("Multi-step web research with an LLM-in-the-loop agent").font(.ody(11)).foregroundStyle(p.muted)
            OdyTextArea(hint, text: $query, minHeight: 72)
                .onKeyPress(keys: [.return]) { press in
                    guard press.modifiers.contains(.command) else { return .ignored }
                    Task { await startPressed() }
                    return .handled
                }
            Button {
                withAnimation(Motion.fast) { settingsCollapsed.toggle() }
            } label: {
                HStack(spacing: 4) {
                    Image(systemName: "gearshape")
                    Text("Settings")
                    Image(systemName: "chevron.down").rotationEffect(.degrees(settingsCollapsed ? -90 : 0))
                }
                .font(.ody(11)).foregroundStyle(p.fg.opacity(0.8))
            }
            .buttonStyle(.plain)
            if !settingsCollapsed { settings }
            HStack(spacing: 8) {
                Spacer()
                OdyButton("+ Queue") { queuePressed() }
                if store.queuedCount > 1 {
                    Menu {
                        Button("Parallel") { Task { await startAll(sequential: false) } }
                        Button("Sequential") { Task { await startAll(sequential: true) } }
                    } label: {
                        Label("Start All (\(store.queuedCount))", systemImage: "play.fill").font(.ody(12, .semibold))
                    }
                    .menuStyle(.button).fixedSize()
                    .help("Run queued jobs together, or one after another")
                } else {
                    OdyButton("▶ Start", prominent: true) { Task { await startPressed() } }
                        .help("Start research (⌘Return)")
                }
            }
        }
    }

    private var settings: some View {
        let eps = llmEndpoints
        let models = eps.first { $0.id == endpointID }?.models ?? []
        return Grid(alignment: .leading, horizontalSpacing: 12, verticalSpacing: 8) {
            GridRow {
                setting("Rounds", help: "How many search → read → reflect rounds the agent runs. More rounds = deeper coverage, longer wait, more tokens.") {
                    Picker("Rounds", selection: $rounds) {
                        Text("Auto").tag(0)
                        ForEach(1...20, id: \.self) { Text("\($0)").tag($0) }
                    }
                }
                setting("Format", help: "Auto lets the LLM pick the output shape. Override when you specifically want a Compare table, How-to, Product, or Fact-check.") {
                    Picker("Format", selection: $category) { ForEach(Self.formats, id: \.0) { Text($0.1).tag($0.0) } }
                }
                setting("Search engine") {
                    Picker("Search engine", selection: $provider) {
                        Text("Default").tag("")
                        if searchProviders.isEmpty {
                            ForEach(Self.providers.dropFirst(), id: \.self) { Text($0).tag($0) }
                        } else {
                            ForEach(searchProviders) { prov in
                                Text(prov.label + (prov.available == false ? " (not configured)" : "")).tag(prov.id)
                            }
                        }
                    }
                    .task { if searchProviders.isEmpty { searchProviders = (try? await model.client.searchProviders()) ?? [] } }
                }
            }
            GridRow {
                setting("Endpoint") {
                    Picker("Endpoint", selection: $endpointID) {
                        Text("Default").tag("")
                        ForEach(eps) { Text($0.endpointName ?? $0.url).tag($0.id) }
                    }
                }
                .onChange(of: endpointID) { modelName = "" }
                setting("Model") {
                    Picker("Model", selection: $modelName) {
                        Text("Default").tag("")
                        ForEach(models, id: \.self) { Text($0).tag($0) }
                    }
                    .disabled(endpointID.isEmpty)
                }
            }
        }
    }

    private func setting(_ label: String, help: String? = nil, @ViewBuilder _ control: () -> some View) -> some View {
        let p = theme.palette
        return VStack(alignment: .leading, spacing: 3) {
            HStack(spacing: 4) {
                Text(label).font(.ody(10, .semibold)).foregroundStyle(p.muted)
                if let help {
                    Image(systemName: "questionmark.circle").font(.system(size: 9)).foregroundStyle(p.muted)
                        .help(help).accessibilityLabel(help)
                }
            }
            control().labelsHidden().pickerStyle(.menu).font(.ody(11)).frame(maxWidth: .infinity, alignment: .leading)
        }
    }

    private var options: ResearchOptions {
        ResearchOptions(maxRounds: rounds, searchProvider: provider.isEmpty ? nil : provider,
                        endpointId: endpointID.isEmpty ? nil : endpointID,
                        model: endpointID.isEmpty || modelName.isEmpty ? nil : modelName,
                        category: category.isEmpty ? nil : category)
    }

    private var endpointName: String? { llmEndpoints.first { $0.id == endpointID }?.endpointName }

    private func queuePressed() {
        let q = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !q.isEmpty else { return }
        store.add(q, options: options, endpointName: endpointName)
        query = ""
    }

    /// Start: the typed query, or every queued job when the box is empty.
    private func startPressed() async {
        let q = query.trimmingCharacters(in: .whitespacesAndNewlines)
        let opts = options
        query = ""
        category = ""  // panel.js _resetCategoryToAuto
        hint = Self.hints.randomElement()!
        if q.isEmpty { await store.startAll(sequential: false) } else { await store.start(q, options: opts, endpointName: endpointName) }
    }

    private func startAll(sequential: Bool) async {
        queuePressed()
        category = ""
        await store.startAll(sequential: sequential)
    }

    /// Back into the compose form; the old job is removed (panel.js _editJob).
    private func edit(_ job: ResearchStore.Job) {
        query = job.query
        rounds = job.options.maxRounds
        category = job.options.category ?? ""
        provider = job.options.searchProvider ?? ""
        endpointID = job.options.endpointId ?? ""
        modelName = job.options.model ?? ""
        store.remove(job.id)
    }

    // MARK: Job list (panel.js _addSection / _buildJobCard)

    @ViewBuilder
    private func section(_ key: String, _ title: String, _ jobs: [ResearchStore.Job]) -> some View {
        let p = theme.palette
        if !jobs.isEmpty {
            let failed = key == "active" && jobs.contains { $0.status == .error || $0.status == .cancelled }
            let running = key == "active" && !failed
            VStack(alignment: .leading, spacing: 8) {
                HStack(spacing: 8) {
                    Button {
                        withAnimation(Motion.fast) { if collapsed.contains(key) { collapsed.remove(key) } else { collapsed.insert(key) } }
                    } label: {
                        HStack(spacing: 8) {
                            Text(title).font(.ody(12, .semibold))
                            Text("\(jobs.count) research").font(.ody(10)).foregroundStyle(p.muted)
                            Spacer()
                        }
                        .contentShape(.rect)
                    }
                    .buttonStyle(.plain)
                    Button { confirmClear = true } label: {
                        Label("Clear all", systemImage: "xmark").font(.ody(10)).foregroundStyle(p.muted)
                    }
                    .buttonStyle(.plain)
                    StatusDot(color: failed ? .red : running ? p.accent : .green, pulsing: running)
                    Image(systemName: "chevron.down").font(.system(size: 10, weight: .semibold))
                        .rotationEffect(.degrees(collapsed.contains(key) ? -90 : 0)).foregroundStyle(p.muted)
                }
                if !collapsed.contains(key) {
                    ForEach(jobs) { job in
                        JobCard(job: job, synapseMinimized: $synapseMinimized,
                                start: { Task { await store.startQueued(job.id) } },
                                cancel: { Task { await store.cancel(job.id) } },
                                retry: { Task { await store.retry(job.id) } },
                                edit: { edit(job) },
                                dismiss: { withAnimation(Motion.fast) { store.remove(job.id) } },
                                open: { report = job.id })
                        .transition(.opacity.combined(with: .move(edge: .leading)))
                    }
                }
            }
        }
    }
}

private struct StatusDot: View {
    let color: Color
    let pulsing: Bool
    @State private var on = false

    var body: some View {
        Circle().fill(color).frame(width: 7, height: 7)
            .shadow(color: pulsing ? color.opacity(on ? 0.9 : 0.2) : .clear, radius: on ? 5 : 1)
            .onAppear { if pulsing { withAnimation(.easeInOut(duration: 1.2).repeatForever()) { on = true } } }
            .accessibilityHidden(true)
    }
}

/// One job (panel.js _buildJobCard), by status.
private struct JobCard: View {
    @Environment(ThemeStore.self) private var theme
    let job: ResearchStore.Job
    @Binding var synapseMinimized: Bool
    let start: () -> Void, cancel: () -> Void, retry: () -> Void, edit: () -> Void, dismiss: () -> Void, open: () -> Void

    var body: some View {
        let p = theme.palette
        VStack(alignment: .leading, spacing: 8) {
            switch job.status {
            case .queued: queued
            case .running: running
            case .done: done
            case .error, .cancelled: failed
            }
        }
        .padding(12)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(p.panel, in: .rect(cornerRadius: 10))
        .overlay(RoundedRectangle(cornerRadius: 10).stroke(job.status == .error ? Color.red.opacity(0.5) : p.border.opacity(0.8)))
    }

    private func header(@ViewBuilder trailing: () -> some View = { EmptyView() }) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 6) {
            Text(job.query).font(.ody(12, .semibold)).lineLimit(2).frame(maxWidth: .infinity, alignment: .leading)
            if !job.category.isEmpty { badge(job.category) }
            trailing()
        }
    }

    private func badge(_ text: String, failed: Bool = false) -> some View {
        let p = theme.palette
        return Text(text).font(.ody(9, .semibold)).textCase(.uppercase)
            .padding(.horizontal, 6).padding(.vertical, 2)
            .foregroundStyle(failed ? .red : p.accent)
            .background((failed ? Color.red : p.accent).opacity(0.12), in: .capsule)
    }

    private func action(_ title: String, _ symbol: String, dim: Bool = false, _ run: @escaping () -> Void) -> some View {
        let p = theme.palette
        return Button(action: run) {
            Label(title, systemImage: symbol).font(.ody(11))
                .padding(.horizontal, 8).padding(.vertical, 4)
                .foregroundStyle(dim ? p.muted : p.fg)
                .background(p.tint(dim ? 3 : 6), in: .rect(cornerRadius: 6))
                .overlay(RoundedRectangle(cornerRadius: 6).stroke(p.border.opacity(0.6)))
        }
        .buttonStyle(.plain)
    }

    @ViewBuilder private var queued: some View {
        let p = theme.palette
        header()
        let meta = [job.modelName, job.endpointName, job.options.maxRounds == 0 ? "Auto rounds" : "\(job.options.maxRounds) rounds"]
            .compactMap { $0 }.joined(separator: " -- ")
        Text(meta).font(.ody(10)).foregroundStyle(p.muted)
        HStack(spacing: 6) {
            action("Start", "play.fill", start)
            action("Edit", "pencil", edit)
            OdyIconButton(symbol: "xmark", label: "Remove from queue", action: dismiss)
        }
    }

    @ViewBuilder private var running: some View {
        let p = theme.palette
        header {
            if let m = job.modelName { Text(m).font(.ody(10)).foregroundStyle(p.muted).lineLimit(1) }
            TimelineView(.periodic(from: .now, by: 1)) { _ in
                Text(ResearchStore.elapsed(job.elapsed)).font(.ody(10)).foregroundStyle(p.muted).monospacedDigit()
            }
            OdyIconButton(symbol: synapseMinimized ? "chevron.down" : "chevron.up",
                          label: synapseMinimized ? "Show visualization" : "Minimize visualization") {
                withAnimation(Motion.fast) { synapseMinimized.toggle() }
            }
            OdyIconButton(symbol: "xmark", label: "Cancel research", action: cancel)
        }
        Text(ResearchStore.phase(job.progress, maxRounds: job.options.maxRounds)).font(.ody(11)).foregroundStyle(p.accent)
        if !synapseMinimized {
            SynapseView(graph: job.synapse, query: job.query, status: Self.synapseStatus(job.progress), startedAt: job.startedAt)
        }
        // Auto rounds: the bar assumes a cap of 8 (panel.js barCap).
        let cap = Double(job.options.maxRounds > 0 ? job.options.maxRounds : 8)
        ProgressView(value: min(1, Double(job.progress.round ?? 0) / cap))
            .progressViewStyle(.linear).tint(p.accent)
            .accessibilityLabel("Research progress")
    }

    @ViewBuilder private var done: some View {
        let p = theme.palette
        let count = job.sourceCount ?? 0
        Button(action: open) {
            VStack(alignment: .leading, spacing: 6) {
                header {
                    if count == 0 { badge("no results", failed: true) } else if job.category.isEmpty { badge("standard") }
                }
                Text("\(ResearchStore.elapsed(job.elapsed)) -- \(count) sources").font(.ody(10)).foregroundStyle(p.muted)
                if count == 0 {
                    Text("Couldn't extract anything — try rephrasing the question, or switch the search engine in Settings.")
                        .font(.ody(10)).foregroundStyle(p.muted)
                }
            }
            .contentShape(.rect)
        }
        .buttonStyle(.plain)
        HStack(spacing: 6) {
            if let t = job.thumbnail, t.hasPrefix("https://"), let url = URL(string: t) {
                AsyncImage(url: url) { $0.resizable().scaledToFill() } placeholder: { p.tint(5) }
                    .frame(width: 40, height: 26).clipShape(.rect(cornerRadius: 4)).accessibilityHidden(true)
            }
            action("Report", "doc.text", open)
            OdyIconButton(symbol: "xmark", label: "Clear from list", action: dismiss)
        }
    }

    @ViewBuilder private var failed: some View {
        let p = theme.palette
        header { Text(job.status.rawValue).font(.ody(10)).foregroundStyle(p.muted) }
        if let e = job.errorMessage { Text(e).font(.ody(11)).foregroundStyle(.red).textSelection(.enabled) }
        HStack(spacing: 6) {
            action("Retry", "arrow.clockwise", retry)
            action("Edit", "pencil", edit)
            OdyIconButton(symbol: "xmark", label: "Dismiss", action: dismiss)
        }
    }

    /// researchSynapse.js setPhase labels.
    static func synapseStatus(_ p: ResearchProgress) -> String {
        let labels = ["probing": "verifying model", "planning": "planning strategy", "searching": "searching",
                      "reading": "reading sources", "analyzing": "analyzing findings", "writing": "writing report", "error": "error"]
        guard let phase = p.phase else { return "starting…" }
        if phase == "searching", let q = p.queries { return "searching · \(q) queries" }
        if phase == "reading", let t = p.title { return "reading: " + (t.count > 32 ? String(t.prefix(31)) + "…" : t) }
        if phase == "analyzing", let f = p.totalFindings, f > 0 { return "analyzing findings · \(f) findings" }
        return labels[phase] ?? phase
    }
}
