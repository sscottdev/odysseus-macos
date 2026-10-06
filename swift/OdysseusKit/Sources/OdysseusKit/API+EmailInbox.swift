import Foundation

// Email inbox: accounts, folders, the message list, reading, attachments and
// per-message flag actions (routes/email_routes.py; web: static/js/emailInbox.js,
// emailShared.js, the reader in emailLibrary.js). Most mail routes answer 200 with
// `{"error": …}` or `{"success": false}` on IMAP failure, so those are thrown here.

public struct EmailError: LocalizedError, Sendable, Equatable {
    public var message: String
    public var errorDescription: String? { message }
}

public struct EmailAccount: Decodable, Sendable, Identifiable, Hashable {
    public var id: String
    public var name: String?
    public var isDefault: Bool?
    public var fromAddress: String?
    public var imapUser: String?

    /// Chip label (emailLibrary.js `_renderAccountsStrip`).
    public var label: String {
        [name, fromAddress, imapUser].compactMap { $0 }.first { !$0.isEmpty } ?? "account"
    }
}

/// One row of `/api/email/list`.
public struct EmailSummary: Decodable, Sendable, Identifiable, Hashable {
    public var uid: String
    public var subject: String?
    public var fromName: String?
    public var fromAddress: String?
    public var date: String?
    public var dateEpoch: Double?
    public var isRead: Bool
    public var isAnswered: Bool
    public var isFlagged: Bool
    public var hasAttachments: Bool
    public var isSpamVerdict: Bool
    public var tags: [String]

    public var id: String { uid }
    public var sender: String { [fromName, fromAddress].compactMap { $0 }.first { !$0.isEmpty } ?? "" }

    enum CodingKeys: String, CodingKey {
        case uid, subject, fromName, fromAddress, date, dateEpoch, isRead, isAnswered, isFlagged
        case hasAttachments, isSpamVerdict, tags
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        // The IMAP path returns the uid as a string, a few legacy paths as an int.
        if let s = try? c.decode(String.self, forKey: .uid) { uid = s }
        else { uid = String(try c.decode(Int.self, forKey: .uid)) }
        subject = try c.decodeIfPresent(String.self, forKey: .subject)
        fromName = try c.decodeIfPresent(String.self, forKey: .fromName)
        fromAddress = try c.decodeIfPresent(String.self, forKey: .fromAddress)
        date = try c.decodeIfPresent(String.self, forKey: .date)
        dateEpoch = try c.decodeIfPresent(Double.self, forKey: .dateEpoch)
        isRead = try c.decodeIfPresent(Bool.self, forKey: .isRead) ?? false
        isAnswered = try c.decodeIfPresent(Bool.self, forKey: .isAnswered) ?? false
        isFlagged = try c.decodeIfPresent(Bool.self, forKey: .isFlagged) ?? false
        hasAttachments = try c.decodeIfPresent(Bool.self, forKey: .hasAttachments) ?? false
        isSpamVerdict = try c.decodeIfPresent(Bool.self, forKey: .isSpamVerdict) ?? false
        tags = (try? c.decodeIfPresent([String].self, forKey: .tags)) ?? []
    }
}

public struct EmailPage: Decodable, Sendable {
    public var emails: [EmailSummary]
    public var total: Int
}

public struct EmailAttachment: Decodable, Sendable, Identifiable, Hashable {
    public var index: Int
    public var filename: String
    public var contentType: String?
    public var size: Int?
    public var isInline: Bool?
    public var contentId: String?
    public var id: Int { index }
}

/// `/api/email/read/{uid}`.
public struct EmailMessage: Decodable, Sendable {
    public var subject: String?
    public var fromName: String?
    public var fromAddress: String?
    public var to: String?
    public var cc: String?
    public var date: String?
    public var messageId: String?
    public var body: String?
    public var bodyHtml: String?
    public var attachments: [EmailAttachment]?
    public var attachmentsDeferred: Bool?
    /// The provider refused the \Seen store; the message stays unread.
    public var markSeenFailed: Bool?
}

/// `/api/email/unread-state`, the cheap poll behind the sidebar dot.
public struct EmailUnreadState: Decodable, Sendable {
    public var unreadCount: Int
    public var maxUid: Int?
}

/// `/api/email/urgency-state`: the urgent-email scanner's verdicts, keyed `<account>:<uid>`.
public struct EmailUrgencyState: Decodable, Sendable {
    public struct Entry: Decodable, Sendable { public var score: Int?; public var reason: String? }
    public var maxScore: Int?
    public var perUid: [String: Entry]?

    /// emailInbox.js `_createEmailItem`: the list rows don't carry the account id, so match on the uid suffix.
    public func entry(uid: String) -> Entry? {
        perUid?.first { $0.key.hasSuffix(":" + uid) }?.value
    }
}

public enum EmailAction: Sendable, Equatable {
    case markRead, markUnread, star(Bool), markAnswered, clearAnswered, archive, trash, notSpam

    var route: (method: String, path: String) {
        switch self {
        case .markRead: ("POST", "mark-read")
        case .markUnread: ("POST", "mark-unread")
        case .star: ("POST", "flag")
        case .markAnswered: ("POST", "mark-answered")
        case .clearAnswered: ("POST", "clear-answered")
        case .archive: ("POST", "archive")
        case .trash: ("DELETE", "delete")
        case .notSpam: ("POST", "")
        }
    }
}

extension OdysseusClient {
    private struct Failure: Decodable { var error: String?; var success: Bool? }

    /// emailShared.js `emailApiUrl`: `account_id` only when one is chosen.
    private func emailQuery(_ pairs: [(String, String?)]) -> [URLQueryItem] {
        pairs.compactMap { k, v in v.flatMap { $0.isEmpty ? nil : URLQueryItem(name: k, value: $0) } }
    }

    private func emailGet<T: Decodable>(_ path: String, _ query: [(String, String?)]) async throws -> T {
        let data = try await raw(request("api/email/\(path)", query: emailQuery(query)), check: true).0
        if let failure: Failure = try? decode(data), let error = failure.error, !error.isEmpty {
            throw EmailError(message: error)
        }
        return try decode(data)
    }

    public func emailAccounts() async throws -> [EmailAccount] {
        struct Reply: Decodable { var accounts: [EmailAccount] }
        let reply: Reply = try await emailGet("accounts", [])
        return reply.accounts
    }

    public func emailFolders(accountID: String?) async throws -> [String] {
        struct Reply: Decodable { var folders: [String] }
        let reply: Reply = try await emailGet("folders", [("account_id", accountID)])
        return reply.folders
    }

    /// `cachedOnly` reads the server's local index (instant, possibly stale); the web
    /// paints that first, then the live IMAP page.
    public func emailList(folder: String, accountID: String?, offset: Int = 0, limit: Int = 50,
                          from: String? = nil, cachedOnly: Bool = false) async throws -> EmailPage {
        try await emailGet("list", [
            ("folder", folder), ("limit", String(limit)), ("offset", String(offset)),
            ("from", from), ("account_id", accountID), ("cached_only", cachedOnly ? "1" : nil),
        ])
    }

    public func emailRead(uid: String, folder: String, accountID: String?, markSeen: Bool = true) async throws -> EmailMessage {
        try await emailGet("read/\(uid)", [
            ("folder", folder), ("account_id", accountID), ("mark_seen", markSeen ? "true" : "false"),
        ])
    }

    /// Used when `read` reports `attachmentsDeferred`.
    public func emailAttachments(uid: String, folder: String, accountID: String?) async throws -> [EmailAttachment] {
        struct Reply: Decodable { var attachments: [EmailAttachment] }
        let reply: Reply = try await emailGet("attachments/\(uid)", [("folder", folder), ("account_id", accountID)])
        return reply.attachments
    }

    /// The attachment's bytes. The route answers a JSON `{error}` (200) when IMAP fails.
    public func emailAttachmentData(uid: String, index: Int, folder: String, accountID: String?) async throws -> Data {
        let req = request("api/email/attachment/\(uid)/\(index)",
                          query: emailQuery([("folder", folder), ("account_id", accountID)]))
        let (data, response) = try await session.data(for: req)
        let http = response as? HTTPURLResponse
        let status = http?.statusCode ?? 0
        guard (200..<300).contains(status) else { throw Self.error(status, data) }
        if http?.mimeType == "application/json", let failure: Failure = try? decode(data), let error = failure.error {
            throw EmailError(message: error)
        }
        return data
    }

    public func emailUnreadState(folder: String = "INBOX", accountID: String?) async throws -> EmailUnreadState {
        try await emailGet("unread-state", [("folder", folder), ("account_id", accountID)])
    }

    public func emailUrgencyState() async throws -> EmailUrgencyState {
        try await emailGet("urgency-state", [])
    }

    /// Flag/move actions. Throws `EmailError` when the server reports `success: false`.
    public func emailAction(_ action: EmailAction, uid: String, folder: String, accountID: String?) async throws {
        let req: URLRequest
        if action == .notSpam {
            req = request("api/email/\(uid)/unflag-spam", method: "POST")
        } else {
            var query = [("folder", Optional(folder)), ("account_id", accountID)]
            if case let .star(on) = action { query.append(("on", on ? "true" : "false")) }
            req = request("api/email/\(action.route.path)/\(uid)", method: action.route.method, query: emailQuery(query))
        }
        let data = try await raw(req, check: true).0
        if let failure: Failure = try? decode(data), failure.success == false || failure.error != nil {
            throw EmailError(message: failure.error ?? "Mail operation failed")
        }
    }
}
