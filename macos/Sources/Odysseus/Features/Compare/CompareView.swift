import OdysseusKit
import SwiftUI

/// Compare (web: static/js/compare/index.js): pick models, send one prompt to up to
/// eight panes at once, vote A/B blind, and keep score.
struct CompareView: View {
    @Environment(ThemeStore.self) private var theme
    let model: AppModel
    @State private var selection: [CompareSlot] = []
    @State private var run: CompareRun
    @State private var showSelector = true
    @State private var showScoreboard = false
    @State private var prompt = ""
    @FocusState private var focused: Bool

    init(model: AppModel) {
        self.model = model
        _run = State(initialValue: CompareRun(client: model.client))
    }

    var body: some View {
        FeatureScreen(Feature.compare.title, symbol: Feature.compare.symbol) { toolbar } content: {
            // A side column, not `.inspector`: the inspector adds a window toolbar band that
            // pushed this screen's header ~32pt below every other screen (PARITY.md defect 1).
            HStack(spacing: 0) {
                VStack(spacing: 0) {
                    statusBar
                    if showSelector || run.panes.isEmpty {
                        CompareModelSelector(model: model, selection: $selection, mode: run.mode, providers: run.providers,
                                             maxRowsHeight: run.panes.isEmpty ? .infinity : 280)
                            .frame(maxHeight: run.panes.isEmpty ? .infinity : nil, alignment: .top)
                        Rectangle().fill(theme.palette.tint(8)).frame(height: 1)
                    }
                    if !run.panes.isEmpty {
                        ComparePaneGrid(run: run, remove: { id in selection.removeAll { $0.id == id } }, swap: swap)
                        voteBar
                    }
                    composer.padding(.horizontal, 16).padding(.vertical, 10)
                }
                if showScoreboard {
                    Rectangle().fill(theme.palette.border).frame(width: 1)
                    CompareScoreboardView(model: model).frame(width: 340)
                        .transition(.move(edge: .trailing))
                }
            }
        }
        .task {
            run.providers = (try? await model.client.searchProviders()) ?? []
            fillProviders()
        }
        .onChange(of: run.mode) { fillProviders() }
        .onChange(of: selection, initial: true) {
            run.endpoints = model.endpoints
            run.sync(selection)
        }
        .onChange(of: model.endpoints.count) { run.endpoints = model.endpoints }
        .onDisappear { run.teardown() }
    }

    // MARK: Toolbar (web: compare header bar + selector toggles)

    private var toolbar: some View {
        @Bindable var run = run
        let busy = run.isStreaming
        return HStack(spacing: 2) {
            Menu {
                Picker("Mode", selection: $run.mode) {
                    Text("Chat").tag(CompareMode.chat)
                    Text("Agent").tag(CompareMode.agent)
                    Text("Search").tag(CompareMode.search)
                    Text("Research").tag(CompareMode.research)
                }
                Picker("Idle timeout", selection: $run.timeout) {
                    ForEach([60, 120, 300, 600], id: \.self) { Text("\($0)s timeout").tag($0) }
                }
            } label: {
                Text(run.mode.rawValue.capitalized).font(.ody(11, .semibold))
            }
            .menuStyle(.button).buttonStyle(.plain).fixedSize().disabled(busy)
            .accessibilityLabel("Compare mode and timeout")
            .padding(.trailing, 6)

            if run.mode == .chat {
                OdyIconButton(symbol: "globe", label: run.preSearch ? "Web pre-search on" : "Web pre-search off",
                              tinted: run.preSearch) { run.preSearch.toggle() }
                    .help("Search the web once and give every model the results")
                    .disabled(busy)
            }
            OdyIconButton(symbol: run.blind ? "eye.slash" : "eye", label: run.blind ? "Blind A/B on" : "Blind A/B off",
                          tinted: run.blind) { run.blind.toggle() }
                .disabled(busy)
            OdyIconButton(symbol: run.parallel ? "rectangle.split.3x1" : "list.number",
                          label: run.parallel ? "Run in parallel" : "Run one at a time") { run.parallel.toggle() }
                .disabled(busy)
            if run.hasUnprobed, !run.panes.isEmpty {
                OdyIconButton(symbol: run.probing ? "ellipsis" : "checkmark.seal", label: "Probe unverified models") {
                    Task { await run.probe() }
                }
                .disabled(busy || run.probing)
            }
            OdyIconButton(symbol: "dice", label: "Shuffle pane positions") { withAnimation(Motion.spring) { run.shuffle() } }
                .disabled(busy || run.panes.count < 2)
            Menu {
                Button("Copy as Markdown") { CompareExport.copyMarkdown(run) }
                Button("Save .md…") { CompareExport.saveMarkdown(run) }
                Button("Print / Save PDF…") { CompareExport.print(run) }
            } label: {
                Image(systemName: "square.and.arrow.up").font(.system(size: 12, weight: .medium))
            }
            .menuStyle(.button).buttonStyle(.plain).menuIndicator(.hidden).fixedSize()
            .frame(width: 26, height: 26)
            .help("Export").accessibilityLabel("Export")
            .disabled(run.panes.isEmpty)
            OdyIconButton(symbol: "slider.horizontal.3", label: showSelector ? "Hide models" : "Choose models",
                          tinted: showSelector) { withAnimation(Motion.fast) { showSelector.toggle() } }
            OdyIconButton(symbol: "trophy", label: "Scoreboard", tinted: showScoreboard) {
                withAnimation(Motion.fast) { showScoreboard.toggle() }
            }
        }
    }

    /// Web .compare-header-label plus the toast line.
    private var statusBar: some View {
        let p = theme.palette
        let what = ["chat": "models", "agent": "agents", "search": "search providers", "research": "research models"][run.mode.rawValue] ?? "models"
        return HStack(spacing: 8) {
            Text("Comparing \(run.panes.count) \(what)\(run.blind ? " (blind)" : "") · \(run.parallel ? "parallel" : "sequential") · \(run.timeout)s timeout\(run.mode == .chat && run.preSearch ? " · web pre-search" : "")")
                .lineLimit(1)
            Spacer()
            if let notice = run.notice {
                Text(notice).foregroundStyle(p.accent).lineLimit(1).transition(.opacity)
            }
        }
        .font(.ody(10)).foregroundStyle(p.fg.opacity(0.8))
        .padding(.horizontal, 12).frame(height: 24)
        .animation(Motion.fast, value: run.notice)
    }

    // MARK: Vote bar (web: vote.js buildVoteBar)

    private var voteBar: some View {
        let canVote = !run.lastPrompt.isEmpty && run.verdict == nil
        return HStack(spacing: 8) {
            OdyButton("Score") { withAnimation(Motion.fast) { showScoreboard = true } }
            OdyButton("Tie") { run.vote(nil) }.disabled(!canVote).opacity(canVote ? 1 : 0.4)
            if run.namesHidden {
                OdyButton("Reveal") { withAnimation(Motion.fast) { run.reveal() } }
                    .disabled(run.lastPrompt.isEmpty).opacity(run.lastPrompt.isEmpty ? 0.4 : 1)
            }
            OdyButton("Reset") { run.reset() }
        }
        .frame(maxWidth: .infinity).padding(8)
        .overlay(alignment: .top) { Rectangle().fill(theme.palette.border).frame(height: 1) }
    }

    // MARK: Composer (web: .chat-input-bar during compare)

    private var composer: some View {
        let canSend = !run.panes.isEmpty && !prompt.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        return VStack(alignment: .leading, spacing: 6) {
            if let expected = run.expected { expectedChip(expected) }
            composerField(canSend: canSend)
        }
        .frame(maxWidth: 800)
        .frame(maxWidth: .infinity)
    }

    /// Web "Expected: X ×" chip; stays across rounds until dismissed (index.js _showExpectedAnswer).
    private func expectedChip(_ expected: String) -> some View {
        let p = theme.palette
        return HStack(spacing: 6) {
            Text("Expected: \(expected)").font(.ody(10)).lineLimit(1)
            Button { run.expected = nil } label: { Image(systemName: "xmark").font(.system(size: 8, weight: .bold)) }
                .buttonStyle(.plain).accessibilityLabel("Clear expected answer")
        }
        .foregroundStyle(p.accent)
        .padding(.horizontal, 8).padding(.vertical, 3)
        .background(p.accent.opacity(0.1), in: .capsule)
        .help("Finished panes are graded ✓/✗ against this answer")
    }

    /// Preset benchmark prompts for the current type (index.js:1220-1395); hidden while typing.
    private var evalMenu: some View {
        let list = CompareEval.prompts(for: run.mode)
        let groups = list.reduce(into: [(String, [CompareEvalPrompt])]()) { out, p in
            if let i = out.firstIndex(where: { $0.0 == p.group }) { out[i].1.append(p) } else { out.append((p.group, [p])) }
        }
        return Menu {
            ForEach(groups, id: \.0) { group, items in
                Section(group) {
                    ForEach(items) { item in
                        Button(item.label + (item.answer == nil ? "" : " ✓")) {
                            prompt = item.prompt
                            run.expected = item.answer
                            focused = true
                        }
                    }
                }
            }
        } label: {
            Image(systemName: "list.bullet.clipboard").font(.system(size: 13)).foregroundStyle(theme.palette.muted)
        }
        .menuStyle(.button).buttonStyle(.plain).menuIndicator(.hidden).fixedSize()
        .padding(.bottom, 6)
        .help(["agent": "Agent prompts", "search": "Search prompts", "research": "Research prompts"][run.mode.rawValue] ?? "Chat prompts")
        .accessibilityLabel("Eval prompts")
    }

    private func composerField(canSend: Bool) -> some View {
        let p = theme.palette
        return HStack(alignment: .bottom, spacing: 10) {
            if prompt.isEmpty { evalMenu }
            TextField(run.panes.isEmpty ? "Choose models to compare…" : "Enter prompt for all models…",
                      text: $prompt, axis: .vertical)
                .textFieldStyle(.plain).font(.ody(13)).lineLimit(1...8)
                .focused($focused)
                .onSubmit(submit)
                .onKeyPress(.return, phases: .down) { press in
                    guard press.modifiers.contains(.shift) else { return .ignored }
                    prompt += "\n"
                    return .handled
                }
                .accessibilityLabel("Prompt for all models")
                .padding(.vertical, 7)
            CompareSendButton(streaming: run.isStreaming, enabled: canSend || run.isStreaming) {
                run.isStreaming ? run.stopAll() : submit()
            }
            .help(run.isStreaming ? "Stop all models" : "Send to all models")
        }
        .padding(.horizontal, 12).padding(.vertical, 8)
        .background(p.inputBg, in: .rect(cornerRadius: 16))
        .overlay(RoundedRectangle(cornerRadius: 16).stroke(p.border))
        .onAppear { focused = true }
    }

    /// Pane title swap: change that slot only; `sync` restarts its pane on a fresh session.
    private func swap(_ id: UUID, _ slot: CompareSlot) {
        guard let j = selection.firstIndex(where: { $0.id == id }) else { return }
        selection[j] = slot
    }

    /// Search mode needs a provider on every slot: default to the first configured one.
    private func fillProviders() {
        guard run.mode == .search,
              let first = run.providers.first(where: { $0.available != false }) ?? run.providers.first else { return }
        for i in selection.indices where selection[i].provider.isEmpty { selection[i].provider = first.id }
    }

    private func submit() {
        guard !run.isStreaming, !run.panes.isEmpty else { return }
        run.send(prompt)
        prompt = ""
        showSelector = false
    }
}
