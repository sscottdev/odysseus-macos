import AppKit
import Observation
import OdysseusKit
import SwiftUI
import UserNotifications

extension NoteItem {
    var key: String { fields["id"]?.stringValue ?? "" }
}

/// The editor's working copy (web: the `.note-form`). Keeps content and items side
/// by side so flipping Note <-> Todo restores what was typed in each (notes.js stashes).
struct NoteDraft: Identifiable {
    var id: String { noteID ?? "__new__" }
    var noteID: String?
    var title = ""
    var type = "todo"
    var content = ""
    var items: [NoteItem] = [NoteItem()]
    var color = ""
    var tags = ""
    var dueDate = ""
    var repeatRule = "none"
    var imageURL = ""
    var original: Note?

    init(type: String, title: String = "") {
        self.type = type
        self.title = title
    }

    init(_ n: Note) {
        noteID = n.id
        title = n.title
        type = n.noteType == "checklist" ? "todo" : n.noteType
        content = n.content ?? ""
        items = (n.items?.isEmpty ?? true) ? [NoteItem()] : n.items!.map { item in
            var item = item  // rows need a stable id to edit/reorder; the web adds one on save too
            if item.key.isEmpty { item.fields["id"] = NoteItem().fields["id"] }
            return item
        }
        color = n.color ?? ""
        tags = n.tags.map { "#" + $0 }.joined(separator: " ")
        dueDate = n.dueDate ?? ""
        repeatRule = n.repeatRule ?? "none"
        imageURL = n.imageUrl ?? ""
        original = n
    }

    /// Switch type, deriving the other side when it's empty (notes.js type-pill handler).
    mutating func switchType(_ t: String) {
        let filled = items.filter { !$0.text.trimmingCharacters(in: .whitespaces).isEmpty }
        if t == "todo", filled.isEmpty, !content.isEmpty {
            items = content.split(separator: "\n").map { NoteItem(text: $0.trimmingCharacters(in: .whitespaces)) }
                .filter { !$0.text.isEmpty }
            if items.isEmpty { items = [NoteItem()] }
        } else if t == "note", content.isEmpty {
            content = filled.map(\.text).joined(separator: "\n")
        }
        type = t
    }
}

/// Notes state and actions (static/js/notes.js). Mutations are optimistic: local
/// state changes first, and a failed request reloads from the server.
@MainActor @Observable
final class NotesStore {
    enum Filter: Equatable { case unlabeled, today, goals, reminders, noReminders }
    struct Toast: Identifiable {
        let id = UUID()
        var text: String
        var symbol = "checkmark"
        var undo: (() -> Void)?
    }
    struct Confirm: Identifiable {
        let id = UUID()
        var title: String
        var action: () -> Void
    }

    let client: OdysseusClient
    private(set) var phase: LoadState<Void> = .loading
    var notes: [Note] = []
    var showingArchived = false
    var search = ""
    var label: String?
    var filter: Filter?
    @ObservationIgnored private var nextReminderFilter: Filter = .reminders
    var grid = UserDefaults.standard.string(forKey: "notes.view") != "list" {
        didSet { UserDefaults.standard.set(grid ? "grid" : "list", forKey: "notes.view") }
    }
    var selecting = false
    var selected: Set<String> = []
    var draft: NoteDraft?
    /// The editor's latest working copy (autosaved), so leaving Notes can commit it.
    @ObservationIgnored var liveDraft: NoteDraft?
    var toast: Toast?
    var confirm: Confirm?
    /// Cards whose reminder fired while open; the glow clears on interaction.
    var glowing: Set<String> = []

    init(client: OdysseusClient) { self.client = client }

    // MARK: Loading

    func load() async {
        do {
            let fresh = try await client.notes(archived: showingArchived)
            notes = fresh
            phase = .loaded(())
            if !showingArchived { NoteReminders.sync(fresh) }
        } catch {
            if case .loaded = phase { flash(AppModel.describe(error), symbol: "exclamationmark.triangle") }
            else { phase = .failed(AppModel.describe(error)) }
        }
    }

    func toggleArchive() async {
        showingArchived.toggle()
        selected = []
        selecting = false
        phase = .loading
        await load()
    }

    /// Runs a request; on failure shows the error and reloads the server's truth.
    private func commit(_ failure: String, _ work: @escaping () async throws -> Void) {
        Task {
            do { try await work() } catch {
                flash("\(failure): \(AppModel.describe(error))", symbol: "exclamationmark.triangle")
                await load()
            }
        }
    }

    private func index(_ id: String) -> Int? { notes.firstIndex { $0.id == id } }

    // MARK: Filtering (notes.js _renderNotes / _renderLabels)

    var allTags: [String] { Set(notes.flatMap(\.tags)).sorted() }
    func count(_ f: Filter) -> Int { notes.filter { matches($0, f) }.count }

    private func matches(_ n: Note, _ f: Filter) -> Bool {
        switch f {
        case .unlabeled: n.tags.isEmpty
        case .reminders: n.isReminder
        case .noReminders: !n.isReminder
        case .goals: n.noteType == "goal"
        case .today: n.noteType == "goal" && Self.nextStep(n) != nil
        }
    }

    var pastReminders: [Note] { notes.filter { ($0.reminderDate ?? .distantFuture) <= .now } }

    var visible: [Note] {
        var list = notes
        if let label { list = list.filter { $0.tags.contains(label) } }
        if let filter { list = list.filter { matches($0, filter) } }
        let q = search.trimmingCharacters(in: .whitespaces).lowercased()
        if !q.isEmpty {
            list = list.filter { n in
                [n.title, n.content ?? "", n.label ?? ""].contains { $0.lowercased().contains(q) }
                    || (n.items ?? []).contains { $0.text.lowercased().contains(q) }
            }
        }
        if filter == .reminders {
            return list.sorted { ($0.reminderDate ?? .distantPast) < ($1.reminderDate ?? .distantPast) }
        }
        if showingArchived { return list }  // server order: newest archived first
        return list.sorted { a, b in
            if a.pinned != b.pinned { return a.pinned }
            let aDue = Self.isActiveReminder(a), bDue = Self.isActiveReminder(b)
            if aDue != bDue { return aDue }
            if a.sortOrder != b.sortOrder { return a.sortOrder < b.sortOrder }
            return (a.updatedAt ?? "") > (b.updatedAt ?? "")
        }
    }

    /// A reminder that has gone off and still has open work ranks under the pins.
    static func isActiveReminder(_ n: Note) -> Bool {
        guard let d = n.reminderDate, d <= .now, !n.archived else { return false }
        return !(n.hasItems && !(n.items ?? []).isEmpty && (n.items ?? []).allSatisfy(\.done))
    }

    static func nextStep(_ n: Note) -> Int? { n.items?.firstIndex { !$0.done } }

    /// The reminders chip cycles all -> only reminders -> all -> no reminders.
    func tapRemindersChip() {
        label = nil
        if filter == nil {
            filter = nextReminderFilter
            nextReminderFilter = nextReminderFilter == .reminders ? .noReminders : .reminders
        } else {
            filter = nil
        }
    }

    func toggleFilter(_ f: Filter) {
        label = nil
        filter = filter == f ? nil : f
    }

    // MARK: Card actions

    func togglePin(_ n: Note) {
        guard let i = index(n.id) else { return }
        notes[i].pinned.toggle()
        let pinned = notes[i].pinned
        commit("Failed to pin") { try await self.client.updateNote(id: n.id, NotePatch(pinned: pinned)) }
    }

    func setColor(_ n: Note, _ color: String) {
        guard let i = index(n.id) else { return }
        notes[i].color = color
        commit("Failed to set colour") { try await self.client.updateNote(id: n.id, NotePatch(color: color)) }
    }

    func setItems(_ id: String, _ items: [NoteItem]) {
        guard let i = index(id) else { return }
        notes[i].items = items
        commit("Failed to update items") { try await self.client.updateNote(id: id, NotePatch(items: items)) }
    }

    func toggleItem(_ n: Note, _ idx: Int) {
        guard var items = n.items, items.indices.contains(idx) else { return }
        items[idx].done.toggle()
        setItems(n.id, items)
        if items.allSatisfy(\.done) { flash("All done", symbol: "sparkles") }
    }

    func archive(_ n: Note) {
        guard let i = index(n.id) else { return }
        let removed = notes.remove(at: i)
        selected.remove(n.id)
        let undo = { [weak self] in
            guard let self else { return }
            notes.insert(removed, at: min(i, notes.count))
            commit("Undo failed") { try await self.client.updateNote(id: n.id, NotePatch(archived: false)) }
            toast = nil
        }
        commit("Failed to archive") { try await self.client.updateNote(id: n.id, NotePatch(archived: true)) }
        flash("Archived", symbol: "archivebox", undo: undo)
        NoteReminders.cancel(n.id)
    }

    func unarchive(_ n: Note) {
        notes.removeAll { $0.id == n.id }
        commit("Failed to unarchive") { try await self.client.updateNote(id: n.id, NotePatch(archived: false)) }
        flash("Unarchived", symbol: "arrow.uturn.backward")
    }

    func delete(_ n: Note) {
        notes.removeAll { $0.id == n.id }
        selected.remove(n.id)
        NoteReminders.cancel(n.id)
        commit("Failed to delete") { try await self.client.deleteNote(id: n.id) }
        flash("Deleted", symbol: "trash")
    }

    func copy(_ n: Note) {
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(n.copyText, forType: .string)
        let count = (n.items ?? []).filter { !$0.text.isEmpty }.count
        flash(n.hasItems ? "Copied \(count) items" : "Copied", symbol: "doc.on.doc")
    }

    /// Drag-reorder: move `id` to `target`'s slot and persist the visible order.
    func move(_ id: String, onto target: String) {
        guard id != target else { return }
        var order = visible.map(\.id)
        guard let a = order.firstIndex(of: id), let b = order.firstIndex(of: target) else { return }
        order.remove(at: a)
        order.insert(id, at: b)
        for (pos, nid) in order.enumerated() { if let i = index(nid) { notes[i].sortOrder = pos } }
        commit("Failed to reorder") { try await self.client.reorderNotes(ids: order) }
    }

    // MARK: Select mode

    func bulkArchive() {
        let ids = selected
        notes.removeAll { ids.contains($0.id) }
        exitSelect()
        commit("Failed to archive") {
            for id in ids { try await self.client.updateNote(id: id, NotePatch(archived: true)) }
        }
        flash("Archived \(ids.count)", symbol: "archivebox")
    }

    func bulkDelete() {
        let ids = selected
        confirm = Confirm(title: "Delete \(ids.count) note\(ids.count == 1 ? "" : "s")?") { [self] in
            notes.removeAll { ids.contains($0.id) }
            exitSelect()
            ids.forEach(NoteReminders.cancel)
            commit("Failed to delete") { for id in ids { try await self.client.deleteNote(id: id) } }
            flash("Deleted \(ids.count)", symbol: "trash")
        }
    }

    func clearPastReminders() {
        let targets = pastReminders
        guard !targets.isEmpty else { return flash("No past reminders to clear") }
        confirm = Confirm(title: "Delete \(targets.count) past reminder\(targets.count == 1 ? "" : "s")?") { [self] in
            let ids = Set(targets.map(\.id))
            notes.removeAll { ids.contains($0.id) }
            commit("Failed to clear") { for id in ids { try await self.client.deleteNote(id: id) } }
            flash("Cleared \(ids.count) past reminder\(ids.count == 1 ? "" : "s")", symbol: "trash")
        }
    }

    func exitSelect() {
        selecting = false
        selected = []
    }

    // MARK: Editor

    func edit(_ n: Note) {
        glowing.remove(n.id)
        draft = NoteDraft(n)
    }

    /// Cancel: drop the editor and its autosaved draft.
    func closeEditor() {
        if let d = draft { NoteDraftSnapshot.clear(d.id) }
        draft = nil
        liveDraft = nil
    }

    /// Leaving Notes with the editor open saves it, or discards it when empty
    /// (notes.js `_commitOpenInPlaceEditor`).
    func commitOpenEditor() {
        guard let d = liveDraft ?? draft, draft != nil else { return }
        if NoteDraftSnapshot(d).isEmpty, d.imageURL.isEmpty { closeEditor() } else { save(d) }
    }

    func save(_ d: NoteDraft) {
        draft = nil
        liveDraft = nil
        NoteDraftSnapshot.clear(d.id)
        var tags = d.tags.split(whereSeparator: \.isWhitespace).map { String($0.drop { $0 == "#" }) }.filter { !$0.isEmpty }
        tags = tags.reduce(into: []) { if !$0.contains($1) { $0.append($1) } }
        if !d.dueDate.isEmpty, !tags.contains("reminder") { tags.append("reminder") }
        let items = d.items.filter { !$0.text.trimmingCharacters(in: .whitespaces).isEmpty }
        let title = d.title.trimmingCharacters(in: .whitespacesAndNewlines)
        if d.noteID == nil, title.isEmpty, d.content.isEmpty, items.isEmpty, d.imageURL.isEmpty { return }
        // Saved notes go to the top of the unpinned section.
        let minUnpinned = min(0, notes.filter { !$0.pinned && $0.id != d.noteID }.map(\.sortOrder).min() ?? 0)
        var patch = NotePatch(title: title, noteType: d.type, color: d.color, label: tags.joined(separator: " "),
                              dueDate: d.dueDate, repeatRule: d.dueDate.isEmpty ? "none" : d.repeatRule,
                              imageUrl: d.imageURL, sortOrder: minUnpinned - 1)
        if d.type == "note" || d.type == "goal" { patch.content = d.content }
        if d.type == "todo" || d.type == "goal" { patch.items = items }
        if let id = d.noteID, d.original?.dueDate != d.dueDate { NoteReminders.unfire(id) }
        Task {
            do {
                let saved = if let id = d.noteID { try await client.updateNote(id: id, patch) }
                            else { try await client.createNote(patch) }
                if let i = index(saved.id) { notes[i] = saved } else { notes.insert(saved, at: 0) }
                NoteReminders.sync(notes)
            } catch {
                flash("Save failed: \(AppModel.describe(error))", symbol: "exclamationmark.triangle")
                draft = d  // keep what was typed
            }
        }
    }

    func deleteFromEditor(_ d: NoteDraft) {
        guard let n = d.original else { return }
        confirm = Confirm(title: "Delete this note?") { [self] in
            draft = nil
            delete(n)
        }
    }

    // MARK: Agent (notes.js _agentSolveNote / _agentSolveTodoItem)

    func solveWithAgent(_ n: Note, item: Int? = nil) {
        let readOnly = "\n\nThe source note is read-only. Do not edit, replace, or update it."
        let prompt: String
        if let item, let text = n.items?[item].text.trimmingCharacters(in: .whitespaces), !text.isEmpty {
            prompt = (n.title.isEmpty ? "" : "Context (from note \"\(n.title)\").\n\n") + "Help me with this todo: \(text)" + readOnly
        } else {
            var parts = [n.title, n.content ?? ""].map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }.filter { !$0.isEmpty }
            parts += (n.items ?? []).filter { !$0.done && !$0.text.isEmpty }.map { "- " + $0.text }
            guard !parts.isEmpty else { return flash("Nothing to solve — note is empty") }
            prompt = "Help me get this done:\n\n\(parts.joined(separator: "\n"))" + readOnly
        }
        let name = "Agent: " + String((n.title.isEmpty ? (n.items?.first?.text ?? "todo") : n.title).prefix(40))
        Task {
            do {
                let sid = try await client.startNoteAgent(prompt: prompt, name: name)
                if let i = index(n.id) { notes[i].agentSessionId = sid }
                _ = try? await client.updateNote(id: n.id, NotePatch(agentSessionId: sid))
                flash("Agent working in background — open it from the Agent tag", symbol: "cpu")
            } catch {
                flash("Agent failed: \(AppModel.describe(error))", symbol: "exclamationmark.triangle")
            }
        }
    }

    // MARK: Reminders (notes.js _checkReminders / _fireReminder)

    /// Fires reminders due in the last minute and rolls recurring ones forward.
    func checkReminders(now: Date = .now) {
        guard !showingArchived else { return }
        var changed = false
        for n in notes where !n.archived && !NoteReminders.hasFired(n.id) {
            guard let due = n.reminderDate, due <= now else { continue }
            if due > now.addingTimeInterval(-60) { fire(n) }
            if let next = NoteSchedule.advance(n.dueDate!, repeat: n.repeatRule, now: now), let i = index(n.id) {
                notes[i].dueDate = next
                Task { _ = try? await client.updateNote(id: n.id, NotePatch(dueDate: next)) }
            } else {
                NoteReminders.markFired(n.id)
            }
            changed = true
        }
        if changed { NoteReminders.sync(notes) }
    }

    private func fire(_ n: Note) {
        glowing.insert(n.id)
        let text = n.reminderText
        Task {
            // Server dispatch (email/webhook/LLM line per settings); the system alert
            // itself was scheduled with UserNotifications.
            let reply = try? await client.fireReminder(noteID: n.id)
            flash("\(text.title): \(reply?.synthesis ?? text.body)", symbol: "bell.fill")
        }
    }

    // MARK: Toast

    func flash(_ text: String, symbol: String = "checkmark", undo: (() -> Void)? = nil) {
        let t = Toast(text: text, symbol: symbol, undo: undo)
        withAnimation(Motion.fast) { toast = t }
        Task {
            try? await Task.sleep(for: .seconds(undo == nil ? 3 : 6))
            if toast?.id == t.id { withAnimation(Motion.fast) { toast = nil } }
        }
    }
}

/// Local reminder alerts via UserNotifications, plus the "already fired" set the web
/// keeps in localStorage. UNUserNotificationCenter needs a bundle, so a bare
/// `swift build` binary skips alerts (the in-app toast still shows).
@MainActor
enum NoteReminders {
    private static let firedKey = "notes.firedReminders"
    private static let prefix = "note-"
    static var available: Bool { Bundle.main.bundleIdentifier != nil }

    static func hasFired(_ id: String) -> Bool { fired.contains(id) }
    static func markFired(_ id: String) { fired.insert(id) }
    static func unfire(_ id: String) { fired.remove(id) }
    private static var fired: Set<String> {
        get { Set(UserDefaults.standard.stringArray(forKey: firedKey) ?? []) }
        set { UserDefaults.standard.set(Array(newValue), forKey: firedKey) }
    }

    /// Replaces every pending note alert with one per future reminder in `notes`.
    static func sync(_ notes: [Note]) {
        guard available else { return }
        let center = UNUserNotificationCenter.current()
        let requests = notes.compactMap { n -> UNNotificationRequest? in
            guard !n.archived, let date = n.reminderDate, date > .now else { return nil }
            let content = UNMutableNotificationContent()
            (content.title, content.body) = n.reminderText
            content.sound = .default
            let parts = Calendar.current.dateComponents([.year, .month, .day, .hour, .minute], from: date)
            return UNNotificationRequest(identifier: prefix + n.id, content: content,
                                         trigger: UNCalendarNotificationTrigger(dateMatching: parts, repeats: false))
        }
        Task {
            guard (try? await center.requestAuthorization(options: [.alert, .sound])) == true else { return }
            let stale = await center.pendingNotificationRequests().map(\.identifier).filter { $0.hasPrefix(prefix) }
            center.removePendingNotificationRequests(withIdentifiers: stale)
            for r in requests { try? await center.add(r) }
        }
    }

    static func cancel(_ id: String) {
        guard available else { return }
        UNUserNotificationCenter.current().removePendingNotificationRequests(withIdentifiers: [prefix + id])
    }
}
