import OdysseusKit
import SwiftUI
import UniformTypeIdentifiers

/// Library (static/js/documentLibrary.js, Documents tab): every document across
/// sessions with search, sort, type chips, archive, select + bulk actions, import
/// and create. Opened documents become editor tabs (document.js tab bar).
struct LibraryView: View {
    @Environment(ThemeStore.self) private var theme
    let model: AppModel
    @State private var store: LibraryStore
    @State private var dropping = false
    @State private var renameText = ""

    init(model: AppModel) {
        self.model = model
        _store = State(initialValue: LibraryStore(client: model.client))
    }

    var body: some View {
        FeatureScreen(Feature.library.title, symbol: Feature.library.symbol) {
            HStack(spacing: 6) {
                LibHeaderButton(symbol: store.archived ? "xmark" : "archivebox", title: "Archive", active: store.archived,
                                help: store.archived ? "Show active documents" : "Show archived documents") {
                    store.activeTab = nil
                    Task { await store.toggleArchived() }
                }
                LibHeaderButton(symbol: store.grid ? "list.bullet" : "square.grid.2x2", title: store.grid ? "List" : "Cards",
                                help: "Toggle card / list view") {
                    withAnimation(Motion.spring) { store.grid.toggle() }
                }
                LibHeaderButton(symbol: "square.and.arrow.down", title: "Import", help: "Import files from disk") {
                    let urls = pickFiles(multiple: true)
                    Task { await store.importFiles(urls) }
                }
                LibHeaderButton(symbol: "doc.badge.plus", title: "Create", help: "Create new blank document") {
                    Task { await store.create() }
                }
            }
        } content: {
            VStack(spacing: 0) {
                if !store.openTabs.isEmpty { LibTabBar(store: store) }
                if let id = store.activeTab {
                    DocumentEditorView(model: model, documentID: id,
                                       onTitle: { store.retitleTab(id, $0) },
                                       onDeleted: { Task { await store.delete([id]) } })
                        .id(id)
                } else {
                    browse
                }
            }
        }
        .overlay(alignment: .bottom) { toastView }
        .alert("Rename document", isPresented: Binding(get: { store.renaming != nil }, set: { if !$0 { store.renaming = nil } })) {
            TextField("Title", text: $renameText)
            Button("Rename") {
                if let d = store.renaming { Task { await store.rename(d, to: renameText) } }
                store.renaming = nil
            }
            Button("Cancel", role: .cancel) { store.renaming = nil }
        }
        .alert(deleteTitle, isPresented: Binding(get: { store.confirmDelete != nil }, set: { if !$0 { store.confirmDelete = nil } })) {
            Button("Delete", role: .destructive) {
                if let ids = store.confirmDelete { Task { await store.delete(ids) } }
                store.confirmDelete = nil
            }
            Button("Cancel", role: .cancel) { store.confirmDelete = nil }
        }
        .onChange(of: store.renaming) { _, d in renameText = d?.displayTitle ?? "" }
        .task { await store.load() }
    }

    private var deleteTitle: String {
        let n = store.confirmDelete?.count ?? 0
        return n == 1 ? "Delete this document?" : "Delete \(n) documents?"
    }

    // MARK: Browse

    private var browse: some View {
        let p = theme.palette
        return VStack(alignment: .leading, spacing: 0) {
            VStack(alignment: .leading, spacing: 8) {
                HStack(alignment: .firstTextBaseline, spacing: 8) {
                    Text(store.archived ? "Archived documents" : "Documents").font(.odySans(17, .semibold))
                    Text(store.stats).font(.ody(10)).foregroundStyle(p.muted)
                    Spacer()
                    if let busy = store.busy {
                        ProgressView().controlSize(.mini)
                        Text(busy).font(.ody(10)).foregroundStyle(p.muted)
                    }
                }
                Text(store.archived ? "Archived documents. Restore to make them active again."
                                    : "Open documents in the editor, clone them, or import new files.")
                    .font(.ody(11)).foregroundStyle(p.muted)
                toolbar
                chips
                if store.selecting { bulkBar }
            }
            .padding(.horizontal, 16).padding(.top, 12).padding(.bottom, 8)
            Loadable(state: store.phase, retry: { Task { await store.load() } }) { _ in list }
        }
        .frame(maxWidth: store.grid ? .infinity : 760)
        .frame(maxWidth: .infinity)
        .background(store.archived ? p.tint(3) : .clear)
        .overlay {
            if dropping {
                RoundedRectangle(cornerRadius: 10).stroke(p.accent, style: StrokeStyle(lineWidth: 2, dash: [6]))
                    .background(p.accent.opacity(0.06), in: .rect(cornerRadius: 10))
                    .overlay { Text("Drop files to import").font(.ody(13, .semibold)).foregroundStyle(p.accent) }
                    .padding(8).allowsHitTesting(false)
            }
        }
        .dropDestination(for: URL.self) { urls, _ in
            let files = urls.filter(\.isFileURL)
            Task { await store.importFiles(files) }
            return !files.isEmpty
        } isTargeted: { dropping = $0 }
        .onExitCommand {
            if store.expandedID != nil { store.expandedID = nil } else if store.selecting { store.exitSelect() }
        }
    }

    private var toolbar: some View {
        @Bindable var store = store
        return HStack(spacing: 6) {
            Menu {
                Picker("Sort", selection: $store.sort) {
                    ForEach(LibrarySort.allCases, id: \.self) { Text($0.label).tag($0) }
                }
                .pickerStyle(.inline)
            } label: {
                LibToolbarLabel(title: store.sort.label, symbol: "arrow.up.arrow.down")
            }
            .menuStyle(.button).buttonStyle(.plain).menuIndicator(.hidden).fixedSize()
            .help("Sort documents").accessibilityLabel("Sort")
            Button { if store.selecting { store.exitSelect() } else { store.selecting = true } } label: {
                LibToolbarLabel(title: store.selecting ? "Cancel" : "Select", active: store.selecting)
            }
            .buttonStyle(.plain).help("Select documents")
            if !store.archived {
                Button { Task { await store.tidy() } } label: { LibToolbarLabel(title: "Tidy", symbol: "sparkles") }
                    .buttonStyle(.plain).disabled(store.busy != nil)
                    .help("Tidy: remove empty / junk / duplicate documents")
            }
            OdyField("Search titles & content…", text: $store.search)
        }
    }

    private var chips: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 6) {
                if store.totalAll > 0 {
                    LibChip(title: "all", count: store.totalAll, active: store.language == nil) {
                        if store.selecting { store.selected = Set(store.docs.map(\.id)) } else { store.language = nil }
                    }
                    ForEach(store.languages.sorted { $0.value == $1.value ? $0.key < $1.key : $0.value > $1.value }, id: \.key) { lang, n in
                        LibChip(title: lang, symbol: LibIcon.symbol(lang), count: n, active: store.language == lang) {
                            store.language = store.language == lang ? nil : lang
                        }
                    }
                }
            }
        }
    }

    private var bulkBar: some View {
        let p = theme.palette
        let ids = Set(store.docs.map(\.id))
        let all = !ids.isEmpty && ids.isSubset(of: store.selected)
        return HStack(spacing: 10) {
            Toggle("All", isOn: Binding(get: { all }, set: { store.selected = $0 ? ids : [] }))
                .toggleStyle(.checkbox).font(.ody(11))
            Text("\(store.selected.count) Selected").font(.ody(11)).foregroundStyle(p.muted)
            Spacer()
            Menu {
                Button(store.archived ? "Restore" : "Archive", systemImage: store.archived ? "arrow.uturn.backward" : "archivebox") {
                    Task { await store.setArchived(Array(store.selected), !store.archived) }
                }
                Button("Clone", systemImage: "plus.square.on.square") { Task { await store.bulkClone() } }
                Button("Export", systemImage: "square.and.arrow.up") { Task { await store.bulkExport() } }
                Divider()
                Button("Delete", systemImage: "trash", role: .destructive) { store.confirmDelete = Array(store.selected) }
            } label: {
                LibToolbarLabel(title: "Actions", symbol: "list.bullet")
            }
            .menuStyle(.button).buttonStyle(.plain).fixedSize().disabled(store.selected.isEmpty)
            OdyIconButton(symbol: "xmark", label: "Cancel selection") { store.exitSelect() }
        }
        .padding(.horizontal, 10).padding(.vertical, 4)
        .background(p.tint(4), in: .rect(cornerRadius: 6))
    }

    @ViewBuilder private var list: some View {
        let p = theme.palette
        if store.docs.isEmpty {
            if !store.search.isEmpty || store.language != nil {
                EmptyState(symbol: "magnifyingglass", title: "No documents match your search.")
            } else if store.archived {
                EmptyState(symbol: "archivebox", title: "No archived documents")
            } else {
                VStack(spacing: 10) {
                    EmptyState(symbol: "doc.text", title: "No documents yet",
                               detail: "Import files (or drop them here), create one, or ask the agent to write one in a chat.")
                        .frame(maxHeight: 160)
                    HStack {
                        OdyButton("Import…", prominent: true) { Task { await store.importFiles(pickFiles(multiple: true)) } }
                        OdyButton("Create") { Task { await store.create() } }
                    }
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            }
        } else if let id = store.expandedID, let doc = store.docs.first(where: { $0.id == id }) {
            // libraryExpandCard: the expanded card takes the whole panel.
            LibraryCard(store: store, doc: doc, model: model, expanded: true)
                .padding(.horizontal, 16).padding(.bottom, 12)
                .frame(maxHeight: .infinity, alignment: .top)
        } else {
            ScrollView {
                Group {
                    if store.grid {
                        LazyVGrid(columns: [GridItem(.adaptive(minimum: 240), spacing: 10, alignment: .top)], spacing: 10) { cards }
                    } else {
                        LazyVStack(spacing: 6) { cards }
                    }
                }
                .padding(.horizontal, 16)
                if store.visible.count < store.total {
                    Button { Task { await store.loadMore() } } label: {
                        Text("Load more (\(store.visible.count) of \(store.total))").font(.ody(11))
                            .foregroundStyle(p.muted).frame(maxWidth: .infinity).padding(8)
                            .background(p.tint(4), in: .rect(cornerRadius: 6))
                    }
                    .buttonStyle(.plain).padding(.horizontal, 16).padding(.vertical, 8)
                    .onAppear { Task { await store.loadMore() } }
                }
            }
            .padding(.bottom, 8)
        }
    }

    private var cards: some View {
        ForEach(store.visible) { doc in
            LibraryCard(store: store, doc: doc, model: model, expanded: false)
        }
    }

    @ViewBuilder private var toastView: some View {
        let p = theme.palette
        if let t = store.toast {
            Text(t.text).font(.ody(11)).lineLimit(3)
                .padding(.horizontal, 12).padding(.vertical, 7)
                .foregroundStyle(t.error ? p.accent : p.fg)
                .background(p.panel, in: .rect(cornerRadius: 8))
                .overlay(RoundedRectangle(cornerRadius: 8).stroke(t.error ? p.accent.opacity(0.6) : p.border))
                .padding(.bottom, 14)
                .transition(.move(edge: .bottom).combined(with: .opacity))
                .id(t.id)
        }
    }
}

/// Editor tab strip (document.js renderTabs): "Library" returns to the list.
private struct LibTabBar: View {
    @Environment(ThemeStore.self) private var theme
    let store: LibraryStore

    var body: some View {
        let p = theme.palette
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 4) {
                tab(nil, title: "Library", symbol: "books.vertical")
                ForEach(store.openTabs) { d in tab(d.id, title: d.displayTitle, symbol: LibIcon.symbol(d.language)) }
            }
            .padding(.horizontal, 12).padding(.vertical, 6)
        }
        .background(p.tint(3))
        .overlay(alignment: .bottom) { Rectangle().fill(p.tint(8)).frame(height: 1) }
    }

    private func tab(_ id: String?, title: String, symbol: String) -> some View {
        let p = theme.palette
        let active = store.activeTab == id
        return HStack(spacing: 5) {
            Image(systemName: symbol).font(.system(size: 10))
            Text(title).font(.ody(11, active ? .semibold : .regular)).lineLimit(1).frame(maxWidth: 180)
            if let id {
                Button { store.close(id) } label: { Image(systemName: "xmark").font(.system(size: 8, weight: .bold)) }
                    .buttonStyle(.plain).foregroundStyle(p.muted).accessibilityLabel("Close \(title)").help("Close tab")
            }
        }
        .foregroundStyle(active ? p.accent : p.fg.opacity(0.75))
        .padding(.horizontal, 9).padding(.vertical, 4)
        .background(active ? p.accent.opacity(0.12) : .clear, in: .rect(cornerRadius: 6))
        .overlay(RoundedRectangle(cornerRadius: 6).stroke(active ? p.accent.opacity(0.45) : p.border.opacity(0.6)))
        .contentShape(.rect)
        .onTapGesture { store.activeTab = id }
        .accessibilityElement(children: .combine)
        .accessibilityAddTraits(.isButton)
        .accessibilityAction { store.activeTab = id }
    }
}

// MARK: - Area-private components

/// Header pill button (same look as the Notes header buttons).
struct LibHeaderButton: View {
    @Environment(ThemeStore.self) private var theme
    let symbol: String
    let title: String
    var active = false
    let help: String
    let action: () -> Void

    var body: some View {
        let p = theme.palette
        Button(action: action) {
            Label(title, systemImage: symbol).font(.ody(11, .medium))
                .padding(.horizontal, 8).padding(.vertical, 4)
                .foregroundStyle(active ? p.accent : p.fg.opacity(0.8))
                .background(active ? p.accent.opacity(0.15) : p.tint(5), in: .rect(cornerRadius: 6))
        }
        .buttonStyle(.plain).help(help)
    }
}

/// Small bordered toolbar button face (web: .memory-toolbar-btn).
struct LibToolbarLabel: View {
    @Environment(ThemeStore.self) private var theme
    let title: String
    var symbol: String?
    var active = false

    var body: some View {
        let p = theme.palette
        HStack(spacing: 4) {
            if let symbol { Image(systemName: symbol).font(.system(size: 9, weight: .semibold)) }
            Text(title).font(.ody(11))
        }
        .foregroundStyle(active ? p.accent : p.fg.opacity(0.8))
        .padding(.horizontal, 8).frame(height: 28)
        .background(active ? p.accent.opacity(0.12) : p.tint(4), in: .rect(cornerRadius: 6))
        .overlay(RoundedRectangle(cornerRadius: 6).stroke(active ? p.accent.opacity(0.5) : p.border))
        .contentShape(.rect)
    }
}

/// Filter chip (web: .memory-cat-chip).
struct LibChip: View {
    @Environment(ThemeStore.self) private var theme
    let title: String
    var symbol: String?
    var count: Int?
    var active = false
    let action: () -> Void

    var body: some View {
        let p = theme.palette
        Button(action: action) {
            HStack(spacing: 4) {
                if let symbol { Image(systemName: symbol).font(.system(size: 9)) }
                Text(count.map { "\(title) (\($0))" } ?? title)
            }
            .font(.ody(10, active ? .semibold : .regular))
            .foregroundStyle(active ? p.accent : p.fg.opacity(0.65))
            .padding(.horizontal, 10).padding(.vertical, 4)
            .background(active ? p.accent.opacity(0.18) : .clear, in: .capsule)
            .overlay(Capsule().stroke(active ? p.accent.opacity(0.6) : p.border))
            .contentShape(.capsule)
        }
        .buttonStyle(.plain)
    }
}

/// SF Symbol per document type (web: langIcon()).
enum LibIcon {
    static func symbol(_ language: String?) -> String {
        switch language ?? "text" {
        case "markdown": "doc.richtext"
        case "csv": "tablecells"
        case "pdf": "doc.text.image"
        case "email": "envelope"
        case "json", "yaml", "toml", "ini", "xml": "curlybraces"
        case "html", "svg", "css": "globe"
        case "bash": "terminal"
        case "text": "doc.text"
        default: "chevron.left.forwardslash.chevron.right"
        }
    }
}
