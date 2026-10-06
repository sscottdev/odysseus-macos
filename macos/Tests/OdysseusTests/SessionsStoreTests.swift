import Foundation
import OdysseusKit
import Testing
@testable import Odysseus

private func s(_ id: String, folder: String? = nil, star: Bool = false, created: String = "", last: String? = nil) -> SessionSummary {
    var json: [String: Any] = ["id": id, "is_important": star, "created_at": created]
    if let folder { json["folder"] = folder }
    if let last { json["last_message_at"] = last }
    let d = JSONDecoder()
    d.keyDecodingStrategy = .convertFromSnakeCase
    return try! d.decode(SessionSummary.self, from: JSONSerialization.data(withJSONObject: json))
}

@MainActor struct SessionsStoreTests {
    @Test func savedOrderFirstThenNew() {
        let out = SessionsStore.ordered([s("a"), s("b"), s("c")], by: ["c", "gone", "a"])
        #expect(out.map(\.id) == ["c", "a", "b"])
    }

    @Test func flatPutsFavoritesFirstThenSorts() {
        let list = [s("old", last: "2026-01-01T00:00:00"), s("new", last: "2026-05-01T00:00:00"),
                    s("fav", star: true, last: "2025-01-01T00:00:00")]
        #expect(SessionsStore.flat(list, sort: .active).map(\.id) == ["fav", "new", "old"])
        let byCreated = [s("x", created: "2026-02-01"), s("y", created: "2026-03-01")]
        #expect(SessionsStore.flat(byCreated, sort: .newest).map(\.id) == ["y", "x"])
    }

    @Test func groupedHonoursFolderOrderAndStars() {
        let g = SessionsStore.grouped([s("1", folder: "Work"), s("2", folder: "Home"), s("3"),
                                       s("4", folder: "Work", star: true), s("5", folder: "")],
                                      folderOrder: ["Home", "Missing"])
        #expect(g.folders.map(\.name) == ["Home", "Work"])
        #expect(g.folders[1].sessions.map(\.id) == ["4", "1"])
        #expect(g.unfiled.map(\.id) == ["3", "5"])
    }

    @Test func dateBuckets() {
        var cal = Calendar(identifier: .gregorian)
        cal.timeZone = TimeZone(identifier: "UTC")!
        let now = ISO8601DateFormatter().date(from: "2026-10-06T12:00:00Z")!
        #expect(SessionsStore.bucket("2026-10-06T01:00:00.123456", now: now, calendar: cal) == "Today")
        #expect(SessionsStore.bucket("2026-10-05T23:00:00", now: now, calendar: cal) == "Yesterday")
        #expect(SessionsStore.bucket("2026-08-01T10:00:00", now: now, calendar: cal) == "60 days ago")
        #expect(SessionsStore.bucket("2026-01-01T10:00:00", now: now, calendar: cal) == "6 months ago")
        #expect(SessionsStore.bucket("2024-01-01T10:00:00", now: now, calendar: cal) == "2 years ago")
        #expect(SessionsStore.bucket(nil, now: now, calendar: cal) == "Older")
    }

    @Test func relativeTimes() {
        let now = ISO8601DateFormatter().date(from: "2026-10-06T12:00:00Z")!
        #expect(SessionsStore.relative("2026-10-06T11:59:30", now: now) == "now")
        #expect(SessionsStore.relative("2026-10-06T11:15:00", now: now) == "45m")
        #expect(SessionsStore.relative("2026-10-06T07:00:00", now: now) == "5h")
        #expect(SessionsStore.relative("2026-10-01T12:00:00", now: now) == "5d")
    }

    @Test func reorderMovesBeforeTarget() {
        #expect(SessionsStore.reorder(["a", "b", "c", "d"], move: "d", before: "b") == ["a", "d", "b", "c"])
        #expect(SessionsStore.reorder(["a", "b", "c"], move: "a", before: "c") == ["b", "a", "c"])
        #expect(SessionsStore.reorder(["a", "b"], move: "a", before: "a") == ["a", "b"])
    }

    @Test func bucketedRunsConsecutiveLabels() {
        let now = ISO8601DateFormatter().date(from: "2026-10-06T12:00:00Z")!
        let groups = SessionListView.bucketed([s("1", last: "2026-10-06T10:00:00"), s("2", last: "2026-10-06T09:00:00"),
                                               s("3", last: "2025-01-01T00:00:00")], now: now)
        #expect(groups.map(\.items.count) == [2, 1])
    }

    @Test func visibilityHidesToolsWithSection() {
        let data = try! JSONEncoder().encode(["tools-section": false, "sidebar-brand": false])
        let vis = SidebarView.visibility(data)
        #expect(!vis("tool-notes"))
        #expect(!vis("sidebar-brand"))
        #expect(vis("sidebar-search"))
        #expect(!SidebarView.visibility(Data())("rag-toggle-btn"))
        #expect(Feature.brain.visibilityKey == "tool-memory")
    }
}
