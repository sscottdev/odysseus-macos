import AppKit
import OdysseusKit
import SwiftUI

// The per-type forms opened from Settings → Integrations (static/js/settings.js:3624-5510).
// Each gets `close` (hide the form) and `changed` (reload the list, notify other panes).

/// Bottom row of every form: status on the left, buttons on the right.
private struct FormFooter<Buttons: View>: View {
    let status: Status
    @ViewBuilder var buttons: Buttons

    var body: some View {
        HStack(alignment: .center, spacing: 6) {
            StatusLine(status).frame(maxWidth: .infinity, alignment: .leading)
            buttons
        }
        .padding(.top, 4)
    }
}

private func describe(_ error: Error) -> String { AppModel.describe(error) }

// MARK: - API integration (settings.js:3624-3825)

struct APIIntegrationForm: View {
    @Environment(ThemeStore.self) private var theme
    let store: SettingsStore
    let editID: String?
    let close: () -> Void
    let changed: () async -> Void

    @State private var savedID: String?
    @State private var presets: [String: IntegrationPreset] = [:]
    @State private var preset = ""
    @State private var name = ""
    @State private var url = ""
    @State private var auth = "bearer"
    @State private var header = ""
    @State private var key = ""
    @State private var status = Status()

    private var isNtfy: Bool { preset == "ntfy" || presets[preset]?.name?.lowercased() == "ntfy" }
    /// Discord webhooks carry the secret in the URL, so no auth fields.
    private var isURLAuth: Bool { preset == "discord_webhook" }

    var body: some View {
        SettingsCard("API Integration") {
            LabeledRow("Preset") {
                OdyMenu(selection: Binding(get: { preset }, set: { applyPreset($0) }), options: presetOptions)
            }
            LabeledRow("Name") { OdyField("My Service", text: $name) }
            LabeledRow("Base URL") {
                OdyField(isNtfy ? "http://127.0.0.1:8091" : isURLAuth ? "https://discord.com/api/webhooks/..."
                         : "http://localhost:8080", text: $url)
            }
            if isNtfy {
                Text("Enter the ntfy server URL Odysseus can reach. Examples: http://127.0.0.1:8091, http://100.x.y.z:8091, or https://ntfy.example.com.")
                    .font(.ody(11)).foregroundStyle(theme.palette.muted).padding(.leading, 120)
            }
            if !isURLAuth {
                LabeledRow("Auth", help: "How this service expects the credential. Bearer sends \"Authorization: Bearer YOUR_KEY\" (most APIs, ntfy). Header sends YOUR_KEY under a header name you choose (Miniflux: X-Auth-Token). Basic = HTTP basic auth (user:pass). None = no auth.") {
                    OdyMenu(selection: $auth, options: [("bearer", "Bearer (most common)"), ("header", "Header"),
                                                        ("basic", "Basic"), ("none", "None")])
                }
                LabeledRow("Header", help: "The HTTP header name the key goes under. Only used when Auth = Header.") {
                    OdyField("X-Auth-Token", text: $header)
                }
                LabeledRow("API Key", help: "The secret token the service issued you. Required for any Auth mode except None.") {
                    OdyField(savedID == nil ? "Token/key" : "Leave blank to keep current", text: $key, secure: true)
                }
            }
            FormFooter(status: status) {
                OdyButton("Test", action: test)
                OdyButton("Save", prominent: true, action: save)
                OdyButton("Cancel", action: close)
            }
        }
        .task { await load() }
    }

    private var presetOptions: [(value: String, label: String)] {
        [("", "Custom (no preset)")] + presets.sorted { ($0.value.name ?? $0.key) < ($1.value.name ?? $1.key) }
            .map { (value: $0.key, label: $0.value.name ?? $0.key) }
    }

    private func load() async {
        savedID = editID
        presets = (try? await store.client.integrationPresets()) ?? [:]
        guard let editID, let item = try? await store.client.integrations().first(where: { $0.id == editID }) else { return }
        name = item.name ?? ""
        url = item.baseUrl ?? ""
        auth = item.authType ?? "none"
        header = item.authHeader ?? ""
        preset = item.preset ?? ""
    }

    /// Picking a preset fills name/auth/header (web `_applyPreset`).
    private func applyPreset(_ key: String) {
        preset = key
        guard let p = presets[key] else { return }
        name = p.name ?? ""
        auth = p.authType ?? "none"
        header = p.authHeader ?? ""
    }

    private func save() {
        let n = name.trimmingCharacters(in: .whitespaces), u = url.trimmingCharacters(in: .whitespaces)
        if n.isEmpty { status = .error("Name required"); return }
        if u.isEmpty { status = .error("Base URL required"); return }
        var body: [String: JSONValue] = ["name": .string(n), "base_url": .string(u),
                                         "auth_type": .string(auth), "auth_header": .string(header)]
        if !preset.isEmpty { body["preset"] = .string(preset) }
        if !key.isEmpty { body["api_key"] = .string(key) }
        Task {
            do {
                let saved = try await store.client.saveIntegration(id: savedID, body)
                if savedID == nil { savedID = saved?.id }
                status = .ok("Saved")
                await changed()
            } catch { status = .error("Failed: \(describe(error))") }
        }
    }

    private func test() {
        guard let savedID else { status = .info("Save first"); return }
        status = .info("Testing…")
        Task {
            do {
                let r = try await store.client.testIntegration(id: savedID)
                status = r.ok ? .ok(r.message) : .error(String(r.message.prefix(360)))
            } catch { status = .error("Error: \(describe(error))") }
        }
    }
}

// MARK: - CalDAV (settings.js:3827-3936)

struct CalDAVForm: View {
    let store: SettingsStore
    let editID: String?
    let close: () -> Void
    let changed: () async -> Void

    @State private var label = ""
    @State private var url = ""
    @State private var user = ""
    @State private var pass = ""
    @State private var status = Status()

    var body: some View {
        SettingsCard(editID == nil ? "Add CalDAV Calendar" : "Edit CalDAV Calendar") {
            LabeledRow("Label") { OdyField("e.g. Work, Personal", text: $label) }
            LabeledRow("Server URL") { OdyField("https://www.google.com/calendar/dav/you@gmail.com/user/", text: $url) }
            LabeledRow("Username") { OdyField("you@example.com", text: $user) }
            LabeledRow("Password") { OdyField(editID == nil ? "" : "Leave blank to keep existing", text: $pass, secure: true) }
            FormFooter(status: status) {
                OdyButton("Test") { Task { await runTest(report: true) } }
                OdyButton("Save", prominent: true) { Task { await save() } }
                OdyButton("Cancel", action: close)
            }
        }
        .task {
            guard let editID, let acc = try? await store.client.caldavAccounts().first(where: { $0.id == editID }) else { return }
            label = acc.label
            url = acc.url
            user = acc.username
        }
    }

    @discardableResult
    private func runTest(report: Bool) async -> Bool {
        status = .info("Testing…")
        var body: [String: JSONValue] = ["url": .string(url.trimmingCharacters(in: .whitespaces)),
                                         "username": .string(user.trimmingCharacters(in: .whitespaces)),
                                         "password": .string(pass)]
        if let editID, pass.isEmpty { body["account_id"] = .string(editID) }
        do {
            let r = try await store.client.testCalDAV(body)
            if report || !r.ok { status = r.ok ? .ok("Connected") : .error(r.error ?? (report ? "Failed" : "Connection failed — not saved")) }
            return r.ok
        } catch {
            status = .error("Network error: \(describe(error))")
            return false
        }
    }

    /// Save tests the connection first and refuses to store a broken account.
    private func save() async {
        guard await runTest(report: false) else { return }
        let body: [String: JSONValue] = ["label": .string(label.trimmingCharacters(in: .whitespaces)),
                                         "url": .string(url.trimmingCharacters(in: .whitespaces)),
                                         "username": .string(user.trimmingCharacters(in: .whitespaces)),
                                         "password": .string(pass)]
        do {
            try await store.client.saveCalDAVAccount(id: editID, body)
            status = .ok("Saved")
            close()
            await changed()
        } catch { status = .error(describe(error)) }
    }
}

// MARK: - CardDAV + contacts manager (settings.js:3938-4223)

struct CardDAVForm: View {
    @Environment(ThemeStore.self) private var theme
    let store: SettingsStore
    let close: () -> Void
    let changed: () async -> Void

    @State private var url = ""
    @State private var user = ""
    @State private var pass = ""
    @State private var hasPassword = false
    @State private var status = Status()

    @State private var contacts: [Contact] = []
    @State private var contactsError = false
    @State private var query = ""
    @State private var adding = false
    @State private var newName = ""
    @State private var newEmail = ""
    @State private var newPhone = ""
    @State private var newAddress = ""
    @State private var editing: String?
    @State private var editName = ""
    @State private var editEmails = ""
    @State private var editPhones = ""
    @State private var editAddress = ""
    @State private var busy = ""
    @State private var managerStatus = Status()

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            SettingsCard("Contacts (CardDAV)") {
                LabeledRow("URL") { OdyField("http://localhost:5232/user/contacts/", text: $url) }
                LabeledRow("Username") { OdyField("", text: $user) }
                LabeledRow("Password") { OdyField(hasPassword ? "(unchanged)" : "", text: $pass, secure: true) }
                FormFooter(status: status) {
                    OdyButton("Save", prominent: true) { Task { await saveConfig() } }
                    OdyButton("Cancel", action: close)
                }
            }
            manager
        }
        .task {
            if let cfg = try? await store.client.contactsConfig() {
                url = cfg.url ?? ""
                user = cfg.username ?? ""
                hasPassword = !(cfg.password ?? "").isEmpty
            }
            await loadContacts()
        }
    }

    private var filtered: [Contact] {
        let q = query.trimmingCharacters(in: .whitespaces).lowercased()
        guard !q.isEmpty else { return contacts }
        return contacts.filter { c in
            [c.name ?? "", (c.emails ?? []).joined(separator: " "), (c.phones ?? []).joined(separator: " "), c.address ?? ""]
                .joined(separator: " ").lowercased().contains(q)
        }
    }

    private var manager: some View {
        let p = theme.palette
        let count = contacts.isEmpty ? "" : "(\(filtered.count)/\(contacts.count))"
        return SettingsCard("Contacts Import") {
            HStack(spacing: 6) {
                Text(count).font(.ody(11)).foregroundStyle(p.muted)
                Spacer()
                OdyButton(busy == "import" ? "Importing…" : "Import", action: importFiles)
                OdyButton(busy == "vcf" ? "Exporting..." : "Export .vcf") { export("vcf") }
                OdyButton(busy == "csv" ? "Exporting..." : "Export .csv") { export("csv") }
                OdyButton("+ Add") { adding.toggle() }
            }
            StatusLine(managerStatus)
            if adding {
                VStack(spacing: 4) {
                    OdyField("Name", text: $newName)
                    OdyField("email@example.com", text: $newEmail)
                    OdyField("Phone (optional)", text: $newPhone)
                    OdyField("Address (optional)", text: $newAddress)
                    HStack { Spacer(); OdyButton("Save", prominent: true) { Task { await addContact() } } }
                }
            }
            OdyField("Search contacts (name, email, phone, address)", text: $query)
            if contactsError {
                Text("Failed to load contacts (check CardDAV config above).").font(.ody(11)).foregroundStyle(p.muted)
            } else if filtered.isEmpty {
                Text(query.isEmpty ? "No contacts yet." : "No matches.").font(.ody(11)).foregroundStyle(p.muted)
            } else {
                VStack(spacing: 4) { ForEach(filtered) { contactRow($0) } }
            }
        }
    }

    @ViewBuilder private func contactRow(_ c: Contact) -> some View {
        let p = theme.palette
        if editing == c.uid {
            VStack(spacing: 4) {
                OdyField("Name", text: $editName)
                OdyField("email1, email2", text: $editEmails)
                OdyField("phone1, phone2", text: $editPhones)
                OdyField("Address", text: $editAddress)
                HStack {
                    OdyButton("Save", prominent: true) { Task { await saveEdit(c.uid) } }
                    OdyButton("Cancel") { editing = nil }
                    Spacer()
                }
            }
            .padding(6)
        } else {
            let sub = [(c.emails ?? []).joined(separator: ", "), (c.phones ?? []).joined(separator: ", "), c.address ?? ""]
                .filter { !$0.isEmpty }.joined(separator: " · ")
            HStack(spacing: 8) {
                VStack(alignment: .leading, spacing: 1) {
                    Text(c.name?.isEmpty == false ? c.name! : "(no name)").font(.ody(12, .semibold))
                    Text(sub).font(.ody(10)).foregroundStyle(p.muted).lineLimit(1)
                }
                Spacer()
                OdyIconButton(symbol: "pencil", label: "Edit \(c.name ?? "contact")") { startEdit(c) }
                OdyIconButton(symbol: "trash", label: "Delete \(c.name ?? "contact")") { delete(c) }
            }
            .padding(.horizontal, 6).padding(.vertical, 3)
        }
    }

    private func loadContacts() async {
        do {
            contacts = try await store.client.contacts().sorted { ($0.name ?? "").localizedCompare($1.name ?? "") == .orderedAscending }
            contactsError = false
        } catch { contactsError = true }
    }

    private func saveConfig() async {
        do {
            try await store.client.setContactsConfig(url: url, username: user, password: pass.isEmpty ? nil : pass)
            status = .ok("Saved")
            await loadContacts()
            await changed()
        } catch { status = .error("Failed") }
    }

    private func addContact() async {
        let n = newName.trimmingCharacters(in: .whitespaces), e = newEmail.trimmingCharacters(in: .whitespaces)
        guard !n.isEmpty || !e.isEmpty else { return }
        try? await store.client.addContact(name: n, email: e, phone: newPhone.trimmingCharacters(in: .whitespaces),
                                           address: newAddress.trimmingCharacters(in: .whitespaces))
        newName = ""; newEmail = ""; newPhone = ""; newAddress = ""
        adding = false
        await loadContacts()
        await changed()
    }

    private func startEdit(_ c: Contact) {
        editName = c.name ?? ""
        editEmails = (c.emails ?? []).joined(separator: ", ")
        editPhones = (c.phones ?? []).joined(separator: ", ")
        editAddress = c.address ?? ""
        editing = c.uid
    }

    private func saveEdit(_ uid: String) async {
        try? await store.client.updateContact(uid: uid, name: editName.trimmingCharacters(in: .whitespaces),
                                              emails: splitList(editEmails), phones: splitList(editPhones),
                                              address: editAddress.trimmingCharacters(in: .whitespaces))
        editing = nil
        await loadContacts()
    }

    private func delete(_ c: Contact) {
        guard confirm("Delete this contact?", button: "Delete", destructive: true) else { return }
        Task {
            try? await store.client.deleteContact(uid: c.uid)
            await loadContacts()
            await changed()
        }
    }

    /// .vcf files go up as vCard text, .csv (or anything without BEGIN:VCARD) as CSV.
    private func importFiles() {
        let urls = pickFiles(types: ["vcf", "csv"], multiple: true)
        guard !urls.isEmpty else { return }
        busy = "import"
        Task {
            defer { busy = "" }
            var vcf: [String] = [], csv: [String] = []
            for url in urls {
                guard let text = try? String(contentsOf: url, encoding: .utf8) else { continue }
                if url.pathExtension.lowercased() == "csv" || !text.uppercased().contains("BEGIN:VCARD") { csv.append(text) }
                else { vcf.append(text) }
            }
            do {
                guard !vcf.isEmpty || !csv.isEmpty else { throw ImportError.empty }
                var imported = 0, total = 0, failed = 0
                func post(vcf v: String? = nil, csv c: String? = nil) async throws {
                    let r = try await store.client.importContacts(vcf: v, csv: c)
                    if let e = r.error { throw ImportError.server(e) }
                    imported += r.imported ?? 0; total += r.total ?? 0; failed += r.failed ?? 0
                }
                if !vcf.isEmpty { try await post(vcf: vcf.joined(separator: "\n")) }
                if !csv.isEmpty { try await post(csv: csv.joined(separator: "\n")) }
                managerStatus = .ok("Imported \(imported)/\(total)" + (failed > 0 ? " (\(failed) failed)" : ""))
            } catch ImportError.server(let msg) {
                managerStatus = .error(msg)
            } catch ImportError.empty {
                managerStatus = .error("No contact data found")
            } catch { managerStatus = .error(describe(error)) }
            await loadContacts()
            await changed()
        }
    }

    private enum ImportError: Error { case empty, server(String) }

    private func export(_ format: String) {
        busy = format
        Task {
            defer { busy = "" }
            do {
                let data = try await store.client.exportContacts(format: format)
                _ = saveFile(data, suggestedName: "odysseus-contacts.\(format)")
            } catch { managerStatus = .error("Export failed") }
        }
    }
}

// MARK: - Email account (settings.js:4225-4736)

private struct EmailProvider {
    let key, label, example, imapHost: String
    let imapPort: Int
    let smtpHost: String
    let smtpPort: Int
    var oauth = false
}

private let emailProviders: [EmailProvider] = [
    .init(key: "gmail", label: "Gmail", example: "you@gmail.com", imapHost: "imap.gmail.com", imapPort: 993,
          smtpHost: "smtp.gmail.com", smtpPort: 465),
    .init(key: "google_workspace", label: "Google Workspace / .edu", example: "you@yourschool.edu",
          imapHost: "imap.gmail.com", imapPort: 993, smtpHost: "smtp.gmail.com", smtpPort: 587, oauth: true),
    .init(key: "migadu", label: "Migadu", example: "you@yourdomain.com", imapHost: "imap.migadu.com", imapPort: 993,
          smtpHost: "smtp.migadu.com", smtpPort: 465),
    .init(key: "icloud", label: "iCloud", example: "you@icloud.com", imapHost: "imap.mail.me.com", imapPort: 993,
          smtpHost: "smtp.mail.me.com", smtpPort: 587),
    .init(key: "outlook", label: "Outlook / Office 365", example: "you@outlook.com", imapHost: "outlook.office365.com",
          imapPort: 993, smtpHost: "smtp.office365.com", smtpPort: 587),
    .init(key: "fastmail", label: "Fastmail", example: "you@fastmail.com", imapHost: "imap.fastmail.com", imapPort: 993,
          smtpHost: "smtp.fastmail.com", smtpPort: 465),
    .init(key: "yahoo", label: "Yahoo", example: "you@yahoo.com", imapHost: "imap.mail.yahoo.com", imapPort: 993,
          smtpHost: "smtp.mail.yahoo.com", smtpPort: 465),
    .init(key: "dovecot", label: "Dovecot IMAP (no SMTP)", example: "you@example.com", imapHost: "", imapPort: 31143,
          smtpHost: "", smtpPort: 465),
]

private struct ProviderNote { let title, body, url: String; var link = "Generate App Password" }

private let providerNotes: [String: ProviderNote] = [
    "gmail": .init(title: "Gmail needs an App Password",
                   body: "Your regular Google password won't work for IMAP. Generate a 16-character App Password (requires 2-Step Verification enabled) and paste it as the Password.",
                   url: "https://myaccount.google.com/apppasswords"),
    "icloud": .init(title: "iCloud needs an App-Specific Password",
                    body: "Sign in to your Apple ID, go to Sign-In and Security → App-Specific Passwords, and generate one (requires 2FA on your Apple ID).",
                    url: "https://account.apple.com/account/manage"),
    "yahoo": .init(title: "Yahoo needs an App Password",
                   body: "Generate an App Password from Yahoo Account Security (requires 2-Step Verification enabled) and paste it as the Password.",
                   url: "https://login.yahoo.com/account/security/app-passwords"),
    "outlook": .init(title: "Outlook / Office 365 needs OAuth",
                     body: "Microsoft disables normal password login for IMAP/SMTP in most Outlook and Microsoft 365 accounts. Odysseus does not support Microsoft OAuth/Graph mail yet, so this preset is only a placeholder for future support.",
                     url: "https://learn.microsoft.com/exchange/clients-and-mobile-in-exchange-online/disable-basic-authentication-in-exchange-online",
                     link: "Read Microsoft note"),
]

struct EmailAccountForm: View {
    @Environment(ThemeStore.self) private var theme
    let store: SettingsStore
    let editID: String?
    let close: () -> Void
    let changed: () async -> Void
    let notice: (String) -> Void

    @State private var existing: EmailAccount?
    @State private var provider = ""
    @State private var name = ""
    @State private var from = ""
    @State private var displayName = ""
    @State private var imapHost = ""
    @State private var imapPort = "993"
    @State private var imapUser = ""
    @State private var imapPass = ""
    @State private var starttls = true
    @State private var smtpHost = ""
    @State private var smtpPort = "465"
    @State private var smtpSecurity = "ssl"
    @State private var same = true
    @State private var smtpUser = ""
    @State private var smtpPass = ""
    @State private var isDefault = false
    @State private var oauthUI = false
    @State private var example = "you@example.com"
    @State private var testOK: Bool?
    @State private var saving = false
    @State private var status = Status()

    private var isEdit: Bool { editID != nil }

    var body: some View {
        SettingsCard("\(isEdit ? "Edit" : "Add") Email Account") {
            LabeledRow("Provider", help: "Pick a known provider to auto-fill the IMAP and SMTP host/port. Choose Custom to type your own.") {
                OdyMenu(selection: Binding(get: { provider }, set: { pickProvider($0) }),
                        options: [("", "Custom…")] + emailProviders.map { (value: $0.key, label: $0.label) })
            }
            if let note = providerNotes[provider] { noteView(note) }
            LabeledRow("Name", help: "Optional label for this account (e.g. “Work” or “Personal”). Leave blank to use the email address.") {
                OdyField("(optional — leave blank to use email)", text: $name)
            }
            LabeledRow("Email", help: "Your email address. Used as the From: header on outgoing mail and as the display label when Name is blank.") {
                OdyField(example, text: $from)
            }
            LabeledRow("Display Name", help: "Your name as it appears in the From: field of emails you send, e.g. Jane Smith. Auto-filled from Google during OAuth.") {
                OdyField("Your Name", text: $displayName)
            }
            if oauthUI { oauthSection }
            imapSection
            smtpSection
            LabeledRow("Default", help: "Use this account whenever no specific account is chosen.") {
                HStack(spacing: 8) {
                    Toggle("Default", isOn: $isDefault).toggleStyle(.ody).labelsHidden().fixedSize()
                    Text("Used when nothing else is selected").font(.ody(10)).foregroundStyle(theme.palette.muted)
                }
            }
            FormFooter(status: status) {
                OdyButton(testOK == true ? "Test ✓" : "Test", prominent: testOK == true, action: test)
                OdyButton(saving ? "Saving…" : (isEdit ? "Save" : "Create"), prominent: true, action: save)
                    .disabled(saving)
                OdyButton("Cancel", action: close)
            }
        }
        .task { await load() }
        .onChange(of: fingerprint) { testOK = nil }
    }

    /// Any field edit invalidates a previous Test result.
    private var fingerprint: [String] {
        [imapHost, imapPort, imapUser, imapPass, smtpHost, smtpPort, smtpSecurity, smtpUser, smtpPass, "\(starttls)", "\(same)"]
    }

    private func noteView(_ note: ProviderNote) -> some View {
        let p = theme.palette
        return VStack(alignment: .leading, spacing: 6) {
            Text(note.title).font(.ody(11, .semibold))
            Text(note.body).font(.ody(11)).foregroundStyle(p.fg.opacity(0.8)).fixedSize(horizontal: false, vertical: true)
            HStack(spacing: 6) {
                OdyButton(note.link, prominent: true) { if let u = URL(string: note.url) { NSWorkspace.shared.open(u) } }
                CopyButton(text: note.url, label: "Copy link")
            }
        }
        .padding(10)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(p.tint(4), in: .rect(cornerRadius: 4))
        .overlay(alignment: .leading) { Rectangle().fill(p.accent).frame(width: 3) }
    }

    private var oauthSection: some View {
        let p = theme.palette
        let connected = existing?.oauthProvider == "google"
        return VStack(alignment: .leading, spacing: 6) {
            Text("Google OAuth2 — required for Workspace / .edu accounts").font(.ody(11, .semibold))
            Text(connected ? "✓ Connected via Google OAuth" : "Not connected — click below to authorize")
                .font(.ody(11)).foregroundStyle(p.muted)
            OdyButton(connected ? "Reconnect with Google" : "Connect with Google", prominent: true, action: connectGoogle)
        }
        .padding(10)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(p.accent.opacity(0.06), in: .rect(cornerRadius: 6))
        .overlay(RoundedRectangle(cornerRadius: 6).stroke(p.border))
    }

    private var imapSection: some View {
        VStack(alignment: .leading, spacing: 8) {
            Label("IMAP (Receiving)", systemImage: "tray").font(.ody(11, .semibold)).opacity(0.6)
            LabeledRow("Host", help: "Your IMAP server, e.g. imap.gmail.com, imap.migadu.com, a LAN host, or a Tailscale IP for Dovecot.") {
                OdyField("imap.example.com", text: $imapHost)
            }
            LabeledRow("Port", help: "993 for IMAPS (most providers), 143 for plain or STARTTLS. Local servers often use a custom port like 31143.") {
                OdyField("993", text: $imapPort).frame(maxWidth: 100)
            }
            LabeledRow("Username", help: "Yes — your full email address goes here too (e.g. you@gmail.com). Same as the Email field above for almost every provider.") {
                OdyField(example, text: $imapUser)
            }
            if !oauthUI {
                LabeledRow("Password", help: "For Gmail, iCloud, and Yahoo: paste your App Password (NOT your normal account password). For Migadu and Fastmail, your mailbox password usually works. Outlook / Office 365 generally requires OAuth.") {
                    OdyField(existing != nil ? "(leave blank to keep current)" : "", text: $imapPass, secure: true)
                }
            }
            LabeledRow("STARTTLS", help: "Turn ON for port 143/587 to upgrade plain to TLS. Turn OFF for port 993 (IMAPS — already encrypted) or a local server with no TLS configured.") {
                Toggle("STARTTLS", isOn: $starttls).toggleStyle(.ody).labelsHidden().fixedSize()
            }
        }
    }

    private var smtpSection: some View {
        VStack(alignment: .leading, spacing: 8) {
            Label("SMTP (Sending) — optional, leave blank for read-only", systemImage: "paperplane")
                .font(.ody(11, .semibold)).opacity(0.6)
            LabeledRow("Host", help: "Your outgoing-mail server, e.g. smtp.gmail.com. Leave blank to make this account read-only.") {
                OdyField("smtp.example.com", text: $smtpHost)
            }
            LabeledRow("Port", help: "465 for SSL/SMTPS, 587 for STARTTLS. 25 is usually blocked by ISPs.") {
                OdyField("465", text: $smtpPort).frame(maxWidth: 100)
            }
            LabeledRow("Security", help: "SSL for port 465, STARTTLS for port 587, or None for local SMTP bridges such as Proton Mail Bridge.") {
                OdyMenu(selection: $smtpSecurity, options: [("ssl", "SSL"), ("starttls", "STARTTLS"), ("none", "None")])
            }
            LabeledRow("Same as IMAP", help: "Use the IMAP username and password for SMTP too (right for almost every provider). Turn off to enter separate SMTP credentials.") {
                Toggle("Same as IMAP", isOn: $same).toggleStyle(.ody).labelsHidden().fixedSize()
            }
            if !same {
                LabeledRow("Username", help: "Usually the same as your IMAP username (your email address).") {
                    OdyField(example, text: $smtpUser)
                }
                LabeledRow("Password", help: "Your SMTP password — often the same as your IMAP password.") {
                    OdyField(existing != nil ? "(leave blank to keep current)" : "", text: $smtpPass, secure: true)
                }
            }
        }
    }

    private func load() async {
        guard let editID, let a = try? await store.client.emailAccounts().first(where: { $0.id == editID }) else { return }
        existing = a
        name = a.name
        from = a.fromAddress
        displayName = a.displayName ?? ""
        imapHost = a.imapHost
        imapPort = String(a.imapPort)
        imapUser = a.imapUser
        starttls = a.imapStarttls
        smtpHost = a.smtpHost
        smtpPort = String(a.smtpPort)
        smtpSecurity = a.smtpSecurity ?? (a.smtpPort == 587 ? "starttls" : "ssl")
        smtpUser = a.smtpUser
        isDefault = a.isDefault
        same = (!a.imapUser.isEmpty && a.imapUser == a.smtpUser) || a.smtpUser.isEmpty
        oauthUI = a.oauthProvider == "google"
    }

    /// Provider preset → host/port/STARTTLS/security + example placeholders.
    private func pickProvider(_ key: String) {
        provider = key
        guard let p = emailProviders.first(where: { $0.key == key }) else { oauthUI = false; return }
        oauthUI = p.oauth
        imapHost = p.imapHost
        imapPort = String(p.imapPort)
        starttls = false
        smtpHost = p.smtpHost
        smtpPort = String(p.smtpPort)
        smtpSecurity = p.smtpPort == 587 ? "starttls" : "ssl"
        example = p.example
    }

    private func body(forTest: Bool = false) -> [String: JSONValue] {
        var b: [String: JSONValue] = [
            "name": .string(name.trimmingCharacters(in: .whitespaces)),
            "from_address": .string(from.trimmingCharacters(in: .whitespaces)),
            "display_name": .string(displayName.trimmingCharacters(in: .whitespaces)),
            "imap_host": .string(imapHost.trimmingCharacters(in: .whitespaces)),
            "imap_port": .number(Double(Int(imapPort) ?? 993)),
            "imap_user": .string(imapUser.trimmingCharacters(in: .whitespaces)),
            "imap_starttls": .bool(starttls),
            "smtp_host": .string(smtpHost.trimmingCharacters(in: .whitespaces)),
            "smtp_port": .number(Double(Int(smtpPort) ?? 465)),
            "smtp_security": .string(smtpSecurity),
            "smtp_user": .string(smtpUser.trimmingCharacters(in: .whitespaces)),
            "is_default": .bool(isDefault),
        ]
        if !imapPass.isEmpty { b["imap_password"] = .string(imapPass) }
        if !smtpPass.isEmpty { b["smtp_password"] = .string(smtpPass) }
        if same {
            b["smtp_user"] = b["imap_user"]
            if !imapPass.isEmpty { b["smtp_password"] = .string(imapPass) }
        }
        if b["name"]?.stringValue?.isEmpty != false, !forTest { b["name"] = b["from_address"] }
        return b
    }

    /// Writes the account; returns its id (nil + status on failure).
    private func persist() async -> String? {
        let b = body()
        guard b["name"]?.stringValue?.isEmpty == false else {
            status = .error("Need at least a Name or Email")
            return nil
        }
        do {
            let r = try await store.client.saveEmailAccount(id: editID, b)
            guard r.ok == true || r.id != nil else { status = .error(r.error ?? "Failed"); return nil }
            return editID ?? r.id
        } catch {
            status = .error("Error: \(describe(error))")
            return nil
        }
    }

    private func save() {
        saving = true
        Task {
            defer { saving = false }
            guard await persist() != nil else { return }
            status = .ok("Saved")
            notice("Email account saved. For more settings, go to Settings > Email.")
            close()
            await changed()
        }
    }

    /// Google OAuth needs a saved account id, so save first, then open the server's authorize URL.
    private func connectGoogle() {
        Task {
            guard let id = await persist() else { return }
            await changed()
            NSWorkspace.shared.open(store.client.emailGoogleOAuthURL(accountID: id))
            status = .info("Finish signing in with Google in your browser, then reopen this account.")
        }
    }

    private func test() {
        var b = body(forTest: true)
        if let editID, imapPass.isEmpty { b["account_id"] = .string(editID) }
        status = .info("Testing…")
        testOK = nil
        Task {
            do {
                let r = try await store.client.testEmailAccount(b)
                if r.ok {
                    testOK = true
                    status = Status()
                } else {
                    testOK = false
                    let imap = r.imap?.ok == true ? "IMAP ok" : "IMAP: \(r.imap?.error ?? "fail")"
                    let smtp = r.smtp.map { $0.ok ? " · SMTP ok" : " · SMTP: \($0.error ?? "fail")" } ?? ""
                    status = .error(imap + smtp)
                }
            } catch {
                testOK = false
                status = .error("Test error: \(describe(error))")
            }
        }
    }
}

// MARK: - MCP (settings.js:4865-5071)

/// Add form: name, transport, stdio command/args/env or a URL; OAuth servers open
/// their authorize page and get polled until connected.
struct MCPAddForm: View {
    @Environment(ThemeStore.self) private var theme
    let store: SettingsStore
    let close: () -> Void
    let changed: () async -> Void

    @State private var name = ""
    @State private var transport = "stdio"
    @State private var command = ""
    @State private var args = ""
    @State private var env = ""
    @State private var url = ""
    @State private var saving = false
    @State private var status = Status()
    @State private var pendingID: String?
    @State private var pasteBack = ""
    @State private var poll: Task<Void, Never>?

    var body: some View {
        SettingsCard("Add MCP Server") {
            LabeledRow("Name") { OdyField("Server name", text: $name) }
            LabeledRow("Transport") {
                OdyMenu(selection: $transport, options: [("stdio", "stdio"), ("sse", "SSE"), ("http", "Streamable HTTP")])
            }
            if transport == "stdio" {
                LabeledRow("Command") { OdyField("npx", text: $command) }
                LabeledRow("Args") { OdyField(#"["-y", "@modelcontextprotocol/server-filesystem"]"#, text: $args) }
                LabeledRow("Env") { OdyField(#"{"KEY": "value"}"#, text: $env) }
            } else {
                LabeledRow("URL") {
                    OdyField(transport == "http" ? "https://mcp.example.com/mcp" : "http://localhost:3001/sse", text: $url)
                }
            }
            if pendingID != nil {
                Text("Authorize in the opened browser tab. If the redirect fails (remote access), paste the resulting URL here:")
                    .font(.ody(11)).foregroundStyle(theme.palette.muted)
                HStack {
                    OdyField("http://localhost:7000/api/mcp/oauth/callback?code=...", text: $pasteBack)
                    OdyButton("Submit", action: submitPasteBack)
                }
            }
            FormFooter(status: status) {
                OdyButton(saving ? "Saving…" : "Save", prominent: true, action: save).disabled(saving)
                OdyButton("Cancel") { poll?.cancel(); close() }.disabled(saving)
            }
        }
        .onDisappear { poll?.cancel() }
    }

    private func save() {
        var argsJSON = "[]", envJSON = "{}"
        if transport == "stdio" {
            let raw = args.trimmingCharacters(in: .whitespaces).isEmpty ? "[]" : args
            // An unparseable args value would spawn the server with an empty argv; refuse it.
            guard (try? JSONSerialization.jsonObject(with: Data(raw.utf8))) is [Any] else {
                status = .error(#"Args must be valid JSON, e.g. ["-y", "pkg"]"#)
                return
            }
            argsJSON = raw
            let rawEnv = env.trimmingCharacters(in: .whitespaces)
            if (try? JSONSerialization.jsonObject(with: Data(rawEnv.utf8))) is [String: Any] { envJSON = rawEnv }
        }
        saving = true
        Task {
            defer { saving = false }
            do {
                let r = try await store.client.addMCPServer(name: name, transport: transport, command: command,
                                                            args: argsJSON, env: envJSON, url: url)
                if r.needsAuth == true {
                    status = .info("Preparing authorization…")
                    startAuth(id: r.id, authURL: r.authUrl)
                } else if r.connected == true || r.status == "connected" {
                    status = .ok("Connected (\(r.toolCount ?? 0) tools)")
                    close()
                    await changed()
                } else {
                    status = .ok("Saved")
                    close()
                    await changed()
                }
            } catch { status = .error("Failed (\(describe(error)))") }
        }
    }

    /// Opens the auth URL once (discovery may deliver it late) and polls status every 2s.
    private func startAuth(id: String, authURL: String?) {
        pendingID = id
        poll?.cancel()
        poll = Task {
            var opened = false
            func open(_ s: String?) {
                guard !opened, let s, let u = URL(string: s) else { return }
                opened = true
                NSWorkspace.shared.open(u)
            }
            open(authURL)
            var fails = 0
            for _ in 0..<90 {
                try? await Task.sleep(for: .seconds(2))
                if Task.isCancelled { return }
                do {
                    let servers = try await store.client.mcpServers()
                    fails = 0
                    guard let s = servers.first(where: { $0.id == id }) else { continue }
                    open(s.authUrl)
                    if s.status == "connected" {
                        status = .ok("Connected (\(s.toolCount ?? 0) tools)")
                        await changed()
                        return
                    }
                    if s.status == "error" { status = .error("Failed: \(s.error ?? "unknown")"); return }
                } catch {
                    fails += 1
                    if fails >= 5 { status = .error("Status check failing (\(describe(error))) — still retrying…") }
                }
            }
            status = .error("Authorization timed out. Reconnect from the server list to retry.")
        }
    }

    private func submitPasteBack() {
        guard let pendingID, !pasteBack.trimmingCharacters(in: .whitespaces).isEmpty else { return }
        Task {
            do { try await store.client.exchangeMCPOAuth(serverID: pendingID, callbackURL: pasteBack.trimmingCharacters(in: .whitespaces)) }
            catch { status = .error(describe(error)) }
        }
    }
}

/// Management view for an existing server: status, Authorize/Reconnect/Enable, tool checklist.
struct MCPServerView: View {
    @Environment(ThemeStore.self) private var theme
    let store: SettingsStore
    let serverID: String
    let close: () -> Void
    let changed: () async -> Void

    @State private var server: MCPServer?
    @State private var missing = false
    @State private var tools: [MCPTool] = []
    @State private var disabled: Set<String> = []
    @State private var status = Status()

    var body: some View {
        if let server { content(server) }
        else {
            OdyPanel {
                Text(missing ? "Server not found" : "Loading...").font(.ody(11)).foregroundStyle(theme.palette.muted)
            }
            .task { await load() }
        }
    }

    private func content(_ s: MCPServer) -> some View {
        let p = theme.palette
        let connected = s.status == "connected"
        let text = s.needsOauth == true ? "Needs authorization"
            : connected ? "Connected (\(s.enabledToolCount ?? 0)/\(s.toolCount ?? 0) tools)"
            : s.status == "error" ? "Error: \(s.error ?? "unknown")" : "Disconnected"
        return SettingsCard(s.name) {
            HStack(spacing: 6) {
                Circle().fill(connected ? p.fg : (s.needsOauth == true || s.status == "error") ? p.accent : p.muted)
                    .frame(width: 8, height: 8)
                Text(text).font(.ody(11)).foregroundStyle(p.fg.opacity(0.7))
            }
            FormFooter(status: status) {
                if s.needsOauth == true {
                    OdyButton("Authorize", prominent: true) {
                        NSWorkspace.shared.open(s.authUrl.flatMap(URL.init(string:)) ?? store.client.url("api/mcp/oauth/authorize/\(s.id)"))
                    }
                }
                OdyButton("Reconnect", action: reconnect)
                OdyButton(s.isEnabled ? "Disable" : "Enable", action: toggle)
                OdyButton("Close", action: close)
            }
            if !tools.isEmpty { toolList }
        }
    }

    private var toolList: some View {
        let p = theme.palette
        return VStack(alignment: .leading, spacing: 4) {
            HStack {
                SectionHeader("Tools")
                Spacer()
                Text("\(tools.count - disabled.count)/\(tools.count) enabled").font(.ody(10)).foregroundStyle(p.muted)
                LinkButton("All") { disabled = []; saveTools() }
                LinkButton("None") { disabled = Set(tools.map(\.name)); saveTools() }
            }
            ForEach(tools) { t in
                Toggle(isOn: Binding(get: { !disabled.contains(t.name) }, set: { on in
                    if on { disabled.remove(t.name) } else { disabled.insert(t.name) }
                    saveTools()
                })) {
                    HStack(spacing: 4) {
                        Text(t.name).font(.ody(11, .semibold))
                        Text("— \(String((t.description ?? "").prefix(80)))").font(.ody(11)).foregroundStyle(p.muted).lineLimit(1)
                    }
                }
                .toggleStyle(.ody)
                .help(t.description ?? "")
            }
        }
    }

    private func load() async {
        guard let s = try? await store.client.mcpServers().first(where: { $0.id == serverID }) else { missing = true; return }
        server = s
        if s.status == "connected", (s.toolCount ?? 0) > 0 {
            do {
                tools = try await store.client.mcpTools(serverID: s.id)
                disabled = Set(tools.filter { $0.isDisabled == true }.map(\.name))
            } catch { status = .error("Failed to load tools") }
        }
    }

    private func saveTools() {
        let list = Array(disabled)
        Task {
            do { try await store.client.setMCPDisabledTools(serverID: serverID, list) }
            catch { status = .error(describe(error)) }
            await changed()
        }
    }

    private func reconnect() {
        status = .info("Reconnecting...")
        Task {
            do {
                let r = try await store.client.reconnectMCPServer(id: serverID)
                status = r.connected == true ? .ok("Connected (\(r.toolCount ?? 0) tools)") : .error("Failed: \(r.error ?? "unknown")")
            } catch { status = .error("Failed") }
            await changed()
            await load()
        }
    }

    private func toggle() {
        guard let server else { return }
        Task {
            do { try await store.client.setMCPServerEnabled(id: server.id, !server.isEnabled) }
            catch { status = .error(describe(error)) }
            await changed()
            await load()
        }
    }
}

// MARK: - Codex / Claude agent tokens (settings.js:3370-3426, 5073-5510)

enum AgentKind: String, Hashable {
    case codex, claude

    struct Config {
        let label, word, namePrefix, defaultName: String
        let setupDescription = "Downloads a plugin bundle and registers it."
        let setup: (String, String) -> String
    }

    var config: Config {
        switch self {
        case .codex:
            Config(label: "Codex Agent", word: "Codex", namePrefix: "codex agent", defaultName: "Codex Agent") { origin, token in
                #"""
                export ODYSSEUS_URL=\#(origin)
                export ODYSSEUS_API_TOKEN='\#(token)'
                mkdir -p ~/plugins
                curl -fsSL -H "Authorization: Bearer $ODYSSEUS_API_TOKEN" "$ODYSSEUS_URL/api/codex/plugin.zip" -o /tmp/odysseus-codex-plugin.zip
                python3 -m zipfile -e /tmp/odysseus-codex-plugin.zip ~/plugins
                python3 - <<'PY'
                import json
                from pathlib import Path

                p = Path.home() / ".agents" / "plugins" / "marketplace.json"
                p.parent.mkdir(parents=True, exist_ok=True)
                if p.exists():
                    data = json.loads(p.read_text())
                else:
                    data = {"name": "personal", "interface": {"displayName": "Personal"}, "plugins": []}

                data.setdefault("name", "personal")
                data.setdefault("interface", {}).setdefault("displayName", "Personal")
                plugins = data.setdefault("plugins", [])
                entry = {
                    "name": "odysseus",
                    "source": {"source": "local", "path": "./plugins/odysseus"},
                    "policy": {"installation": "AVAILABLE", "authentication": "ON_INSTALL"},
                    "category": "Productivity",
                }
                data["plugins"] = [item for item in plugins if item.get("name") != "odysseus"] + [entry]
                p.write_text(json.dumps(data, indent=2) + "\n")
                PY
                codex plugin add odysseus@personal
                python3 ~/plugins/odysseus/scripts/odysseus_api.py capabilities
                """#
            }
        case .claude:
            Config(label: "Claude Agent", word: "Claude", namePrefix: "claude agent", defaultName: "Claude Agent") { origin, token in
                #"""
                export ODYSSEUS_URL=\#(origin)
                export ODYSSEUS_API_TOKEN='\#(token)'
                mkdir -p ~/.claude
                curl -fsSL -H "Authorization: Bearer $ODYSSEUS_API_TOKEN" "$ODYSSEUS_URL/api/claude/plugin.zip" -o /tmp/odysseus-claude-skill.zip
                python3 -m zipfile -e /tmp/odysseus-claude-skill.zip ~/.claude/
                python3 ~/.claude/skills/odysseus/scripts/odysseus_api.py capabilities
                """#
            }
        }
    }

    /// Strict name prefix; legacy un-prefixed scoped tokens count as Codex (settings.js:3514-3527).
    static func forToken(_ t: APIToken) -> AgentKind? {
        let lower = t.name.lowercased()
        if lower.hasPrefix("claude agent") { return .claude }
        if lower.hasPrefix("codex agent") { return .codex }
        if t.scopes.contains(where: { $0.hasPrefix("todos:") || $0.hasPrefix("email:") || $0.hasPrefix("documents:") }) {
            return .codex
        }
        return nil
    }
}

/// The scope catalog shared by agent tokens (settings.js:5081-5095).
let agentToolScopes: [(key: String, label: String, detail: String)] = [
    ("todos:read", "Todos", "Read notes and checklists"),
    ("todos:write", "Todos", "Create, update, delete, and toggle todo items"),
    ("documents:read", "Documents", "Read documents when a document API is enabled"),
    ("documents:write", "Documents", "Create and update draft documents"),
    ("email:read", "Email", "Read email when an email API is enabled"),
    ("email:draft", "Email", "Create email reply drafts without sending"),
    ("email:send", "Email", "Send email directly"),
    ("calendar:read", "Calendar", "Read calendar events when enabled"),
    ("calendar:write", "Calendar", "Create and update calendar events"),
    ("memory:read", "Memory", "Read memory when enabled"),
    ("memory:write", "Memory", "Write memory when enabled"),
    ("cookbook:read", "Cookbook", "List cookbook tasks + tail their tmux output (debug a model serve from outside the UI)"),
    ("cookbook:launch", "Cookbook", "Launch and stop cookbook serve tasks. Powerful: runs SSH commands on your configured servers, bounded by the same allowlist the UI uses (vllm/python3/sglang/llama-server/...)"),
]

private let scopeSymbols = ["todos": "checklist", "documents": "doc.text", "email": "envelope", "calendar": "calendar",
                            "memory": "brain", "cookbook": "book"]

struct AgentTokenForm: View {
    @Environment(ThemeStore.self) private var theme
    let store: SettingsStore
    let kind: AgentKind
    let editID: String?
    let close: () -> Void
    let changed: () async -> Void

    @State private var tokens: [APIToken] = []
    @State private var current: APIToken?
    @State private var renameText = ""
    @State private var currentScopes: Set<String> = []
    @State private var existingStatus = Status()
    @State private var newName = ""
    @State private var creating = false
    @State private var created: CreatedAPIToken?
    @State private var newScopes = Set(agentToolScopes.map(\.key))
    @State private var configOpen = false
    @State private var status = Status()

    private var cfg: AgentKind.Config { kind.config }
    private var origin: String {
        let s = store.client.baseURL.absoluteString
        return s.hasSuffix("/") ? String(s.dropLast()) : s
    }

    var body: some View {
        SettingsCard(cfg.label) {
            if let current { existingEditor(current) }
            else if let created { reveal(created) }
            else if creating {
                HStack(spacing: 8) {
                    ProgressView().controlSize(.small)
                    Text("Creating token…").font(.ody(11)).foregroundStyle(theme.palette.muted)
                }
            } else {
                Text("Name this \(cfg.word) agent so you can tell it apart from other ones (e.g. \"\(cfg.defaultName) — laptop\").")
                    .font(.ody(11)).foregroundStyle(theme.palette.muted)
                OdyField(cfg.defaultName, text: $newName).onSubmit(create)
            }
            FormFooter(status: status) {
                OdyButton("Cancel", action: close)
                if current != nil { OdyButton("Revoke", action: revoke) }
                if current == nil && created == nil && !creating { OdyButton("Create token", prominent: true, action: create) }
                if created != nil { OdyButton("Save", prominent: true, action: saveCreated) }
            }
        }
        .task { await load() }
    }

    private func load() async {
        tokens = ((try? await store.client.apiTokens()) ?? []).filter { $0.name.lowercased().hasPrefix(cfg.namePrefix) }
        if let editID, let t = ((try? await store.client.apiTokens()) ?? []).first(where: { $0.id == editID }) {
            current = t
            renameText = t.name.isEmpty ? cfg.defaultName : t.name
            currentScopes = Set(t.scopes)
        }
    }

    private func existingEditor(_ t: APIToken) -> some View {
        let p = theme.palette
        let used = t.lastUsedAt.map { " · Last used \($0.prefix(10))" } ?? " · Never used"
        return VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 8) {
                OdyField("Token name", text: $renameText).onSubmit { rename(t) }
                Text("\(t.tokenPrefix)...\(used)").font(.ody(10)).foregroundStyle(p.muted)
            }
            Text("Permissions").font(.ody(11, .semibold)).opacity(0.62)
            scopeToggles(Binding(get: { currentScopes }, set: { next in
                let previous = currentScopes
                currentScopes = next
                Task {
                    do {
                        try await store.client.updateAPIToken(id: t.id, scopes: ["chat"] + agentToolScopes.map(\.key).filter(next.contains))
                        existingStatus = .ok("Saved")
                        await changed()
                    } catch {
                        currentScopes = previous
                        existingStatus = .error(describe(error))
                    }
                }
            }))
            StatusLine(existingStatus)
        }
    }

    private func reveal(_ t: CreatedAPIToken) -> some View {
        let p = theme.palette
        let setup = cfg.setup(origin, t.token)
        return VStack(alignment: .leading, spacing: 6) {
            Text("Token").font(.ody(12, .semibold))
            Text("Copy this token, it won't be shown again.").font(.ody(11)).foregroundStyle(p.muted)
            HStack {
                Text(t.token).font(.ody(11)).textSelection(.enabled).frame(maxWidth: .infinity, alignment: .leading)
                CopyButton(text: t.token, label: "Copy token")
            }
            .padding(6).background(p.codeBg, in: .rect(cornerRadius: 4))
            Text("Quickstart — simply paste directly in your terminal.").font(.ody(11, .semibold)).padding(.top, 8)
            Text(cfg.setupDescription).font(.ody(11)).foregroundStyle(p.muted)
            ScrollView([.horizontal, .vertical]) {
                Text(setup).font(.ody(10)).textSelection(.enabled).padding(8).frame(maxWidth: .infinity, alignment: .leading)
            }
            .frame(maxHeight: 220)
            .background(p.codeBg, in: .rect(cornerRadius: 4))
            HStack {
                Text("Configure access").font(.ody(11, .semibold))
                Spacer()
                CopyButton(text: setup, label: "Copy setup")
                OdyButton(configOpen ? "Configure ▴" : "Configure ▾") { configOpen.toggle() }
            }
            .padding(.top, 8)
            if configOpen {
                Text("Toggle which Odysseus tools this agent can use. New agents start with chat only.")
                    .font(.ody(11)).foregroundStyle(p.muted)
                scopeToggles($newScopes)
            }
        }
    }

    /// One row per scope: icon, tool, read/write pill, detail, toggle.
    private func scopeToggles(_ selection: Binding<Set<String>>) -> some View {
        let p = theme.palette
        return VStack(spacing: 2) {
            ForEach(agentToolScopes, id: \.key) { scope in
                let action = String(scope.key.split(separator: ":").last ?? "")
                let tool = String(scope.key.split(separator: ":").first ?? "")
                Toggle(isOn: Binding(get: { selection.wrappedValue.contains(scope.key) }, set: { on in
                    var next = selection.wrappedValue
                    if on { next.insert(scope.key) } else { next.remove(scope.key) }
                    selection.wrappedValue = next
                })) {
                    HStack(spacing: 8) {
                        Image(systemName: scopeSymbols[tool] ?? "circle").font(.system(size: 11)).frame(width: 16).opacity(0.7)
                        Text(scope.label).font(.ody(12)).frame(width: 75, alignment: .leading)
                        Text(action.uppercased()).font(.ody(9, .semibold)).tracking(0.5)
                            .frame(minWidth: 44).padding(.vertical, 1)
                            .foregroundStyle(action == "read" ? p.muted : p.accent)
                            .background(action == "read" ? p.tint(12) : p.accent.opacity(0.18), in: .capsule)
                        Text(scope.detail).font(.ody(11)).foregroundStyle(p.fg.opacity(0.62))
                            .fixedSize(horizontal: false, vertical: true)
                    }
                }
                .toggleStyle(.ody)
            }
        }
    }

    private func rename(_ t: APIToken) {
        let name = renameText.trimmingCharacters(in: .whitespaces)
        guard !name.isEmpty, name != t.name else { return }
        Task {
            do {
                try await store.client.updateAPIToken(id: t.id, name: name)
                current?.name = name
                await changed()
            } catch { renameText = t.name }
        }
    }

    /// Creates the token with chat-only scope; the toggles shown after are a preview until Save.
    private func create() {
        let existing = Set(tokens.map { $0.name.trimmingCharacters(in: .whitespaces) })
        var name = newName.trimmingCharacters(in: .whitespaces)
        if name.isEmpty { name = cfg.defaultName }
        if existing.contains(name) {
            let base = name
            var n = 2
            while existing.contains(name) { name = "\(base) \(n)"; n += 1 }
        }
        creating = true
        status = Status()
        Task {
            defer { creating = false }
            do {
                created = try await store.client.createAPIToken(name: name, scopes: ["chat"])
                status = .ok("Created \"\(name)\".")
                await changed()
            } catch { status = .error(describe(error)) }
        }
    }

    private func saveCreated() {
        guard let created else { close(); return }
        Task {
            do {
                try await store.client.updateAPIToken(id: created.id, scopes: ["chat"] + agentToolScopes.map(\.key).filter(newScopes.contains))
                status = .ok("Saved")
                await changed()
                try? await Task.sleep(for: .milliseconds(350))
                close()
            } catch { status = .error(describe(error)) }
        }
    }

    private func revoke() {
        guard let id = current?.id ?? created?.id,
              confirm("Revoke this \(cfg.word) agent token? Integrations using it will lose access.",
                      button: "Revoke", destructive: true) else { return }
        Task {
            do {
                try await store.client.deleteAPIToken(id: id)
                status = .error("Revoked")
                await changed()
                try? await Task.sleep(for: .milliseconds(350))
                close()
            } catch { status = .error(describe(error)) }
        }
    }
}
