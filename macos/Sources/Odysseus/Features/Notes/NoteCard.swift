import OdysseusKit
import SwiftUI

/// One note in the grid (notes.js `_renderNotes` card markup + `_bindCardEvents`).
struct NoteCard: View {
    @Environment(ThemeStore.self) private var theme
    let note: Note
    let store: NotesStore
    let openSession: (String) -> Void
    @State private var hover = false
    @State private var newItem = ""
    @State private var editingItem: Int?
    @State private var itemText = ""

    private var selected: Bool { store.selected.contains(note.id) }

    var body: some View {
        let p = theme.palette
        VStack(alignment: .leading, spacing: 6) {
            header
            if let path = note.imageUrl, !path.isEmpty {
                NoteImage(client: store.client, path: path).frame(maxWidth: .infinity, maxHeight: 260).clipShape(.rect(cornerRadius: 6))
            }
            if note.hasItems, let items = note.items {
                if note.noteType == "goal", let desc = note.content, !desc.isEmpty {
                    Text(desc.prefix(300)).font(.ody(11)).foregroundStyle(p.muted)
                }
                checklist(items)
                if !store.showingArchived && !store.selecting { quickAdd }
            } else if let text = note.content, !text.isEmpty {
                Text(linkified(text.count > 600 ? String(text.prefix(600)) + "…" : text))
                    .font(.ody(11.5)).lineSpacing(2).foregroundStyle(p.fg.opacity(0.85))
                    .frame(maxWidth: .infinity, alignment: .leading)
            }
            tagsRow
            actions
        }
        .padding(.horizontal, 12).padding(.vertical, 10)
        .frame(maxWidth: .infinity, minHeight: 64, alignment: .topLeading)
        .noteSurface(note.color, client: store.client, palette: p)
        .overlay {
            if selected || store.glowing.contains(note.id) {
                RoundedRectangle(cornerRadius: 8).stroke(p.accent, lineWidth: 2)
                    .shadow(color: p.accent.opacity(store.glowing.contains(note.id) ? 0.6 : 0), radius: 8)
            }
        }
        .contentShape(.rect)
        .onTapGesture { tap() }
        .onHover { hover = $0 }
        .contextMenu { menuItems }
        .animation(Motion.fast, value: hover)
    }

    private func tap() {
        if store.selecting {
            if selected { store.selected.remove(note.id) } else { store.selected.insert(note.id) }
        } else {
            store.edit(note)
        }
    }

    // MARK: Header: select box, goal pill, title, due badge, pin

    private var header: some View {
        let p = theme.palette
        return HStack(alignment: .top, spacing: 6) {
            if store.selecting {
                Image(systemName: selected ? "checkmark.square.fill" : "square")
                    .font(.system(size: 13)).foregroundStyle(selected ? p.accent : p.muted)
                    .accessibilityLabel(selected ? "Selected" : "Not selected")
            }
            VStack(alignment: .leading, spacing: 3) {
                if note.noteType == "goal" {
                    Label("Goal \(progress)", systemImage: "sparkle").font(.ody(9, .semibold)).foregroundStyle(p.accent)
                }
                if !note.title.isEmpty {
                    Text(note.title).font(.ody(12.5, .semibold)).foregroundStyle(p.fg)
                        .frame(maxWidth: .infinity, alignment: .leading)
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            if let due = note.dueDate, !note.isReminder, let d = NoteSchedule.parse(due) {
                Text(Self.dueLabel(d)).font(.ody(9.5, .semibold))
                    .foregroundStyle(d < Calendar.current.startOfDay(for: .now) ? p.accent : p.muted)
            }
            Button { store.togglePin(note) } label: {
                Image(systemName: note.pinned ? "pin.fill" : "pin")
                    .font(.system(size: 12))
                    .rotationEffect(.degrees(note.pinned ? 0 : 45))
                    .foregroundStyle(note.pinned ? p.accent : p.fg.opacity(hover ? 0.7 : 0.3))
                    .frame(width: 20, height: 20)
            }
            .buttonStyle(.plain)
            .help(note.pinned ? "Unpin" : "Pin")
            .accessibilityLabel(note.pinned ? "Unpin" : "Pin")
        }
    }

    private var progress: String {
        guard let items = note.items, !items.isEmpty else { return "" }
        return "\(items.filter(\.done).count)/\(items.count)"
    }

    static func dueLabel(_ d: Date) -> String {
        let cal = Calendar.current
        let days = cal.dateComponents([.day], from: cal.startOfDay(for: .now), to: cal.startOfDay(for: d)).day ?? 0
        switch days {
        case ..<0: return "overdue"
        case 0: return "today"
        case 1: return "tomorrow"
        default: return d.formatted(.dateTime.month(.abbreviated).day())
        }
    }

    // MARK: Checklist preview (toggle, inline edit, remove, per-item agent)

    private func checklist(_ items: [NoteItem]) -> some View {
        let p = theme.palette
        return VStack(alignment: .leading, spacing: 3) {
            ForEach(Array(items.enumerated()), id: \.offset) { idx, item in
                HStack(alignment: .firstTextBaseline, spacing: 7) {
                    Button { store.toggleItem(note, idx) } label: { CheckDot(done: item.done) }
                        .buttonStyle(.plain)
                        .disabled(store.selecting)
                        .accessibilityLabel(item.done ? "Mark not done" : "Mark done")
                    if editingItem == idx {
                        TextField("Item", text: $itemText)
                            .textFieldStyle(.plain).font(.ody(11.5))
                            .onSubmit { commitItemEdit(idx) }
                            .onExitCommand { editingItem = nil }
                    } else {
                        Text(linkified(item.text)).font(.ody(11.5))
                            .strikethrough(item.done, color: p.muted)
                            .foregroundStyle(item.done ? p.muted : p.fg.opacity(0.9))
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .contentShape(.rect)
                            .onTapGesture { if !store.selecting { store.toggleItem(note, idx) } else { tap() } }
                    }
                    if hover && !store.selecting && !store.showingArchived && editingItem != idx {
                        itemButton("pencil", "Edit item") { itemText = item.text; editingItem = idx }
                        itemButton("xmark", "Delete item") {
                            var all = items
                            all.remove(at: idx)
                            store.setItems(note.id, all)
                        }
                    }
                }
                .padding(.leading, CGFloat(item.indent) * 16)
                .contextMenu {
                    Button("Agent: solve this item") { store.solveWithAgent(note, item: idx) }
                    Button("Edit item") { itemText = item.text; editingItem = idx }
                }
            }
        }
    }

    private func itemButton(_ symbol: String, _ label: String, _ action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Image(systemName: symbol).font(.system(size: 9, weight: .semibold)).foregroundStyle(theme.palette.muted)
        }
        .buttonStyle(.plain).help(label).accessibilityLabel(label)
    }

    private func commitItemEdit(_ idx: Int) {
        defer { editingItem = nil }
        guard var items = note.items, items.indices.contains(idx) else { return }
        let text = itemText.trimmingCharacters(in: .whitespaces)
        if text.isEmpty { items.remove(at: idx) } else { items[idx].text = text }
        store.setItems(note.id, items)
    }

    private var quickAdd: some View {
        TextField("+ Add item", text: $newItem)
            .textFieldStyle(.plain).font(.ody(11))
            .foregroundStyle(theme.palette.fg)
            .onSubmit {
                let text = newItem.trimmingCharacters(in: .whitespaces)
                guard !text.isEmpty else { return }
                store.setItems(note.id, (note.items ?? []) + [NoteItem(text: text)])
                newItem = ""
            }
    }

    // MARK: Reminder, tags, agent tag

    @ViewBuilder private var tagsRow: some View {
        let p = theme.palette
        let tags = note.tags
        if note.isReminder || !tags.isEmpty || note.agentSessionId != nil {
            if let d = note.reminderDate {
                let repeatLabel = NoteSchedule.label(note.repeatRule, original: d)
                Label(NoteEditor.reminderLabel(d) + (repeatLabel.isEmpty ? "" : " · " + repeatLabel), systemImage: "bell")
                    .font(.ody(9.5))
                    .foregroundStyle(d <= .now ? p.accent : p.muted)
                    .padding(.horizontal, 6).padding(.vertical, 2)
                    .background(p.tint(6), in: .rect(cornerRadius: 8))
            }
            HStack(spacing: 6) {
                ForEach(tags, id: \.self) { tag in
                    Button("#\(tag)") { store.filter = nil; store.label = tag }
                        .buttonStyle(.plain).font(.ody(9.5)).foregroundStyle(p.accent.opacity(0.85))
                        .help("Filter #\(tag)")
                }
                if let sid = note.agentSessionId {
                    Button { openSession(sid) } label: {
                        Label("Agent", systemImage: "cpu").font(.ody(9.5, .semibold))
                    }
                    .buttonStyle(.plain).foregroundStyle(p.accent).help("Open the agent's chat")
                }
            }
        }
    }

    // MARK: Bottom actions

    private var actions: some View {
        // Dots when the column is wide enough, else a compact colour menu (never overflow the column).
        return ViewThatFits(in: .horizontal) {
            actionRow(colors: AnyView(NoteColorDots(client: store.client, current: note.color ?? "", size: 10) {
                store.setColor(note, $0)
            }))
            actionRow(colors: AnyView(colorMenu))
        }
        .opacity(hover || store.selecting ? 1 : 0.55)
    }

    private var colorMenu: some View {
        Menu {
            ForEach(NoteColor.presets, id: \.self) { name in
                Button(name.isEmpty ? "Default" : name.capitalized) { store.setColor(note, name) }
            }
            Button("Background image…") {
                Task { if let path = try? await pickAndUploadImage(store.client) { store.setColor(note, "bg:" + path) } }
            }
        } label: {
            Image(systemName: "paintpalette").font(.system(size: 11))
        }
        .menuStyle(.button).buttonStyle(.plain).menuIndicator(.hidden)
        .foregroundStyle(theme.palette.fg.opacity(0.7)).frame(width: 22, height: 22)
        .help("Colour").accessibilityLabel("Colour")
    }

    private func actionRow(colors: AnyView) -> some View {
        let p = theme.palette
        return HStack(spacing: 0) {
            if !store.selecting { colors }
            Spacer(minLength: 4)
            if store.showingArchived {
                OdyIconButton(symbol: "trash", label: "Delete forever") { store.delete(note) }
                OdyIconButton(symbol: "arrow.uturn.backward", label: "Unarchive") { store.unarchive(note) }
            } else if !store.selecting {
                if note.hasItems { OdyIconButton(symbol: "doc.on.doc", label: "Copy all items") { store.copy(note) } }
                OdyIconButton(symbol: "checkmark", label: "Done (archive)") { store.archive(note) }
                OdyIconButton(symbol: "xmark", label: "Delete") { store.delete(note) }
                Menu {
                    menuItems
                } label: {
                    Image(systemName: "ellipsis").font(.system(size: 12, weight: .medium))
                }
                .menuStyle(.button).buttonStyle(.plain).menuIndicator(.hidden)
                .foregroundStyle(p.fg.opacity(0.7)).frame(width: 26, height: 26)
                .help("More").accessibilityLabel("More actions")
            }
        }
    }

    @ViewBuilder private var menuItems: some View {
        Button("Edit") { store.edit(note) }
        Button(note.pinned ? "Unpin" : "Pin") { store.togglePin(note) }
        Button("Copy") { store.copy(note) }
        if !store.showingArchived {
            Button(note.agentSessionId == nil ? "Agent: solve this" : "Re-run agent") { store.solveWithAgent(note) }
            Divider()
            Button("Archive") { store.archive(note) }
        } else {
            Button("Unarchive") { store.unarchive(note) }
        }
        Button("Delete", role: .destructive) { store.delete(note) }
    }
}

/// Today view row: the next open step of a goal (notes.js `_wireTodayView`).
struct TodayRow: View {
    @Environment(ThemeStore.self) private var theme
    let note: Note
    let step: Int
    let store: NotesStore

    var body: some View {
        let p = theme.palette
        let items = note.items ?? []
        HStack(alignment: .top, spacing: 10) {
            Button { store.toggleItem(note, step) } label: { CheckDot(done: false, size: 16) }
                .buttonStyle(.plain).accessibilityLabel("Mark step done")
            VStack(alignment: .leading, spacing: 2) {
                Button(note.title.isEmpty ? "(untitled goal)" : note.title) { store.filter = nil; store.edit(note) }
                    .buttonStyle(.plain).font(.ody(11, .semibold)).foregroundStyle(p.accent)
                Text(linkified(items[step].text)).font(.ody(12))
            }
            Spacer()
            Text("\(items.filter(\.done).count)/\(items.count)").font(.ody(10)).foregroundStyle(p.muted)
        }
        .padding(10)
        .background(p.tint(3), in: .rect(cornerRadius: 8))
        .overlay(RoundedRectangle(cornerRadius: 8).stroke(p.border))
    }
}
