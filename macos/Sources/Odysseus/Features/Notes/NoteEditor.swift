import OdysseusKit
import SwiftUI

/// Create/edit form (notes.js `_buildForm`): title, reminder bell with presets and
/// repeat rules, Note/Todo body, photo, colour, tags, archive/delete/cancel/save.
/// ⌘↩ saves, Esc cancels.
struct NoteEditor: View {
    @Environment(ThemeStore.self) private var theme
    @State var draft: NoteDraft
    let store: NotesStore
    @FocusState private var focus: Field?
    @State private var pickingDate = false
    @State private var customDate = NoteSchedule.tomorrow()
    @State private var uploading = false
    @State private var sketch = NoteSketch()
    @State private var saving = false

    enum Field: Hashable { case title, content, item(String) }

    var body: some View {
        let p = theme.palette
        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 8) {
                TextField("Title", text: $draft.title)
                    .textFieldStyle(.plain).font(.ody(14, .semibold))
                    .focused($focus, equals: .title)
                    .onSubmit { focus = draft.type == "note" ? .content : draft.items.first.map { .item(itemID($0)) } }
                reminderMenu
            }
            if draft.type == "draw" {
                NoteDrawingBoard(sketch: sketch)
            } else if !draft.imageURL.isEmpty {
                NoteImage(client: store.client, path: draft.imageURL)
                    .frame(maxWidth: .infinity, maxHeight: 220)
                    .overlay(alignment: .topTrailing) {
                        OdyIconButton(symbol: "xmark", label: "Remove image") { draft.imageURL = "" }
                            .background(p.panel.opacity(0.8), in: .circle).padding(4)
                    }
            }
            if draft.type != "draw" { bodyFields }
            reminderChip
            metaRow
        }
        .padding(16)
        .frame(width: draft.type == "draw" ? 640 : 560)
        .noteSurface(draft.color, client: store.client, palette: p, radius: 10)
        .shadow(color: .black.opacity(0.3), radius: 24, y: 8)
        .onAppear {
            focus = draft.noteID == nil ? .title : nil
            // Restore unsaved edits from the last session (notes.js `_applyDraftToNote`).
            if let saved = NoteDraftSnapshot.load(draft.id), saved != NoteDraftSnapshot(draft) {
                saved.apply(to: &draft)
                store.flash("Restored unsaved note")
            }
        }
        // Autosave the working copy, debounced (notes.js `_wireDraftAutosave`, 600 ms).
        .task(id: NoteDraftSnapshot(draft)) {
            try? await Task.sleep(for: .milliseconds(600))
            guard !Task.isCancelled, store.draft?.id == draft.id else { return }
            NoteDraftSnapshot.save(draft)
            store.liveDraft = draft
        }
        .task(id: draft.type) {
            guard draft.type == "draw", sketch.background == nil, !draft.imageURL.isEmpty else { return }
            sketch.background = await NoteImage.load(store.client, draft.imageURL)
        }
        .popover(isPresented: $pickingDate) { datePopover }
    }

    private var bodyFields: some View {
            ScrollView {
                VStack(alignment: .leading, spacing: 8) {
                    if draft.type != "todo" {
                        TextField(draft.type == "goal" ? "Description (optional)" : "Take a note...",
                                  text: $draft.content, axis: .vertical)
                            .textFieldStyle(.plain).font(.ody(12.5)).lineSpacing(2)
                            .lineLimit(4...)
                            .focused($focus, equals: .content)
                    }
                    if draft.type != "note" { checklistEditor }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
            }
            .frame(minHeight: 90, maxHeight: 420)
            .fixedSize(horizontal: false, vertical: true)
    }

    @ViewBuilder private var reminderChip: some View {
        let p = theme.palette
            if let d = NoteSchedule.parse(draft.dueDate), NoteSchedule.hasTime(draft.dueDate) {
                HStack(spacing: 4) {
                    let rep = NoteSchedule.label(draft.repeatRule, original: d)
                    Label(Self.reminderLabel(d) + (rep.isEmpty ? "" : " · " + rep), systemImage: "bell")
                        .font(.ody(10.5))
                    Button { draft.dueDate = ""; draft.repeatRule = "none" } label: {
                        Image(systemName: "xmark").font(.system(size: 8, weight: .bold))
                    }
                    .buttonStyle(.plain).help("Remove reminder").accessibilityLabel("Remove reminder")
                }
                .foregroundStyle(p.accent)
                .padding(.horizontal, 8).padding(.vertical, 3)
                .background(p.accent.opacity(0.12), in: .capsule)
            }
    }

    private func itemID(_ item: NoteItem) -> String { item.key }

    /// A drawing uploads its PNG first, then saves with that `image_url`
    /// (notes.js save handler, `_uploadCanvasAsPng`).
    private func save() {
        guard draft.type == "draw" else { store.save(draft); return }
        guard !sketch.isEmpty else { store.flash("Nothing drawn yet", symbol: "scribble"); return }
        saving = true
        Task {
            defer { saving = false }
            do {
                var d = draft
                d.imageURL = try await sketch.upload(store.client)
                store.save(d)
            } catch { store.flash("Failed to save drawing: \(AppModel.describe(error))", symbol: "exclamationmark.triangle") }
        }
    }

    // MARK: Checklist editor (notes.js _buildChecklistHtml/_wireRow)

    private var checklistEditor: some View {
        let p = theme.palette
        return VStack(alignment: .leading, spacing: 4) {
            ForEach($draft.items, id: \.key) { $item in
                let id = itemID(item)
                HStack(spacing: 7) {
                    Image(systemName: "line.3.horizontal").font(.system(size: 9)).foregroundStyle(p.muted)
                        .help("Drag to reorder")
                    Button { item.done.toggle() } label: { CheckDot(done: item.done) }
                        .buttonStyle(.plain).accessibilityLabel(item.done ? "Mark not done" : "Mark done")
                    TextField("Item...", text: $item.text)
                        .textFieldStyle(.plain).font(.ody(12.5))
                        .strikethrough(item.done, color: p.muted)
                        .foregroundStyle(item.done ? p.muted : p.fg)
                        .focused($focus, equals: .item(id))
                        .onSubmit { addItem(after: id) }
                        .onKeyPress(.tab) {
                            item.indent += NSEvent.modifierFlags.contains(.shift) ? -1 : 1
                            return .handled
                        }
                        .onKeyPress(.delete) {
                            guard item.text.isEmpty, draft.items.count > 1 else { return .ignored }
                            removeItem(id, focusPrevious: true)
                            return .handled
                        }
                    OdyIconButton(symbol: "xmark", label: "Remove item") { removeItem(id, focusPrevious: false) }
                }
                .padding(.leading, CGFloat(item.indent) * 16)
                .draggable(id)
                .dropDestination(for: String.self) { ids, _ in
                    guard let from = draft.items.firstIndex(where: { itemID($0) == ids.first }),
                          let to = draft.items.firstIndex(where: { itemID($0) == id }) else { return false }
                    withAnimation(Motion.fast) { draft.items.insert(draft.items.remove(at: from), at: to) }
                    return true
                }
            }
            Button("+ Add") { addItem(after: nil) }
                .buttonStyle(.plain).font(.ody(11)).foregroundStyle(p.muted)
        }
    }

    private func addItem(after id: String?) {
        let new = NoteItem()
        let at = id.flatMap { i in draft.items.firstIndex { itemID($0) == i } }.map { $0 + 1 } ?? draft.items.count
        draft.items.insert(new, at: at)
        focus = .item(itemID(new))
    }

    private func removeItem(_ id: String, focusPrevious: Bool) {
        guard let i = draft.items.firstIndex(where: { itemID($0) == id }) else { return }
        draft.items.remove(at: i)
        if draft.items.isEmpty { draft.items = [NoteItem()] }
        if focusPrevious { focus = .item(itemID(draft.items[max(0, i - 1)])) }
    }

    // MARK: Reminder menu (notes.js _openReminderMenu)

    private var reminderMenu: some View {
        let p = theme.palette
        let due = NoteSchedule.parse(draft.dueDate)
        return Menu {
            Section("Remind me later") {
                Button("Later today  \(NoteSchedule.laterToday().formatted(date: .omitted, time: .shortened))") { setDue(NoteSchedule.laterToday()) }
                Button("Tomorrow  \(NoteSchedule.tomorrow().formatted(date: .omitted, time: .shortened))") { setDue(NoteSchedule.tomorrow()) }
                Button("Next week  \(NoteSchedule.nextWeek().formatted(.dateTime.weekday().hour().minute()))") { setDue(NoteSchedule.nextWeek()) }
                Button("Select date and time…") {
                    customDate = due ?? NoteSchedule.tomorrow()
                    pickingDate = true
                }
            }
            if let due, NoteSchedule.hasTime(draft.dueDate) {
                Section("Repeat") { repeatOptions(due) }
                Button("Remove reminder", role: .destructive) { draft.dueDate = ""; draft.repeatRule = "none" }
            }
        } label: {
            Image(systemName: draft.dueDate.isEmpty ? "bell" : "bell.fill")
                .font(.system(size: 15))
                .foregroundStyle(draft.dueDate.isEmpty ? p.fg.opacity(0.6) : p.accent)
        }
        .menuStyle(.button).buttonStyle(.plain).menuIndicator(.hidden)
        .frame(width: 28, height: 28)
        .help("Remind me").accessibilityLabel("Remind me")
    }

    @ViewBuilder private func repeatOptions(_ due: Date) -> some View {
        let norm = NoteSchedule.normalize(draft.repeatRule, original: due)
        let cal = Calendar.current
        let wd = cal.component(.weekday, from: due) - 1
        let day = cal.component(.day, from: due)
        let nth = (day + 6) / 7
        let isLast = cal.component(.month, from: cal.date(byAdding: .day, value: 7, to: due)!) != cal.component(.month, from: due)
        let check = { (v: String, title: String) in Button { setRepeat(v) } label: {
            if norm == v { Label(title, systemImage: "checkmark") } else { Text(title) }
        } }
        check("none", "Doesn't repeat")
        check("daily", "Daily")
        Menu("Weekly") {
            ForEach(0..<7) { w in check("weekly:\(w)", "On \(NoteSchedule.weekdays[w])s") }
        }
        Menu("Monthly") {
            check("monthly:day:\(day)", "On day \(day)")
            if nth <= 4 { check("monthly:nth:\(nth):\(wd)", NoteSchedule.label("monthly:nth:\(nth):\(wd)", original: due)) }
            if isLast { check("monthly:last:\(wd)", NoteSchedule.label("monthly:last:\(wd)", original: due)) }
        }
        check("yearly", "Yearly")
    }

    private var datePopover: some View {
        VStack(alignment: .trailing, spacing: 10) {
            DatePicker("", selection: $customDate, in: Date.now..., displayedComponents: [.date, .hourAndMinute])
                .datePickerStyle(.graphical).labelsHidden()
            OdyButton("Set reminder", prominent: true) {
                setDue(customDate)
                pickingDate = false
            }
        }
        .padding(12)
    }

    private func setDue(_ d: Date) { draft.dueDate = NoteSchedule.format(d) }

    /// Weekly/monthly rules snap the date forward to the next matching slot.
    private func setRepeat(_ v: String) {
        if let cur = NoteSchedule.parse(draft.dueDate), let snapped = NoteSchedule.snap(cur, to: v) {
            draft.dueDate = NoteSchedule.format(snapped)
        }
        draft.repeatRule = v
    }

    static func reminderLabel(_ d: Date) -> String {
        let cal = Calendar.current
        let time = d.formatted(date: .omitted, time: .shortened)
        if cal.isDateInToday(d) { return "Today, \(time)" }
        if cal.isDateInTomorrow(d) { return "Tomorrow, \(time)" }
        return "\(d.formatted(.dateTime.month(.abbreviated).day())), \(time)"
    }

    // MARK: Meta row

    private var metaRow: some View {
        let p = theme.palette
        return VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 10) {
                NoteTypeToggle(type: Binding(get: { draft.type }, set: { draft.switchType($0) }),
                               options: [("note", "Note", "text.alignleft"), ("todo", "Todo", "checklist"), ("draw", "Draw", "scribble")]
                                   + (draft.original?.noteType == "goal" ? [("goal", "Goal", "sparkle")] : []))
                OdyIconButton(symbol: uploading ? "hourglass" : "photo", label: "Attach photo") {
                    Task {
                        uploading = true
                        defer { uploading = false }
                        do { if let path = try await pickAndUploadImage(store.client) { draft.imageURL = path } }
                        catch { store.flash("Upload failed: \(AppModel.describe(error))", symbol: "exclamationmark.triangle") }
                    }
                }
                NoteColorDots(client: store.client, current: draft.color) { draft.color = $0 }
                TextField("#tag1 #tag2", text: $draft.tags)
                    .textFieldStyle(.plain).font(.ody(11)).foregroundStyle(p.accent)
                    .help("Tag(s) — space-separated")
            }
            HStack(spacing: 8) {
                if draft.noteID != nil {
                    OdyButton("Archive") {
                        store.closeEditor()
                        if let n = draft.original { store.archive(n) }
                    }
                    OdyButton("Delete") { store.deleteFromEditor(draft) }
                }
                Spacer()
                OdyButton("Cancel") { store.closeEditor() }
                    .keyboardShortcut(.cancelAction)
                OdyButton(saving ? "Saving…" : draft.noteID == nil ? "Save" : "Update", prominent: true) { save() }
                    .keyboardShortcut(.return, modifiers: .command)
                    .disabled(saving)
            }
        }
    }
}
