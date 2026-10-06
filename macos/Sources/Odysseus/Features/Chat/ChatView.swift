import AppKit
import OdysseusKit
import SwiftUI

struct ChatView: View {
    @Environment(ThemeStore.self) private var theme
    let model: AppModel
    @State private var dropping = false
    @State private var atBottom = true
    @AppStorage(UIVisibility.key) private var visData = Data()

    var body: some View {
        let p = theme.palette
        let vis = SidebarView.visibility(visData)
        let fullWidth = vis("chat-fullwidth")
        VStack(spacing: 0) {
            if vis("chat-meta") { ChatHeader(model: model) }

            if model.messages.isEmpty {
                Spacer()
                VStack(spacing: 10) {
                    BrandMark()
                    if vis("welcome-text") {
                        Text(model.chat.research ? "Deep Research" : "New chat ready.").font(.ody(13)).foregroundStyle(p.muted)
                    }
                }
                Spacer()
            } else {
                ScrollViewReader { proxy in
                    ScrollView {
                        LazyVStack(spacing: 0) {
                            if model.hasMoreBefore {
                                Button("Load earlier messages") { Task { await model.loadOlder() } }
                                    .buttonStyle(.plain).font(.ody(11)).foregroundStyle(p.accent).padding(8)
                            }
                            ForEach(model.messages) { message in
                                let last = message.id == model.messages.last?.id
                                MessageView(message: message, model: model, isLast: last,
                                            streaming: last && model.isStreaming)
                                    .equatable()
                                    .id(message.id)
                            }
                            Color.clear.frame(height: 1).id("bottom")
                        }
                        .frame(maxWidth: fullWidth ? .infinity : 860)
                        .padding(.horizontal, fullWidth ? 12 : 24).padding(.vertical, 8)
                        .frame(maxWidth: .infinity)
                    }
                    .defaultScrollAnchor(.bottom, for: .initialOffset)
                    .environment(\.chatLook, ChatLook(vis))
                    // Follow the stream only while the reader is at the bottom (chat.js isNearBottom).
                    .onScrollGeometryChange(for: Bool.self) { g in
                        g.contentOffset.y + g.containerSize.height >= g.contentSize.height - ChatScroll.nearBottom
                    } action: { _, near in atBottom = near }
                    .onChange(of: model.messages.last?.text.count) {
                        if model.isStreaming, atBottom { proxy.scrollTo("bottom", anchor: .bottom) }
                    }
                    .onChange(of: model.messages.count) { old, new in
                        // Your own new turn always scrolls; a page of older history never does.
                        if atBottom || (new > old && model.messages.last?.role == .assistant && model.isStreaming) {
                            proxy.scrollTo("bottom", anchor: .bottom)
                        }
                    }
                    .overlay(alignment: .bottomTrailing) {
                        if !atBottom {
                            Button { withAnimation(Motion.fast) { proxy.scrollTo("bottom", anchor: .bottom) } } label: {
                                Image(systemName: "arrow.down").font(.system(size: 12, weight: .semibold))
                                    .foregroundStyle(model.isStreaming ? p.accent : p.fg)
                                    .frame(width: 30, height: 30)
                                    .background(p.panel, in: Circle())
                                    .overlay(Circle().stroke(p.border))
                            }
                            .buttonStyle(.plain).padding(16)
                            .help("Scroll to bottom").accessibilityLabel("Scroll to bottom")
                            .transition(.opacity)
                        }
                    }
                    .animation(Motion.fast, value: atBottom)
                }
            }

            if !model.queued.isEmpty { QueuedStrip(model: model) }
            Composer(model: model)
                .padding(.horizontal, 24).padding(.bottom, 20).padding(.top, 8)
        }
        .overlay(alignment: .top) {
            if let toast = model.toast {
                Text(toast).font(.ody(11)).padding(.horizontal, 12).padding(.vertical, 7)
                    .background(p.panel, in: .rect(cornerRadius: 8))
                    .overlay(RoundedRectangle(cornerRadius: 8).stroke(p.border))
                    .padding(.top, 46)
                    .transition(.move(edge: .top).combined(with: .opacity))
            }
        }
        .animation(Motion.fast, value: model.toast)
        .overlay {
            if dropping {
                RoundedRectangle(cornerRadius: 12).stroke(p.accent, style: StrokeStyle(lineWidth: 2, dash: [6, 4]))
                    .background(p.accent.opacity(0.06), in: .rect(cornerRadius: 12))
                    .overlay(Text("Drop files to attach").font(.ody(13, .semibold)).foregroundStyle(p.accent))
                    .padding(12).allowsHitTesting(false)
            }
        }
        .dropDestination(for: URL.self) { urls, _ in
            model.addFiles(urls.filter(\.isFileURL))
            if !urls.isEmpty { model.notify("Added \(urls.count) file\(urls.count == 1 ? "" : "s") to chat") }
            return true
        } isTargeted: { dropping = $0 }
        .environment(\.chatClient, model.client)
        .task { await model.chat.loadFlags(model.client) }
        // The agent's ui_control theme changes (chatStream.js:95-136).
        .onChange(of: model.chat.themeRequest) { _, request in
            switch request {
            case let .select(name)?: theme.select(name)
            case let .create(name, colors)?: try? theme.saveCustom(named: name, colors: colors)
            case nil: return
            }
            model.chat.themeRequest = nil
        }
        // In-text entity links (#session-…, #note-…) open inside the app (chatRenderer.js:1331-1424).
        .environment(\.openURL, OpenURLAction { url in
            guard url.scheme == nil || url.absoluteString.hasPrefix("#"), let frag = url.fragment ?? Optional(url.absoluteString) else {
                return .systemAction
            }
            let f = frag.hasPrefix("#") ? String(frag.dropFirst()) : frag
            if f.hasPrefix("session-") { Task { await model.open(String(f.dropFirst(8))) } }
            else if f.hasPrefix("note-") { model.feature = .notes }
            else if f.hasPrefix("document-") { model.feature = .library }
            else if f.hasPrefix("image-") { model.feature = .gallery }
            else if f.hasPrefix("email-") { model.feature = .email }
            else if f.hasPrefix("event-") { model.feature = .calendar }
            else if f.hasPrefix("task-") { model.feature = .tasks }
            else if f.hasPrefix("research-") { model.feature = .research }
            else if f.count == 36 { Task { await model.open(f) } }
            return .handled
        })
    }
}

/// Title row with the context ring (web: #chat-context-pill, chat.js:169-285).
struct ChatHeader: View {
    @Environment(ThemeStore.self) private var theme
    let model: AppModel
    @State private var showContext = false

    var body: some View {
        let p = theme.palette
        ZStack {
            Text(model.selectedSession?.name.flatMap { $0.isEmpty ? nil : $0 } ?? "Odysseus Chat")
                .font(.ody(12)).foregroundStyle(p.fg.opacity(0.85)).lineLimit(1)
                .padding(.horizontal, 80)
            HStack {
                Spacer()
                if let ctx = model.context, let pct = ctx.contextPercent, pct > 0 {
                    Button { showContext.toggle() } label: {
                        HStack(spacing: 5) {
                            ContextRing(percent: pct).frame(width: 14, height: 14)
                            Text("\(Int(pct))%").font(.ody(10)).foregroundStyle(p.muted)
                        }
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel("Context \(Int(pct)) percent used")
                    .popover(isPresented: $showContext) { ContextPopover(model: model, ctx: ctx) }
                }
            }
            .padding(.horizontal, 20)
        }
        .frame(height: 40)
    }
}

struct ContextRing: View {
    @Environment(ThemeStore.self) private var theme
    let percent: Double

    var body: some View {
        let p = theme.palette
        ZStack {
            Circle().stroke(p.tint(15), lineWidth: 2)
            Circle().trim(from: 0, to: min(1, percent / 100))
                .stroke(percent >= 85 ? p.accent : percent >= 70 ? p.accent.opacity(0.7) : p.fg.opacity(0.7),
                        style: StrokeStyle(lineWidth: 2, lineCap: .round))
                .rotationEffect(.degrees(-90))
        }
    }
}

struct ContextPopover: View {
    @Environment(ThemeStore.self) private var theme
    let model: AppModel
    let ctx: ContextInfo

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            SectionHeader("Context window")
            ProgressView(value: min(1, (ctx.contextPercent ?? 0) / 100)).tint(theme.palette.accent)
            stat("Used", "\(ctx.usedTokens ?? 0) / \(ctx.contextLength ?? 0) tokens")
            stat("Usage", "\(Int(ctx.contextPercent ?? 0))%")
            if let m = ctx.model { stat("Model", m) }
            if let n = ctx.messages { stat("Messages", "\(n)") }
            if ctx.canCompact == true {
                OdyButton("Compact context", prominent: true) { Task { await model.compact() } }
            }
        }
        .padding(14).frame(width: 260).font(.ody(11))
    }

    private func stat(_ k: String, _ v: String) -> some View {
        HStack { Text(k).foregroundStyle(theme.palette.muted); Spacer(); Text(v).lineLimit(1) }
    }
}

struct QueuedStrip: View {
    @Environment(ThemeStore.self) private var theme
    let model: AppModel

    var body: some View {
        HStack(spacing: 6) {
            ForEach(Array(model.queued.enumerated()), id: \.offset) { i, q in
                HStack(spacing: 4) {
                    Text("Queued").font(.ody(9, .semibold)).foregroundStyle(theme.palette.accent)
                    Text(q).font(.ody(10)).lineLimit(1)
                    Button { model.queued.remove(at: i) } label: { Image(systemName: "xmark").font(.system(size: 8)) }
                        .buttonStyle(.plain).accessibilityLabel("Remove queued message")
                }
                .padding(.horizontal, 8).padding(.vertical, 4)
                .background(theme.palette.tint(6), in: Capsule())
            }
        }
        .frame(maxWidth: 800, alignment: .leading)
        .padding(.horizontal, 24)
    }
}

// MARK: - Messages

/// Web .msg-user / .msg-ai: 18px corners with the speaker's bottom corner square.
struct MessageView: View, Equatable {
    @Environment(ThemeStore.self) private var theme
    let message: ChatMessage
    let model: AppModel
    let isLast: Bool
    let streaming: Bool
    @State private var appeared = false
    @State private var editing: String?
    @State private var confirmDelete = false
    @State private var vision: Attachment?

    nonisolated static func == (a: Self, b: Self) -> Bool {
        a.message == b.message && a.isLast == b.isLast && a.streaming == b.streaming
    }

    var body: some View {
        let p = theme.palette
        let user = message.role == .user
        VStack(alignment: user ? .trailing : .leading, spacing: 4) {
            HStack {
                if user { Spacer(minLength: 80) }
                VStack(alignment: .leading, spacing: 6) {
                    RoleHeader(message: message, model: model)
                    if !message.attachments.isEmpty {
                        AttachmentCards(attachments: message.attachments, vision: user ? { vision = $0 } : nil)
                    }
                    if let draft = editing {
                        EditBox(text: draft, send: user ? "Send" : "Save") { new in
                            editing = nil
                            Task {
                                if user { await model.editAndResend(message.id, text: new) }
                                else { await model.editAssistant(message.id, to: new) }
                            }
                        } cancel: { editing = nil }
                    } else if user {
                        Text(message.text).textSelection(.enabled)
                    } else {
                        AssistantBody(message: message, model: model, streaming: streaming)
                    }
                }
                .padding(.horizontal, 12).padding(.vertical, 10)
                .frame(maxWidth: user ? nil : .infinity, alignment: .leading)
                .background(user ? p.userBubbleBg : p.aiBubbleBg, in: bubble(user))
                .overlay(bubble(user).stroke(p.border))
                .containerRelativeFrame(.horizontal, alignment: user ? .trailing : .leading) { w, _ in w * 0.85 }
                if !user { Spacer(minLength: 0) }
            }
            if let ask = message.ask { AskUserCard(ask: ask, model: model) }
            if !streaming, editing == nil {
                MessageFooter(message: message, model: model, isLast: isLast,
                              edit: { editing = message.text }, delete: { confirmDelete = true })
            }
        }
        .padding(.vertical, 6)
        .sheet(item: $vision) { VisionEditor(attachment: $0, message: message.id, model: model) }
        .confirmationDialog("Delete this message?", isPresented: $confirmDelete) {
            Button("Delete", role: .destructive) { Task { await model.deletePair(message.id) } }
        }
        // Web msg-enter: fade + rise 10px over 0.3s.
        .opacity(appeared ? 1 : 0)
        .offset(y: appeared ? 0 : 10)
        .onAppear { withAnimation(.easeOut(duration: 0.3)) { appeared = true } }
    }

    private func bubble(_ user: Bool) -> UnevenRoundedRectangle {
        UnevenRoundedRectangle(topLeadingRadius: 18, bottomLeadingRadius: user ? 18 : 0,
                               bottomTrailingRadius: user ? 0 : 18, topTrailingRadius: 18)
    }
}

/// Speaker, HH:MM and regenerate variants (chatRenderer.js .role, 2786-3061).
struct RoleHeader: View {
    @Environment(ThemeStore.self) private var theme
    let message: ChatMessage
    let model: AppModel

    var body: some View {
        let p = theme.palette
        HStack(spacing: 6) {
            if message.role == .assistant {
                Circle().fill(p.accent).frame(width: 8, height: 8)
                Text(message.label).font(.ody(11, .semibold)).lineLimit(1)
                    .help(message.requestedModel.map { "\($0) -> \(message.model ?? $0)" } ?? message.model ?? "")
            } else {
                Text("You").font(.ody(11, .semibold))
            }
            if let t = message.timestamp {
                Text(t, format: .dateTime.hour().minute()).font(.ody(10)).foregroundStyle(p.muted)
                    .help(t.formatted(date: .complete, time: .standard))
            }
            if message.variants.count > 1 {
                Spacer(minLength: 8)
                let tags = ["regen": "arrow.clockwise", "shorter": "scissors", "simpler": "questionmark", "original": "circle"]
                Image(systemName: tags[message.variants[safe: message.variantIndex]?.label ?? ""] ?? "circle")
                    .font(.system(size: 9)).foregroundStyle(p.muted)
                Button { model.showVariant(message.id, message.variantIndex - 1) } label: { Image(systemName: "chevron.left") }
                    .disabled(message.variantIndex == 0).accessibilityLabel("Previous version")
                Text("\(message.variantIndex + 1) / \(message.variants.count)").font(.ody(10))
                Button { model.showVariant(message.id, message.variantIndex + 1) } label: { Image(systemName: "chevron.right") }
                    .disabled(message.variantIndex >= message.variants.count - 1).accessibilityLabel("Next version")
            }
        }
        .buttonStyle(.plain).font(.system(size: 9, weight: .semibold)).foregroundStyle(p.fg.opacity(0.85))
    }
}

/// Rounds (thinking → tool rail → text), images, sources and status notes.
struct AssistantBody: View {
    @Environment(ThemeStore.self) private var theme
    @Environment(\.chatLook) private var look
    let message: ChatMessage
    let model: AppModel
    let streaming: Bool

    var body: some View {
        let p = theme.palette
        VStack(alignment: .leading, spacing: 8) {
            if !message.webSources.isEmpty { SourcesBox(sources: message.webSources) }
            ForEach(Array(message.rounds.enumerated()), id: \.offset) { i, round in
                let live = streaming && i == message.rounds.count - 1
                if let banner = round.banner { NoteView(note: banner) }
                if !round.thinking.isEmpty, look.showThinking {
                    ThinkingSection(text: round.thinking, time: round.thinkingTime, live: live && round.text.isEmpty)
                }
                if !round.tools.isEmpty { ToolTimeline(tools: round.tools) }
                if !round.text.isEmpty {
                    let split = ThinkSplit.split(round.text)
                    if !split.thinking.isEmpty, look.showThinking { ThinkingSection(text: split.thinking, time: nil, live: false) }
                    let reply = look.textEmojis ? Emoji.textify(split.reply) : split.reply
                    MarkdownView(reply).censored(text: reply)
                }
            }
            if streaming, message.text.isEmpty, !(look.showThinking && message.rounds.contains { !$0.thinking.isEmpty }) {
                let running = message.rounds.last?.tools.last?.running == true
                if let r = message.research { ChatResearchStatus(progress: r) }
                else if !running { WaitingLabel(since: message.timestamp ?? .now, status: message.status) }
            }
            ForEach(message.docs, id: \.self) { DocCard(doc: $0, model: model) }
            ForEach(message.images, id: \.self) { GeneratedImageView(image: $0, model: model) }
            if !message.findings.isEmpty { FindingsBox(findings: message.findings) }
            if !message.ragSources.isEmpty { RagSourcesBox(sources: message.ragSources) }
            ForEach(message.notes, id: \.self) { NoteView(note: $0) }
            if message.pausedMidTask, !streaming {
                HStack(spacing: 8) {
                    Text("Paused mid-task").font(.ody(11)).italic().foregroundStyle(p.muted)
                    OdyButton("▸") { model.continuePausedTask(message.id) }.help("Continue — pick up where it left off")
                }
            }
            if let n = message.roundsExhausted {
                HStack {
                    Text("Reached the \(n)-step limit — not finished.").font(.ody(11)).foregroundStyle(p.muted)
                    if !streaming { OdyButton("Continue ▸") { model.continueAfterLimit() } }
                }
            }
            if let error = message.error {
                Text("[Error: \(error)]").font(.ody(11)).italic().foregroundStyle(p.accent).textSelection(.enabled)
            }
            if message.stopped, !streaming {
                HStack(spacing: 8) {
                    Text(message.cancelled ? "[Cancelled by user]" : "[Message interrupted]").font(.ody(11)).foregroundStyle(p.muted)
                    if !message.cancelled { OdyButton("Continue ▸") { model.continueReply(message.id) } }
                }
            }
            if message.edited { Text("[Message edited]").font(.ody(10)).foregroundStyle(p.muted) }
            if let plan = message.plan, plan == model.activePlan, !streaming {
                HStack(spacing: 8) {
                    OdyButton("▶ Execute", prominent: true) { model.executePlan() }
                    OdyButton("Clear") { model.clearPlan() }
                }
            }
        }
    }
}

struct EditBox: View {
    @Environment(ThemeStore.self) private var theme
    @State var text: String
    let send: String
    let save: (String) -> Void
    let cancel: () -> Void

    var body: some View {
        VStack(alignment: .trailing, spacing: 6) {
            TextEditor(text: $text).font(.ody(13)).scrollContentBackground(.hidden)
                .frame(minWidth: 320, minHeight: 80, maxHeight: 300)
                .padding(6).background(theme.palette.bg, in: .rect(cornerRadius: 6))
                .overlay(RoundedRectangle(cornerRadius: 6).stroke(theme.palette.border))
            HStack {
                OdyButton("Cancel", action: cancel)
                OdyButton(send, prominent: true) { save(text) }.keyboardShortcut(.return, modifiers: .command)
            }
        }
    }
}

// MARK: - Footer

/// Metrics label plus actions (chatRenderer.js createMsgFooter / createUserMsgFooter).
struct MessageFooter: View {
    @Environment(ThemeStore.self) private var theme
    let message: ChatMessage
    let model: AppModel
    let isLast: Bool
    let edit: () -> Void
    let delete: () -> Void
    @State private var showStats = false
    @State private var copied = false

    var body: some View {
        let p = theme.palette
        let user = message.role == .user
        HStack(spacing: 2) {
            if !user, let m = message.metrics, let label = m.footer {
                Button { showStats.toggle() } label: {
                    Text((m.estimated ? "~" : "") + label).font(.ody(10)).foregroundStyle(p.muted)
                }
                .buttonStyle(.plain)
                .popover(isPresented: $showStats) { MetricsPopover(m: m) }
                Text("|").font(.ody(10)).foregroundStyle(p.tint(25)).padding(.horizontal, 4)
            }
            if !user, !message.memories.isEmpty {
                MemoriesPill(memories: message.memories)
            }
            action(copied ? "checkmark" : "doc.on.doc", "Copy message") {
                model.copy(message); copied = true
                Task { try? await Task.sleep(for: .seconds(1.5)); copied = false }
            }
            if user {
                action("pencil", "Edit message", edit)
                Menu {
                    Button("Resend message") { model.resend(message.id) }
                    Button("Delete message", role: .destructive, action: delete)
                } label: { Text("···").font(.ody(11)) }
                .menuStyle(.button).buttonStyle(.plain).menuIndicator(.hidden).fixedSize()
                .foregroundStyle(p.muted).accessibilityLabel("More actions")
            } else {
                action("arrow.clockwise", "Regenerate from here") { Task { await model.regenerate(message.id) } }
                action("arrow.triangle.branch", "Fork conversation") { Task { await model.fork(message.id) } }
                SpeakButton(text: message.text)
                Menu {
                    Button("Edit", action: edit)
                    if isLast {
                        Button("Rewrite shorter") {
                            model.rewrite(message.id, instruction: "Rewrite your last response to be shorter and more concise. Keep the key information but cut the fluff.", label: "shorter")
                        }
                        Button("Explain simpler") {
                            model.rewrite(message.id, instruction: "Explain your last response in simpler terms. Use plain language and short sentences.", label: "simpler")
                        }
                    }
                    Button("Delete message", role: .destructive, action: delete)
                } label: { Text("···").font(.ody(11)) }
                .menuStyle(.button).buttonStyle(.plain).menuIndicator(.hidden).fixedSize()
                .foregroundStyle(p.muted).accessibilityLabel("More actions")
            }
        }
        .padding(.horizontal, 6)
        .disabled(model.isStreaming)
    }

    private func action(_ symbol: String, _ label: String, _ run: @escaping () -> Void) -> some View {
        FooterIcon(symbol: symbol, label: label, action: run)
    }
}

struct FooterIcon: View {
    @Environment(ThemeStore.self) private var theme
    let symbol: String
    let label: String
    let action: () -> Void
    @State private var hover = false

    var body: some View {
        Button(action: action) {
            Image(systemName: symbol).font(.system(size: 11, weight: .medium))
                .foregroundStyle(hover ? theme.palette.accent : theme.palette.muted)
                .frame(width: 22, height: 20).contentShape(.rect)
        }
        .buttonStyle(.plain).help(label).accessibilityLabel(label).onHover { hover = $0 }
    }
}

struct MetricsPopover: View {
    @Environment(ThemeStore.self) private var theme
    let m: Metrics

    var body: some View {
        let est = m.estimated ? "~" : ""
        VStack(alignment: .leading, spacing: 6) {
            SectionHeader("Message stats")
            if let v = m.model { row("Model", v) }
            if let v = m.inputTokens { row("Input", "\(est)\(v) tokens") }
            if let v = m.outputTokens { row("Output", "\(est)\(v) tokens") }
            if let a = m.inputTokens, let b = m.outputTokens { row("Total", "\(est)\(a + b) tokens") }
            if let v = m.tokensPerSecond { row("Speed", String(format: "%.1f tok/s", v)) }
            if let v = m.responseTime { row("Time", String(format: "%.2fs", v)) }
            if let v = m.prepTime { row("Prep", String(format: "%.2fs", v)) }
            if let v = m.modelWait { row("Model wait", String(format: "%.2fs", v)) }
            if let v = m.contextPercent { row("Context", "\(Int(v))% of \(m.contextLength ?? 0)") }
            if m.estimated { Text("~ estimated token count").font(.ody(10)).foregroundStyle(theme.palette.muted) }
        }
        .padding(14).frame(width: 250).font(.ody(11))
    }

    private func row(_ k: String, _ v: String) -> some View {
        HStack { Text(k).foregroundStyle(theme.palette.muted); Spacer(); Text(v).lineLimit(1) }
    }
}

struct MemoriesPill: View {
    @Environment(ThemeStore.self) private var theme
    let memories: [String]
    @State private var open = false

    var body: some View {
        Button { open.toggle() } label: {
            Text("\(memories.count) memor\(memories.count == 1 ? "y" : "ies")").font(.ody(10))
                .padding(.horizontal, 6).padding(.vertical, 2)
                .background(theme.palette.tint(6), in: Capsule())
        }
        .buttonStyle(.plain).foregroundStyle(theme.palette.muted)
        .popover(isPresented: $open) {
            VStack(alignment: .leading, spacing: 6) {
                SectionHeader("Memories used")
                ForEach(memories, id: \.self) { Text("• \($0)").font(.ody(11)) }
            }
            .padding(14).frame(width: 300)
        }
    }
}

// MARK: - Sources

struct SourcesBox: View {
    @Environment(ThemeStore.self) private var theme
    let sources: [WebSource]
    @State private var open = false

    var body: some View {
        let p = theme.palette
        VStack(alignment: .leading, spacing: 6) {
            Button { withAnimation(Motion.fast) { open.toggle() } } label: {
                HStack(spacing: 6) {
                    Image(systemName: "magnifyingglass")
                    Text("\(sources.count) Web source\(sources.count == 1 ? "" : "s")")
                    Image(systemName: "chevron.right").rotationEffect(.degrees(open ? 90 : 0))
                }
                .font(.ody(11)).foregroundStyle(p.accent)
            }
            .buttonStyle(.plain)
            if open {
                ForEach(Array(sources.enumerated()), id: \.offset) { i, s in
                    HStack(alignment: .firstTextBaseline, spacing: 6) {
                        Text("\(i + 1).").font(.ody(10)).foregroundStyle(p.muted)
                        if let url = URL(string: s.url), ["http", "https"].contains(url.scheme) {
                            Link(s.title, destination: url).font(.ody(11)).lineLimit(1)
                            Text(url.host() ?? "").font(.ody(10)).foregroundStyle(p.muted)
                        } else {
                            Text(s.title).font(.ody(11))
                        }
                    }
                }
            }
        }
        .padding(8).frame(maxWidth: .infinity, alignment: .leading)
        .background(p.accent.opacity(0.05), in: .rect(cornerRadius: 6))
    }
}

struct RagSourcesBox: View {
    @Environment(ThemeStore.self) private var theme
    let sources: [RagSource]
    @State private var open = false

    var body: some View {
        let p = theme.palette
        VStack(alignment: .leading, spacing: 6) {
            Button { withAnimation(Motion.fast) { open.toggle() } } label: {
                HStack(spacing: 6) {
                    Image(systemName: "chevron.right").rotationEffect(.degrees(open ? 90 : 0))
                    Text("Sources (\(sources.count) document\(sources.count == 1 ? "" : "s"))")
                }
                .font(.ody(11)).foregroundStyle(p.accent)
            }
            .buttonStyle(.plain)
            if open {
                ForEach(Array(sources.enumerated()), id: \.offset) { _, s in
                    VStack(alignment: .leading, spacing: 2) {
                        HStack {
                            Text(s.filename).font(.ody(11, .semibold))
                            if let sim = s.similarity { Text("\(Int(sim * 100))%").font(.ody(10)).foregroundStyle(p.muted) }
                        }
                        if let snip = s.snippet { Text(snip).font(.ody(10)).foregroundStyle(p.muted).lineLimit(3) }
                    }
                }
            }
        }
        .padding(8).frame(maxWidth: .infinity, alignment: .leading)
        .background(p.tint(4), in: .rect(cornerRadius: 6))
    }
}

// MARK: - Attachments

/// Attachment cards on a user turn (chatRenderer.js buildAttachCards).
struct AttachmentCards: View {
    @Environment(ThemeStore.self) private var theme
    @Environment(\.chatClient) private var client
    let attachments: [Attachment]
    /// Opens the vision/OCR text editor for an image (user turns only).
    var vision: ((Attachment) -> Void)?
    @State private var preview: Attachment?

    var body: some View {
        let p = theme.palette
        FlowRow(spacing: 6) {
            ForEach(Array(attachments.enumerated()), id: \.offset) { _, a in
                if a.id.isEmpty {
                    HStack(spacing: 6) { ProgressView().controlSize(.mini); Text(a.name).font(.ody(11)) }
                        .padding(.horizontal, 8).padding(.vertical, 6)
                        .background(p.tint(6), in: .rect(cornerRadius: 6))
                } else if a.isImage, let client {
                    Button { preview = a } label: {
                        VStack(alignment: .leading, spacing: 2) {
                            ChatImage(path: client.uploadPath(a.id, thumb: true), maxSize: CGSize(width: 300, height: 200))
                            if let v = a.visionModel {
                                Text("Vision: \(ChatMessage.shortModel(v))").font(.ody(9)).foregroundStyle(p.muted)
                            }
                        }
                    }
                    .buttonStyle(.plain).accessibilityLabel("Open \(a.name)")
                    .overlay(alignment: .topTrailing) {
                        if let vision {
                            Button { vision(a) } label: {
                                Label("Caption", systemImage: "pencil").font(.ody(9))
                                    .padding(.horizontal, 5).padding(.vertical, 2)
                                    .background(p.panel.opacity(0.9), in: Capsule())
                            }
                            .buttonStyle(.plain).padding(4)
                            .help("View / edit OCR text")
                        }
                    }
                } else {
                    Button { open(a) } label: {
                        HStack(spacing: 6) {
                            Image(systemName: Self.icon(a)).foregroundStyle(p.accent)
                            Text(a.name).font(.ody(11)).lineLimit(1)
                            if let s = a.size { Text(Attachment.formatSize(s)).font(.ody(10)).foregroundStyle(p.muted) }
                        }
                        .padding(.horizontal, 8).padding(.vertical, 6)
                        .background(p.tint(6), in: .rect(cornerRadius: 6))
                        .overlay(RoundedRectangle(cornerRadius: 6).stroke(p.border))
                    }
                    .buttonStyle(.plain)
                }
            }
        }
        .sheet(item: $preview) { a in
            VStack(spacing: 10) {
                if let client { ChatImage(path: client.uploadPath(a.id), maxSize: CGSize(width: 900, height: 700)) }
                HStack { Text(a.name).font(.ody(11)); Spacer(); OdyButton("Close") { preview = nil } }
            }
            .padding(16)
        }
    }

    static func icon(_ a: Attachment) -> String {
        let mime = a.mime ?? "", ext = (a.name as NSString).pathExtension.lowercased()
        if mime.hasPrefix("audio/") || ["mp3", "wav", "ogg", "m4a", "webm"].contains(ext) { return "waveform" }
        if mime == "application/pdf" || ext == "pdf" { return "doc.richtext" }
        return "doc.text"
    }

    /// Downloads to a temp file and opens it in the default app (Preview, a text editor…).
    private func open(_ a: Attachment) {
        guard let client else { return }
        Task {
            guard let data = try? await client.data(client.uploadPath(a.id)) else { return }
            let url = FileManager.default.temporaryDirectory.appending(path: a.name)
            try? data.write(to: url)
            NSWorkspace.shared.open(url)
        }
    }
}

/// Wrapping row for chips (SwiftUI has no flow stack).
struct FlowRow: Layout {
    var spacing: CGFloat = 6

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        let width = proposal.width ?? .infinity
        var x: CGFloat = 0, y: CGFloat = 0, row: CGFloat = 0, maxX: CGFloat = 0
        for s in subviews {
            let size = s.sizeThatFits(.unspecified)
            if x > 0, x + size.width > width { x = 0; y += row + spacing; row = 0 }
            x += size.width + spacing
            maxX = max(maxX, x - spacing)
            row = max(row, size.height)
        }
        return CGSize(width: maxX, height: y + row)
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        var x = bounds.minX, y = bounds.minY, row: CGFloat = 0
        for s in subviews {
            let size = s.sizeThatFits(.unspecified)
            if x > bounds.minX, x + size.width > bounds.maxX { x = bounds.minX; y += row + spacing; row = 0 }
            s.place(at: CGPoint(x: x, y: y), proposal: ProposedViewSize(size))
            x += size.width + spacing
            row = max(row, size.height)
        }
    }
}

// MARK: - Thinking & tools

/// Web .thinking section: live "Thinking…" with a timer while it streams, then a
/// collapsed "View thinking process" with time and token estimate.
struct ThinkingSection: View {
    @Environment(ThemeStore.self) private var theme
    let text: String
    let time: Double?
    let live: Bool
    @State private var open = false
    @State private var started = Date.now

    var body: some View {
        let p = theme.palette
        let tokens = (text.count + 3) / 4
        VStack(alignment: .leading, spacing: 6) {
            Button { withAnimation(Motion.fast) { open.toggle() } } label: {
                HStack(spacing: 6) {
                    Image(systemName: "chevron.right").rotationEffect(.degrees(open || live ? 90 : 0))
                    if live {
                        Text("Thinking…")
                        TimelineView(.periodic(from: .now, by: 0.25)) { ctx in
                            Text(String(format: "%.1fs · %d tok", ctx.date.timeIntervalSince(started), tokens)).foregroundStyle(p.muted)
                        }
                    } else {
                        Text("View thinking process")
                        Text((time.map { String(format: "%.0fs · ", $0) } ?? "") + "\(tokens) tok").foregroundStyle(p.muted)
                    }
                }
                .font(.ody(11)).foregroundStyle(p.accent)
            }
            .buttonStyle(.plain)
            if open || live {
                ScrollView {
                    Text(text).font(.ody(11)).foregroundStyle(p.muted).textSelection(.enabled)
                        .frame(maxWidth: .infinity, alignment: .leading)
                }
                .frame(maxHeight: 300).fixedSize(horizontal: false, vertical: true)
                .defaultScrollAnchor(.bottom)
            }
        }
        .padding(8)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(p.accent.opacity(0.05), in: .rect(cornerRadius: 8))
        .overlay(RoundedRectangle(cornerRadius: 8).stroke(p.accent.opacity(0.3)))
    }
}

/// Web .agent-thread: a 2px accent rail with dots, tool names, live elapsed timer.
struct ToolTimeline: View {
    let tools: [ToolCall]

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            ForEach(tools) { ToolRow(call: $0) }
        }
    }
}

struct ToolRow: View {
    @Environment(ThemeStore.self) private var theme
    let call: ToolCall
    @State private var open = false

    /// Running labels (chat.js:2255 `_toolLabels`).
    static func label(_ tool: String) -> String {
        switch tool {
        case "web_search": "Searching"
        case "bash", "python": "Running"
        case "write_file", "create_document": "Writing"
        case "update_document": "Rewriting"
        case "suggest_document": "Reviewing"
        case "image_gen", "generate_image": "Generating"
        case "manage_session": "Organizing"
        case "deep_research": "Researching"
        case "ui_control": "Adjusting"
        default:
            tool.hasPrefix("read_") ? "Reading" : tool.hasPrefix("edit_") ? "Editing" : tool.hasPrefix("list_") ? "Browsing"
                : tool.hasSuffix("memory") ? "Remembering" : tool
        }
    }

    var body: some View {
        let p = theme.palette
        let failed = !call.running && (call.exitCode ?? 0) != 0
        HStack(alignment: .top, spacing: 10) {
            ZStack(alignment: .top) {
                Rectangle().fill(p.accent.opacity(0.18)).frame(width: 2)
                Circle().fill(failed ? p.fg.opacity(0.5) : p.accent).frame(width: 8, height: 8).padding(.top, 5)
                    .opacity(call.running ? 0.5 : 1)
                    .animation(call.running ? .easeInOut(duration: 0.8).repeatForever() : .default, value: call.running)
            }
            .frame(width: 8)
            VStack(alignment: .leading, spacing: 3) {
                Button { withAnimation(Motion.fast) { open.toggle() } } label: {
                    HStack(spacing: 8) {
                        if call.running {
                            Text(Self.label(call.tool).uppercased()).font(.ody(10, .semibold)).tracking(0.3).foregroundStyle(p.accent)
                            TimelineView(.periodic(from: .now, by: 0.1)) { ctx in
                                Text(String(format: "%.1fs", ctx.date.timeIntervalSince(call.startedAt)))
                                    .font(.ody(10)).foregroundStyle(p.fg.opacity(0.5))
                            }
                        } else {
                            Image(systemName: failed ? "xmark" : "checkmark").font(.system(size: 9, weight: .bold))
                                .foregroundStyle(failed ? p.fg.opacity(0.6) : p.accent)
                            Text(call.tool.uppercased()).font(.ody(10, .semibold)).tracking(0.3).foregroundStyle(p.accent)
                            Text(failed ? "failed" : "done").font(.ody(10)).foregroundStyle(p.fg.opacity(0.5))
                        }
                        if call.output != nil || call.diff != nil || call.screenshot != nil {
                            Image(systemName: "chevron.right").font(.system(size: 8, weight: .semibold))
                                .rotationEffect(.degrees(open ? 90 : 0)).foregroundStyle(p.muted)
                        }
                    }
                }
                .buttonStyle(.plain)
                if let command = call.command, !command.isEmpty, call.diff == nil {
                    Text(command).font(.ody(11)).foregroundStyle(p.muted).lineLimit(open ? nil : 2).textSelection(.enabled)
                }
                if call.running, let tail = call.tail, !tail.isEmpty {
                    Text(tail).font(.ody(10)).foregroundStyle(p.muted).lineLimit(8)
                        .padding(6).background(p.codeBg, in: .rect(cornerRadius: 6))
                }
                if open {
                    if let d = call.diff { DiffView(diff: d) }
                    if let output = call.output, !output.isEmpty {
                        ScrollView {
                            Text(output).font(.ody(11)).textSelection(.enabled).padding(8)
                                .frame(maxWidth: .infinity, alignment: .leading)
                        }
                        .frame(maxHeight: 240).fixedSize(horizontal: false, vertical: true)
                        .background(p.codeBg, in: .rect(cornerRadius: 6))
                    }
                    if let shot = call.screenshot, shot.hasPrefix("data:image/") { ChatImage(path: shot) }
                }
            }
            .padding(.bottom, 8)
        }
    }
}

/// Unified diff of a file-editing tool (chatRenderer.js:2704-2721).
struct DiffView: View {
    @Environment(ThemeStore.self) private var theme
    let diff: ToolCall.Diff

    var body: some View {
        let p = theme.palette
        let c = CodePalette(p, light: theme.isLight)
        VStack(alignment: .leading, spacing: 4) {
            HStack(spacing: 8) {
                Text((diff.file as NSString).lastPathComponent).font(.ody(11, .semibold))
                if diff.newFile { Text("new").font(.ody(10)).foregroundStyle(c.string) }
                if let a = diff.added { Text("+\(a)").font(.ody(10)).foregroundStyle(c.builtin) }
                if let r = diff.removed { Text("−\(r)").font(.ody(10)).foregroundStyle(p.accent) }
            }
            ScrollView {
                VStack(alignment: .leading, spacing: 0) {
                    ForEach(Array(diff.text.split(separator: "\n", omittingEmptySubsequences: false).enumerated()), id: \.offset) { _, line in
                        let color: Color = line.hasPrefix("+++") || line.hasPrefix("---") ? p.muted
                            : line.hasPrefix("@@") ? c.function : line.hasPrefix("+") ? c.builtin
                            : line.hasPrefix("-") ? p.accent : p.fg.opacity(0.8)
                        Text(line.isEmpty ? " " : String(line)).font(.ody(11)).foregroundStyle(color)
                            .frame(maxWidth: .infinity, alignment: .leading)
                    }
                }
                .padding(8)
            }
            .frame(maxHeight: 280).fixedSize(horizontal: false, vertical: true)
            .background(p.codeBg, in: .rect(cornerRadius: 6))
        }
    }
}

// MARK: - Ask user

/// Agent question or tool-approval card (chatRenderer.js:2373 renderAskUserCard).
struct AskUserCard: View {
    @Environment(ThemeStore.self) private var theme
    let ask: ChatEvent.AskUser
    let model: AppModel
    @State private var picked: Set<String> = []
    @State private var other = ""

    var body: some View {
        let p = theme.palette
        let approval = ask.kind == "tool_approval"
        VStack(alignment: .leading, spacing: 8) {
            HStack(alignment: .top) {
                Text(ask.question).font(.ody(12, .medium)).fixedSize(horizontal: false, vertical: true)
                Spacer()
                OdyIconButton(symbol: "xmark", label: "Dismiss question") { model.dismissAsk() }
            }
            if approval, let detail = actionText {
                Text(detail).font(.ody(11)).foregroundStyle(p.fg.opacity(0.8)).textSelection(.enabled)
                    .padding(8).frame(maxWidth: .infinity, alignment: .leading)
                    .background(p.codeBg, in: .rect(cornerRadius: 6))
            } else if let d = ask.description, !d.isEmpty {
                Text(d).font(.ody(11)).foregroundStyle(p.muted)
            }
            ForEach(Array(ask.options.enumerated()), id: \.offset) { _, option in
                Button {
                    if ask.multi && !approval {
                        if picked.contains(option.label) { picked.remove(option.label) } else { picked.insert(option.label) }
                    } else {
                        model.answer(ask, with: option)
                    }
                } label: {
                    HStack(alignment: .top, spacing: 8) {
                        if ask.multi && !approval {
                            Image(systemName: picked.contains(option.label) ? "checkmark.square.fill" : "square")
                                .foregroundStyle(p.accent)
                        }
                        VStack(alignment: .leading, spacing: 2) {
                            Text(option.label).font(.ody(11, .medium))
                            if let d = option.description, !d.isEmpty { Text(d).font(.ody(10)).opacity(0.65) }
                        }
                        Spacer(minLength: 0)
                    }
                    .padding(.horizontal, 10).padding(.vertical, 8)
                    .frame(maxWidth: .infinity, minHeight: 39, alignment: .leading)
                    .background(p.panel, in: .rect(cornerRadius: 8))
                    .overlay(RoundedRectangle(cornerRadius: 8).stroke(p.border))
                    .contentShape(.rect)
                }
                .buttonStyle(.plain)
            }
            if !approval {
                HStack(spacing: 8) {
                    OdyField(ask.multi ? "Other (added to selection)…" : "Other… (type your own answer)", text: $other)
                        .onSubmit(sendOther)
                    OdyButton(ask.multi ? "Send selection" : "Send", prominent: true, action: sendOther)
                        .disabled(other.isEmpty && picked.isEmpty)
                }
            }
        }
        .padding(.horizontal, 16).padding(.top, 12).padding(.bottom, 14)
        .frame(maxWidth: 680, alignment: .leading)
        .background(Color.mix(p.fg, p.panel, 0.04), in: .rect(cornerRadius: 12))
        .overlay(RoundedRectangle(cornerRadius: 12).stroke(p.border))
        .containerRelativeFrame(.horizontal, alignment: .leading) { w, _ in w * 0.85 }
    }

    private var actionText: String? {
        guard let a = ask.raw["action"] else { return ask.description }
        var lines: [String] = []
        if let t = a["tool"]?.stringValue { lines.append("Tool: \(t)") }
        if let c = a["content"]?.stringValue { lines.append(c) }
        if let e = a["effects"]?.arrayValue?.compactMap(\.stringValue), !e.isEmpty { lines.append("Effects: \(e.joined(separator: ", "))") }
        if let w = a["workspace"]?.stringValue { lines.append("Workspace: \(w)") }
        if let d = a["document_id"]?.stringValue { lines.append("Document: \(d)") }
        if let d = a["digest"]?.stringValue { lines.append("Approval fingerprint: \(d)") }
        if let d = ask.description, !d.isEmpty { lines.insert(d, at: 0) }
        return lines.joined(separator: "\n")
    }

    private func sendOther() {
        let parts = ask.options.map(\.label).filter(picked.contains) + (other.isEmpty ? [] : [other])
        guard !parts.isEmpty else { return }
        model.send(parts.joined(separator: ", "))
    }
}

/// Web thinking-dots: three dots pulsing in turn.
struct ThinkingDots: View {
    @Environment(ThemeStore.self) private var theme

    var body: some View {
        TimelineView(.animation) { context in
            let t = context.date.timeIntervalSinceReferenceDate
            HStack(spacing: 4) {
                ForEach(0..<3) { i in
                    Circle().fill(theme.palette.muted).frame(width: 5, height: 5)
                        .opacity(0.3 + 0.7 * max(0, sin((t * 4) - Double(i) * 0.8)))
                }
            }
        }
        .frame(height: 16)
    }
}

extension Array {
    subscript(safe i: Int) -> Element? { indices.contains(i) ? self[i] : nil }
}
