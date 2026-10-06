import Foundation
import OdysseusKit
import Testing
@testable import Odysseus

private var utcCal: Calendar {
    var c = Calendar(identifier: .gregorian)
    c.timeZone = TimeZone(identifier: "UTC")!
    return c
}

@Test func shiftKeepsEachStampShape() {
    let c = utcCal
    #expect(CalendarEditing.shifted("2026-10-06", days: 3, calendar: c) == "2026-10-09")
    #expect(CalendarEditing.shifted("2026-10-31T09:30:00", days: 1, calendar: c) == "2026-11-01T09:30:00")
    #expect(CalendarEditing.shifted("2026-10-06T09:00:00", days: 0, calendar: c) == "2026-10-06T09:00:00")
    // Zoned stamps come back with the local offset, same instant + 2 days.
    let zoned = CalendarEditing.shifted("2026-10-06T16:00:00Z", days: 2, calendar: Calendar.current)
    #expect(EventForm.parse(zoned) == EventForm.parse("2026-10-08T16:00:00Z"))
}

@Test func moveSnapsToQuarterHoursAndKeepsDuration() throws {
    let e = CalendarEvent(uid: "a", summary: "x", dtstart: "2026-10-07T09:00:00", dtend: "2026-10-07T09:30:00")
    let cal = Calendar.current
    let r = try #require(CalendarEditing.moved(e, dayDelta: 1, minuteDelta: 52, calendar: cal))
    let c = cal.dateComponents([.day, .hour, .minute], from: r.start)
    #expect(c.day == 8 && c.hour == 9 && c.minute == 45)
    #expect(r.end.timeIntervalSince(r.start) == 1800)
    #expect(CalendarEditing.moved(e, dayDelta: 0, minuteDelta: 5, calendar: cal) == nil)  // snaps back to the same slot
}

@Test func resizeAndSweepRespectTheMinimum() throws {
    let e = CalendarEvent(uid: "a", summary: "x", dtstart: "2026-10-07T09:00:00", dtend: "2026-10-07T10:00:00")
    let cal = Calendar.current
    let day = try #require(EventForm.parse("2026-10-07"))
    let end = try #require(CalendarEditing.resized(e, on: day, endMinute: 600, minuteDelta: -200, calendar: cal))
    #expect(end == EventForm.parse("2026-10-07T09:15:00"))
    #expect(CalendarEditing.resized(e, on: day, endMinute: 600, minuteDelta: 3, calendar: cal) == nil)
    let r = CalendarEditing.range(fromY: 130, toY: 100, perMinute: 1)
    #expect(r.start == 90 && r.end == 135)
    #expect(CalendarEditing.range(fromY: 100, toY: 101, perMinute: 1).end == 105)
}

@Test func quickParseFillsTheForm() throws {
    let q = QuickParsedEvent(summary: "Lunch", dtstart: "2026-10-09T13:00:00", dtend: "2026-10-09T14:30:00",
                             allDay: false, location: "Cafe", description: nil)
    let f = EventForm(quick: q, fallbackDay: .now)
    #expect(f.summary == "Lunch" && f.location == "Cafe" && !f.allDay)
    #expect(f.start == EventForm.parse("2026-10-09T13:00:00") && f.end.timeIntervalSince(f.start) == 5400)
    let allDay = EventForm(quick: QuickParsedEvent(summary: "Trip", dtstart: "2026-10-10", dtend: "2026-10-12",
                                                   allDay: true, location: nil, description: nil), fallbackDay: .now)
    guard case let .success(d) = allDay.draft() else { Issue.record("draft failed"); return }
    #expect(d.dtstart == "2026-10-10" && d.dtend == "2026-10-12" && d.allDay)
}
