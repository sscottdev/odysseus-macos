import AppKit
import Foundation
import Observation
import OdysseusKit

/// State behind the inbox: accounts, folders, the paged list, the open message
/// and its flag actions (web: static/js/emailInbox.js + the reader in emailLibrary.js).
@MainActor @Observable
final class EmailInboxModel {
    /// Shared with the web's remembered account (emailLibrary.js `_LIB_LAST_ACCOUNT_KEY`)
    /// so Library and Compose can read the same choice.
    static let accountKey = "odysseus.email.lastAccountId"
    static let pageSize = 50

    struct Reader {
        var summary: EmailSummary
        var message: EmailMessage
        var attachments: [EmailAttachment]
        var body: NSAttributedString
        var blockedImages: [String]
        var imagesLoaded = false
    }

    private(set) var accounts: [EmailAccount] = []
    private(set) var accountID: String? = UserDefaults.standard.string(forKey: accountKey)
    private(set) var folders: [String] = ["INBOX"]
    private(set) var folder = "INBOX"
    private(set) var emails: [EmailSummary] = []
    private(set) var total = 0
    private(set) var list: LoadState<Void> = .loading
    private(set) var refreshing = false
    private(set) var senderFilter: (address: String, label: String)?
    private(set) var urgency: EmailUrgencyState?
    var selectedUID: String?
    private(set) var reader: LoadState<Reader>?
    var error: String?

    @ObservationIgnored private let client: OdysseusClient
    @ObservationIgnored private var listSeq = 0
    @ObservationIgnored private var readSeq = 0
    @ObservationIgnored private var started = false

    init(client: OdysseusClient) { self.client = client }

    var activeAccount: EmailAccount? { accounts.first { $0.id == accountID } }
    var hasMore: Bool { emails.count < total }

    // MARK: Loading

    func start() async {
        guard !started else { return }
        started = true
        await loadAccounts()
        async let f: Void = loadFolders()
        async let l: Void = loadList()
        _ = await (f, l)
    }

    func refresh() async {
        refreshing = true
        urgency = try? await client.emailUrgencyState()
        await loadList()
        refreshing = false
    }

    private func loadAccounts() async {
        accounts = (try? await client.emailAccounts()) ?? []
        // Keep the remembered account if it still exists, else the server default.
        if !accounts.contains(where: { $0.id == accountID }) {
            setAccountID((accounts.first { $0.isDefault == true } ?? accounts.first)?.id)
        }
    }

    private func setAccountID(_ id: String?) {
        accountID = id
        UserDefaults.standard.set(id, forKey: Self.accountKey)
    }

    private func loadFolders() async {
        let names = (try? await client.emailFolders(accountID: accountID)) ?? []
        let sorted = Self.sortedFolders(names)
        folders = sorted.priority + sorted.others
        if folders.isEmpty { folders = ["INBOX"] }
    }

    /// First page: the server's cached index paints at once, then the live IMAP page
    /// replaces it (emailInbox.js `loadEmails`).
    func loadList() async {
        listSeq += 1
        let seq = listSeq
        let (folder, account, from) = (folder, accountID, senderFilter?.address)
        if emails.isEmpty { list = .loading }
        if urgency == nil { urgency = try? await client.emailUrgencyState() }
        if from == nil, let cached = try? await client.emailList(folder: folder, accountID: account, cachedOnly: true),
           !cached.emails.isEmpty, seq == listSeq {
            apply(cached)
        }
        do {
            let page = try await client.emailList(folder: folder, accountID: account, from: from)
            guard seq == listSeq else { return }
            apply(page)
        } catch {
            guard seq == listSeq else { return }
            if emails.isEmpty { list = .failed(AppModel.describe(error)) } else { self.error = AppModel.describe(error) }
        }
    }

    private func apply(_ page: EmailPage) {
        emails = page.emails
        total = page.total
        list = .loaded(())
    }

    func loadMore() async {
        let seq = listSeq
        do {
            let page = try await client.emailList(folder: folder, accountID: accountID, offset: emails.count,
                                                  from: senderFilter?.address)
            guard seq == listSeq else { return }
            let known = Set(emails.map(\.uid))
            emails += page.emails.filter { !known.contains($0.uid) }
            total = page.total
        } catch { self.error = AppModel.describe(error) }
    }

    func selectAccount(_ id: String) async {
        guard id != accountID else { return }
        setAccountID(id)
        folder = "INBOX"
        resetList()
        async let f: Void = loadFolders()
        async let l: Void = loadList()
        _ = await (f, l)
    }

    func selectFolder(_ name: String) async {
        guard name != folder else { return }
        folder = name
        resetList()
        await loadList()
    }

    func filterBySender(_ email: EmailSummary) async {
        guard let address = email.fromAddress?.lowercased(), !address.isEmpty else { return }
        senderFilter = (address, email.sender)
        resetList()
        await loadList()
    }

    func clearSenderFilter() async {
        senderFilter = nil
        resetList()
        await loadList()
    }

    private func resetList() {
        emails = []
        total = 0
        selectedUID = nil
        reader = nil
    }

    // MARK: Reading

    func open(_ email: EmailSummary) async {
        selectedUID = email.uid
        readSeq += 1
        let seq = readSeq
        reader = .loading
        do {
            let msg = try await client.emailRead(uid: email.uid, folder: folder, accountID: accountID)
            var attachments = msg.attachments ?? []
            if msg.attachmentsDeferred == true || (attachments.isEmpty && email.hasAttachments) {
                attachments = (try? await client.emailAttachments(uid: email.uid, folder: folder, accountID: accountID)) ?? attachments
            }
            guard seq == readSeq else { return }
            // Only claim it's read when the provider accepted \Seen (emailInbox.js `_openEmail`).
            if msg.markSeenFailed != true { update(email.uid) { $0.isRead = true } }
            let sanitized = EmailHTML.sanitize(msg.bodyHtml ?? "")
            reader = .loaded(Reader(
                summary: emails.first { $0.uid == email.uid } ?? email, message: msg,
                attachments: attachments.filter { !($0.isInline == true && !($0.contentId ?? "").isEmpty) },
                body: render(sanitized.html, msg), blockedImages: sanitized.blockedImages))
        } catch {
            guard seq == readSeq else { return }
            reader = .failed(AppModel.describe(error))
        }
    }

    /// Re-renders with the theme's colour (the reader caches an attributed string).
    @ObservationIgnored var textColor: NSColor = .textColor

    private func render(_ html: String, _ msg: EmailMessage) -> NSAttributedString {
        EmailHTML.render(html: html.isEmpty ? nil : html, plain: msg.body, fg: textColor)
    }

    func rerender() {
        guard case var .loaded(r) = reader else { return }
        r.body = render(EmailHTML.sanitize(r.message.bodyHtml ?? "").html, r.message)
        reader = .loaded(r)
    }

    /// Fetches blocked remote images ourselves (the HTML importer would block the
    /// main thread) and re-renders with them inlined as data URIs.
    func loadImages() async {
        guard case var .loaded(r) = reader, !r.blockedImages.isEmpty else { return }
        let uid = r.summary.uid
        var inlined: [String: String] = [:]
        await withTaskGroup(of: (String, String?).self) { group in
            for src in Set(r.blockedImages) {
                group.addTask {
                    guard let url = URL(string: src),
                          let (data, response) = try? await URLSession.shared.data(from: url),
                          let mime = (response as? HTTPURLResponse)?.mimeType, mime.hasPrefix("image/")
                    else { return (src, nil) }
                    return (src, "data:\(mime);base64,\(data.base64EncodedString())")
                }
            }
            for await (src, uri) in group { if let uri { inlined[src] = uri } }
        }
        guard case .loaded = reader, selectedUID == uid else { return }
        let sanitized = EmailHTML.sanitize(r.message.bodyHtml ?? "", inlined: inlined)
        r.body = render(sanitized.html, r.message)
        r.blockedImages = sanitized.blockedImages
        r.imagesLoaded = true
        reader = .loaded(r)
    }

    // MARK: Actions

    func perform(_ action: EmailAction, on email: EmailSummary) async {
        let before = emails
        let previousReader = reader
        switch action {
        case .markRead: update(email.uid) { $0.isRead = true }
        case .markUnread: update(email.uid) { $0.isRead = false }
        case let .star(on): update(email.uid) { $0.isFlagged = on }
        case .markAnswered: update(email.uid) { $0.isAnswered = true; $0.isRead = true }
        case .clearAnswered: update(email.uid) { $0.isAnswered = false }
        case .notSpam: update(email.uid) { $0.isSpamVerdict = false }
        case .archive, .trash:
            emails.removeAll { $0.uid == email.uid }
            total = max(0, total - 1)
            if selectedUID == email.uid { selectedUID = nil; reader = nil }
        }
        do {
            try await client.emailAction(action, uid: email.uid, folder: folder, accountID: accountID)
            // "Done" implies read (emailInbox.js `_toggleDone`).
            if action == .markAnswered {
                try await client.emailAction(.markRead, uid: email.uid, folder: folder, accountID: accountID)
            }
        } catch {
            emails = before
            reader = previousReader
            self.error = AppModel.describe(error)
        }
    }

    private func update(_ uid: String, _ change: (inout EmailSummary) -> Void) {
        if let i = emails.firstIndex(where: { $0.uid == uid }) { change(&emails[i]) }
        if case var .loaded(r) = reader, r.summary.uid == uid {
            change(&r.summary)
            reader = .loaded(r)
        }
    }

    func download(_ attachment: EmailAttachment, of email: EmailSummary) async {
        let panel = NSSavePanel()
        panel.nameFieldStringValue = attachment.filename
        panel.canCreateDirectories = true
        guard panel.runModal() == .OK, let url = panel.url else { return }
        do {
            let data = try await client.emailAttachmentData(uid: email.uid, index: attachment.index,
                                                            folder: folder, accountID: accountID)
            try data.write(to: url, options: .atomic)
        } catch { self.error = AppModel.describe(error) }
    }

    // MARK: Folder naming (emailInbox.js `sortedFolders`, `folderDisplayName`)

    nonisolated private static func role(_ folder: String) -> String? {
        let f = folder.lowercased()
        if f == "inbox" { return "inbox" }
        if f.contains("sent") { return "sent" }
        if f.contains("starred") || f.contains("flagged") { return "starred" }
        if f.contains("draft") { return "drafts" }
        if f.contains("all mail") || f.contains("archive") { return "archive" }
        if f.contains("spam") || f.contains("junk") { return "junk" }
        if f.contains("trash") || f.contains("bin") || f.contains("deleted") { return "trash" }
        return nil
    }

    nonisolated static func sortedFolders(_ folders: [String]) -> (priority: [String], others: [String]) {
        var found: [String: String] = [:]
        var others: [String] = []
        for f in folders {
            if let r = role(f), found[r] == nil { found[r] = f } else { others.append(f) }
        }
        let order = ["inbox", "sent", "starred", "archive", "junk", "trash", "drafts"]
        return (order.compactMap { found[$0] }, others)
    }

    nonisolated static func displayName(_ folder: String) -> String {
        let f = folder.lowercased()
        if f == "inbox" { return "INBOX" }
        if f.contains("all mail") { return "Archive / All Mail" }
        if f.contains("archive") { return "Archive" }
        if f.contains("spam") { return "Spam" }
        if f.contains("junk") { return "Junk" }
        if f.contains("trash") || f.contains("bin") || f.contains("deleted") { return "Trash" }
        if f.contains("sent") { return "Sent" }
        if f.contains("draft") { return "Drafts" }
        return folder
    }
}
