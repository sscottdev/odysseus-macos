import OdysseusKit
import SwiftUI

/// The sidebar's Chats section (web #sessions-section, sessions.js `_renderSessionListImpl`):
/// sort picker, favourites, date buckets or folders, drag-sort, bulk select, show more.
struct SessionListView: View {
    @Environment(ThemeStore.self) private var theme
    let model: AppModel
    private var store = SessionsStore.shared
    @State private var prompt: Prompt?
    @State private var text = ""
    @State private var confirmDelete: (title: String, ids: [String])?
    @State private var manage = false
    @FocusState private var listFocused: Bool

    init(model: AppModel) { self.model = model }

    /// Text prompts the web shows with `styledPrompt`.
    enum Prompt: Identifiable {
        case renameSession(SessionSummary), newFolder([String]), renameFolder(String)
        var id: String {
            switch self {
            case let .renameSession(s): "rs:\(s.id)"
            case let .newFolder(ids): "nf:\(ids.joined())"
            case let .renameFolder(n): "rf:\(n)"
            }
        }
        var title: String {
            switch self {
            case .renameSession: "Rename chat"
            case .newFolder: "New folder"
            case .renameFolder: "Rename folder"
            }
        }
    }

    private var visible: [SessionSummary] {
        SessionsStore.ordered(model.sessions.filter { $0.folder != "Assistant" }, by: store.order)
    }

    var body: some View {
        let collapsed = store.collapsedSections["sessions-section"] == true
        VStack(spacing: 0) {
            header(collapsed: collapsed)
            if !collapsed {
                ScrollViewReader { proxy in
                    ScrollView {
                        LazyVStack(spacing: 1) {
                            if store.sort == .group { grouped } else { flat }
                        }
                        .padding(.horizontal, 8).padding(.bottom, 6)
                    }
                    // sessions.js `_onSessionListKeydown`: ↑/↓ open the previous/next chat,
                    // Return opens, Delete/Backspace deletes after confirming.
                    .focusable()
                    .focusEffectDisabled()
                    .focused($listFocused)
                    .onKeyPress(.upArrow) { step(-1, proxy) }
                    .onKeyPress(.downArrow) { step(1, proxy) }
                    .onKeyPress(.return) {
                        guard let id = model.selectedSessionID else { return .ignored }
                        Task { await model.open(id) }
                        return .handled
                    }
                    .onKeyPress(.delete) { deleteSelected() }
                    .onKeyPress(.deleteForward) { deleteSelected() }
                }
                if store.selecting { bulkBar }
            } else {
                Spacer()
            }
        }
        .alert(prompt?.title ?? "", isPresented: Binding(get: { prompt != nil }, set: { if !$0 { prompt = nil } }),
               presenting: prompt) { p in
            TextField(p.title, text: $text)
            Button(confirmTitle(p)) { submit(p) }
            Button("Cancel", role: .cancel) {}
        }
        .sheet(isPresented: $manage) { ManageChatsView(model: model) }
        .confirmationDialog(confirmDelete?.title ?? "", isPresented: Binding(get: { confirmDelete != nil },
                                                                              set: { if !$0 { confirmDelete = nil } })) {
            Button("Delete", role: .destructive) {
                if let ids = confirmDelete?.ids { Task { await store.delete(ids, model: model) } }
            }
        }
    }

    // MARK: Header

    private func header(collapsed: Bool) -> some View {
        let p = theme.palette
        return HStack(spacing: 2) {
            Button {
                withAnimation(Motion.fast) { store.collapsedSections["sessions-section"] = !collapsed }
            } label: {
                HStack(spacing: 5) {
                    Text("CHATS").font(.ody(10, .semibold)).tracking(0.5)
                    Image(systemName: "chevron.down").font(.system(size: 8, weight: .bold))
                        .rotationEffect(.degrees(collapsed ? -90 : 0))
                }
                .foregroundStyle(p.muted).contentShape(.rect)
            }
            .buttonStyle(.plain)
            .accessibilityLabel(collapsed ? "Expand chats" : "Collapse chats")
            Spacer()
            Menu {
                Picker("Sort", selection: Binding(get: { store.sort }, set: { store.sort = $0 })) {
                    ForEach(SessionsStore.Sort.allCases) { Text($0.title).tag($0) }
                }
                .pickerStyle(.inline)
            } label: {
                Image(systemName: "arrow.up.arrow.down").font(.system(size: 10, weight: .medium))
            }
            .menuStyle(.button).buttonStyle(.plain).menuIndicator(.hidden).fixedSize()
            .foregroundStyle(p.muted).frame(width: 22, height: 22)
            .help("Sort chats").accessibilityLabel("Sort chats")
            OdyIconButton(symbol: store.selecting ? "checkmark.circle.fill" : "checkmark.circle",
                          label: store.selecting ? "Done selecting" : "Select chats", tinted: store.selecting) {
                store.selecting.toggle()
                store.selection = []
            }
            OdyIconButton(symbol: "rectangle.stack", label: "Manage chats") { manage = true }
            OdyIconButton(symbol: "archivebox", label: "Archived chats") { store.showArchive = true }
        }
        .padding(.leading, 16).padding(.trailing, 8).padding(.top, 10).padding(.bottom, 2)
    }

    // MARK: Flat (Last Active / Newest)

    @ViewBuilder private var flat: some View {
        let all = SessionsStore.flat(visible, sort: store.sort)
        let shown = capped(all, limit: SessionsStore.maxVisible, expanded: store.showAll)
        let favorites = shown.filter { $0.isImportant == true }
        if !favorites.isEmpty {
            BucketHeader(label: "Favorites", collapsed: store.isBucketCollapsed("Favorites")) { store.toggleBucket("Favorites") }
            if !store.isBucketCollapsed("Favorites") { ForEach(favorites) { row($0) } }
        }
        buckets(shown.filter { $0.isImportant != true })
        showMore(total: all.count, limit: SessionsStore.maxVisible, expanded: store.showAll) { store.showAll.toggle() }
    }

    /// One VStack per call so "Today" in two folders doesn't collide inside the LazyVStack.
    private func buckets(_ items: [SessionSummary]) -> some View {
        VStack(spacing: 1) {
            ForEach(Self.bucketed(items), id: \.label) { g in
                BucketHeader(label: g.label, collapsed: store.isBucketCollapsed(g.label)) { store.toggleBucket(g.label) }
                if !store.isBucketCollapsed(g.label) { ForEach(g.items) { row($0) } }
            }
        }
    }

    /// Consecutive runs of the same date label (sessions.js `_appendSessionItemsWithDateHeaders`).
    static func bucketed(_ items: [SessionSummary], now: Date = .now) -> [(label: String, items: [SessionSummary])] {
        var out: [(label: String, items: [SessionSummary])] = []
        for s in items {
            let label = SessionsStore.bucket(SessionsStore.activity(s), now: now)
            if out.last?.label == label { out[out.count - 1].items.append(s) } else { out.append((label, [s])) }
        }
        return out
    }

    // MARK: Grouped (By Folder)

    @ViewBuilder private var grouped: some View {
        let g = SessionsStore.grouped(visible, folderOrder: store.folderOrder)
        let names = g.folders.map(\.name)
        ForEach(g.folders, id: \.name) { folder in
            FolderHeader(name: folder.name, count: folder.sessions.count, open: store.isFolderOpen(folder.name),
                         toggle: { store.toggleFolder(folder.name) })
                .draggable("folder:\(folder.name)")
                .dropDestination(for: String.self) { items, _ in drop(items, onFolder: folder.name, names: names) }
                .contextMenu {
                    Button("Rename Folder…") { text = folder.name; prompt = .renameFolder(folder.name) }
                    Button("Delete Folder and Chats…", role: .destructive) {
                        confirmDelete = ("Delete folder \"\(folder.name)\" and all \(folder.sessions.count) chat(s) inside it?",
                                         folder.sessions.map(\.id))
                    }
                }
            if store.isFolderOpen(folder.name) {
                let shown = capped(folder.sessions, limit: SessionsStore.folderMaxVisible,
                                   expanded: store.expandedFolders.contains(folder.name))
                buckets(shown).padding(.leading, 8)
                showMore(total: folder.sessions.count, limit: SessionsStore.folderMaxVisible,
                         expanded: store.expandedFolders.contains(folder.name)) {
                    store.expandedFolders.formSymmetricDifference([folder.name])
                }
            }
        }
        if !g.unfiled.isEmpty {
            let key = SessionsStore.unsorted
            if !g.folders.isEmpty {
                FolderHeader(name: "Unsorted", count: g.unfiled.count, open: store.isFolderOpen(key),
                             toggle: { store.toggleFolder(key) })
                    .dropDestination(for: String.self) { items, _ in drop(items, onFolder: nil, names: names) }
            }
            if g.folders.isEmpty || store.isFolderOpen(key) {
                buckets(capped(g.unfiled, limit: SessionsStore.maxVisible, expanded: store.showAll))
                    .padding(.leading, g.folders.isEmpty ? 0 : 8)
                showMore(total: g.unfiled.count, limit: SessionsStore.maxVisible, expanded: store.showAll) { store.showAll.toggle() }
            }
        }
        if visible.isEmpty {
            Text("No chats yet").font(.ody(11)).foregroundStyle(theme.palette.muted).padding(.top, 8)
        }
    }

    /// Drop on a folder header: a chat moves into it, a folder reorders before it.
    private func drop(_ items: [String], onFolder folder: String?, names: [String]) {
        guard let item = items.first else { return }
        if item.hasPrefix("session:") {
            let id = String(item.dropFirst(8))
            Task { await store.setFolder([id], folder, model: model) }
        } else if item.hasPrefix("folder:"), let folder {
            store.moveFolder(String(item.dropFirst(7)), before: folder, in: names)
        }
    }

    // MARK: Rows

    private func row(_ s: SessionSummary) -> some View {
        SessionRow(session: s, selected: model.feature == .chat && s.id == model.selectedSessionID,
                   selecting: store.selecting, checked: store.selection.contains(s.id),
                   running: NotificationCenterStore.shared.running.contains(s.id),
                   unread: NotificationCenterStore.shared.unread.contains(s.id)) {
            if store.selecting {
                store.selection.formSymmetricDifference([s.id])
            } else {
                listFocused = true
                Task { await model.open(s.id) }
            }
        }
        .id(s.id)
        .draggable("session:\(s.id)")
        .dropDestination(for: String.self) { items, _ in
            guard let item = items.first, item.hasPrefix("session:") else { return false }
            let id = String(item.dropFirst(8))
            store.moveSession(id, before: s.id, in: visible)
            if let moved = model.sessions.first(where: { $0.id == id }), moved.folder != s.folder {
                Task { await store.setFolder([id], s.folder, model: model) }
            }
            return true
        }
        .contextMenu { menu(s) }
    }

    @ViewBuilder private func menu(_ s: SessionSummary) -> some View {
        Button("Rename…") { text = s.name ?? ""; prompt = .renameSession(s) }
        Button(s.isImportant == true ? "Unfavorite" : "Favorite") { Task { await store.toggleFavorite(s, model: model) } }
        Menu("Move to Folder") {
            Button("(No folder)") { Task { await store.setFolder([s.id], nil, model: model) } }
                .disabled((s.folder ?? "").isEmpty)
            let folders = Set(model.sessions.compactMap(\.folder).filter { !$0.isEmpty }).sorted()
            ForEach(folders, id: \.self) { f in
                Button(f) { Task { await store.setFolder([s.id], f, model: model) } }.disabled(f == s.folder)
            }
            Divider()
            Button("New Folder…") { text = ""; prompt = .newFolder([s.id]) }
        }
        Button("Copy Chat") { Task { await store.copyTranscript(s.id, model: model) } }
        Button("Select") { store.selecting = true; store.selection = [s.id] }
        Divider()
        Button("Archive") { Task { await store.archive([s.id], model: model) } }
        Button("Delete", role: .destructive) {
            if s.isImportant == true { Toast.show("Unfavorite before deleting") } else { confirmDelete = ("Delete this chat?", [s.id]) }
        }
    }

    // MARK: Bulk select (sessions.js `_initBulkSelect`)

    private var bulkBar: some View {
        let p = theme.palette
        let ids = Array(store.selection)
        return HStack(spacing: 6) {
            Button(store.selection.count == visible.count ? "None" : "All") {
                store.selection = store.selection.count == visible.count ? [] : Set(visible.map(\.id))
            }
            .buttonStyle(.plain).font(.ody(10, .semibold)).foregroundStyle(p.accent)
            Text("\(ids.count) selected").font(.ody(10)).foregroundStyle(p.muted)
            Spacer()
            Menu {
                let folders = Set(model.sessions.compactMap(\.folder).filter { !$0.isEmpty }).sorted()
                ForEach(folders, id: \.self) { f in Button(f) { Task { await store.setFolder(ids, f, model: model) } } }
                Button("(No folder)") { Task { await store.setFolder(ids, nil, model: model) } }
                Divider()
                Button("New Folder…") { text = ""; prompt = .newFolder(ids) }
            } label: { Image(systemName: "folder") }
                .menuStyle(.button).buttonStyle(.plain).menuIndicator(.hidden).fixedSize()
                .help("Move to folder").accessibilityLabel("Move selected to folder").disabled(ids.isEmpty)
            OdyIconButton(symbol: "archivebox", label: "Archive selected") {
                Task { await store.archive(ids, model: model); store.selection = [] }
            }
            .disabled(ids.isEmpty)
            OdyIconButton(symbol: "trash", label: "Delete selected") {
                confirmDelete = ("Delete \(ids.count) chat(s)? Favorites are skipped.", ids)
            }
            .disabled(ids.isEmpty)
        }
        .padding(.horizontal, 14).padding(.vertical, 6)
        .background(p.tint(5))
    }

    // MARK: Keyboard

    /// The rows in the order they are drawn (collapsed folders and date buckets skipped).
    private var displayOrder: [String] {
        func open(_ items: [SessionSummary]) -> [SessionSummary] {
            Self.bucketed(items).filter { !store.isBucketCollapsed($0.label) }.flatMap(\.items)
        }
        if store.sort == .group {
            let g = SessionsStore.grouped(visible, folderOrder: store.folderOrder)
            let inFolders = g.folders.filter { store.isFolderOpen($0.name) }.flatMap { f in
                open(capped(f.sessions, limit: SessionsStore.folderMaxVisible, expanded: store.expandedFolders.contains(f.name)))
            }
            let unfiledOpen = g.folders.isEmpty || store.isFolderOpen(SessionsStore.unsorted)
            return (inFolders + (unfiledOpen ? open(capped(g.unfiled, limit: SessionsStore.maxVisible, expanded: store.showAll)) : [])).map(\.id)
        }
        let shown = capped(SessionsStore.flat(visible, sort: store.sort), limit: SessionsStore.maxVisible, expanded: store.showAll)
        let favs = store.isBucketCollapsed("Favorites") ? [] : shown.filter { $0.isImportant == true }
        return (favs + open(shown.filter { $0.isImportant != true })).map(\.id)
    }

    private func step(_ delta: Int, _ proxy: ScrollViewProxy) -> KeyPress.Result {
        let ids = displayOrder
        guard !ids.isEmpty else { return .ignored }
        let next: String
        if let current = model.selectedSessionID, let i = ids.firstIndex(of: current) {
            next = ids[max(0, min(ids.count - 1, i + delta))]  // stops at the ends, like the web
            if next == current { return .handled }
        } else {
            next = delta > 0 ? ids[0] : ids[ids.count - 1]
        }
        proxy.scrollTo(next)
        Task { await model.open(next) }
        return .handled
    }

    private func deleteSelected() -> KeyPress.Result {
        guard let s = model.selectedSession else { return .ignored }
        if s.isImportant == true { Toast.show("Unfavorite before deleting") } else { confirmDelete = ("Delete this chat?", [s.id]) }
        return .handled
    }

    // MARK: Helpers

    /// First `limit`, plus the open chat if it falls past the cut (web keeps it visible).
    private func capped(_ items: [SessionSummary], limit: Int, expanded: Bool) -> [SessionSummary] {
        guard !expanded, items.count > limit else { return items }
        var out = Array(items.prefix(limit))
        if let open = items.dropFirst(limit).first(where: { $0.id == model.selectedSessionID }) { out.append(open) }
        return out
    }

    @ViewBuilder private func showMore(total: Int, limit: Int, expanded: Bool, toggle: @escaping () -> Void) -> some View {
        if total > limit {
            Button(expanded ? "Show less" : "Show \(total - limit) more", action: toggle)
                .buttonStyle(.plain).font(.ody(10)).foregroundStyle(theme.palette.muted)
                .frame(maxWidth: .infinity, alignment: .leading).padding(.horizontal, 10).padding(.vertical, 5)
        }
    }

    private func confirmTitle(_ p: Prompt) -> String {
        if case .newFolder = p { return "Create" }
        return "Rename"
    }

    private func submit(_ p: Prompt) {
        let value = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !value.isEmpty else { return }
        Task {
            switch p {
            case let .renameSession(s):
                await model.rename(s.id, to: value)
                Toast.show("Renamed", style: .success)
            case let .newFolder(ids):
                await store.setFolder(ids, value, model: model)
            case let .renameFolder(name):
                await store.renameFolder(name, to: value, model: model)
            }
        }
    }
}

/// Collapsible date / Favorites label (web .date-section-header).
private struct BucketHeader: View {
    @Environment(ThemeStore.self) private var theme
    let label: String
    let collapsed: Bool
    let toggle: () -> Void

    var body: some View {
        Button(action: toggle) {
            HStack(spacing: 4) {
                Text(label).font(.ody(9.5, .semibold)).foregroundStyle(theme.palette.muted)
                if collapsed { Image(systemName: "chevron.right").font(.system(size: 7, weight: .bold)).foregroundStyle(theme.palette.muted) }
                Spacer()
            }
            .padding(.horizontal, 10).padding(.top, 8).padding(.bottom, 2).contentShape(.rect)
        }
        .buttonStyle(.plain)
        .help(collapsed ? "Show \(label)" : "Hide \(label)")
        .accessibilityLabel(collapsed ? "Show \(label)" : "Hide \(label)")
    }
}

/// Folder row (web .session-folder-header): chevron, name, count. Drag to reorder.
private struct FolderHeader: View {
    @Environment(ThemeStore.self) private var theme
    let name: String
    let count: Int
    let open: Bool
    let toggle: () -> Void
    @State private var hover = false

    var body: some View {
        let p = theme.palette
        Button(action: toggle) {
            HStack(spacing: 6) {
                Image(systemName: "chevron.right").font(.system(size: 8, weight: .bold))
                    .rotationEffect(.degrees(open ? 90 : 0)).foregroundStyle(p.muted).frame(width: 10)
                Image(systemName: open ? "folder" : "folder.fill").font(.system(size: 10)).foregroundStyle(p.accent)
                Text(name).font(.ody(11, .medium)).lineLimit(1)
                Text("(\(count))").font(.ody(10)).foregroundStyle(p.muted)
                Spacer()
            }
            .padding(.horizontal, 10).padding(.vertical, 6)
            .background(hover ? p.tint(5) : .clear, in: .rect(cornerRadius: 6))
            .contentShape(.rect)
        }
        .buttonStyle(.plain)
        .onHover { hover = $0 }
        .accessibilityLabel("\(name) folder, \(count) chats, \(open ? "expanded" : "collapsed")")
    }
}

/// One chat in the sidebar: favourite star, title, relative time; checkbox while selecting.
struct SessionRow: View {
    @Environment(ThemeStore.self) private var theme
    let session: SessionSummary
    let selected: Bool
    var selecting = false
    var checked = false
    /// Web sidebar dots: a reply streaming (pulsing) or finished unseen (solid).
    var running = false
    var unread = false
    let action: () -> Void
    @State private var hover = false

    var body: some View {
        let p = theme.palette
        let title = Self.displayName(session)
        let when = SessionsStore.relative(SessionsStore.activity(session))
        Button(action: action) {
            HStack(spacing: 6) {
                if selecting {
                    Image(systemName: checked ? "checkmark.circle.fill" : "circle")
                        .font(.system(size: 11)).foregroundStyle(checked ? p.accent : p.muted)
                }
                Self.typeIcon(session, p)
                Text(title)
                    .font(.ody(11))
                    .lineLimit(1)
                    .foregroundStyle(selected ? p.fg : p.fg.opacity(0.8))
                Spacer(minLength: 4)
                if running || unread {
                    Circle().fill(p.accent).frame(width: 6, height: 6)
                        .opacity(running ? 0.5 : 1)
                        .help(running ? "Reply in progress" : "New reply")
                        .accessibilityLabel(running ? "Reply in progress" : "New reply")
                } else if hover || selected {
                    Text(when).font(.ody(9)).foregroundStyle(p.muted)
                }
            }
            .padding(.horizontal, 10).padding(.vertical, 6 * p.spacing)
            .background(selected || checked ? p.tint(10) : (hover ? p.tint(5) : .clear), in: .rect(cornerRadius: 6))
            .contentShape(.rect)
        }
        .buttonStyle(.plain)
        .onHover { hover = $0 }
        .help([session.model?.split(separator: "/").last.map(String.init), title].compactMap { $0 }.joined(separator: " · "))
        .accessibilityLabel("\(title)\(session.isImportant == true ? ", favorite" : "")\(when.isEmpty ? "" : when == "now" ? ", just now" : ", \(when) ago")")
        .accessibilityAddTraits(selected || checked ? .isSelected : [])
    }
}

extension SessionRow {
    /// sessions.js `createSessionItem`: the first matching marker wins; a favourite shows a bookmark.
    enum Kind: Equatable { case favorite, group, fork, documents, images, agent, research, chat }

    static func kind(_ s: SessionSummary) -> Kind {
        let name = s.name ?? ""
        if s.isImportant == true { return .favorite }
        if name.hasPrefix("[GRP]") { return .group }
        if name.hasPrefix("Fork:") || name.hasPrefix("\u{2ADD}") { return .fork }
        if s.hasDocuments == true { return .documents }
        if s.hasImages == true { return .images }
        if s.mode == "agent" { return .agent }
        if s.mode == "research" { return .research }
        return .chat
    }

    /// The title without the [GRP] / Fork: / ⫝ markers the icon already shows.
    static func displayName(_ s: SessionSummary) -> String {
        var name = (s.name ?? "").trimmingCharacters(in: .whitespaces)
        for prefix in ["[GRP]", "Fork:", "\u{2ADD}"] where name.hasPrefix(prefix) {
            name = String(name.dropFirst(prefix.count)).trimmingCharacters(in: .whitespaces)
        }
        return name.isEmpty ? "New chat" : name
    }

    @ViewBuilder static func typeIcon(_ session: SessionSummary, _ p: Palette) -> some View {
        let kind = Self.kind(session)
        Group {
            switch kind {
            case .fork: Text("\u{2ADD}").font(.system(size: 12))
            default:
                Image(systemName: [Kind.favorite: "bookmark.fill", .group: "person.2", .documents: "doc",
                                   .images: "photo", .agent: "terminal", .research: "plus.magnifyingglass"][kind] ?? "bubble.left")
                    .font(.system(size: 9.5))
            }
        }
        .foregroundStyle(kind == .favorite ? p.accent : p.muted)
        .frame(width: 13)
        .accessibilityHidden(true)
    }
}
