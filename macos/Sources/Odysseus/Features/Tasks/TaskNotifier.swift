import OdysseusKit
import SwiftUI
import UserNotifications

/// Listens to `/api/events` for `task_notification` frames and posts each as a
/// macOS notification (the web polls the draining /api/tasks/notifications queue instead).
/// ponytail: started by TasksView on first appear; belongs at app start (AppModel.enter).
@MainActor @Observable
final class TaskNotifier {
    static let shared = TaskNotifier()

    /// Bumps on every task notification, so open screens can refresh.
    private(set) var received = 0
    private(set) var last: TaskNotification?
    /// False outside a .app bundle, where UNUserNotificationCenter traps; screens toast instead.
    let posting = Bundle.main.bundleURL.pathExtension == "app"

    @ObservationIgnored private var listener: Task<Void, Never>?
    @ObservationIgnored private let delegate = Delegate()
    @ObservationIgnored fileprivate var onOpen: (() -> Void)?

    func start(client: OdysseusClient, onOpen: @escaping () -> Void) {
        self.onOpen = onOpen
        guard listener == nil else { return }
        if posting {
            let center = UNUserNotificationCenter.current()
            center.delegate = delegate
            center.requestAuthorization(options: [.alert, .sound]) { _, _ in }
        }
        listener = Task {
            while !Task.isCancelled {
                do {
                    for try await event in try await client.events() {
                        if let note = TaskNotification(event) { post(note) }
                    }
                } catch {}
                try? await Task.sleep(for: .seconds(3))  // backend restarting or stream dropped: reconnect
            }
        }
    }

    private func post(_ n: TaskNotification) {
        last = n
        received += 1
        guard posting else { return }
        let content = UNMutableNotificationContent()
        let body = (n.body ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        if n.succeeded && !body.isEmpty {
            content.title = n.taskName  // output target "notification": the result is the message
            content.body = body
        } else {
            content.title = n.succeeded ? "Task finished" : "Task failed"
            content.body = n.succeeded || body.isEmpty ? n.taskName : "\(n.taskName): \(body)"
        }
        content.sound = .default
        content.threadIdentifier = "tasks"
        UNUserNotificationCenter.current().add(
            UNNotificationRequest(identifier: "task-\(n.taskID ?? "")-\(UUID().uuidString)", content: content, trigger: nil))
    }

    /// Shows banners while the app is frontmost and opens Tasks on click.
    private final class Delegate: NSObject, UNUserNotificationCenterDelegate, Sendable {
        func userNotificationCenter(_ center: UNUserNotificationCenter, willPresent notification: UNNotification)
            async -> UNNotificationPresentationOptions { [.banner, .list, .sound] }

        func userNotificationCenter(_ center: UNUserNotificationCenter, didReceive response: UNNotificationResponse) async {
            await MainActor.run { TaskNotifier.shared.onOpen?() }
        }
    }
}
