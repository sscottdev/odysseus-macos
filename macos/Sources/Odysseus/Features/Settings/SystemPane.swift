import OdysseusKit
import SwiftUI

/// Settings → System (index.html SYSTEM TAB, admin.js 2414-3150): terminal logs,
/// plus admin.js sections that have no web markup (API tokens, webhooks,
/// features, RAG), data backup and the Danger Zone.
struct SystemPane: View {
    let store: SettingsStore

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            LogsCard(store: store)
            TokensCard(store: store)
            WebhooksCard(store: store)
            FeaturesCard(store: store)
            RagCard(store: store)
            BackupCard(store: store)
            DangerZoneCard(store: store)
        }
    }
}

// MARK: - Terminal logs (admin.js 2965-3150)

private struct LogsCard: View {
    @Environment(ThemeStore.self) private var theme
    let store: SettingsStore
    @State private var lines: [String] = []
    @State private var error = ""
    @State private var search = ""
    @State private var level = "ALL"
    @State private var limit = 200
    @State private var autoPoll = false
    @State private var poller: Task<Void, Never>?

    private var filtered: [String] {
        var out = lines
        if level != "ALL" { out = out.filter { $0.contains(" - \(level) - ") } }
        let q = search.trimmingCharacters(in: .whitespaces).lowercased()
        if !q.isEmpty { out = out.filter { $0.lowercased().contains(q) } }
        return out
    }

    var body: some View {
        let p = theme.palette
        SettingsCard("Terminal Logs", subtitle: "Live diagnostic logs and system output from the Odysseus process.") {
            HStack(spacing: 8) {
                OdyField("Search logs...", text: $search)
                OdyMenu(selection: $level, options: [("ALL", "All Levels"), ("INFO", "INFO"), ("WARNING", "WARNING"),
                                                     ("ERROR", "ERROR"), ("DEBUG", "DEBUG")]).frame(width: 120)
                OdyMenu(selection: $limit, options: [100, 200, 500, 1000].map { ($0, "\($0) lines") }).frame(width: 110)
                OdyButton("Refresh") { Task { await load(auto: false) } }
                Toggle("Auto-poll", isOn: $autoPoll).toggleStyle(.ody).fixedSize().help("Auto-polling every 3 seconds")
            }
            ScrollViewReader { proxy in
                ScrollView {
                    LazyVStack(alignment: .leading, spacing: 1) {
                        if !error.isEmpty {
                            Text(error).foregroundStyle(p.accent).fontWeight(.semibold)
                        } else if filtered.isEmpty {
                            Text("No logs found matching current filters.").foregroundStyle(p.muted)
                        }
                        ForEach(Array(filtered.enumerated()), id: \.offset) { _, line in
                            Text(line).foregroundStyle(color(line)).textSelection(.enabled)
                                .frame(maxWidth: .infinity, alignment: .leading)
                        }
                        Color.clear.frame(height: 1).id("bottom")
                    }
                    .font(.ody(10)).padding(8)
                }
                .frame(height: 300)
                .background(p.codeBg, in: .rect(cornerRadius: 6))
                .overlay(RoundedRectangle(cornerRadius: 6).stroke(p.border))
                .onChange(of: filtered.count) { proxy.scrollTo("bottom", anchor: .bottom) }
            }
        }
        .task { await load(auto: false) }
        .onChange(of: limit) { Task { await load(auto: false) } }
        .onChange(of: autoPoll) { _, on in
            poller?.cancel()
            guard on else { return }
            poller = Task {
                while !Task.isCancelled {
                    try? await Task.sleep(for: .seconds(3))
                    if Task.isCancelled { break }
                    await load(auto: true)
                }
            }
        }
        .onDisappear { poller?.cancel() }
    }

    private func color(_ line: String) -> Color {
        let p = theme.palette
        if line.contains(" - ERROR - ") || line.contains(" - CRITICAL - ") { return p.accent }
        if line.contains(" - WARNING - ") { return p.fg.opacity(0.85) }
        if line.contains(" - DEBUG - ") { return p.muted }
        return p.fg.opacity(0.7)
    }

    private func load(auto: Bool) async {
        do {
            lines = try await store.client.diagnosticLogs(limit: limit)
            error = ""
        } catch {
            if !auto { self.error = "Failed to load logs: \(AppModel.describe(error))" }
        }
    }
}

// MARK: - API tokens (admin.js 2516-2686)

/// _TOKEN_SCOPES (admin.js 2521-2535).
let tokenScopes: [(key: String, label: String, detail: String)] = [
    ("todos:read", "Todos read", "Read notes and checklists"),
    ("todos:write", "Todos write", "Create, update, delete, and toggle todo items"),
    ("documents:read", "Documents read", "Read documents when a document API is enabled"),
    ("documents:write", "Documents write", "Create and update draft documents"),
    ("email:read", "Email read", "Read email when an email API is enabled"),
    ("email:draft", "Email draft", "Create email reply drafts without sending"),
    ("email:send", "Email send", "Send email directly"),
    ("calendar:read", "Calendar read", "Read calendar events when enabled"),
    ("calendar:write", "Calendar write", "Create and update calendar events"),
    ("memory:read", "Memory read", "Read memory when enabled"),
    ("memory:write", "Memory write", "Write memory when enabled"),
    ("cookbook:read", "Cookbook read", "List cookbook tasks + tail their tmux output"),
    ("cookbook:launch", "Cookbook launch", "Launch and stop cookbook serve tasks"),
]

private struct TokensCard: View {
    @Environment(ThemeStore.self) private var theme
    let store: SettingsStore
    @State private var tokens: LoadState<[APIToken]> = .loading
    @State private var name = ""
    @State private var created: CreatedAPIToken?
    @State private var status = Status()

    var body: some View {
        let p = theme.palette
        SettingsCard("API Tokens", subtitle: "Bearer tokens for external integrations. A token is shown once, when created.") {
            Loadable(state: tokens, retry: { Task { await load() } }) { list in
                VStack(alignment: .leading, spacing: 6) {
                    if list.isEmpty { Text("No API tokens").font(.ody(10)).foregroundStyle(p.accent.opacity(0.7)) }
                    ForEach(list) { TokenRow(store: store, token: $0, reload: load) }
                }
            }
            .frame(minHeight: 30)
            HStack(spacing: 8) {
                OdyField("Token name", text: $name).onSubmit(create)
                OdyButton("Create", prominent: true, action: create)
            }
            StatusLine(status)
            if let created {
                VStack(alignment: .leading, spacing: 4) {
                    Text("Copy this token, it won't be shown again.").font(.ody(11)).foregroundStyle(p.muted)
                    HStack {
                        Text(created.token).font(.ody(11)).textSelection(.enabled).lineLimit(1).truncationMode(.middle)
                        Spacer()
                        CopyButton(text: created.token, label: "Copy token")
                    }
                    .padding(6).background(p.codeBg, in: .rect(cornerRadius: 4))
                }
            }
        }
        .task { await load() }
    }

    private func load() async {
        do {
            let list = try await store.client.apiTokens()
            tokens = .loaded(list)
            if let c = created, !list.contains(where: { $0.id == c.id }) { created = nil }  // revoked
        } catch { tokens = .failed(AppModel.describe(error)) }
    }

    private func create() {
        let n = name.trimmingCharacters(in: .whitespaces)
        guard !n.isEmpty else { status = .error("Token name is required"); return }
        Task {
            do {
                created = try await store.client.createAPIToken(name: n, scopes: [])
                name = ""
                status = Status()
                await load()
            } catch { status = .error(AppModel.describe(error)) }
        }
    }
}

private struct TokenRow: View {
    @Environment(ThemeStore.self) private var theme
    let store: SettingsStore
    let token: APIToken
    let reload: () async -> Void
    @State private var name = ""
    @State private var scopes: Set<String> = []
    @State private var showPerms = false
    @State private var status = Status()

    var body: some View {
        let p = theme.palette
        VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 8) {
                TextField("Token name", text: $name).textFieldStyle(.plain).font(.ody(12, .semibold))
                    .frame(minWidth: 140).onSubmit(rename).help("Click to rename")
                Text("\(token.tokenPrefix)...").font(.ody(10, .medium))
                    .padding(.horizontal, 6).padding(.vertical, 2).background(p.tint(8), in: .rect(cornerRadius: 4))
                if let owner = token.owner { Text("Owner: \(owner)").font(.ody(10)).foregroundStyle(p.muted) }
                Text(lastUsed).font(.ody(10)).foregroundStyle(p.muted)
                Spacer()
                OdyButton("Permissions") { withAnimation(Motion.fast) { showPerms.toggle() } }
                OdyButton("Revoke", action: revoke)
            }
            if showPerms {
                Rectangle().fill(p.border).frame(height: 1)
                ForEach(tokenScopes, id: \.key) { s in ScopeToggle(scope: s, isOn: binding(s.key)) }
            }
            StatusLine(status)
        }
        .padding(10)
        .background(p.tint(3), in: .rect(cornerRadius: 8))
        .overlay(RoundedRectangle(cornerRadius: 8).stroke(p.border.opacity(0.7)))
        .onAppear { name = token.name; scopes = Set(token.scopes) }
    }

    private var lastUsed: String {
        guard let s = token.lastUsedAt, let d = parseISO(s) else { return "Never used" }
        return "Last used: \(d.formatted(date: .abbreviated, time: .omitted))"
    }

    private func binding(_ key: String) -> Binding<Bool> {
        Binding(get: { scopes.contains(key) }, set: { on in
            let before = scopes
            if on { scopes.insert(key) } else { scopes.remove(key) }
            let next = token.scopes.filter { !tokenScopes.map(\.key).contains($0) } + tokenScopes.map(\.key).filter(scopes.contains)
            Task {
                do { try await store.client.updateAPIToken(id: token.id, scopes: next); status = .ok("Saved") }
                catch { scopes = before; status = .error(AppModel.describe(error)) }
            }
        })
    }

    private func rename() {
        let n = name.trimmingCharacters(in: .whitespaces)
        guard !n.isEmpty, n != token.name else { name = token.name; return }
        Task {
            do { try await store.client.updateAPIToken(id: token.id, name: n); await reload() }
            catch { name = token.name; status = .error(AppModel.describe(error)) }
        }
    }

    private func revoke() {
        guard confirm("Revoke this API token? External integrations using it will stop working.",
                      button: "Revoke", destructive: true) else { return }
        Task {
            do { try await store.client.deleteAPIToken(id: token.id); store.integrationsVersion += 1; await reload() }
            catch { status = .error(AppModel.describe(error)) }
        }
    }
}

/// One scope row: tool name, read/write pill, detail, toggle (_renderTokenScopeRows).
struct ScopeToggle: View {
    @Environment(ThemeStore.self) private var theme
    let scope: (key: String, label: String, detail: String)
    @Binding var isOn: Bool

    var body: some View {
        let p = theme.palette
        let action = String(scope.key.split(separator: ":").last ?? "")
        let tool = scope.label.replacingOccurrences(of: #"\s+(read|write|draft|send|launch)$"#, with: "",
                                                    options: [.regularExpression, .caseInsensitive])
        HStack(spacing: 8) {
            Text(tool).font(.ody(12)).frame(width: 90, alignment: .leading)
            Text(action.uppercased()).font(.ody(9, .semibold)).tracking(0.5)
                .frame(minWidth: 44).padding(.horizontal, 6).padding(.vertical, 1)
                .foregroundStyle(action == "read" ? p.muted : p.accent)
                .background(action == "read" ? p.tint(12) : p.accent.opacity(0.18), in: .capsule)
            Text(scope.detail).font(.ody(11)).foregroundStyle(p.fg.opacity(0.62))
            Spacer()
            Toggle("", isOn: $isOn).toggleStyle(.ody).labelsHidden().fixedSize().accessibilityLabel(scope.label)
        }
    }
}

private func parseISO(_ s: String) -> Date? {
    let f = ISO8601DateFormatter()
    f.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
    if let d = f.date(from: s) { return d }
    f.formatOptions = [.withInternetDateTime]
    if let d = f.date(from: s) { return d }
    // Server isoformat() without a zone: "2026-10-06T12:00:00.123456"
    let g = DateFormatter()
    g.locale = Locale(identifier: "en_US_POSIX")
    g.dateFormat = s.contains(".") ? "yyyy-MM-dd'T'HH:mm:ss.SSSSSS" : "yyyy-MM-dd'T'HH:mm:ss"
    return g.date(from: s)
}

// MARK: - Webhooks (admin.js 2688-2759)

private let webhookEvents = ["session.created", "chat.completed", "chat.message"]

private struct WebhooksCard: View {
    @Environment(ThemeStore.self) private var theme
    let store: SettingsStore
    @State private var hooks: LoadState<[Webhook]> = .loading
    @State private var name = ""
    @State private var url = ""
    @State private var secret = ""
    @State private var events: Set<String> = []
    @State private var status = Status()

    var body: some View {
        let p = theme.palette
        SettingsCard("Webhooks", subtitle: "POST events to external URLs.") {
            Loadable(state: hooks, retry: { Task { await load() } }) { list in
                VStack(alignment: .leading, spacing: 6) {
                    if list.isEmpty { Text("No webhooks configured").font(.ody(11)).foregroundStyle(p.muted) }
                    ForEach(list) { row($0) }
                }
            }
            .frame(minHeight: 30)
            HStack(spacing: 8) {
                OdyField("Name", text: $name)
                OdyField("URL", text: $url)
                OdyField("Secret (optional)", text: $secret, secure: true)
            }
            HStack(spacing: 14) {
                ForEach(webhookEvents, id: \.self) { e in
                    Toggle(e, isOn: Binding(get: { events.contains(e) },
                                            set: { if $0 { events.insert(e) } else { events.remove(e) } }))
                        .toggleStyle(.checkbox).font(.ody(11))
                }
                Spacer()
                OdyButton("Add Webhook", prominent: true, action: add)
            }
            StatusLine(status)
        }
        .task { await load() }
    }

    private func row(_ w: Webhook) -> some View {
        let p = theme.palette
        return HStack(alignment: .top, spacing: 8) {
            VStack(alignment: .leading, spacing: 3) {
                HStack(spacing: 6) {
                    Text(w.name).font(.ody(12, .semibold))
                    if !w.isActive { Badge("disabled", off: true) }
                    if w.hasSecret { Badge("signed") }
                }
                Text(w.url).font(.ody(10)).foregroundStyle(p.muted).lineLimit(1).truncationMode(.middle)
                HStack(spacing: 4) { ForEach(w.events, id: \.self) { Badge($0) } }
                HStack(spacing: 6) {
                    Text("Last: \(w.lastTriggeredAt.flatMap(parseISO)?.formatted() ?? "Never")")
                        .font(.ody(10)).foregroundStyle(p.muted)
                    if let code = w.lastStatusCode { Badge(String(code), accent: code >= 400) }
                }
                if let err = w.lastError {
                    Text("Error: \(String(err.prefix(80)))").font(.ody(10)).foregroundStyle(p.accent)
                }
            }
            Spacer()
            OdyButton("Test") { act { try await store.client.testWebhook(id: w.id); status = .ok("Test sent!") } }
            OdyButton(w.isActive ? "Disable" : "Enable") { act { try await store.client.toggleWebhook(id: w.id) } }
            OdyButton("Delete") {
                guard confirm("Delete this webhook?", button: "Delete", destructive: true) else { return }
                act { try await store.client.deleteWebhook(id: w.id) }
            }
        }
        .padding(10)
        .background(p.tint(3), in: .rect(cornerRadius: 8))
    }

    private func act(_ work: @escaping @MainActor () async throws -> Void) {
        Task {
            do { try await work(); await load() } catch { status = .error(AppModel.describe(error)) }
        }
    }

    private func load() async {
        do { hooks = .loaded(try await store.client.webhooks()) } catch { hooks = .failed(AppModel.describe(error)) }
    }

    private func add() {
        let n = name.trimmingCharacters(in: .whitespaces), u = url.trimmingCharacters(in: .whitespaces)
        if n.isEmpty { status = .error("Name is required"); return }
        if u.isEmpty { status = .error("URL is required"); return }
        if events.isEmpty { status = .error("Select at least one event"); return }
        Task {
            do {
                try await store.client.createWebhook(name: n, url: u, secret: secret.trimmingCharacters(in: .whitespaces),
                                                     events: webhookEvents.filter(events.contains))
                status = .ok("Webhook added")
                name = ""; url = ""; secret = ""
                await load()
            } catch { status = .error(AppModel.describe(error)) }
        }
    }
}

// MARK: - Features (admin.js 2761-2785)

private let featureLabels: [(key: String, label: String)] = [
    ("web_search", "Web Search"), ("deep_research", "Deep Research"), ("memory", "Memory"),
    ("document_editor", "Document Editor"), ("rag", "RAG Knowledge Base"),
    ("sensitive_filter", "Sensitive Info Filter"), ("gallery", "Gallery"),
]

private struct FeaturesCard: View {
    let store: SettingsStore
    @State private var features: [String: Bool] = [:]
    @State private var status = Status()

    var body: some View {
        SettingsCard("Features", subtitle: "Turn app features on or off for everyone.") {
            ForEach(featureLabels, id: \.key) { f in
                Toggle(f.label, isOn: Binding(get: { features[f.key] ?? false }, set: { on in
                    features[f.key] = on
                    Task {
                        do { features = try await store.client.setFeature(f.key, on); status = Status() }
                        catch { features[f.key] = !on; status = .error(AppModel.describe(error)) }
                    }
                }))
                .toggleStyle(.ody)
            }
            StatusLine(status)
        }
        .task {
            do { features = try await store.client.features() } catch { status = .error("Failed to load features") }
        }
    }
}

// MARK: - RAG (admin.js 2413-2514)

private struct RagCard: View {
    @Environment(ThemeStore.self) private var theme
    let store: SettingsStore
    @State private var docs: LoadState<PersonalDocs> = .loading
    @State private var dir = ""
    @State private var busy = false
    @State private var status = Status()

    var body: some View {
        let p = theme.palette
        SettingsCard("RAG Knowledge Base", subtitle: "Personal documents and directories the agent can search.") {
            Loadable(state: docs, retry: { Task { await load() } }) { d in
                VStack(alignment: .leading, spacing: 4) {
                    SectionHeader("Directories")
                    if d.directories.isEmpty { Text("No directories indexed").font(.ody(11)).foregroundStyle(p.muted) }
                    ForEach(d.directories, id: \.self) { path in
                        item(path, meta: nil) {
                            guard confirm("Remove directory \"\(path)\" from RAG?", button: "Remove", destructive: true) else { return }
                            run("Directory removed") { try await store.client.removePersonalDirectory(path) }
                        }
                    }
                    SectionHeader("Files").padding(.top, 6)
                    if d.files.isEmpty { Text("No files indexed").font(.ody(11)).foregroundStyle(p.muted) }
                    ForEach(d.files) { f in
                        item(f.name, meta: f.size.map(sizeLabel)) {
                            let path = f.id
                            guard confirm("Delete \"\(path)\" from RAG?", button: "Delete", destructive: true) else { return }
                            run("File removed") { try await store.client.deletePersonalFile(path) }
                        }
                    }
                }
            }
            .frame(minHeight: 30)
            HStack(spacing: 8) {
                OdyField("/path/to/directory", text: $dir).onSubmit(addDir)
                OdyButton(busy ? "Indexing..." : "Add Directory", action: addDir).disabled(busy)
            }
            HStack(spacing: 8) {
                OdyButton("Upload Files", action: upload).disabled(busy)
                OdyButton("Reload Index", action: reload).disabled(busy)
                StatusLine(status)
                Spacer()
            }
        }
        .task { await load() }
    }

    private func item(_ name: String, meta: String?, delete: @escaping () -> Void) -> some View {
        HStack {
            Text(name).font(.ody(11)).lineLimit(1).truncationMode(.middle).help(name)
            Spacer()
            if let meta { Text(meta).font(.ody(10)).foregroundStyle(theme.palette.muted) }
            OdyIconButton(symbol: "trash", label: "Remove \(name)", action: delete)
        }
    }

    private func sizeLabel(_ n: Int) -> String { n > 1024 ? String(format: "%.1f KB", Double(n) / 1024) : "\(n) B" }

    private func load() async {
        do { docs = .loaded(try await store.client.personalDocs()) } catch { docs = .failed(AppModel.describe(error)) }
    }

    private func run(_ ok: String, _ work: @escaping @MainActor () async throws -> Void) {
        Task {
            do { try await work(); status = .ok(ok); await load() } catch { status = .error(AppModel.describe(error)) }
        }
    }

    private func addDir() {
        let d = dir.trimmingCharacters(in: .whitespaces)
        guard !d.isEmpty else { return }
        busy = true
        Task {
            do {
                let r = try await store.client.addPersonalDirectory(d)
                if r["success"]?.boolValue == true {
                    status = .ok("Indexed \(r["indexed_count"]?.intValue ?? 0) chunks from directory")
                    dir = ""
                    await load()
                } else {
                    status = .error(r["detail"]?.stringValue ?? r["message"]?.stringValue ?? "Failed")
                }
            } catch { status = .error(AppModel.describe(error)) }
            busy = false
        }
    }

    private func upload() {
        let files = pickFiles(multiple: true)
        guard !files.isEmpty else { return }
        busy = true
        status = .info("Uploading \(files.count) file(s)...")
        Task {
            do {
                let r = try await store.client.uploadPersonalDocs(files)
                if r["success"]?.boolValue == true {
                    status = .ok("Uploaded \(r["uploaded"]?.arrayValue?.count ?? 0) file(s), \(r["indexed_count"]?.intValue ?? 0) chunks indexed")
                    await load()
                } else {
                    status = .error(r["detail"]?.stringValue ?? "Upload failed")
                }
            } catch { status = .error("Upload error: \(AppModel.describe(error))") }
            busy = false
        }
    }

    private func reload() {
        busy = true
        Task {
            do { status = .ok("Index reloaded: \(try await store.client.reloadPersonalIndex()) documents"); await load() }
            catch { status = .error("Reload failed: \(AppModel.describe(error))") }
            busy = false
        }
    }
}

// MARK: - Data backup (admin.js 2838-2894)

private struct BackupCard: View {
    let store: SettingsStore
    @State private var busy = false
    @State private var status = Status()

    var body: some View {
        SettingsCard("Data Backup",
                     subtitle: "Export or import your user data (memories, presets, settings, skills, preferences) as a JSON file.") {
            HStack(spacing: 8) {
                OdyButton("Export Data", action: export).disabled(busy)
                OdyButton("Import Data", action: importData).disabled(busy)
                Spacer()
            }
            StatusLine(status)
        }
    }

    private func export() {
        busy = true
        Task {
            do {
                let (data, filename) = try await store.client.exportData()
                status = saveFile(data, suggestedName: filename) ? .ok("Export saved.") : Status()
            } catch { status = .error("Export failed: \(AppModel.describe(error))") }
            busy = false
        }
    }

    private func importData() {
        guard let url = pickFiles(types: ["json"]).first else { return }
        busy = true
        Task {
            do {
                var text = try String(contentsOf: url, encoding: .utf8)
                if text.hasPrefix("\u{FEFF}") { text.removeFirst() }
                let data = Data(text.trimmingCharacters(in: .whitespacesAndNewlines).utf8)
                do { _ = try JSONSerialization.jsonObject(with: data) } catch {
                    throw OdysseusError.decoding("Invalid backup file: \(error.localizedDescription)")
                }
                status = .ok(try await store.client.importData(data))
            } catch let OdysseusError.decoding(msg) {
                status = .error("Import failed: \(msg)")
            } catch { status = .error("Import failed: \(AppModel.describe(error))") }
            busy = false
        }
    }
}

// MARK: - Danger zone (admin.js 2896-2960)

private let wipeKinds: [(kind: String, title: String, detail: String, label: String)] = [
    ("chats", "Delete all chats", "Every session, message, and chat history. Documents/notes/etc. stay.", "chats"),
    ("memory", "Delete all memory", "Clears `memory.json`, the Memory table, and the vector store. Skills not affected.", "memory entries"),
    ("skills", "Delete all skills", "Drops `data/skills/` (all SKILL.md files). Memory not affected.", "skills"),
    ("notes", "Delete all notes", "Every note, todo, and checklist.", "notes"),
    ("tasks", "Delete all tasks", "Every scheduled task and its run history (Tasks tool).", "tasks"),
    ("documents", "Delete all documents", "Every document and version. Drafts, exports, library — all gone.", "documents"),
    ("gallery", "Delete all gallery", "Every image record and the upload directory on disk.", "gallery images"),
    ("calendar", "Delete all calendar", "Every event and every calendar (incl. CalDAV-synced ones; resync to restore).", "calendar items"),
]

private struct DangerZoneCard: View {
    @Environment(ThemeStore.self) private var theme
    let store: SettingsStore
    @State private var running: String?
    @State private var status = Status()

    var body: some View {
        SettingsCard("Danger Zone", subtitle: "Irreversible. Each wipe targets one category — pick exactly what you want gone.") {
            ForEach(wipeKinds, id: \.kind) { w in
                row(w.title, w.detail, button: running == w.kind ? "Deleting…" : "Delete") { wipe(w.kind, label: w.label) }
            }
            Rectangle().fill(theme.palette.border).frame(height: 1)
            row("Delete everything", "All eight categories above, in one go. Same effect as wiping each one in sequence.",
                button: running == "__all__" ? "Deleting all…" : "Delete All") { wipe("__all__", label: "data across every category") }
            StatusLine(status)
        }
    }

    private func row(_ title: String, _ detail: String, button: String, action: @escaping () -> Void) -> some View {
        HStack {
            VStack(alignment: .leading, spacing: 1) {
                Text(title).font(.ody(12))
                Text(detail).font(.ody(10)).foregroundStyle(theme.palette.muted)
            }
            Spacer()
            OdyButton(button, action: action).disabled(running != nil).accessibilityLabel(title)
        }
    }

    private func wipe(_ kind: String, label: String) {
        let all = kind == "__all__"
        guard confirm("Delete ALL \(label)? This cannot be undone.", button: "Delete", destructive: true),
              confirm("Really delete every one of your \(label)?", button: "Yes, delete everything", destructive: true)
        else { return }
        running = kind
        status = Status()
        Task {
            if all {
                var total = 0, fails: [String] = []
                for w in wipeKinds {
                    do { total += try await store.client.wipe(w.kind) } catch { fails.append(w.kind) }
                }
                status = fails.isEmpty ? .ok("Deleted \(total) items across all \(wipeKinds.count) categories.")
                    : .error("Deleted \(total) items; failed: \(fails.joined(separator: ", ")).")
            } else {
                do { status = .ok("Deleted \(try await store.client.wipe(kind)) \(label).") }
                catch { status = .error(AppModel.describe(error)) }
            }
            running = nil
        }
    }
}
