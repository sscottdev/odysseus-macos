import AppKit
import Foundation
import OdysseusKit
import Testing
@testable import Odysseus

private func note(_ json: String) -> Note {
    let d = JSONDecoder()
    d.keyDecodingStrategy = .convertFromSnakeCase
    return try! d.decode(Note.self, from: Data(json.utf8))
}

@MainActor private func store(_ notes: [Note]) -> NotesStore {
    let s = NotesStore(client: OdysseusClient(baseURL: URL(string: "http://127.0.0.1:9")!))
    s.notes = notes
    return s
}

private let fixtures = [
    note(#"{"id":"a","title":"Old","note_type":"note","sort_order":5,"updated_at":"2026-01-01"}"#),
    note(#"{"id":"b","title":"Pinned","note_type":"note","pinned":true,"sort_order":9}"#),
    note(#"{"id":"c","title":"Groceries","note_type":"todo","label":"home","sort_order":1,"items":[{"text":"eggs","done":false}]}"#),
    note(#"{"id":"d","title":"Due","note_type":"note","label":"reminder","due_date":"2020-01-01T09:00","sort_order":7}"#),
    note(#"{"id":"e","title":"Goal","note_type":"goal","sort_order":2,"items":[{"text":"s1","done":true},{"text":"s2","done":false}]}"#),
]

@MainActor @Test func sortsPinnedThenFiredRemindersThenManualOrder() {
    #expect(store(fixtures).visible.map(\.id) == ["b", "d", "c", "e", "a"])
}

@MainActor @Test func filtersAndSearch() {
    let s = store(fixtures)
    s.search = "EGGS"
    #expect(s.visible.map(\.id) == ["c"])
    s.search = ""
    s.label = "home"
    #expect(s.visible.map(\.id) == ["c"])
    s.label = nil
    s.toggleFilter(.unlabeled)
    #expect(Set(s.visible.map(\.id)) == ["a", "b", "d", "e"])  // "reminder" is not a visible tag
    s.toggleFilter(.today)
    #expect(s.visible.map(\.id) == ["e"] && NotesStore.nextStep(s.visible[0]) == 1)
    // Reminders chip: all -> only -> all -> none.
    s.filter = nil
    s.tapRemindersChip(); #expect(s.visible.map(\.id) == ["d"])
    s.tapRemindersChip(); #expect(s.filter == nil)
    s.tapRemindersChip(); #expect(!s.visible.contains { $0.id == "d" })
    #expect(s.allTags == ["home"] && s.pastReminders.map(\.id) == ["d"])
}

@Test func draftTypeSwitchKeepsBothSides() {
    var d = NoteDraft(type: "note")
    d.content = "milk\n\neggs"
    d.switchType("todo")
    #expect(d.items.map(\.text) == ["milk", "eggs"])
    d.items[0].done = true
    d.switchType("note")
    #expect(d.content == "milk\n\neggs")  // typed text survives the round trip
    var t = NoteDraft(type: "todo")
    t.items = [NoteItem(text: "a"), NoteItem(text: "b")]
    t.switchType("note")
    #expect(t.content == "a\nb")
}

/// Drives the store against a running backend, the same calls the UI makes.
/// Opt-in: `NOTES_LIVE_URL=http://127.0.0.1:7884 swift test --filter liveBackend`.
@MainActor @Test(.enabled(if: ProcessInfo.processInfo.environment["NOTES_LIVE_URL"] != nil))
func liveBackendFlow() async throws {
    let client = OdysseusClient(baseURL: URL(string: ProcessInfo.processInfo.environment["NOTES_LIVE_URL"]!)!)
    let s = NotesStore(client: client)
    await s.load()
    func waitFor(_ cond: () -> Bool) async { for _ in 0..<50 where !cond() { try? await Task.sleep(for: .milliseconds(100)) } }

    // Create a checklist with tags and a weekly reminder through the editor's save path.
    var d = NoteDraft(type: "todo", title: "Live test \(UUID().uuidString.prefix(4))")
    d.items = [NoteItem(text: "first"), NoteItem(text: "second", indent: 1), NoteItem()]
    d.tags = "#live errands"
    d.dueDate = NoteSchedule.format(NoteSchedule.tomorrow())
    d.repeatRule = "weekly:\(Calendar.current.component(.weekday, from: NoteSchedule.tomorrow()) - 1)"
    s.save(d)
    await waitFor { s.notes.contains { $0.title == d.title } }
    let created = try #require(s.notes.first { $0.title == d.title })
    #expect(created.items?.map(\.text) == ["first", "second"] && created.items?[1].indent == 1)
    #expect(created.tags == ["live", "errands"] && created.isReminder && created.repeatRule == d.repeatRule)

    // Pin, tick an item, search, archive, then confirm the server state.
    s.togglePin(created)
    s.toggleItem(s.notes.first { $0.id == created.id }!, 0)
    s.search = "SECOND"
    #expect(s.visible.contains { $0.id == created.id })
    s.search = ""
    try await Task.sleep(for: .milliseconds(500))
    let server = try #require(try await client.notes().first { $0.id == created.id })
    #expect(server.pinned && server.items?[0].done == true)

    s.archive(server)
    try await Task.sleep(for: .milliseconds(500))
    #expect(try await client.notes(archived: true).contains { $0.id == created.id })
    try await client.deleteNote(id: created.id)
}

@MainActor @Test func draftAutosaveRoundTripsAndSkipsEmpty() throws {
    let defaults = try #require(UserDefaults(suiteName: "notes-draft-test-\(UUID().uuidString)"))
    var d = NoteDraft(type: "note")
    NoteDraftSnapshot.save(d, defaults: defaults)
    #expect(NoteDraftSnapshot.load(d.id, defaults: defaults) == nil)  // empty drafts aren't kept
    d.title = "Groceries"
    d.content = "milk"
    NoteDraftSnapshot.save(d, defaults: defaults)
    var restored = NoteDraft(type: "todo")
    try #require(NoteDraftSnapshot.load("__new__", defaults: defaults)).apply(to: &restored)
    #expect(restored.title == "Groceries" && restored.content == "milk" && restored.type == "note")
    NoteDraftSnapshot.clear(d.id, defaults: defaults)
    #expect(NoteDraftSnapshot.load(d.id, defaults: defaults) == nil)
}

@MainActor @Test func sketchRendersA2xPNG() throws {
    let s = NoteSketch()
    #expect(s.isEmpty)
    s.begin(at: CGPoint(x: 10, y: 10)); s.extend(to: CGPoint(x: 100, y: 80))
    s.tool = .circle
    s.begin(at: CGPoint(x: 300, y: 160)); s.extend(to: CGPoint(x: 330, y: 160)); s.extend(to: CGPoint(x: 340, y: 160))
    #expect(s.marks.count == 2 && s.marks[1].points.count == 2)
    s.tool = .text
    s.begin(at: CGPoint(x: 20, y: 200)); s.draftText = "hi"; s.commitText()
    #expect(s.marks.last?.text == "hi" && s.typing == nil)
    let png = try #require(s.pngData())
    let rep = try #require(NSBitmapImageRep(data: png))
    #expect(rep.pixelsWide == 1200 && rep.pixelsHigh == 640)
    s.undo()
    #expect(s.marks.count == 2)
}
