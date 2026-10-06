import AppKit
import OdysseusKit
import SwiftUI

/// Sidebar + the open area, laid out like the web shell: a resizable sidebar on --panel
/// (init.js resize, 200–500px), a 48px icon rail when minimised, or nothing (sidebar-layout.js).
struct MainView: View {
    @Environment(ThemeStore.self) private var theme
    let model: AppModel
    private var store = SessionsStore.shared
    @State private var dragStart: Double?

    init(model: AppModel) { self.model = model }

    var body: some View {
        let p = theme.palette
        HStack(spacing: 0) {
            switch store.layout {
            case .full:
                SidebarView(model: model)
                    .frame(width: store.width)
                    .background(p.panel)
                    .themeZone(["panel", "sidebarBg", "border"])
                    .overlay(alignment: .trailing) { resizeHandle }
            case .mini:
                SidebarRail(model: model)
                    .frame(width: 48)
                    .background(p.panel)
                    .overlay(alignment: .trailing) { Rectangle().fill(p.tint(11)).frame(width: 1) }
            case .off:
                EmptyView()
            }
            model.feature.screen(model)
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .overlay(alignment: .topLeading) {
                    if store.layout == .off {
                        OdyIconButton(symbol: "sidebar.left", label: "Show sidebar") { store.layout = .full }
                            .padding(.leading, 78).padding(.top, 12)
                    }
                }
        }
        .ignoresSafeArea()
        .animation(Motion.fast, value: store.layout)
        .sheet(isPresented: Binding(get: { store.showArchive }, set: { store.showArchive = $0 })) {
            ArchiveView(model: model)
        }
        .onChange(of: model.selectedSessionID) { old, new in
            // A chat created while incognito is hidden server-side; delete it once left.
            if old == nil, let new, model.incognito { store.markIncognito(new) }
            Task { await store.purgeIncognito(keeping: new, model: model) }
            NotificationCenterStore.shared.markRead(new)
        }
        .onChange(of: model.feature, initial: true) { old, new in
            AppServices.shared.seen(new)
            if old == .settings, new != .settings {
                Task {
                    await Shortcuts.shared.load(model.client)
                    await AppServices.shared.refreshFeatures()
                }
            }
        }
        .onChange(of: model.selectedSessionID) { _, new in
            // A fresh chat starts on the default model (sessions.js `_getPreferredDefaultChat`).
            if new == nil { Task { await model.applyDefaultChatModel() } }
        }
        .sheet(isPresented: Binding(get: { Shortcuts.shared.showSheet }, set: { Shortcuts.shared.showSheet = $0 })) {
            ShortcutsSheet()
        }
        .sheet(isPresented: Binding(get: { Onboarding.shared.showing }, set: { if !$0 { Onboarding.shared.finish() } })) {
            WelcomeSheet()
        }
        .task {
            NotificationCenterStore.shared.start(model: model)
            AppServices.shared.start(model: model)
            Task {
                await CustomFonts.shared.load(model.client)
                theme.fontsChanged()
            }
            Onboarding.shared.showIfFirstRun()
            await Shortcuts.shared.load(model.client)
        }
    }

    /// Web .sidebar-resize-handle: drag the edge; below 150px collapses to the rail.
    private var resizeHandle: some View {
        Rectangle().fill(theme.palette.tint(11)).frame(width: 1)
            .padding(.horizontal, 2).contentShape(.rect)
            .onHover { $0 ? NSCursor.resizeLeftRight.push() : NSCursor.pop() }
            .gesture(DragGesture(minimumDistance: 1, coordinateSpace: .global)
                .onChanged { g in
                    let start = dragStart ?? store.width
                    dragStart = start
                    let w = start + g.translation.width
                    if w < 150 { dragStart = nil; store.layout = .mini; NSCursor.pop() } else { store.width = SessionsStore.clamp(w) }
                }
                .onEnded { _ in dragStart = nil })
            .accessibilityLabel("Resize sidebar")
    }
}

struct SidebarView: View {
    @Environment(ThemeStore.self) private var theme
    let model: AppModel
    @AppStorage("sidebarToolsOpen") private var toolsOpen = true
    @AppStorage(UIVisibility.key) private var visData: Data = Data()
    private var store = SessionsStore.shared

    init(model: AppModel) { self.model = model }

    var body: some View {
        let p = theme.palette
        let vis = Self.visibility(visData)
        VStack(alignment: .leading, spacing: 2) {
            // Traffic lights sit top-left over the sidebar, as the hamburger does on the web.
            HStack(spacing: 6) {
                Spacer()
                if vis("sidebar-brand") {
                    Text("Odysseus").font(.ody(17, .semibold)).foregroundStyle(p.brandColor)
                }
                OdyIconButton(symbol: "sidebar.left", label: "Collapse sidebar") { store.toggleSidebar() }
            }
            .padding(.leading, 16).padding(.trailing, 10).frame(height: 52)

            if vis("sidebar-new-chat") {
                NavRow(title: model.incognito ? "New Incognito Chat" : "New Chat",
                       symbol: model.incognito ? "eye.slash" : "plus") { model.newChat() }
                    .overlay(alignment: .trailing) {
                        if vis("incognito-btn") {
                            OdyIconButton(symbol: model.incognito ? "eye.slash.fill" : "eye.slash",
                                          label: model.incognito ? "Turn off incognito" : "Incognito chat (no history, no memory)",
                                          tinted: model.incognito) { model.toggleIncognito() }
                                .padding(.trailing, 10)
                        }
                    }
            }
            if vis("sidebar-search") { NavRow(feature: .search, model: model) }
            if vis("email-section") { NavRow(feature: .email, model: model) }

            let tools = Feature.tools.filter { vis($0.visibilityKey) && $0.enabled(model) }
            if vis("tools-section"), !tools.isEmpty {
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
                    ForEach(tools) { NavRow(feature: $0, model: model).padding(.leading, 4) }
                }
            }

            if vis("sessions-section") {
                SessionListView(model: model)
            } else {
                Spacer()
            }

            if vis("user-bar") || vis("sidebar-settings-btn") {
                UserFooter(model: model, showUser: vis("user-bar"), showSettings: vis("sidebar-settings-btn"))
            }
        }
    }

    /// Settings → Appearance toggles (ui_visibility.js `resolveVisibility`): hiding Tools hides every tool.
    static func visibility(_ data: Data) -> (String) -> Bool {
        let map = (try? JSONDecoder().decode([String: Bool].self, from: data)) ?? [:]
        return { key in
            if key.hasPrefix("tool-"), !UIVisibility.isVisible("tools-section", in: map) { return false }
            return UIVisibility.isVisible(key, in: map)
        }
    }
}

extension Feature {
    /// Admin feature flags hide whole areas (app.js:1501-1506): Deep Research and Gallery.
    @MainActor func enabled(_ model: AppModel) -> Bool {
        switch self {
        case .research: model.featureOn("deep_research")
        case .gallery: model.featureOn("gallery")
        default: true
        }
    }

    /// The web's UI_VIS_MAP key for this area's sidebar button.
    var visibilityKey: String {
        switch self {
        case .brain: "tool-memory"
        case .search: "sidebar-search"
        case .email: "email-section"
        case .chat, .settings: "sidebar-\(rawValue)"
        default: "tool-\(rawValue)"
        }
    }
}

/// The collapsed sidebar: a 48px column of launchers (web #icon-rail).
struct SidebarRail: View {
    @Environment(ThemeStore.self) private var theme
    let model: AppModel
    @AppStorage(UIVisibility.key) private var visData: Data = Data()

    var body: some View {
        let vis = SidebarView.visibility(visData)
        VStack(spacing: 6) {
            Spacer().frame(height: 40)  // traffic lights
            OdyIconButton(symbol: "sidebar.left", label: "Expand sidebar") { SessionsStore.shared.layout = .full }
            OdyIconButton(symbol: "plus", label: "New chat", tinted: true) { model.newChat() }
            ForEach([Feature.search, .email] + Feature.tools) { f in
                if vis(f.visibilityKey), f.enabled(model), f != .library || model.featureOn("document_editor") {
                    OdyIconButton(symbol: f.symbol, label: f.title, tinted: model.feature == f) { model.feature = f }
                        .overlay(alignment: .topTrailing) { NavBadge.view(for: f).offset(x: 2, y: -2) }
                }
            }
            Spacer()
            OdyIconButton(symbol: "gearshape", label: "Settings") { model.feature = .settings }
                .padding(.bottom, 14)
        }
        .frame(maxWidth: .infinity)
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

    var feature: Feature?

    init(feature: Feature, model: AppModel) {
        self.init(title: feature.title, symbol: feature.symbol, selected: model.feature == feature) {
            model.feature = feature
        }
        self.feature = feature
    }

    var body: some View {
        let p = theme.palette
        Button(action: action) {
            HStack(spacing: 10) {
                Image(systemName: symbol).font(.system(size: 12, weight: .medium)).foregroundStyle(p.accent)
                    .frame(width: 16)
                Text(title).font(.ody(11, .medium))
                Spacer()
                if let feature { NavBadge.view(for: feature) }
            }
            .padding(.horizontal, 10).padding(.vertical, 7 * p.spacing)
            .background(selected ? p.tint(10) : (hover ? p.tint(6) : .clear), in: .rect(cornerRadius: 6))
            .contentShape(.rect)
        }
        .buttonStyle(.plain)
        .accessibilityLabel(title)
        .padding(.horizontal, 6)
        .onHover { hover = $0 }
    }
}

/// Bottom of the sidebar: avatar, name, and the settings gear.
struct UserFooter: View {
    @Environment(ThemeStore.self) private var theme
    let model: AppModel
    var showUser = true
    var showSettings = true

    var body: some View {
        let p = theme.palette
        HStack(spacing: 10) {
            if showUser {
                Circle().fill(p.tint(12)).frame(width: 24, height: 24)
                    .overlay(Text(String((model.username ?? "U").prefix(1)).uppercased()).font(.ody(10, .semibold)))
                    .accessibilityHidden(true)
                Text(model.username ?? "User").font(.ody(11)).lineLimit(1)
            }
            Spacer()
            if showSettings {
                OdyIconButton(symbol: "gearshape", label: "Settings") { model.feature = .settings }
            }
        }
        .padding(.horizontal, 18).padding(.vertical, 14)
    }
}

/// Sidebar badges from AppServices (web: #email-unread-dot, .cal-badge, .tool-notes-dot,
/// #cookbook-notif-dot, .research-sb-running / .research-badge, .task-*-pending).
struct NavBadge: View {
    @Environment(ThemeStore.self) private var theme
    enum Kind: Equatable { case dot(AppServices.Level), ok, error, count(Int), running(String) }
    let kind: Kind
    let help: String

    @MainActor static func kind(for f: Feature) -> (Kind, String)? {
        let s = AppServices.shared
        switch f {
        case .email: return s.email.map { (.dot($0), "New email") }
        case .calendar: return s.eventsToday > 0 ? (.dot(.normal), "\(s.eventsToday) event\(s.eventsToday == 1 ? "" : "s") today") : nil
        case .notes: return s.notesFired > 0 ? (.count(s.notesFired), "\(s.notesFired) reminder\(s.notesFired == 1 ? "" : "s") due") : nil
        case .cookbook:
            switch s.cookbook {
            case .none: return nil
            case .active: return (.ok, "Cookbook activity")
            case .error: return (.error, "A Cookbook task failed")
            }
        case .research:
            if s.researchRunning > 0 { return (.running(s.researchRound.map { "R\($0)" } ?? ""), "\(s.researchRunning) research running") }
            return s.researchDone ? (.dot(.normal), "Research finished") : nil
        case .tasks:
            switch s.tasks {
            case .none: return nil
            case .active: return (.ok, "A task finished")
            case .error: return (.error, "A task failed")
            }
        default: return nil
        }
    }

    @MainActor @ViewBuilder static func view(for f: Feature) -> some View {
        if let k = kind(for: f) { NavBadge(kind: k.0, help: k.1) }
    }

    var body: some View {
        let p = theme.palette
        Group {
            switch kind {
            case let .dot(level):
                Circle().fill(level == .alert ? Color.red : level == .warn ? Color.orange : p.accent).frame(width: 6, height: 6)
            case .ok: Circle().fill(Color.green).frame(width: 6, height: 6)
            case .error: Circle().fill(Color.red).frame(width: 6, height: 6)
            case let .count(n):
                Text(n > 99 ? "99+" : "\(n)").font(.ody(9, .bold)).foregroundStyle(.white)
                    .padding(.horizontal, 4).frame(minWidth: 14, minHeight: 14)
                    .background(Color.red, in: .capsule)
            case let .running(label):
                HStack(spacing: 3) {
                    if !label.isEmpty { Text(label).font(.ody(9, .semibold)).foregroundStyle(p.muted) }
                    Image(systemName: "circle.fill").font(.system(size: 6)).foregroundStyle(p.accent).symbolEffect(.pulse)
                }
            }
        }
        .help(help)
        .accessibilityLabel(help)
    }
}
