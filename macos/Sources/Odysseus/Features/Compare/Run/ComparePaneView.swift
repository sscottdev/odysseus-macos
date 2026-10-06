import OdysseusKit
import SwiftUI

/// Web .compare-grid: up to 4 columns, rows share the height; one pane fills it when expanded.
struct ComparePaneGrid: View {
    let run: CompareRun
    let remove: (UUID) -> Void
    /// Pane model swap from its title (web panes.js:544-656): the slot changes, the pane restarts.
    let swap: (UUID, CompareSlot) -> Void

    var body: some View {
        let shown = run.expandedID.map { id in run.panes.indices.filter { run.panes[$0].id == id } }
            ?? Array(run.panes.indices)
        let cols = max(1, min(shown.count, 4))
        VStack(spacing: 4) {
            ForEach(Array(stride(from: 0, to: shown.count, by: cols)), id: \.self) { row in
                HStack(spacing: 4) {
                    ForEach(shown[row..<min(row + cols, shown.count)], id: \.self) { i in
                        ComparePaneView(run: run, index: i, remove: remove, swap: swap)
                            .frame(maxWidth: .infinity, maxHeight: .infinity)
                    }
                }
            }
        }
        .padding(4)
        .animation(Motion.spring, value: run.panes.map(\.id))
    }
}

/// Web .compare-pane: header (title, timer, badge, actions), chat history, vote footer.
struct ComparePaneView: View {
    @Environment(ThemeStore.self) private var theme
    let run: CompareRun
    let index: Int
    let remove: (UUID) -> Void
    let swap: (UUID, CompareSlot) -> Void

    private var pane: CompareRun.Pane { run.panes[index] }

    var body: some View {
        let p = theme.palette
        let isWinner = run.verdict == .winner(pane.id)
        let isLoser = { if case .winner = run.verdict { !isWinner } else { false } }()
        VStack(spacing: 0) {
            header
                .background(isWinner ? p.accent.opacity(0.12) : p.tint(4))
                .opacity(isLoser ? 0.5 : 1)
            Rectangle().fill(p.border).frame(height: 1)
            if pane.previewing, let html = pane.html {
                HTMLPreview(html: html).frame(maxHeight: .infinity)
            } else {
                history
            }
            footer
        }
        .background(p.bg)
        .clipShape(.rect(cornerRadius: 6))
        .overlay(RoundedRectangle(cornerRadius: 6).stroke(isWinner ? p.accent.opacity(0.6) : p.border))
        // Sequential rounds dim every pane but the one streaming (web: opacity 0.35).
        .opacity(!run.parallel && run.isStreaming && pane.status == .waiting ? 0.35 : 1)
        .animation(Motion.fast, value: pane.status)
    }

    private var header: some View {
        let p = theme.palette
        return HStack(spacing: 6) {
            if run.verdict == .winner(pane.id) {
                Image(systemName: "star.fill").font(.system(size: 9)).foregroundStyle(p.accent)
            } else if run.verdict == .tie {
                Text("=").foregroundStyle(p.muted)
            }
            titleMenu
            if run.verdict == .winner(pane.id) {
                Text("WINNER!").font(.ody(9, .bold)).tracking(1).foregroundStyle(p.accent).fixedSize()
            }
            PaneTimer(pane: pane)
            if let grade = pane.grade {
                Text(grade ? "✓" : "✗").font(.ody(11, .bold)).foregroundStyle(grade ? Color.green : p.accent)
                    .help(grade ? "Response contains the expected answer" : "Expected answer not found in response")
                    .accessibilityLabel(grade ? "Passed" : "Failed")
            }
            badge
            Spacer(minLength: 4)
            actions
        }
        .padding(.horizontal, 8).frame(height: 30)
    }

    /// The pane title; outside a round it's a menu to swap this pane's model (or provider).
    @ViewBuilder private var titleMenu: some View {
        let p = theme.palette
        let label = Text(run.title(index))
            .font(.ody(11, .semibold)).lineLimit(1).truncationMode(.middle)
            .foregroundStyle(run.verdict == .winner(pane.id) ? p.accent : p.fg)
            .contentTransition(.opacity)
        if run.isStreaming {
            label.layoutPriority(1).help(run.namesHidden ? "Hidden until you vote or reveal" : pane.slot.model)
        } else {
            Menu {
                if run.mode == .search {
                    ForEach(run.providers) { prov in
                        Button(prov.label + (prov.available == false ? " (not configured)" : "")) {
                            var s = pane.slot; s.provider = prov.id; swap(pane.id, s)
                        }
                        .disabled(prov.available == false)
                    }
                } else {
                    ForEach(CompareCandidate.list(run.endpoints)) { c in
                        let current = !run.namesHidden && c.endpointID == pane.slot.endpointID && c.model == pane.slot.model
                        Button((current ? "✓ " : "") + c.label) {
                            var s = pane.slot; s.endpointID = c.endpointID; s.model = c.model; swap(pane.id, s)
                        }
                    }
                }
            } label: {
                HStack(spacing: 3) {
                    label
                    Image(systemName: "chevron.down").font(.system(size: 7, weight: .bold)).foregroundStyle(p.muted)
                }
            }
            .menuStyle(.button).buttonStyle(.plain).menuIndicator(.hidden).fixedSize(horizontal: false, vertical: true)
            .layoutPriority(1)
            .help(run.namesHidden ? "Swap this pane's model (names stay hidden)" : "\(pane.slot.model) — click to swap")
            .accessibilityLabel("Swap model for \(run.title(index))")
        }
    }

    @ViewBuilder private var badge: some View {
        let p = theme.palette
        switch pane.status {
        case .failed: Text("Failed").font(.ody(10, .semibold)).foregroundStyle(p.accent)
        case .timedOut: Text("Timeout").font(.ody(10, .semibold)).foregroundStyle(p.accent)
        default: EmptyView()
        }
    }

    private var actions: some View {
        HStack(spacing: 0) {
            if pane.running {
                OdyIconButton(symbol: "stop.fill", label: "Stop \(run.title(index))") { run.stop(pane.id) }
            }
            if pane.html != nil, !pane.running {
                OdyIconButton(symbol: pane.previewing ? "chevron.left.forwardslash.chevron.right" : "play.rectangle",
                              label: pane.previewing ? "Show code" : "Run preview", tinted: pane.previewing) {
                    run.togglePreview(pane.id)
                }
            }
            if pane.lastResponse != nil || pane.search != nil, !pane.running {
                OdyIconButton(symbol: "arrow.clockwise", label: "Re-roll") { run.reroll(pane.id) }
                OdyIconButton(symbol: "doc.on.doc", label: "Copy response") { run.copy(pane.id) }
            }
            let expanded = run.expandedID == pane.id
            OdyIconButton(symbol: expanded ? "arrow.down.right.and.arrow.up.left" : "arrow.up.left.and.arrow.down.right",
                          label: expanded ? "Collapse" : "Expand") {
                withAnimation(Motion.spring) { run.expandedID = expanded ? nil : pane.id }
            }
            if !run.isStreaming {
                OdyIconButton(symbol: "xmark", label: "Remove pane") { remove(pane.id) }
            }
        }
        .controlSize(.small)
    }

    private var history: some View {
        ScrollViewReader { proxy in
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 8) {
                    ForEach(pane.messages) { message in
                        PaneMessage(run: run, index: index, message: message).id(message.id)
                        if message.role == .user, message.id == pane.messages.last(where: { $0.role == .user })?.id,
                           let search = pane.search, !search.results.isEmpty {
                            SearchResultsBlock(reply: search)
                        }
                    }
                    if let metrics = pane.metrics.flatMap(CompareRun.metricsLabel) {
                        MetricsLine(text: metrics, fastest: pane.fastest)
                    } else if pane.fastest {
                        MetricsLine(text: "", fastest: true)
                    }
                    if pane.status == .timedOut { timeoutNotice }
                }
                .padding(10)
            }
            .defaultScrollAnchor(.bottom)
            .onChange(of: pane.messages.last?.text) {
                if let id = pane.messages.last?.id { proxy.scrollTo(id, anchor: .bottom) }
            }
        }
        .frame(maxHeight: .infinity)
    }

    private var timeoutNotice: some View {
        let p = theme.palette
        let limit = max(pane.timeoutUsed, run.timeout)
        return HStack(spacing: 8) {
            Text("Timed out after \(limit)s\(pane.lastResponse == nil ? "" : " — response may be incomplete")")
                .font(.ody(10)).italic().foregroundStyle(p.accent)
            OdyButton("Retry +\(limit)s") { run.reroll(pane.id, timeout: limit * 2) }
        }
    }

    private var footer: some View {
        let p = theme.palette
        let enabled = !run.lastPrompt.isEmpty && run.verdict == nil
        return VStack(spacing: 0) {
            Rectangle().fill(p.border.opacity(0.6)).frame(height: 1)
            Button { run.vote(pane.id) } label: {
                HStack(spacing: 4) {
                    Image(systemName: "checkmark").font(.system(size: 10, weight: .semibold))
                    Text("Vote " + (run.namesHidden ? CompareRun.slotLabel(index, parallel: run.parallel) : run.names[index]))
                        .lineLimit(1).truncationMode(.middle)
                }
                .font(.ody(12, .medium))
                .frame(maxWidth: .infinity).padding(.vertical, 6)
                .background(p.bg, in: .rect(cornerRadius: 6))
                .overlay(RoundedRectangle(cornerRadius: 6).stroke(p.border))
                .contentShape(.rect)
            }
            .buttonStyle(.plain)
            .disabled(!enabled)
            .opacity(enabled ? 1 : 0.4)
            .padding(.horizontal, 8).padding(.vertical, 6)
            .background(p.tint(3))
        }
    }
}

/// Web .pane-timer: ticks while the pane streams, then holds the total.
private struct PaneTimer: View {
    @Environment(ThemeStore.self) private var theme
    let pane: CompareRun.Pane

    var body: some View {
        Group {
            if pane.status == .streaming, let start = pane.startedAt {
                TimelineView(.periodic(from: .now, by: 0.1)) { context in
                    Text(CompareRun.formatMs(context.date.timeIntervalSince(start) * 1000))
                }
            } else if let elapsed = pane.elapsed {
                Text(CompareRun.formatMs(elapsed * 1000))
            }
        }
        .font(.ody(10)).monospacedDigit().foregroundStyle(theme.palette.fg.opacity(0.45)).fixedSize()
    }
}

private struct MetricsLine: View {
    @Environment(ThemeStore.self) private var theme
    let text: String
    let fastest: Bool

    var body: some View {
        let badge = Text(fastest ? (text.isEmpty ? "" : " · ") + "Fastest" : "")
            .fontWeight(.semibold).foregroundStyle(theme.palette.accent)
        Text("\(Text(text).foregroundStyle(theme.palette.muted))\(badge)")
            .font(.ody(10))
        .frame(maxWidth: .infinity, alignment: .leading)
    }
}

/// One turn in a pane, with the chat bubbles' look (ChatView.MessageView) at pane width.
private struct PaneMessage: View {
    @Environment(ThemeStore.self) private var theme
    let run: CompareRun
    let index: Int
    let message: ChatMessage

    var body: some View {
        let p = theme.palette
        let user = message.role == .user
        let pane = run.panes[index]
        let isLast = message.id == pane.messages.last?.id
        HStack {
            if user { Spacer(minLength: 24) }
            VStack(alignment: .leading, spacing: 6) {
                if !user {
                    HStack(spacing: 6) {
                        Circle().fill(p.accent).frame(width: 7, height: 7)
                        Text(run.namesHidden ? "AI" : run.names[index]).font(.ody(10, .semibold)).lineLimit(1)
                    }
                }
                if !message.thinking.isEmpty { ThinkingSection(text: message.thinking, time: nil, live: isLast && pane.running) }
                if !message.tools.isEmpty { ToolTimeline(tools: message.tools) }
                if user {
                    Text(message.text).font(.ody(12)).textSelection(.enabled)
                } else if !message.text.isEmpty {
                    MarkdownView(message.text).font(.ody(12))
                } else if isLast, message.error == nil, message.tools.isEmpty {
                    placeholder(pane)
                }
                if let ask = message.ask, isLast { askCard(ask, pane: pane) }
                if let error = message.error {
                    Text("Error: " + error).font(.ody(11)).foregroundStyle(p.accent).textSelection(.enabled)
                }
            }
            .padding(.horizontal, 10).padding(.vertical, 8)
            .frame(maxWidth: user ? nil : .infinity, alignment: .leading)
            .background(user ? p.userBubbleBg : p.aiBubbleBg, in: bubble(user))
            .overlay(bubble(user).stroke(p.border))
            if !user { Spacer(minLength: 0) }
        }
    }

    @ViewBuilder private func placeholder(_ pane: CompareRun.Pane) -> some View {
        let p = theme.palette
        switch pane.status {
        case .waiting where !run.parallel && index > 0:
            Text("Waiting for Model \(CompareRun.slotLabel(index - 1, parallel: false))…").font(.ody(11)).foregroundStyle(p.muted)
        case .waiting, .streaming: ThinkingDots()
        case .stopped: Text("Stopped").font(.ody(11)).italic().foregroundStyle(p.muted)
        default: EmptyView()
        }
    }

    private func askCard(_ ask: ChatEvent.AskUser, pane: CompareRun.Pane) -> some View {
        let p = theme.palette
        return VStack(alignment: .leading, spacing: 8) {
            Text(ask.question).font(.ody(11, .semibold))
            if let detail = ask.description { Text(detail).font(.ody(10)).foregroundStyle(p.muted) }
            HStack {
                ForEach(Array(ask.options.enumerated()), id: \.offset) { i, option in
                    OdyButton(option.label, prominent: i == 0) { run.answer(pane.id, ask: ask, option: option) }
                }
            }
            .disabled(pane.running)
        }
        .padding(8)
        .background(p.accent.opacity(0.08), in: .rect(cornerRadius: 8))
        .overlay(RoundedRectangle(cornerRadius: 8).stroke(p.accent.opacity(0.35)))
    }

    private func bubble(_ user: Bool) -> UnevenRoundedRectangle {
        UnevenRoundedRectangle(topLeadingRadius: 14, bottomLeadingRadius: user ? 14 : 0,
                               bottomTrailingRadius: user ? 0 : 14, topTrailingRadius: 14)
    }
}

/// A Search pane's provider results (web stream.js:188-219): cards plus "N results | Xs".
private struct SearchResultsBlock: View {
    @Environment(ThemeStore.self) private var theme
    let reply: ProviderSearchReply

    var body: some View {
        let p = theme.palette
        VStack(alignment: .leading, spacing: 6) {
            ForEach(reply.results) { r in
                VStack(alignment: .leading, spacing: 2) {
                    if let url = r.url.flatMap(URL.init(string:)) {
                        Link(destination: url) {
                            Text(r.title ?? r.url ?? "").font(.ody(11, .semibold)).foregroundStyle(p.accent).lineLimit(2)
                        }
                        .help(r.url ?? "")
                    } else {
                        Text(r.title ?? "").font(.ody(11, .semibold)).lineLimit(2)
                    }
                    if let snippet = r.snippet, !snippet.isEmpty {
                        Text(snippet).font(.ody(10)).foregroundStyle(p.fg.opacity(0.75)).lineLimit(3)
                    }
                    if let host = r.url.flatMap(URL.init(string:))?.host() {
                        Text(host).font(.ody(9)).foregroundStyle(p.muted)
                    }
                }
                .padding(8)
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(p.tint(4), in: .rect(cornerRadius: 6))
                .overlay(RoundedRectangle(cornerRadius: 6).stroke(p.border.opacity(0.6)))
            }
            Text("\(reply.results.count) results" + (reply.time.map { String(format: " | %.2fs", $0) } ?? ""))
                .font(.ody(10)).foregroundStyle(p.muted)
        }
    }
}
