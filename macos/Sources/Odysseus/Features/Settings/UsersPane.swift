import OdysseusKit
import SwiftUI

/// Settings → Users (index.html USERS TAB, admin.js 25-399): open signup,
/// shared defaults, the user list with privileges, and Add User.
struct UsersPane: View {
    let store: SettingsStore
    @State private var users: LoadState<[AdminUser]> = .loading
    @State private var policy: AuthPolicy?

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            RegistrationCard(store: store)
            SettingsCard("Model Defaults") {
                ToggleRow(title: "Share defaults with users",
                          detail: "When on, users without a personal default inherit the global default model (only if those models are allowed for them).",
                          isOn: asyncBinding({ store.bool("share_defaults_with_users") ?? false },
                                             { await store.save(["share_defaults_with_users": .bool($0)]) }))
            }
            SettingsCard("Users") {
                Loadable(state: users, retry: { Task { await load() } }) { list in
                    VStack(alignment: .leading, spacing: 6) {
                        if list.isEmpty { Text("No users found").font(.ody(11)) }
                        ForEach(list) { UserRow(store: store, user: $0, reload: load) }
                    }
                }
                .frame(minHeight: 40)
            }
            AddUserCard(store: store, policy: policy, reload: load)
        }
        .task {
            await load()
            policy = try? await store.client.authPolicy()
        }
    }

    private func load() async {
        do { users = .loaded(try await store.client.adminUsers()) } catch { users = .failed(AppModel.describe(error)) }
    }
}

private struct RegistrationCard: View {
    let store: SettingsStore
    @State private var on: Bool?
    @State private var status = Status()

    var body: some View {
        SettingsCard("Registration") {
            ToggleRow(title: "Open signup", detail: "Allow anyone to create an account from the login page",
                      isOn: Binding(get: { on ?? store.status?.signupEnabled ?? false }, set: { v in
                          on = v
                          Task {
                              do { on = try await store.client.setOpenSignup(v); status = Status() }
                              catch { on = !v; status = .error(AppModel.describe(error)) }
                          }
                      }))
            StatusLine(status)
        }
    }
}

/// PRIV_LABELS (admin.js 25-33).
private let privLabels: [(key: String, label: String)] = [
    ("can_use_agent", "Agent mode"),
    ("can_use_browser", "Browser automation"),
    ("can_use_bash", "Shell / Python / Files"),
    ("can_use_documents", "Document editor"),
    ("can_use_research", "Deep research"),
    ("can_generate_images", "Image generation"),
    ("can_manage_memory", "Memory & skills"),
]

private struct UserRow: View {
    @Environment(ThemeStore.self) private var theme
    let store: SettingsStore
    let user: AdminUser
    let reload: () async -> Void
    @State private var expanded = false
    @State private var privs: [String: JSONValue] = [:]
    @State private var maxMessages = ""
    @State private var status = Status()

    var body: some View {
        let p = theme.palette
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 8) {
                Button { if !user.isAdmin { withAnimation(Motion.fast) { expanded.toggle() } } } label: {
                    HStack(spacing: 8) {
                        Text(String(user.username.prefix(1)).uppercased())
                            .font(.ody(12, .semibold)).foregroundStyle(p.accent)
                            .frame(width: 28, height: 28).background(p.accent.opacity(0.2), in: .circle)
                        VStack(alignment: .leading, spacing: 1) {
                            HStack(spacing: 6) {
                                Text(user.username).font(.ody(12, .semibold))
                                if user.isAdmin { Badge("Admin", accent: true) }
                            }
                            if !user.isAdmin {
                                Text("Click to manage privileges").font(.ody(10)).foregroundStyle(p.muted)
                            }
                        }
                        Spacer()
                    }
                    .contentShape(.rect)
                }
                .buttonStyle(.plain)
                OdyButton(user.isAdmin ? "Revoke admin" : "Make admin", action: toggleAdmin)
                OdyButton("Rename", action: rename)
                if !user.isAdmin {
                    OdyButton("Remove", action: remove)
                    Image(systemName: "chevron.down").font(.system(size: 10, weight: .semibold))
                        .rotationEffect(.degrees(expanded ? 180 : 0)).foregroundStyle(p.muted)
                }
            }
            StatusLine(status)
            if expanded && !user.isAdmin { privilegesPanel }
        }
        .padding(10)
        .background(p.tint(3), in: .rect(cornerRadius: 8))
        .overlay(RoundedRectangle(cornerRadius: 8).stroke(p.border.opacity(0.7)))
        .onAppear {
            privs = user.privileges ?? [:]
            maxMessages = String(privs["max_messages_per_day"]?.intValue ?? 0)
        }
    }

    private var privilegesPanel: some View {
        let p = theme.palette
        return VStack(alignment: .leading, spacing: 6) {
            Rectangle().fill(p.border).frame(height: 1)
            SectionHeader("Features")
            ForEach(privLabels, id: \.key) { item in
                Toggle(item.label, isOn: Binding(get: { privs[item.key]?.boolValue ?? false }, set: { v in
                    privs[item.key] = .bool(v)
                    setPriv([item.key: .bool(v)])
                }))
                .toggleStyle(.ody)
            }
            SectionHeader("Limits").padding(.top, 6)
            HStack {
                VStack(alignment: .leading, spacing: 1) {
                    Text("Daily message limit").font(.ody(12))
                    Text("0 = no limit").font(.ody(10)).foregroundStyle(p.muted)
                }
                Spacer()
                OdyField("0", text: $maxMessages).frame(width: 80)
                    .onSubmit { setPriv(["max_messages_per_day": .number(Double(Int(maxMessages) ?? 0))]) }
            }
            AllowedModels(store: store, privs: $privs, save: setPriv)
        }
    }

    private func setPriv(_ patch: [String: JSONValue]) {
        Task {
            do { try await store.client.setPrivileges(username: user.username, patch); status = Status() }
            catch { status = .error("Failed to update privilege: \(AppModel.describe(error))") }
        }
    }

    private func toggleAdmin() {
        let make = !user.isAdmin
        let msg = make
            ? "Grant admin rights to \"\(user.username)\"? They'll get full access to all settings and users — including the power to demote or remove other admins (you included)."
            : "Revoke admin rights from \"\(user.username)\"? They'll lose access to the admin panel."
        guard confirm(msg, button: make ? "Make admin" : "Revoke admin", destructive: !make) else { return }
        Task {
            do {
                let isSelf = try await store.client.setAdmin(user.username, make)
                if isSelf { await store.load() } else { await reload() }
            } catch { status = .error(AppModel.describe(error)) }
        }
    }

    private func rename() {
        guard let next = prompt("Rename \"\(user.username)\"", defaultValue: user.username,
                                placeholder: "New username", button: "Rename")?.trimmingCharacters(in: .whitespaces),
              !next.isEmpty, next != user.username else { return }
        Task {
            do {
                let isSelf = try await store.client.renameUser(user.username, to: next)
                if isSelf { await store.load() }
                await reload()
            } catch { status = .error(AppModel.describe(error)) }
        }
    }

    private func remove() {
        guard confirm("Remove user \"\(user.username)\"?", button: "Remove", destructive: true) else { return }
        Task {
            do { try await store.client.deleteUser(user.username); await reload() }
            catch { status = .error("Failed to delete user") }
        }
    }
}

/// Allowed-models checklist (admin.js _loadModelsForUser 246-330): all checked = no
/// restriction, none = block everything, some = allowlist.
private struct AllowedModels: View {
    @Environment(ThemeStore.self) private var theme
    let store: SettingsStore
    @Binding var privs: [String: JSONValue]
    let save: ([String: JSONValue]) -> Void

    private var all: [(mid: String, ep: String)] {
        store.endpoints.filter(\.online).flatMap { ep in ep.models.map { ($0, ep.name) } }
            .sorted { shortModel($0.mid).lowercased() < shortModel($1.mid).lowercased() }
    }

    private var restricted: Bool { privs["allowed_models_restricted"]?.boolValue ?? false }
    private var blockAll: Bool { privs["block_all_models"]?.boolValue ?? false }
    private var allowed: Set<String> { Set(privs["allowed_models"]?.arrayValue?.compactMap(\.stringValue) ?? []) }

    private func isChecked(_ mid: String) -> Bool { !blockAll && (!restricted || allowed.contains(mid)) }

    private var hint: String {
        if blockAll { return "No models allowed" }
        if !restricted { return "All models allowed (no restrictions)" }
        return allowed.isEmpty ? "No models allowed" : "\(allowed.count) model(s) allowed"
    }

    var body: some View {
        let p = theme.palette
        VStack(alignment: .leading, spacing: 4) {
            HStack {
                Text("Allowed models").font(.ody(12))
                Spacer()
                LinkButton("All") { apply(Set(all.map(\.mid))) }
                LinkButton("None") { apply([]) }
            }
            Text(hint).font(.ody(10)).foregroundStyle(p.muted)
            if all.isEmpty {
                Text("No models available").font(.ody(11)).foregroundStyle(p.muted)
            }
            ForEach(all, id: \.mid) { m in
                Toggle(isOn: Binding(get: { isChecked(m.mid) }, set: { on in
                    var checked = Set(all.map(\.mid).filter(isChecked))
                    if on { checked.insert(m.mid) } else { checked.remove(m.mid) }
                    apply(checked)
                })) {
                    HStack {
                        Text(shortModel(m.mid)).font(.ody(11))
                        Spacer()
                        Text(m.ep).font(.ody(10)).foregroundStyle(p.muted)
                    }
                }
                .toggleStyle(.checkbox)
            }
        }
    }

    private func apply(_ checked: Set<String>) {
        let value: [String]
        let isRestricted: Bool, isBlocked: Bool
        if checked.count == all.count {
            (value, isRestricted, isBlocked) = ([], false, false)
        } else if checked.isEmpty {
            (value, isRestricted, isBlocked) = ([], true, true)
        } else {
            (value, isRestricted, isBlocked) = (checked.sorted(), true, false)
        }
        let patch: [String: JSONValue] = ["allowed_models": .array(value.map(JSONValue.string)),
                                          "allowed_models_restricted": .bool(isRestricted),
                                          "block_all_models": .bool(isBlocked)]
        privs.merge(patch) { _, new in new }
        save(patch)
    }
}

private struct AddUserCard: View {
    let store: SettingsStore
    let policy: AuthPolicy?
    let reload: () async -> Void
    @State private var username = ""
    @State private var password = ""
    @State private var isAdmin = false
    @State private var busy = false
    @State private var status = Status()

    var body: some View {
        let minLength = policy?.passwordMinLength ?? 8
        SettingsCard("Add User") {
            HStack(spacing: 8) {
                OdyField("Username", text: $username)
                OdyField("Password (min \(minLength))", text: $password, secure: true)
                Toggle("Admin", isOn: $isAdmin).toggleStyle(.ody).fixedSize().help("Grant full admin access")
            }
            HStack {
                OdyButton("Add User", prominent: true) { add(minLength) }.disabled(busy)
                StatusLine(status)
                Spacer()
            }
        }
    }

    private func add(_ minLength: Int) {
        let name = username.trimmingCharacters(in: .whitespaces)
        if name.isEmpty { status = .error("Username required"); return }
        if password.count < minLength { status = .error("Password must be at least \(minLength) characters"); return }
        if (policy?.reservedUsernames ?? []).contains(name.lowercased()) { status = .error("This username is reserved"); return }
        busy = true
        Task {
            do {
                try await store.client.createUser(username: name, password: password, isAdmin: isAdmin)
                status = .ok("User created")
                username = ""; password = ""; isAdmin = false
                await reload()
            } catch { status = .error(AppModel.describe(error)) }
            busy = false
        }
    }
}
