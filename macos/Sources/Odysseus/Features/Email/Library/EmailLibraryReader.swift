import AppKit
import OdysseusKit
import SwiftUI
import UniformTypeIdentifiers

/// The expanded card (`_toggleCardPreview`): headers with recipient chips,
/// reply/forward/summary/translate/more actions, attachments (single file or
/// zip via NSSavePanel), the body with quoted text folded, prev/next navigation.
struct EmailLibraryReader: View {
    let store: EmailLibraryStore
    let message: EmailLibrary.Message
    let compose: (EmailLibCompose) -> Void
    let remind: (EmailLibRemindTarget) -> Void
    let delete: (EmailLibrary.Message) -> Void
    let openCalendar: () -> Void
    /// Set when the reader stands alone in its own tab or window: closes it, and
    /// hides the list navigation.
    var onClose: (() -> Void)?
    @Environment(ThemeStore.self) private var theme
    @State private var detail: LoadState<EmailLibrary.Detail> = .loading
    @State private var showRecipients = false
    @State private var summary: Panel?
    @State private var translation: Panel?
    @State private var customLanguage = ""
    @State private var askLanguage = false
    @State private var showHiddenAttachments = false
    @State private var downloading: String?
    @State private var rendered: EmailHTML.Sanitized?
    @State private var bodyHeight: CGFloat = 80
    @State private var inlined: [String: String] = [:]
    @State private var imagesDismissed = false
    @State private var loadingImages = false
    @AppStorage("odysseus.email.bubbles") private var bubbles = false
    @AppStorage("odysseus.email.summaryCollapsed") private var summaryCollapsed = false

    enum Panel: Equatable {
        case prompt, loading, text(String), failed(String)
    }

    private var folder: String { store.folderFor(message) }
    private var accountID: String? { message.accountId ?? store.accountID }

    var body: some View {
        let p = theme.palette
        VStack(spacing: 0) {
            navBar
            Rectangle().fill(p.tint(6)).frame(height: 1)
            Loadable(state: detail, retry: { Task { await load() } }) { d in
                ScrollView {
                    VStack(alignment: .leading, spacing: 12) {
                        headers(d)
                        actions(d)
                        if let summary { panel("Summary", symbol: "sparkle", state: summary, collapsed: $summaryCollapsed) { generateSummary(d) } }
                        if let translation {
                            panel("Translation", symbol: "character.bubble", state: translation, collapsed: .constant(false)) {}
                        }
                        attachments(d)
                        bodyView(d)
                    }
                    .padding(16)
                    .frame(maxWidth: .infinity, alignment: .leading)
                }
            }
        }
        .task { await load() }
        // The open email rides along as chat context (active_email_*, chat.js:1860-1875).
        .onAppear { ChatState.shared.activeEmail = .init(uid: message.uid, folder: folder, account: accountID) }
        .onDisappear {
            if ChatState.shared.activeEmail?.uid == message.uid { ChatState.shared.activeEmail = nil }
        }
        .onChange(of: bubbles) { if case let .loaded(d) = detail { render(d) } }
        .alert("Translate to", isPresented: $askLanguage) {
            TextField("Write language...", text: $customLanguage)
            Button("Translate") { if case let .loaded(d) = detail { translate(d, customLanguage) } }
            Button("Cancel", role: .cancel) {}
        }
    }

    // MARK: Navigation

    private var navBar: some View {
        let p = theme.palette
        let list = store.visible
        let i = list.firstIndex { $0.uid == message.uid }
        return HStack(spacing: 6) {
            OdyIconButton(symbol: onClose == nil ? "chevron.left" : "xmark", label: onClose == nil ? "Back to list" : "Close") { close() }
                .keyboardShortcut(.escape, modifiers: [])
            Text(message.subject.emailLibNonEmpty ?? "(no subject)")
                .font(.ody(13, .semibold)).foregroundStyle(p.fg).lineLimit(1)
            Spacer()
            if onClose == nil {
                OdyIconButton(symbol: "chevron.up", label: "Previous email") { go(list, i.map { $0 - 1 }) }
                    .keyboardShortcut(.upArrow, modifiers: [])
                    .disabled((i ?? 0) <= 0)
                OdyIconButton(symbol: "chevron.down", label: "Next email") { go(list, i.map { $0 + 1 }) }
                    .keyboardShortcut(.downArrow, modifiers: [])
                    .disabled(i.map { $0 >= list.count - 1 } ?? true)
            }
        }
        .padding(.horizontal, 10).frame(height: 38)
    }

    private func go(_ list: [EmailLibrary.Message], _ index: Int?) {
        guard let index, list.indices.contains(index) else { return }
        store.openUID = list[index].uid
    }

    private func close() {
        if let onClose { onClose(); return }
        withAnimation(Motion.fast) { store.openUID = nil }
    }

    // MARK: Load

    /// Opens with `mark_seen=true`, optimistically marking read; rolls back when the
    /// provider refuses the \Seen flag (`mark_seen_failed`) or the read fails.
    private func load() async {
        detail = .loading
        let wasUnread = !message.isRead
        if wasUnread { store.update(message.uid) { $0.isRead = true } }
        do {
            var d = try await store.client.emailLibRead(uid: message.uid, folder: folder, accountID: accountID)
            if let err = d.error { throw NSError(domain: "EmailLibrary", code: 0, userInfo: [NSLocalizedDescriptionKey: "Failed to load email: \(err)"]) }
            if d.markSeenFailed, wasUnread { store.update(message.uid) { $0.isRead = false } }
            if d.attachmentsDeferred || (message.hasAttachments && d.attachments.isEmpty) {
                d.attachments = (try? await store.client.emailLibAttachments(uid: message.uid, folder: folder, accountID: accountID)) ?? d.attachments
            }
            if let s = d.cachedSummary ?? message.cachedSummary, !s.isEmpty { summary = .text(s) }
            render(d)
            detail = .loaded(d)
        } catch {
            if wasUnread { store.update(message.uid) { $0.isRead = false } }
            detail = .failed(AppModel.describe(error))
        }
        await store.refreshUnread()
    }

    // MARK: Headers

    private func headers(_ d: EmailLibrary.Detail) -> some View {
        let p = theme.palette
        let hasRecipients = !d.to.isEmpty || !d.cc.isEmpty
        return VStack(alignment: .leading, spacing: 5) {
            HStack(spacing: 6) {
                Text("From:").font(.ody(11, .semibold)).foregroundStyle(p.muted)
                recipientChip("\(d.fromName) <\(d.fromAddress)>")
                if hasRecipients {
                    Button { withAnimation(Motion.fast) { showRecipients.toggle() } } label: {
                        Image(systemName: "chevron.down").font(.system(size: 9, weight: .bold))
                            .rotationEffect(.degrees(showRecipients ? 180 : 0)).foregroundStyle(p.muted)
                    }
                    .buttonStyle(.plain).accessibilityLabel(showRecipients ? "Hide recipients" : "Show recipients")
                }
                Spacer()
                Text(Self.longDate(d.date)).font(.ody(10)).foregroundStyle(p.muted)
            }
            if showRecipients {
                if !d.to.isEmpty { recipientLine("To:", d.to) }
                if !d.cc.isEmpty { recipientLine("Cc:", d.cc) }
            }
            if store.showTags, !EmailLibrary.visibleTags(message).isEmpty || message.isSpamVerdict {
                EmailLibTags(message: message, store: store, openCalendar: openCalendar)
            }
        }
    }

    private func recipientLine(_ label: String, _ list: String) -> some View {
        HStack(alignment: .top, spacing: 6) {
            Text(label).font(.ody(11, .semibold)).foregroundStyle(theme.palette.muted)
            EmailLibFlow(spacing: 4) {
                ForEach(EmailLibrary.splitRecipients(list), id: \.self) { recipientChip($0) }
            }
        }
    }

    /// Recipient chip popover (`_showRecipientChipPopover`): copy, or filter by this person.
    private func recipientChip(_ entry: String) -> some View {
        let p = theme.palette
        let addr = EmailLibrary.address(entry)
        let name = EmailLibrary.displayName(entry)
        return Menu {
            Text(addr)
            Button("Copy address", systemImage: "doc.on.doc") {
                NSPasteboard.general.clearContents()
                NSPasteboard.general.setString(addr, forType: .string)
                store.show("Copied \(addr)")
            }
            Button("Show emails with \(name)", systemImage: "line.3.horizontal.decrease") {
                store.openUID = nil
                store.addContactPill(EmailLibrary.Contact(name: name, address: addr))
            }
        } label: {
            Text(name.emailLibNonEmpty ?? addr).font(.ody(11, .semibold)).foregroundStyle(p.fg)
                .padding(.horizontal, 6).padding(.vertical, 2)
                .background(p.tint(6), in: .rect(cornerRadius: 5))
        }
        .menuStyle(.borderlessButton).menuIndicator(.hidden).fixedSize()
        .help(addr)
    }

    static func longDate(_ raw: String) -> String {
        guard let d = EmailLibrary.parseDate(raw) else { return raw }
        return d.formatted(.dateTime.month(.abbreviated).day().year().hour().minute())
    }

    // MARK: Actions

    private func actions(_ d: EmailLibrary.Detail) -> some View {
        HStack(spacing: 6) {
            EmailLibChip(title: "Reply", symbol: "arrowshape.turn.up.left") { compose(EmailLibCompose(uid: message.uid, forward: false)) }
            EmailLibChip(title: "Forward", symbol: "arrowshape.turn.up.right") { compose(EmailLibCompose(uid: message.uid, forward: true)) }
            EmailLibChip(title: "Summary", symbol: "sparkle", active: summary != nil) {
                withAnimation(Motion.fast) {
                    if summary != nil { summary = nil } else if let s = d.cachedSummary, !s.isEmpty { summary = .text(s) } else { summary = .prompt }
                }
            }
            Menu {
                ForEach(["English", "Swedish", "Japanese", "Spanish", "French", "German"], id: \.self) { lang in
                    Button(lang) { translate(d, lang) }
                }
                Divider()
                Button("Other language…") { askLanguage = true }
            } label: { EmailLibMenuLabel(symbol: "character.bubble", text: "Translate") }
                .menuStyle(.borderlessButton).menuIndicator(.hidden).fixedSize()
            Menu {
                EmailLibMessageMenu(store: store, message: message, compose: compose, remind: remind, delete: delete, inReader: true)
                Divider()
                Toggle("Show thread as conversation", systemImage: "bubble.left.and.bubble.right", isOn: $bubbles)
                    .disabled(d.threadTurns?.isEmpty ?? true)
            } label: { EmailLibMenuLabel(symbol: "ellipsis", text: "More") }
                .menuStyle(.borderlessButton).menuIndicator(.hidden).fixedSize()
            Spacer()
        }
    }

    // MARK: Summary / translation panels

    private func panel(_ title: String, symbol: String, state: Panel, collapsed: Binding<Bool>,
                       generate: @escaping () -> Void) -> some View {
        let p = theme.palette
        return VStack(alignment: .leading, spacing: 6) {
            Button { withAnimation(Motion.fast) { collapsed.wrappedValue.toggle() } } label: {
                HStack(spacing: 5) {
                    Image(systemName: symbol).font(.system(size: 10))
                    Text(title).font(.ody(11, .semibold))
                    Spacer()
                    Image(systemName: "chevron.down").font(.system(size: 9, weight: .bold))
                        .rotationEffect(.degrees(collapsed.wrappedValue ? -90 : 0))
                }
                .foregroundStyle(p.accent).contentShape(.rect)
            }
            .buttonStyle(.plain)
            if !collapsed.wrappedValue {
                switch state {
                case .prompt:
                    HStack {
                        Text("No AI summary generated.").font(.ody(11)).foregroundStyle(p.muted)
                        Spacer()
                        EmailLibChip(title: "Generate now", action: generate)
                    }
                case .loading:
                    HStack(spacing: 6) { ProgressView().controlSize(.small); Text("Working…").font(.ody(11)).foregroundStyle(p.muted) }
                case let .text(t):
                    Text(t).font(.ody(12)).foregroundStyle(p.fg).textSelection(.enabled).fixedSize(horizontal: false, vertical: true)
                case let .failed(e):
                    Text(e).font(.ody(11)).foregroundStyle(p.accent)
                }
            }
        }
        .padding(10)
        .background(p.accent.opacity(0.06), in: .rect(cornerRadius: 8))
        .overlay(RoundedRectangle(cornerRadius: 8).stroke(p.accent.opacity(0.3)))
    }

    private func generateSummary(_ d: EmailLibrary.Detail) {
        summary = .loading
        Task {
            do {
                let s = try await store.client.emailLibSummarize(d, folder: folder, accountID: accountID)
                summary = .text(s)
                store.update(message.uid) { $0.cachedSummary = s }
            } catch { summary = .failed(AppModel.describe(error)) }
        }
    }

    private func translate(_ d: EmailLibrary.Detail, _ language: String) {
        let lang = language.trimmingCharacters(in: .whitespaces)
        guard !lang.isEmpty else { return }
        guard !d.body.isEmpty else { store.show("No email body to translate"); return }
        translation = .loading
        Task {
            do {
                if let t = try await store.client.emailLibTranslate(body: d.body, subject: d.subject,
                                                                     from: "\(d.fromName) <\(d.fromAddress)>", language: lang) {
                    translation = .text(t)
                } else {
                    translation = nil
                    store.show("Already in \(lang)")
                }
            } catch {
                translation = nil
                store.show(AppModel.describe(error))
            }
        }
    }

    // MARK: Attachments

    @ViewBuilder private func attachments(_ d: EmailLibrary.Detail) -> some View {
        let p = theme.palette
        let visible = d.attachments.filter { !$0.isLikelySignatureImage }
        let hidden = d.attachments.filter(\.isLikelySignatureImage)
        let related = d.relatedAttachments.filter { !$0.isLikelySignatureImage }
        if !d.attachments.isEmpty || !related.isEmpty {
            VStack(alignment: .leading, spacing: 6) {
                HStack {
                    SectionHeader(visible.isEmpty && related.isEmpty ? "Hidden inline attachments (\(hidden.count))"
                                  : "Attachments (\(visible.count + related.count))")
                    Spacer()
                    if visible.count > 1 {
                        EmailLibChip(title: downloading == "zip" ? "Zipping…" : "Download all", symbol: "arrow.down.circle") {
                            Task { await downloadZip() }
                        }
                        .disabled(downloading != nil)
                        .help("Download all attachments as a .zip")
                    }
                }
                EmailLibFlow(spacing: 5) { ForEach(visible) { attachmentChip($0, d) } }
                if !related.isEmpty {
                    Text("From earlier in this thread").font(.ody(10)).foregroundStyle(p.muted)
                    EmailLibFlow(spacing: 5) { ForEach(related) { attachmentChip($0, d) } }
                }
                if !hidden.isEmpty {
                    DisclosureGroup(isExpanded: $showHiddenAttachments) {
                        EmailLibFlow(spacing: 5) { ForEach(hidden) { attachmentChip($0, d).opacity(0.6) } }
                    } label: {
                        Text("Filtered inline images / signature files").font(.ody(10)).foregroundStyle(p.muted)
                    }
                }
            }
        }
    }

    private func attachmentChip(_ a: EmailLibrary.Attachment, _ d: EmailLibrary.Detail) -> some View {
        HStack(spacing: 2) {
            downloadChip(a, d)
            if EmailLibrary.opensAsDocument(a.filename), store.openDocument != nil {
                EmailLibChip(title: downloading == "open:\(a.id)" ? "Opening…" : "Open", symbol: "doc.text") {
                    Task { await openAsDocument(a) }
                }
                .disabled(downloading != nil)
                .help("Open in document editor")
            }
        }
    }

    /// `attachment-as-doc`: PDF, DOCX, text and .eml attachments become documents.
    private func openAsDocument(_ a: EmailLibrary.Attachment) async {
        downloading = "open:\(a.id)"
        defer { downloading = nil }
        do {
            let id = try await store.client.emailLibAttachmentAsDoc(uid: a.sourceUid ?? message.uid, index: a.index,
                                                                    folder: a.sourceFolder ?? folder, accountID: accountID)
            store.openDocument?(id)
        } catch { store.show("Couldn't open \(a.filename): \(AppModel.describe(error))") }
    }

    private func downloadChip(_ a: EmailLibrary.Attachment, _ d: EmailLibrary.Detail) -> some View {
        let p = theme.palette
        return Button { Task { await download(a, d) } } label: {
            HStack(spacing: 5) {
                Image(systemName: downloading == a.id ? "arrow.down.circle" : "paperclip").font(.system(size: 10))
                Text(a.filename).font(.ody(11)).lineLimit(1)
                if let size = a.size { Text("\(max(1, size / 1024)) KB").font(.ody(9)).foregroundStyle(p.muted) }
            }
            .foregroundStyle(p.fg)
            .padding(.horizontal, 8).padding(.vertical, 4)
            .background(p.tint(5), in: .rect(cornerRadius: 6))
            .overlay(RoundedRectangle(cornerRadius: 6).stroke(p.border))
        }
        .buttonStyle(.plain)
        .help("Save \(a.filename)")
        .disabled(downloading != nil)
    }

    private func download(_ a: EmailLibrary.Attachment, _ d: EmailLibrary.Detail) async {
        guard let url = Self.savePanel(a.filename) else { return }
        downloading = a.id
        defer { downloading = nil }
        do {
            let data = try await store.client.emailLibAttachmentData(uid: a.sourceUid ?? message.uid, index: a.index,
                                                                     folder: a.sourceFolder ?? folder, accountID: accountID)
            try data.write(to: url, options: .atomic)
            store.show("Saved \(url.lastPathComponent)")
        } catch { store.show("Download failed: \(AppModel.describe(error))") }
    }

    private func downloadZip() async {
        guard let url = Self.savePanel("email-\(message.uid)-attachments.zip", type: .zip) else { return }
        downloading = "zip"
        defer { downloading = nil }
        do {
            let data = try await store.client.emailLibAttachmentsZip(uid: message.uid, folder: folder, accountID: accountID)
            try data.write(to: url, options: .atomic)
            store.show("Saved \(url.lastPathComponent)")
        } catch { store.show("Download failed: \(AppModel.describe(error))") }
    }

    static func savePanel(_ name: String, type: UTType? = nil) -> URL? {
        let panel = NSSavePanel()
        panel.nameFieldStringValue = name
        if let type { panel.allowedContentTypes = [type] }
        panel.canCreateDirectories = true
        return panel.runModal() == .OK ? panel.url : nil
    }

    // MARK: Body

    /// Builds the folded body once per input change (it runs a dozen regexes).
    private func render(_ d: EmailLibrary.Detail) {
        rendered = EmailHTML.sanitize(EmailLibraryBody.render(d, mine: store.myAddresses, bubbles: bubbles), inlined: inlined)
    }

    @ViewBuilder private func bodyView(_ d: EmailLibrary.Detail) -> some View {
        let p = theme.palette
        let hidden = imagesDismissed ? [] : (rendered?.blockedImages ?? []) + (rendered?.inlineImages ?? [])
        VStack(alignment: .leading, spacing: 0) {
            if !hidden.isEmpty {
                HStack(spacing: 8) {
                    Image(systemName: "photo").font(.system(size: 10)).foregroundStyle(p.muted)
                    Text("\(hidden.count) hidden inline image\(hidden.count == 1 ? "" : "s")").font(.ody(11)).foregroundStyle(p.muted)
                    Spacer()
                    EmailLibChip(title: "Dismiss") { imagesDismissed = true }
                    EmailLibChip(title: loadingImages ? "Loading…" : "Load all", symbol: "arrow.down.circle") {
                        Task { await loadImages(Set(hidden), d) }
                    }
                    .disabled(loadingImages)
                    .help("Remote images can tell the sender you opened this email")
                }
                .padding(.horizontal, 12).padding(.vertical, 6)
                .background(p.tint(4))
            }
            if d.body.isEmpty, d.bodyHtml?.isEmpty ?? true {
                Text("(no text content)").font(.ody(12)).foregroundStyle(p.muted).padding(12)
            } else if let rendered {
                let html = imagesDismissed ? "<div class=\"ody-img-ph-hidden\">\(rendered.html)</div>" : rendered.html
                EmailLibraryWebBody(html: html, colors: p.colors, height: $bodyHeight)
                    .frame(height: max(40, bodyHeight))
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(p.panel, in: .rect(cornerRadius: 8))
        .clipShape(.rect(cornerRadius: 8))
        .overlay(RoundedRectangle(cornerRadius: 8).stroke(p.border.opacity(0.7)))
    }

    /// "Load all": `cid:` images through `/api/email/inline-image`, remote ones
    /// directly (no cookies, no referrer), inlined as data URIs.
    private func loadImages(_ sources: Set<String>, _ d: EmailLibrary.Detail) async {
        loadingImages = true
        defer { loadingImages = false }
        let client = store.client, uid = message.uid, folder = folder, account = accountID
        var found: [String: String] = [:]
        await withTaskGroup(of: (String, String?).self) { group in
            for src in sources {
                group.addTask {
                    if src.lowercased().hasPrefix("cid:") {
                        let cid = src.dropFirst(4).trimmingCharacters(in: CharacterSet(charactersIn: "<> "))
                        guard let (data, mime) = try? await client.emailLibInlineImage(uid: uid, cid: cid, folder: folder, accountID: account)
                        else { return (src, nil) }
                        return (src, "data:\(mime);base64,\(data.base64EncodedString())")
                    }
                    guard let url = URL(string: src),
                          let (data, response) = try? await URLSession(configuration: .ephemeral).data(from: url),
                          let mime = (response as? HTTPURLResponse)?.mimeType, mime.hasPrefix("image/")
                    else { return (src, nil) }
                    return (src, "data:\(mime);base64,\(data.base64EncodedString())")
                }
            }
            for await (src, uri) in group { if let uri { found[src] = uri } }
        }
        if found.count < sources.count { store.show("\(sources.count - found.count) image\(sources.count - found.count == 1 ? "" : "s") failed to load") }
        inlined.merge(found) { $1 }
        render(d)
    }
}

/// Wrapping row for chips (recipients, attachments).
struct EmailLibFlow: Layout {
    var spacing: CGFloat = 4

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        let rows = arrange(proposal.width ?? .infinity, subviews)
        return CGSize(width: rows.map(\.width).max() ?? 0, height: rows.last.map { $0.y + $0.height } ?? 0)
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        for row in arrange(bounds.width, subviews) {
            var x = bounds.minX
            for i in row.items {
                let size = subviews[i].sizeThatFits(.unspecified)
                subviews[i].place(at: CGPoint(x: x, y: bounds.minY + row.y), proposal: ProposedViewSize(size))
                x += size.width + spacing
            }
        }
    }

    private func arrange(_ width: CGFloat, _ subviews: Subviews) -> [(items: [Int], y: CGFloat, width: CGFloat, height: CGFloat)] {
        var rows: [(items: [Int], y: CGFloat, width: CGFloat, height: CGFloat)] = []
        var cur: [Int] = [], x: CGFloat = 0, y: CGFloat = 0, h: CGFloat = 0
        for i in subviews.indices {
            let s = subviews[i].sizeThatFits(.unspecified)
            if !cur.isEmpty, x + s.width > width {
                rows.append((cur, y, x - spacing, h))
                y += h + spacing
                cur = []; x = 0; h = 0
            }
            cur.append(i); x += s.width + spacing; h = max(h, s.height)
        }
        if !cur.isEmpty { rows.append((cur, y, x - spacing, h)) }
        return rows
    }
}
