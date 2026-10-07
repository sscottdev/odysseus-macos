import AppKit
import OdysseusKit
import UserNotifications

/// The one app-wide `/api/events` listener (src/event_bus.py `stream`), started after sign-in.
/// Turns events into macOS notifications (chatStream.js `notifyStreamComplete`,
/// `notifyResearchComplete`, emailInbox.js), in-app toasts, sidebar run/unread dots and
/// the Dock badge. Features subscribe with `for await e in NotificationCenterStore.shared.events()`
/// instead of opening their own stream.
@MainActor @Observable
final class NotificationCenterStore {
    static let shared = NotificationCenterStore()

    private(set) var connected = false
    /// Sessions with a chat run in progress (chat_run_started → chat_run_finished).
    private(set) var running: Set<String> = []
    /// Sessions whose reply finished while you weren't looking at them.
    private(set) var unread: Set<String> = []
    /// Research/email/task events that arrived while the app was in the background.
    private(set) var pending = 0

    /// False outside a .app bundle, where UNUserNotificationCenter traps; toasts only then.
    let posting = Bundle.main.bundleURL.pathExtension == "app"

    @ObservationIgnored private var listener: Task<Void, Never>?
    @ObservationIgnored private var subscribers: [UUID: AsyncStream<ServerEvent>.Continuation] = [:]
    @ObservationIgnored private weak var model: AppModel?
    @ObservationIgnored private let delegate = Delegate()

    var badge: Int { unread.count + pending }

    /// Idempotent. Reconnects with backoff (1s doubling to 30s) whenever the stream drops.
    func start(model: AppModel) {
        self.model = model
        guard listener == nil else { return }
        // Tasks keeps its own poster; start it here so task notifications don't wait for
        // the Tasks screen, then take the delegate so every click routes through us.
        TaskNotifier.shared.start(client: model.client) { model.feature = .tasks }
        if posting {
            let center = UNUserNotificationCenter.current()
            center.delegate = delegate
            center.requestAuthorization(options: [.alert, .sound, .badge]) { _, _ in }
        }
        NotificationCenter.default.addObserver(forName: NSApplication.didBecomeActiveNotification, object: nil,
                                               queue: .main) { _ in
            MainActor.assumeIsolated { NotificationCenterStore.shared.pending = 0; NotificationCenterStore.shared.updateBadge() }
        }
        listener = Task { [client = model.client] in
            var delay = 1.0
            while !Task.isCancelled {
                do {
                    for try await event in try await client.events() {
                        connected = true
                        delay = 1
                        handle(event)
                    }
                } catch {}
                connected = false
                try? await Task.sleep(for: .seconds(delay))
                delay = min(delay * 2, 30)
            }
        }
    }

    /// Every server event, for as long as the caller iterates.
    func events() -> AsyncStream<ServerEvent> {
        let id = UUID()
        return AsyncStream { continuation in
            subscribers[id] = continuation
            continuation.onTermination = { _ in Task { @MainActor in NotificationCenterStore.shared.subscribers[id] = nil } }
        }
    }

    func markRead(_ sessionID: String?) {
        guard let sessionID, unread.remove(sessionID) != nil else { return }
        updateBadge()
    }

    // MARK: Routing

    func handle(_ event: ServerEvent) {
        for c in subscribers.values { c.yield(event) }
        let sid = event.payload["session_id"]?.stringValue
        // A run in a chat the sidebar doesn't list yet (agent, task, another client): reload it.
        if let sid, event.type.hasPrefix("chat_run_"), let model, !model.sessions.contains(where: { $0.id == sid }) {
            Task { await model.refreshSessions() }
        }
        switch event.type {
        case "chat_run_started":
            if let sid { running.insert(sid) }
        case "chat_run_finished":
            guard let sid else { return }
            running.remove(sid)
            let status = event.payload["status"]?.stringValue ?? "done"
            guard status != "stopped" else { return }
            let name = model?.sessions.first { $0.id == sid }?.name ?? "a chat"
            guard sid != QuickChatPanel.shared.chat.sessionID else { return }  // the panel shows it live
            let viewing = NSApplication.shared.isActive && model?.feature == .chat && model?.selectedSessionID == sid
            if !viewing { unread.insert(sid) }
            if status == "error" {
                notify(title: "Response failed", body: "The reply in \(name) stopped with an error.",
                       target: .session(sid), always: true)
            } else if !viewing {
                notify(title: "Response Complete", body: "Response ready in \(name)", target: .session(sid))
                if NSApplication.shared.isActive {
                    Toast.show("Response ready in \(name)", action: ("Open", { Task { await self.model?.open(sid) } }))
                }
            }
        case "research_completed":
            notify(title: "Research Complete", body: "Your deep research has completed", target: .feature(.research))
        case "email_received":
            notify(title: "New email", body: "A new message arrived in your inbox", target: .feature(.email))
        case "task_notification":
            if !NSApplication.shared.isActive { pending += 1 }  // TaskNotifier posts it
        default:
            return
        }
        updateBadge()
    }

    enum Target {
        case session(String), feature(Feature)
        var userInfo: [String: String] {
            switch self {
            case let .session(id): ["session": id]
            case let .feature(f): ["feature": f.rawValue]
            }
        }
    }

    /// Banner while the app is in the background (errors always), else nothing: the UI shows it.
    private func notify(title: String, body: String, target: Target, always: Bool = false) {
        let background = !NSApplication.shared.isActive
        if background, case .feature = target { pending += 1 }
        if !background && always { Toast.show(body, style: .error) }
        guard background || always, posting else { return }
        let content = UNMutableNotificationContent()
        content.title = title
        content.body = body
        content.sound = .default
        content.userInfo = target.userInfo
        UNUserNotificationCenter.current().add(UNNotificationRequest(identifier: UUID().uuidString, content: content, trigger: nil))
    }

    private func updateBadge() {
        NSApplication.shared.dockTile.badgeLabel = badge > 0 ? String(badge) : nil
    }

    /// Opens the session or feature a clicked notification points at.
    func open(_ info: [AnyHashable: Any]) {
        guard let model else { return }
        MainWindow.show()
        if let sid = info["session"] as? String {
            Task { await model.open(sid) }
        } else if let raw = info["feature"] as? String, let f = Feature(rawValue: raw) {
            model.feature = f
        } else {
            model.feature = .tasks  // TaskNotifier's banners carry no target
        }
    }

    private final class Delegate: NSObject, UNUserNotificationCenterDelegate, Sendable {
        func userNotificationCenter(_ center: UNUserNotificationCenter, willPresent notification: UNNotification)
            async -> UNNotificationPresentationOptions { [.banner, .list, .sound] }

        func userNotificationCenter(_ center: UNUserNotificationCenter, didReceive response: UNNotificationResponse) async {
            let info = response.notification.request.content.userInfo
            let pairs = info.compactMap { k, v in (k as? String).flatMap { key in (v as? String).map { (key, $0) } } }
            let clean = Dictionary(pairs, uniquingKeysWith: { a, _ in a })
            await MainActor.run { NotificationCenterStore.shared.open(clean) }
        }
    }
}
