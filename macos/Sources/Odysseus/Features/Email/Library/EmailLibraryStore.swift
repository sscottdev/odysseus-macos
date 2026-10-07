import Foundation
import OdysseusKit
import SwiftUI

/// State + actions for the email library (static/js/emailLibrary.js). One per
/// `EmailLibraryView`; every request carries the active account like the web's
/// `emailApiUrl`.
@MainActor @Observable
final class EmailLibraryStore {
    typealias Message = EmailLibrary.Message

    enum Pill: Hashable {
        case text(String)
        case contact(name: String, address: String)
        var label: String {
            switch self {
            case let .text(t): t
            case let .contact(name, _): name
            }
        }
    }

    struct Toast: Equatable { var id = UUID(); var text: String }

    let client: OdysseusClient

    // Mailbox context
    var accounts: [EmailLibrary.Account] = []
    var accountUnread: [String: Int] = [:]
    var accountID: String? {
        didSet { UserDefaults.standard.set(accountID, forKey: "odysseus.email.lastAccount") }
    }
    var folders: [String] = []
    var folder = "INBOX"
    var filter = "all"
    var hasAttachments = false
    var showTags = UserDefaults.standard.object(forKey: "odysseus.email.showTags") as? Bool ?? true {
        didSet { UserDefaults.standard.set(showTags, forKey: "odysseus.email.showTags") }
    }

    // List
    var messages: [Message] = []
    var total = 0
    var scheduled: [EmailLibrary.Scheduled] = []
    var loading = false
    var loadError: String?
    var updatedAt: Date?
    var unreadCount = 0
    var autoReply = EmailLibrary.AutoReply()

    // Search
    var draft = "" { didSet { if draft != oldValue { scheduleSearch() } } }
    var pills: [Pill] = []
    var serverResults: [Message]?
    var searching = false
    var contacts: [EmailLibrary.Contact] = []

    // Selection / bulk
    var selectMode = false
    var selected: Set<String> = []
    var bulkProgress: String?

    // Reader
    var openUID: String?
    var toast: Toast?
    /// Set by the hosting view: opens a message in its own tab (true) or window,
    /// and a document id in the editor (web: "Open in new tab", attachment → document).
    @ObservationIgnored var openDetached: ((Message, Bool) -> Void)?
    @ObservationIgnored var openDocument: ((String) -> Void)?

    /// The user's own addresses (web `_meEmailAddrs`), for "mine" bubbles and folds.
    var myAddresses: Set<String> {
        Set(accounts.flatMap { [$0.fromAddress, $0.imapUser] }.compactMap { $0?.lowercased().trimmingCharacters(in: .whitespaces) }
            .filter { !$0.isEmpty })
    }

    @ObservationIgnored private var loadSeq = 0
    @ObservationIgnored private var searchTask: Task<Void, Never>?

    init(client: OdysseusClient) {
        self.client = client
        accountID = UserDefaults.standard.string(forKey: "odysseus.email.lastAccount")
    }

    // MARK: Derived

    var isScheduled: Bool { folder == EmailLibrary.scheduledFolder }
    var searchActive: Bool { serverResults != nil }
    var sentFolder: String { folders.first { EmailLibrary.isSent($0) } ?? "Sent" }
    var awayActive: Bool { autoReply.isActive(accountID: accountID) }

    /// The list after pills and the live draft (`_applyPillFilter`). Text the
    /// server search already covered isn't re-checked locally (it matched body text).
    var visible: [Message] {
        let base = serverResults ?? messages
        let serverQuery = searchActive ? currentServerQuery.lowercased() : ""
        var tests = pills
        let d = draft.trimmingCharacters(in: .whitespaces)
        if !d.isEmpty { tests.append(.text(d)) }
        tests.removeAll { if case let .text(t) = $0 { return t.lowercased() == serverQuery || EmailLibrary.searchScope(t, sentFolder: sentFolder).forced } else { return false } }
        guard !tests.isEmpty else { return base }
        return base.filter { m in
            tests.allSatisfy { pill in
                switch pill {
                case let .text(t): EmailLibrary.matches(m, t)
                case let .contact(_, address): EmailLibrary.involves(m, address: address)
                }
            }
        }
    }

    var sections: [(label: String, messages: [Message])] { EmailLibrary.grouped(visible) }

    /// What the server search runs on: the draft, else the newest text pill.
    var currentServerQuery: String {
        let d = draft.trimmingCharacters(in: .whitespaces)
        if !d.isEmpty { return d }
        for case let .text(t) in pills.reversed() { return t }
        return ""
    }

    func message(_ uid: String) -> Message? { visible.first { $0.uid == uid } ?? messages.first { $0.uid == uid } }

    func folderFor(_ m: Message) -> String { m.folder ?? folder }

    // MARK: Loading

    func start() async {
        await loadAccounts()
        await withTaskGroup(of: Void.self) { g in
            g.addTask { await self.loadFolders() }
            g.addTask { await self.load() }
            g.addTask { await self.loadAutoReply() }
            g.addTask { await self.loadContacts() }
        }
        await refreshAccountUnread()
    }

    func loadAccounts() async {
        accounts = (try? await client.emailLibAccounts()) ?? accounts
        if let id = accountID, !accounts.contains(where: { $0.id == id }) { accountID = nil }
        if accountID == nil { accountID = (accounts.first { $0.isDefault == true } ?? accounts.first)?.id }
    }

    func loadFolders() async {
        let acct = accountID
        guard let f = try? await client.emailLibFolders(accountID: acct), acct == accountID else { return }
        folders = f
        if !isScheduled, !f.isEmpty, !f.contains(folder) { folder = f.contains("INBOX") ? "INBOX" : f[0] }
    }

    func loadAutoReply() async {
        if let cfg = try? await client.emailLibAutoReply(accountID: accountID) { autoReply = cfg }
    }

    func loadContacts() async {
        // Recent correspondents, then the address book (web `_buildSuggestionSource`).
        async let recent = try? client.emailLibContacts()
        async let book = try? client.emailLibAddressBook()
        var seen = Set<String>()
        contacts = ((await recent ?? []) + (await book ?? [])).filter { seen.insert($0.address.lowercased()).inserted }
    }

    /// `_loadEmails` (or `_loadScheduled` for the virtual folder).
    func load(force: Bool = false) async {
        loadSeq += 1
        let seq = loadSeq
        let (acct, fold, filt, att) = (accountID, folder, filter, hasAttachments)
        loading = true
        defer { if seq == loadSeq { loading = false } }
        do {
            if fold == EmailLibrary.scheduledFolder {
                let items = try await client.emailLibScheduled()
                guard seq == loadSeq else { return }
                scheduled = items
                updatedAt = Date()
                loadError = nil
                return
            }
            let page = try await client.emailLibList(folder: fold, filter: filt, accountID: acct, hasAttachments: att, force: force)
            guard seq == loadSeq else { return }
            if let err = page.error, page.emails.isEmpty { throw mailError(err) }
            messages = page.emails
            total = page.total
            loadError = nil
            updatedAt = page.sync?.updatedAt.flatMap(EmailLibrary.parseDate) ?? Date()
        } catch {
            guard seq == loadSeq else { return }
            if messages.isEmpty { loadError = AppModel.describe(error) } else { show("Failed to refresh: \(AppModel.describe(error))") }
        }
        await refreshUnread()
    }

    func refreshUnread() async {
        guard !isScheduled else { return }
        if let n = try? await client.emailLibUnreadCount(folder: folder, accountID: accountID) {
            unreadCount = n
            if folder == "INBOX", let id = accountID { accountUnread[id] = n }
        }
    }

    func refreshAccountUnread() async {
        for a in accounts {
            if let n = try? await client.emailLibUnreadCount(folder: "INBOX", accountID: a.id) { accountUnread[a.id] = n }
        }
    }

    /// Account, folder or filter changed: drop selection/search and reload fresh.
    func contextChanged() {
        selectMode = false
        selected = []
        openUID = nil
        serverResults = nil
        messages = []
        loadError = nil
        Task { await load() }
    }

    func switchAccount(_ id: String) {
        guard id != accountID else { return }
        accountID = id
        contextChanged()
        Task { await loadFolders(); await loadAutoReply() }
    }

    func setDefault(_ id: String) async {
        do {
            try await client.emailLibSetDefaultAccount(id)
            for i in accounts.indices { accounts[i].isDefault = accounts[i].id == id }
        } catch { show("Failed to set default account") }
    }

    // MARK: Search

    func scheduleSearch() {
        searchTask?.cancel()
        searchTask = Task { [weak self] in
            try? await Task.sleep(for: .milliseconds(450))
            guard !Task.isCancelled else { return }
            await self?.runSearch()
        }
    }

    /// `_doSearch`: IMAP/index search across folders (or one with "sent"/"inbox").
    func runSearch() async {
        let raw = currentServerQuery
        let derived = EmailLibrary.searchScope(raw, sentFolder: sentFolder)
        guard derived.q.count >= 2 || derived.forced else {
            serverResults = nil
            return
        }
        searching = true
        defer { searching = false }
        do {
            let page: EmailLibrary.Page
            if derived.q.count < 2 {
                page = try await client.emailLibList(folder: derived.folder, filter: "all", accountID: accountID)
            } else {
                page = try await client.emailLibSearch(derived.q, folder: derived.folder, scope: derived.scope, accountID: accountID)
            }
            guard raw == currentServerQuery else { return }
            serverResults = page.emails.map { m in
                var m = m
                if m.folder == nil { m.folder = derived.folder }
                return m
            }
        } catch {
            show("Search failed: \(AppModel.describe(error))")
        }
    }

    func commitDraft() {
        let d = draft.trimmingCharacters(in: .whitespaces)
        guard !d.isEmpty else { return }
        pills.append(.text(d))
        draft = ""
        searchTask?.cancel()
        Task { await runSearch() }
    }

    func addContactPill(_ c: EmailLibrary.Contact) {
        pills.append(.contact(name: c.name.isEmpty ? c.address : c.name, address: c.address))
        draft = ""
        searchTask?.cancel()
        Task { await runSearch() }
    }

    func removePill(_ pill: Pill) {
        pills.removeAll { $0 == pill }
        Task { await runSearch() }
    }

    func clearSearch() {
        pills = []
        draft = ""
        searchTask?.cancel()
        serverResults = nil
    }

    /// Contacts plus senders already on screen, for the chip bar's suggestions.
    func suggestions(for needle: String) -> [EmailLibrary.Contact] {
        let n = needle.lowercased().trimmingCharacters(in: .whitespaces)
        guard n.count >= 1 else { return [] }
        var seen = Set<String>()
        var out: [EmailLibrary.Contact] = []
        let senders = messages.map { EmailLibrary.Contact(name: $0.fromName, address: $0.fromAddress) }
        for c in contacts + senders where !c.address.isEmpty {
            let key = c.address.lowercased()
            guard !seen.contains(key), c.name.lowercased().contains(n) || key.contains(n) else { continue }
            seen.insert(key)
            out.append(c)
            if out.count >= 8 { break }
        }
        return out
    }

    // MARK: Per-message actions

    func update(_ uid: String, _ change: (inout Message) -> Void) {
        if let i = messages.firstIndex(where: { $0.uid == uid }) { change(&messages[i]) }
        if let i = serverResults?.firstIndex(where: { $0.uid == uid }) { change(&serverResults![i]) }
    }

    func remove(_ uids: Set<String>) {
        withAnimation(Motion.fast) {
            messages.removeAll { uids.contains($0.uid) }
            serverResults?.removeAll { uids.contains($0.uid) }
        }
        total = max(0, total - uids.count)
    }

    func perform(_ action: EmailLibrary.Action, on m: Message) async throws {
        try await client.emailLib(action, uid: m.uid, folder: folderFor(m), accountID: m.accountId ?? accountID)
    }

    func toggleDone(_ m: Message) async {
        let done = !m.isAnswered
        update(m.uid) {
            $0.isAnswered = done
            if done { $0.isRead = true; $0.tags.removeAll { EmailLibrary.doneResponseTags.contains($0) } }
        }
        do {
            if done {
                try await perform(.markAnswered, on: m)
                try await perform(.markRead, on: m)
            } else {
                try await perform(.clearAnswered, on: m)
            }
            if done, filter == "undone" { remove([m.uid]) }
        } catch {
            update(m.uid) { $0.isAnswered = !done }
            show("Failed to update: \(AppModel.describe(error))")
        }
    }

    func toggleFavorite(_ m: Message) async {
        let on = !m.isFlagged
        update(m.uid) { $0.isFlagged = on }
        do { try await perform(.flag(on), on: m) } catch {
            update(m.uid) { $0.isFlagged = !on }
            show("Failed to update favorite")
        }
    }

    func setRead(_ m: Message, _ read: Bool) async {
        update(m.uid) { $0.isRead = read }
        do { try await perform(read ? .markRead : .markUnread, on: m) } catch {
            update(m.uid) { $0.isRead = !read }
            show("Failed to update read state")
        }
        await refreshUnread()
    }

    /// Archive, spam, trash or permanent delete — all drop the message from the list.
    func removeAction(_ action: EmailLibrary.Action, _ m: Message, done: String) async {
        do {
            try await perform(action, on: m)
            if openUID == m.uid { openUID = nil }
            remove([m.uid])
            show(done)
        } catch { show("Failed: \(AppModel.describe(error))") }
    }

    func saveContact(_ m: Message) async {
        let email = m.fromAddress.trimmingCharacters(in: .whitespaces)
        guard !email.isEmpty else { show("No sender address"); return }
        let name = m.fromName.isEmpty ? String(email.split(separator: "@").first ?? "") : m.fromName
        do {
            show(try await client.emailLibSaveContact(name: name, email: email) ? "Already in contacts" : "Saved to contacts")
        } catch { show("Failed to save contact") }
    }

    /// `_createEmailReplyReminder`: a todo note due at `due` (or a plain note).
    func remind(_ m: Message, due: Date?, note: String = "") async {
        let first = EmailLibrary.displayName(m.fromName.isEmpty ? m.fromAddress : m.fromName)
            .split(whereSeparator: { $0 == " " || $0 == "," }).first.map(String.init) ?? "someone"
        let subject = m.subject.isEmpty ? "(no subject)" : m.subject
        let text = note.isEmpty ? "Reply to \(first.prefix(1).uppercased() + first.dropFirst()): \(subject)" : note
        do {
            try await client.emailLibReminder(subject: subject, itemText: text,
                                              link: "odysseus://email/\(folderFor(m))/\(m.uid)", due: due)
            show(due.map { "Todo reminder set for \($0.formatted(.dateTime.month(.abbreviated).day().hour().minute()))" } ?? "Reply note saved")
        } catch { show("Failed to create reminder") }
    }

    // MARK: Bulk

    /// `_bulkAction`: up to 6 requests in flight, progress in the bar.
    func bulk(_ kind: String) async {
        let targets = visible.filter { selected.contains($0.uid) }
        guard !targets.isEmpty else { return }
        let verb = ["delete": "Deleting", "archive": "Archiving", "done": "Marking done", "read": "Marking read",
                    "unread": "Marking unread"][kind] ?? "Updating"
        bulkProgress = "\(verb) \(targets.count)…"
        var failed = 0, finished = 0
        var succeeded = Set<String>()
        let defaultFolder = folder, defaultAccount = accountID, client = client
        await withTaskGroup(of: (String, Bool).self) { group in
            var pending = targets[...]
            func launch() {
                guard let m = pending.popFirst() else { return }
                group.addTask {
                    let acct = m.accountId ?? defaultAccount
                    let fold = m.folder ?? defaultFolder
                    do {
                        switch kind {
                        case "delete": try await client.emailLib(.trash, uid: m.uid, folder: fold, accountID: acct)
                        case "archive": try await client.emailLib(.archive, uid: m.uid, folder: fold, accountID: acct)
                        case "done":
                            try await client.emailLib(.markAnswered, uid: m.uid, folder: fold, accountID: acct)
                            try await client.emailLib(.markRead, uid: m.uid, folder: fold, accountID: acct)
                        case "read": try await client.emailLib(.markRead, uid: m.uid, folder: fold, accountID: acct)
                        default: try await client.emailLib(.markUnread, uid: m.uid, folder: fold, accountID: acct)
                        }
                        return (m.uid, true)
                    } catch { return (m.uid, false) }
                }
            }
            for _ in 0..<6 { launch() }
            while let (uid, ok) = await group.next() {
                finished += 1
                bulkProgress = "\(verb) \(finished)/\(targets.count)…"
                if ok { succeeded.insert(uid) } else { failed += 1 }
                launch()
            }
        }
        switch kind {
        case "delete", "archive": remove(succeeded)
        case "done":
            for uid in succeeded {
                update(uid) { $0.isAnswered = true; $0.isRead = true; $0.tags.removeAll { EmailLibrary.doneResponseTags.contains($0) } }
            }
            if filter == "undone" { remove(succeeded) }
        default: for uid in succeeded { update(uid) { $0.isRead = kind == "read" } }
        }
        bulkProgress = nil
        selected = []
        selectMode = false
        if failed > 0 { show("Failed to update \(failed) email\(failed == 1 ? "" : "s")") }
        await refreshUnread()
    }

    func toggleSelectAll() {
        let all = Set(visible.map(\.uid))
        selected = selected.isSuperset(of: all) ? [] : all
    }

    // MARK: Scheduled & reminders

    func cancelScheduled(_ s: EmailLibrary.Scheduled) async {
        do {
            try await client.emailLibCancelScheduled(s.id)
            scheduled.removeAll { $0.id == s.id }
        } catch { show("Failed to cancel scheduled email") }
    }

    func clearReminders() async {
        do {
            let n = try await client.emailLibClearReminders(accountID: accountID)
            show("Deleted \(n) reminder email\(n == 1 ? "" : "s")")
            await load(force: true)
        } catch { show("Failed to clear reminders") }
    }

    // MARK: Toast

    func show(_ text: String) {
        let t = Toast(text: text)
        withAnimation(Motion.fast) { toast = t }
        Task {
            try? await Task.sleep(for: .seconds(2.6))
            if toast?.id == t.id { withAnimation(Motion.fast) { toast = nil } }
        }
    }

    private func mailError(_ message: String) -> Error {
        NSError(domain: "EmailLibrary", code: 0, userInfo: [NSLocalizedDescriptionKey: message])
    }
}
