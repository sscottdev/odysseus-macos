import OdysseusKit
import SwiftUI

/// Memories tab (index.html "Browse" panel, static/js/memory.js).
struct MemoriesTab: View {
    @Environment(ThemeStore.self) private var theme
    @Bindable var store: BrainStore

    var body: some View {
        let p = theme.palette
        OdyPanel {
            BrainCardHeader(title: "Memories", symbol: "lightbulb", count: store.memoryCountLabel,
                            toggle: store.prefToggle(\.memoryEnabled, "memory_enabled", on: "Memory enabled", off: "Memory disabled"),
                            toggleLabel: "Include memories in chat context")
            BrainDesc("Long-term facts the AI remembers across chats — recall, edit, or curate.")
            if let review = store.review {
                ReviewList(store: store, review: review)
            } else {
                toolbar
                if store.memorySelecting { bulkBar }
                Loadable(state: store.memoryPhase, retry: { Task { await store.loadMemories() } }) { _ in
                    list
                }
            }
        }
        .frame(maxHeight: .infinity, alignment: .top)
        .opacity(store.memoryEnabled ? 1 : 0.3)
        .animation(Motion.fast, value: store.memoryEnabled)
        .tint(p.accent)
    }

    private var toolbar: some View {
        let p = theme.palette
        return VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 6) {
                Menu {
                    ForEach(MemorySort.allCases) { s in
                        Button { store.memorySort = s } label: { Label(s.title, systemImage: s.symbol) }
                    }
                } label: {
                    HStack(spacing: 5) {
                        Image(systemName: store.memorySort.symbol).font(.system(size: 10))
                        Text(store.memorySort.title).font(.ody(11))
                        Image(systemName: "chevron.down").font(.system(size: 8, weight: .semibold))
                    }
                    .padding(.horizontal, 8).frame(height: 24)
                    .background(p.tint(4), in: .rect(cornerRadius: 6))
                    .overlay(RoundedRectangle(cornerRadius: 6).stroke(p.border))
                    .contentShape(.rect)
                }
                .menuStyle(.button).buttonStyle(.plain).menuIndicator(.hidden).fixedSize()
                .accessibilityLabel("Sort memories")

                if store.tidying {
                    ProgressView().controlSize(.small).frame(width: 40)
                } else {
                    BrainToolButton(title: "Tidy", symbol: "sparkle") { Task { await store.tidy() } }
                        .help("AI tidy: deduplicate and clean up memories")
                }
                BrainToolButton(title: store.memorySelecting ? "Cancel" : "Select",
                                symbol: store.memorySelecting ? "xmark" : "smallcircle.filled.circle",
                                active: store.memorySelecting) {
                    store.memorySelecting.toggle()
                    store.memorySelected = []
                }
                .disabled(store.visibleMemories.isEmpty && !store.memorySelecting)
                .help("Select multiple memories")
                Spacer()
            }
            OdyField("Search memories…", text: $store.memorySearch)
            let cats = Brain.categories(in: store.memories)
            if !cats.isEmpty {
                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: 4) {
                        ForEach(cats, id: \.self) { cat in CategoryChip(store: store, category: cat) }
                    }
                }
            }
        }
    }

    private var bulkBar: some View {
        let visible = store.visibleMemories.map(\.id)
        let all = !visible.isEmpty && visible.allSatisfy(store.memorySelected.contains)
        return HStack(spacing: 8) {
            Toggle("All", isOn: Binding(get: { all }, set: { on in
                if on { store.memorySelected.formUnion(visible) } else { store.memorySelected = [] }
            }))
            .toggleStyle(.checkbox).font(.ody(11))
            Text("\(store.memorySelected.count) Selected").font(.ody(11))
            Spacer()
            BrainToolButton(title: "Delete", symbol: "trash", danger: true) { store.askBulkDelete() }
                .disabled(store.memorySelected.isEmpty)
            BrainToolButton(title: "", symbol: "xmark") {
                store.memorySelecting = false
                store.memorySelected = []
            }
            .help("Cancel")
        }
        .padding(.horizontal, 8).padding(.vertical, 6)
        .background(theme.palette.tint(5), in: .rect(cornerRadius: 6))
    }

    @ViewBuilder private var list: some View {
        let items = store.visibleMemories
        if items.isEmpty {
            VStack(spacing: 6) {
                if !store.memorySearch.isEmpty || store.memoryCategory != "all" {
                    Text("No matches.").italic()
                } else {
                    Text("No memories yet").italic()
                    Button("Import in Add tab") { store.tab = .add }
                        .buttonStyle(.link).font(.ody(11))
                }
            }
            .font(.ody(11)).foregroundStyle(theme.palette.fg.opacity(0.35))
            .frame(maxWidth: .infinity).padding(.vertical, 24)
        } else {
            ScrollView {
                LazyVStack(spacing: 6) {
                    ForEach(items) { m in
                        if store.editingMemory == m.id {
                            MemoryEditRow(store: store, memory: m)
                        } else {
                            MemoryRow(store: store, memory: m)
                        }
                    }
                }
                .padding(.vertical, 2)
            }
        }
    }
}

private struct CategoryChip: View {
    @Environment(ThemeStore.self) private var theme
    let store: BrainStore
    let category: String
    @State private var hover = false

    var body: some View {
        let p = theme.palette
        let active = store.memoryCategory == category
        Button { store.memoryCategory = category } label: {
            Text(category.lowercased()).font(.ody(10))
                .padding(.horizontal, 8).frame(height: 22)
                .foregroundStyle(active || hover ? p.accent : p.fg.opacity(0.6))
                .background(active ? p.accent.opacity(0.15) : .clear, in: .capsule)
                .overlay(Capsule().stroke(active ? p.accent.opacity(0.4) : (hover ? p.accent : p.border)))
        }
        .buttonStyle(.plain)
        .onHover { hover = $0 }
        .accessibilityAddTraits(active ? .isSelected : [])
    }
}

/// One memory (web .memory-item): text, badges/meta, and a ⋯ menu.
private struct MemoryRow: View {
    @Environment(ThemeStore.self) private var theme
    let store: BrainStore
    let memory: Memory
    @State private var hover = false

    var body: some View {
        let p = theme.palette
        let selected = store.memorySelected.contains(memory.id)
        HStack(alignment: .top, spacing: 8) {
            if store.memorySelecting {
                Toggle("", isOn: Binding(get: { selected }, set: { _ in toggleSelected() }))
                    .toggleStyle(.checkbox).labelsHidden()
                    .accessibilityLabel("Select memory")
            }
            VStack(alignment: .leading, spacing: 5) {
                Text(memory.text).font(.ody(12)).textSelection(.enabled)
                    .fixedSize(horizontal: false, vertical: true)
                    .onTapGesture(count: 2) { if !store.memorySelecting { store.editingMemory = memory.id } }
                meta
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            if !store.memorySelecting {
                BrainKebab { menuItems }
            }
        }
        .padding(.horizontal, 10).padding(.vertical, 8)
        .background(p.tint(hover ? 5 : 3), in: .rect(cornerRadius: 8))
        .overlay(RoundedRectangle(cornerRadius: 8)
            .stroke(memory.pinned == true ? p.accent.opacity(0.45) : (hover ? p.tint(16) : p.border)))
        .contentShape(.rect)
        .onTapGesture { if store.memorySelecting { toggleSelected() } }
        .onHover { hover = $0 }
        .contextMenu { if !store.memorySelecting { menuItems } }
    }

    private func toggleSelected() {
        if store.memorySelected.contains(memory.id) { store.memorySelected.remove(memory.id) }
        else { store.memorySelected.insert(memory.id) }
    }

    private var meta: some View {
        let p = theme.palette
        let cat = memory.category ?? "fact"
        return HStack(spacing: 6) {
            if memory.pinned == true { BrainBadge(text: "pinned", tint: p.accent) }
            BrainBadge(text: cat, tint: cat == "goal" ? p.accent : nil)
            Group {
                Text("· \(memory.source == "auto" ? "auto" : "manual")")
                if let uses = memory.uses, uses > 0 {
                    Text("\(uses)×").foregroundStyle(p.fg.opacity(0.55))
                        .help("Injected into chat context \(uses) time\(uses == 1 ? "" : "s")")
                }
                if let ts = memory.timestamp, ts > 0 {
                    Text("· \(Brain.relativeTime(ts))")
                        .help(Date(timeIntervalSince1970: ts).formatted(date: .abbreviated, time: .shortened))
                }
            }
            .font(.ody(9)).foregroundStyle(p.fg.opacity(0.35))
        }
    }

    @ViewBuilder private var menuItems: some View {
        let pinned = memory.pinned == true
        Button { Task { await store.setPinned(memory, !pinned) } } label: {
            Label(pinned ? "Unpin" : "Pin", systemImage: pinned ? "bookmark.fill" : "bookmark")
        }
        Button {
            store.memorySelecting = true
            store.memorySelected = [memory.id]
        } label: { Label("Select", systemImage: "smallcircle.filled.circle") }
        Button { store.editingMemory = memory.id } label: { Label("Edit", systemImage: "pencil") }
        Divider()
        Button(role: .destructive) { store.askDelete(memory) } label: { Label("Delete", systemImage: "xmark") }
    }
}

/// Inline edit with a category picker (memory.js startInlineEdit). Return saves, Esc cancels.
private struct MemoryEditRow: View {
    @Environment(ThemeStore.self) private var theme
    let store: BrainStore
    let memory: Memory
    @State private var text = ""
    @State private var category = "fact"
    @FocusState private var focused: Bool

    var body: some View {
        let p = theme.palette
        VStack(alignment: .trailing, spacing: 6) {
            HStack(spacing: 6) {
                OdyField("Memory", text: $text)
                    .focused($focused)
                    .onSubmit { save() }
                CategoryPicker(category: $category)
            }
            HStack(spacing: 6) {
                BrainToolButton(title: "save", active: true) { save() }
                BrainToolButton(title: "cancel") { store.editingMemory = nil }
            }
        }
        .padding(8)
        .background(p.tint(5), in: .rect(cornerRadius: 8))
        .overlay(RoundedRectangle(cornerRadius: 8).stroke(p.accent.opacity(0.4)))
        .onExitCommand { store.editingMemory = nil }
        .onAppear {
            text = memory.text
            category = memory.category ?? "fact"
            focused = true
        }
    }

    private func save() { Task { await store.saveEdit(memory, text: text, category: category) } }
}

/// The web's category <select> (fact, identity, preference, …).
struct CategoryPicker: View {
    @Binding var category: String

    var body: some View {
        Picker("Category", selection: $category) {
            ForEach(Memory.categories, id: \.self) { Text($0).tag($0) }
        }
        .labelsHidden().pickerStyle(.menu).font(.ody(11)).fixedSize()
        .accessibilityLabel("Memory category")
    }
}

/// Candidates from a file import, each saved or dropped (memory.js handleImportFile).
private struct ReviewList: View {
    @Environment(ThemeStore.self) private var theme
    let store: BrainStore
    let review: BrainStore.Review

    var body: some View {
        let p = theme.palette
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 6) {
                Text("Imported from \(review.filename) (\(review.items.count)) Review").font(.ody(11, .semibold))
                Spacer()
                BrainToolButton(title: "save all", active: true) { Task { await store.saveAllSuggestions() } }
                    .disabled(review.items.isEmpty)
                BrainToolButton(title: "back") { store.review = nil }
            }
            if review.items.isEmpty {
                Text("No useful information found in file.").font(.ody(11)).italic()
                    .foregroundStyle(p.fg.opacity(0.35)).frame(maxWidth: .infinity).padding(.vertical, 24)
            } else {
                ScrollView {
                    LazyVStack(spacing: 6) {
                        ForEach(review.items) { item in
                            HStack(alignment: .top, spacing: 8) {
                                VStack(alignment: .leading, spacing: 5) {
                                    Text(item.text).font(.ody(12)).fixedSize(horizontal: false, vertical: true)
                                    BrainBadge(text: item.category, tint: item.category == "goal" ? p.accent : nil)
                                }
                                .frame(maxWidth: .infinity, alignment: .leading)
                                BrainToolButton(title: "save", active: true) { Task { await store.saveSuggestion(item) } }
                                BrainToolButton(title: "delete", danger: true) {
                                    store.review?.items.removeAll { $0.id == item.id }
                                }
                            }
                            .padding(.horizontal, 10).padding(.vertical, 8)
                            .background(p.tint(3), in: .rect(cornerRadius: 8))
                            .overlay(RoundedRectangle(cornerRadius: 8).stroke(p.border))
                        }
                    }
                }
            }
        }
    }
}
