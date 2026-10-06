import Foundation

// User-facing Settings API: the settings store, account security, search test,
// email accounts + writing style, integrations, CalDAV, contacts and reminders.
// Mirrors static/js/settings.js; routes cited per call.

/// GET /api/auth/settings is a flat bag of keys (src/settings.py DEFAULT_SETTINGS).
/// Dictionary keys are not snake-case converted, so they read as the server writes them.
public typealias AppSettings = [String: JSONValue]

public struct TwoFactorSetup: Decodable, Sendable {
    public var secret: String
    public var uri: String?
    /// data:image/png;base64,…
    public var qrCode: String?
}

/// POST /api/search/query reply (routes/search/search_routes.py:87).
public struct SearchTestResult: Decodable, Sendable {
    public struct Hit: Decodable, Sendable { public var title: String?; public var url: String? }
    public var results: [Hit]?
    public var error: String?
}

/// Row of GET /api/email/accounts (routes/email_routes.py:5604).
public struct EmailAccount: Decodable, Sendable, Identifiable {
    public var id: String
    public var name: String
    public var isDefault: Bool
    public var enabled: Bool
    public var imapHost: String
    public var imapPort: Int
    public var imapUser: String
    public var imapStarttls: Bool
    public var smtpHost: String
    public var smtpPort: Int
    public var smtpSecurity: String?
    public var smtpUser: String
    public var fromAddress: String
    public var hasImapPassword: Bool
    public var hasSmtpPassword: Bool
    public var oauthProvider: String?
    public var displayName: String?

    /// The reminders "Send from" picker only lists accounts that can send.
    public var canSend: Bool {
        !smtpHost.isEmpty && !smtpUser.isEmpty && (hasSmtpPassword || oauthProvider == "google")
    }
}

/// Generic `{ok, id, error}` reply of the email/calendar save routes.
public struct SaveReply: Decodable, Sendable {
    public var ok: Bool?
    public var id: String?
    public var error: String?
    public var success: Bool?
}

/// POST /api/email/accounts/test (routes/email_routes.py:5780).
public struct EmailTestResult: Decodable, Sendable {
    public struct Half: Decodable, Sendable { public var ok: Bool; public var error: String? }
    public var ok: Bool
    public var imap: Half?
    public var smtp: Half?
}

/// Row of GET /api/auth/integrations (secrets masked).
public struct Integration: Decodable, Sendable, Identifiable {
    public var id: String
    public var name: String?
    public var baseUrl: String?
    public var authType: String?
    public var authHeader: String?
    public var apiKey: String?
    public var preset: String?
    public var enabled: Bool?
    public var description: String?
}

public struct IntegrationPreset: Decodable, Sendable {
    public var name: String?
    public var authType: String?
    public var authHeader: String?
    public var description: String?
}

/// GET /api/calendar/config/accounts row (routes/calendar_routes.py:889).
public struct CalDAVAccount: Decodable, Sendable, Identifiable {
    public var id: String
    public var label: String
    public var url: String
    public var username: String
    public var hasPassword: Bool?
}

public struct Contact: Decodable, Sendable, Identifiable {
    public var uid: String
    public var name: String?
    public var emails: [String]?
    public var phones: [String]?
    public var address: String?
    public var id: String { uid }
}

/// GET /api/contacts/config; `password` is "***" when one is stored.
public struct ContactsConfig: Decodable, Sendable {
    public var url: String?
    public var username: String?
    public var password: String?
}

public struct ContactsImportResult: Decodable, Sendable {
    public var imported: Int?
    public var total: Int?
    public var failed: Int?
    public var error: String?
}

extension OdysseusClient {
    // MARK: Settings store (routes/auth_routes.py:715-760)

    public func appSettings() async throws -> AppSettings { try await getJSON("api/auth/settings") }

    /// Admin-only on the server; returns the merged settings.
    @discardableResult
    public func updateSettings(_ patch: AppSettings) async throws -> AppSettings {
        try await sendJSON("api/auth/settings", body: patch)
    }

    // MARK: Account (routes/auth_routes.py:197-300)

    public func logout() async throws {
        try await call("api/auth/logout", method: "POST")
        for cookie in session.configuration.httpCookieStorage?.cookies(for: baseURL) ?? [] {
            session.configuration.httpCookieStorage?.deleteCookie(cookie)
        }
    }

    public func changePassword(current: String, new: String) async throws {
        let _: Ignored = try await sendJSON("api/auth/change-password",
                                            body: ["current_password": current, "new_password": new])
    }

    public func twoFactorEnabled() async throws -> Bool {
        struct Reply: Decodable { var enabled: Bool }
        let reply: Reply = try await getJSON("api/auth/2fa/status")
        return reply.enabled
    }

    public func twoFactorSetup() async throws -> TwoFactorSetup { try await sendForm("api/auth/2fa/setup", fields: []) }

    /// Returns the one-time backup codes.
    public func twoFactorConfirm(code: String) async throws -> [String] {
        struct Reply: Decodable { var backupCodes: [String]? }
        let reply: Reply = try await sendJSON("api/auth/2fa/confirm", body: ["code": code])
        return reply.backupCodes ?? []
    }

    public func twoFactorDisable(password: String) async throws {
        let _: Ignored = try await sendJSON("api/auth/2fa/disable", body: ["password": password])
    }

    // MARK: Search

    public func testSearch(provider: String, query: String = "hello world", count: Int = 3) async throws -> SearchTestResult {
        try await sendForm("api/search/query", fields: [("query", query), ("provider", provider), ("count", String(count))])
    }

    // MARK: Email accounts (routes/email_routes.py:5604-6000)

    public func emailAccounts() async throws -> [EmailAccount] {
        struct Reply: Decodable { var accounts: [EmailAccount] }
        let reply: Reply = try await getJSON("api/email/accounts")
        return reply.accounts
    }

    /// Create (id nil) or update. `body` carries the form's snake_case keys.
    public func saveEmailAccount(id: String?, _ body: [String: JSONValue]) async throws -> SaveReply {
        try await sendJSON(id.map { "api/email/accounts/\($0)" } ?? "api/email/accounts",
                           method: id == nil ? "POST" : "PUT", body: body)
    }

    public func deleteEmailAccount(id: String) async throws { try await call("api/email/accounts/\(id)", method: "DELETE") }

    public func setDefaultEmailAccount(id: String) async throws {
        try await call("api/email/accounts/\(id)/set-default", method: "POST")
    }

    public func testEmailAccount(_ body: [String: JSONValue]) async throws -> EmailTestResult {
        try await sendJSON("api/email/accounts/test", body: body)
    }

    /// Server URL that starts Google OAuth for an email account.
    public func emailGoogleOAuthURL(accountID: String) -> URL {
        var url = baseURL.appending(path: "api/email/oauth/google/authorize")
        url.append(queryItems: [URLQueryItem(name: "account_id", value: accountID)])
        return url
    }

    public func emailWritingStyle(accountID: String? = nil) async throws -> String {
        struct Reply: Decodable { var style: String? }
        let reply: Reply = try await getJSON("api/email/style", query: accountID.map { ["account_id": $0] } ?? [:])
        return reply.style ?? ""
    }

    public func setEmailWritingStyle(_ style: String, accountID: String? = nil) async throws {
        struct Reply: Decodable { var success: Bool? }
        var req = request("api/email/style", method: "PUT",
                          query: accountID.map { [URLQueryItem(name: "account_id", value: $0)] } ?? [])
        req.setValue("application/json", forHTTPHeaderField: "Content-Type")
        req.httpBody = try JSONEncoder().encode(["style": style])
        let reply: Reply = try await send(req)
        if reply.success != true { throw OdysseusError.http(status: 200, body: #"{"detail":"Failed to save"}"#) }
    }

    /// Summarises the last 15 sent emails into a style prompt (LLM call; slow).
    public func extractEmailWritingStyle(accountID: String? = nil) async throws -> String {
        struct Reply: Decodable { var success: Bool?; var style: String?; var error: String? }
        var req = request("api/email/extract-style", method: "POST",
                          query: accountID.map { [URLQueryItem(name: "account_id", value: $0)] } ?? [])
        req.setValue("application/json", forHTTPHeaderField: "Content-Type")
        req.httpBody = Data(#"{"sample_count":15}"#.utf8)
        let reply: Reply = try await send(req)
        guard reply.success == true, let style = reply.style else {
            throw OdysseusError.http(status: 200, body: String(decoding: try JSONEncoder().encode(["detail": reply.error ?? "Failed"]), as: UTF8.self))
        }
        return style
    }

    // MARK: API integrations (routes/auth_routes.py:762-900)

    public func integrations() async throws -> [Integration] {
        struct Reply: Decodable { var integrations: [Integration] }
        let reply: Reply = try await getJSON("api/auth/integrations")
        return reply.integrations
    }

    public func integrationPresets() async throws -> [String: IntegrationPreset] {
        struct Reply: Decodable { var presets: [String: IntegrationPreset] }
        let reply: Reply = try await getJSON("api/auth/integrations/presets")
        return reply.presets
    }

    /// Returns the saved row (create replies `{ok, integration}`).
    @discardableResult
    public func saveIntegration(id: String?, _ body: [String: JSONValue]) async throws -> Integration? {
        struct Reply: Decodable { var integration: Integration? }
        let reply: Reply = try await sendJSON(id.map { "api/auth/integrations/\($0)" } ?? "api/auth/integrations",
                                              method: id == nil ? "POST" : "PUT", body: body)
        return reply.integration
    }

    public func deleteIntegration(id: String) async throws { try await call("api/auth/integrations/\(id)", method: "DELETE") }

    public func testIntegration(id: String) async throws -> (ok: Bool, message: String) {
        struct Reply: Decodable { var ok: Bool?; var message: String?; var error: String?; var detail: String? }
        let reply: Reply = try await sendForm("api/auth/integrations/\(id)/test", fields: [])
        let ok = reply.ok ?? false
        return (ok, reply.message ?? reply.error ?? reply.detail ?? (ok ? "Connected" : "Failed"))
    }

    // MARK: CalDAV (routes/calendar_routes.py:889-1000)

    public func caldavAccounts() async throws -> [CalDAVAccount] {
        struct Reply: Decodable { var accounts: [CalDAVAccount] }
        let reply: Reply = try await getJSON("api/calendar/config/accounts")
        return reply.accounts
    }

    /// Tests inline credentials, or a saved account's stored password via `account_id`.
    public func testCalDAV(_ body: [String: JSONValue]) async throws -> (ok: Bool, error: String?) {
        struct Reply: Decodable { var ok: Bool?; var error: String? }
        let reply: Reply = try await sendJSON("api/calendar/test", body: body)
        return (reply.ok ?? false, reply.error)
    }

    public func saveCalDAVAccount(id: String?, _ body: [String: JSONValue]) async throws {
        let _: Ignored = try await sendJSON(id.map { "api/calendar/config/accounts/\($0)" } ?? "api/calendar/config/accounts",
                                            method: id == nil ? "POST" : "PUT", body: body)
    }

    public func deleteCalDAVAccount(id: String) async throws {
        try await call("api/calendar/config/accounts/\(id)", method: "DELETE")
    }

    // MARK: Contacts (routes/contacts/contacts_routes.py:741-920)

    public func contactsConfig() async throws -> ContactsConfig { try await getJSON("api/contacts/config") }

    public func setContactsConfig(url: String, username: String, password: String?) async throws {
        var body = ["carddav_url": url, "carddav_username": username]
        if let password { body["carddav_password"] = password }
        let _: Ignored = try await sendJSON("api/contacts/config", method: "PUT", body: body)
    }

    public func contacts() async throws -> [Contact] {
        struct Reply: Decodable { var contacts: [Contact] }
        let reply: Reply = try await getJSON("api/contacts/list")
        return reply.contacts
    }

    public func addContact(name: String, email: String, phone: String, address: String) async throws {
        let _: Ignored = try await sendJSON("api/contacts/add",
                                            body: ["name": name, "email": email, "phone": phone, "address": address])
    }

    public func updateContact(uid: String, name: String, emails: [String], phones: [String], address: String) async throws {
        let body: [String: JSONValue] = ["name": .string(name), "emails": .array(emails.map(JSONValue.string)),
                                         "phones": .array(phones.map(JSONValue.string)), "address": .string(address)]
        let _: Ignored = try await sendJSON("api/contacts/\(uid)", method: "PUT", body: body)
    }

    public func deleteContact(uid: String) async throws { try await call("api/contacts/\(uid)", method: "DELETE") }

    public func clearContacts() async throws { try await call("api/contacts/clear", method: "DELETE") }

    public func importContacts(vcf: String? = nil, csv: String? = nil) async throws -> ContactsImportResult {
        var body: [String: String] = [:]
        if let vcf { body["vcf"] = vcf }
        if let csv { body["csv"] = csv }
        return try await sendJSON("api/contacts/import", body: body)
    }

    public func exportContacts(format: String) async throws -> Data {
        try await data("api/contacts/export", query: ["format": format])
    }

    // MARK: Reminders (routes/note/note_routes.py:843)

    /// Fires a test reminder with the on-screen channel settings.
    public func fireTestReminder(_ body: [String: JSONValue]) async throws -> JSONValue {
        try await sendJSON("api/notes/fire-reminder", body: body)
    }
}
