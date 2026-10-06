import Foundation

// Email compose / reply / forward (web: static/js/document.js email doc type,
// emailInbox.js `_openEmail`, emailLibrary/replyRecipients.js, signatureFold.js;
// routes: routes/email_routes.py /send /draft /schedule /compose-upload
// /compose-from-attachment /ai-reply /read, routes/contacts /search /add).
// Mail routes answer 200 with {"success": false, "error": …} on failure, so every
// call here checks the envelope and throws `EmailComposeError` with the server's text.

// MARK: - Types

public struct EmailComposeError: LocalizedError, Sendable, Equatable {
    public let message: String
    public init(_ message: String) { self.message = message }
    public var errorDescription: String? { message }
}

/// `GET /api/email/read/{uid}`; only what compose uses.
public struct EmailMessage: Decodable, Sendable, Equatable {
    public var uid: String?
    public var folder: String?
    public var messageId: String?
    public var subject: String?
    public var fromName: String?
    public var fromAddress: String?
    public var to: String?
    public var cc: String?
    public var date: String?
    public var references: String?
    public var body: String?
    public var bodyHtml: String?
    public var attachments: [EmailAttachmentInfo]?
    public var senderSignature: String?
    public var error: String?

    public init(uid: String? = nil, folder: String? = nil, messageId: String? = nil, subject: String? = nil,
                fromName: String? = nil, fromAddress: String? = nil, to: String? = nil, cc: String? = nil,
                date: String? = nil, references: String? = nil, body: String? = nil, bodyHtml: String? = nil,
                attachments: [EmailAttachmentInfo]? = nil, senderSignature: String? = nil) {
        self.uid = uid; self.folder = folder; self.messageId = messageId; self.subject = subject
        self.fromName = fromName; self.fromAddress = fromAddress; self.to = to; self.cc = cc
        self.date = date; self.references = references; self.body = body; self.bodyHtml = bodyHtml
        self.attachments = attachments; self.senderSignature = senderSignature
    }
}

public struct EmailAttachmentInfo: Codable, Sendable, Equatable {
    public var index: Int
    public var filename: String
    public var size: Int?
    public init(index: Int, filename: String, size: Int? = nil) { self.index = index; self.filename = filename; self.size = size }
}

/// `GET /api/email/accounts` row.
public struct EmailAccount: Decodable, Sendable, Identifiable, Equatable {
    public var id: String
    public var name: String?
    public var isDefault: Bool?
    public var fromAddress: String?
    public var imapUser: String?
    public var smtpHost: String?
    public var displayName: String?

    public var label: String {
        if let name, !name.isEmpty { return name }
        return fromAddress ?? imapUser ?? id
    }
}

/// `GET /api/contacts/search` row.
public struct ContactMatch: Decodable, Sendable, Equatable {
    public var name: String
    public var emails: [String]?
}

/// A file staged with `/api/email/compose-upload` (or from a source email when forwarding).
public struct ComposeAttachment: Codable, Sendable, Equatable, Identifiable {
    public var token: String
    public var filename: String
    public var size: Int
    public var id: String { token }
    public init(token: String, filename: String, size: Int) { self.token = token; self.filename = filename; self.size = size }
}

/// Points compose at a source message: `[accountID|][folder:]uid`, e.g. `"Sent:42"` or
/// `"acct1|INBOX:7"`. A bare uid means INBOX on the default account.
public struct EmailMessageRef: Sendable, Equatable {
    public var uid: String
    public var folder: String
    public var accountID: String?

    public init(uid: String, folder: String = "INBOX", accountID: String? = nil) {
        self.uid = uid; self.folder = folder; self.accountID = accountID
    }

    public init(_ raw: String) {
        var rest = Substring(raw)
        var account: String?
        if let bar = rest.firstIndex(of: "|") {
            account = String(rest[..<bar])
            rest = rest[rest.index(after: bar)...]
        }
        // UIDs are numeric, so the last colon splits even "[Gmail]/All Mail:5".
        if let colon = rest.lastIndex(of: ":") {
            self.init(uid: String(rest[rest.index(after: colon)...]), folder: String(rest[..<colon]),
                      accountID: account?.isEmpty == false ? account : nil)
        } else {
            self.init(uid: String(rest), accountID: account?.isEmpty == false ? account : nil)
        }
    }

    public var string: String { (accountID.map { "\($0)|" } ?? "") + "\(folder):\(uid)" }
}

/// Everything an outgoing message carries. Codable so the compose window can autosave it.
public struct EmailComposeDraft: Codable, Sendable, Equatable {
    public var to = ""
    public var cc = ""
    public var bcc = ""
    public var subject = ""
    /// The user's own text.
    public var body = ""
    /// Quoted history (reply) or forwarded message, appended below `body` on send.
    public var quote = ""
    public var inReplyTo = ""
    public var references = ""
    public var sourceUid = ""
    public var sourceFolder = ""
    public var accountID: String?
    public var attachments: [ComposeAttachment] = []
    public var updatedAt = Date()

    public init() {}

    /// What goes on the wire (web: rich body innerText, blank runs collapsed, trimmed).
    public var outgoingBody: String {
        let own = body.trimmingCharacters(in: .whitespacesAndNewlines)
        let q = quote.trimmingCharacters(in: .whitespacesAndNewlines)
        let joined = [own, q].filter { !$0.isEmpty }.joined(separator: "\n\n")
        return joined.replacing(/\n{3,}/, with: "\n\n")
    }

    /// Autosave slot (web: `_emailLocalDraftKey`, folder|uid|in-reply-to); new mail shares one slot.
    public var storageKey: String {
        sourceUid.isEmpty ? "new" : "\(sourceFolder.isEmpty ? "INBOX" : sourceFolder)|\(sourceUid)|\(inReplyTo)"
    }

    /// Ignores the timestamp, so "did the user change anything" compares content only.
    public func sameContent(as other: EmailComposeDraft) -> Bool {
        var a = self, b = other
        a.updatedAt = .distantPast; b.updatedAt = .distantPast
        return a == b
    }
}

// MARK: - Pure compose logic

public enum EmailCompose {
    public static let previousSeparator = "---------- Previous message ----------"
    public static let forwardSeparator = "---------- Forwarded message ----------"

    /// Bare lowercased address from `"Name <a@b>"` or `"a@b"` (replyRecipients.js `extractEmail`).
    public static func extractEmail(_ addr: String) -> String {
        if let m = addr.firstMatch(of: /<([^>]+)>/) { return m.1.trimmingCharacters(in: .whitespaces).lowercased() }
        return addr.trimmingCharacters(in: .whitespaces).lowercased()
    }

    public static func splitAddresses(_ raw: String?) -> [String] {
        (raw ?? "").split(separator: ",").map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty }
    }

    /// Reply-all Cc: original To + Cc minus my addresses, "Name <email>" kept (`buildReplyAllCc`).
    public static func replyAllCc(to: String?, cc: String?, mine: [String]) -> String {
        let me = Set(mine.map { $0.lowercased() }.filter { !$0.isEmpty })
        return (splitAddresses(to) + splitAddresses(cc)).filter { !me.contains(extractEmail($0)) }.joined(separator: ", ")
    }

    /// True when the message has someone besides the sender and me (web shows "Reply all" then).
    public static func hasOtherRecipients(_ msg: EmailMessage, mine: [String]) -> Bool {
        !replyAllCc(to: msg.to, cc: msg.cc, mine: mine + [msg.fromAddress ?? ""]).isEmpty
    }

    /// Plain-text body, falling back to stripped HTML (emailInbox.js `_openEmail`).
    public static func plainBody(_ msg: EmailMessage) -> String {
        if let b = msg.body, !b.isEmpty { return b }
        guard let html = msg.bodyHtml, !html.isEmpty else { return "" }
        return html
            .replacing(/(?is)<style.*?<\/style>/, with: "")
            .replacing(/(?is)<script.*?<\/script>/, with: "")
            .replacing(/(?i)<br\s*\/?>/, with: "\n")
            .replacing(/(?i)<\/p>/, with: "\n\n")
            .replacing(/<[^>]+>/, with: "")
            .replacingOccurrences(of: "&nbsp;", with: " ")
            .replacingOccurrences(of: "&lt;", with: "<")
            .replacingOccurrences(of: "&gt;", with: ">")
            .replacingOccurrences(of: "&quot;", with: "\"")
            .replacingOccurrences(of: "&amp;", with: "&")
            .replacing(/\n{3,}/, with: "\n\n")
            .trimmingCharacters(in: .whitespacesAndNewlines)
    }

    /// "Tue, Oct 6, 2026, 9:30 AM" for an ISO date; the raw string when it doesn't parse.
    public static func niceDate(_ raw: String?) -> String {
        guard let raw, !raw.isEmpty else { return "" }
        let iso = ISO8601DateFormatter()
        var date = iso.date(from: raw)
        if date == nil {
            iso.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
            date = iso.date(from: raw)
        }
        guard let date else { return raw }
        return date.formatted(.dateTime.weekday(.abbreviated).month(.abbreviated).day().year().hour().minute())
    }

    private static func sender(_ msg: EmailMessage) -> String {
        "\(msg.fromName ?? msg.fromAddress ?? "") <\(msg.fromAddress ?? "")>"
    }

    /// Reply / reply-all draft (emailInbox.js `_openEmail`): To/Cc rules incl. replying from
    /// Sent, no doubled "Re:", threading headers, and the quoted original.
    public static func reply(to msg: EmailMessage, all: Bool, mine: [String], ref: EmailMessageRef) -> EmailComposeDraft {
        let isMine = { (addr: String) in mine.contains { $0.lowercased() == extractEmail(addr) && !$0.isEmpty } }
        let fromIsMe = isMine(msg.fromAddress ?? "")
        let toWithoutMe = splitAddresses(msg.to).filter { !isMine($0) }
        let ccWithoutMe = splitAddresses(msg.cc).filter { !isMine($0) }

        var d = EmailComposeDraft()
        d.to = fromIsMe ? (toWithoutMe.isEmpty ? (ccWithoutMe.first ?? msg.fromAddress ?? "") : toWithoutMe.joined(separator: ", "))
                        : (msg.fromAddress ?? "")
        if all {
            if fromIsMe {
                let toEmails = Set(toWithoutMe.map(extractEmail))
                d.cc = ccWithoutMe.filter { !toEmails.contains(extractEmail($0)) }.joined(separator: ", ")
            } else {
                d.cc = replyAllCc(to: msg.to, cc: msg.cc, mine: mine)
            }
        }
        let subject = (msg.subject ?? "").trimmingCharacters(in: .whitespaces)
        d.subject = subject.firstMatch(of: /^(?i)re\s*:/) != nil ? subject : "Re: \(subject)"
        let mid = msg.messageId ?? ""
        d.inReplyTo = mid
        if !mid.isEmpty, let refs = msg.references, !refs.isEmpty { d.references = "\(refs) \(mid)" } else { d.references = mid }
        d.sourceUid = ref.uid
        d.sourceFolder = ref.folder
        d.accountID = ref.accountID
        let quoted = plainBody(msg).split(separator: "\n", omittingEmptySubsequences: false).map { "> \($0)" }.joined(separator: "\n")
        d.quote = "\(previousSeparator)\nOn \(niceDate(msg.date)), \(sender(msg)) wrote:\n\(quoted)"
        return d
    }

    /// Forward draft: empty To, "Fwd:" once, forwarded header block plus body.
    public static func forward(_ msg: EmailMessage, ref: EmailMessageRef) -> EmailComposeDraft {
        var d = EmailComposeDraft()
        let subject = (msg.subject ?? "").trimmingCharacters(in: .whitespaces)
        d.subject = subject.firstMatch(of: /^(?i)fwd?\s*:/) != nil ? subject : "Fwd: \(subject)"
        d.sourceUid = ref.uid
        d.sourceFolder = ref.folder
        d.accountID = ref.accountID
        var q = "\(forwardSeparator)\nFrom: \(sender(msg))\nDate: \(niceDate(msg.date))\nSubject: \(msg.subject ?? "")\n"
        if let to = msg.to, !to.isEmpty { q += "To: \(to)\n" }
        d.quote = q + "\n" + plainBody(msg)
        return d
    }

    // MARK: Recipients field (document.js `_splitRecipientsAndFragment` / `_commitRecipient`)

    /// The in-progress recipient after the last comma.
    public static func fragment(of field: String) -> String {
        guard let cut = field.lastIndex(of: ",") else { return field.trimmingCharacters(in: .whitespaces) }
        return field[field.index(after: cut)...].trimmingCharacters(in: .whitespaces)
    }

    /// Replaces the fragment with `email` and leaves ", " for the next one.
    public static func commit(_ email: String, into field: String) -> String {
        guard let cut = field.lastIndex(of: ",") else { return email + ", " }
        let head = field[...cut].trimmingCharacters(in: .whitespaces)
        return head + " " + email + ", "
    }

    public static func looksLikeEmail(_ s: String) -> Bool {
        s.trimmingCharacters(in: .whitespaces).wholeMatch(of: /[^@\s,]+@[^@\s,]+\.[^@\s,]+/) != nil
    }

    /// Emails already in a field, lowercased (suggestions skip these).
    public static func entered(in field: String) -> Set<String> {
        Set(splitAddresses(field).map(extractEmail))
    }

    // MARK: Send checks

    /// Own text mentions an attachment (document.js `_ATTACH_RE`, quoted lines ignored).
    public static func mentionsAttachment(_ text: String) -> Bool {
        let own = text.split(separator: "\n", omittingEmptySubsequences: false)
            .prefix { !$0.hasPrefix(">") && $0.firstMatch(of: /^On .* wrote:/) == nil }
            .joined(separator: "\n")
        return own.firstMatch(of: /(?i)\b(attach(ed|ment|ments|ing)?|enclosed|enclosing|PFA|find attached|see attached|ci-joint|en pi[eè]ce jointe|joint|jointe|anbei|im Anhang|beigef[uü]gt|fichier joint)\b/) != nil
            || own.contains("添付")
    }

    // MARK: AI reply text (emailInbox.js `_cleanAiReplyText` + document.js re-quote strip)

    public static func cleanAIReply(_ raw: String) -> String {
        var t = raw
        if let open = t.firstMatch(of: /(?i)<<<\s*(?:REPLY|SUMMARY|OUTPUT)\s*>>+/) {
            t = String(t[open.range.upperBound...])
            if let close = t.firstMatch(of: /(?i)<<<\s*END\s*>>+/) { t = String(t[..<close.range.lowerBound]) }
        }
        t = t.replacing(/(?i)<<<\s*(?:REPLY|SUMMARY|OUTPUT|END)\s*>>+/, with: "")
            .replacing(/(?i)<\/?\|(?:assistant|assistan|user|system|tool)\|>?|<\/\|end\|>?/, with: "")
        // The model sometimes re-quotes the thread; the real quote is already attached.
        if let quote = t.firstMatch(of: /(?m)\n*^On\b[\s\S]*?\bwrote:[\s\S]*$/) { t = String(t[..<quote.range.lowerBound]) }
        return t.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    // MARK: Signature folding (signatureFold.js `_foldSignature`, plain-text form)

    static let sigBloatMinChars = 200

    /// Splits a trailing signature / disclaimer off `text` so it can sit in a collapsed fold.
    /// Tries the sender's learned signature, then a `-- ` delimiter, then a closing line
    /// ("Best regards," + name) followed by contact bloat. Short signatures stay inline.
    public static func foldSignature(_ text: String, hint: String? = nil) -> (body: String, signature: String?) {
        func bloated(_ s: Substring) -> Bool {
            s.replacing(/\s+/, with: " ").trimmingCharacters(in: .whitespaces).count >= sigBloatMinChars
        }
        if let hint, hint.count >= 20 {
            let closing = /^(?i)(?:Best regards|Best wishes|Kind regards|Yours (?:truly|sincerely|faithfully)|Sincerely|Cheers|Thanks|Thank you|Regards|Warm regards|Many thanks|Take care)[,!.\s]*$/
            let lines = hint.split(whereSeparator: \.isNewline).map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty }
            if let anchor = lines.first(where: { $0.count >= 8 && $0.wholeMatch(of: closing) == nil }) ?? lines.first,
               anchor.count >= 8, let r = text.range(of: anchor, options: .backwards), bloated(text[r.lowerBound...]) {
                return (String(text[..<r.lowerBound]).trimmingCharacters(in: .whitespacesAndNewlines), String(text[r.lowerBound...]))
            }
        }
        if let m = text.firstMatch(of: /\n[ \t>]*--[ \t]*\n/) {
            let rest = text[m.range.upperBound...]
            if bloated(rest) { return (String(text[..<m.range.lowerBound]), String(rest)) }
        }
        let closings = /(?im)^[ \t>]*(?:Best regards|Best wishes|Kind regards|Yours truly|Yours sincerely|Yours faithfully|Best,|Cheers,|Thanks,|Thank you,|Regards,|Sincerely,?|Warm regards|Many thanks|Talk soon|Take care)[^\n]*\n/
        if let m = text.matches(of: closings).last {
            // Keep the closing and the name line visible; fold what follows.
            var cut = m.range.upperBound
            if let nameEnd = text[cut...].firstIndex(of: "\n"),
               text[cut..<nameEnd].firstMatch(of: /(?i)@|tel\.?:|mobile:|phone:|www\.|https?:\/\//) == nil {
                cut = text.index(after: nameEnd)
            }
            let rest = text[cut...]
            if bloated(rest) { return (String(text[..<cut]).trimmingCharacters(in: .newlines), String(rest)) }
        }
        return (text, nil)
    }
}

// MARK: - API

extension OdysseusClient {
    /// Every mail route's reply shape; `success == false` carries `error`.
    struct MailResult: Decodable {
        var success: Bool?
        var error: String?
        var token: String?
        var filename: String?
        var size: Int?
        var reply: String?
        var modelUsed: String?

        func checked(_ fallback: String) throws -> MailResult {
            guard success == true else { throw EmailComposeError(error ?? fallback) }
            return self
        }

        func attachment() throws -> ComposeAttachment {
            guard let token else { throw EmailComposeError(error ?? "Upload failed") }
            return ComposeAttachment(token: token, filename: filename ?? token, size: size ?? 0)
        }
    }

    /// Wire body shared by /send, /draft and /schedule (SendEmailRequest in email_helpers.py).
    struct OutgoingEmail: Encodable {
        var to: String
        var cc, bcc: String?
        var subject, body: String
        var inReplyTo, references: String?
        var attachments: [String]?
        var accountId: String?
        var sourceUid, sourceFolder: String?
        var waitForDelivery: Bool?
        var sendAt: String?

        init(_ d: EmailComposeDraft) {
            func opt(_ s: String) -> String? { let t = s.trimmingCharacters(in: .whitespaces); return t.isEmpty ? nil : t }
            to = d.to.trimmingCharacters(in: .whitespaces)
            cc = opt(d.cc); bcc = opt(d.bcc)
            subject = d.subject.trimmingCharacters(in: .whitespaces)
            body = d.outgoingBody
            inReplyTo = opt(d.inReplyTo); references = opt(d.references)
            attachments = d.attachments.isEmpty ? nil : d.attachments.map(\.token)
            accountId = d.accountID.flatMap(opt)
            sourceUid = opt(d.sourceUid); sourceFolder = opt(d.sourceFolder)
        }
    }

    /// The source message; `full` fetches attachment metadata too (used when forwarding).
    public func readEmail(_ ref: EmailMessageRef, full: Bool = false) async throws -> EmailMessage {
        var query = ["folder": ref.folder]
        if let a = ref.accountID { query["account_id"] = a }
        if full { query["full"] = "1" }
        let msg: EmailMessage = try await getJSON("api/email/read/\(ref.uid)", query: query)
        if let error = msg.error { throw EmailComposeError(error) }
        return msg
    }

    public func emailAccounts() async throws -> [EmailAccount] {
        struct Reply: Decodable { var accounts: [EmailAccount] }
        let reply: Reply = try await getJSON("api/email/accounts")
        return reply.accounts
    }

    /// Up to 10 contacts whose name or email contains `query`.
    public func searchContacts(_ query: String) async throws -> [ContactMatch] {
        struct Reply: Decodable { var results: [ContactMatch] }
        let reply: Reply = try await getJSON("api/contacts/search", query: ["q": query])
        return reply.results
    }

    /// Saves a recipient to contacts; existing ones are left alone server-side.
    public func addContact(name: String, email: String) async throws {
        struct Body: Encodable { var name, email: String }
        let _: Ignored = try await sendJSON("api/contacts/add", body: Body(name: name, email: email))
    }

    public func uploadComposeAttachment(_ file: URL) async throws -> ComposeAttachment {
        let r: MailResult = try await upload("api/email/compose-upload", files: [("file", file)])
        return try r.checked("Upload failed").attachment()
    }

    /// Stages one of the source email's attachments for sending (forward).
    public func stageSourceAttachment(_ ref: EmailMessageRef, index: Int) async throws -> ComposeAttachment {
        var q = [URLQueryItem(name: "folder", value: ref.folder)]
        if let a = ref.accountID { q.append(URLQueryItem(name: "account_id", value: a)) }
        let r: MailResult = try await send(request("api/email/compose-from-attachment/\(ref.uid)/\(index)", method: "POST", query: q))
        return try r.checked("Attachment not found").attachment()
    }

    public func deleteComposeAttachment(token: String) async throws {
        try await call("api/email/compose-upload/\(token)", method: "DELETE")
    }

    /// Sends and waits for SMTP (+ Sent append, + marking the source answered server-side).
    public func sendEmail(_ draft: EmailComposeDraft) async throws {
        var body = OutgoingEmail(draft)
        body.waitForDelivery = true
        let r: MailResult = try await sendJSON("api/email/send", body: body)
        _ = try r.checked("Failed to send")
    }

    /// Appends to the mailbox's Drafts folder.
    public func saveEmailDraft(_ draft: EmailComposeDraft) async throws {
        let r: MailResult = try await sendJSON("api/email/draft", body: OutgoingEmail(draft))
        _ = try r.checked("Failed to save draft")
    }

    public func scheduleEmail(_ draft: EmailComposeDraft, at date: Date) async throws {
        var body = OutgoingEmail(draft)
        body.sendAt = date.ISO8601Format()
        let r: MailResult = try await sendJSON("api/email/schedule", body: body)
        _ = try r.checked("Failed to schedule")
    }

    /// Drafts a reply in the user's style. `original` is the text being answered (or a
    /// placeholder for new mail, where `hint` carries the intent).
    public func aiReply(to: String, subject: String, original: String, hint: String,
                        source: EmailMessageRef?, messageID: String, model: String?) async throws -> (text: String, model: String?) {
        struct Body: Encodable {
            var to, subject, originalBody, messageId, uid, folder, userHint: String
            var model: String?
            var accountId: String?
            var fast = true
        }
        let body = Body(to: to, subject: subject, originalBody: original, messageId: messageID,
                        uid: source?.uid ?? "", folder: source?.folder ?? "INBOX", userHint: hint,
                        model: model, accountId: source?.accountID)
        let r: MailResult = try await sendJSON("api/email/ai-reply", body: body)
        let checked = try r.checked("AI reply could not be generated")
        let text = EmailCompose.cleanAIReply(checked.reply ?? "")
        guard !text.isEmpty else { throw EmailComposeError("AI returned an empty response.") }
        return (text, checked.modelUsed)
    }

    public func markEmailUnread(_ ref: EmailMessageRef) async throws {
        var q = [URLQueryItem(name: "folder", value: ref.folder)]
        if let a = ref.accountID { q.append(URLQueryItem(name: "account_id", value: a)) }
        _ = try await raw(request("api/email/mark-unread/\(ref.uid)", method: "POST", query: q), check: true)
    }
}
