import AppKit
import Foundation
import Observation
import OdysseusKit
import SwiftUI

/// State behind the calendar grids (static/js/calendar.js: _view, _currentDate,
/// _selectedDay, _hiddenCals, _searchQuery). Days are "YYYY-MM-DD" keys.
@MainActor @Observable
final class CalendarGridModel {
    enum Mode: String, CaseIterable, Identifiable {
        case day, week, month, year, agenda
        var id: String { rawValue }
        var title: String { rawValue.capitalized }
    }

    var mode: Mode = .month
    /// The day the visible range is built around (web `_currentDate`).
    var anchor: String
    var selectedDay: String?
    var calendars: LoadState<[CalendarInfo]> = .loading
    private(set) var events: [CalendarEvent] = []
    private(set) var eventsError: String?
    private(set) var refreshing = false
    var hidden: Set<String> = []
    var query = ""
    private(set) var searchPool: [CalendarEvent] = []
    let cal: Calendar

    init(calendar: Calendar = CalendarGridModel.gregorian, today: Date = .now) {
        cal = calendar
        anchor = CalendarDay.key(today, calendar: calendar)
        selectedDay = anchor
    }

    /// Gregorian (the server's keys) with the user's zone and first weekday.
    static var gregorian: Calendar {
        var c = Calendar(identifier: .gregorian)
        c.timeZone = .current
        c.locale = .current
        c.firstWeekday = Calendar.current.firstWeekday
        return c
    }

    var today: String { CalendarDay.key(.now, calendar: cal) }
    var calendarList: [CalendarInfo] { if case let .loaded(c) = calendars { c } else { [] } }

    // MARK: Ranges (web _monthRange, _weekRange, year/agenda fetch windows)

    func add(_ days: Int, _ day: String) -> String { CalendarDay.adding(days, to: day, calendar: cal) }
    func date(_ day: String) -> Date { CalendarDay.date(day, calendar: cal) ?? .now }
    var year: Int { Int(anchor.prefix(4)) ?? 2000 }

    func firstOfMonth(_ day: String) -> String { String(day.prefix(8)) + "01" }

    func addMonths(_ n: Int, _ day: String) -> String {
        CalendarDay.key(cal.date(byAdding: .month, value: n, to: date(day)) ?? .now, calendar: cal)
    }

    func weekStart(_ day: String) -> String {
        let weekday = cal.component(.weekday, from: date(day))
        return add(-((weekday - cal.firstWeekday + 7) % 7), day)
    }

    func days(from start: String, count: Int) -> [String] { (0..<count).map { add($0, start) } }

    var range: (start: String, end: String) {
        switch mode {
        case .day: (anchor, add(1, anchor))
        case .week: (weekStart(anchor), add(7, weekStart(anchor)))
        case .month: (weekStart(firstOfMonth(anchor)), add(42, weekStart(firstOfMonth(anchor))))
        case .year: ("\(year)-01-01", "\(year + 1)-01-01")
        case .agenda: (anchor, addMonths(3, anchor))
        }
    }

    /// Weekday initials/abbreviations starting at the first weekday.
    func weekdaySymbols(short: Bool = false) -> [String] {
        let s = short ? cal.veryShortStandaloneWeekdaySymbols : cal.shortStandaloneWeekdaySymbols
        return Array(s[(cal.firstWeekday - 1)...] + s[..<(cal.firstWeekday - 1)])
    }

    var title: String {
        let d = date(anchor)
        switch mode {
        case .agenda: return "Upcoming"
        case .year: return String(year)
        case .day: return d.formatted(.dateTime.weekday(.wide).day().month(.wide).year())
        case .week:
            // ISO week number, as the web's W-suffix.
            var iso = Calendar(identifier: .iso8601)
            iso.timeZone = cal.timeZone
            return d.formatted(.dateTime.month(.wide).year()) + "  W\(iso.component(.weekOfYear, from: d))"
        case .month: return d.formatted(.dateTime.month(.wide).year())
        }
    }

    // MARK: Navigation (web cal-prev / cal-next / cal-today)

    func step(_ direction: Int) {
        switch mode {
        case .day: anchor = add(direction, anchor)
        case .week: anchor = add(7 * direction, anchor)
        case .month: anchor = addMonths(direction, firstOfMonth(anchor))
        case .year: anchor = "\(year + direction)-01-01"
        case .agenda: anchor = add(30 * direction, anchor)
        }
        selectedDay = mode == .year || mode == .agenda ? nil : anchor
    }

    func goToday() {
        anchor = today
        selectedDay = today
    }

    /// Switch view, keeping the selected day in frame.
    func show(_ m: Mode) {
        if let s = selectedDay { anchor = s }
        if m != .year, m != .agenda, selectedDay == nil { selectedDay = anchor }
        mode = m
    }

    func select(_ day: String) {
        selectedDay = day
        if mode == .day { anchor = day }
    }

    // MARK: Filtering (web _eventVisible, solo-filter chips)

    func visible(_ e: CalendarEvent) -> Bool { !hidden.contains(e.calendarHref ?? "") }
    var visibleEvents: [CalendarEvent] { events.filter(visible) }

    func events(on day: String) -> [CalendarEvent] {
        visibleEvents.filter { $0.occurs(on: day, calendar: cal) }
    }

    /// Click solos a calendar (again shows all); modifier-click toggles one.
    func toggle(_ href: String, individually: Bool) {
        if individually {
            hidden.formSymmetricDifference([href])
            return
        }
        let all = calendarList.map(\.href)
        let soloed = !hidden.contains(href) && all.allSatisfy { $0 == href || hidden.contains($0) }
        hidden = soloed ? [] : Set(all.filter { $0 != href })
    }

    var searchResults: [CalendarEvent] {
        let q = query.trimmingCharacters(in: .whitespaces).lowercased()
        guard !q.isEmpty else { return [] }
        return searchPool.filter { e in
            visible(e) && [e.summary, e.description ?? "", e.location ?? ""].contains { $0.lowercased().contains(q) }
        }
    }

    // MARK: Colours (web _calColor, _calReadableTextColor)

    func color(_ e: CalendarEvent, fallback: Color) -> Color {
        if let c = e.color, let parsed = Color(calendarHex: c) { return parsed }
        return calendarColor(e.calendarHref, fallback: fallback)
    }

    func calendarColor(_ href: String?, fallback: Color) -> Color {
        calendarList.first { $0.href == href }.flatMap { Color(calendarHex: $0.color) } ?? fallback
    }

    // MARK: Loading

    func load(_ client: OdysseusClient) async {
        do { calendars = .loaded(try await client.calendars()) } catch is CancellationError {
        } catch { calendars = .failed(AppModel.describe(error)) }
    }

    func loadEvents(_ client: OdysseusClient) async {
        let r = range
        do {
            let fetched = try await client.calendarEvents(start: r.start, end: r.end)
            guard r == range else { return }  // navigated on while in flight
            events = fetched
            eventsError = nil
        } catch is CancellationError {
        } catch {
            eventsError = AppModel.describe(error)
        }
    }

    func refresh(_ client: OdysseusClient) async {
        refreshing = true
        await load(client)
        await loadEvents(client)
        refreshing = false
    }

    /// Search pool: a year either side of today (web searches its whole cache).
    func loadSearchPool(_ client: OdysseusClient) async {
        guard !query.trimmingCharacters(in: .whitespaces).isEmpty else { return }
        searchPool = (try? await client.calendarEvents(start: add(-365, today), end: add(366, today))) ?? searchPool
    }

    // MARK: Layout maths

    /// A multi-day bar in one month row (web .cal-multiday: --col, --span, fractions, --slot).
    struct Bar: Identifiable {
        let event: CalendarEvent
        let col: Int
        let span: Int
        let startFrac: Double
        let endFrac: Double
        let slot: Int
        var id: String { event.uid }
    }

    func bars(rowStart: String, in events: [CalendarEvent]) -> [Bar] {
        let rowEnd = add(6, rowStart)
        let origin = date(rowStart)
        func col(_ day: String) -> Int { cal.dateComponents([.day], from: origin, to: date(day)).day ?? 0 }
        var out: [Bar] = []
        for e in events where e.isMultiDay(calendar: cal) {
            let start = e.startLocal(calendar: cal), last = e.lastDay(calendar: cal)
            guard last >= rowStart, start.day <= rowEnd else { continue }
            let c0 = start.day < rowStart ? 0 : col(start.day)
            let c1 = last > rowEnd ? 6 : col(last)
            var startFrac = 0.0, endFrac = 1.0
            if !e.allDay {
                if start.day >= rowStart, let m = start.minute { startFrac = Double(m) / 1440 }
                let end = e.endLocal(calendar: cal)
                if end.day <= rowEnd, let m = end.minute, m > 0 { endFrac = Double(m) / 1440 }
            }
            out.append(Bar(event: e, col: c0, span: c1 - c0 + 1, startFrac: startFrac, endFrac: endFrac, slot: out.count))
        }
        return out
    }

    /// Start/end minutes of a timed event inside `day`'s 24h column (web _wkEventTopHeight).
    func minutes(_ e: CalendarEvent, on day: String) -> (start: Int, end: Int) {
        func clamp(_ part: (day: String, minute: Int?)) -> Int? {
            guard let m = part.minute else { return nil }
            return part.day < day ? 0 : part.day > day ? 1440 : m
        }
        let s = max(0, clamp(e.startLocal(calendar: cal)) ?? 0)
        let end = clamp(e.endLocal(calendar: cal)) ?? s + 60
        return (s, min(1440, max(end, s + 15)))
    }
}

extension Color {
    /// A server colour string ("#rrggbb" / "#rgb"); nil for "", "bg:<url>" and the rest.
    init?(calendarHex s: String) {
        var h = s.trimmingCharacters(in: .whitespaces)
        guard h.hasPrefix("#") else { return nil }
        h.removeFirst()
        if h.count == 3 { h = h.map { "\($0)\($0)" }.joined() }
        guard h.count == 6, let v = UInt32(h, radix: 16) else { return nil }
        self.init(.sRGB, red: Double(v >> 16 & 0xff) / 255, green: Double(v >> 8 & 0xff) / 255, blue: Double(v & 0xff) / 255)
    }

    /// Dark ink or white, whichever contrasts more (web _calReadableTextColor).
    var readableInk: Color {
        guard let c = NSColor(self).usingColorSpace(.sRGB) else { return .white }
        func lin(_ v: CGFloat) -> Double { v <= 0.03928 ? v / 12.92 : pow((v + 0.055) / 1.055, 2.4) }
        let lum = 0.2126 * lin(c.redComponent) + 0.7152 * lin(c.greenComponent) + 0.0722 * lin(c.blueComponent)
        return (lum + 0.05) / 0.056 >= 1.05 / (lum + 0.05) ? .black.opacity(0.88) : .white
    }
}
