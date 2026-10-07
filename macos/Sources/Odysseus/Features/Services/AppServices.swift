import AppKit
import Observation
import OdysseusKit
import UserNotifications

/// App-wide work that runs from sign-in, not from whichever screen happens to be open:
/// the activity heartbeat (app.js `initForegroundActivityHeartbeat`), note and calendar
/// reminders (notes.js `_checkReminders`, calendar/reminders.js), admin feature flags
/// (app.js:1494) and the sidebar badges (emailInbox.js, calendar.js `_updateBadge`,
/// notes.js `_countFiredReminders`, cookbookRunning.js, research/panel.js, tasks.js).
@MainActor @Observable
final class AppServices {
    static let shared = AppServices()

    enum Level: Equatable { case normal, warn, alert }
    enum Status: Equatable { case none, active, error }

    // Badges. Each clears when its screen opens (`seen`).
    /// Unread mail newer than the last seen uid; colour from the urgency score.
    private(set) var email: Level?
    /// Events today, hidden once the calendar was opened today.
    private(set) var eventsToday = 0
    /// Reminders that fired since Notes was last opened.
    private(set) var notesFired = 0
    private(set) var cookbook: Status = .none
    /// Running deep-research jobs, and the round of the first one.
    private(set) var researchRunning = 0
    private(set) var researchRound: Int?
    /// A research job finished while Deep Research wasn't open.
    private(set) var researchDone = false
    private(set) var tasks: Status = .none
    /// The `sensitive_filter` admin flag, ANDed with the user's Sensitive Blur (censor.js:65).
    private(set) var sensitiveFilter = true

    @ObservationIgnored private weak var model: AppModel?
    @ObservationIgnored private var loops: [Task<Void, Never>] = []
    @ObservationIgnored private var reminderFingerprint = ""
    @ObservationIgnored private var lastTaskCount = 0

    private enum Key {
        static let emailSeen = "odysseus-email-last-seen-uid"
        static let calendarSeen = "odysseus-calendar-badge-seen"
        static let notesDismissed = "odysseus-notes-reminder-dismissed-at"
    }

    /// Idempotent; called once the user is signed in.
    func start(model: AppModel) {
        self.model = model
        guard loops.isEmpty else { return }
        let client = model.client
        loops = [
            every(.seconds(15)) { await self.heartbeat(client) },
            every(.seconds(30)) { await self.checkNotes(client) },
            every(.seconds(60)) { await self.refreshEmail(client) },
            every(.seconds(20)) { await self.refreshWork(client) },
            every(.seconds(600)) {
                await self.syncCalendarReminders(client)
                await self.refreshCalendar(client)
            },
        ]
        NotificationCenter.default.addObserver(forName: NSApplication.didBecomeActiveNotification, object: nil,
                                               queue: .main) { _ in
            Task { @MainActor in
                await AppServices.shared.heartbeat(client, force: true)
                await AppServices.shared.refreshCalendar(client)
            }
        }
        Task { await refreshFeatures() }
    }

    private func every(_ interval: Duration, _ work: @escaping @MainActor () async -> Void) -> Task<Void, Never> {
        Task { @MainActor in
            while !Task.isCancelled {
                await work()
                try? await Task.sleep(for: interval)
            }
        }
    }

    // MARK: Feature flags

    /// GET /api/auth/features into `model.features`; Settings → System edits them.
    func refreshFeatures() async {
        guard let model, let f = try? await model.client.features() else { return }
        model.features = f
        sensitiveFilter = f["sensitive_filter"] != false
    }

    // MARK: Heartbeat

    @ObservationIgnored private var lastBeat = Date.distantPast

    /// Only while the app is frontmost (the web skips hidden tabs), at most every 12s.
    func heartbeat(_ client: OdysseusClient, force: Bool = false) async {
        guard NSApplication.shared.isActive, force || Date.now.timeIntervalSince(lastBeat) >= 12 else { return }
        lastBeat = .now
        try? await client.activityHeartbeat()
    }

    // MARK: Note reminders

    /// Fires due reminders (server dispatch + toast), rolls recurring ones forward, keeps the
    /// system alerts scheduled, and counts the fired badge. NotesView runs the same check while
    /// it is open, so this one stands down then (both share NoteReminders' fired set).
    func checkNotes(_ client: OdysseusClient, now: Date = .now) async {
        guard var notes = try? await client.notes() else { return }
        if model?.feature != .notes {
            for (i, n) in notes.enumerated() where !n.archived && !NoteReminders.hasFired(n.id) {
                guard let due = n.reminderDate, due <= now else { continue }
                if due > now.addingTimeInterval(-60) { fire(n, client) }
                if let raw = n.dueDate, let next = NoteSchedule.advance(raw, repeat: n.repeatRule, now: now) {
                    notes[i].dueDate = next
                    _ = try? await client.updateNote(id: n.id, NotePatch(dueDate: next))
                } else {
                    NoteReminders.markFired(n.id)
                }
            }
        }
        let print = notes.compactMap { n in n.reminderDate.map { "\(n.id)@\($0.timeIntervalSince1970)" } }.joined(separator: ",")
        if print != reminderFingerprint {
            reminderFingerprint = print
            NoteReminders.sync(notes)
        }
        let dismissed = UserDefaults.standard.double(forKey: Key.notesDismissed) / 1000
        notesFired = Self.firedCount(notes, dismissedAt: Date(timeIntervalSince1970: dismissed), now: now)
    }

    private func fire(_ n: Note, _ client: OdysseusClient) {
        let text = n.reminderText
        Task {
            let reply = try? await client.fireReminder(noteID: n.id)
            Toast.show("\(text.title): \(reply?.synthesis ?? text.body)", action: ("Open", { self.model?.feature = .notes }))
        }
    }

    /// notes.js `_countFiredReminders`: open reminders whose time passed after the last dismissal.
    nonisolated static func firedCount(_ notes: [Note], dismissedAt: Date, now: Date) -> Int {
        notes.filter { n in
            guard !n.archived, let due = n.reminderDate, due <= now, due > dismissedAt else { return false }
            let items = n.items ?? []
            return !(n.hasItems && !items.isEmpty && items.allSatisfy(\.done))
        }.count
    }

    // MARK: Calendar reminders

    /// CalendarReminders.sync without its `center.delegate = ForegroundPresenter` (which would
    /// take notification clicks away from NotificationCenterStore): same "cal-remind-" ids, so
    /// the calendar editor's own scheduling replaces rather than duplicates these.
    func syncCalendarReminders(_ client: OdysseusClient) async {
        guard Bundle.main.bundleURL.pathExtension == "app", let notes = try? await client.calendarReminders() else { return }
        let center = UNUserNotificationCenter.current()
        guard (try? await center.requestAuthorization(options: [.alert, .sound])) == true else { return }
        let prefix = "cal-remind-"
        let keep = Set(notes.map { prefix + $0.id })
        let stale = await center.pendingNotificationRequests().map(\.identifier).filter { $0.hasPrefix(prefix) && !keep.contains($0) }
        center.removePendingNotificationRequests(withIdentifiers: stale)
        for note in notes {
            guard let raw = note.dueDate, let due = CalendarReminders.parseDue(raw), due > .now else { continue }
            let content = UNMutableNotificationContent()
            content.title = note.title ?? "Calendar Reminder"
            content.body = note.items?.first?.text ?? ""
            content.sound = .default
            content.userInfo = ["feature": Feature.calendar.rawValue]
            let parts = Calendar.current.dateComponents([.year, .month, .day, .hour, .minute, .second], from: due)
            try? await center.add(UNNotificationRequest(identifier: prefix + note.id, content: content,
                                                        trigger: UNCalendarNotificationTrigger(dateMatching: parts, repeats: false)))
        }
    }

    // MARK: Email

    func refreshEmail(_ client: OdysseusClient) async {
        guard let state = try? await client.emailUnreadState(accountID: nil) else { email = nil; return }
        let seen = UserDefaults.standard.integer(forKey: Key.emailSeen)
        let urgency = try? await client.emailUrgencyState()
        email = Self.emailLevel(state, seen: seen, maxScore: urgency?.maxScore ?? 0)
    }

    /// emailInbox.js:315-364: a dot when unread mail is newer than the last seen uid;
    /// urgency 3+ is red, 2 orange.
    nonisolated static func emailLevel(_ s: EmailUnreadState, seen: Int, maxScore: Int) -> Level? {
        guard s.unreadCount > 0, (s.maxUid ?? 0) > seen else { return nil }
        return maxScore >= 3 ? .alert : maxScore >= 2 ? .warn : .normal
    }

    // MARK: Calendar

    func refreshCalendar(_ client: OdysseusClient, now: Date = .now) async {
        let today = CalendarDay.key(now)
        guard let events = try? await client.calendarEvents(start: today, end: CalendarDay.adding(1, to: today)) else { return }
        let count = Self.todayCount(events, today: today)
        eventsToday = UserDefaults.standard.string(forKey: Key.calendarSeen) == today ? 0 : count
    }

    /// calendar.js `_todayCount`: all-day events spanning today, timed ones starting today.
    nonisolated static func todayCount(_ events: [CalendarEvent], today: String) -> Int {
        events.filter { e in
            e.allDay ? (e.startLocal().day <= today && e.lastDay() >= today) : e.startLocal().day == today
        }.count
    }

    // MARK: Cookbook, research, tasks

    func refreshWork(_ client: OdysseusClient) async {
        if let tasks = try? await client.downloadsTaskStatus() {
            cookbook = Self.cookbookStatus(tasks.map(\.status))
        }
        if let active = try? await client.activeResearch() {
            if active.count < researchRunning, model?.feature != .research { researchDone = true }
            researchRunning = active.count
            researchRound = active.first?.progress?.round
        }
        let received = TaskNotifier.shared.received
        if received != lastTaskCount {
            lastTaskCount = received
            if model?.feature != .tasks, let last = TaskNotifier.shared.last {
                tasks = last.succeeded ? (tasks == .error ? .error : .active) : .error
            }
        }
    }

    /// cookbookRunning.js:4263-4349: any error is red; otherwise completed/running/ready is green.
    nonisolated static func cookbookStatus(_ statuses: [String]) -> Status {
        if statuses.contains("error") { return .error }
        return statuses.contains(where: { ["completed", "running", "ready"].contains($0) }) ? .active : .none
    }

    // MARK: Seen

    /// Opening a screen clears its badge, as the web's open handlers do.
    func seen(_ feature: Feature) {
        guard let client = model?.client else { return }
        switch feature {
        case .email:
            email = nil
            Task {
                if let uid = try? await client.emailUnreadState(accountID: nil).maxUid {
                    UserDefaults.standard.set(uid, forKey: Key.emailSeen)
                }
            }
        case .calendar:
            UserDefaults.standard.set(CalendarDay.key(.now), forKey: Key.calendarSeen)
            eventsToday = 0
        case .notes:
            UserDefaults.standard.set(Date.now.timeIntervalSince1970 * 1000, forKey: Key.notesDismissed)
            notesFired = 0
        case .cookbook: cookbook = .none
        case .research: researchDone = false
        case .tasks: tasks = .none
        default: break
        }
    }
}
