import AppKit
import OdysseusKit
import SwiftUI
import UniformTypeIdentifiers

/// Calendar accounts and calendars: CalDAV accounts (add, edit, test, remove — web
/// static/js/settings.js `showCalDavForm`), the calendar list (show/hide, rename,
/// recolour, add, delete), sync, and .ics import/export (static/js/calendar.js
/// `_showCalSettings`).
struct CalendarAccountsView: View {
    let model: AppModel

    /// Calendars switched off with the eye toggle, comma-separated hrefs. The grid
    /// (CalendarView) reads the same key to filter events (web: `_hiddenCals`).
    static let hiddenKey = "calendar.hiddenCalendars"

    @Environment(ThemeStore.self) private var theme
    @AppStorage(Self.hiddenKey) private var hiddenRaw = ""
    @State private var state: LoadState<Snapshot> = .loading
    @State private var editing: AccountDraft?
    @State private var status: String?
    @State private var busy = false
    @State private var confirmRemove: ConfirmTarget?

    struct Snapshot {
        var accounts: [CalDAVAccount]
        var calendars: [CalendarCollection]
    }

    enum ConfirmTarget: Identifiable {
        case account(CalDAVAccount), calendar(CalendarCollection)
        var id: String {
            switch self { case .account(let a): "a" + a.id; case .calendar(let c): "c" + c.href }
        }
    }

    /// Web: the default palette for new calendars in `_showCalSettings` (stored data).
    private static let newCalendarColors = ["#5b8abf", "#4caf50", "#ff9800", "#e91e63", "#9c27b0",
                                            "#00bcd4", "#795548", "#607d8b", "#f44336", "#7c4dff"]

    var body: some View {
        FeatureScreen("Calendar Accounts", symbol: "calendar.badge.plus") {
            if busy { ProgressView().controlSize(.small) }
            OdyIconButton(symbol: "arrow.clockwise", label: "Sync now") { sync() }
        } content: {
            Loadable(state: state, retry: { Task { await load() } }) { data in
                ScrollView {
                    VStack(alignment: .leading, spacing: 16) {
                        if let status {
                            Text(status).font(.ody(11)).foregroundStyle(theme.palette.muted)
                        }
                        accountsSection(data.accounts)
                        calendarsSection(data.calendars)
                        importExportSection(data.calendars)
                    }
                    .padding(20)
                    .frame(maxWidth: 640, alignment: .leading)
                    .frame(maxWidth: .infinity)
                }
            }
        }
        .background(theme.palette.bg)
        .task {
            await load()
            await CalendarReminders.sync(model.client)
        }
        .confirmationDialog(confirmTitle, isPresented: Binding(get: { confirmRemove != nil }, set: { if !$0 { confirmRemove = nil } }),
                            titleVisibility: .visible, presenting: confirmRemove) { target in
            Button(target.isCalendar ? "Delete" : "Remove", role: .destructive) { remove(target) }
            Button("Cancel", role: .cancel) {}
        }
    }

    private var confirmTitle: String {
        switch confirmRemove {
        case .account(let a): "Remove the CalDAV account \"\(a.label)\"?"
        case .calendar(let c): "Delete calendar \"\(c.name)\" and all its events?"
        case nil: ""
        }
    }

    // MARK: CalDAV accounts

    private func accountsSection(_ accounts: [CalDAVAccount]) -> some View {
        let p = theme.palette
        return VStack(alignment: .leading, spacing: 8) {
            SectionHeader("CalDAV accounts")
            OdyPanel(padding: 8) {
                if accounts.isEmpty && editing == nil {
                    Text("No CalDAV accounts. Add one to sync a Nextcloud, iCloud, Fastmail or Radicale calendar.")
                        .font(.ody(11)).foregroundStyle(p.muted).padding(6)
                }
                ForEach(accounts) { acc in
                    if editing?.id == acc.id {
                        AccountForm(draft: Binding(get: { editing ?? AccountDraft(acc) }, set: { editing = $0 }),
                                    client: model.client, done: accountSaved)
                    } else {
                        HStack(spacing: 8) {
                            Image(systemName: "calendar").foregroundStyle(p.accent)
                            VStack(alignment: .leading, spacing: 2) {
                                Text(acc.label).font(.ody(12, .semibold))
                                Text(acc.url).font(.ody(10)).foregroundStyle(p.muted).lineLimit(1).truncationMode(.middle)
                            }
                            Spacer()
                            OdyIconButton(symbol: "bolt.horizontal", label: "Test connection") { test(acc) }
                            OdyIconButton(symbol: "pencil", label: "Edit account") { editing = AccountDraft(acc) }
                            OdyIconButton(symbol: "trash", label: "Remove account") { confirmRemove = .account(acc) }
                        }
                        .padding(.horizontal, 6).padding(.vertical, 4)
                    }
                }
                if let draft = editing, draft.id == nil {
                    AccountForm(draft: Binding(get: { editing ?? draft }, set: { editing = $0 }),
                                client: model.client, done: accountSaved)
                } else if editing == nil {
                    OdyButton("Add CalDAV account") { editing = AccountDraft() }
                }
            }
        }
    }

    private func accountSaved(_ saved: Bool) {
        editing = nil
        if saved {
            status = "Saved. Syncing…"
            sync()
        }
    }

    private func test(_ acc: CalDAVAccount) {
        status = "Testing \(acc.label)…"
        Task {
            let result = try? await model.client.testCalDAV(url: acc.url, username: acc.username, password: "", accountID: acc.id)
            status = result?.ok == true ? "\(acc.label): connected" : "\(acc.label): \(result?.error ?? "Failed")"
        }
    }

    // MARK: Calendars

    private var hidden: Set<String> { Set(hiddenRaw.split(separator: ",").map(String.init)) }

    private func setHidden(_ href: String, _ hide: Bool) {
        var set = hidden
        if hide { set.insert(href) } else { set.remove(href) }
        hiddenRaw = set.sorted().joined(separator: ",")
    }

    private func calendarsSection(_ calendars: [CalendarCollection]) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            SectionHeader("Calendars")
            OdyPanel(padding: 8) {
                ForEach(calendars) { cal in
                    CalendarRow(calendar: cal, shown: !hidden.contains(cal.href),
                                setShown: { setHidden(cal.href, !$0) },
                                save: { name, color in update(cal, name: name, color: color) },
                                delete: { confirmRemove = .calendar(cal) })
                }
                OdyButton("New calendar") { addCalendar(count: calendars.count) }
            }
        }
    }

    private func addCalendar(count: Int) {
        let color = Self.newCalendarColors[count % Self.newCalendarColors.count]
        run { try await model.client.createCalendarCollection(name: "New calendar", color: color) }
    }

    private func update(_ cal: CalendarCollection, name: String, color: String) {
        run(status: "Saved “\(name.isEmpty ? "calendar" : name)”") {
            try await model.client.updateCalendarCollection(id: cal.href, name: name, color: color)
        }
    }

    private func remove(_ target: ConfirmTarget) {
        switch target {
        case .account(let a): run { try await model.client.deleteCalDAVAccount(id: a.id) }
        case .calendar(let c):
            setHidden(c.href, false)
            run { try await model.client.deleteCalendarCollection(id: c.href) }
        }
    }

    // MARK: Import / export

    private func importExportSection(_ calendars: [CalendarCollection]) -> some View {
        let p = theme.palette
        return VStack(alignment: .leading, spacing: 8) {
            SectionHeader("Import & export")
            OdyPanel {
                HStack(spacing: 8) {
                    OdyButton("Import .ics") { importICS() }
                    Text("Google Calendar, Apple Calendar and Outlook all export .ics files.")
                        .font(.ody(10)).foregroundStyle(p.muted)
                }
                HStack(spacing: 6) {
                    ForEach(calendars) { cal in OdyButton("Export \(cal.name)") { export(cal) } }
                }
            }
        }
    }

    private func importICS() {
        let panel = NSOpenPanel()
        panel.allowedContentTypes = [UTType(filenameExtension: "ics") ?? .data, UTType(filenameExtension: "ical") ?? .data]
        guard panel.runModal() == .OK, let url = panel.url else { return }
        status = "Importing…"
        Task {
            do {
                let r = try await model.client.importCalendarICS(url)
                status = "\(r.imported ?? 0) events imported to \"\(r.calendar ?? "calendar")\""
                    + ((r.skipped ?? 0) > 0 ? " (\(r.skipped ?? 0) skipped)" : "")
                await load()
            } catch { status = "Import failed: \(AppModel.describe(error))" }
        }
    }

    private func export(_ cal: CalendarCollection) {
        let panel = NSSavePanel()
        panel.nameFieldStringValue = "\(cal.name).ics"
        guard panel.runModal() == .OK, let url = panel.url else { return }
        Task {
            do {
                try await model.client.exportCalendarICS(id: cal.href).write(to: url)
                status = "Exported \(cal.name)"
            } catch { status = "Export failed: \(AppModel.describe(error))" }
        }
    }

    // MARK: Loading

    private func load() async {
        let client = model.client
        do {
            state = .loaded(Snapshot(accounts: try await client.caldavAccounts(),
                                     calendars: try await client.calendarCollections()))
        } catch {
            // Keep the current list on screen when a reload fails; only the first load shows the error.
            if case .loaded = state { status = AppModel.describe(error) } else { state = .failed(AppModel.describe(error)) }
        }
    }

    private func sync() {
        busy = true
        Task {
            defer { busy = false }
            do {
                let r = try await model.client.syncCalDAV()
                if let first = r.errors?.first {
                    status = "Sync failed: \(first)"
                } else {
                    let parts = [r.events.flatMap { $0 > 0 ? "\($0) events" : nil },
                                 r.deleted.flatMap { $0 > 0 ? "\($0) removed" : nil }].compactMap { $0 }
                    status = parts.isEmpty ? "Synced — no changes" : "Synced — \(parts.joined(separator: ", "))"
                }
            } catch { status = "Sync failed: \(AppModel.describe(error))" }
            await load()
        }
    }

    private func run(status done: String? = nil, _ work: @escaping () async throws -> Void) {
        busy = true
        Task {
            defer { busy = false }
            do {
                try await work()
                if let done { status = done }
            } catch { status = AppModel.describe(error) }
            await load()
        }
    }
}

private extension CalendarAccountsView.ConfirmTarget {
    var isCalendar: Bool { if case .calendar = self { true } else { false } }
}

// MARK: - Account form (web: settings.js showCalDavForm)

struct AccountDraft: Equatable {
    var id: String?
    var label = ""
    var url = ""
    var username = ""
    var password = ""

    init() {}
    init(_ acc: CalDAVAccount) {
        id = acc.id; label = acc.label; url = acc.url; username = acc.username
    }
}

private struct AccountForm: View {
    @Binding var draft: AccountDraft
    let client: OdysseusClient
    let done: (Bool) -> Void

    @Environment(ThemeStore.self) private var theme
    @State private var message: (text: String, ok: Bool)?
    @State private var working = false

    var body: some View {
        let p = theme.palette
        VStack(alignment: .leading, spacing: 8) {
            Text(draft.id == nil ? "Add CalDAV calendar" : "Edit CalDAV calendar")
                .font(.ody(13, .semibold)).foregroundStyle(p.accent)
            row("Label") { OdyField("e.g. Work, Personal", text: $draft.label) }
            row("Server URL") { OdyField("https://dav.example.com/calendars/you/", text: $draft.url) }
            row("Username") { OdyField("you@example.com", text: $draft.username) }
            row("Password") {
                OdyField(draft.id == nil ? "" : "Leave blank to keep existing", text: $draft.password, secure: true)
            }
            HStack(spacing: 6) {
                if let message {
                    Text(message.text).font(.ody(11)).foregroundStyle(message.ok ? p.fg : p.accent).lineLimit(2)
                }
                Spacer()
                if working { ProgressView().controlSize(.small) }
                OdyButton("Test") { Task { await test() } }
                OdyButton("Save", prominent: true) { Task { await save() } }
                OdyButton("Cancel") { done(false) }
            }
        }
        .padding(8)
        .disabled(working)
    }

    private func row(_ label: String, @ViewBuilder field: () -> some View) -> some View {
        HStack(spacing: 10) {
            Text(label).font(.ody(11)).foregroundStyle(theme.palette.muted).frame(width: 84, alignment: .leading)
            field()
        }
    }

    private func probe() async -> CalDAVTestResult {
        do {
            return try await client.testCalDAV(url: draft.url.trimmingCharacters(in: .whitespaces),
                                               username: draft.username.trimmingCharacters(in: .whitespaces),
                                               password: draft.password, accountID: draft.id)
        } catch {
            return CalDAVTestResult(ok: false, error: AppModel.describe(error))
        }
    }

    private func test() async {
        working = true
        defer { working = false }
        message = ("Testing…", true)
        let r = await probe()
        message = (r.ok ? "Connected" : (r.error ?? "Failed"), r.ok)
    }

    /// Like the web, an account is only saved once the server answers the probe.
    private func save() async {
        working = true
        defer { working = false }
        message = ("Testing…", true)
        let r = await probe()
        guard r.ok else { message = (r.error ?? "Connection failed — not saved", false); return }
        let label = draft.label.trimmingCharacters(in: .whitespaces)
        let url = draft.url.trimmingCharacters(in: .whitespaces)
        let user = draft.username.trimmingCharacters(in: .whitespaces)
        do {
            if let id = draft.id {
                try await client.updateCalDAVAccount(id: id, label: label, url: url, username: user, password: draft.password)
            } else {
                try await client.addCalDAVAccount(label: label, url: url, username: user, password: draft.password)
            }
            done(true)
        } catch {
            message = (AppModel.describe(error), false)
        }
    }
}

// MARK: - Calendar row (web: .cal-settings-row)

private struct CalendarRow: View {
    let calendar: CalendarCollection
    let shown: Bool
    let setShown: (Bool) -> Void
    let save: (String, String) -> Void
    let delete: () -> Void

    @Environment(ThemeStore.self) private var theme
    @State private var name: String
    @State private var color: Color

    init(calendar: CalendarCollection, shown: Bool, setShown: @escaping (Bool) -> Void,
         save: @escaping (String, String) -> Void, delete: @escaping () -> Void) {
        self.calendar = calendar; self.shown = shown; self.setShown = setShown; self.save = save; self.delete = delete
        _name = State(initialValue: calendar.name)
        _color = State(initialValue: Color(stringLiteral: calendar.color ?? "#5b8abf"))
    }

    var body: some View {
        let p = theme.palette
        HStack(spacing: 8) {
            ColorPicker("Colour", selection: $color, supportsOpacity: false)
                .labelsHidden()
                .task(id: color) {
                    // Debounced like the web (300 ms) so dragging in the picker isn't a PUT per frame.
                    guard let hex = color.hexString, hex != calendar.color?.lowercased() else { return }
                    try? await Task.sleep(for: .milliseconds(300))
                    if !Task.isCancelled { save(name, hex) }
                }
            TextField("Name", text: $name)
                .textFieldStyle(.plain).font(.ody(12))
                .padding(.horizontal, 6).padding(.vertical, 3)
                .overlay(RoundedRectangle(cornerRadius: 4).stroke(p.border))
                .onSubmit { if name != calendar.name { save(name, calendar.color ?? "#5b8abf") } }
            if calendar.source == "caldav" {
                Text("CalDAV").font(.ody(9, .semibold)).foregroundStyle(p.muted)
                    .padding(.horizontal, 5).padding(.vertical, 2)
                    .background(p.tint(6), in: .rect(cornerRadius: 4))
            }
            OdyIconButton(symbol: shown ? "eye" : "eye.slash", label: shown ? "Hide calendar" : "Show calendar",
                          tinted: shown) { setShown(!shown) }
            OdyIconButton(symbol: "trash", label: "Delete calendar", action: delete)
        }
        .padding(.horizontal, 8).padding(.vertical, 6)
        .background(p.tint(4), in: .rect(cornerRadius: 6))
        .opacity(shown ? 1 : 0.55)
    }
}

private extension Color {
    /// "#rrggbb" in sRGB, the format the calendar routes store.
    var hexString: String? {
        guard let c = NSColor(self).usingColorSpace(.sRGB) else { return nil }
        func byte(_ v: CGFloat) -> Int { Int((max(0, min(1, v)) * 255).rounded()) }
        return String(format: "#%02x%02x%02x", byte(c.redComponent), byte(c.greenComponent), byte(c.blueComponent))
    }
}
