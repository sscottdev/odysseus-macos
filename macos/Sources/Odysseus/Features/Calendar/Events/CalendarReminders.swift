import Foundation
import OdysseusKit
import UserNotifications

/// Calendar reminders as local notifications. A reminder is a todo note labelled
/// "calendar" with a due date (static/js/calendar.js `_createEventReminder`). The web
/// polls `/api/notes?label=calendar` every minute and fires browser notifications
/// (static/js/calendar/reminders.js); here the system schedules them instead.
enum CalendarReminders {
    /// The notification centre needs an app bundle; the bare `swift build` binary has none
    /// and `UNUserNotificationCenter.current()` would throw there.
    static var available: Bool { Bundle.main.bundleIdentifier != nil }

    private static let prefix = "cal-remind-"

    static func schedule(_ note: CalendarReminderNote) async {
        guard available, let dueString = note.dueDate, let due = parseDue(dueString), due > .now else { return }
        let center = UNUserNotificationCenter.current()
        center.delegate = ForegroundPresenter.shared
        guard (try? await center.requestAuthorization(options: [.alert, .sound])) == true else { return }
        let content = UNMutableNotificationContent()
        content.title = note.title ?? "Calendar Reminder"
        content.body = note.items?.first?.text ?? ""
        content.sound = .default
        let parts = Calendar.current.dateComponents([.year, .month, .day, .hour, .minute, .second], from: due)
        let trigger = UNCalendarNotificationTrigger(dateMatching: parts, repeats: false)
        try? await center.add(UNNotificationRequest(identifier: prefix + note.id, content: content, trigger: trigger))
    }

    /// Schedules every future reminder on the server (including ones made elsewhere)
    /// and drops pending ones whose note was deleted.
    static func sync(_ client: OdysseusClient) async {
        guard available, let notes = try? await client.calendarReminders() else { return }
        let ids = Set(notes.map { prefix + $0.id })
        let center = UNUserNotificationCenter.current()
        let stale = await center.pendingNotificationRequests().map(\.identifier)
            .filter { $0.hasPrefix(prefix) && !ids.contains($0) }
        center.removePendingNotificationRequests(withIdentifiers: stale)
        for note in notes { await schedule(note) }
    }

    /// Web clients store `toISOString()` (fractional seconds); this app stores whole seconds.
    static func parseDue(_ s: String) -> Date? {
        (try? Date(s, strategy: .iso8601))
            ?? (try? Date(s, strategy: Date.ISO8601FormatStyle(includingFractionalSeconds: true)))
    }
}

/// Shows reminders as banners while the app is frontmost (the default is to hide them).
private final class ForegroundPresenter: NSObject, UNUserNotificationCenterDelegate, Sendable {
    static let shared = ForegroundPresenter()

    func userNotificationCenter(_ center: UNUserNotificationCenter, willPresent notification: UNNotification)
        async -> UNNotificationPresentationOptions { [.banner, .sound] }
}
