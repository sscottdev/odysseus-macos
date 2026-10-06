import OdysseusKit
import SwiftUI

/// Cookbook → Settings (web cookbook.js:3242-3282, cookbook-hwfit.js `_hwfitInit`):
/// the HuggingFace token and the server list — name, colour, SSH target, env,
/// model directories with a download target, connection check, SSH key setup,
/// server bootstrap and the default server. Saved into cookbook state `env`.
struct CookbookSettingsView: View {
    let model: AppModel
    @Environment(ThemeStore.self) private var theme
    @State private var store: CookbookSettingsModel?

    var body: some View {
        Group {
            if let store { SettingsScreen(store: store) } else { Color.clear }
        }
        .task {
            guard store == nil else { return }
            let s = CookbookSettingsModel(client: model.client)
            store = s
            await s.load()
        }
    }
}

/// One server entry, keyed like the web's `env.servers[i]` (Local has an empty host).
struct CookbookServerEntry: Identifiable, Equatable {
    var id = UUID()
    var local = false
    var name = ""
    var host = ""
    var port = ""
    var env = "none"
    var envPath = ""
    var color = ""
    var platform = ""
    var modelDirs = ["~/.cache/huggingface/hub"]
    var downloadDir = ""

    var title: String { local ? (name.isEmpty ? "Local" : name) : (name.isEmpty ? (host.isEmpty ? "New server" : host) : name) }
    var defaultKey: String { local ? "local" : host }
}

@MainActor @Observable
final class CookbookSettingsModel {
    nonisolated static let hfCache = "~/.cache/huggingface/hub"
    /// Web `_SERVER_COLOR_CHOICES` (cookbook.js:178).
    static let colors: [(hex: String, name: String)] = [
        ("", "Auto"), ("#bd93f9", "Purple"), ("#ff79c6", "Pink"), ("#fca5a5", "Red"), ("#93c5fd", "Blue"),
        ("#86efac", "Green"), ("#d6b37a", "Bronze"), ("#111827", "Black"), ("#f8fafc", "White"),
        ("#c0c4cc", "Silver"), ("#d9f99d", "Lime"), ("#ccfbf1", "Mint"),
    ]

    enum Check: Equatable { case testing, ok(ms: Int), failed(String) }

    let client: OdysseusClient
    var servers: [CookbookServerEntry] = []
    var defaultServer = "local"
    private(set) var loaded: LoadState<Void> = .loading
    private(set) var tokenConfigured = false
    private(set) var tokenMasked = ""
    var tokenInput = ""
    private(set) var checks: [UUID: Check] = [:]
    private(set) var setupBusy: Set<UUID> = []
    var publicKey: String?
    var keyBusy = false
    var note: (text: String, error: Bool)?
    /// Last saved shape, so the autosave only writes real changes.
    @ObservationIgnored private var savedSnapshot: [JSONValue] = []

    init(client: OdysseusClient) { self.client = client }

    func load() async {
        do {
            let st = try await client.cookbookStateJSON()
            let env = st["env"]
            tokenConfigured = env?["hfTokenConfigured"]?.boolValue ?? false
            tokenMasked = env?["hfTokenMasked"]?.stringValue ?? ""
            defaultServer = env?["defaultServer"]?.stringValue ?? "local"
            servers = Self.entries(from: env?["servers"]?.arrayValue ?? [], hostPlatform: env?["hostPlatform"]?.stringValue ?? "")
            savedSnapshot = servers.compactMap(Self.json)
            loaded = .loaded(())
        } catch {
            loaded = .failed(AppModel.describe(error))
        }
    }

    static func str(_ v: JSONValue?) -> String {
        v?.stringValue ?? v?.doubleValue.map { $0 == $0.rounded() ? String(Int($0)) : String($0) } ?? ""
    }

    /// State → entries: Local first (seeded when missing), legacy `modelDir` folded in, HF cache always present.
    static func entries(from raw: [JSONValue], hostPlatform: String) -> [CookbookServerEntry] {
        var out: [CookbookServerEntry] = []
        for v in raw {
            let host = str(v["host"]).trimmingCharacters(in: .whitespaces)
            let local = host.isEmpty || host.lowercased() == "local"
            if local && out.contains(where: \.local) { continue }
            var dirs = [hfCache]
            for d in (v["modelDirs"]?.arrayValue?.compactMap(\.stringValue) ?? []) + [str(v["modelDir"])]
            where !d.isEmpty && !dirs.contains(d) { dirs.append(d) }
            let dl = str(v["downloadDir"])
            out.append(CookbookServerEntry(
                local: local, name: str(v["name"]), host: local ? "" : host, port: str(v["port"]),
                env: ["venv", "conda"].contains(str(v["env"])) ? str(v["env"]) : "none", envPath: str(v["envPath"]),
                color: str(v["color"]), platform: local && str(v["platform"]).isEmpty ? hostPlatform : str(v["platform"]),
                modelDirs: dirs, downloadDir: dirs.contains(dl) ? dl : ""))
        }
        if let i = out.firstIndex(where: \.local) {
            out.insert(out.remove(at: i), at: 0)
        } else {
            out.insert(CookbookServerEntry(local: true, platform: hostPlatform), at: 0)
        }
        return out
    }

    /// Entry → web server object (cookbook-hwfit.js `_syncServers`). Nil = not ready to save (remote with no host).
    static func json(_ s: CookbookServerEntry) -> JSONValue? {
        if !s.local && s.host.trimmingCharacters(in: .whitespaces).isEmpty { return nil }
        let dirs = s.modelDirs.isEmpty ? [hfCache] : s.modelDirs
        return .object([
            "name": .string(s.name), "host": .string(s.local ? "" : s.host.trimmingCharacters(in: .whitespaces)),
            "port": .string(s.local ? "" : s.port.trimmingCharacters(in: .whitespaces)),
            "env": .string(s.env), "envPath": .string(s.envPath), "color": .string(s.color),
            "modelDirs": .array(dirs.map { .string($0) }),
            "modelDir": .string(dirs.first { $0 != hfCache } ?? hfCache),
            "downloadDir": .string(s.downloadDir), "platform": .string(s.platform),
        ])
    }

    // MARK: Saving

    /// Debounced from the view whenever an entry changes.
    func autosave() async {
        let next = servers.compactMap(Self.json)
        guard next != savedSnapshot else { return }
        await save(servers: next)
    }

    private func save(servers next: [JSONValue], token: String? = nil) async {
        do {
            var st = (try await client.cookbookStateJSON()).objectValue ?? [:]
            var env = st["env"]?.objectValue ?? [:]
            env["servers"] = .array(next)
            env["defaultServer"] = .string(defaultServer)
            if let token { env["hfToken"] = .string(token) }
            for k in ["hfTokenConfigured", "hfTokenMasked", "hostPlatform"] { env[k] = nil }
            st["env"] = .object(env)
            try await client.saveCookbookStateJSON(.object(st))
            savedSnapshot = next
            note = ("Saved", false)
        } catch {
            note = ("Couldn't save: \(AppModel.describe(error))", true)
        }
    }

    /// The server encrypts `env.hfToken`; GET only reports whether one is stored.
    func saveToken() async {
        let t = tokenInput.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !t.isEmpty else { return }
        await save(servers: servers.compactMap(Self.json), token: t)
        tokenInput = ""
        await load()
    }

    func setDefault(_ s: CookbookServerEntry) async {
        defaultServer = defaultServer == s.defaultKey ? "local" : s.defaultKey
        await save(servers: servers.compactMap(Self.json))
    }

    func add() { servers.append(CookbookServerEntry(port: "22")) }

    func delete(_ s: CookbookServerEntry) async {
        servers.removeAll { $0.id == s.id }
        if defaultServer == s.defaultKey { defaultServer = "local" }
        await save(servers: servers.compactMap(Self.json))
    }

    // MARK: Connection

    /// `POST /api/cookbook/test-ssh` (web `_testServerConnection`).
    func test(_ s: CookbookServerEntry) async {
        guard !s.local else { checks[s.id] = .ok(ms: 0); return }
        let host = s.host.trimmingCharacters(in: .whitespaces)
        guard !host.isEmpty else { checks[s.id] = nil; return }
        checks[s.id] = .testing
        let start = Date()
        do {
            let r = try await client.cookbookTestSSH(host: host, sshPort: s.port.trimmingCharacters(in: .whitespaces))
            checks[s.id] = r.connected ? .ok(ms: Int(Date().timeIntervalSince(start) * 1000)) : .failed(r.failure)
        } catch {
            checks[s.id] = .failed(String(AppModel.describe(error).prefix(240)))
        }
    }

    /// `POST /api/cookbook/setup`: installs tmux + huggingface_hub and reports the platform.
    func setup(_ s: CookbookServerEntry) async {
        setupBusy.insert(s.id)
        defer { setupBusy.remove(s.id) }
        do {
            let r = try await client.cookbookSetup(host: s.host, sshPort: s.port)
            if let i = servers.firstIndex(where: { $0.id == s.id }), let p = r.platform, !p.isEmpty {
                servers[i].platform = p
                if p == "termux", !servers[i].modelDirs.contains("/data/data/com.termux/files/home/models") {
                    servers[i].modelDirs.append("/data/data/com.termux/files/home/models")
                }
            }
            note = r.ok == true ? ("Set up \(s.title)\(r.platform.map { " (\($0))" } ?? "").", false)
                : ("Setup failed: \(r.error ?? r.output ?? "unknown error")", true)
        } catch {
            note = ("Setup failed: \(AppModel.describe(error))", true)
        }
    }

    /// GET the Cookbook public key, generating one when there's none (or on demand).
    func loadKey(generate: Bool = false) async {
        keyBusy = true
        defer { keyBusy = false }
        do {
            var r = try await client.cookbookSSHKey(generate: generate)
            if !generate, (r.publicKey ?? "").isEmpty { r = try await client.cookbookSSHKey(generate: true) }
            if let err = r.error, r.ok == false { note = (err, true) }
            publicKey = (r.publicKey ?? "").isEmpty ? nil : r.publicKey
        } catch {
            note = ("SSH key: \(AppModel.describe(error))", true)
        }
    }
}

// MARK: - Screen

private struct SettingsScreen: View {
    @Bindable var store: CookbookSettingsModel
    @Environment(ThemeStore.self) private var theme

    var body: some View {
        let p = theme.palette
        ScrollView {
            VStack(alignment: .leading, spacing: 14) {
                Loadable(state: store.loaded, retry: { Task { await store.load() } }) { _ in
                    VStack(alignment: .leading, spacing: 14) {
                        tokenPanel
                        OdyPanel {
                            HStack {
                                SectionHeader("Servers")
                                Spacer()
                                if let note = store.note {
                                    Text(note.text).font(.ody(10)).foregroundStyle(note.error ? p.accent : p.muted).lineLimit(2)
                                }
                                OdyButton("+ Add") { store.add() }
                            }
                            ForEach($store.servers) { $entry in ServerCard(store: store, entry: $entry) }
                        }
                    }
                }
            }
            .padding(20)
        }
        .background(p.bg)
        .task(id: store.servers) {
            try? await Task.sleep(for: .milliseconds(600))
            if !Task.isCancelled { await store.autosave() }
        }
    }

    private var tokenPanel: some View {
        let p = theme.palette
        return OdyPanel {
            HStack(spacing: 6) {
                SectionHeader("HuggingFace token")
                if store.tokenConfigured {
                    Image(systemName: "checkmark.circle.fill").font(.system(size: 11)).foregroundStyle(p.accent)
                        .accessibilityLabel("Token stored")
                }
            }
            Text("Used for gated or private repos when downloading and serving. Stored encrypted on the server.")
                .font(.ody(11)).foregroundStyle(p.muted)
            HStack(spacing: 6) {
                OdyField(store.tokenConfigured ? "Stored (\(store.tokenMasked)) — enter a new token to replace" : "hf_…",
                         text: $store.tokenInput, secure: true)
                    .onSubmit { Task { await store.saveToken() } }
                OdyButton("Save", prominent: true) { Task { await store.saveToken() } }
                    .disabled(store.tokenInput.trimmingCharacters(in: .whitespaces).isEmpty)
            }
        }
    }
}

private struct ServerCard: View {
    let store: CookbookSettingsModel
    @Binding var entry: CookbookServerEntry
    @Environment(ThemeStore.self) private var theme
    @State private var showKey = false
    @State private var newDir = ""
    @State private var confirmDelete = false

    var body: some View {
        let p = theme.palette
        VStack(alignment: .leading, spacing: 10) {
            header
            HStack(spacing: 8) {
                labeled("Name") { OdyField(entry.local ? "Local" : "My GPU box", text: $entry.name) }
                labeled("Color") { colorMenu }.frame(width: 90)
            }
            if !entry.local {
                HStack(spacing: 8) {
                    labeled("Host (user@ip)") {
                        OdyField("user@192.168.1.20", text: $entry.host).onSubmit { Task { await store.test(entry) } }
                    }
                    labeled("SSH port") { OdyField("22", text: $entry.port) }.frame(width: 80)
                }
            }
            HStack(spacing: 8) {
                labeled("Env") {
                    Picker("", selection: $entry.env) {
                        Text("none").tag("none"); Text("venv").tag("venv"); Text("conda").tag("conda")
                    }
                    .pickerStyle(.segmented).labelsHidden().font(.ody(11))
                }
                .frame(width: 190)
                labeled(entry.env == "conda" ? "Conda env" : "Env path") {
                    OdyField(entry.env == "conda" ? "base or /opt/conda/envs/x" : "~/venv", text: $entry.envPath)
                }
            }
            modelDirs
            if showKey { keyPanel }
        }
        .padding(12)
        .background(p.tint(3), in: .rect(cornerRadius: 10))
        .overlay(RoundedRectangle(cornerRadius: 10).stroke(p.border.opacity(0.7)))
        .confirmationDialog("Delete \(entry.title)?", isPresented: $confirmDelete) {
            Button("Delete", role: .destructive) { Task { await store.delete(entry) } }
            Button("Cancel", role: .cancel) {}
        } message: {
            Text("Its tasks keep running; the server is only removed from the Cookbook.")
        }
    }

    private var header: some View {
        let p = theme.palette
        let check = store.checks[entry.id]
        let isDefault = store.defaultServer == entry.defaultKey
        return HStack(spacing: 8) {
            Button { Task { await store.test(entry) } } label: {
                Circle().fill(dotColor(check)).frame(width: 8, height: 8)
            }
            .buttonStyle(.plain)
            .help(entry.local ? "Local (this machine)" : entry.host.isEmpty ? "Enter user@host to test" : "Check connection")
            .accessibilityLabel("Connection status")
            if !entry.color.isEmpty {
                RoundedRectangle(cornerRadius: 2).fill(Color(hex: entry.color)).frame(width: 4, height: 14)
            }
            Text(entry.title).font(.ody(12, .semibold)).lineLimit(1)
            if !entry.platform.isEmpty {
                Text(entry.platform).font(.ody(9, .semibold)).foregroundStyle(p.muted)
                    .padding(.horizontal, 5).padding(.vertical, 1).background(p.tint(8), in: .capsule)
            }
            Text(status(check)).font(.ody(10)).foregroundStyle(checkIsFailure(check) ? p.accent : p.muted).lineLimit(1)
                .help(status(check))
            Spacer()
            if !entry.local {
                OdyButton("Check") { Task { await store.test(entry) } }.disabled(entry.host.isEmpty)
                OdyButton("Key") {
                    withAnimation(Motion.fast) { showKey.toggle() }
                    if showKey && store.publicKey == nil { Task { await store.loadKey() } }
                }
                .help("Set up SSH key access for this server")
                if store.setupBusy.contains(entry.id) {
                    ProgressView().controlSize(.small)
                } else {
                    OdyButton("Setup") { Task { await store.setup(entry) } }
                        .disabled(entry.host.isEmpty)
                        .help("Install tmux and huggingface_hub on the server and detect its platform")
                }
            }
            Button { Task { await store.setDefault(entry) } } label: {
                Text("default").font(.ody(10, isDefault ? .semibold : .regular))
                    .foregroundStyle(isDefault ? p.accent : p.muted)
                    .padding(.horizontal, 7).padding(.vertical, 3)
                    .background(isDefault ? p.accent.opacity(0.14) : p.tint(5), in: .capsule)
            }
            .buttonStyle(.plain)
            .help(isDefault ? "Default server" : "Make this the default server")
            .accessibilityAddTraits(isDefault ? .isSelected : [])
            if !entry.local {
                OdyIconButton(symbol: "trash", label: "Delete \(entry.title)") { confirmDelete = true }
            }
        }
    }

    private var colorMenu: some View {
        let p = theme.palette
        return Menu {
            ForEach(CookbookSettingsModel.colors, id: \.hex) { c in Button(c.name) { entry.color = c.hex } }
        } label: {
            HStack(spacing: 6) {
                if entry.color.isEmpty {
                    Text("Auto").font(.ody(11))
                } else {
                    RoundedRectangle(cornerRadius: 3).fill(Color(hex: entry.color)).frame(width: 14, height: 14)
                        .overlay(RoundedRectangle(cornerRadius: 3).stroke(p.border))
                    Text(CookbookSettingsModel.colors.first { $0.hex == entry.color }?.name ?? "Custom").font(.ody(11))
                }
                Spacer(minLength: 0)
                Image(systemName: "chevron.up.chevron.down").font(.system(size: 8, weight: .semibold))
            }
            .foregroundStyle(p.fg)
            .padding(.horizontal, 8).frame(height: 28)
            .background(p.tint(6), in: .rect(cornerRadius: 6))
            .overlay(RoundedRectangle(cornerRadius: 6).stroke(p.border))
        }
        .menuStyle(.button).buttonStyle(.plain).menuIndicator(.hidden)
        .accessibilityLabel("Server colour")
    }

    private var modelDirs: some View {
        let p = theme.palette
        return VStack(alignment: .leading, spacing: 6) {
            Text("Model directories").font(.ody(10, .semibold)).foregroundStyle(p.muted)
            FlowLayout(spacing: 6) {
                ForEach(entry.modelDirs, id: \.self) { dir in dirTag(dir) }
            }
            HStack(spacing: 6) {
                OdyField("/data/models", text: $newDir).onSubmit(addDir)
                OdyButton("+ Add") { addDir() }.disabled(newDir.trimmingCharacters(in: .whitespaces).isEmpty)
            }
            Text("The ↓ marks where downloads go; without one they land in the HuggingFace cache.")
                .font(.ody(10)).foregroundStyle(p.muted)
        }
    }

    private func dirTag(_ dir: String) -> some View {
        let p = theme.palette
        let target = entry.downloadDir == dir || (entry.downloadDir.isEmpty && dir == CookbookSettingsModel.hfCache)
        return HStack(spacing: 4) {
            Button {
                entry.downloadDir = dir == CookbookSettingsModel.hfCache ? "" : dir
                store.note = ("Downloads → \(entry.downloadDir.isEmpty ? "default HF cache" : dir)", false)
            } label: {
                Image(systemName: target ? "arrow.down.circle.fill" : "arrow.down.circle").font(.system(size: 11))
                    .foregroundStyle(target ? p.accent : p.muted)
            }
            .buttonStyle(.plain)
            .help(target ? "Download target" : "Download new models here")
            .accessibilityLabel(target ? "Download target" : "Use as download target")
            Text(dir).font(.ody(10)).lineLimit(1)
            if dir != CookbookSettingsModel.hfCache {
                Button {
                    entry.modelDirs.removeAll { $0 == dir }
                    if entry.downloadDir == dir { entry.downloadDir = "" }
                } label: {
                    Image(systemName: "xmark").font(.system(size: 8, weight: .bold)).foregroundStyle(p.muted)
                }
                .buttonStyle(.plain)
                .accessibilityLabel("Remove \(dir)")
            }
        }
        .padding(.horizontal, 7).padding(.vertical, 4)
        .background(target ? p.accent.opacity(0.1) : p.tint(6), in: .rect(cornerRadius: 6))
        .overlay(RoundedRectangle(cornerRadius: 6).stroke(target ? p.accent.opacity(0.4) : p.border.opacity(0.6)))
    }

    private func addDir() {
        let d = newDir.trimmingCharacters(in: .whitespaces)
        guard !d.isEmpty else { return }
        if !entry.modelDirs.contains(d) { entry.modelDirs.append(d) }
        newDir = ""
    }

    private var keyPanel: some View {
        let p = theme.palette
        let host = entry.host.trimmingCharacters(in: .whitespaces), port = entry.port.trimmingCharacters(in: .whitespaces)
        let valid = CookbookTools.validSSHHost(host) && (port.isEmpty || port.wholeMatch(of: /\d{1,5}/) != nil)
        let cmd = store.publicKey.map { CookbookTools.installKeyCommand(host: host, port: port, publicKey: $0) }
        return VStack(alignment: .leading, spacing: 6) {
            Text("Run this once in a terminal that can already reach the server; it adds the Cookbook's key to authorized_keys.")
                .font(.ody(10)).foregroundStyle(p.muted)
            HStack(spacing: 6) {
                OdyButton(store.keyBusy ? "Generating…" : (store.publicKey == nil ? "Generate key" : "Key ready")) {
                    Task { await store.loadKey(generate: true) }
                }
                .disabled(store.keyBusy)
                OdyButton("Copy command") {
                    if let cmd { Pasteboard.copy(cmd); store.note = ("SSH setup command copied", false) }
                }
                .disabled(cmd == nil || !valid)
            }
            Text(!valid ? "Enter the host as user@host (and a numeric port) to build the command."
                 : cmd ?? "Generate a key first.")
                .font(.ody(10)).foregroundStyle(valid ? p.fg.opacity(0.85) : p.accent)
                .textSelection(.enabled)
                .padding(8).frame(maxWidth: .infinity, alignment: .leading)
                .background(p.codeBg, in: .rect(cornerRadius: 6))
        }
    }

    private func labeled<C: View>(_ title: String, @ViewBuilder _ content: () -> C) -> some View {
        VStack(alignment: .leading, spacing: 3) {
            Text(title).font(.ody(10, .semibold)).foregroundStyle(theme.palette.muted)
            content()
        }
    }

    private func dotColor(_ c: CookbookSettingsModel.Check?) -> Color {
        let p = theme.palette
        if entry.local { return .green }
        return switch c {
        case .ok: .green
        case .failed: .red
        case .testing: p.accent.opacity(0.6)
        case nil: p.tint(25)
        }
    }

    private func checkIsFailure(_ c: CookbookSettingsModel.Check?) -> Bool { if case .failed = c { true } else { false } }

    private func status(_ c: CookbookSettingsModel.Check?) -> String {
        if entry.local { return "Local (this machine)" }
        return switch c {
        case .testing: "Checking…"
        case let .ok(ms): "Connected · \(ms) ms"
        case let .failed(msg): "Failed · \(msg)"
        case nil: ""
        }
    }
}
