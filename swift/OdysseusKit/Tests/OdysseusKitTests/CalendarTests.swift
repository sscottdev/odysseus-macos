import Foundation
import Synchronization
import Testing
@testable import OdysseusKit

/// Own stub so this suite can run in parallel with ClientTests (which owns StubProtocol).
final class CalendarStub: URLProtocol {
    static let state = Mutex<(body: Data, urls: [URL])>((Data(), []))
    static func reset(_ body: String) { state.withLock { $0 = (Data(body.utf8), []) } }
    static var lastURL: URL? { state.withLock { $0.urls.last } }

    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
    override func stopLoading() {}
    override func startLoading() {
        let body = Self.state.withLock { s in s.urls.append(request.url!); return s.body }
        client?.urlProtocol(self, didReceive: HTTPURLResponse(url: request.url!, statusCode: 200, httpVersion: nil, headerFields: nil)!,
                            cacheStoragePolicy: .notAllowed)
        client?.urlProtocol(self, didLoad: body)
        client?.urlProtocolDidFinishLoading(self)
    }
}

@Suite(.serialized) struct CalendarTests {
    let client: OdysseusClient = {
        let config = URLSessionConfiguration.ephemeral
        config.protocolClasses = [CalendarStub.self]
        return OdysseusClient(baseURL: URL(string: "http://odysseus.test:7860")!, configuration: config)
    }()

    var tokyo: Calendar {
        var c = Calendar(identifier: .gregorian)
        c.timeZone = TimeZone(identifier: "Asia/Tokyo")!
        return c
    }

    @Test func listsCalendars() async throws {
        CalendarStub.reset(##"{"calendars":[{"name":"Personal","href":"c1","color":"#5b8abf","source":"local"}]}"##)
        let cals = try await client.calendars()
        #expect(CalendarStub.lastURL?.path == "/api/calendar/calendars")
        #expect(cals == [CalendarInfo(name: "Personal", href: "c1", color: "#5b8abf", source: "local")])
    }

    @Test func fetchesEventsForRange() async throws {
        let body = #"""
        {"events":[{"uid":"e1::2026-10-06","summary":"Standup","dtstart":"2026-10-06T09:00:00","dtend":"2026-10-06T09:15:00",
        "all_day":false,"is_utc":false,"description":"","location":"Room 1","rrule":"FREQ=DAILY","recurrence_exdates":[],
        "calendar":"Personal","calendar_href":"c1","color":"","event_type":null,"importance":"normal",
        "is_recurrence":true,"series_uid":"e1","truncated":false}]}
        """#
        CalendarStub.reset(body)
        let events = try await client.calendarEvents(start: "2026-09-28", end: "2026-11-09", calendar: "c1")
        let url = try #require(CalendarStub.lastURL)
        #expect(url.path == "/api/calendar/events")
        #expect(url.query == "calendar=c1&end=2026-11-09&start=2026-09-28")
        let e = try #require(events.first)
        #expect(e.calendarHref == "c1" && e.seriesUid == "e1" && e.isRecurrence == true && e.eventType == nil)
        #expect(e.timeLabel() == "09:00")
    }

    @Test func exportsIcs() async throws {
        CalendarStub.reset("BEGIN:VCALENDAR\r\nEND:VCALENDAR")
        let data = try await client.exportCalendar(id: "c1")
        #expect(CalendarStub.lastURL?.path == "/api/calendar/export/c1")
        #expect(String(decoding: data, as: UTF8.self).hasPrefix("BEGIN:VCALENDAR"))
    }

    @Test func allDayEndIsExclusive() {
        let single = CalendarEvent(uid: "a", summary: "", dtstart: "2026-10-06", dtend: "2026-10-07", allDay: true)
        #expect(single.occurs(on: "2026-10-06") && !single.occurs(on: "2026-10-07"))
        #expect(!single.isMultiDay())
        let zero = CalendarEvent(uid: "z", summary: "", dtstart: "2026-10-06", dtend: "2026-10-06", allDay: true)
        #expect(zero.occurs(on: "2026-10-06") && zero.lastDay() == "2026-10-06")
        let trip = CalendarEvent(uid: "t", summary: "", dtstart: "2026-10-06", dtend: "2026-10-09", allDay: true)
        #expect(trip.isMultiDay() && trip.lastDay() == "2026-10-08")
        #expect(trip.occurs(on: "2026-10-08") && !trip.occurs(on: "2026-10-09"))
    }

    @Test func naiveTimesKeepWallClockAndUtcConverts() {
        // Naive: shown as written regardless of zone.
        let naive = CalendarEvent(uid: "n", summary: "", dtstart: "2026-05-13T22:00:00", dtend: "2026-05-13T23:00:00")
        #expect(naive.startLocal(calendar: tokyo) == ("2026-05-13", 22 * 60))
        // UTC 22:00 on the 13th is 07:00 on the 14th in Tokyo (web _localDateOf).
        let utc = CalendarEvent(uid: "u", summary: "", dtstart: "2026-05-13T22:00:00Z", dtend: "2026-05-13T23:00:00Z")
        #expect(utc.startLocal(calendar: tokyo) == ("2026-05-14", 7 * 60))
        #expect(utc.occurs(on: "2026-05-14", calendar: tokyo) && !utc.occurs(on: "2026-05-13", calendar: tokyo))
        #expect(utc.timeLabel(calendar: tokyo) == "07:00")
        #expect(CalendarDay.local("2026-05-13T22:00:00.250+00:00", calendar: tokyo) == ("2026-05-14", 7 * 60))
    }

    @Test func overnightTimedEventSpansBothDays() {
        let e = CalendarEvent(uid: "o", summary: "", dtstart: "2026-10-05T20:00:00", dtend: "2026-10-06T05:00:00")
        #expect(e.isMultiDay() && e.occurs(on: "2026-10-05") && e.occurs(on: "2026-10-06") && !e.occurs(on: "2026-10-07"))
    }

    @Test func dayKeysRoundTrip() {
        #expect(CalendarDay.adding(1, to: "2026-12-31") == "2027-01-01")
        #expect(CalendarDay.adding(-1, to: "2028-03-01") == "2028-02-29")
        #expect(CalendarDay.key(CalendarDay.date("2026-10-06")!) == "2026-10-06")
    }
}
