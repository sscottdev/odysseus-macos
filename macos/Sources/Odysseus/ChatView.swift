import AppKit
import OdysseusKit
import SwiftUI

struct ChatView: View {
    @Environment(ThemeStore.self) private var theme
    let model: AppModel

    var body: some View {
        let p = theme.palette
        VStack(spacing: 0) {
            Text(model.selectedSession?.name.flatMap { $0.isEmpty ? nil : $0 } ?? "Odysseus Chat")
                .font(.ody(12)).foregroundStyle(p.fg.opacity(0.85)).lineLimit(1)
                .frame(maxWidth: .infinity).frame(height: 40)

            if model.messages.isEmpty {
                Spacer()
                VStack(spacing: 10) {
                    BrandMark()
                    Text("New chat ready.").font(.ody(13)).foregroundStyle(p.muted)
                }
                Spacer()
            } else {
                ScrollViewReader { proxy in
                    ScrollView {
                        LazyVStack(spacing: 0) {
                            ForEach(model.messages) { message in
                                MessageView(message: message, model: model).id(message.id)
                            }
                        }
                        .frame(maxWidth: 860)
                        .padding(.horizontal, 24).padding(.vertical, 8)
                        .frame(maxWidth: .infinity)
                    }
                    .defaultScrollAnchor(.bottom)
                    .onChange(of: model.messages.last?.text) {
                        if let id = model.messages.last?.id { proxy.scrollTo(id, anchor: .bottom) }
                    }
                }
            }

            Composer(model: model)
                .padding(.horizontal, 24).padding(.bottom, 20).padding(.top, 8)
        }
    }
}

// MARK: - Messages

/// Web .msg-user / .msg-ai: 18px corners with the speaker's bottom corner square.
struct MessageView: View {
    @Environment(ThemeStore.self) private var theme
    let message: ChatMessage
    let model: AppModel
    @State private var appeared = false

    var body: some View {
        let p = theme.palette
        let user = message.role == .user
        HStack {
            if user { Spacer(minLength: 80) }
            VStack(alignment: .leading, spacing: 6) {
                if !user {
                    HStack(spacing: 6) {
                        Circle().fill(p.accent).frame(width: 8, height: 8)
                        Text(message.model ?? "Assistant").font(.ody(11, .semibold)).lineLimit(1)
                    }
                }
                if !message.thinking.isEmpty { ThinkingSection(text: message.thinking) }
                if !message.tools.isEmpty { ToolTimeline(tools: message.tools) }
                if !message.text.isEmpty {
                    MarkdownText(message.text)
                } else if message.tools.isEmpty, message.error == nil, model.isStreaming,
                          message.id == model.messages.last?.id {
                    ThinkingDots()
                }
                if let ask = message.approval { ApprovalCard(ask: ask, model: model) }
                if let error = message.error {
                    Text(error).font(.ody(11)).foregroundStyle(p.accent).textSelection(.enabled)
                }
            }
            .padding(.horizontal, 12).padding(.vertical, 10)
            .frame(maxWidth: user ? nil : .infinity, alignment: .leading)
            .background(user ? p.userBubbleBg : p.aiBubbleBg, in: bubble(user))
            .overlay(bubble(user).stroke(p.border))
            .containerRelativeFrame(.horizontal, alignment: user ? .trailing : .leading) { w, _ in w * 0.85 }
            if !user { Spacer(minLength: 0) }
        }
        .padding(.vertical, 8)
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

/// Markdown: prose via AttributedString, fenced code as One Dark code blocks.
/// ponytail: inline markdown only (bold, italics, code, links); headings, lists and
/// tables render as text until the full renderer (KaTeX, mermaid, tables) lands.
struct MarkdownText: View {
    @Environment(ThemeStore.self) private var theme
    let blocks: [(code: Bool, lang: String, text: String)]

    init(_ source: String) {
        var blocks: [(Bool, String, String)] = []
        var inCode = false, lang = "", buffer: [Substring] = []
        func flush() {
            let text = buffer.joined(separator: "\n")
            if !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty || inCode { blocks.append((inCode, lang, text)) }
            buffer = []
        }
        for line in source.split(separator: "\n", omittingEmptySubsequences: false) {
            if line.hasPrefix("```") {
                flush()
                inCode.toggle()
                lang = inCode ? String(line.dropFirst(3)).trimmingCharacters(in: .whitespaces) : ""
            } else {
                buffer.append(line)
            }
        }
        flush()  // an unclosed fence while streaming still shows as code
        self.blocks = blocks
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            ForEach(Array(blocks.enumerated()), id: \.offset) { _, block in
                if block.code {
                    CodeBlock(lang: block.lang, code: block.text)
                } else {
                    Text(Self.attributed(block.text)).lineSpacing(3).textSelection(.enabled)
                }
            }
        }
    }

    static func attributed(_ s: String) -> AttributedString {
        (try? AttributedString(markdown: s, options: .init(interpretedSyntax: .inlineOnlyPreservingWhitespace)))
            ?? AttributedString(s)
    }
}

struct CodeBlock: View {
    @Environment(ThemeStore.self) private var theme
    let lang: String
    let code: String
    @State private var copied = false

    var body: some View {
        let p = theme.palette
        VStack(alignment: .leading, spacing: 0) {
            HStack {
                Text(lang.isEmpty ? "code" : lang).font(.ody(10)).foregroundStyle(p.muted)
                Spacer()
                Button(copied ? "Copied" : "Copy") {
                    NSPasteboard.general.clearContents()
                    NSPasteboard.general.setString(code, forType: .string)
                    copied = true
                }
                .buttonStyle(.plain).font(.ody(10)).foregroundStyle(p.muted)
            }
            .padding(.horizontal, 10).padding(.vertical, 5)
            ScrollView(.horizontal) {
                Text(code).font(.ody(12)).lineSpacing(4).textSelection(.enabled)
                    .padding(.horizontal, 10).padding(.bottom, 10)
            }
        }
        .background(p.codeBg, in: .rect(cornerRadius: 6))
        .overlay(RoundedRectangle(cornerRadius: 6).stroke(p.tint(8)))
    }
}

/// Web .thinking section: collapsed by default on an accent-5% fill.
struct ThinkingSection: View {
    @Environment(ThemeStore.self) private var theme
    let text: String
    @State private var open = false

    var body: some View {
        let p = theme.palette
        VStack(alignment: .leading, spacing: 6) {
            Button { withAnimation(Motion.fast) { open.toggle() } } label: {
                HStack(spacing: 6) {
                    Image(systemName: "chevron.right").rotationEffect(.degrees(open ? 90 : 0))
                    Text("Thinking")
                }
                .font(.ody(11)).foregroundStyle(p.accent)
            }
            .buttonStyle(.plain)
            if open {
                Text(text).font(.ody(11)).foregroundStyle(p.muted).textSelection(.enabled)
            }
        }
        .padding(8)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(p.accent.opacity(0.05), in: .rect(cornerRadius: 6))
    }
}

/// Web .agent-thread: a 2px accent rail with dots, uppercase tool names, muted status.
struct ToolTimeline: View {
    @Environment(ThemeStore.self) private var theme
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

    var body: some View {
        let p = theme.palette
        HStack(alignment: .top, spacing: 10) {
            ZStack(alignment: .top) {
                Rectangle().fill(p.accent.opacity(0.18)).frame(width: 2)
                Circle().fill(p.accent).frame(width: 8, height: 8).padding(.top, 5)
                    .opacity(call.running ? 0.5 : 1)
                    .animation(call.running ? .easeInOut(duration: 0.8).repeatForever() : .default, value: call.running)
            }
            .frame(width: 8)
            VStack(alignment: .leading, spacing: 3) {
                Button { if call.output != nil { withAnimation(Motion.fast) { open.toggle() } } } label: {
                    HStack(spacing: 8) {
                        Text(call.tool.uppercased()).font(.ody(10, .semibold)).tracking(0.3).foregroundStyle(p.accent)
                        Text(status).font(.ody(10)).foregroundStyle(p.fg.opacity(0.5))
                    }
                }
                .buttonStyle(.plain)
                if let command = call.command, !command.isEmpty {
                    Text(command).font(.ody(11)).foregroundStyle(p.muted).lineLimit(open ? nil : 2)
                }
                if open, let output = call.output {
                    ScrollView(.horizontal) {
                        Text(output).font(.ody(11)).textSelection(.enabled).padding(8)
                    }
                    .frame(maxHeight: 240)
                    .background(p.codeBg, in: .rect(cornerRadius: 6))
                }
            }
            .padding(.bottom, 8)
        }
    }

    private var status: String {
        if call.running { return "running…" }
        if let code = call.exitCode, code != 0 { return "exit \(code)" }
        return "done"
    }
}

struct ApprovalCard: View {
    @Environment(ThemeStore.self) private var theme
    let ask: ChatEvent.AskUser
    let model: AppModel

    var body: some View {
        let p = theme.palette
        VStack(alignment: .leading, spacing: 8) {
            Text(ask.question).font(.ody(12, .semibold))
            if let detail = ask.description { Text(detail).font(.ody(11)).foregroundStyle(p.muted) }
            HStack {
                ForEach(Array(ask.options.enumerated()), id: \.offset) { i, option in
                    OdyButton(option.label, prominent: i == 0) {
                        if ask.approvalID != nil, let value = option.value {
                            model.answer(ask, with: value)
                        } else {
                            model.send(option.label)
                        }
                    }
                }
            }
        }
        .padding(10)
        .background(p.accent.opacity(0.08), in: .rect(cornerRadius: 8))
        .overlay(RoundedRectangle(cornerRadius: 8).stroke(p.accent.opacity(0.35)))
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

// MARK: - Composer

/// Web .chat-input-bar: a 16px-radius card up to 800px wide, model picker top
/// right, Agent/Chat pill and the accent send button bottom right.
struct Composer: View {
    @Environment(ThemeStore.self) private var theme
    let model: AppModel
    @State private var text = ""
    @FocusState private var focused: Bool

    var body: some View {
        @Bindable var model = model
        let p = theme.palette
        VStack(spacing: 8) {
            HStack(alignment: .top) {
                // Return sends; Shift+Return adds a line (the web composer's keys).
                TextField("Message Odysseus…", text: $text, axis: .vertical)
                    .textFieldStyle(.plain)
                    .lineLimit(1...10)
                    .focused($focused)
                    .onSubmit(submit)
                    .onKeyPress(.return, phases: .down) { press in
                        guard press.modifiers.contains(.shift) else { return .ignored }
                        text += "\n"
                        return .handled
                    }
                    .accessibilityLabel("Message")
                    .padding(.top, 2)
                    .font(.ody(13))
                ModelPicker(model: model)
            }
            HStack(spacing: 14) {
                Button { model.webSearch.toggle() } label: {
                    Image(systemName: "globe").foregroundStyle(model.webSearch ? p.accent : p.muted)
                }
                .buttonStyle(.plain).help("Web search")
                .accessibilityLabel(model.webSearch ? "Web search on" : "Web search off")
                Spacer()
                ModePill(mode: $model.mode)
                SendButton(streaming: model.isStreaming, enabled: !text.isEmpty || model.isStreaming) {
                    model.isStreaming ? model.stopStreaming() : submit()
                }
            }
        }
        .padding(.horizontal, 12).padding(.vertical, 10)
        .background(p.inputBg, in: .rect(cornerRadius: 16))
        .overlay(RoundedRectangle(cornerRadius: 16).stroke(model.mode == .agent ? p.accent.opacity(0.55) : p.border,
                                                           style: StrokeStyle(lineWidth: 1, dash: model.mode == .agent ? [5, 4] : [])))
        .frame(maxWidth: 800)
        .onAppear { focused = true }
    }

    private func submit() {
        guard !model.isStreaming, !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return }
        model.send(text)
        text = ""
    }
}

struct ModelPicker: View {
    @Environment(ThemeStore.self) private var theme
    let model: AppModel

    var body: some View {
        Menu {
            ForEach(model.endpoints) { ep in
                Section(ep.endpointName ?? ep.url) {
                    ForEach(Array(ep.models.enumerated()), id: \.offset) { i, name in
                        Button(ep.modelsDisplay?[safe: i] ?? name) { model.model = (ep, name) }
                    }
                }
            }
        } label: {
            HStack(spacing: 4) {
                Text(model.model?.name ?? "Select model").lineLimit(1)
                Image(systemName: "chevron.up").font(.system(size: 8, weight: .bold))
            }
            .font(.ody(11)).foregroundStyle(theme.palette.fg.opacity(0.85))
        }
        .menuStyle(.button).buttonStyle(.plain).menuIndicator(.hidden).fixedSize()
        .accessibilityLabel("Model: \(model.model?.name ?? "none selected")")
    }
}

struct ModePill: View {
    @Environment(ThemeStore.self) private var theme
    @Binding var mode: ChatMode
    @Namespace private var pill

    var body: some View {
        let p = theme.palette
        HStack(spacing: 0) {
            ForEach([ChatMode.agent, .chat], id: \.self) { m in
                Button { withAnimation(Motion.spring) { mode = m } } label: {
                    Text(m == .agent ? "Agent" : "Chat")
                        .font(.ody(11, mode == m ? .semibold : .regular))
                        .foregroundStyle(mode == m ? p.fg : p.muted)
                        .padding(.horizontal, 10).padding(.vertical, 5)
                        .background {
                            if mode == m {
                                Capsule().fill(p.tint(10)).matchedGeometryEffect(id: "pill", in: pill)
                            }
                        }
                }
                .buttonStyle(.plain)
            }
        }
        .padding(2)
        .overlay(Capsule().stroke(p.border))
    }
}

struct SendButton: View {
    @Environment(ThemeStore.self) private var theme
    let streaming: Bool
    let enabled: Bool
    let action: () -> Void

    var body: some View {
        let p = theme.palette
        Button(action: action) {
            Image(systemName: streaming ? "stop.fill" : "arrow.up")
                .font(.system(size: 13, weight: .bold))
                .foregroundStyle(p.sendBg)
                .contentTransition(.symbolEffect(.replace))
                .frame(width: 32, height: 32)
                .background(p.sendBg.opacity(0.22), in: .rect(cornerRadius: 8))
                .overlay(RoundedRectangle(cornerRadius: 8).stroke(p.sendBg.opacity(0.7)))
        }
        .buttonStyle(.plain)
        .accessibilityLabel(streaming ? "Stop" : "Send")
        .opacity(enabled ? 1 : 0.5)
        .disabled(!enabled)
    }
}

extension Array {
    subscript(safe i: Int) -> Element? { indices.contains(i) ? self[i] : nil }
}
