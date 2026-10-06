import AppKit
import OdysseusKit
import SwiftUI

/// Inbox: account + folder pickers and the message list on the left, the
/// reader on the right (web: static/js/emailInbox.js list, emailLibrary.js reader).
struct EmailInboxView: View {
    @Environment(ThemeStore.self) private var theme
    let inbox: EmailInboxModel
    let compose: (EmailComposeRequest) -> Void
    @State private var confirmDelete: EmailSummary?

    var body: some View {
        let p = theme.palette
        HStack(spacing: 0) {
            listColumn.frame(width: 340)
            Rectangle().fill(p.tint(8)).frame(width: 1)
            readerColumn.frame(maxWidth: .infinity, maxHeight: .infinity)
        }
        .onAppear { inbox.textColor = NSColor(p.fg) }
        .task { await inbox.start() }
        .onChange(of: theme.name) {
            inbox.textColor = NSColor(theme.palette.fg)
            inbox.rerender()
        }
        .confirmationDialog("Delete \u{201C}\(confirmDelete?.subject ?? "(no subject)")\u{201D}?",
                            isPresented: Binding(get: { confirmDelete != nil }, set: { if !$0 { confirmDelete = nil } })) {
            Button("Delete", role: .destructive) {
                if let email = confirmDelete { Task { await inbox.perform(.trash, on: email) } }
            }
        }
        .alert("Email", isPresented: Binding(get: { inbox.error != nil }, set: { if !$0 { inbox.error = nil } })) {
        } message: { Text(inbox.error ?? "") }
    }

    // MARK: List

    private var listColumn: some View {
        let p = theme.palette
        return VStack(spacing: 0) {
            HStack(spacing: 6) {
                if !inbox.accounts.isEmpty {
                    PickerMenu(title: inbox.activeAccount?.label ?? "Account", help: "Account") {
                        ForEach(inbox.accounts) { a in
                            Button(a.label + (a.isDefault == true ? " (default)" : "")) {
                                Task { await inbox.selectAccount(a.id) }
                            }
                        }
                    }
                }
                PickerMenu(title: EmailInboxModel.displayName(inbox.folder), help: "Folder") {
                    let sorted = EmailInboxModel.sortedFolders(inbox.folders)
                    ForEach(sorted.priority, id: \.self) { folderButton($0) }
                    if !sorted.priority.isEmpty && !sorted.others.isEmpty { Divider() }
                    ForEach(sorted.others, id: \.self) { folderButton($0) }
                }
                Spacer(minLength: 0)
                if inbox.refreshing {
                    ProgressView().controlSize(.small).frame(width: 26, height: 26)
                } else {
                    OdyIconButton(symbol: "arrow.clockwise", label: "Refresh") { Task { await inbox.refresh() } }
                }
            }
            .padding(.horizontal, 10).padding(.vertical, 8)

            if let filter = inbox.senderFilter {
                HStack(spacing: 6) {
                    Text("From: \(filter.label)").font(.ody(11)).lineLimit(1).truncationMode(.tail)
                    Spacer(minLength: 0)
                    Button { Task { await inbox.clearSenderFilter() } } label: {
                        Image(systemName: "xmark").font(.system(size: 9, weight: .semibold))
                    }
                    .buttonStyle(.plain).accessibilityLabel("Clear sender filter")
                }
                .padding(.horizontal, 8).padding(.vertical, 4)
                .background(p.accent.opacity(0.14), in: .rect(cornerRadius: 12))
                .overlay(RoundedRectangle(cornerRadius: 12).stroke(p.accent.opacity(0.4)))
                .padding(.horizontal, 10).padding(.bottom, 6)
            }
            Rectangle().fill(p.tint(8)).frame(height: 1)

            Loadable(state: inbox.list, retry: { Task { await inbox.loadList() } }) { _ in
                if inbox.emails.isEmpty {
                    EmptyState(symbol: "tray", title: inbox.senderFilter.map { "No emails from \($0.label)" } ?? "No emails",
                               detail: inbox.accounts.isEmpty ? "Set up an account in Settings › Integrations." : nil)
                } else {
                    ScrollView {
                        LazyVStack(spacing: 2) {
                            ForEach(inbox.emails) { email in
                                EmailRow(email: email, selected: email.uid == inbox.selectedUID,
                                         urgency: inbox.urgency?.entry(uid: email.uid)) {
                                    Task { await inbox.open(email) }
                                }
                                .contextMenu { menu(for: email) }
                            }
                            if inbox.hasMore {
                                OdyButton("Load more") { Task { await inbox.loadMore() } }.padding(.vertical, 8)
                            }
                        }
                        .padding(6)
                    }
                }
            }
        }
    }

    private func folderButton(_ name: String) -> some View {
        Button(EmailInboxModel.displayName(name)) { Task { await inbox.selectFolder(name) } }
    }

    @ViewBuilder
    private func menu(for email: EmailSummary) -> some View {
        Button("Open") { Task { await inbox.open(email) } }
        Button("Reply") { compose(EmailComposeRequest(replyTo: email.uid)) }
        Button("Forward") { compose(EmailComposeRequest(replyTo: email.uid, forward: true)) }
        Divider()
        actionButtons(for: email)
        if !email.sender.isEmpty {
            Button("Show all from \(email.sender)") { Task { await inbox.filterBySender(email) } }
        }
        Divider()
        Button("Archive") { Task { await inbox.perform(.archive, on: email) } }
        Button("Delete", role: .destructive) { confirmDelete = email }
    }

    @ViewBuilder
    private func actionButtons(for email: EmailSummary) -> some View {
        Button(email.isRead ? "Mark as unread" : "Mark as read") {
            Task { await inbox.perform(email.isRead ? .markUnread : .markRead, on: email) }
        }
        Button(email.isFlagged ? "Remove star" : "Star") { Task { await inbox.perform(.star(!email.isFlagged), on: email) } }
        Button(email.isAnswered ? "Mark not done" : "Mark done") {
            Task { await inbox.perform(email.isAnswered ? .clearAnswered : .markAnswered, on: email) }
        }
        if email.isSpamVerdict { Button("Not spam") { Task { await inbox.perform(.notSpam, on: email) } } }
    }

    // MARK: Reader

    @ViewBuilder
    private var readerColumn: some View {
        if let state = inbox.reader {
            Loadable(state: state, retry: retryRead) { r in
                EmailReader(reader: r, inbox: inbox, compose: compose) { confirmDelete = r.summary }
            }
        } else {
            EmptyState(symbol: "envelope.open", title: "No message selected", detail: "Choose a message from the list.")
        }
    }

    private func retryRead() {
        guard let uid = inbox.selectedUID, let email = inbox.emails.first(where: { $0.uid == uid }) else { return }
        Task { await inbox.open(email) }
    }
}

/// Compact menu button (web: `.email-folder-select`, account chips).
private struct PickerMenu<Items: View>: View {
    @Environment(ThemeStore.self) private var theme
    let title: String
    let help: String
    @ViewBuilder var items: Items

    var body: some View {
        let p = theme.palette
        Menu { items } label: {
            HStack(spacing: 4) {
                Text(title).font(.ody(11)).lineLimit(1).truncationMode(.middle)
                Image(systemName: "chevron.down").font(.system(size: 8, weight: .semibold)).foregroundStyle(p.muted)
            }
            .foregroundStyle(p.fg)
            .padding(.horizontal, 8).frame(height: 26)
            .overlay(RoundedRectangle(cornerRadius: 6).stroke(p.border))
            .contentShape(.rect)
        }
        .menuStyle(.button).buttonStyle(.plain).menuIndicator(.hidden).fixedSize()
        .help(help).accessibilityLabel("\(help): \(title)")
    }
}

/// Deterministic pastel per sender (emailInbox.js `_senderColor`: hsl(h, 55%, 65%)).
func emailSenderColor(_ name: String) -> Color {
    var hash: Int32 = 0
    for unit in name.lowercased().utf16 { hash = (hash << 5) &- hash &+ Int32(unit) }
    let hue = Double(((Int(hash) % 360) + 360) % 360) / 360
    return Color(hue: hue, saturation: 0.457, brightness: 0.8425)  // HSL 55%/65% in HSB
}

/// Tags that a reply makes moot (emailInbox.js `_DONE_RESPONSE_TAGS`).
private let doneResponseTags: Set<String> = ["urgent", "reply-soon", "action-needed"]

private struct EmailRow: View {
    @Environment(ThemeStore.self) private var theme
    let email: EmailSummary
    let selected: Bool
    let urgency: EmailUrgencyState.Entry?
    let open: () -> Void

    var body: some View {
        let p = theme.palette
        let color = emailSenderColor(email.sender)
        OdyRow(selected: selected, action: open) {
            Text(String(email.sender.first ?? "?").uppercased())
                .font(.ody(12, .semibold)).foregroundStyle(p.panel)
                .frame(width: 28, height: 28).background(color, in: .circle)
                .frame(maxHeight: .infinity, alignment: .top)
            VStack(alignment: .leading, spacing: 3) {
                HStack(alignment: .firstTextBaseline, spacing: 8) {
                    Text(email.sender).font(.ody(12, email.isRead ? .regular : .semibold))
                        .foregroundStyle(color).lineLimit(1)
                    Spacer(minLength: 0)
                    Text(Self.shortDate(email)).font(.ody(10)).foregroundStyle(p.muted)
                }
                HStack(spacing: 4) {
                    Text(email.subject?.isEmpty == false ? email.subject! : "(no subject)")
                        .font(.ody(11)).foregroundStyle(p.fg.opacity(email.isRead ? 0.7 : 1)).lineLimit(1)
                    if !email.isRead && !email.isAnswered { unreadDot(p, sender: color) }
                    if email.hasAttachments { icon("paperclip", "Has attachments", p.muted) }
                    if email.isFlagged { icon("star.fill", "Starred", p.accent) }
                    if email.isAnswered { icon("checkmark.circle.fill", "Done", p.accent) }
                    ForEach(visibleTags.prefix(2), id: \.self) { tag in
                        Text(tag).font(.ody(9, .semibold))
                            .foregroundStyle(doneResponseTags.contains(tag) ? p.accent : p.fg.opacity(0.75))
                            .padding(.horizontal, 5).padding(.vertical, 2)
                            .background(doneResponseTags.contains(tag) ? p.accent.opacity(0.15) : p.tint(10), in: .rect(cornerRadius: 4))
                    }
                    if email.isSpamVerdict {
                        Text("spam").font(.ody(9, .semibold)).foregroundStyle(p.accent)
                            .padding(.horizontal, 6).padding(.vertical, 1)
                            .overlay(Capsule().stroke(p.accent.opacity(0.3)))
                    }
                }
            }
        }
        .opacity(email.isSpamVerdict ? 0.45 : 1)
        .accessibilityLabel(accessibilityText)
        .accessibilityAddTraits(selected ? .isSelected : [])
    }

    private var accessibilityText: String {
        var parts = [email.sender, email.subject ?? "(no subject)", Self.shortDate(email)]
        if !email.isRead { parts.append("unread") }
        if email.isFlagged { parts.append("starred") }
        if email.isAnswered { parts.append("done") }
        if email.hasAttachments { parts.append("has attachments") }
        return parts.filter { !$0.isEmpty }.joined(separator: ", ")
    }

    private var visibleTags: [String] {
        let tags = email.tags.map { $0.lowercased().replacing("_", with: "-") }.filter { $0 != "calendar" }
        return email.isAnswered ? tags.filter { !doneResponseTags.contains($0) } : tags
    }

    /// Unread dot, tinted by the urgency scanner: accent for urgent (≥3), dimmed accent for reply-soon.
    private func unreadDot(_ p: Palette, sender: Color) -> some View {
        let score = urgency?.score ?? 0
        let color = score >= 3 ? p.accent : score == 2 ? p.accent.opacity(0.55) : sender
        let title = score >= 3 ? "Urgent — \(urgency?.reason ?? "needs reply now")"
            : score == 2 ? "Reply soon — \(urgency?.reason ?? "")" : "Unread"
        return Circle().fill(color).frame(width: 6, height: 6).help(title).accessibilityLabel(title)
    }

    private func icon(_ symbol: String, _ label: String, _ color: Color) -> some View {
        Image(systemName: symbol).font(.system(size: 9)).foregroundStyle(color).help(label).accessibilityLabel(label)
    }

    /// Today: time; otherwise "Oct 6" (emailInbox.js `_createEmailItem`).
    static func shortDate(_ email: EmailSummary) -> String {
        guard let epoch = email.dateEpoch, epoch > 0 else { return "" }
        let date = Date(timeIntervalSince1970: epoch)
        return Calendar.current.isDateInToday(date)
            ? date.formatted(date: .omitted, time: .shortened)
            : date.formatted(.dateTime.month(.abbreviated).day())
    }
}

// MARK: - Reader

private struct EmailReader: View {
    @Environment(ThemeStore.self) private var theme
    let reader: EmailInboxModel.Reader
    let inbox: EmailInboxModel
    let compose: (EmailComposeRequest) -> Void
    let delete: () -> Void

    var body: some View {
        let p = theme.palette
        let email = reader.summary
        let msg = reader.message
        VStack(alignment: .leading, spacing: 0) {
            VStack(alignment: .leading, spacing: 8) {
                HStack(alignment: .top, spacing: 10) {
                    Text(msg.subject?.isEmpty == false ? msg.subject! : (email.subject ?? "(no subject)"))
                        .font(.odySans(15, .semibold)).foregroundStyle(p.fg).textSelection(.enabled)
                    Spacer(minLength: 8)
                    actions(email, p)
                }
                VStack(alignment: .leading, spacing: 3) {
                    meta("From", [msg.fromName, msg.fromAddress.map { "<\($0)>" }].compactMap { $0 }.joined(separator: " "))
                    meta("To", msg.to)
                    meta("Cc", msg.cc)
                    meta("Date", email.dateEpoch.map { Date(timeIntervalSince1970: $0).formatted(date: .abbreviated, time: .shortened) } ?? msg.date)
                }
            }
            .padding(14)

            if !reader.attachments.isEmpty {
                ScrollView(.horizontal) {
                    HStack(spacing: 6) {
                        ForEach(reader.attachments) { att in attachmentChip(att, email, p) }
                    }
                    .padding(.horizontal, 14).padding(.bottom, 10)
                }
                .scrollIndicators(.hidden)
            }

            if !reader.blockedImages.isEmpty && !reader.imagesLoaded {
                HStack(spacing: 8) {
                    Image(systemName: "photo").font(.system(size: 11)).foregroundStyle(p.muted)
                    Text("\(reader.blockedImages.count) remote image\(reader.blockedImages.count == 1 ? "" : "s") blocked")
                        .font(.ody(11)).foregroundStyle(p.muted)
                    Spacer()
                    OdyButton("Load images") { Task { await inbox.loadImages() } }
                }
                .padding(.horizontal, 14).padding(.vertical, 6)
                .background(p.tint(4))
            }

            Rectangle().fill(p.tint(8)).frame(height: 1)
            EmailBodyText(text: reader.body, link: NSColor(p.accent))
                .background(p.panel)
        }
    }

    private func actions(_ email: EmailSummary, _ p: Palette) -> some View {
        HStack(spacing: 2) {
            OdyIconButton(symbol: "arrowshape.turn.up.left", label: "Reply") { compose(EmailComposeRequest(replyTo: email.uid)) }
            OdyIconButton(symbol: "arrowshape.turn.up.right", label: "Forward") {
                compose(EmailComposeRequest(replyTo: email.uid, forward: true))
            }
            OdyIconButton(symbol: email.isRead ? "envelope.badge" : "envelope.open",
                          label: email.isRead ? "Mark as unread" : "Mark as read") {
                Task { await inbox.perform(email.isRead ? .markUnread : .markRead, on: email) }
            }
            OdyIconButton(symbol: email.isFlagged ? "star.fill" : "star", label: email.isFlagged ? "Remove star" : "Star",
                          tinted: email.isFlagged) {
                Task { await inbox.perform(.star(!email.isFlagged), on: email) }
            }
            OdyIconButton(symbol: email.isAnswered ? "checkmark.circle.fill" : "checkmark.circle",
                          label: email.isAnswered ? "Mark not done" : "Mark done", tinted: email.isAnswered) {
                Task { await inbox.perform(email.isAnswered ? .clearAnswered : .markAnswered, on: email) }
            }
            OdyIconButton(symbol: "archivebox", label: "Archive") { Task { await inbox.perform(.archive, on: email) } }
            OdyIconButton(symbol: "trash", label: "Delete", action: delete)
        }
    }

    @ViewBuilder
    private func meta(_ label: String, _ value: String?) -> some View {
        if let value, !value.isEmpty {
            HStack(alignment: .firstTextBaseline, spacing: 6) {
                Text(label).font(.ody(10, .semibold)).foregroundStyle(theme.palette.muted).frame(width: 36, alignment: .leading)
                Text(value).font(.ody(11)).foregroundStyle(theme.palette.fg.opacity(0.85)).textSelection(.enabled)
            }
        }
    }

    private func attachmentChip(_ att: EmailAttachment, _ email: EmailSummary, _ p: Palette) -> some View {
        Button { Task { await inbox.download(att, of: email) } } label: {
            HStack(spacing: 5) {
                Image(systemName: "paperclip").font(.system(size: 10))
                Text(att.filename).font(.ody(11)).lineLimit(1)
                if let size = att.size, size > 0 {
                    Text(size.formatted(.byteCount(style: .file))).font(.ody(10)).foregroundStyle(p.muted)
                }
                Image(systemName: "arrow.down.circle").font(.system(size: 10)).foregroundStyle(p.muted)
            }
            .foregroundStyle(p.fg)
            .padding(.horizontal, 8).padding(.vertical, 5)
            .background(p.tint(6), in: .rect(cornerRadius: 6))
            .overlay(RoundedRectangle(cornerRadius: 6).stroke(p.border))
        }
        .buttonStyle(.plain)
        .help("Save \(att.filename)")
        .accessibilityLabel("Save attachment \(att.filename)")
    }
}
