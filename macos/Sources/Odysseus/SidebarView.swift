import OdysseusKit
import SwiftUI

/// Sidebar + chat, laid out like the web app's shell (.sidebar is 240px on --panel).
struct MainView: View {
    @Environment(ThemeStore.self) private var theme
    let model: AppModel

    var body: some View {
        HStack(spacing: 0) {
            SidebarView(model: model)
                .frame(width: 240)
                .background(theme.palette.panel)
                .overlay(alignment: .trailing) { Rectangle().fill(theme.palette.tint(11)).frame(width: 1) }
            model.feature.screen(model)
                .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
        .ignoresSafeArea()
    }
}

struct SidebarView: View {
    @Environment(ThemeStore.self) private var theme
    let model: AppModel
    @AppStorage("sidebarToolsOpen") private var toolsOpen = true
    @State private var renaming: SessionSummary?
    @State private var newName = ""

    var body: some View {
        let p = theme.palette
        VStack(alignment: .leading, spacing: 2) {
            // Traffic lights sit top-left over the sidebar, as the hamburger does on the web.
            HStack {
                Spacer()
                Text("Odysseus").font(.ody(17, .semibold)).foregroundStyle(p.brandColor)
            }
            .padding(.horizontal, 16).frame(height: 52)

            NavRow(title: "New Chat", symbol: "plus") { model.newChat() }
                .keyboardShortcut("n")
            NavRow(feature: .search, model: model)
            NavRow(feature: .email, model: model)

            Button { withAnimation(Motion.fast) { toolsOpen.toggle() } } label: {
                HStack(spacing: 10) {
                    Image(systemName: "wrench.and.screwdriver").font(.system(size: 12, weight: .medium))
                        .foregroundStyle(p.accent).frame(width: 16)
                    Text("Tools").font(.ody(11, .medium))
                    Spacer()
                    Image(systemName: "chevron.down").font(.system(size: 9, weight: .semibold))
                        .rotationEffect(.degrees(toolsOpen ? 0 : -90)).foregroundStyle(p.muted)
                }
                .padding(.horizontal, 16).padding(.vertical, 7).contentShape(.rect)
            }
            .buttonStyle(.plain)
            .accessibilityLabel(toolsOpen ? "Collapse tools" : "Expand tools")
            if toolsOpen {
                ForEach(Feature.tools) { NavRow(feature: $0, model: model).padding(.leading, 4) }
            }

            Text("CHATS")
                .font(.ody(10, .semibold)).tracking(0.5)
                .foregroundStyle(p.muted)
                .padding(.horizontal, 16).padding(.top, 14).padding(.bottom, 4)

            ScrollView {
                LazyVStack(spacing: 1) {
                    ForEach(model.sessions) { session in
                        SessionRow(session: session, selected: model.feature == .chat && session.id == model.selectedSessionID) {
                            Task { await model.open(session.id) }
                        }
                        .contextMenu {
                            Button("Rename…") { newName = session.name ?? ""; renaming = session }
                            Button("Delete", role: .destructive) { Task { await model.delete(session.id) } }
                        }
                    }
                }
                .padding(.horizontal, 8)
            }

            UserFooter(model: model)
        }
        .alert("Rename chat", isPresented: Binding(get: { renaming != nil }, set: { if !$0 { renaming = nil } })) {
            TextField("Name", text: $newName)
            Button("Rename") { if let s = renaming { Task { await model.rename(s.id, to: newName) } } }
            Button("Cancel", role: .cancel) {}
        }
    }
}

/// Web: sidebar nav items — accent icon, 11px Fira Code label, fg-tinted hover.
struct NavRow: View {
    @Environment(ThemeStore.self) private var theme
    let title: String
    let symbol: String
    var selected = false
    let action: () -> Void
    @State private var hover = false

    init(title: String, symbol: String, selected: Bool = false, action: @escaping () -> Void) {
        self.title = title
        self.symbol = symbol
        self.selected = selected
        self.action = action
    }

    init(feature: Feature, model: AppModel) {
        self.init(title: feature.title, symbol: feature.symbol, selected: model.feature == feature) {
            model.feature = feature
        }
    }

    var body: some View {
        let p = theme.palette
        Button(action: action) {
            HStack(spacing: 10) {
                Image(systemName: symbol).font(.system(size: 12, weight: .medium)).foregroundStyle(p.accent)
                    .frame(width: 16)
                Text(title).font(.ody(11, .medium))
                Spacer()
            }
            .padding(.horizontal, 10).padding(.vertical, 7)
            .background(selected ? p.tint(10) : (hover ? p.tint(6) : .clear), in: .rect(cornerRadius: 6))
            .contentShape(.rect)
        }
        .buttonStyle(.plain)
        .accessibilityLabel(title)
        .padding(.horizontal, 6)
        .onHover { hover = $0 }
    }
}

struct SessionRow: View {
    @Environment(ThemeStore.self) private var theme
    let session: SessionSummary
    let selected: Bool
    let action: () -> Void
    @State private var hover = false

    var body: some View {
        let p = theme.palette
        Button(action: action) {
            Text(session.name?.isEmpty == false ? session.name! : "New chat")
                .font(.ody(11))
                .lineLimit(1)
                .foregroundStyle(selected ? p.fg : p.fg.opacity(0.8))
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(.horizontal, 10).padding(.vertical, 6)
                .background(selected ? p.tint(10) : (hover ? p.tint(5) : .clear), in: .rect(cornerRadius: 6))
                .contentShape(.rect)
        }
        .buttonStyle(.plain)
        .onHover { hover = $0 }
    }
}

/// Bottom of the sidebar: avatar, name, and the settings gear (themes for now).
struct UserFooter: View {
    @Environment(ThemeStore.self) private var theme
    let model: AppModel

    var body: some View {
        let p = theme.palette
        HStack(spacing: 10) {
            Circle().fill(p.tint(12)).frame(width: 24, height: 24)
                .overlay(Text(String((model.username ?? "U").prefix(1)).uppercased()).font(.ody(10, .semibold)))
            Text(model.username ?? "User").font(.ody(11)).lineLimit(1)
            Spacer()
            OdyIconButton(symbol: "gearshape", label: "Settings") { model.feature = .settings }
        }
        .padding(.horizontal, 18).padding(.vertical, 14)
    }
}
