import Foundation
import OdysseusKit
import Testing
@testable import Odysseus

@MainActor struct NotificationCenterStoreTests {
    private func event(_ json: String) -> ServerEvent {
        let payload = try! JSONDecoder().decode(JSONValue.self, from: Data(json.utf8))
        return ServerEvent(type: payload["type"]?.stringValue ?? "", payload: payload)
    }

    @Test func runLifecycleTracksRunningAndUnread() async {
        let store = NotificationCenterStore.shared
        var seen: [String] = []
        let sub = Task { for await e in store.events() { seen.append(e.type); if seen.count == 2 { break } } }
        await Task.yield()
        store.handle(event(#"{"type":"chat_run_started","session_id":"t1","run_id":"r"}"#))
        #expect(store.running.contains("t1"))
        store.handle(event(#"{"type":"chat_run_finished","session_id":"t1","run_id":"r","status":"done"}"#))
        #expect(!store.running.contains("t1"))
        #expect(store.unread.contains("t1"))  // not the open chat
        #expect(store.badge >= 1)
        store.markRead("t1")
        #expect(!store.unread.contains("t1"))
        await sub.value
        #expect(seen == ["chat_run_started", "chat_run_finished"])
    }

    @Test func stoppedRunIsNotUnread() {
        let store = NotificationCenterStore.shared
        store.handle(event(#"{"type":"chat_run_started","session_id":"t2"}"#))
        store.handle(event(#"{"type":"chat_run_finished","session_id":"t2","status":"stopped"}"#))
        #expect(!store.running.contains("t2"))
        #expect(!store.unread.contains("t2"))
    }
}
