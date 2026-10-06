import Foundation
import Observation
import OdysseusKit

/// State behind one compose window: loads the source message, builds the reply /
/// forward draft, autosaves it locally (web: `_persistEmailLocalDraftNow`, 800ms debounce,
/// 45-day expiry) and runs send / draft / schedule / AI draft.
@MainActor @Observable
final class EmailComposeModel {
    enum Kind { case new, reply, forward }
    enum Phase: Equatable { case loading, ready, failed(String) }

    let client: OdysseusClient
    let kind: Kind
    let ref: EmailMessageRef?

    private(set) var phase: Phase = .loading
    var draft = EmailComposeDraft() { didSet { scheduleAutosave() } }
    private(set) var source: EmailMessage?
    private(set) var accounts: [EmailAccount] = []
    var showCcBcc = false
    var replyAll = false { didSet { if oldValue != replyAll { applyReplyAll() } } }
    private(set) var restoredDraft = false
    private(set) var savedLocally: Date?

    private(set) var sending = false
    private(set) var savingDraft = false
    private(set) var aiBusy = false
    private(set) var uploads = 0
    var error: String?
    var notice: String?
    /// Set when the body mentions an attachment and none is attached; the view confirms.
    var confirmNoAttachment = false

    @ObservationIgnored private var pristine = EmailComposeDraft()
    @ObservationIgnored private var autosaveTask: Task<Void, Never>?
    @ObservationIgnored private let preloaded: EmailMessage?
    nonisolated static let storePrefix = "odysseus.emailCompose.draft."

    init(client: OdysseusClient, replyTo: String?, forward: Bool, preloaded: EmailMessage? = nil) {
        self.client = client
        self.ref = replyTo.map(EmailMessageRef.init)
        self.kind = replyTo == nil ? .new : (forward ? .forward : .reply)
        self.preloaded = preloaded
    }

    var title: String {
        switch kind {
        case .new: "New Email"
        case .reply: replyAll ? "Reply All" : "Reply"
        case .forward: "Forward"
        }
    }

    var myAddresses: [String] { accounts.flatMap { [$0.fromAddress ?? "", $0.imapUser ?? ""] }.filter { !$0.isEmpty } }
    var canReplyAll: Bool { kind == .reply && source.map { EmailCompose.hasOtherRecipients($0, mine: myAddresses) } == true }
    var busy: Bool { sending || savingDraft || uploads > 0 }
    var hasOwnText: Bool { !draft.body.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }

    /// Header of the quoted fold: "Ann · Tue, Oct 6, 2026, 9:30 AM".
    var quoteSummary: String {
        guard let s = source else { return kind == .forward ? "Forwarded message" : "Earlier reply" }
        return [s.fromName ?? s.fromAddress ?? "", EmailCompose.niceDate(s.date)].filter { !$0.isEmpty }.joined(separator: " · ")
    }

    // MARK: Load

    func load() async {
        phase = .loading
        accounts = (try? await client.emailAccounts()) ?? []
        do {
            if let ref {
                let msg: EmailMessage
                if let preloaded { msg = preloaded } else { msg = try await client.readEmail(ref, full: kind == .forward) }
                source = msg
                pristine = kind == .forward ? EmailCompose.forward(msg, ref: ref)
                                            : EmailCompose.reply(to: msg, all: false, mine: myAddresses, ref: ref)
                if kind == .reply, pristine.to.trimmingCharacters(in: .whitespaces).isEmpty {
                    throw EmailComposeError("Cannot reply: the sender address is missing from this email.")
                }
            } else {
                pristine = EmailComposeDraft()
                pristine.accountID = accounts.first { $0.isDefault == true }?.id
            }
            if let saved = Self.stored(pristine.storageKey) {
                draft = saved
                restoredDraft = true
            } else {
                draft = pristine
            }
            showCcBcc = !draft.cc.isEmpty || !draft.bcc.isEmpty
            phase = .ready
            if kind == .forward, !restoredDraft { await stageForwardedAttachments() }
        } catch {
            phase = .failed(AppModel.describe(error))
        }
    }

    /// Forward sends the original's attachments as real attachments (web: `_stageForwardedSourceAttachments`).
    private func stageForwardedAttachments() async {
        guard let ref, let atts = source?.attachments, !atts.isEmpty else { return }
        uploads += 1
        defer { uploads -= 1 }
        for att in atts {
            do { draft.attachments.append(try await client.stageSourceAttachment(ref, index: att.index)) }
            catch { self.error = "Forward attachment failed: \(att.filename)" }
        }
        pristine.attachments = draft.attachments
    }

    private func applyReplyAll() {
        guard kind == .reply, let source, let ref else { return }
        let built = EmailCompose.reply(to: source, all: replyAll, mine: myAddresses, ref: ref)
        draft.to = built.to
        draft.cc = built.cc
        if !built.cc.isEmpty { showCcBcc = true }
    }

    func discardRestored() {
        restoredDraft = false
        let extra = draft.attachments.filter { !pristine.attachments.contains($0) }
        draft = pristine
        Task { for a in extra { try? await client.deleteComposeAttachment(token: a.token) } }
    }

    // MARK: Attachments

    func attach(_ urls: [URL]) async {
        let files = urls.filter { (try? $0.resourceValues(forKeys: [.isDirectoryKey]).isDirectory) != true }
        guard !files.isEmpty else { return }
        uploads += 1
        defer { uploads -= 1 }
        for url in files {
            do { draft.attachments.append(try await client.uploadComposeAttachment(url)) }
            catch { self.error = "Failed to upload \(url.lastPathComponent): \(AppModel.describe(error))" }
        }
    }

    func remove(_ att: ComposeAttachment) {
        draft.attachments.removeAll { $0.token == att.token }
        Task { try? await client.deleteComposeAttachment(token: att.token) }
    }

    // MARK: Autosave

    private func scheduleAutosave() {
        guard phase == .ready else { return }
        autosaveTask?.cancel()
        autosaveTask = Task { [weak self] in
            try? await Task.sleep(for: .milliseconds(800))
            guard !Task.isCancelled else { return }
            self?.persistNow()
        }
    }

    func persistNow() {
        guard phase == .ready else { return }
        autosaveTask?.cancel()
        let key = Self.storePrefix + draft.storageKey
        if draft.sameContent(as: pristine) {
            UserDefaults.standard.removeObject(forKey: key)
            return
        }
        var d = draft
        d.updatedAt = .now
        if let data = try? JSONEncoder().encode(d) {
            UserDefaults.standard.set(data, forKey: key)
            savedLocally = d.updatedAt
        }
    }

    private func clearStored() {
        autosaveTask?.cancel()
        UserDefaults.standard.removeObject(forKey: Self.storePrefix + draft.storageKey)
    }

    nonisolated static func stored(_ key: String) -> EmailComposeDraft? {
        guard let data = UserDefaults.standard.data(forKey: storePrefix + key),
              let d = try? JSONDecoder().decode(EmailComposeDraft.self, from: data) else { return nil }
        guard Date.now.timeIntervalSince(d.updatedAt) < 45 * 86_400 else {
            UserDefaults.standard.removeObject(forKey: storePrefix + key)
            return nil
        }
        return d
    }

    // MARK: Send / draft / schedule

    /// Web `_sendEmail` checks. Returns nil when the draft can go out.
    private func validationError() -> String? {
        if draft.to.trimmingCharacters(in: .whitespaces).isEmpty || draft.outgoingBody.isEmpty { return "To and body are required" }
        if kind == .reply, !hasOwnText { return "Reply body is empty" }
        return nil
    }

    /// Returns false when the user has to confirm sending without an attachment first.
    func readyToSend(force: Bool) -> Bool {
        if let message = validationError() { error = message; return false }
        if !force, draft.attachments.isEmpty, EmailCompose.mentionsAttachment(draft.body) {
            confirmNoAttachment = true
            return false
        }
        return true
    }

    /// True when the mail left; the view closes then.
    func send(force: Bool = false) async -> Bool {
        guard !sending, readyToSend(force: force) else { return false }
        sending = true
        error = nil
        defer { sending = false }
        do {
            try await client.sendEmail(draft)
        } catch {
            self.error = AppModel.describe(error)
            return false
        }
        clearStored()
        saveRecipientsToContacts()
        return true
    }

    func schedule(at date: Date) async -> Bool {
        guard date > .now else { error = "Pick a time in the future"; return false }
        sending = true
        error = nil
        defer { sending = false }
        do {
            try await client.scheduleEmail(draft, at: date)
        } catch {
            self.error = AppModel.describe(error)
            return false
        }
        clearStored()
        return true
    }

    func saveToMailbox() async {
        savingDraft = true
        error = nil
        defer { savingDraft = false }
        do {
            try await client.saveEmailDraft(draft)
            notice = "Draft saved to mailbox"
        } catch {
            self.error = AppModel.describe(error)
        }
    }

    func markSourceUnread() async -> Bool {
        guard let ref else { return false }
        do { try await client.markEmailUnread(ref); return true }
        catch { self.error = AppModel.describe(error); return false }
    }

    /// Close and throw the draft away, including staged uploads.
    func discard() {
        clearStored()
        let tokens = draft.attachments.map(\.token)
        Task { [client] in for t in tokens { try? await client.deleteComposeAttachment(token: t) } }
    }

    /// Web auto-adds every recipient to contacts after a successful send.
    private func saveRecipientsToContacts() {
        var seen = Set<String>()
        var people: [(String, String)] = []
        for piece in [draft.to, draft.cc, draft.bcc].joined(separator: ",").split(whereSeparator: { $0 == "," || $0 == ";" }) {
            let s = piece.trimmingCharacters(in: .whitespaces)
            let email = EmailCompose.extractEmail(s)
            guard email.contains("@"), seen.insert(email).inserted else { continue }
            let name = s.firstMatch(of: /^(.*?)</).map { $0.1.trimmingCharacters(in: CharacterSet(charactersIn: "\"' ")) } ?? ""
            people.append((name, email))
        }
        Task { [client] in for (name, email) in people { try? await client.addContact(name: name, email: email) } }
    }

    // MARK: AI

    /// Fills an empty body with an AI draft (web: `_aiReply`, only when there's no own text yet).
    func aiDraft(hint: String, model: String?) async {
        guard !hasOwnText else { error = "Reply already has text"; return }
        let hint = hint.trimmingCharacters(in: .whitespacesAndNewlines)
        var original = source.map(EmailCompose.plainBody) ?? draft.quote
        if original.isEmpty {
            guard !hint.isEmpty else { error = "Describe what to write first"; return }
            original = "(no prior email — compose a new message based on the To, Subject, and user instructions)"
        }
        aiBusy = true
        error = nil
        defer { aiBusy = false }
        do {
            let r = try await client.aiReply(to: draft.to, subject: draft.subject, original: original, hint: hint,
                                             source: kind == .new ? nil : ref, messageID: draft.inReplyTo, model: model)
            draft.body = r.text
            notice = "AI draft inserted (\(r.model ?? "AI"))"
        } catch {
            self.error = "AI reply failed: \(AppModel.describe(error))"
        }
    }
}
