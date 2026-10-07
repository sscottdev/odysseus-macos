import OdysseusKit
import SwiftUI

/// Settings (static/index.html #settings-modal): a searchable, grouped tab list on the
/// left and the selected pane on the right. Admin tabs show only for admins.
struct SettingsView: View {
    @Environment(ThemeStore.self) private var theme
    let model: AppModel
    @State private var store: SettingsStore

    init(model: AppModel) {
        self.model = model
        _store = State(initialValue: SettingsStore(model: model))
    }

    var body: some View {
        FeatureScreen(Feature.settings.title, symbol: Feature.settings.symbol) {
            HStack(spacing: 0) {
                SettingsSidebar(store: store)
                    .frame(width: 220)
                    .overlay(alignment: .trailing) { Rectangle().fill(theme.palette.border).frame(width: 1) }
                ScrollView {
                    pane
                        .frame(maxWidth: 760, alignment: .topLeading)
                        .padding(20)
                        .frame(maxWidth: .infinity, alignment: .topLeading)
                }
                .id(store.tab)
            }
        }
        .task { await store.load() }
    }

    @ViewBuilder private var pane: some View {
        if !store.loaded {
            ProgressView().controlSize(.small).frame(maxWidth: .infinity, minHeight: 200)
        } else if store.tab.adminOnly && !store.isAdmin {
            EmptyState(symbol: "lock", title: "Admin only", detail: "Ask an administrator to change these settings.")
        } else {
            switch store.tab {
            case .services: AddModelsPane(store: store)
            case .addedModels: AddedModelsPane(store: store)
            case .ai: AIDefaultsPane(store: store)
            case .search: SearchSettingsPane(store: store)
            case .integrations:
                VStack(alignment: .leading, spacing: 14) {
                    IntegrationsPane(store: store)
                    if store.isAdmin { VaultCard(store: store) }
                    CompanionPairingView(model: model)
                }
            case .email: EmailSettingsPane(store: store)
            case .reminders: RemindersPane(store: store)
            case .appearance: AppearancePane(store: store)
            case .shortcuts: ShortcutsPane(store: store)
            case .account: AccountPane(store: store)
            case .tools: AgentToolsPane(store: store)
            case .users: UsersPane(store: store)
            case .system: SystemPane(store: store)
            }
        }
    }
}

/// The left column: "Find settings…" search, then the tabs with group dividers
/// and the Admin label (web .settings-sidebar).
private struct SettingsSidebar: View {
    @Environment(ThemeStore.self) private var theme
    let store: SettingsStore
    @State private var query = ""
    @FocusState private var searchFocused: Bool

    var body: some View {
        let p = theme.palette
        let tabs = SettingsTab.allCases.filter { !$0.adminOnly || store.isAdmin }
        VStack(alignment: .leading, spacing: 2) {
            OdyField("Find settings…", text: $query)
                .focused($searchFocused)
                .onSubmit { if let first = results.first { open(first) } }
                .onExitCommand { query = "" }
                .padding(.bottom, 6)
            if !query.trimmingCharacters(in: .whitespaces).isEmpty {
                if results.isEmpty {
                    Text("No settings found").font(.ody(11)).foregroundStyle(p.muted).padding(8)
                } else {
                    ForEach(results) { tab in
                        OdyRow(action: { open(tab) }) {
                            Text(tab.label).font(.ody(12))
                            Spacer()
                            Text(tab.group).font(.ody(10)).foregroundStyle(p.muted)
                        }
                    }
                }
                Rectangle().fill(p.border).frame(height: 1).padding(.vertical, 6)
            }
            ScrollView {
                VStack(alignment: .leading, spacing: 2) {
                    ForEach(Array(tabs.enumerated()), id: \.element) { i, tab in
                        if i > 0, tabs[i - 1].group != tab.group {
                            Rectangle().fill(p.border).frame(height: 1).padding(.horizontal, 12).padding(.vertical, 6)
                            if tab.adminOnly { SectionHeader("Admin").padding(.horizontal, 10).padding(.bottom, 2) }
                        }
                        navItem(tab)
                    }
                }
            }
        }
        .padding(8)
    }

    private var results: [SettingsTab] { SettingsTab.search(query, isAdmin: store.isAdmin) }

    private func open(_ tab: SettingsTab) {
        store.tab = tab
        query = ""
    }

    private func navItem(_ tab: SettingsTab) -> some View {
        let p = theme.palette
        let active = store.tab == tab
        return Button { store.tab = tab } label: {
            HStack(spacing: 8) {
                Image(systemName: tab.symbol).font(.system(size: 12)).frame(width: 16)
                    .opacity(active ? 1 : 0.7)
                Text(tab.label).font(.ody(12))
                Spacer()
            }
            .padding(.horizontal, 10).padding(.vertical, 8)
            .foregroundStyle(active ? p.accent : p.fg.opacity(0.6))
            .background(active ? p.accent.opacity(0.12) : .clear, in: .rect(cornerRadius: 6))
            .contentShape(.rect)
        }
        .buttonStyle(.plain)
        .accessibilityLabel(tab.label)
        .accessibilityAddTraits(active ? .isSelected : [])
    }
}
