import Foundation

// Calendar event CRUD, calendars, CalDAV accounts and event reminders
// (routes/calendar_routes.py, routes/note/note_routes.py). Names are prefixed so
// they don't collide with the calendar grid's own types in API+Calendar.swift.

/// One event or one expanded recurring occurrence (`uid` is then "base::start").
public struct CalendarEventDetail: Decodable, Sendable, Hashable {
    public var uid: String
    public var summary: String
    /// "YYYY-MM-DD" for all-day events; ISO datetime otherwise (with "Z" when stored as UTC).
    public var dtstart: String
    public var dtend: String
    public var allDay: Bool
    public var description: String?
    public var location: String?
    public var rrule: String?
    public var calendarHref: String?
    public var color: String?
}

/// Body for POST /api/calendar/events and PUT /api/calendar/events/{uid}.
/// An empty `color` clears the per-event override on update.
public struct CalendarEventDraft: Encodable, Sendable, Equatable {
    public var summary: String
    public var dtstart: String
    public var dtend: String
    public var allDay: Bool
    public var description: String
    public var location: String
    public var rrule: String
    public var color: String
    public var calendarHref: String?

    public init(summary: String, dtstart: String, dtend: String, allDay: Bool, description: String = "",
                location: String = "", rrule: String = "", color: String = "", calendarHref: String? = nil) {
        self.summary = summary; self.dtstart = dtstart; self.dtend = dtend; self.allDay = allDay
        self.description = description; self.location = location; self.rrule = rrule
        self.color = color; self.calendarHref = calendarHref
    }
}

/// What quick-parse extracted: naive local "YYYY-MM-DDTHH:MM:SS" times, or
/// "YYYY-MM-DD" dates for an all-day event.
public struct QuickParsedEvent: Decodable, Sendable, Equatable {
    public var summary: String?
    public var dtstart: String?
    public var dtend: String?
    public var allDay: Bool?
    public var location: String?
    public var description: String?
    public init(summary: String?, dtstart: String?, dtend: String?, allDay: Bool?, location: String?, description: String?) {
        self.summary = summary; self.dtstart = dtstart; self.dtend = dtend; self.allDay = allDay
        self.location = location; self.description = description
    }
}

public struct CalendarCollection: Decodable, Sendable, Hashable, Identifiable {
    public var name: String
    public var href: String
    public var color: String?
    /// "local" or "caldav".
    public var source: String?
    public var id: String { href }
}

/// A saved CalDAV account; the server never returns the password.

public struct CalDAVTestResult: Decodable, Sendable {
    public var ok: Bool
    public var error: String?
    public init(ok: Bool, error: String? = nil) { self.ok = ok; self.error = error }
}

public struct CalDAVSyncResult: Decodable, Sendable {
    public var events: Int?
    public var deleted: Int?
    public var errors: [String]?
}

public struct CalendarImportResult: Decodable, Sendable {
    public var imported: Int?
    public var skipped: Int?
    public var calendar: String?
}

/// A calendar reminder: a todo note labelled "calendar" with a due date.
public struct CalendarReminderNote: Decodable, Sendable, Hashable {
    public struct Item: Decodable, Sendable, Hashable { public var text: String? }
    public var id: String
    public var title: String?
    public var dueDate: String?
    public var items: [Item]?
}

extension OdysseusClient {
    // MARK: Events

    /// Events (recurrences expanded) overlapping `start`..`end` ("YYYY-MM-DD" or ISO).
    public func calendarEventDetails(start: String, end: String) async throws -> [CalendarEventDetail] {
        struct Reply: Decodable { var events: [CalendarEventDetail] }
        let reply: Reply = try await getJSON("api/calendar/events", query: ["start": start, "end": end])
        return reply.events
    }

    @discardableResult
    public func createCalendarEvent(_ draft: CalendarEventDraft) async throws -> String {
        struct Reply: Decodable { var uid: String }
        let reply: Reply = try await sendJSON("api/calendar/events", body: draft)
        return reply.uid
    }

    /// For an occurrence uid ("base::start") the server edits the whole series.
    public func updateCalendarEvent(uid: String, _ draft: CalendarEventDraft) async throws {
        var body = draft
        body.calendarHref = nil  // EventUpdate can't move events between calendars
        let _: Ignored = try await sendJSON("api/calendar/events/\(uid)", method: "PUT", body: body)
    }

    /// Moves or resizes an event: only the times change (web `_updateEvent(uid,
    /// {dtstart, dtend})` after a drag). A nil end leaves it as is.
    public func retimeCalendarEvent(uid: String, dtstart: String?, dtend: String?) async throws {
        struct Body: Encodable { var dtstart: String?; var dtend: String? }
        let _: Ignored = try await sendJSON("api/calendar/events/\(uid)", method: "PUT", body: Body(dtstart: dtstart, dtend: dtend))
    }

    /// Natural-language quick add (`POST /api/calendar/quick-parse`): the server's
    /// utility model turns "lunch with Sam Friday 1pm" into event fields.
    public func quickParseCalendarEvent(_ text: String, timeZone: TimeZone = .current, now: Date = .now) async throws -> QuickParsedEvent {
        struct Body: Encodable { var text: String; var tz: String; var tzOffset: Int }
        struct Reply: Decodable { var ok: Bool?; var event: QuickParsedEvent?; var error: String?; var detail: String? }
        let reply: Reply = try await sendJSON("api/calendar/quick-parse",
                                              body: Body(text: text, tz: timeZone.identifier, tzOffset: timeZone.secondsFromGMT(for: now) / 60))
        guard reply.ok == true, let event = reply.event else {
            throw OdysseusError.http(status: 200, body: reply.error ?? reply.detail ?? "Quick add failed")
        }
        return event
    }

    /// `occurrenceOnly` with an occurrence uid adds an EXDATE instead of deleting the series.
    /// A 404 means it's already gone, which is what the caller wanted.
    public func deleteCalendarEvent(uid: String, occurrenceOnly: Bool = false) async throws {
        let query = occurrenceOnly ? [URLQueryItem(name: "scope", value: "occurrence")] : []
        let (data, status) = try await raw(request("api/calendar/events/\(uid)", method: "DELETE", query: query))
        guard (200..<300).contains(status) || status == 404 else { throw Self.error(status, data) }
    }

    // MARK: Calendars

    public func calendarCollections() async throws -> [CalendarCollection] {
        struct Reply: Decodable { var calendars: [CalendarCollection] }
        let reply: Reply = try await getJSON("api/calendar/calendars")
        return reply.calendars
    }

    /// The calendar routes take name/colour as query parameters, not a body.
    @discardableResult
    public func createCalendarCollection(name: String, color: String) async throws -> String {
        struct Reply: Decodable { var id: String }
        let reply: Reply = try await send(request("api/calendar/calendars", method: "POST",
                                                  query: [.init(name: "name", value: name), .init(name: "color", value: color)]))
        return reply.id
    }

    public func updateCalendarCollection(id: String, name: String, color: String) async throws {
        _ = try await raw(request("api/calendar/calendars/\(id)", method: "PUT",
                                  query: [.init(name: "name", value: name), .init(name: "color", value: color)]), check: true)
    }

    /// Deletes the calendar and all its events.
    public func deleteCalendarCollection(id: String) async throws {
        try await call("api/calendar/calendars/\(id)", method: "DELETE")
    }

    public func importCalendarICS(_ file: URL) async throws -> CalendarImportResult {
        try await upload("api/calendar/import", files: [(field: "file", url: file)])
    }

    public func exportCalendarICS(id: String) async throws -> Data {
        try await data("api/calendar/export/\(id)")
    }

    // MARK: CalDAV accounts

    private struct AccountBody: Encodable { var label, url, username, password: String }

    /// The server requires a password on add.
    @discardableResult
    public func addCalDAVAccount(label: String, url: String, username: String, password: String) async throws -> String {
        struct Reply: Decodable { var id: String }
        let reply: Reply = try await sendJSON("api/calendar/config/accounts",
                                              body: AccountBody(label: label, url: url, username: username, password: password))
        return reply.id
    }

    /// An empty password keeps the stored one.
    public func updateCalDAVAccount(id: String, label: String, url: String, username: String, password: String) async throws {
        let _: Ignored = try await sendJSON("api/calendar/config/accounts/\(id)", method: "PUT",
                                            body: AccountBody(label: label, url: url, username: username, password: password))
    }


    /// PROPFIND probe. With an empty password and an `accountID`, the server uses the saved one.
    public func testCalDAV(url: String, username: String, password: String, accountID: String? = nil) async throws -> CalDAVTestResult {
        struct Body: Encodable { var url, username, password: String; var accountId: String? }
        return try await sendJSON("api/calendar/test",
                                  body: Body(url: url, username: username, password: password,
                                             accountId: password.isEmpty ? accountID : nil))
    }

    public func syncCalDAV() async throws -> CalDAVSyncResult {
        try await send(request("api/calendar/sync", method: "POST", query: [.init(name: "direction", value: "pull")]))
    }

    // MARK: Reminders (static/js/calendar.js _createEventReminder)

    /// Stores the reminder as a todo note the notes poller and other clients also see.
    @discardableResult
    public func createCalendarReminder(summary: String, text: String, due: Date) async throws -> CalendarReminderNote {
        struct Item: Encodable { var text: String; var done = false; var checked = false }
        struct Body: Encodable {
            var title: String; var noteType = "todo"; var items: [Item]
            var label = "calendar"; var dueDate: String; var source = "calendar"
        }
        return try await sendJSON("api/notes", body: Body(title: "Reminder: \(summary)", items: [Item(text: text)],
                                                          dueDate: due.ISO8601Format()))
    }

    public func calendarReminders() async throws -> [CalendarReminderNote] {
        struct Reply: Decodable { var notes: [CalendarReminderNote] }
        let reply: Reply = try await getJSON("api/notes", query: ["label": "calendar"])
        return reply.notes
    }
}
