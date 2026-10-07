import Foundation
import Synchronization
import Testing
@testable import OdysseusKit

/// Own stub so this suite can run in parallel with ClientTests' shared one.
final class CalendarEventsStub: URLProtocol {
    struct Captured: Sendable { var request: URLRequest; var body: Data }
    static let state = Mutex<(status: Int, body: Data, captured: [Captured])>((200, Data(), []))

    static func reply(_ json: String, status: Int = 200) { state.withLock { $0 = (status, Data(json.utf8), []) } }
    static var last: Captured? { state.withLock { $0.captured.last } }
    static var lastJSON: [String: Any] {
        (try? JSONSerialization.jsonObject(with: last?.body ?? Data())) as? [String: Any] ?? [:]
    }

    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
    override func stopLoading() {}

    override func startLoading() {
        var body = request.httpBody ?? Data()
        if let stream = request.httpBodyStream {
            stream.open()
            var buf = [UInt8](repeating: 0, count: 4096)
            while stream.hasBytesAvailable {
                let n = stream.read(&buf, maxLength: buf.count)
                if n <= 0 { break }
                body.append(buf, count: n)
            }
            stream.close()
        }
        let captured = Captured(request: request, body: body)
        let (status, reply) = Self.state.withLock { s in s.captured.append(captured); return (s.status, s.body) }
        let response = HTTPURLResponse(url: request.url!, statusCode: status, httpVersion: "HTTP/1.1", headerFields: [:])!
        client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
        client?.urlProtocol(self, didLoad: reply)
        client?.urlProtocolDidFinishLoading(self)
    }
}

@Suite(.serialized) struct CalendarEventsTests {
    let client: OdysseusClient = {
        let config = URLSessionConfiguration.ephemeral
        config.protocolClasses = [CalendarEventsStub.self]
        return OdysseusClient(baseURL: URL(string: "http://odysseus.test:7860")!, configuration: config)
    }()

    @Test func retimeSendsOnlyTheTimes() async throws {
        CalendarEventsStub.reply(#"{"ok": true}"#)
        try await client.retimeCalendarEvent(uid: "a1", dtstart: nil, dtend: "2026-10-06T11:00:00+02:00")
        let last = try #require(CalendarEventsStub.last)
        #expect(last.request.httpMethod == "PUT")
        #expect(last.request.url?.path == "/api/calendar/events/a1")
        #expect(CalendarEventsStub.lastJSON as NSDictionary == ["dtend": "2026-10-06T11:00:00+02:00"] as NSDictionary)
    }

    @Test func quickParsePostsTextAndZone() async throws {
        CalendarEventsStub.reply("""
        {"ok": true, "event": {"summary": "Lunch with Sam", "dtstart": "2026-10-09T13:00:00", "dtend": "2026-10-09T14:00:00",
         "all_day": false, "location": "Downtown", "description": ""}, "confidence": 0.9}
        """)
        let tz = TimeZone(identifier: "Europe/Stockholm")!
        let e = try await client.quickParseCalendarEvent("lunch with sam friday 1pm", timeZone: tz,
                                                        now: Date(timeIntervalSince1970: 1_791_000_000))
        #expect(e.summary == "Lunch with Sam" && e.allDay == false && e.location == "Downtown")
        let body = CalendarEventsStub.lastJSON
        #expect(CalendarEventsStub.last?.request.url?.path == "/api/calendar/quick-parse")
        #expect(body["text"] as? String == "lunch with sam friday 1pm")
        #expect(body["tz"] as? String == "Europe/Stockholm")
        #expect(body["tz_offset"] as? Int == 120)
        CalendarEventsStub.reply(#"{"ok": false, "error": "No LLM endpoint configured"}"#)
        await #expect(throws: OdysseusError.http(status: 200, body: "No LLM endpoint configured")) {
            _ = try await client.quickParseCalendarEvent("x")
        }
    }

    @Test func decodesEventsFromTheListRoute() async throws {
        // Shape of routes/calendar_routes.py _event_to_dict + an expanded occurrence.
        CalendarEventsStub.reply("""
        {"events": [
          {"uid": "a1", "summary": "Standup", "dtstart": "2026-10-06T16:00:00Z", "dtend": "2026-10-06T16:30:00Z",
           "all_day": false, "is_utc": true, "description": "", "location": "Room 5", "rrule": "",
           "recurrence_exdates": [], "calendar": "Personal", "calendar_href": "cal-1", "color": "#5b8abf",
           "event_type": null, "importance": "normal"},
          {"uid": "r1::2026-10-07", "summary": "Gym", "dtstart": "2026-10-07", "dtend": "2026-10-07", "all_day": true,
           "description": "", "location": "", "rrule": "FREQ=DAILY", "calendar_href": "cal-1", "color": ""}
        ]}
        """)
        let events = try await client.calendarEventDetails(start: "2026-10-05", end: "2026-10-09")
        let url = try #require(CalendarEventsStub.last?.request.url)
        #expect(url.path == "/api/calendar/events")
        #expect(url.query == "end=2026-10-09&start=2026-10-05")
        #expect(events.map(\.uid) == ["a1", "r1::2026-10-07"])
        #expect(events[0].calendarHref == "cal-1" && events[0].location == "Room 5" && !events[0].allDay)
        #expect(events[1].allDay && events[1].rrule == "FREQ=DAILY")
    }

    @Test func createSendsSnakeCaseJSON() async throws {
        CalendarEventsStub.reply(#"{"ok": true, "uid": "new-1"}"#)
        let uid = try await client.createCalendarEvent(.init(summary: "Lunch", dtstart: "2026-10-06T12:00:00-04:00",
                                                             dtend: "2026-10-06T13:00:00-04:00", allDay: false,
                                                             rrule: "FREQ=WEEKLY", calendarHref: "cal-1"))
        let req = try #require(CalendarEventsStub.last)
        #expect(req.request.httpMethod == "POST" && req.request.url?.path == "/api/calendar/events")
        let body = CalendarEventsStub.lastJSON
        #expect(body["all_day"] as? Bool == false)
        #expect(body["calendar_href"] as? String == "cal-1")
        #expect(body["dtstart"] as? String == "2026-10-06T12:00:00-04:00")
        #expect(body["rrule"] as? String == "FREQ=WEEKLY")
        #expect(body["color"] as? String == "")
        #expect(uid == "new-1")
    }

    @Test func updateTargetsTheOccurrenceAndOmitsCalendar() async throws {
        CalendarEventsStub.reply(#"{"ok": true}"#)
        try await client.updateCalendarEvent(uid: "r1::2026-10-07", .init(summary: "Gym", dtstart: "2026-10-07",
                                                                          dtend: "2026-10-07", allDay: true, calendarHref: "x"))
        let req = try #require(CalendarEventsStub.last)
        #expect(req.request.httpMethod == "PUT")
        #expect(req.request.url?.path == "/api/calendar/events/r1::2026-10-07")
        #expect(CalendarEventsStub.lastJSON["calendar_href"] == nil)
    }

    @Test func deleteOccurrenceUsesScopeAndTreats404AsDone() async throws {
        CalendarEventsStub.reply(#"{"detail": "Event not found"}"#, status: 404)
        try await client.deleteCalendarEvent(uid: "r1::2026-10-07", occurrenceOnly: true)
        let req = try #require(CalendarEventsStub.last)
        #expect(req.request.httpMethod == "DELETE")
        #expect(req.request.url?.query == "scope=occurrence")

        CalendarEventsStub.reply(#"{"detail": "boom"}"#, status: 500)
        await #expect(throws: OdysseusError.self) { try await client.deleteCalendarEvent(uid: "a1") }
    }

    @Test func calendarRoutesUseQueryParameters() async throws {
        CalendarEventsStub.reply(##"{"ok": true, "id": "c9", "name": "Work", "color": "#4caf50"}"##)
        let id = try await client.createCalendarCollection(name: "Work & home", color: "#4caf50")
        let url = try #require(CalendarEventsStub.last?.request.url)
        #expect(id == "c9")
        #expect(URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems
            == [.init(name: "name", value: "Work & home"), .init(name: "color", value: "#4caf50")])
    }

    @Test func caldavAccountsAndTest() async throws {
        CalendarEventsStub.reply(#"{"accounts": [{"id": "acc1", "label": "Work", "url": "https://dav.example.com/", "username": "me", "has_password": true}]}"#)
        let accounts = try await client.caldavAccounts()
        #expect(accounts.first?.label == "Work" && accounts.first?.hasPassword == true)

        CalendarEventsStub.reply(#"{"ok": false, "error": "Auth failed — check username/password"}"#)
        let result = try await client.testCalDAV(url: "https://dav.example.com/", username: "me", password: "", accountID: "acc1")
        #expect(!result.ok && result.error?.hasPrefix("Auth failed") == true)
        // Blank password → the server falls back to the saved account's.
        #expect(CalendarEventsStub.lastJSON["account_id"] as? String == "acc1")

        CalendarEventsStub.reply(#"{"ok": true, "id": "acc2"}"#)
        let id = try await client.addCalDAVAccount(label: "Home", url: "https://dav.example.com/home/", username: "me", password: "pw")
        #expect(id == "acc2" && CalendarEventsStub.lastJSON["password"] as? String == "pw")
    }

    @Test func reminderIsATodoNoteWithUTCDue() async throws {
        CalendarEventsStub.reply(#"{"id": "n1", "title": "Reminder: Lunch", "due_date": "2026-10-06T15:45:00Z", "items": [{"text": "Lunch — Tue"}]}"#)
        let note = try await client.createCalendarReminder(summary: "Lunch", text: "Lunch — Tue",
                                                           due: Date(timeIntervalSince1970: 1_791_301_500))
        let body = CalendarEventsStub.lastJSON
        #expect(CalendarEventsStub.last?.request.url?.path == "/api/notes")
        #expect(body["label"] as? String == "calendar" && body["note_type"] as? String == "todo")
        #expect(body["due_date"] as? String == "2026-10-06T15:45:00Z")
        #expect(note.id == "n1" && note.items?.first?.text == "Lunch — Tue")
    }
}
