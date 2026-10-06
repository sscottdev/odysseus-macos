import AppKit
import OdysseusKit
import SwiftUI

/// Spotlight-style floating chat (⌥Space anywhere). Its own session, streamed with
/// `chatStream`; "Open in Odysseus" promotes it to the main window, Clear deletes it.
@MainActor @Observable
final class QuickChat {
    struct Turn: Identifiable {
        let id = UUID()
        var prompt: String
        var reply = ""
        var error: String?
    }

    var draft = ""
    private(set) var turns: [Turn] = []
    private(set) var busy = false
    private(set) var sessionID: String?
    @ObservationIgnored private var task: Task<Void, Never>?

    func send(model: AppModel) {
        let text = draft.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty, !busy else { return }
        draft = ""
        turns.append(Turn(prompt: text))
        let i = turns.count - 1
        busy = true
        task = Task {
            defer { busy = false }
            do {
                if sessionID == nil {
                    sessionID = try await model.client.createSession(
                        name: "Quick chat", endpointID: model.model?.endpoint.endpointId,
                        model: model.model?.name, endpointURL: model.model?.endpoint.url).id
                }
                guard let sid = sessionID else { return }
                for try await event in try await model.client.chatStream(ChatRequest(sessionID: sid, message: text)).events {
                    switch event {
                    case let .delta(t): turns[i].reply += t
                    case let .error(message, _): turns[i].error = message
                    default: break
                    }
                }
            } catch is CancellationError {
            } catch { turns[i].error = AppModel.describe(error) }
        }
    }

    /// Hands the session to the main window and starts the panel fresh.
    func promote(model: AppModel) {
        guard let sid = sessionID else { return }
        reset()
        QuickChatPanel.shared.close()
        MainWindow.show()
        Task {
            await model.refreshSessions()
            await model.open(sid)
        }
    }

    /// Clears the panel and deletes its throwaway session.
    func clear(client: OdysseusClient) {
        if let sid = sessionID { Task { try? await client.deleteSession(id: sid) } }
        reset()
    }

    private func reset() {
        task?.cancel()
        turns = []
        sessionID = nil
        draft = ""
    }
}

/// The floating NSPanel host. Becomes key without activating the app, closes on Esc or
/// when it loses focus, keeps its conversation until cleared.
@MainActor
final class QuickChatPanel: NSObject, NSWindowDelegate {
    static let shared = QuickChatPanel()

    weak var model: AppModel?
    var theme: ThemeStore?
    let chat = QuickChat()
    private var panel: NSPanel?

    private final class KeyPanel: NSPanel {
        override var canBecomeKey: Bool { true }
    }

    var isOpen: Bool { panel?.isVisible == true }

    func toggle() { isOpen ? close() : show() }

    func show() {
        guard let model, let theme else { return }
        if panel == nil {
            let p = KeyPanel(contentRect: NSRect(x: 0, y: 0, width: 640, height: 420),
                             styleMask: [.borderless, .nonactivatingPanel],
                             backing: .buffered, defer: false)
            p.isMovableByWindowBackground = true
            p.level = .floating
            p.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary]
            p.isReleasedWhenClosed = false
            p.backgroundColor = .clear
            p.isOpaque = false
            p.hasShadow = true
            p.delegate = self
            closeWhenAppResigns()
            let host = NSHostingView(rootView: QuickChatView(chat: chat, model: model).environment(theme))
            host.sizingOptions = [.preferredContentSize]  // the panel grows from a bar to a chat
            p.contentView = host
            p.setFrameAutosaveName("QuickChatPanel")
            if !p.setFrameUsingName("QuickChatPanel"), let screen = NSScreen.main?.visibleFrame {
                p.setFrameTopLeftPoint(NSPoint(x: screen.midX - 320, y: screen.maxY - screen.height / 4))
            }
            panel = p
        }
        // Invoked on purpose (hotkey, menu): take focus so typing lands here and the
        // panel isn't dropped by the frontmost app reclaiming key.
        NSApp.activate()
        panel?.makeKeyAndOrderFront(nil)
    }

    func close() { panel?.orderOut(nil) }

    /// Click-away closes it, like Spotlight. If macOS refused to activate us (activation is
    /// cooperative), key can bounce straight back to the frontmost app; stay up then.
    func windowDidResignKey(_ notification: Notification) {
        if NSApp.isActive { close() }
    }

    private var resignObserver: Any?

    private func closeWhenAppResigns() {
        resignObserver = NotificationCenter.default.addObserver(
            forName: NSApplication.didResignActiveNotification, object: nil, queue: .main) { _ in
            MainActor.assumeIsolated { QuickChatPanel.shared.close() }
        }
    }
}

struct QuickChatView: View {
    @Environment(ThemeStore.self) private var theme
    let chat: QuickChat
    let model: AppModel
    @FocusState private var focused: Bool

    var body: some View {
        @Bindable var chat = chat
        let p = theme.palette
        VStack(spacing: 0) {
            HStack(spacing: 10) {
                Image(systemName: "sailboat.fill").foregroundStyle(p.brandColor).accessibilityHidden(true)
                TextField("Ask Odysseus…", text: $chat.draft, axis: .vertical)
                    .textFieldStyle(.plain).font(.ody(15)).lineLimit(1...4)
                    .focused($focused)
                    .onSubmit { chat.send(model: model) }
                if chat.busy { ProgressView().controlSize(.small) }
                if let name = model.model?.name {
                    Text(ChatMessage.shortModel(name)).font(.ody(10)).foregroundStyle(p.muted).lineLimit(1)
                }
            }
            .padding(.horizontal, 16).frame(minHeight: 52)
            if !chat.turns.isEmpty {
                Rectangle().fill(p.tint(8)).frame(height: 1)
                ScrollViewReader { proxy in
                    ScrollView {
                        VStack(alignment: .leading, spacing: 14) {
                            ForEach(chat.turns) { turn in
                                VStack(alignment: .leading, spacing: 6) {
                                    Text(turn.prompt).font(.ody(12, .semibold)).foregroundStyle(p.accent)
                                    if !turn.reply.isEmpty { MarkdownView(turn.reply).censored(text: turn.reply) }
                                    if let e = turn.error { Text(e).font(.ody(11)).foregroundStyle(.red) }
                                }
                                .id(turn.id)
                            }
                        }
                        .padding(16).frame(maxWidth: .infinity, alignment: .leading)
                    }
                    .onChange(of: chat.turns.last?.reply.count) { proxy.scrollTo(chat.turns.last?.id, anchor: .bottom) }
                }
                Rectangle().fill(p.tint(8)).frame(height: 1)
                HStack {
                    OdyButton("Clear") { chat.clear(client: model.client) }
                    Spacer()
                    OdyButton("Open in Odysseus", prominent: true) { chat.promote(model: model) }
                        .disabled(chat.sessionID == nil)
                }
                .padding(.horizontal, 12).padding(.vertical, 8)
            }
        }
        .frame(width: 640, height: chat.turns.isEmpty ? 52 : 420, alignment: .top)
        .background(.ultraThinMaterial, in: .rect(cornerRadius: 14))
        .background(p.panel.opacity(0.9), in: .rect(cornerRadius: 14))
        .overlay(RoundedRectangle(cornerRadius: 14).stroke(p.border))
        .foregroundStyle(p.fg)
        .onAppear { focused = true }
        .onExitCommand { QuickChatPanel.shared.close() }
        .preferredColorScheme(theme.isLight ? .light : .dark)
    }
}
