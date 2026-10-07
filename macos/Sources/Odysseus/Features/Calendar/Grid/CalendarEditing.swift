import Foundation
import Observation
import OdysseusKit

/// Direct-manipulation maths for the grids (static/js/calendar.js: week-view
/// block move/resize, drag-to-create, month drag-and-drop `_shiftDT`).
enum CalendarEditing {
    /// Drags snap to quarter hours.
    static func snap(_ minutes: Double) -> Int { Int((minutes / 15).rounded()) * 15 }

    /// A timed start/end as the server wants it: local wall clock with this date's offset.
    static func stamp(_ date: Date) -> String { EventForm.stamp.string(from: date) }

    /// `_shiftDT`: the same time of day, `days` later. All-day dates stay dates,
    /// naive stamps stay naive, zoned stamps are re-written with the local offset.
    static func shifted(_ iso: String, days: Int, calendar: Calendar) -> String {
        guard days != 0 else { return iso }
        if iso.count == 10 { return CalendarDay.adding(days, to: iso, calendar: calendar) }
        let zoned = iso.hasSuffix("Z") || iso.range(of: #"[+-]\d{2}:?\d{2}$"#, options: .regularExpression) != nil
        if zoned, let d = EventForm.parse(iso), let moved = calendar.date(byAdding: .day, value: days, to: d) {
            return stamp(moved)
        }
        return CalendarDay.adding(days, to: String(iso.prefix(10)), calendar: calendar) + iso.dropFirst(10)
    }

    /// Where a dragged timed block lands: `dayDelta` columns over, its start moved
    /// by `minuteDelta` and snapped, kept inside the target day. Nil when unmoved.
    static func moved(_ e: CalendarEvent, dayDelta: Int, minuteDelta: Double, calendar: Calendar) -> (start: Date, end: Date)? {
        guard let start = EventForm.parse(e.dtstart) else { return nil }
        let end = EventForm.parse(e.dtend).map { max($0, start) } ?? start.addingTimeInterval(3600)
        let startDay = calendar.startOfDay(for: start)
        let startMin = Int(start.timeIntervalSince(startDay) / 60)
        let newMin = min(max(0, snap(Double(startMin) + minuteDelta)), 1440 - 15)
        guard let day = calendar.date(byAdding: .day, value: dayDelta, to: startDay),
              let newStart = calendar.date(byAdding: .minute, value: newMin, to: day) else { return nil }
        guard newStart != start else { return nil }
        return (newStart, newStart.addingTimeInterval(end.timeIntervalSince(start)))
    }

    /// The new end after dragging a block's bottom edge on `day` by `minuteDelta`
    /// (at least 15 minutes long). Nil when unchanged.
    static func resized(_ e: CalendarEvent, on day: Date, endMinute: Int, minuteDelta: Double, calendar: Calendar) -> Date? {
        guard let start = EventForm.parse(e.dtstart) else { return nil }
        let newEndMin = min(1440, snap(Double(endMinute) + minuteDelta))
        guard newEndMin != endMinute, let end = calendar.date(byAdding: .minute, value: newEndMin, to: calendar.startOfDay(for: day))
        else { return nil }
        return max(end, start.addingTimeInterval(15 * 60))
    }

    /// Drag-to-create: the swept range, snapped, at least 15 minutes.
    static func range(fromY y0: Double, toY y1: Double, perMinute: Double) -> (start: Int, end: Int) {
        let a = max(0, min(y0, y1)), b = max(y0, y1)
        let s = min(1440 - 15, Int((a / perMinute / 15).rounded(.down)) * 15)
        return (s, min(1440, max(s + 15, snap(b / perMinute))))
    }
}

/// Lets other areas open the calendar on one event: the email library's
/// calendar tag sets `target` to the event uid, then switches to the calendar
/// (web `openCalendarTo(uid)`).
@MainActor @Observable
final class CalendarFocus {
    static let shared = CalendarFocus()
    var target: String?
}
