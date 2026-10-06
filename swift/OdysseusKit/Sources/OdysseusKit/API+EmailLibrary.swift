import Foundation

// The email library (static/js/emailLibrary.js): mailbox list, search, filters,
// tags, bulk actions, reader actions, AI summary/translation, attachment
// export, scheduled sends, reminders, auto-reply, writing style and the
// newsletter unsubscribe review. Routes live in routes/email_routes.py.
// Types are namespaced under `EmailLibrary` so sibling email areas can define
// their own without clashing.

public enum EmailLibrary {
    /// The library's filter picker (the hidden `#email-lib-filter` select).
    public static let filters: [(value: String, label: String)] = [
        ("all", "All"), ("unread", "Unread"), ("favorites", "Favorites"), ("undone", "Undone"),
        ("reminders", "Reminders"), ("unanswered", "Unanswered"), ("pending_30d", "Pending · 30d"),
        ("stale_30d", "Stale · >30d"),
    ]
    public static let tagFilters: [(value: String, label: String)] = [
        ("tag:urgent", "Urgent"), ("tag:reply-soon", "Reply soon"), ("tag:action-needed", "Action needed"),
        ("tag:bills", "Bills"), ("tag:receipt", "Receipt"), ("tag:travel", "Travel"), ("tag:spam", "Spam"),
    ]
    /// Virtual folder the web adds under the real ones.
    public static let scheduledFolder = "__scheduled__"

    public struct Account: Decodable, Sendable, Identifiable, Hashable {
        public var id: String
        public var name: String?
        public var isDefault: Bool?
        public var enabled: Bool?
        public var fromAddress: String?
        public var imapUser: String?
        public var label: String { [name, fromAddress, imapUser].compactMap { $0 }.first { !$0.isEmpty } ?? "account" }
    }

    public struct Sync: Decodable, Sendable, Hashable {
        public var source: String?
        public var updatedAt: String?
    }

    public struct Message: Decodable, Sendable, Identifiable, Hashable {
        public var uid: String
        public var subject: String
        public var fromName: String
        public var fromAddress: String
        public var to: String
        public var cc: String
        public var date: String
        public var isRead: Bool
        public var isAnswered: Bool
        public var isFlagged: Bool
        public var hasAttachments: Bool
        public var folder: String?
        public var accountId: String?
        public var tags: [String]
        public var isSpamVerdict: Bool
        public var cachedSummary: String?
        public var snippet: String?
        public var calendarEventUids: [String]
        public var id: String { uid }

        enum CodingKeys: String, CodingKey {
            case uid, subject, fromName, fromAddress, to, cc, date, isRead, isAnswered, isFlagged, hasAttachments
            case folder, accountId, tags, isSpamVerdict, cachedSummary, snippet, preview, calendarEventUids
        }

        public init(from decoder: Decoder) throws {
            let c = try decoder.container(keyedBy: CodingKeys.self)
            uid = try c.flexString(.uid) ?? ""
            subject = try c.decodeIfPresent(String.self, forKey: .subject) ?? ""
            fromName = try c.decodeIfPresent(String.self, forKey: .fromName) ?? ""
            fromAddress = try c.decodeIfPresent(String.self, forKey: .fromAddress) ?? ""
            to = try c.decodeIfPresent(String.self, forKey: .to) ?? ""
            cc = try c.decodeIfPresent(String.self, forKey: .cc) ?? ""
            date = try c.decodeIfPresent(String.self, forKey: .date) ?? ""
            isRead = try c.decodeIfPresent(Bool.self, forKey: .isRead) ?? true
            isAnswered = try c.decodeIfPresent(Bool.self, forKey: .isAnswered) ?? false
            isFlagged = try c.decodeIfPresent(Bool.self, forKey: .isFlagged) ?? false
            hasAttachments = try c.decodeIfPresent(Bool.self, forKey: .hasAttachments) ?? false
            folder = try c.decodeIfPresent(String.self, forKey: .folder)
            accountId = try c.flexString(.accountId)
            tags = (try? c.decodeIfPresent([String].self, forKey: .tags)) ?? []
            isSpamVerdict = (try? c.decodeIfPresent(Bool.self, forKey: .isSpamVerdict)) ?? false
            cachedSummary = try? c.decodeIfPresent(String.self, forKey: .cachedSummary)
            snippet = (try? c.decodeIfPresent(String.self, forKey: .snippet))
                ?? (try? c.decodeIfPresent(String.self, forKey: .preview))
            calendarEventUids = (try? c.decodeIfPresent([String].self, forKey: .calendarEventUids)) ?? []
        }
    }

    public struct Page: Decodable, Sendable {
        public var emails: [Message]
        public var total: Int
        public var sync: Sync?
        public var error: String?

        enum CodingKeys: String, CodingKey { case emails, total, sync, error }
        public init(from decoder: Decoder) throws {
            let c = try decoder.container(keyedBy: CodingKeys.self)
            emails = try c.decodeIfPresent([Message].self, forKey: .emails) ?? []
            total = try c.decodeIfPresent(Int.self, forKey: .total) ?? emails.count
            sync = try? c.decodeIfPresent(Sync.self, forKey: .sync)
            error = try c.decodeIfPresent(String.self, forKey: .error)
        }
    }

    public struct Attachment: Decodable, Sendable, Hashable, Identifiable {
        public var index: Int
        public var filename: String
        public var size: Int?
        public var sourceUid: String?
        public var sourceFolder: String?
        public var id: String { "\(sourceUid ?? "")/\(index)" }

        enum CodingKeys: String, CodingKey { case index, filename, size, sourceUid, sourceFolder }
        public init(from decoder: Decoder) throws {
            let c = try decoder.container(keyedBy: CodingKeys.self)
            index = try c.decodeIfPresent(Int.self, forKey: .index) ?? 0
            filename = try c.decodeIfPresent(String.self, forKey: .filename) ?? "attachment"
            size = try? c.decodeIfPresent(Int.self, forKey: .size)
            sourceUid = try c.flexString(.sourceUid)
            sourceFolder = try c.decodeIfPresent(String.self, forKey: .sourceFolder)
        }

        /// Inline logos and signature images the web hides by default (`_isLikelySignatureImage`).
        public var isLikelySignatureImage: Bool {
            let name = filename.lowercased()
            guard name.range(of: #"\.(png|jpe?g|gif|bmp|svg|webp)$"#, options: .regularExpression) != nil else { return false }
            if name.range(of: #"^image\d{3,}\.(png|jpe?g|gif)$"#, options: .regularExpression) != nil { return true }
            if name.range(of: #"^(signature|logo|sig|footer|banner)[-_\d]*\.(png|jpe?g|gif|svg)$"#, options: .regularExpression) != nil { return true }
            if let size, size > 0, size < 30 * 1024 { return true }
            return false
        }
    }

    public struct Detail: Decodable, Sendable {
        public var uid: String
        public var folder: String?
        public var messageId: String?
        public var subject: String
        public var fromName: String
        public var fromAddress: String
        public var to: String
        public var cc: String
        public var date: String
        public var body: String
        /// Raw HTML part; the reader sanitizes it before display.
        public var bodyHtml: String?
        /// Server thread parse (`src/email_thread_parser.parse_thread`): level 0 is
        /// the current reply, deeper levels are quoted history.
        public var threadTurns: [ThreadTurn]?
        /// Cached plain-text cut points (code-point offsets into `body`).
        public var boundaries: Boundaries?
        /// The sender's learned signature, used to fold it (`_tryFoldHintSig`).
        public var senderSignature: String?
        public var attachments: [Attachment]
        public var relatedAttachments: [Attachment]
        public var attachmentsDeferred: Bool
        public var cachedSummary: String?
        public var markSeenFailed: Bool
        public var error: String?

        enum CodingKeys: String, CodingKey {
            case uid, folder, messageId, subject, fromName, fromAddress, to, cc, date, body
            case bodyHtml, threadTurns, boundaries, senderSignature
            case attachments, relatedAttachments, attachmentsDeferred, cachedSummary, markSeenFailed, error
        }
        public init(from decoder: Decoder) throws {
            let c = try decoder.container(keyedBy: CodingKeys.self)
            uid = try c.flexString(.uid) ?? ""
            folder = try c.decodeIfPresent(String.self, forKey: .folder)
            messageId = try c.decodeIfPresent(String.self, forKey: .messageId)
            subject = try c.decodeIfPresent(String.self, forKey: .subject) ?? ""
            fromName = try c.decodeIfPresent(String.self, forKey: .fromName) ?? ""
            fromAddress = try c.decodeIfPresent(String.self, forKey: .fromAddress) ?? ""
            to = try c.decodeIfPresent(String.self, forKey: .to) ?? ""
            cc = try c.decodeIfPresent(String.self, forKey: .cc) ?? ""
            date = try c.decodeIfPresent(String.self, forKey: .date) ?? ""
            body = try c.decodeIfPresent(String.self, forKey: .body) ?? ""
            bodyHtml = try? c.decodeIfPresent(String.self, forKey: .bodyHtml)
            threadTurns = try? c.decodeIfPresent([ThreadTurn].self, forKey: .threadTurns)
            boundaries = try? c.decodeIfPresent(Boundaries.self, forKey: .boundaries)
            senderSignature = try? c.decodeIfPresent(String.self, forKey: .senderSignature)
            attachments = (try? c.decodeIfPresent([Attachment].self, forKey: .attachments)) ?? []
            relatedAttachments = (try? c.decodeIfPresent([Attachment].self, forKey: .relatedAttachments)) ?? []
            attachmentsDeferred = (try? c.decodeIfPresent(Bool.self, forKey: .attachmentsDeferred)) ?? false
            cachedSummary = try? c.decodeIfPresent(String.self, forKey: .cachedSummary)
            markSeenFailed = (try? c.decodeIfPresent(Bool.self, forKey: .markSeenFailed)) ?? false
            error = try c.decodeIfPresent(String.self, forKey: .error)
        }
    }

    public struct ThreadTurn: Decodable, Sendable, Hashable {
        public var level: Int
        public var bodyHtml: String?
        public var meta: String?
        public init(level: Int, bodyHtml: String?, meta: String?) { self.level = level; self.bodyHtml = bodyHtml; self.meta = meta }
    }

    public struct Boundaries: Decodable, Sendable, Hashable {
        public var sigStart: Int?
        public var quoteStart: Int?
        public init(sigStart: Int?, quoteStart: Int?) { self.sigStart = sigStart; self.quoteStart = quoteStart }
    }

    /// Attachments `attachment-as-doc` can turn into a document (web `_OPENABLE_RE`).
    public static func opensAsDocument(_ filename: String) -> Bool {
        filename.range(of: #"\.(pdf|docx|txt|md|markdown|eml)$"#, options: [.regularExpression, .caseInsensitive]) != nil
    }

    /// An address-book entry (`/api/contacts/list`).
    public struct AddressBookEntry: Decodable, Sendable {
        public var name: String?
        public var emails: [String]?
    }

    public struct Scheduled: Decodable, Sendable, Identifiable, Hashable {
        public var id: String
        public var to: String?
        public var subject: String?
        public var sendAt: String?
        public var status: String?
        public var error: String?

        enum CodingKeys: String, CodingKey { case id, to, subject, sendAt, status, error }
        public init(from decoder: Decoder) throws {
            let c = try decoder.container(keyedBy: CodingKeys.self)
            id = try c.flexString(.id) ?? ""
            to = try c.decodeIfPresent(String.self, forKey: .to)
            subject = try c.decodeIfPresent(String.self, forKey: .subject)
            sendAt = try c.decodeIfPresent(String.self, forKey: .sendAt)
            status = try c.decodeIfPresent(String.self, forKey: .status)
            error = try c.decodeIfPresent(String.self, forKey: .error)
        }
    }

    public struct Contact: Decodable, Sendable, Hashable {
        public var name: String
        public var address: String
        public init(name: String, address: String) { self.name = name; self.address = address }
    }

    /// The auto-reply part of `/api/email/config` (web `_normalizeAutoReplyConfig`).
    public struct AutoReply: Codable, Sendable, Equatable {
        public static let defaultSubject = "(Away) {subject}"
        public static let defaultMessage = "Thanks for your email. I'm away and may be slower to reply."

        public var emailAutoReply = false
        public var emailAutoReplyStart = ""
        public var emailAutoReplyEnd = ""
        public var emailAutoReplySubject = defaultSubject
        public var emailAutoReplyMessage = ""
        public var emailAutoReplyCooldown = "period"
        public var emailAutoReplyScope = "all"
        public var emailAutoReplyAccountId = ""
        public var emailAutoReplyExcludeAutomated = true
        public var emailAutoReplyPauseNotifications = false

        public init() {}
        public init(from decoder: Decoder) throws {
            let c = try decoder.container(keyedBy: CodingKeys.self)
            emailAutoReply = (try? c.decodeIfPresent(Bool.self, forKey: .emailAutoReply)) ?? false
            emailAutoReplyStart = (try? c.decodeIfPresent(String.self, forKey: .emailAutoReplyStart)) ?? ""
            emailAutoReplyEnd = (try? c.decodeIfPresent(String.self, forKey: .emailAutoReplyEnd)) ?? ""
            emailAutoReplySubject = (try? c.decodeIfPresent(String.self, forKey: .emailAutoReplySubject))
                .flatMap { $0.isEmpty ? nil : $0 } ?? Self.defaultSubject
            emailAutoReplyMessage = (try? c.decodeIfPresent(String.self, forKey: .emailAutoReplyMessage)) ?? ""
            emailAutoReplyCooldown = (try? c.decodeIfPresent(String.self, forKey: .emailAutoReplyCooldown)) ?? "period"
            emailAutoReplyScope = (try? c.decodeIfPresent(String.self, forKey: .emailAutoReplyScope)) ?? "all"
            emailAutoReplyAccountId = (try? c.decodeIfPresent(String.self, forKey: .emailAutoReplyAccountId)) ?? ""
            emailAutoReplyExcludeAutomated = (try? c.decodeIfPresent(Bool.self, forKey: .emailAutoReplyExcludeAutomated)) ?? true
            emailAutoReplyPauseNotifications = (try? c.decodeIfPresent(Bool.self, forKey: .emailAutoReplyPauseNotifications)) ?? false
        }

        /// `_isAutoReplyActiveForCurrentAccount`: enabled, scoped to this account, within its dates.
        public func isActive(accountID: String?, today: Date = Date()) -> Bool {
            guard emailAutoReply else { return false }
            if emailAutoReplyScope == "account", !emailAutoReplyAccountId.isEmpty,
               emailAutoReplyAccountId != (accountID ?? "") { return false }
            let day = Self.day(today)
            let start = String(emailAutoReplyStart.prefix(10)), end = String(emailAutoReplyEnd.prefix(10))
            if start.count == 10, day < start { return false }
            if end.count == 10, day > end { return false }
            return true
        }

        static func day(_ date: Date) -> String {
            let f = DateFormatter()
            f.calendar = Calendar(identifier: .gregorian)
            f.locale = Locale(identifier: "en_US_POSIX")
            f.timeZone = TimeZone(identifier: "UTC")
            f.dateFormat = "yyyy-MM-dd"
            return f.string(from: date)
        }
    }

    public struct UnsubscribeMethod: Decodable, Sendable, Hashable {
        public var kind: String?
        public var target: String?
        public var executable: Bool?
        public var label: String {
            switch kind {
            case "mailto": "Request Unsubscribe"
            case "url": "Link Unsubscribe"
            default: target ?? kind ?? "Unsubscribe"
            }
        }
    }

    public struct UnsubscribeCandidate: Decodable, Sendable, Identifiable, Hashable {
        public var uid: String
        public var folder: String?
        public var subject: String?
        public var fromName: String?
        public var fromAddress: String?
        public var listId: String?
        public var score: Int?
        public var reasons: [String]
        public var methods: [UnsubscribeMethod]
        public var canExecute: Bool
        public var recommendedMethod: UnsubscribeMethod?
        /// Filled by `deduped(_:)`: every uid this row stands for.
        public var uids: [String]
        public var id: String { uid }

        enum CodingKeys: String, CodingKey {
            case uid, folder, subject, fromName, fromAddress, listId, score, reasons, methods, canExecute, recommendedMethod
        }
        public init(from decoder: Decoder) throws {
            let c = try decoder.container(keyedBy: CodingKeys.self)
            uid = try c.flexString(.uid) ?? ""
            folder = try c.decodeIfPresent(String.self, forKey: .folder)
            subject = try c.decodeIfPresent(String.self, forKey: .subject)
            fromName = try c.decodeIfPresent(String.self, forKey: .fromName)
            fromAddress = try c.decodeIfPresent(String.self, forKey: .fromAddress)
            listId = try c.decodeIfPresent(String.self, forKey: .listId)
            score = try? c.decodeIfPresent(Int.self, forKey: .score)
            reasons = (try? c.decodeIfPresent([String].self, forKey: .reasons)) ?? []
            methods = (try? c.decodeIfPresent([UnsubscribeMethod].self, forKey: .methods)) ?? []
            canExecute = (try? c.decodeIfPresent(Bool.self, forKey: .canExecute)) ?? false
            recommendedMethod = try? c.decodeIfPresent(UnsubscribeMethod.self, forKey: .recommendedMethod)
            uids = [uid]
        }

        public var urlMethod: UnsubscribeMethod? { methods.first { $0.kind == "url" } }

        /// `_dedupeUnsubscribeCandidatesForDisplay`: one row per list/target/sender.
        public static func deduped(_ candidates: [UnsubscribeCandidate]) -> [UnsubscribeCandidate] {
            var out: [UnsubscribeCandidate] = []
            var index: [String: Int] = [:]
            for c in candidates {
                let key = [c.listId, c.urlMethod?.target, c.recommendedMethod?.target, c.fromAddress, c.uid]
                    .compactMap { $0?.trimmingCharacters(in: .whitespaces) }.first { !$0.isEmpty }?.lowercased() ?? ""
                if !key.isEmpty, let i = index[key] {
                    for uid in c.uids where !out[i].uids.contains(uid) { out[i].uids.append(uid) }
                } else {
                    if !key.isEmpty { index[key] = out.count }
                    out.append(c)
                }
            }
            return out
        }
    }

    public struct UnsubscribeScan: Decodable, Sendable {
        public var success: Bool?
        public var error: String?
        public var candidates: [UnsubscribeCandidate]?
        public var scanned: Int?
    }

    /// Per-message actions (routes/email_routes.py:3732-3916).
    public enum Action: Sendable, Equatable {
        case markRead, markUnread, markAnswered, clearAnswered, flag(Bool), archive, trash, deletePermanently
        case move(String)

        var route: (method: String, path: String, query: [URLQueryItem]) {
            switch self {
            case .markRead: ("POST", "mark-read", [])
            case .markUnread: ("POST", "mark-unread", [])
            case .markAnswered: ("POST", "mark-answered", [])
            case .clearAnswered: ("POST", "clear-answered", [])
            case let .flag(on): ("POST", "flag", [URLQueryItem(name: "on", value: on ? "true" : "false")])
            case .archive: ("POST", "archive", [])
            case .trash: ("DELETE", "delete", [])
            case .deletePermanently: ("DELETE", "delete-permanent", [])
            case let .move(dest): ("POST", "move", [URLQueryItem(name: "dest", value: dest)])
            }
        }
    }

    /// `{success, error}` replies; `success` missing means the route didn't say.
    struct Result: Decodable { var success: Bool?; var error: String? }
}

/// A `{success: false, error}` reply surfaced as an error `AppModel.describe` can read.
private func mailFailure(_ message: String) -> OdysseusError {
    let body = (try? JSONSerialization.data(withJSONObject: ["detail": message])).map { String(decoding: $0, as: UTF8.self) } ?? ""
    return .http(status: 200, body: body)
}

private extension KeyedDecodingContainer {
    /// uids/ids arrive as strings from IMAP but as numbers from some sqlite rows.
    func flexString(_ key: Key) throws -> String? {
        if let s = try? decodeIfPresent(String.self, forKey: key) { return s }
        if let i = try? decodeIfPresent(Int.self, forKey: key) { return String(i) }
        if let d = try? decodeIfPresent(Double.self, forKey: key) { return String(Int(d)) }
        return nil
    }
}

extension OdysseusClient {
    private func mailQuery(_ items: [String: String?]) -> [URLQueryItem] {
        items.compactMap { k, v in v.flatMap { $0.isEmpty ? nil : URLQueryItem(name: k, value: $0) } }
            .sorted { $0.name < $1.name }
    }

    private func checked(_ req: URLRequest) async throws {
        let r: EmailLibrary.Result = try await send(req)
        if r.success == false { throw mailFailure(r.error ?? "Mail operation failed") }
    }

    private func jsonRequest(_ path: String, method: String = "POST", query: [URLQueryItem] = [],
                             body: [String: JSONValue]) throws -> URLRequest {
        var req = request(path, method: method, query: query)
        req.setValue("application/json", forHTTPHeaderField: "Content-Type")
        req.httpBody = try JSONEncoder().encode(body)
        return req
    }

    // MARK: Mailboxes

    public func emailLibAccounts() async throws -> [EmailLibrary.Account] {
        struct Reply: Decodable { var accounts: [EmailLibrary.Account]? }
        let r: Reply = try await getJSON("api/email/accounts")
        return r.accounts ?? []
    }

    public func emailLibSetDefaultAccount(_ id: String) async throws {
        try await call("api/email/accounts/\(id)/set-default", method: "POST")
    }

    public func emailLibFolders(accountID: String?, live: Bool = false) async throws -> [String] {
        struct Reply: Decodable { var folders: [String]? }
        let r: Reply = try await send(request("api/email/folders", query: mailQuery([
            "account_id": accountID, "cached_only": live ? nil : "1",
        ])))
        return r.folders ?? []
    }

    /// `GET /api/email/list`. `force` adds the `_` cache-buster like the Refresh button.
    public func emailLibList(folder: String, filter: String, accountID: String?, hasAttachments: Bool = false,
                             limit: Int = 100, force: Bool = false) async throws -> EmailLibrary.Page {
        try await send(request("api/email/list", query: mailQuery([
            "folder": folder, "filter": filter, "account_id": accountID, "limit": String(limit), "offset": "0",
            "has_attachments": hasAttachments ? "1" : nil,
            "_": force ? String(Int(Date().timeIntervalSince1970 * 1000)) : nil,
        ])))
    }

    /// `GET /api/email/search`; `scope` "all" searches every folder, "folder" just `folder`.
    public func emailLibSearch(_ q: String, folder: String, scope: String, accountID: String?) async throws -> EmailLibrary.Page {
        try await send(request("api/email/search", query: mailQuery([
            "q": q, "folder": folder, "scope": scope, "limit": "100", "account_id": accountID,
        ])))
    }

    public func emailLibUnreadCount(folder: String, accountID: String?) async throws -> Int {
        struct Reply: Decodable { var unreadCount: Int? }
        let r: Reply = try await send(request("api/email/unread-state", query: mailQuery([
            "folder": folder, "account_id": accountID,
        ])))
        return r.unreadCount ?? 0
    }

    public func emailLibContacts() async throws -> [EmailLibrary.Contact] {
        struct Reply: Decodable { var contacts: [EmailLibrary.Contact]? }
        let r: Reply = try await getJSON("api/email/contacts", query: ["limit": "200"])
        return r.contacts ?? []
    }

    // MARK: One message

    public func emailLibRead(uid: String, folder: String, accountID: String?) async throws -> EmailLibrary.Detail {
        try await send(request("api/email/read/\(uid)", query: mailQuery([
            "folder": folder, "account_id": accountID, "mark_seen": "true",
        ])))
    }

    /// An inline MIME image by Content-ID, fetched only after the user asks
    /// (`GET /api/email/inline-image/{uid}`). Returns the bytes and MIME type.
    public func emailLibInlineImage(uid: String, cid: String, folder: String, accountID: String?) async throws -> (Data, String) {
        let req = request("api/email/inline-image/\(uid)", query: mailQuery([
            "cid": cid, "folder": folder, "account_id": accountID,
        ]))
        let (data, response) = try await session.data(for: req)
        let http = response as? HTTPURLResponse
        guard let http, (200..<300).contains(http.statusCode), let mime = http.mimeType, mime.hasPrefix("image/") else {
            throw Self.error(http?.statusCode ?? 0, data)
        }
        return (data, mime)
    }

    /// Extracts a PDF/DOCX/TXT/MD/EML attachment into a document
    /// (`POST /api/email/attachment-as-doc/{uid}/{index}`) and returns its id.
    public func emailLibAttachmentAsDoc(uid: String, index: Int, folder: String, accountID: String?) async throws -> String {
        struct Reply: Decodable { var docId: String?; var error: String? }
        var req = request("api/email/attachment-as-doc/\(uid)/\(index)", method: "POST", query: mailQuery([
            "folder": folder, "account_id": accountID,
        ]))
        req.timeoutInterval = 55
        let r: Reply = try await send(req)
        guard let id = r.docId, !id.isEmpty else { throw mailFailure(r.error ?? "Could not open attachment") }
        return id
    }

    /// The address book (`GET /api/contacts/list`), flattened to one entry per address.
    public func emailLibAddressBook() async throws -> [EmailLibrary.Contact] {
        struct Reply: Decodable { var contacts: [EmailLibrary.AddressBookEntry]? }
        let r: Reply = try await getJSON("api/contacts/list")
        return (r.contacts ?? []).flatMap { c in
            (c.emails ?? []).filter { !$0.isEmpty }.map { EmailLibrary.Contact(name: c.name ?? "", address: $0.lowercased()) }
        }
    }

    public func emailLibAttachments(uid: String, folder: String, accountID: String?) async throws -> [EmailLibrary.Attachment] {
        struct Reply: Decodable { var attachments: [EmailLibrary.Attachment]? }
        let r: Reply = try await send(request("api/email/attachments/\(uid)", query: mailQuery([
            "folder": folder, "account_id": accountID,
        ])))
        return r.attachments ?? []
    }

    public func emailLibAttachmentData(uid: String, index: Int, folder: String, accountID: String?) async throws -> Data {
        try await raw(request("api/email/attachment/\(uid)/\(index)", query: mailQuery([
            "folder": folder, "account_id": accountID,
        ])), check: true).0
    }

    /// Every visible attachment as one zip (`GET /api/email/attachments-download/{uid}`).
    public func emailLibAttachmentsZip(uid: String, folder: String, accountID: String?) async throws -> Data {
        try await raw(request("api/email/attachments-download/\(uid)", query: mailQuery([
            "folder": folder, "account_id": accountID,
        ])), check: true).0
    }

    public func emailLib(_ action: EmailLibrary.Action, uid: String, folder: String, accountID: String?) async throws {
        let route = action.route
        let query = mailQuery(["folder": folder, "account_id": accountID]) + route.query
        try await checked(request("api/email/\(route.path)/\(uid)", method: route.method, query: query))
    }

    // MARK: AI

    public func emailLibSummarize(_ d: EmailLibrary.Detail, folder: String, accountID: String?) async throws -> String {
        struct Reply: Decodable { var success: Bool?; var summary: String?; var error: String? }
        let r: Reply = try await send(jsonRequest("api/email/summarize", body: [
            "body": .string(d.body), "subject": .string(d.subject), "from": .string("\(d.fromName) <\(d.fromAddress)>"),
            "uid": .string(d.uid), "folder": .string(folder), "message_id": .string(d.messageId ?? ""),
            "account_id": .string(accountID ?? ""),
        ]))
        guard r.success == true, let s = r.summary, !s.isEmpty else {
            throw mailFailure(r.error ?? "Summary failed")
        }
        return s
    }

    /// nil when the model reports the email is already in `language`.
    public func emailLibTranslate(body: String, subject: String, from: String, language: String) async throws -> String? {
        struct Reply: Decodable { var success: Bool?; var sameLanguage: Bool?; var translation: String?; var error: String? }
        let r: Reply = try await send(jsonRequest("api/email/translate", body: [
            "body": .string(body), "subject": .string(subject), "from": .string(from),
            "target_language": .string(language), "auto": .bool(false),
        ]))
        guard r.success == true else {
            throw mailFailure(r.error ?? "Failed to translate")
        }
        if r.sameLanguage == true { return nil }
        return (r.translation ?? "")
            .replacingOccurrences(of: #"^\s*<<<TRANSLATION>>>\s*"#, with: "", options: [.regularExpression, .caseInsensitive])
            .replacingOccurrences(of: #"\s*<<<END>>>\s*$"#, with: "", options: [.regularExpression, .caseInsensitive])
            .trimmingCharacters(in: .whitespacesAndNewlines)
    }

    // MARK: Scheduled, reminders, contacts

    public func emailLibScheduled() async throws -> [EmailLibrary.Scheduled] {
        struct Reply: Decodable { var scheduled: [EmailLibrary.Scheduled]? }
        let r: Reply = try await getJSON("api/email/scheduled")
        return r.scheduled ?? []
    }

    public func emailLibCancelScheduled(_ id: String) async throws {
        try await call("api/email/scheduled/\(id)", method: "DELETE")
    }

    /// Permanently deletes Odysseus reminder emails; returns how many went.
    public func emailLibClearReminders(accountID: String?) async throws -> Int {
        struct Reply: Decodable { var success: Bool?; var deleted: Int?; var error: String? }
        let r: Reply = try await send(request("api/email/odysseus/reminders", method: "DELETE",
                                              query: mailQuery(["account_id": accountID, "permanent": "true"])))
        if r.success == false { throw mailFailure(r.error ?? "Failed") }
        return r.deleted ?? 0
    }

    /// `_createEmailReplyReminder`: a todo note (or a plain note when `due` is nil).
    public func emailLibReminder(subject: String, itemText: String, link: String, due: Date?) async throws {
        var body: [String: JSONValue] = [
            "title": .string("Reply: \(subject)"), "note_type": .string("todo"),
            "items": .array([.object(["text": .string(itemText), "checked": .bool(false)])]),
            "content": .string("Open email: \(link)"), "label": .string("email reminder"), "source": .string("email"),
        ]
        if let due {
            let f = DateFormatter()
            f.locale = Locale(identifier: "en_US_POSIX")
            f.dateFormat = "yyyy-MM-dd'T'HH:mm"
            body["due_date"] = .string(f.string(from: due))
        }
        _ = try await raw(jsonRequest("api/notes", body: body), check: true)
    }

    /// Returns true when the contact already existed.
    public func emailLibSaveContact(name: String, email: String) async throws -> Bool {
        struct Reply: Decodable { var success: Bool?; var message: String?; var error: String? }
        let r: Reply = try await send(jsonRequest("api/contacts/add", body: ["name": .string(name), "email": .string(email)]))
        if r.success != true { throw mailFailure(r.error ?? "Failed to save contact") }
        return r.message == "Already exists"
    }

    // MARK: Settings page

    public func emailLibAutoReply(accountID: String?) async throws -> EmailLibrary.AutoReply {
        try await send(request("api/email/config", query: mailQuery(["account_id": accountID])))
    }

    public func emailLibSaveAutoReply(_ cfg: EmailLibrary.AutoReply, accountID: String?) async throws {
        var req = request("api/email/config", method: "PUT", query: mailQuery(["account_id": accountID]))
        req.setValue("application/json", forHTTPHeaderField: "Content-Type")
        let encoder = JSONEncoder()
        encoder.keyEncodingStrategy = .convertToSnakeCase
        req.httpBody = try encoder.encode(cfg)
        try await checked(req)
    }

    public func emailLibStyle(accountID: String?) async throws -> String {
        struct Reply: Decodable { var style: String? }
        let r: Reply = try await send(request("api/email/style", query: mailQuery(["account_id": accountID])))
        return r.style ?? ""
    }

    public func emailLibSaveStyle(_ style: String, accountID: String?) async throws {
        _ = try await raw(jsonRequest("api/email/style", method: "PUT", query: mailQuery(["account_id": accountID]),
                                      body: ["style": .string(style)]), check: true)
    }

    /// Analyses sent mail and saves a writing-style prompt; returns it.
    public func emailLibExtractStyle(accountID: String?) async throws -> String {
        struct Reply: Decodable { var success: Bool?; var style: String?; var error: String? }
        let r: Reply = try await send(jsonRequest("api/email/extract-style", query: mailQuery(["account_id": accountID]),
                                                  body: ["sample_count": .number(15)]))
        guard r.success == true, let style = r.style, !style.isEmpty else {
            throw mailFailure(r.error ?? "Extraction failed")
        }
        return style
    }

    // MARK: Newsletter unsubscribe

    public func emailLibUnsubscribeScan(folder: String, accountID: String?) async throws -> EmailLibrary.UnsubscribeScan {
        try await send(request("api/email/unsubscribe/scan", query: mailQuery([
            "folder": folder, "account_id": accountID, "limit": "30", "max_scan": "180",
        ])))
    }

    public func emailLibUnsubscribe(_ c: EmailLibrary.UnsubscribeCandidate, folder: String, accountID: String?) async throws {
        try await checked(jsonRequest("api/email/unsubscribe/execute", query: mailQuery(["account_id": accountID]), body: [
            "uid": .string(c.uid), "folder": .string(c.folder ?? folder), "account_id": .string(accountID ?? ""),
            "method_index": .number(0), "move_to_spam": .bool(false),
        ]))
    }

    /// Moves reviewed messages to Junk (`junk`) or Trash (`delete`); returns how many moved.
    public func emailLibUnsubscribeCleanup(_ action: String, uids: [String], folder: String, accountID: String?) async throws -> Int {
        struct Reply: Decodable { var success: Bool?; var changed: Int?; var error: String? }
        let r: Reply = try await send(jsonRequest("api/email/unsubscribe/cleanup", query: mailQuery(["account_id": accountID]), body: [
            "action": .string(action), "uids": .array(uids.map { .string($0) }), "folder": .string(folder),
            "account_id": .string(accountID ?? ""),
        ]))
        if r.success != true { throw mailFailure(r.error ?? "Cleanup failed") }
        return r.changed ?? 0
    }
}

// MARK: - Pure helpers the library view uses (ported from emailLibrary.js / emailInbox.js)

extension EmailLibrary {
    /// `sortedFolders` (emailInbox.js:451): well-known roles first, in a fixed order.
    public static func sortedFolders(_ folders: [String]) -> (priority: [String], others: [String]) {
        func role(_ folder: String) -> String? {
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
        var found: [String: String] = [:]
        var others: [String] = []
        for f in folders {
            if let r = role(f), found[r] == nil { found[r] = f } else { others.append(f) }
        }
        let order = ["inbox", "sent", "starred", "archive", "junk", "trash", "drafts"]
        return (order.compactMap { found[$0] }, others)
    }

    /// `folderDisplayName` (emailInbox.js:474).
    public static func folderDisplayName(_ folder: String) -> String {
        if folder == scheduledFolder { return "Scheduled" }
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

    public static func isSent(_ folder: String) -> Bool { folder.lowercased().contains("sent") }

    /// ISO-8601 (with or without fraction/zone) or RFC 2822, as the list returns either.
    public static func parseDate(_ s: String) -> Date? {
        let t = s.trimmingCharacters(in: .whitespaces)
        guard !t.isEmpty else { return nil }
        if let d = try? Date(t, strategy: .iso8601) { return d }
        let iso = ISO8601DateFormatter()
        iso.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        if let d = iso.date(from: t) { return d }
        let f = DateFormatter()
        f.locale = Locale(identifier: "en_US_POSIX")
        for format in ["yyyy-MM-dd'T'HH:mm:ss.SSSSSS", "yyyy-MM-dd'T'HH:mm:ss", "EEE, d MMM yyyy HH:mm:ss Z", "d MMM yyyy HH:mm:ss Z"] {
            f.dateFormat = format
            if let d = f.date(from: t) { return d }
        }
        return nil
    }

    /// `_emailDateBucketLabel`: Today / Yesterday / weekday / month-day / "N days ago" / "N years ago".
    public static func dateBucket(_ date: Date?, now: Date = Date(), calendar: Calendar = .current) -> String {
        guard let date else { return "Older" }
        let diff = calendar.dateComponents([.day], from: calendar.startOfDay(for: date), to: calendar.startOfDay(for: now)).day ?? 0
        if diff == 0 { return "Today" }
        if diff == 1 { return "Yesterday" }
        if diff > 1, diff < 7 { return date.formatted(.dateTime.weekday(.wide)) }
        if diff >= 365 { let y = diff / 365; return "\(y) \(y == 1 ? "year" : "years") ago" }
        if diff >= 180 { return "6 months ago" }
        if diff >= 30 { return "\(diff / 30 * 30) days ago" }
        let sameYear = calendar.component(.year, from: date) == calendar.component(.year, from: now)
        return sameYear ? date.formatted(.dateTime.month(.wide).day()) : date.formatted(.dateTime.month(.wide).day().year())
    }

    /// `_dateGroupEmailsWithPinned`: keep server order, bucket by date, float
    /// favourites (or unread, when `unreadFirst`) to the top of each bucket.
    public static func grouped(_ messages: [Message], unreadFirst: Bool = false, now: Date = Date())
        -> [(label: String, messages: [Message])]
    {
        var out: [(label: String, messages: [Message])] = []
        for m in messages {
            let label = dateBucket(parseDate(m.date), now: now)
            if out.last?.label == label { out[out.count - 1].messages.append(m) } else { out.append((label, [m])) }
        }
        func pinned(_ m: Message) -> Bool { unreadFirst ? !m.isRead : m.isFlagged }
        return out.map { group in
            (group.label, group.messages.filter(pinned) + group.messages.filter { !pinned($0) })
        }
    }

    /// `_deriveSearchScope`: "sent"/"inbox" tokens pin the search to one folder.
    public static func searchScope(_ raw: String, sentFolder: String) -> (q: String, folder: String, scope: String, forced: Bool) {
        var forced: String?
        var kept: [Substring] = []
        for token in raw.split(whereSeparator: \.isWhitespace) {
            var t = token.lowercased()
            while t.hasPrefix("#") { t.removeFirst() }
            if t.hasSuffix(":") { t.removeLast() }
            if ["sent", "sentmail", "sent-mail", "outbox"].contains(t) { forced = "sent"; continue }
            if t == "inbox" { forced = "inbox"; continue }
            kept.append(token)
        }
        switch forced {
        case "sent": return (kept.joined(separator: " "), sentFolder, "folder", true)
        case "inbox": return (kept.joined(separator: " "), "INBOX", "folder", true)
        default: return (raw.trimmingCharacters(in: .whitespaces), "INBOX", "all", false)
        }
    }

    /// `_matchesQuery`: case-insensitive substring over the visible fields.
    public static func matches(_ m: Message, _ query: String) -> Bool {
        let q = query.lowercased()
        guard !q.isEmpty else { return true }
        return [m.subject, m.fromName, m.fromAddress, m.to, m.cc, m.snippet ?? "", m.date]
            .contains { $0.lowercased().contains(q) }
    }

    /// A contact pill matches the sender or any recipient (`_emailMatchesPill`).
    public static func involves(_ m: Message, address: String) -> Bool {
        let a = address.lowercased()
        guard !a.isEmpty else { return false }
        return m.fromAddress.lowercased() == a || m.to.lowercased().contains(a) || m.cc.lowercased().contains(a)
    }

    /// Response tags the web hides once a message is done (`_visibleEmailTagsForRender`).
    public static let doneResponseTags: Set<String> = ["urgent", "reply-soon", "action-needed"]

    public static func visibleTags(_ m: Message) -> [String] {
        let tags = m.tags.map { $0.lowercased().replacingOccurrences(of: "_", with: "-") }
            .filter { !$0.isEmpty && ($0 != "calendar" || !m.calendarEventUids.isEmpty) }
        return m.isAnswered ? tags.filter { !doneResponseTags.contains($0) } : tags
    }

    /// Splits "A <a@x>, \"B, Jr\" <b@x>" into entries, respecting quotes and angle brackets.
    public static func splitRecipients(_ raw: String) -> [String] {
        var out: [String] = [], cur = ""
        var quoted = false, angle = false
        for ch in raw {
            if ch == "\"" { quoted.toggle() }
            if ch == "<" { angle = true }
            if ch == ">" { angle = false }
            if ch == ",", !quoted, !angle {
                let t = cur.trimmingCharacters(in: .whitespaces)
                if !t.isEmpty { out.append(t) }
                cur = ""
            } else { cur.append(ch) }
        }
        let t = cur.trimmingCharacters(in: .whitespaces)
        if !t.isEmpty { out.append(t) }
        return out
    }

    /// Display name of "Name <addr>" (or the address when there is none).
    public static func displayName(_ entry: String) -> String {
        if let lt = entry.firstIndex(of: "<") {
            let name = entry[..<lt].trimmingCharacters(in: .whitespaces).trimmingCharacters(in: CharacterSet(charactersIn: "\"'"))
            if !name.isEmpty { return name }
            return String(entry[entry.index(after: lt)...].prefix { $0 != ">" })
        }
        return entry.trimmingCharacters(in: .whitespaces)
    }

    public static func address(_ entry: String) -> String {
        if let lt = entry.firstIndex(of: "<") { return String(entry[entry.index(after: lt)...].prefix { $0 != ">" }) }
        return entry.trimmingCharacters(in: .whitespaces)
    }

    /// Splits a plain-text body at the first quoted reply ("On … wrote:" or a run of "> " lines)
    /// so the reader can fold it, like the web's quote fold.
    public static func splitQuoted(_ body: String) -> (main: String, quoted: String?) {
        let lines = body.components(separatedBy: "\n")
        for (i, line) in lines.enumerated() where i > 0 {
            let t = line.trimmingCharacters(in: .whitespaces)
            let wrote = t.hasPrefix("On ") && t.hasSuffix("wrote:")
            let original = t.hasPrefix("-----Original Message-----") || t.hasPrefix("---------- Forwarded message")
                || t.hasPrefix("---------- Previous message")
            let quoteRun = t.hasPrefix(">") && lines[i...].prefix(2).allSatisfy { $0.hasPrefix(">") }
            if wrote || original || quoteRun {
                let main = lines[..<i].joined(separator: "\n").trimmingCharacters(in: .whitespacesAndNewlines)
                guard !main.isEmpty else { return (body, nil) }
                return (main, lines[i...].joined(separator: "\n"))
            }
        }
        return (body, nil)
    }
}
