import Foundation
import Synchronization
import Testing
@testable import OdysseusKit

/// Own stub so these run in parallel with ClientTests' shared StubProtocol.
final class NotesStub: URLProtocol {
    static let state = Mutex<(body: Data, captured: [(URLRequest, Data)])>((Data(), []))
    static var last: (URLRequest, Data)? { state.withLock { $0.captured.last } }
    static func reply(_ json: String) { state.withLock { $0 = (Data(json.utf8), []) } }

    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
    override func stopLoading() {}
    override func startLoading() {
        var body = request.httpBody ?? Data()
        if let s = request.httpBodyStream {
            s.open()
            var buf = [UInt8](repeating: 0, count: 4096)
            while s.hasBytesAvailable { let n = s.read(&buf, maxLength: buf.count); if n <= 0 { break }; body.append(buf, count: n) }
            s.close()
        }
        let reply = Self.state.withLock { st in st.captured.append((request, body)); return st.body }
        client?.urlProtocol(self, didReceive: HTTPURLResponse(url: request.url!, statusCode: 200, httpVersion: nil, headerFields: nil)!,
                            cacheStoragePolicy: .notAllowed)
        client?.urlProtocol(self, didLoad: reply)
        client?.urlProtocolDidFinishLoading(self)
    }
}

/// A real `_note_to_dict` row (routes/note/note_routes.py:62).
let noteJSON = #"""
{"id":"n1","owner":null,"title":"Groceries","content":null,
 "items":[{"id":"a","text":"milk","done":true,"indent":0},{"id":"b","text":"eggs","done":false,"agent_status":"running"}],
 "note_type":"todo","color":"green","label":"home #errands reminder","pinned":true,"archived":false,
 "due_date":"2026-10-07T08:00","source":"user","session_id":null,"sort_order":-2,"image_url":null,
 "repeat":"weekly:3","ai_classification":null,"ai_content_hash":null,"agent_session_id":null,
 "created_at":"2026-10-06T10:00:00","updated_at":"2026-10-06T10:00:00"}
"""#

@Suite(.serialized) struct NotesTests {
    let client: OdysseusClient = {
        let config = URLSessionConfiguration.ephemeral
        config.protocolClasses = [NotesStub.self]
        return OdysseusClient(baseURL: URL(string: "http://odysseus.test")!, configuration: config)
    }()

    @Test func listDecodesAndQueriesArchive() async throws {
        NotesStub.reply(#"{"notes":[\#(noteJSON)]}"#)
        let notes = try await client.notes(archived: true)
        #expect(NotesStub.last?.0.url?.absoluteString == "http://odysseus.test/api/notes?archived=true")
        let n = try #require(notes.first)
        #expect(n.noteType == "todo" && n.pinned && n.sortOrder == -2 && n.repeatRule == "weekly:3")
        #expect(n.items?.map(\.text) == ["milk", "eggs"])
        #expect(n.items?[0].done == true)
        #expect(n.tags == ["home", "errands"])
        #expect(n.isReminder)
        #expect(n.reminderText.body == "Pending (1):\n- eggs")
        #expect(n.copyText == "Groceries\n\n- [x] milk\n- [ ] eggs")
    }

    @Test func updateSendsSnakeCaseAndKeepsUnknownItemFields() async throws {
        NotesStub.reply(noteJSON)
        let n: Note = try client.decode(Data(noteJSON.utf8))
        var items = try #require(n.items)
        items[1].done = true
        try await client.updateNote(id: "n1", NotePatch(items: items, dueDate: "", repeatRule: "none"))
        let (req, body) = try #require(NotesStub.last)
        #expect(req.httpMethod == "PUT" && req.url?.path == "/api/notes/n1")
        let json = try #require(try JSONSerialization.jsonObject(with: body) as? [String: Any])
        #expect(json["due_date"] as? String == "")
        #expect(json["title"] == nil)
        let sent = try #require(json["items"] as? [[String: Any]])
        #expect(sent[1]["done"] as? Bool == true)
        #expect(sent[1]["agent_status"] as? String == "running")
    }

    @Test func reorderAndFireReminder() async throws {
        NotesStub.reply(#"{"ok":true,"count":2}"#)
        try await client.reorderNotes(ids: ["a", "b"])
        #expect(String(decoding: NotesStub.last!.1, as: UTF8.self) == #"{"ids":["a","b"]}"#)
        NotesStub.reply(#"{"synthesis":"Buy eggs","email_sent":false}"#)
        let r = try await client.fireReminder(noteID: "n1")
        #expect(r.synthesis == "Buy eggs")
        #expect(String(decoding: NotesStub.last!.1, as: UTF8.self) == #"{"note_id":"n1"}"#)
    }
}

struct NoteScheduleTests {
    let d = { NoteSchedule.parse($0)! }  // local time

    @Test func parsesAndFormats() {
        #expect(NoteSchedule.format(d("2026-10-06T09:05")) == "2026-10-06T09:05")
        #expect(NoteSchedule.hasTime("2026-10-06T09:05") && !NoteSchedule.hasTime("2026-10-06"))
        #expect(NoteSchedule.parse("2026-10-06") != nil)
    }

    @Test func presets() {
        let now = d("2026-10-06T10:00")  // a Tuesday
        #expect(NoteSchedule.format(NoteSchedule.laterToday(now)) == "2026-10-06T18:00")
        #expect(NoteSchedule.format(NoteSchedule.laterToday(d("2026-10-06T17:30"))) == "2026-10-06T20:30")
        #expect(NoteSchedule.format(NoteSchedule.tomorrow(now)) == "2026-10-07T08:00")
        #expect(NoteSchedule.format(NoteSchedule.nextWeek(now)) == "2026-10-12T08:00")
    }

    @Test func advancesRecurring() {
        let now = d("2026-10-06T10:00")
        #expect(NoteSchedule.advance("2026-10-06T09:00", repeat: "daily", now: now) == "2026-10-07T09:00")
        #expect(NoteSchedule.advance("2026-09-01T09:00", repeat: "weekly:1", now: now) == "2026-10-12T09:00")
        #expect(NoteSchedule.advance("2026-01-31T09:00", repeat: "monthly:day:31", now: now) == "2026-10-31T09:00")
        #expect(NoteSchedule.advance("2026-09-08T09:00", repeat: "monthly:nth:2:2", now: now) == "2026-10-13T09:00")
        #expect(NoteSchedule.advance("2026-09-29T09:00", repeat: "monthly:last:2", now: now) == "2026-10-27T09:00")
        #expect(NoteSchedule.advance("2025-10-01T09:00", repeat: "yearly", now: now) == "2027-10-01T09:00")
        #expect(NoteSchedule.advance("2026-10-06T09:00", repeat: "none", now: now) == nil)
        // Legacy bare value uses the original date's weekday (2026-09-02 is a Wednesday).
        #expect(NoteSchedule.advance("2026-09-02T09:00", repeat: "weekly", now: now) == "2026-10-07T09:00")
    }

    @Test func snapsAndLabels() {
        let now = d("2026-10-06T10:00")
        #expect(NoteSchedule.snap(d("2026-10-06T08:00"), to: "weekly:5", now: now).map(NoteSchedule.format) == "2026-10-09T08:00")
        #expect(NoteSchedule.snap(d("2026-10-06T08:00"), to: "monthly:day:6", now: now).map(NoteSchedule.format) == "2026-11-06T08:00")
        #expect(NoteSchedule.snap(d("2026-10-06T08:00"), to: "daily", now: now) == nil)
        let tue = d("2026-10-13T08:00")
        #expect(NoteSchedule.label("weekly:2", original: tue) == "Weekly on Tuesdays")
        #expect(NoteSchedule.label("monthly_nth_weekday", original: tue) == "Monthly on 2nd Tuesday")
        #expect(NoteSchedule.label("monthly:last:5", original: tue) == "Monthly on last Friday")
        #expect(NoteSchedule.label("none", original: tue) == "")
    }
}
