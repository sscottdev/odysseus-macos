import OdysseusKit
import SwiftUI

/// Notes (static/js/notes.js): Keep-style cards in a masonry grid or list, with
/// search, tag/reminder/goal chips, quick add, select mode, archive and reminders.
struct NotesView: View {
    @Environment(ThemeStore.self) private var theme
    let model: AppModel
    @State private var store: NotesStore
    @State private var quickType = "todo"
    @State private var quickText = ""
    @State private var dropTarget: String?

    init(model: AppModel) {
        self.model = model
        _store = State(initialValue: NotesStore(client: model.client))
    }

    var body: some View {
        let p = theme.palette
        FeatureScreen(Feature.notes.title, symbol: Feature.notes.symbol) {
            HStack(spacing: 6) {
                headerButton(store.showingArchived ? "xmark" : "archivebox", "Archive", active: store.showingArchived,
                             help: store.showingArchived ? "Exit archive" : "View archive") {
                    Task { await store.toggleArchive() }
                }
                headerButton(store.grid ? "list.bullet" : "square.grid.2x2", store.grid ? "List" : "Grid", help: "Toggle view") {
                    withAnimation(Motion.spring) { store.grid.toggle() }
                }
            }
        } content: {
            VStack(spacing: 0) {
                searchBar
                if store.selecting { bulkBar }
                Loadable(state: store.phase, retry: { Task { await store.load() } }) { _ in
                    ScrollView {
                        VStack(alignment: .leading, spacing: 10) {
                            chips
                            if !store.showingArchived { quickAdd }
                            content
                        }
                        .padding(12)
                        .frame(maxWidth: store.grid ? .infinity : 680)
                        .frame(maxWidth: .infinity)
                    }
                }
            }
            .background(store.showingArchived ? p.tint(4) : .clear)
            .animation(Motion.fast, value: store.showingArchived)
        }
        .overlay { editorOverlay }
        .overlay(alignment: .bottom) { toastView }
        .alert(store.confirm?.title ?? "", isPresented: Binding(get: { store.confirm != nil }, set: { if !$0 { store.confirm = nil } })) {
            Button("Delete", role: .destructive) { store.confirm?.action(); store.confirm = nil }
            Button("Cancel", role: .cancel) { store.confirm = nil }
        }
        .onDisappear { store.commitOpenEditor() }
        .onExitCommand {
            if store.draft != nil { store.closeEditor() }
            else if store.selecting { store.exitSelect() }
            else if store.showingArchived { Task { await store.toggleArchive() } }
        }
        .task {
            await store.load()
            // notes.js _startReminderLoop: check every 30s while Notes is open.
            while !Task.isCancelled {
                store.checkReminders()
                try? await Task.sleep(for: .seconds(30))
            }
        }
    }

    private func headerButton(_ symbol: String, _ title: String, active: Bool = false, help: String,
                              action: @escaping () -> Void) -> some View {
        let p = theme.palette
        return Button(action: action) {
            Label(title, systemImage: symbol).font(.ody(11, .medium))
                .padding(.horizontal, 8).padding(.vertical, 4)
                .foregroundStyle(active ? p.accent : p.fg.opacity(0.8))
                .background(active ? p.accent.opacity(0.15) : p.tint(5), in: .rect(cornerRadius: 6))
        }
        .buttonStyle(.plain).help(help)
    }

    // MARK: Search + select

    private var searchBar: some View {
        @Bindable var store = store
        return HStack(spacing: 8) {
            OdyField("Search notes…", text: $store.search)
            OdyButton(store.selecting ? "Cancel" : "Select") {
                if store.selecting { store.exitSelect() } else { store.selecting = true }
            }
        }
        .padding(.horizontal, 12).padding(.top, 10).padding(.bottom, 4)
    }

    private var bulkBar: some View {
        let p = theme.palette
        let ids = Set(store.visible.map(\.id))
        let all = !ids.isEmpty && ids.isSubset(of: store.selected)
        return HStack(spacing: 10) {
            Toggle("All", isOn: Binding(get: { all }, set: { store.selected = $0 ? ids : [] }))
                .toggleStyle(.checkbox).font(.ody(11))
            Text("\(store.selected.count) Selected").font(.ody(11)).foregroundStyle(p.muted)
            Spacer()
            if !store.showingArchived { OdyButton("Archive") { store.bulkArchive() }.disabled(store.selected.isEmpty) }
            OdyButton("Delete") { store.bulkDelete() }.disabled(store.selected.isEmpty)
        }
        .padding(.horizontal, 12).padding(.vertical, 6)
        .background(p.tint(4))
    }

    // MARK: Chips (notes.js _renderLabels)

    private var chips: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 6) {
                NoteChip(title: "All", active: store.label == nil && store.filter == nil) {
                    store.label = nil; store.filter = nil
                }
                NoteChip(title: "Default", count: store.count(.unlabeled), active: store.filter == .unlabeled) {
                    store.toggleFilter(.unlabeled)
                }
                if store.count(.today) > 0 {
                    NoteChip(title: "Today", symbol: "calendar", count: store.count(.today), active: store.filter == .today) {
                        store.toggleFilter(.today)
                    }
                }
                if store.count(.goals) > 0 {
                    NoteChip(title: "Goals", symbol: "sparkle", count: store.count(.goals), active: store.filter == .goals) {
                        store.toggleFilter(.goals)
                    }
                }
                NoteChip(title: "Reminders", symbol: store.filter == .noReminders ? "bell.slash" : "bell",
                         count: store.count(.reminders),
                         active: store.filter == .reminders || store.filter == .noReminders) {
                    store.tapRemindersChip()
                }
                if store.filter == .reminders, !store.pastReminders.isEmpty {
                    NoteChip(title: "Clear past", symbol: "trash", count: store.pastReminders.count) {
                        store.clearPastReminders()
                    }
                }
                ForEach(store.allTags, id: \.self) { tag in
                    NoteChip(title: "#\(tag)", active: store.label == tag) {
                        store.filter = nil
                        store.label = store.label == tag ? nil : tag
                    }
                }
            }
            .padding(1)
        }
    }

    // MARK: Quick add (notes.js _renderQuickAdd)

    private var quickAdd: some View {
        let p = theme.palette
        return HStack(spacing: 8) {
            NoteTypeToggle(type: $quickType, options: [("note", nil, "text.alignleft"), ("todo", nil, "checklist")])
            TextField(quickType == "note" ? "Add a note…" : "Add a to-do…", text: $quickText)
                .textFieldStyle(.plain).font(.ody(12))
                .onChange(of: quickText) { _, text in
                    guard !text.isEmpty else { return }
                    store.draft = NoteDraft(type: quickType, title: text)
                    quickText = ""
                }
                .onSubmit { store.draft = NoteDraft(type: quickType) }
            OdyIconButton(symbol: "square.and.pencil", label: "New \(quickType == "note" ? "note" : "to-do")") {
                store.draft = NoteDraft(type: quickType)
            }
            OdyIconButton(symbol: "photo", label: "New note with photo") {
                Task {
                    guard let path = try? await pickAndUploadImage(store.client) else { return }
                    var d = NoteDraft(type: quickType)
                    d.imageURL = path
                    store.draft = d
                }
            }
        }
        .padding(.horizontal, 10).padding(.vertical, 6)
        .background(p.panel, in: .rect(cornerRadius: 8))
        .overlay(RoundedRectangle(cornerRadius: 8).stroke(p.border))
        .frame(maxWidth: 560)
        .frame(maxWidth: .infinity)
    }

    // MARK: Cards

    @ViewBuilder private var content: some View {
        let p = theme.palette
        let notes = store.visible
        if store.filter == .today {
            let rows = notes.compactMap { n in NotesStore.nextStep(n).map { (n, $0) } }
            if rows.isEmpty {
                EmptyState(symbol: "checkmark.circle", title: "All caught up", detail: "No pending goal steps right now.")
                    .frame(height: 200)
            } else {
                Label("Today · one step per goal", systemImage: "calendar").font(.ody(11, .semibold)).foregroundStyle(p.muted)
                ForEach(rows, id: \.0.id) { TodayRow(note: $0.0, step: $0.1, store: store) }
            }
        } else if notes.isEmpty {
            EmptyState(symbol: Feature.notes.symbol, title: store.showingArchived ? "No archived notes" : "No notes yet",
                       detail: store.search.isEmpty ? nil : "Nothing matches “\(store.search)”.")
                .frame(height: 240)
        } else {
            let canDrag = !store.selecting && !store.showingArchived && store.filter != .reminders
            MasonryLayout(minColumn: store.grid ? 220 : .infinity) {
                ForEach(notes) { note in
                    NoteCard(note: note, store: store) { sid in Task { await model.open(sid) } }
                        .opacity(dropTarget == note.id ? 0.6 : 1)
                        .draggable(note.id) {
                            Text(note.title.isEmpty ? "Note" : note.title).font(.ody(11)).padding(6)
                        }
                        .dropDestination(for: String.self) { ids, _ in
                            guard canDrag, let id = ids.first else { return false }
                            withAnimation(Motion.spring) { store.move(id, onto: note.id) }
                            return true
                        } isTargeted: { dropTarget = $0 ? note.id : (dropTarget == note.id ? nil : dropTarget) }
                }
            }
            .animation(Motion.spring, value: notes.map(\.id))
        }
    }

    // MARK: Editor + toast

    @ViewBuilder private var editorOverlay: some View {
        if let draft = store.draft {
            ZStack {
                // Modal: an outside click must not drop typed text; Esc/Cancel/Save are explicit.
                Color.black.opacity(0.35).ignoresSafeArea().contentShape(.rect).onTapGesture {}
                NoteEditor(draft: draft, store: store).id(draft.id)
            }
            .transition(.opacity)
        }
    }

    @ViewBuilder private var toastView: some View {
        let p = theme.palette
        if let t = store.toast {
            HStack(spacing: 10) {
                Image(systemName: t.symbol).foregroundStyle(p.accent)
                Text(t.text).font(.ody(11.5)).lineLimit(3)
                if let undo = t.undo {
                    Button("Undo", action: undo)
                        .buttonStyle(.plain).font(.ody(11.5, .semibold)).foregroundStyle(p.accent)
                        .keyboardShortcut("z", modifiers: .command)
                }
            }
            .padding(.horizontal, 14).padding(.vertical, 9)
            .background(p.panel, in: .rect(cornerRadius: 10))
            .overlay(RoundedRectangle(cornerRadius: 10).stroke(p.border))
            .shadow(color: .black.opacity(0.25), radius: 12, y: 4)
            .frame(maxWidth: 520)
            .padding(.bottom, 18)
            .transition(.move(edge: .bottom).combined(with: .opacity))
        }
    }
}
