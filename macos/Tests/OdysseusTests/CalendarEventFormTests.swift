import Foundation
import OdysseusKit
import Testing
@testable import Odysseus

@Suite struct CalendarEventFormTests {
    @Test func titleTimeMatchesTheWebParser() {
        #expect(EventForm.titleTime("Standup 10am")! == (10, 0))
        #expect(EventForm.titleTime("dinner at 7:30 p.m.")! == (19, 30))
        #expect(EventForm.titleTime("12am feed")! == (0, 0))
        #expect(EventForm.titleTime("Review 15:05")! == (15, 5))
        #expect(EventForm.titleTime("Room 5") == nil)
        #expect(EventForm.titleTime("13pm") == nil)
    }

    @Test func titleTimeMovesStartAndKeepsDuration() {
        var form = EventForm(day: EventForm.day.date(from: "2026-10-06")!)
        form.end = form.start.addingTimeInterval(90 * 60)
        form.summary = "Call 2pm"
        form.applyTitleTime()
        #expect(EventForm.stamp.string(from: form.start).hasPrefix("2026-10-06T14:00:00"))
        #expect(form.end.timeIntervalSince(form.start) == 90 * 60)
    }

    @Test func timedDraftCarriesTheLocalOffset() throws {
        var form = EventForm(day: EventForm.day.date(from: "2026-10-06")!)
        form.summary = "  Lunch "
        form.color = "#cce0bc"
        let draft = try form.draft().get()
        #expect(draft.summary == "Lunch" && !draft.allDay && draft.color == "#cce0bc")
        #expect(draft.dtstart.hasPrefix("2026-10-06T09:00:00"))
        #expect(EventForm.parse(draft.dtstart) == form.start)  // offset round-trips to the same instant
        #expect(EventForm.parse(draft.dtend) == form.end)
    }

    @Test func allDayDraftSendsInclusiveDates() throws {
        var form = EventForm(day: EventForm.day.date(from: "2026-10-06")!)
        form.summary = "Trip"
        form.allDay = true
        form.end = EventForm.day.date(from: "2026-10-08")!.addingTimeInterval(3600)
        let draft = try form.draft().get()
        #expect(draft.dtstart == "2026-10-06" && draft.dtend == "2026-10-08" && draft.allDay)
    }

    @Test func draftValidation() {
        var form = EventForm(day: .now)
        #expect(form.draft() == .failure(.init("Title required")))
        form.summary = "x"
        form.end = form.start
        #expect(form.draft() == .failure(.init("End time must be after start time")))
    }

    @Test func parsesServerDateShapes() {
        #expect(EventForm.parse("2026-10-06T16:00:00Z") == Date(timeIntervalSince1970: 1_791_302_400))
        #expect(EventForm.parse("2026-10-06T12:00:00-04:00") == Date(timeIntervalSince1970: 1_791_302_400))
        // Naive = wall-clock local time.
        let naive = EventForm.parse("2026-10-06T09:30:00")!
        #expect(Calendar.current.dateComponents([.hour, .minute], from: naive) == DateComponents(hour: 9, minute: 30))
        #expect(EventForm.parse("2026-10-06") == EventForm.day.date(from: "2026-10-06"))
    }

    @Test func reminderTimes() {
        var form = EventForm(day: EventForm.day.date(from: "2026-10-06")!)
        #expect(form.reminderDate == form.start.addingTimeInterval(-15 * 60))  // web default for new events
        form.allDay = true
        form.reminder = .before(1440)
        #expect(form.reminderDate == Calendar.current.startOfDay(for: form.start).addingTimeInterval(-86400))
        form.reminder = .none
        #expect(form.reminderDate == nil)
        #expect(CalendarReminders.parseDue("2026-10-06T15:45:00.000Z") == Date(timeIntervalSince1970: 1_791_301_500))
    }

    @Test func editingLoadsTheEvent() throws {
        let json = #"{"uid":"a1","summary":"Standup","dtstart":"2026-10-06T16:00:00Z","dtend":"2026-10-06T16:30:00Z","all_day":false,"rrule":"FREQ=WEEKLY;INTERVAL=2","calendar_href":"c1","color":""}"#
        let decoder = JSONDecoder()
        decoder.keyDecodingStrategy = .convertFromSnakeCase
        let form = EventForm(event: try decoder.decode(CalendarEventDetail.self, from: Data(json.utf8)))
        #expect(form.summary == "Standup" && form.rrule == "FREQ=WEEKLY;INTERVAL=2" && form.reminder == .none)
        #expect(form.end.timeIntervalSince(form.start) == 1800)
    }
}
