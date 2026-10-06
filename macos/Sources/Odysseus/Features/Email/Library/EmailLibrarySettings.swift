import AppKit
import OdysseusKit
import SwiftUI

/// The library's settings page (`_showEmailSettingsPage`): active account,
/// auto reply, reply writing style, and the newsletter unsubscribe review.
struct EmailLibrarySettingsView: View {
    let model: AppModel
    let store: EmailLibraryStore
    @Environment(ThemeStore.self) private var theme
    @Environment(\.dismiss) private var dismiss

    @State private var cfg = EmailLibrary.AutoReply()
    @State private var cfgStatus = ""
    @State private var style = ""
    @State private var styleStatus = ""
    @State private var extracting = false
    @State private var loaded = false

    // Unsubscribe review
    @State private var scanStatus: String?
    @State private var scanning = false
    @State private var candidates: [EmailLibrary.UnsubscribeCandidate] = []
    @State private var done: Set<String> = []
    @State private var sending: String?
    @State private var followUp: [EmailLibrary.UnsubscribeCandidate] = []
    @State private var confirmSend: EmailLibrary.UnsubscribeCandidate?
    @State private var confirmAll = false
    @State private var confirmCleanupDelete = false

    var body: some View {
        let p = theme.palette
        VStack(spacing: 0) {
            HStack(spacing: 8) {
                Image(systemName: "gearshape").font(.system(size: 13))
                Text("Email settings").font(.odySans(15, .semibold))
                Spacer()
                accountPicker
                OdyIconButton(symbol: "xmark", label: "Close") { dismiss() }.keyboardShortcut(.cancelAction)
            }
            .foregroundStyle(p.accent)
            .padding(.horizontal, 18).frame(height: 48)
            Rectangle().fill(p.tint(8)).frame(height: 1)
            if loaded {
                ScrollView {
                    VStack(alignment: .leading, spacing: 14) {
                        autoReplySection
                        styleSection
                        unsubscribeSection
                    }
                    .padding(18)
                }
            } else {
                ProgressView().controlSize(.small).frame(maxWidth: .infinity, maxHeight: .infinity)
            }
        }
        .background(p.bg)
        .task(id: store.accountID) { await load() }
        .confirmationDialog("Send unsubscribe email to \(confirmSend?.recommendedMethod?.target ?? "")?",
                            isPresented: Binding(get: { confirmSend != nil }, set: { if !$0 { confirmSend = nil } })) {
            Button("Unsubscribe") { if let c = confirmSend { Task { await unsubscribe([c]) } } }
        }
        .confirmationDialog("Send unsubscribe emails for \(candidates.filter { $0.canExecute && !done.contains($0.uid) }.count) targets?",
                            isPresented: $confirmAll) {
            Button("Auto Unsubscribe All") { Task { await unsubscribe(candidates.filter { $0.canExecute && !done.contains($0.uid) }) } }
        }
        .confirmationDialog("Delete \(followUp.flatMap(\.uids).count) reviewed emails?", isPresented: $confirmCleanupDelete) {
            Button("Delete", role: .destructive) { Task { await cleanup("delete") } }
        }
    }

    private var accountPicker: some View {
        let accounts = store.accounts.filter { $0.enabled != false }
        return Group {
            if !accounts.isEmpty {
                Menu {
                    ForEach(accounts) { a in
                        Button(a.label + (a.isDefault == true ? " · default" : "")) { store.switchAccount(a.id) }
                    }
                } label: {
                    EmailLibMenuLabel(symbol: "person.crop.circle",
                                      text: accounts.first { $0.id == store.accountID }?.label ?? "Account")
                }
                .menuStyle(.borderlessButton).menuIndicator(.hidden).fixedSize()
                .help("Active email for all email settings")
            }
        }
    }

    private func load() async {
        async let c = try? store.client.emailLibAutoReply(accountID: store.accountID)
        async let s = try? store.client.emailLibStyle(accountID: store.accountID)
        var loadedCfg = await c ?? EmailLibrary.AutoReply()
        if loadedCfg.emailAutoReplyMessage.isEmpty { loadedCfg.emailAutoReplyMessage = EmailLibrary.AutoReply.defaultMessage }
        cfg = loadedCfg
        style = await s ?? ""
        loaded = true
    }

    // MARK: Auto reply

    private var autoReplySection: some View {
        let p = theme.palette
        let account = store.accounts.first { $0.id == store.accountID }?.label ?? "selected account"
        return OdyPanel {
            sectionHead("Auto Reply", symbol: "arrowshape.turn.up.left", desc: "Holiday or away replies for incoming mail.") {
                Toggle(cfg.emailAutoReply ? "On" : "Off", isOn: $cfg.emailAutoReply).toggleStyle(.ody).fixedSize()
            }
            HStack(spacing: 12) {
                dateField("Start date", $cfg.emailAutoReplyStart)
                dateField("End date", $cfg.emailAutoReplyEnd)
            }
            field("Subject") { OdyField(EmailLibrary.AutoReply.defaultSubject, text: $cfg.emailAutoReplySubject) }
            field("Message") { OdyTextArea("Message", text: $cfg.emailAutoReplyMessage) }
            field("Applies to") { Text("This account · \(account)").font(.ody(11)).foregroundStyle(p.muted) }
            field("Send to same sender") {
                Picker("", selection: $cfg.emailAutoReplyCooldown) {
                    Text("Once while active").tag("period")
                    Text("Every day").tag("1d")
                    Text("Every 3 days").tag("3d")
                    Text("Every 7 days").tag("7d")
                }
                .labelsHidden().fixedSize()
            }
            Toggle("Skip automated and no-reply senders", isOn: $cfg.emailAutoReplyExcludeAutomated).toggleStyle(.ody)
            Toggle("Pause email notifications while active", isOn: $cfg.emailAutoReplyPauseNotifications).toggleStyle(.ody)
            HStack {
                Spacer()
                Text(cfgStatus).font(.ody(10)).foregroundStyle(p.muted)
                OdyButton("Save", prominent: true) { Task { await saveAutoReply() } }
            }
        }
    }

    private func saveAutoReply() async {
        var c = cfg
        c.emailAutoReplyScope = "account"
        c.emailAutoReplyAccountId = store.accountID ?? ""
        if c.emailAutoReplySubject.trimmingCharacters(in: .whitespaces).isEmpty { c.emailAutoReplySubject = EmailLibrary.AutoReply.defaultSubject }
        cfgStatus = "Saving…"
        do {
            try await store.client.emailLibSaveAutoReply(c, accountID: store.accountID)
            cfg = c
            store.autoReply = c
            cfgStatus = "Saved"
            store.show("Auto reply saved")
        } catch {
            cfgStatus = "Failed"
            store.show("Failed to save auto reply: \(AppModel.describe(error))")
        }
    }

    /// `<input type="date">` with an empty state: a date picker once set, × to clear.
    private func dateField(_ label: String, _ value: Binding<String>) -> some View {
        let p = theme.palette
        let day = String(value.wrappedValue.prefix(10))
        let f = DateFormatter()
        f.locale = Locale(identifier: "en_US_POSIX")
        f.dateFormat = "yyyy-MM-dd"
        let date = f.date(from: day)
        return field(label) {
            HStack(spacing: 4) {
                if let date {
                    DatePicker("", selection: Binding(get: { date }, set: { value.wrappedValue = f.string(from: $0) }),
                               displayedComponents: .date)
                        .labelsHidden().fixedSize()
                    OdyIconButton(symbol: "xmark", label: "Clear \(label.lowercased())") { value.wrappedValue = "" }
                } else {
                    EmailLibChip(title: "Set", symbol: "calendar") { value.wrappedValue = f.string(from: Date()) }
                    Text("Not set").font(.ody(10)).foregroundStyle(p.muted)
                }
            }
        }
    }

    // MARK: Writing style

    private var styleSection: some View {
        let p = theme.palette
        return OdyPanel {
            sectionHead("Email Reply Writing Style", symbol: "pencil.line", desc: "Used when Odysseus drafts replies for you.") { EmptyView() }
            OdyTextArea("Writing style", text: $style, minHeight: 110)
            HStack(spacing: 6) {
                Spacer()
                Text(styleStatus).font(.ody(10)).foregroundStyle(p.muted)
                if extracting { ProgressView().controlSize(.mini) }
                OdyButton("Extract") { Task { await extractStyle() } }
                    .disabled(extracting)
                    .help("Extract analyzes sent emails from the selected account and saves a writing-style prompt for AI replies.")
                OdyButton("Save", prominent: true) { Task { await saveStyle() } }.disabled(extracting)
            }
        }
    }

    private func saveStyle() async {
        styleStatus = "Saving…"
        do {
            try await store.client.emailLibSaveStyle(style, accountID: store.accountID)
            styleStatus = "Saved"
            store.show("Email writing style saved")
        } catch {
            styleStatus = "Failed"
            store.show("Failed to save email writing style")
        }
    }

    private func extractStyle() async {
        extracting = true
        styleStatus = "Analyzing sent emails…"
        defer { extracting = false }
        do {
            style = try await store.client.emailLibExtractStyle(accountID: store.accountID)
            styleStatus = "Extracted and saved"
            store.show("Email writing style extracted")
        } catch {
            styleStatus = "Failed"
            store.show("Failed to extract email writing style: \(AppModel.describe(error))")
        }
    }

    // MARK: Newsletter unsubscribe

    private var unsubscribeSection: some View {
        let p = theme.palette
        let pendingSafe = candidates.filter { $0.canExecute && !done.contains($0.uid) }
        return OdyPanel {
            sectionHead("Newsletter Unsubscribe", symbol: "nosign", desc: "Find newsletter and ad emails with unsubscribe options.") {
                EmailLibChip(title: scanning ? "Scanning…" : "Clean", symbol: "nosign") { Task { await scan() } }
                    .disabled(scanning)
            }
            if let scanStatus {
                HStack(spacing: 6) {
                    if scanning { ProgressView().controlSize(.mini) }
                    Text(scanStatus).font(.ody(11)).foregroundStyle(p.muted).fixedSize(horizontal: false, vertical: true)
                }
            }
            if !followUp.isEmpty { followUpBox }
            if !pendingSafe.isEmpty {
                HStack {
                    Spacer()
                    EmailLibChip(title: sending == "all" ? "Unsubscribing…" : "Auto Unsubscribe All", symbol: "checkmark") { confirmAll = true }
                        .disabled(sending != nil)
                }
            }
            ForEach(candidates) { c in candidateCard(c) }
        }
    }

    private func candidateCard(_ c: EmailLibrary.UnsubscribeCandidate) -> some View {
        let p = theme.palette
        let isDone = done.contains(c.uid)
        return VStack(alignment: .leading, spacing: 6) {
            HStack(alignment: .top, spacing: 6) {
                VStack(alignment: .leading, spacing: 2) {
                    Text(c.subject?.emailLibNonEmpty ?? "(no subject)").font(.ody(12, .semibold)).lineLimit(1)
                    Text("\(c.fromName ?? c.fromAddress ?? "") · \(c.fromAddress ?? "")").font(.ody(10)).foregroundStyle(p.muted).lineLimit(1)
                }
                Spacer()
                EmailLibTag(text: "score \(c.score ?? 0)", tint: p.accent)
                if c.uids.count > 1 { EmailLibTag(text: "x\(c.uids.count)", tint: p.muted) }
            }
            if !c.reasons.isEmpty {
                EmailLibFlow(spacing: 4) { ForEach(c.reasons, id: \.self) { EmailLibTag(text: $0, tint: p.fg.opacity(0.65)) } }
            }
            HStack(spacing: 6) {
                Spacer()
                if isDone {
                    Label("Unsubscribed", systemImage: "checkmark").font(.ody(11)).foregroundStyle(p.accent)
                } else {
                    if let url = c.urlMethod?.target {
                        EmailLibChip(title: "Copy Link", symbol: "link") {
                            NSPasteboard.general.clearContents()
                            NSPasteboard.general.setString(url, forType: .string)
                            store.show("Unsubscribe link copied")
                        }
                        .help(url)
                        EmailLibChip(title: "Agent Unsubscribe", symbol: "cpu") { askAgent(c, url: url) }
                    }
                    if c.canExecute {
                        EmailLibChip(title: sending == c.uid ? "Sending…" : (c.recommendedMethod?.label ?? "Unsubscribe")) { confirmSend = c }
                            .disabled(sending != nil)
                    }
                }
            }
        }
        .padding(10)
        .background(p.tint(3), in: .rect(cornerRadius: 8))
        .overlay(RoundedRectangle(cornerRadius: 8).stroke(p.border))
        .opacity(isDone ? 0.6 : 1)
    }

    private var followUpBox: some View {
        let p = theme.palette
        let count = followUp.flatMap(\.uids).count
        return VStack(alignment: .leading, spacing: 6) {
            HStack {
                Text("Done. Mark all \(count) of these email\(count == 1 ? "" : "s") as spam?").font(.ody(12, .semibold))
                Spacer()
                EmailLibChip(title: "Mark as spam") { Task { await cleanup("junk") } }.disabled(sending != nil)
                EmailLibChip(title: "Delete", danger: true) { confirmCleanupDelete = true }.disabled(sending != nil)
                EmailLibChip(title: "Keep") { followUp = [] }
            }
            ForEach(followUp) { c in
                Text("\(c.subject?.emailLibNonEmpty ?? "(no subject)") · \(c.fromAddress ?? "")").font(.ody(10)).foregroundStyle(p.muted).lineLimit(1)
            }
        }
        .padding(10)
        .background(p.accent.opacity(0.08), in: .rect(cornerRadius: 8))
        .overlay(RoundedRectangle(cornerRadius: 8).stroke(p.accent.opacity(0.35)))
    }

    private var scanFolder: String { store.isScheduled ? "INBOX" : store.folder }

    private func scan() async {
        scanning = true
        scanStatus = "Scanning recent \(scanFolder) headers…"
        candidates = []
        done = []
        followUp = []
        defer { scanning = false }
        do {
            let r = try await store.client.emailLibUnsubscribeScan(folder: scanFolder, accountID: store.accountID)
            guard r.success == true else { scanStatus = r.error ?? "Failed to scan email headers"; return }
            let raw = r.candidates ?? []
            candidates = EmailLibrary.UnsubscribeCandidate.deduped(raw)
            let scanned = r.scanned ?? 0
            scanStatus = candidates.isEmpty
                ? "No unsubscribe candidates found in \(scanned) recent emails."
                : "Found \(candidates.count) unsubscribe target\(candidates.count == 1 ? "" : "s") from \(scanned) recent emails"
                    + (raw.count > candidates.count ? ", collapsed from \(raw.count) matching emails" : "")
                    + ". Review before sending unsubscribe."
        } catch { scanStatus = "Failed to scan email headers" }
    }

    private func unsubscribe(_ targets: [EmailLibrary.UnsubscribeCandidate]) async {
        guard !targets.isEmpty else { return }
        var sent: [EmailLibrary.UnsubscribeCandidate] = []
        var failed = 0
        for c in targets {
            sending = targets.count > 1 ? "all" : c.uid
            do {
                try await store.client.emailLibUnsubscribe(c, folder: scanFolder, accountID: store.accountID)
                done.insert(c.uid)
                sent.append(c)
            } catch {
                failed += 1
                if targets.count == 1 { store.show(AppModel.describe(error)) }
            }
        }
        sending = nil
        if targets.count > 1 || failed == 0 {
            store.show(failed > 0 ? "Sent \(sent.count), failed \(failed)" : "Sent \(sent.count) unsubscribe email\(sent.count == 1 ? "" : "s")")
        }
        if !sent.isEmpty { followUp = sent }
    }

    private func cleanup(_ action: String) async {
        let uids = followUp.flatMap(\.uids)
        sending = "cleanup"
        defer { sending = nil }
        do {
            let n = try await store.client.emailLibUnsubscribeCleanup(action, uids: uids, folder: scanFolder, accountID: store.accountID)
            store.show(action == "junk" ? "Marked \(n) as spam" : "Deleted \(n) emails")
            followUp = []
            store.remove(Set(uids))
        } catch { store.show(AppModel.describe(error)) }
    }

    /// `_askAgentToUnsubscribe`: hand the web unsubscribe page to the agent in a new chat.
    private func askAgent(_ c: EmailLibrary.UnsubscribeCandidate, url: String) {
        let prompt = """
        Use the email unsubscribe tools and browser/web tools to unsubscribe from this email's web unsubscribe page. \
        Ask me before any destructive step if the page is ambiguous.

        Email UID: \(c.uid)
        Folder: \(c.folder ?? scanFolder)
        Account: \(store.accountID ?? "(default)")
        Unsubscribe URL: \(url)
        """
        dismiss()
        model.feature = .chat
        model.send(prompt)
    }

    // MARK: Layout helpers

    private func sectionHead<Trailing: View>(_ title: String, symbol: String, desc: String,
                                             @ViewBuilder trailing: () -> Trailing) -> some View {
        let p = theme.palette
        return HStack(alignment: .top) {
            VStack(alignment: .leading, spacing: 3) {
                Label(title, systemImage: symbol).font(.ody(12, .semibold)).foregroundStyle(p.fg)
                Text(desc).font(.ody(10)).foregroundStyle(p.muted)
            }
            Spacer()
            trailing()
        }
    }

    private func field<Content: View>(_ label: String, @ViewBuilder content: () -> Content) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(label).font(.ody(10, .semibold)).foregroundStyle(theme.palette.muted)
            content()
        }
    }
}
