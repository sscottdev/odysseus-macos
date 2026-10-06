import AppKit
import OdysseusKit
import SwiftUI

/// Settings → Integrations (static/js/settings.js:3430-5574, initUnifiedIntegrations):
/// one list of every external connection (API services, CalDAV, contacts, email
/// accounts, MCP servers, Codex/Claude agent tokens) with a per-type form below it.
struct IntegrationsPane: View {
    @Environment(ThemeStore.self) private var theme
    let store: SettingsStore
    @State private var items: [IntegrationItem] = []
    @State private var loaded = false
    @State private var form: IntegrationFormKind?
    @State private var notice = ""

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            SettingsCard("Integrations", subtitle: "All external service connections in one place.") {
                if !notice.isEmpty { noticeBanner }
                if !loaded {
                    ProgressView().controlSize(.small).frame(maxWidth: .infinity)
                } else if items.isEmpty {
                    Text("No integrations configured").font(.ody(12)).foregroundStyle(theme.palette.muted)
                        .frame(maxWidth: .infinity).padding(12)
                } else {
                    VStack(spacing: 6) { ForEach(items) { row($0) } }
                }
                if form == nil {
                    HStack { Spacer(); addMenu }
                }
            }
            if let form { formView(form).id(form) }
        }
        .task { await reload() }
    }

    // MARK: List (settings.js:3459-3610)

    private func reload() async {
        items = await IntegrationItem.fetchAll(store.client)
        loaded = true
    }

    /// Reload the list and tell other panes (Reminders) integrations changed.
    private func changed() async {
        await reload()
        store.integrationsVersion += 1
    }

    private var noticeBanner: some View {
        let p = theme.palette
        return HStack(spacing: 8) {
            Text(notice).font(.ody(11)).frame(maxWidth: .infinity, alignment: .leading)
            OdyButton("Email settings") { store.tab = .email }
        }
        .padding(.horizontal, 10).padding(.vertical, 8)
        .background(p.accent.opacity(0.08), in: .rect(cornerRadius: 6))
        .overlay(RoundedRectangle(cornerRadius: 6).stroke(p.accent.opacity(0.35)))
    }

    private func row(_ item: IntegrationItem) -> some View {
        let p = theme.palette
        let active = form == item.formKind
        return HStack(spacing: 10) {
            Image(systemName: item.type.symbol).font(.system(size: 13)).foregroundStyle(p.accent).frame(width: 16)
            VStack(alignment: .leading, spacing: 2) {
                HStack(spacing: 6) {
                    Text(item.name).font(.ody(12, .semibold)).lineLimit(1)
                    Badge(item.type.label, accent: true)
                }
                if !item.detail.isEmpty {
                    Text(item.detail).font(.ody(11)).foregroundStyle(p.muted).lineLimit(1).truncationMode(.middle)
                }
            }
            Spacer(minLength: 8)
            Circle().fill(item.enabled ? p.accent : p.fg.opacity(0.3)).frame(width: 8, height: 8)
                .help(item.enabled ? "Active" : "Disabled")
                .accessibilityLabel(item.enabled ? "Active" : "Disabled")
            OdyIconButton(symbol: "trash", label: "Remove \(item.name)") { remove(item) }
        }
        .padding(.horizontal, 10).padding(.vertical, 8)
        .background(p.tint(active ? 6 : 3), in: .rect(cornerRadius: 8))
        .overlay(RoundedRectangle(cornerRadius: 8).stroke(active ? p.accent : p.border))
        .contentShape(.rect)
        .onTapGesture { form = item.formKind }
        .help("Click to edit")
        .accessibilityElement(children: .contain)
        .accessibilityLabel("Edit \(item.name)")
        .accessibilityAction { form = item.formKind }
    }

    private func remove(_ item: IntegrationItem) {
        guard confirm("Remove \"\(item.name)\"?", button: "Remove", destructive: true) else { return }
        Task {
            let c = store.client
            switch item.type {
            case .api: try? await c.deleteIntegration(id: item.id)
            case .caldav: try? await c.deleteCalDAVAccount(id: item.id)
            case .contacts: try? await c.clearContacts()
            case .carddav: try? await c.setContactsConfig(url: "", username: "", password: "")
            case .email: try? await c.deleteEmailAccount(id: item.id)
            case .mcp: try? await c.deleteMCPServer(id: item.id)
            case .codex, .claude: try? await c.deleteAPIToken(id: item.id)
            }
            form = nil
            await changed()
        }
    }

    // MARK: Add menu (settings.js:5512-5571)

    private var addMenu: some View {
        let p = theme.palette
        let options: [(IntegrationType, String)] = [
            (.api, "API Service"), (.caldav, "CalDAV Calendar"), (.claude, "Claude Agent"), (.codex, "Codex Agent"),
            (.carddav, "Contacts (CardDAV)"), (.contacts, "Contacts Import"), (.email, "Email (IMAP/SMTP)"),
            (.mcp, "MCP Tool Server"),
        ]
        return Menu {
            ForEach(options, id: \.0) { type, label in
                Button { form = type.newForm } label: { Label(label, systemImage: type.symbol) }
            }
        } label: {
            HStack(spacing: 6) {
                Image(systemName: "plus").font(.system(size: 11, weight: .semibold))
                Text("Add Integration").font(.ody(12, .semibold))
            }
            .padding(.horizontal, 12).padding(.vertical, 6)
            .foregroundStyle(p.accent)
            .background(p.accent.opacity(0.15), in: .rect(cornerRadius: 6))
            .overlay(RoundedRectangle(cornerRadius: 6).stroke(p.accent.opacity(0.6)))
        }
        .menuStyle(.button).buttonStyle(.plain).menuIndicator(.hidden).fixedSize()
    }

    // MARK: Forms

    @ViewBuilder private func formView(_ kind: IntegrationFormKind) -> some View {
        let close = { form = nil }
        let changed: () async -> Void = { await self.changed() }
        switch kind {
        case let .api(id): APIIntegrationForm(store: store, editID: id, close: close, changed: changed)
        case let .caldav(id): CalDAVForm(store: store, editID: id, close: close, changed: changed)
        case .carddav: CardDAVForm(store: store, close: close, changed: changed)
        case let .email(id):
            EmailAccountForm(store: store, editID: id, close: close, changed: changed) { notice = $0 }
        case let .mcp(id):
            if let id { MCPServerView(store: store, serverID: id, close: close, changed: changed) }
            else { MCPAddForm(store: store, close: close, changed: changed) }
        case let .agent(kind, id): AgentTokenForm(store: store, kind: kind, editID: id, close: close, changed: changed)
        }
    }
}

// MARK: - Model

enum IntegrationType: String, Hashable {
    case api, caldav, contacts, carddav, email, mcp, codex, claude

    var label: String {
        switch self {
        case .api: "API"
        case .caldav: "CalDAV"
        case .contacts: "Contacts"
        case .carddav: "CardDAV"
        case .email: "Email"
        case .mcp: "MCP"
        case .codex: "Codex"
        case .claude: "Claude"
        }
    }

    var symbol: String {
        switch self {
        case .api: "link"
        case .caldav: "calendar"
        case .contacts, .carddav: "person.crop.circle"
        case .email: "envelope"
        case .mcp: "square.stack.3d.up"
        case .codex: "chevron.left.forwardslash.chevron.right"
        case .claude: "sparkle"
        }
    }

    var newForm: IntegrationFormKind {
        switch self {
        case .api: .api(nil)
        case .caldav: .caldav(nil)
        case .contacts, .carddav: .carddav
        case .email: .email(nil)
        case .mcp: .mcp(nil)
        case .codex: .agent(.codex, nil)
        case .claude: .agent(.claude, nil)
        }
    }
}

enum IntegrationFormKind: Hashable {
    case api(String?), caldav(String?), carddav, email(String?), mcp(String?), agent(AgentKind, String?)
}

struct IntegrationItem: Identifiable {
    var type: IntegrationType
    var itemID: String
    var name: String
    var detail: String
    var enabled: Bool

    var id: String { "\(type.rawValue):\(itemID)" }

    var formKind: IntegrationFormKind {
        switch type {
        case .api: .api(itemID)
        case .caldav: .caldav(itemID)
        case .contacts, .carddav: .carddav
        case .email: .email(itemID)
        case .mcp: .mcp(itemID)
        case .codex: .agent(.codex, itemID)
        case .claude: .agent(.claude, itemID)
        }
    }

    /// fetchAll (settings.js:3459): every source in parallel; a failed source (403 for
    /// non-admins, missing service) just contributes nothing.
    static func fetchAll(_ c: OdysseusClient) async -> [IntegrationItem] {
        async let api = try? c.integrations()
        async let cal = try? c.caldavAccounts()
        async let card = try? c.contactsConfig()
        async let contacts = try? c.contacts()
        async let email = try? c.emailAccounts()
        async let mcp = try? c.mcpServers()
        async let tokens = try? c.apiTokens()

        var out: [IntegrationItem] = []
        for i in await api ?? [] {
            out.append(.init(type: .api, itemID: i.id, name: i.name ?? "Unnamed", detail: i.baseUrl ?? "",
                             enabled: i.enabled != false))
        }
        for a in await cal ?? [] {
            out.append(.init(type: .caldav, itemID: a.id, name: a.label.isEmpty ? "Calendar (CalDAV)" : a.label,
                             detail: a.url, enabled: true))
        }
        let count = await contacts?.count ?? 0
        if count > 0 {
            out.append(.init(type: .contacts, itemID: "__contacts__", name: "Contacts Import",
                             detail: "\(count) contact\(count == 1 ? "" : "s")", enabled: true))
        }
        if let url = await card?.url, !url.isEmpty {
            out.append(.init(type: .carddav, itemID: "__carddav__", name: "Contacts (CardDAV)", detail: url, enabled: true))
        }
        for a in await email ?? [] {
            let detail = [a.fromAddress.isEmpty ? a.imapUser : a.fromAddress, a.imapHost].filter { !$0.isEmpty }
                .joined(separator: " — ")
            out.append(.init(type: .email, itemID: a.id, name: a.name + (a.isDefault ? " (default)" : ""),
                             detail: detail, enabled: a.enabled))
        }
        for s in await mcp ?? [] {
            let detail = s.needsOauth == true ? "needs auth"
                : s.status == "connected" ? "\(s.enabledToolCount ?? 0)/\(s.toolCount ?? 0) tools"
                : s.status == "error" ? "error" : "disconnected"
            out.append(.init(type: .mcp, itemID: s.id, name: s.name, detail: detail, enabled: s.isEnabled))
        }
        for t in await tokens ?? [] {
            guard let kind = AgentKind.forToken(t) else { continue }
            let scopes = t.scopes.isEmpty ? "chat" : t.scopes.joined(separator: ", ")
            out.append(.init(type: kind == .claude ? .claude : .codex, itemID: t.id,
                             name: t.name.isEmpty ? kind.config.defaultName : t.name,
                             detail: "\(t.tokenPrefix)... - \(scopes)", enabled: true))
        }
        return out
    }
}
