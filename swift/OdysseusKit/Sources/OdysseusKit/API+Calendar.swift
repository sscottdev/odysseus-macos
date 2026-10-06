import Foundation

// Calendar: routes/calendar_routes.py (/api/calendar/*). Shared by the grid
// views and the event editor. Day keys are "YYYY-MM-DD" strings, as in the web
// (static/js/calendar/utils.js), so date bucketing matches it exactly.

/// One calendar (GET /api/calendar/calendars). `href` is its id.
public struct CalendarInfo: Decodable, Sendable, Hashable, Identifiable {
    public var name: String
    public var href: String
    public var color: String
    public var source: String?
    public var id: String { href }

    public init(name: String, href: String, color: String, source: String? = nil) {
        self.name = name; self.href = href; self.color = color; self.source = source
    }
}

/// One event occurrence (GET /api/calendar/events). Recurring series are
/// expanded server-side; `uid` is then `{seriesUid}::{occurrence}`.
public struct CalendarEvent: Decodable, Sendable, Hashable, Identifiable {
    public var uid: String
    public var summary: String
    /// "YYYY-MM-DD" for all-day events, ISO date-time otherwise (naive = local
    /// wall clock, `Z`/offset = absolute instant).
    public var dtstart: String
    public var dtend: String
    public var allDay: Bool
    public var description: String?
    public var location: String?
    public var rrule: String?
    public var calendar: String?
    public var calendarHref: String?
    /// Per-event colour override: "#rrggbb", "bg:<url>" or "".
    public var color: String?
    public var eventType: String?
    public var importance: String?
    public var seriesUid: String?
    public var isRecurrence: Bool?
    public var id: String { uid }

    public init(uid: String, summary: String, dtstart: String, dtend: String, allDay: Bool = false,
                description: String? = nil, location: String? = nil, rrule: String? = nil,
                calendar: String? = nil, calendarHref: String? = nil, color: String? = nil,
                eventType: String? = nil, importance: String? = nil, seriesUid: String? = nil,
                isRecurrence: Bool? = nil) {
        self.uid = uid; self.summary = summary; self.dtstart = dtstart; self.dtend = dtend
        self.allDay = allDay; self.description = description; self.location = location; self.rrule = rrule
        self.calendar = calendar; self.calendarHref = calendarHref; self.color = color
        self.eventType = eventType; self.importance = importance; self.seriesUid = seriesUid
        self.isRecurrence = isRecurrence
    }
}

private struct CalendarsReply: Decodable { var calendars: [CalendarInfo] }
private struct EventsReply: Decodable { var events: [CalendarEvent] }

extension OdysseusClient {
    /// Every calendar the user owns; the backend creates a default on first call.
    public func calendars() async throws -> [CalendarInfo] {
        let reply: CalendarsReply = try await getJSON("/api/calendar/calendars")
        return reply.calendars
    }

    /// Occurrences overlapping [start, end), both "YYYY-MM-DD", sorted by start.
    public func calendarEvents(start: String, end: String, calendar: String? = nil) async throws -> [CalendarEvent] {
        var query = ["start": start, "end": end]
        if let calendar { query["calendar"] = calendar }
        let reply: EventsReply = try await getJSON("/api/calendar/events", query: query)
        return reply.events
    }

    /// The calendar as an .ics file (GET /api/calendar/export/{id}).
    public func exportCalendar(id: String) async throws -> Data {
        try await data("/api/calendar/export/\(id.addingPercentEncoding(withAllowedCharacters: .urlPathAllowed) ?? id)")
    }
}

// MARK: - Day keys and occurrence maths (web: _ds, _localDateOf, _fmtTime, _eventsForDay)

public enum CalendarDay {
    /// "YYYY-MM-DD" for a date in the current time zone.
    public static func key(_ date: Date, calendar: Calendar = .current) -> String {
        let c = calendar.dateComponents([.year, .month, .day], from: date)
        return String(format: "%04d-%02d-%02d", c.year ?? 0, c.month ?? 0, c.day ?? 0)
    }

    /// Midnight of a "YYYY-MM-DD" key.
    public static func date(_ key: String, calendar: Calendar = .current) -> Date? {
        let parts = key.prefix(10).split(separator: "-").compactMap { Int($0) }
        guard parts.count == 3 else { return nil }
        return calendar.date(from: DateComponents(year: parts[0], month: parts[1], day: parts[2]))
    }

    public static func adding(_ days: Int, to key: String, calendar: Calendar = .current) -> String {
        guard let d = date(key, calendar: calendar), let n = calendar.date(byAdding: .day, value: days, to: d) else { return key }
        return Self.key(n, calendar: calendar)
    }

    /// Local day and minute-of-day of an event timestamp. Naive values keep their
    /// written wall clock; `Z`/offset values are converted to local time.
    public static func local(_ iso: String, calendar: Calendar = .current) -> (day: String, minute: Int?) {
        guard iso.count > 10 else { return (iso, nil) }
        if hasZone(iso), let instant = instant(iso) {
            let c = calendar.dateComponents([.hour, .minute], from: instant)
            return (key(instant, calendar: calendar), (c.hour ?? 0) * 60 + (c.minute ?? 0))
        }
        let chars = Array(iso)
        guard chars.count >= 16, let h = Int(String(chars[11...12])), let m = Int(String(chars[14...15])) else {
            return (String(iso.prefix(10)), nil)
        }
        return (String(iso.prefix(10)), h * 60 + m)
    }

    static func hasZone(_ iso: String) -> Bool {
        iso.hasSuffix("Z") || iso.hasSuffix("z") || iso.range(of: #"[+-]\d{2}:?\d{2}$"#, options: .regularExpression) != nil
    }

    static func instant(_ iso: String) -> Date? {
        let f = ISO8601DateFormatter()
        f.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        if let d = f.date(from: iso) { return d }
        f.formatOptions = [.withInternetDateTime]
        return f.date(from: iso)
    }
}

extension CalendarEvent {
    public func startLocal(calendar: Calendar = .current) -> (day: String, minute: Int?) {
        CalendarDay.local(dtstart, calendar: calendar)
    }

    public func endLocal(calendar: Calendar = .current) -> (day: String, minute: Int?) {
        CalendarDay.local(dtend, calendar: calendar)
    }

    /// The last day the event covers. All-day ends are exclusive.
    public func lastDay(calendar: Calendar = .current) -> String {
        if allDay { return dtend > dtstart ? CalendarDay.adding(-1, to: dtend, calendar: calendar) : dtstart }
        return endLocal(calendar: calendar).day
    }

    /// Whether the event shows on `day` (web `_eventsForDay`).
    public func occurs(on day: String, calendar: Calendar = .current) -> Bool {
        if allDay { return dtstart == dtend ? dtstart == day : (dtstart <= day && dtend > day) }
        let s = startLocal(calendar: calendar).day, e = endLocal(calendar: calendar).day
        return s == e ? s == day : (s <= day && e >= day)
    }

    /// Spans more than one day, so month view draws it as a bar.
    public func isMultiDay(calendar: Calendar = .current) -> Bool {
        startLocal(calendar: calendar).day < lastDay(calendar: calendar)
    }

    /// "HH:MM" start/end, empty for all-day (web `_fmtTime`).
    public func timeLabel(calendar: Calendar = .current) -> String {
        guard !allDay, let s = startLocal(calendar: calendar).minute else { return "" }
        return String(format: "%02d:%02d", s / 60, s % 60)
    }
}
