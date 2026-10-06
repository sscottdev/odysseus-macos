import Foundation
import OdysseusKit

/// The event editor's state as a value, so building the request is testable without a view.
/// Mirrors `_showEventForm` in static/js/calendar.js.
struct EventForm: Equatable {
    enum Reminder: Hashable { case none, before(Int), exact }

    /// Web: the `#cal-f-remind` options.
    static let reminderChoices: [(Reminder, String)] = [
        (.none, "No reminder"), (.before(0), "At event time"), (.before(5), "5 minutes before"),
        (.before(10), "10 minutes before"), (.before(15), "15 minutes before"), (.before(30), "30 minutes before"),
        (.before(60), "1 hour before"), (.before(120), "2 hours before"), (.before(1440), "1 day before"),
        (.exact, "Exact time…"),
    ]

    /// Web: the `#cal-f-rrule` options.
    static let repeatChoices: [(String, String)] = [
        ("", "Does not repeat"), ("FREQ=DAILY", "Daily"), ("FREQ=WEEKLY", "Weekly"),
        ("FREQ=WEEKLY;BYDAY=MO,TU,WE,TH,FR", "Weekdays"), ("FREQ=MONTHLY", "Monthly"), ("FREQ=YEARLY", "Yearly"),
    ]

    /// Web: CAL_COLORS (static/js/calendar/utils.js). Stored event data, so the exact hex
    /// values have to match what other clients write. "" = the calendar's colour.
    static let colors = ["", "#f0b5ba", "#e8ccb2", "#f2dfbd", "#cce0bc", "#b0d7f7", "#e2bcee", "#abdbe0", "#f0b5cc"]

    var summary = ""
    var start: Date
    var end: Date
    var allDay = false
    var location = ""
    var description = ""
    var rrule = ""
    var color = ""
    var calendarHref: String?
    var reminder = Reminder.before(15)
    var exactReminder: Date

    /// A new event on `day`, 09:00–10:00 with a 15-minute reminder (web defaults).
    init(day: Date, calendar: Calendar = .current) {
        let midnight = calendar.startOfDay(for: day)
        start = midnight.addingTimeInterval(9 * 3600)
        end = midnight.addingTimeInterval(10 * 3600)
        exactReminder = start.addingTimeInterval(-3600)
    }

    /// A new event over a swept range (web `_showEventFormForRange`).
    init(start: Date, end: Date) {
        self.start = start
        self.end = end
        exactReminder = start.addingTimeInterval(-3600)
    }

    /// A new event from quick add's parse (web: the quick-add submit fills the form).
    init(quick q: QuickParsedEvent, fallbackDay: Date, calendar: Calendar = .current) {
        self.init(day: fallbackDay, calendar: calendar)
        summary = q.summary ?? ""
        location = q.location ?? ""
        description = q.description ?? ""
        allDay = q.allDay ?? false
        if let s = q.dtstart.flatMap(Self.parse) {
            let e = q.dtend.flatMap(Self.parse) ?? (allDay ? s : s.addingTimeInterval(3600))
            start = s
            end = max(e, s)
            exactReminder = s.addingTimeInterval(-3600)
        }
    }

    init(event: CalendarEventDetail) {
        let s = Self.parse(event.dtstart) ?? .now
        start = s
        end = Self.parse(event.dtend).map { max($0, s) } ?? s.addingTimeInterval(3600)
        summary = event.summary
        allDay = event.allDay
        location = event.location ?? ""
        description = event.description ?? ""
        rrule = event.rrule ?? ""
        color = event.color ?? ""
        calendarHref = event.calendarHref
        reminder = .none
        exactReminder = s.addingTimeInterval(-3600)
    }

    /// When the reminder should fire, or nil for none.
    var reminderDate: Date? {
        switch reminder {
        case .none: nil
        case .exact: exactReminder
        case .before(let minutes): (allDay ? Calendar.current.startOfDay(for: start) : start).addingTimeInterval(Double(-minutes * 60))
        }
    }

    /// Moves the end with the start so the duration stays the same.
    mutating func moveStart(to newStart: Date) {
        end = newStart.addingTimeInterval(max(end.timeIntervalSince(start), 0))
        start = newStart
    }

    /// "Title overrules": a time typed in the title ("Standup 10am") becomes the start.
    mutating func applyTitleTime(calendar: Calendar = .current) {
        guard !allDay, let (h, m) = Self.titleTime(summary),
              let newStart = calendar.date(bySettingHour: h, minute: m, second: 0, of: start),
              newStart != start else { return }
        moveStart(to: newStart)
    }

    /// The request body, or a message saying what to fix.
    func draft() -> Result<CalendarEventDraft, DraftError> {
        let title = summary.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !title.isEmpty else { return .failure(.init("Title required")) }
        if allDay {
            // The web sends the inclusive end date; keep that so other clients agree.
            let last = max(Calendar.current.startOfDay(for: end), Calendar.current.startOfDay(for: start))
            return .success(draft(title, Self.day.string(from: start), Self.day.string(from: last)))
        }
        guard end > start else { return .failure(.init("End time must be after start time")) }
        // Offset per date (not today's), so the server stores a UTC instant.
        return .success(draft(title, Self.stamp.string(from: start), Self.stamp.string(from: end)))
    }

    struct DraftError: Error, Equatable {
        let message: String
        init(_ message: String) { self.message = message }
    }

    private func draft(_ title: String, _ s: String, _ e: String) -> CalendarEventDraft {
        CalendarEventDraft(summary: title, dtstart: s, dtend: e, allDay: allDay, description: description,
                           location: location, rrule: rrule, color: color, calendarHref: calendarHref)
    }

    // MARK: Parsing

    /// Web `_parseTitleTime`: "10am", "10:30 pm", "at 7 p.m.", or 24-hour "15:00".
    static func titleTime(_ text: String) -> (Int, Int)? {
        if let m = text.firstMatch(of: /(?i)\b(\d{1,2})(?::(\d{2}))?\s*([ap])\.?\s*m\.?\b/) {
            guard var h = Int(m.1), (1...12).contains(h) else { return nil }
            let mm = m.2.flatMap { Int($0) } ?? 0
            guard mm <= 59 else { return nil }
            let pm = m.3.lowercased() == "p"
            if pm && h != 12 { h += 12 }
            if !pm && h == 12 { h = 0 }
            return (h, mm)
        }
        if let m = text.firstMatch(of: /\b([01]?\d|2[0-3]):([0-5]\d)\b/), let h = Int(m.1), let mm = Int(m.2) {
            return (h, mm)
        }
        return nil
    }

    /// Server dates: "YYYY-MM-DD" (all-day), ISO with Z/offset (an instant), or naive
    /// ISO (wall-clock local time, legacy rows).
    static func parse(_ s: String) -> Date? {
        if s.count == 10 { return day.date(from: s) }
        if s.hasSuffix("Z") || s.dropFirst(19).contains(where: { $0 == "+" || $0 == "-" }) {
            return (try? Date(s, strategy: .iso8601))
                ?? (try? Date(s, strategy: Date.ISO8601FormatStyle(includingFractionalSeconds: true)))
        }
        return naive.date(from: String(s.prefix(19))) ?? naiveMinutes.date(from: String(s.prefix(16)))
    }

    private static func formatter(_ format: String) -> DateFormatter {
        let f = DateFormatter()
        f.locale = Locale(identifier: "en_US_POSIX")
        f.dateFormat = format
        return f
    }

    static let day = formatter("yyyy-MM-dd")
    static let stamp = formatter("yyyy-MM-dd'T'HH:mm:ssxxx")
    private static let naive = formatter("yyyy-MM-dd'T'HH:mm:ss")
    private static let naiveMinutes = formatter("yyyy-MM-dd'T'HH:mm")
}
