import OdysseusKit
import SwiftUI

/// Reminders tab (static/index.html REMINDERS TAB, static/js/settings.js 2205-2662):
/// delivery channel + test, AI synthesis persona, and the public app URL.
struct RemindersPane: View {
    let store: SettingsStore

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            ReminderChannelCard(store: store)
            SynthesisCard(store: store)
            PublicURLCard(store: store)
        }
    }
}

private let channelHints = [
    "browser": "Reminders appear as browser notifications inside Odysseus.",
    "email": "Reminders are emailed and shown as a browser notification.",
    "ntfy": "Reminders are pushed via ntfy AND shown as a browser notification.",
    "webhook": "Reminders are POSTed to the selected integration AND shown as a browser notification. Use {{title}} and {{message}} in the payload template.",
]

/// Default payloads for presets the user picks as a webhook target.
private let webhookPresetTemplates = [
    "discord_webhook": #"{"embeds": [{"title": "{{title}}", "description": "{{message}}", "color": 5793266}]}"#,
]

/// PROMPT_TEMPLATES characters (static/js/presets.js, isCharacter).
private let personas: [(value: String, label: String)] = [
    ("", "Default (warm, neutral)"), ("socrates", "Socrates"), ("razor", "Razor"),
    ("nietzsche", "Nietzsche"), ("spark", "Spark"), ("odysseus", "Odysseus"),
]

private struct ReminderChannelCard: View {
    @Environment(ThemeStore.self) private var theme
    let store: SettingsStore
    @State private var channel = "browser"
    @State private var accounts: [EmailAccount] = []   // only ones that can send
    @State private var targets: [Integration] = []     // enabled integrations with a base URL
    @State private var ntfyReady = false
    @State private var accountID = ""
    @State private var emailTo = ""
    @State private var ntfyTopic = "Reminders"
    @State private var webhookID = ""
    @State private var template = ""
    @State private var loaded = false
    @State private var testing = false
    @State private var testStatus = Status()

    var body: some View {
        SettingsCard("How you're reminded", subtitle: "Controls how fired note reminders are delivered.", trailing: {
            if testing { ProgressView().controlSize(.small) }
            StatusLine(testStatus).lineLimit(2)
            OdyButton("Test", action: test).disabled(testing)
        }) {
            LabeledRow("Channel") {
                OdyMenu(selection: Binding(get: { channel }, set: { setChannel($0) }), options: [
                    ("browser", "Browser notification (default)"),
                    ("email", accounts.isEmpty ? "Email (add an account in Integrations)" : "Email"),
                    ("ntfy", ntfyReady ? "ntfy" : "ntfy (add in Integrations first)"),
                    ("webhook", targets.isEmpty ? "Webhook (add an Integration first)" : "Webhook"),
                ], disabled: unavailable)
            }
            if channel == "email" {
                if accounts.count > 1 {
                    LabeledRow("Send from") {
                        OdyMenu(selection: Binding(get: { accountID }, set: { accountID = $0; save(["reminder_email_account_id": .string($0)]) }),
                                options: accounts.map { ($0.id, ($0.name.isEmpty ? $0.fromAddress : $0.name) + ($0.isDefault ? " (default)" : "")) })
                    }
                }
                LabeledRow("Send to") { OdyField("you@example.com", text: $emailTo) }
            }
            if channel == "ntfy" {
                LabeledRow("ntfy topic") { OdyField("reminders", text: $ntfyTopic) }
            }
            if channel == "webhook" {
                LabeledRow("Integration") {
                    OdyMenu(selection: Binding(get: { webhookID }, set: { pickWebhook($0) }),
                            options: targets.isEmpty ? [("", "No integrations configured")] : targets.map { ($0.id, $0.name ?? $0.id) })
                }
                LabeledRow("Payload") { OdyTextArea(#"{"content": "{{title}}: {{message}}"}"#, text: $template, minHeight: 60) }
            }
            Text(channelHints[channel] ?? "").font(.ody(11)).foregroundStyle(theme.palette.muted)
            HStack(spacing: 4) {
                Text("Configure email account, ntfy server, etc. in").font(.ody(11)).foregroundStyle(theme.palette.muted)
                LinkButton("Integrations") { store.tab = .integrations }
            }
        }
        .task(id: store.integrationsVersion) { await load() }
        // Text fields save 600ms after the last keystroke (web `input` debounce).
        .task(id: "\(emailTo)|\(ntfyTopic)|\(template)") {
            guard loaded else { return }
            var patch: AppSettings = [:]
            let to = emailTo.trimmingCharacters(in: .whitespaces)
            if to != store.string("reminder_email_to") { patch["reminder_email_to"] = .string(to) }
            let topic = ntfyTopic.trimmingCharacters(in: .whitespaces)
            if topic != (store.string("reminder_ntfy_topic").isEmpty ? "Reminders" : store.string("reminder_ntfy_topic")) {
                patch["reminder_ntfy_topic"] = .string(topic.isEmpty ? "reminders" : topic)
            }
            let tpl = template.trimmingCharacters(in: .whitespacesAndNewlines)
            if tpl != store.string("reminder_webhook_payload_template") { patch["reminder_webhook_payload_template"] = .string(tpl) }
            guard !patch.isEmpty else { return }
            try? await Task.sleep(for: .milliseconds(600))
            if !Task.isCancelled { save(patch) }
        }
    }

    private var unavailable: Set<String> {
        var s = Set<String>()
        if accounts.isEmpty { s.insert("email") }
        if !ntfyReady { s.insert("ntfy") }
        if targets.isEmpty { s.insert("webhook") }
        return s
    }

    /// web initReminderSettings + refreshReminderChannelAvailability.
    private func load() async {
        loaded = false
        accounts = ((try? await store.client.emailAccounts()) ?? []).filter(\.canSend)
        let all = (try? await store.client.integrations()) ?? []   // admin-only: 403 → none
        let live = all.filter { $0.enabled != false && !($0.baseUrl ?? "").isEmpty }
        targets = live
        let saved = store.string("reminder_channel")
        ntfyReady = live.contains { $0.preset == "ntfy" || ($0.name ?? "").lowercased() == "ntfy" } || saved == "ntfy"

        channel = saved.isEmpty || unavailable.contains(saved) ? "browser" : saved
        emailTo = store.string("reminder_email_to")
        ntfyTopic = store.string("reminder_ntfy_topic").isEmpty ? "Reminders" : store.string("reminder_ntfy_topic")
        let savedHook = store.string("reminder_webhook_integration_id")
        webhookID = targets.contains { $0.id == savedHook } ? savedHook : (targets.first?.id ?? "")
        template = store.string("reminder_webhook_payload_template")
        if template.isEmpty, let preset = targets.first(where: { $0.id == webhookID })?.preset,
           let tpl = webhookPresetTemplates[preset], !webhookID.isEmpty {
            template = tpl
            save(["reminder_webhook_payload_template": .string(tpl)])
        }
        // Restore the picked account, else the default, else the first; persist the fallback.
        let savedAcct = store.string("reminder_email_account_id")
        accountID = accounts.contains { $0.id == savedAcct } ? savedAcct
            : (accounts.first(where: \.isDefault) ?? accounts.first)?.id ?? ""
        if !accountID.isEmpty, accountID != savedAcct { save(["reminder_email_account_id": .string(accountID)]) }
        loaded = true
    }

    private func setChannel(_ value: String) {
        channel = value
        save(["reminder_channel": .string(value)])
    }

    private func pickWebhook(_ id: String) {
        webhookID = id
        save(["reminder_webhook_integration_id": .string(id)])
        if template.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
           let preset = targets.first(where: { $0.id == id })?.preset, let tpl = webhookPresetTemplates[preset] {
            template = tpl
        }
    }

    private func save(_ patch: AppSettings) {
        Task {
            if let err = await store.save(patch) { testStatus = .error(err) }
        }
    }

    /// POST /api/notes/fire-reminder with the on-screen values (never races a pending save).
    private func test() {
        testing = true
        testStatus = .info("Sending")
        var body: [String: JSONValue] = [
            "note_id": .string("test-\(Int(Date().timeIntervalSince1970 * 1000))"),
            "title": .string("Test Reminder"),
            "body": .string("This is a test reminder to verify your settings are working."),
            "channel": .string(channel),
            "llm_synthesis": .bool(store.bool("reminder_llm_synthesis") == true),
            "llm_persona": .string(store.string("reminder_llm_persona")),
        ]
        if channel == "webhook" {
            body["webhook_integration_id"] = .string(webhookID)
            body["webhook_payload_template"] = .string(template.trimmingCharacters(in: .whitespacesAndNewlines))
        }
        Task {
            defer { testing = false }
            do {
                let d = try await store.client.fireTestReminder(body)
                func sent(_ k: String) -> Bool { d[k]?.boolValue == true }
                func err(_ k: String, _ fallback: String) -> String { d[k]?.stringValue ?? fallback }
                if channel == "email", !sent("email_sent") { throw ReminderError(err("email_error", "Email reminder was not sent")) }
                if channel == "ntfy", !sent("ntfy_sent") { throw ReminderError(err("ntfy_error", "ntfy reminder was not sent")) }
                if channel == "webhook", !sent("webhook_sent") {
                    let used = d["channel"]?.stringValue.map { " (server used channel: \"\($0)\")" } ?? ""
                    throw ReminderError(err("webhook_error", "Webhook reminder was not sent") + used)
                }
                var status = "Delivered via \(channel)"
                if let s = d["synthesis"]?.stringValue, !s.isEmpty { status += " (AI: \"\(s.prefix(60))...\")" }
                if sent("email_sent") { status += " — email sent" }
                if sent("ntfy_sent") { status += " — ntfy sent" }
                if sent("webhook_sent") { status += " — webhook sent" }
                testStatus = .ok(status)
            } catch let e as ReminderError {
                testStatus = .error("Failed: \(e.message)")
            } catch {
                testStatus = .error("Failed: \(AppModel.describe(error))")
            }
        }
    }
}

private struct ReminderError: Error { let message: String; init(_ m: String) { message = m } }

private struct SynthesisCard: View {
    let store: SettingsStore
    @State private var status = Status()

    var body: some View {
        let on = store.bool("reminder_llm_synthesis") == true
        SettingsCard("AI Synthesis",
                     subtitle: "When on, the utility model writes a short, warm one-line reminder for browser, email, ntfy, and webhook reminders instead of just the raw note content.",
                     dimmed: !on, trailing: {
            CardToggle(label: "Use the utility model to write reminder messages",
                       isOn: Binding(get: { on }, set: { v in save(["reminder_llm_synthesis": .bool(v)]) }))
        }) {
            LabeledRow("Persona", help: "Optional — write the reminder in the voice of a saved character") {
                OdyMenu(selection: Binding(get: { store.string("reminder_llm_persona") },
                                           set: { save(["reminder_llm_persona": .string($0)]) }),
                        options: personas)
            }
            StatusLine(status)
        }
    }

    private func save(_ patch: AppSettings) {
        Task { await reportSave(await store.save(patch), into: $status) }
    }
}

private struct PublicURLCard: View {
    let store: SettingsStore
    @State private var url = ""
    @State private var loaded = false
    @State private var status = Status()

    var body: some View {
        SettingsCard("Public App URL",
                     subtitle: "Used to build clickable links back to Odysseus inside outgoing reminder / urgent-email emails (e.g. https://chat.yourdomain.com). Leave blank to omit links.") {
            LabeledRow("URL") { OdyField("https://chat.example.com", text: $url) }
            StatusLine(status)
        }
        .onAppear { url = store.string("app_public_url"); loaded = true }
        .task(id: url) {
            let value = trimmed
            guard loaded, value != store.string("app_public_url") else { return }
            try? await Task.sleep(for: .milliseconds(600))
            guard !Task.isCancelled else { return }
            let err = await store.save(["app_public_url": .string(value)])
            await reportSave(err, into: $status, ok: value.isEmpty ? "Cleared (deep-links disabled)" : "Saved")
        }
    }

    private var trimmed: String {
        var v = url.trimmingCharacters(in: .whitespaces)
        while v.hasSuffix("/") { v.removeLast() }
        return v
    }
}
