import Foundation
import OdysseusKit
import Testing
@testable import Odysseus

@MainActor struct ShellServicesTests {
    private func decode<T: Decodable>(_ type: T.Type, _ json: String) throws -> T {
        let d = JSONDecoder()
        d.keyDecodingStrategy = .convertFromSnakeCase
        return try d.decode(T.self, from: Data(json.utf8))
    }

    @Test func emailDotNeedsMailNewerThanSeen() throws {
        let s = try decode(EmailUnreadState.self, #"{"unread_count":3,"max_uid":40}"#)
        #expect(AppServices.emailLevel(s, seen: 40, maxScore: 0) == nil)
        #expect(AppServices.emailLevel(s, seen: 39, maxScore: 0) == .normal)
        #expect(AppServices.emailLevel(s, seen: 0, maxScore: 2) == .warn)
        #expect(AppServices.emailLevel(s, seen: 0, maxScore: 3) == .alert)
        let none = try decode(EmailUnreadState.self, #"{"unread_count":0,"max_uid":99}"#)
        #expect(AppServices.emailLevel(none, seen: 0, maxScore: 3) == nil)
    }

    @Test func todayCountCoversAllDaySpansAndTimedStarts() throws {
        let events = try decode([CalendarEvent].self, """
        [{"uid":"a","summary":"Trip","dtstart":"2026-10-05","dtend":"2026-10-08","all_day":true},
         {"uid":"b","summary":"Standup","dtstart":"2026-10-06T09:00:00","dtend":"2026-10-06T09:15:00","all_day":false},
         {"uid":"c","summary":"Tomorrow","dtstart":"2026-10-07T09:00:00","dtend":"2026-10-07T10:00:00","all_day":false},
         {"uid":"d","summary":"Ended","dtstart":"2026-10-04","dtend":"2026-10-06","all_day":true}]
        """)
        #expect(AppServices.todayCount(events, today: "2026-10-06") == 2)
    }

    @Test func firedRemindersSinceDismissal() throws {
        let now = Date()
        let iso: (Date) -> String = NoteSchedule.format
        let notes = try decode([Note].self, """
        [{"id":"1","title":"Call","note_type":"note","pinned":false,"archived":false,"due_date":"\(iso(now.addingTimeInterval(-600)))"},
         {"id":"2","title":"Old","note_type":"note","pinned":false,"archived":false,"due_date":"\(iso(now.addingTimeInterval(-7200)))"},
         {"id":"3","title":"Later","note_type":"note","pinned":false,"archived":false,"due_date":"\(iso(now.addingTimeInterval(600)))"},
         {"id":"4","title":"Done","note_type":"todo","pinned":false,"archived":false,"due_date":"\(iso(now.addingTimeInterval(-600)))",
          "items":[{"text":"x","done":true}]},
         {"id":"5","title":"Bare date","note_type":"note","pinned":false,"archived":false,"due_date":"2020-01-01"}]
        """)
        #expect(AppServices.firedCount(notes, dismissedAt: now.addingTimeInterval(-3600), now: now) == 1)
        #expect(AppServices.firedCount(notes, dismissedAt: .distantPast, now: now) == 2)
    }

    @Test func cookbookStatus() {
        #expect(AppServices.cookbookStatus(["running", "error"]) == .error)
        #expect(AppServices.cookbookStatus(["ready"]) == .active)
        #expect(AppServices.cookbookStatus(["stopped"]) == .none)
        #expect(AppServices.cookbookStatus([]) == .none)
    }

    @Test func defaultModelPrefersTheConfiguredPick() throws {
        let eps = try decode([ModelEndpoint].self, """
        [{"endpoint_id":"a","url":"http://a","models":["m1"],"offline":false},
         {"endpoint_id":"b","url":"http://b","models":["m2","m3"],"offline":false}]
        """)
        let pick = AppModel.defaultModel(DefaultChat(endpointId: "b", endpointUrl: nil, model: "m3"), in: eps)
        #expect(pick?.endpoint.endpointId == "b" && pick?.name == "m3")
        let endpointOnly = AppModel.defaultModel(DefaultChat(endpointId: "b", endpointUrl: nil, model: ""), in: eps)
        #expect(endpointOnly?.name == "m2")
        #expect(AppModel.defaultModel(nil, in: eps)?.name == "m1")
    }

    @Test func sessionKindsAndTitles() throws {
        func s(_ json: String) throws -> SessionSummary { try decode(SessionSummary.self, json) }
        #expect(SessionRow.kind(try s(#"{"id":"1","name":"[GRP] Team","is_important":true}"#)) == .favorite)
        #expect(SessionRow.kind(try s(#"{"id":"1","name":"[GRP] Team"}"#)) == .group)
        #expect(SessionRow.kind(try s(#"{"id":"1","name":"Fork: idea","has_documents":true}"#)) == .fork)
        #expect(SessionRow.kind(try s(#"{"id":"1","name":"x","has_documents":true,"mode":"agent"}"#)) == .documents)
        #expect(SessionRow.kind(try s(#"{"id":"1","name":"x","has_images":true}"#)) == .images)
        #expect(SessionRow.kind(try s(#"{"id":"1","name":"x","mode":"agent"}"#)) == .agent)
        #expect(SessionRow.kind(try s(#"{"id":"1","name":"x","mode":"research"}"#)) == .research)
        #expect(SessionRow.kind(try s(#"{"id":"1","name":"x","mode":"research_pending"}"#)) == .chat)
        #expect(SessionRow.displayName(try s(#"{"id":"1","name":"[GRP] Team sync"}"#)) == "Team sync")
        #expect(SessionRow.displayName(try s(#"{"id":"1","name":"Fork:  Plan"}"#)) == "Plan")
        #expect(SessionRow.displayName(try s(#"{"id":"1","name":""}"#)) == "New chat")
    }

    @Test func manageChatsFilterAndSort() throws {
        let all = try decode([SessionSummary].self, """
        [{"id":"1","name":"Beta","model":"org/qwen","folder":"Work","message_count":3,"last_message_at":"2026-10-01T00:00:00"},
         {"id":"2","name":"alpha","model":"llama","message_count":9,"last_message_at":"2026-10-03T00:00:00"},
         {"id":"3","name":"Gamma","model":"org/qwen","folder":"Work","message_count":1,"last_message_at":"2026-10-02T00:00:00"}]
        """)
        #expect(ManageChatsView.filter(all, search: "", folder: "", sort: "recent").map(\.id) == ["2", "3", "1"])
        #expect(ManageChatsView.filter(all, search: "", folder: "", sort: "oldest").map(\.id) == ["1", "3", "2"])
        #expect(ManageChatsView.filter(all, search: "", folder: "", sort: "most-messages").map(\.id) == ["2", "1", "3"])
        #expect(ManageChatsView.filter(all, search: "", folder: "", sort: "alpha").map(\.id) == ["2", "1", "3"])
        #expect(ManageChatsView.filter(all, search: "QWEN", folder: "Work", sort: "alpha").map(\.id) == ["1", "3"])
    }

    @Test func memoryTransferPrompts() {
        let url = URL(string: "http://127.0.0.1:7860/api/memory/transfers/abc/receive")!
        let p = MemoryTransfer.connectedPrompt(receiveURL: url, token: "tok")
        #expect(p.hasPrefix(MemoryTransfer.prompt))
        #expect(p.contains("-X POST 'http://127.0.0.1:7860/api/memory/transfers/abc/receive' -H 'Authorization: Bearer tok'"))
        #expect(MemoryTransfer.prompt.contains("fact, identity, preference, contact, project, goal, task"))
        #expect(MemoryTransfer.pastedArray("```json\n[{\"text\":\"a\"}]\n```") == "[{\"text\":\"a\"}]")
        #expect(MemoryTransfer.pastedArray(" [] ") == "[]")
        #expect(MemoryTransfer.pastedArray("{\"text\":\"a\"}") == nil)
        #expect(MemoryTransfer.pastedArray("not json") == nil)
    }

    @Test func vaultSummary() {
        #expect(VaultCard.summary(VaultConfig(unlocked: true, unlockedAt: "2026-10-06T10:00", bwInstalled: true))
                == "bw CLI: installed — Status: UNLOCKED — Last unlock: 2026-10-06T10:00")
        #expect(VaultCard.summary(VaultConfig(unlocked: false, bwInstalled: false))
                == "bw CLI: NOT installed (install nodejs-bitwarden-cli) — Status: locked")
    }
}
