import AppKit
import OdysseusKit
import SwiftUI

/// Compose, reply (and reply all) or forward, presented as a sheet by the email screens.
/// `replyToMessageID` is `[accountID|][folder:]uid` (see `EmailMessageRef`); build it with
/// `EmailComposeView.messageID(uid:folder:accountID:)`. A bare uid means INBOX.
struct EmailComposeView: View {
    let model: AppModel
    var replyToMessageID: String? = nil
    var forward = false

    var body: some View {
        EmailComposeScreen(app: model, compose: EmailComposeModel(client: model.client, replyTo: replyToMessageID, forward: forward))
    }

    static func messageID(uid: String, folder: String = "INBOX", accountID: String? = nil) -> String {
        EmailMessageRef(uid: uid, folder: folder, accountID: accountID).string
    }
}

/// The compose form (web: document.js email doc — header fields, WYSIWYG body, footer
/// with Close and the Send split menu).
struct EmailComposeScreen: View {
    @Environment(ThemeStore.self) private var theme
    @Environment(\.dismiss) private var dismiss
    let app: AppModel
    @State var compose: EmailComposeModel

    @State private var dropTargeted = false
    @State private var showAI = false
    @State private var aiHint = ""
    @State private var showSchedule = false
    @State private var scheduleDate = Date.now.addingTimeInterval(3600)
    @State private var pendingSchedule = false
    @State private var quoteOpen = false
    @FocusState private var bodyFocused: Bool

    var body: some View {
        FeatureScreen(compose.title, symbol: symbol) {
            OdyIconButton(symbol: "xmark", label: "Close") { close() }
        } content: {
            switch compose.phase {
            case .loading:
                ProgressView().controlSize(.small).frame(maxWidth: .infinity, maxHeight: .infinity)
            case let .failed(message):
                VStack(spacing: 10) {
                    Text(message).font(.ody(12)).foregroundStyle(theme.palette.muted).multilineTextAlignment(.center)
                    HStack { OdyButton("Close") { dismiss() }; OdyButton("Retry") { Task { await compose.load() } } }
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            case .ready:
                form
            }
        }
        .background(theme.palette.bg)
        .frame(minWidth: 620, idealWidth: 720, minHeight: 520, idealHeight: 660)
        .task { await compose.load() }
        .onDisappear { compose.persistNow() }
        .confirmationDialog("No attachments found", isPresented: $compose.confirmNoAttachment) {
            Button(pendingSchedule ? "Schedule anyway" : "Send anyway") {
                if pendingSchedule { showSchedule = true } else { send(force: true) }
            }
            Button("Go back", role: .cancel) {}
        } message: {
            Text("Your message mentions an attachment, but nothing is attached.")
        }
    }

    private var symbol: String {
        switch compose.kind {
        case .new: "square.and.pencil"
        case .reply: compose.replyAll ? "arrowshape.turn.up.left.2" : "arrowshape.turn.up.left"
        case .forward: "arrowshape.turn.up.right"
        }
    }

    // MARK: Form

    private var form: some View {
        let p = theme.palette
        return VStack(spacing: 0) {
            if compose.restoredDraft { restoredBanner }
            headerFields.padding(.horizontal, 16).zIndex(1)
            if !compose.draft.attachments.isEmpty || compose.uploads > 0 { attachmentChips }
            editorToolbar
            ZStack(alignment: .topLeading) {
                TextEditor(text: $compose.draft.body)
                    .font(.ody(12))
                    .scrollContentBackground(.hidden)
                    .focused($bodyFocused)
                    .padding(.horizontal, 11).padding(.vertical, 8)
                    .accessibilityLabel("Message body")
                if compose.draft.body.isEmpty {
                    Text(compose.aiBusy ? "Drafting AI reply…" : "Write your message…")
                        .font(.ody(12)).foregroundStyle(p.muted)
                        .padding(.horizontal, 16).padding(.vertical, 8)
                        .allowsHitTesting(false)
                }
            }
            .frame(maxHeight: .infinity)
            if !compose.draft.quote.isEmpty { quoteFold }
            statusLine
            footer
        }
        .overlay {
            if dropTargeted {
                RoundedRectangle(cornerRadius: 10).stroke(p.accent, style: StrokeStyle(lineWidth: 2, dash: [6, 4]))
                    .background(p.accent.opacity(0.06), in: .rect(cornerRadius: 10))
                    .overlay { Label("Drop to attach", systemImage: "paperclip").font(.ody(13, .semibold)).foregroundStyle(p.accent) }
                    .padding(6)
                    .allowsHitTesting(false)
            }
        }
        .dropDestination(for: URL.self) { urls, _ in
            let files = urls.filter(\.isFileURL)
            guard !files.isEmpty else { return false }
            Task { await compose.attach(files) }
            return true
        } isTargeted: { dropTargeted = $0 }
        .task {
            guard compose.kind == .reply else { return }
            try? await Task.sleep(for: .milliseconds(150))
            bodyFocused = true
        }
    }

    private var restoredBanner: some View {
        let p = theme.palette
        return HStack(spacing: 8) {
            Image(systemName: "clock.arrow.circlepath").font(.system(size: 11))
            Text("Restored your unsent draft").font(.ody(11))
            Spacer()
            Button("Start over") { compose.discardRestored() }
                .buttonStyle(.plain).font(.ody(11, .semibold)).foregroundStyle(p.accent)
        }
        .foregroundStyle(p.muted)
        .padding(.horizontal, 16).padding(.vertical, 6)
        .background(p.tint(4))
    }

    @ViewBuilder private var headerFields: some View {
        let p = theme.palette
        VStack(spacing: 0) {
            if compose.accounts.count > 1 {
                ComposeFieldRow("From") {
                    Picker("From", selection: $compose.draft.accountID) {
                        ForEach(compose.accounts) { a in
                            Text(a.fromAddress.isEmpty ? a.label : "\(a.label) <\(a.fromAddress)>").tag(Optional(a.id))
                        }
                    }
                    .labelsHidden().pickerStyle(.menu).font(.ody(12)).fixedSize()
                    Spacer()
                }
            }
            RecipientField(label: "To", text: $compose.draft.to, client: compose.client,
                           placeholder: "recipient@example.com", autofocus: compose.kind != .reply) {
                if compose.canReplyAll {
                    Toggle("Reply all", isOn: $compose.replyAll).toggleStyle(.ody).font(.ody(11)).fixedSize()
                }
                if !compose.showCcBcc {
                    Button("Cc") { withAnimation(Motion.fast) { compose.showCcBcc = true } }
                        .buttonStyle(.plain).font(.ody(11, .semibold)).foregroundStyle(p.muted)
                        .help("Show Cc/Bcc")
                }
            }
            .zIndex(3)
            if compose.showCcBcc {
                RecipientField(label: "Cc", text: $compose.draft.cc, client: compose.client, placeholder: "cc@example.com") {
                    hideCcBcc
                }
                .zIndex(2)
                RecipientField(label: "Bcc", text: $compose.draft.bcc, client: compose.client, placeholder: "bcc@example.com") {
                    hideCcBcc
                }
                .zIndex(1)
            }
            ComposeFieldRow("Subject") {
                TextField("", text: $compose.draft.subject)
                    .textFieldStyle(.plain).font(.ody(12)).accessibilityLabel("Subject")
                    .onSubmit { bodyFocused = true }
            }
        }
    }

    private var hideCcBcc: some View {
        OdyIconButton(symbol: "xmark", label: "Hide Cc/Bcc") {
            withAnimation(Motion.fast) {
                compose.showCcBcc = false
                compose.draft.cc = ""
                compose.draft.bcc = ""
            }
        }
    }

    private var attachmentChips: some View {
        let p = theme.palette
        return ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 6) {
                ForEach(compose.draft.attachments) { att in
                    HStack(spacing: 5) {
                        Image(systemName: "paperclip").font(.system(size: 10))
                        Text(att.filename).font(.ody(11)).lineLimit(1).truncationMode(.middle).frame(maxWidth: 200)
                        if att.size > 0 {
                            Text(ByteCountFormatter.string(fromByteCount: Int64(att.size), countStyle: .file))
                                .font(.ody(10)).foregroundStyle(p.muted)
                        }
                        Button { compose.remove(att) } label: {
                            Image(systemName: "xmark").font(.system(size: 9, weight: .semibold))
                        }
                        .buttonStyle(.plain).foregroundStyle(p.muted)
                        .help("Remove").accessibilityLabel("Remove \(att.filename)")
                    }
                    .padding(.horizontal, 8).padding(.vertical, 4)
                    .background(p.tint(6), in: .rect(cornerRadius: 6))
                    .overlay(RoundedRectangle(cornerRadius: 6).stroke(p.border))
                    .help(att.filename)
                }
                if compose.uploads > 0 { ProgressView().controlSize(.mini) }
            }
            .padding(.horizontal, 16).padding(.vertical, 8)
        }
    }

    private var editorToolbar: some View {
        let p = theme.palette
        return HStack(spacing: 4) {
            Button { showAI.toggle() } label: {
                HStack(spacing: 4) {
                    if compose.aiBusy { ProgressView().controlSize(.mini) } else { Image(systemName: "sparkle").foregroundStyle(p.accent) }
                    Text(compose.aiBusy ? "Drafting…" : (compose.kind == .new ? "AI draft" : "AI reply"))
                }
                .font(.ody(11, .medium))
                .padding(.horizontal, 8).padding(.vertical, 4)
                .background(p.tint(showAI ? 10 : 5), in: .rect(cornerRadius: 6))
            }
            .buttonStyle(.plain)
            .disabled(compose.aiBusy)
            .help("Draft with AI (optional context)")
            .popover(isPresented: $showAI, arrowEdge: .bottom) { aiPopover }
            OdyIconButton(symbol: "paperclip", label: "Attach files") { pickFiles() }
            Spacer()
        }
        .padding(.horizontal, 12).padding(.vertical, 4)
        .overlay(alignment: .bottom) { Rectangle().fill(p.tint(8)).frame(height: 1) }
    }

    private var aiPopover: some View {
        VStack(alignment: .leading, spacing: 8) {
            SectionHeader(compose.kind == .new ? "What should it say?" : "Context (optional)")
            OdyTextArea(compose.kind == .new ? "e.g. invite Ann to lunch on Friday" : "e.g. accept, suggest Thursday instead",
                        text: $aiHint, minHeight: 60)
            HStack {
                Spacer()
                OdyButton("Draft", prominent: true) {
                    showAI = false
                    Task { await compose.aiDraft(hint: aiHint, model: app.model?.name) }
                }
                .keyboardShortcut(.return, modifiers: .command)
            }
        }
        .padding(12)
        .frame(width: 280)
    }

    private var quoteFold: some View {
        let p = theme.palette
        let folded = EmailCompose.foldSignature(compose.draft.quote, hint: compose.source?.senderSignature)
        return VStack(alignment: .leading, spacing: 0) {
            Rectangle().fill(p.tint(8)).frame(height: 1)
            Button { withAnimation(Motion.fast) { quoteOpen.toggle() } } label: {
                HStack(spacing: 6) {
                    Image(systemName: compose.kind == .forward ? "arrowshape.turn.up.right" : "arrowshape.turn.up.left")
                        .font(.system(size: 10))
                    Text(compose.kind == .forward ? "Forwarded" : "Earlier reply").font(.ody(11, .semibold))
                    Text(compose.quoteSummary).font(.ody(11)).foregroundStyle(p.muted).lineLimit(1)
                    Spacer()
                    Image(systemName: "chevron.down").font(.system(size: 9, weight: .semibold))
                        .rotationEffect(.degrees(quoteOpen ? 180 : 0))
                }
                .padding(.horizontal, 16).padding(.vertical, 7)
                .contentShape(.rect)
            }
            .buttonStyle(.plain)
            .accessibilityLabel(quoteOpen ? "Hide quoted message" : "Show quoted message")
            if quoteOpen {
                ScrollView {
                    VStack(alignment: .leading, spacing: 6) {
                        Text(folded.body).font(.ody(11)).foregroundStyle(p.muted).textSelection(.enabled)
                        if let sig = folded.signature { SignatureFold(text: sig) }
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(.horizontal, 16).padding(.bottom, 8)
                }
                .frame(maxHeight: 180)
            }
        }
        .background(p.tint(3))
    }

    @ViewBuilder private var statusLine: some View {
        let p = theme.palette
        if let error = compose.error {
            HStack(spacing: 6) {
                Image(systemName: "exclamationmark.triangle.fill").font(.system(size: 11))
                Text(error).font(.ody(11)).textSelection(.enabled)
                Spacer()
                OdyIconButton(symbol: "xmark", label: "Dismiss error") { compose.error = nil }
            }
            .foregroundStyle(p.accent)
            .padding(.horizontal, 16).padding(.vertical, 4)
            .background(p.accent.opacity(0.08))
        } else if let notice = compose.notice {
            HStack(spacing: 6) {
                Image(systemName: "checkmark.circle").font(.system(size: 11))
                Text(notice).font(.ody(11))
                Spacer()
            }
            .foregroundStyle(p.muted)
            .padding(.horizontal, 16).padding(.vertical, 6)
            .task(id: notice) {
                try? await Task.sleep(for: .seconds(4))
                if compose.notice == notice { compose.notice = nil }
            }
        }
    }

    private var footer: some View {
        let p = theme.palette
        return HStack(spacing: 8) {
            OdyButton("Close") { close() }
                .keyboardShortcut(.cancelAction)
            if let saved = compose.savedLocally {
                Text("Saved \(saved.formatted(date: .omitted, time: .shortened))")
                    .font(.ody(10)).foregroundStyle(p.muted)
            }
            Spacer()
            sendSplit
        }
        .padding(.horizontal, 16).padding(.vertical, 10)
        .overlay(alignment: .top) { Rectangle().fill(p.tint(8)).frame(height: 1) }
    }

    private var sendSplit: some View {
        let p = theme.palette
        return HStack(spacing: 0) {
            Button { send(force: false) } label: {
                HStack(spacing: 6) {
                    if compose.sending { ProgressView().controlSize(.mini) } else { Image(systemName: "paperplane").font(.system(size: 11)) }
                    Text(compose.sending ? "Sending" : "Send").font(.ody(12, .semibold))
                }
                .padding(.leading, 12).padding(.trailing, 10).padding(.vertical, 6)
                .contentShape(.rect)
            }
            .buttonStyle(.plain)
            .keyboardShortcut(.return, modifiers: .command)
            .help("Send (⌘↩)")
            Rectangle().fill(p.accent.opacity(0.4)).frame(width: 1, height: 18)
            Menu {
                Button("Save Draft to Mailbox", systemImage: "square.and.arrow.down") { Task { await compose.saveToMailbox() } }
                    .disabled(compose.savingDraft)
                Button("Schedule Send…", systemImage: "clock") {
                    pendingSchedule = true
                    if compose.readyToSend(force: false) { showSchedule = true }
                }
                if compose.kind != .new {
                    Button("Mark Original Unread", systemImage: "circle.inset.filled") {
                        Task { if await compose.markSourceUnread() { close() } }
                    }
                }
                Divider()
                Button("Discard Draft", systemImage: "trash", role: .destructive) {
                    compose.discard()
                    dismiss()
                }
            } label: {
                Image(systemName: "chevron.down").font(.system(size: 10, weight: .semibold))
            }
            .menuStyle(.button).menuIndicator(.hidden).buttonStyle(.plain)
            .fixedSize()
            .padding(.horizontal, 8)
            .accessibilityLabel("More send options")
            .popover(isPresented: $showSchedule, arrowEdge: .top) { schedulePopover }
        }
        .foregroundStyle(p.accent)
        .background(p.accent.opacity(0.15), in: .rect(cornerRadius: 6))
        .overlay(RoundedRectangle(cornerRadius: 6).stroke(p.accent.opacity(0.6)))
        .disabled(compose.sending || compose.uploads > 0)
        .opacity(compose.uploads > 0 ? 0.6 : 1)
    }

    private var schedulePopover: some View {
        VStack(alignment: .leading, spacing: 10) {
            SectionHeader("Quick presets")
            HStack(spacing: 6) {
                ForEach(SchedulePreset.allCases, id: \.self) { preset in
                    OdyButton(preset.title) { scheduleDate = preset.date() }
                }
            }
            SectionHeader("Or pick a time")
            DatePicker("Send at", selection: $scheduleDate, in: Date.now..., displayedComponents: [.date, .hourAndMinute])
                .labelsHidden().font(.ody(12))
            HStack {
                Spacer()
                OdyButton("Cancel") { showSchedule = false }
                OdyButton("Schedule", prominent: true) {
                    Task {
                        if await compose.schedule(at: scheduleDate) {
                            showSchedule = false
                            dismiss()
                        }
                    }
                }
            }
        }
        .padding(14)
    }

    // MARK: Actions

    private func send(force: Bool) {
        pendingSchedule = false
        Task { if await compose.send(force: force) { dismiss() } }
    }

    private func close() {
        compose.persistNow()
        dismiss()
    }

    private func pickFiles() {
        let panel = NSOpenPanel()
        panel.allowsMultipleSelection = true
        panel.canChooseDirectories = false
        panel.prompt = "Attach"
        guard panel.runModal() == .OK else { return }
        Task { await compose.attach(panel.urls) }
    }
}

/// A folded trailing signature / disclaimer inside quoted text (web: `.email-sig-fold`).
/// Candidate for promotion: the email reader folds signatures the same way.
struct SignatureFold: View {
    @Environment(ThemeStore.self) private var theme
    let text: String
    @State private var open = false

    var body: some View {
        let p = theme.palette
        VStack(alignment: .leading, spacing: 4) {
            Button { withAnimation(Motion.fast) { open.toggle() } } label: {
                HStack(spacing: 4) {
                    Text("Signature").font(.ody(10, .semibold))
                    Image(systemName: "chevron.down").font(.system(size: 8, weight: .semibold))
                        .rotationEffect(.degrees(open ? 180 : 0))
                }
                .foregroundStyle(p.muted)
                .padding(.horizontal, 6).padding(.vertical, 2)
                .background(p.tint(6), in: .rect(cornerRadius: 6))
            }
            .buttonStyle(.plain)
            .accessibilityLabel(open ? "Hide signature" : "Show signature")
            if open { Text(text).font(.ody(10)).foregroundStyle(p.muted).textSelection(.enabled) }
        }
    }
}

/// Schedule Send presets (document.js `_scheduleSend`).
enum SchedulePreset: CaseIterable {
    case oneHour, threeHours, tomorrow, monday

    var title: String {
        switch self {
        case .oneHour: "In 1 hour"
        case .threeHours: "In 3 hours"
        case .tomorrow: "Tomorrow 9am"
        case .monday: "Monday 9am"
        }
    }

    func date(from now: Date = .now, calendar: Calendar = .current) -> Date {
        switch self {
        case .oneHour: return now.addingTimeInterval(3600)
        case .threeHours: return now.addingTimeInterval(3 * 3600)
        case .tomorrow:
            let day = calendar.date(byAdding: .day, value: 1, to: now)!
            return calendar.date(bySettingHour: 9, minute: 0, second: 0, of: day)!
        case .monday:
            let next = calendar.nextDate(after: now, matching: DateComponents(weekday: 2), matchingPolicy: .nextTime)!
            return calendar.date(bySettingHour: 9, minute: 0, second: 0, of: next)!
        }
    }
}
