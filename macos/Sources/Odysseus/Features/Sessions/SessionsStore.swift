import AppKit
import Observation
import OdysseusKit

/// Sidebar state the web keeps in localStorage (sessions.js, sidebar-layout.js, init.js,
/// section-management.js), stored under the same keys in UserDefaults, plus the actions
/// on sessions that AppModel doesn't have (folders, favourites, archive, bulk, incognito).
@MainActor @Observable
final class SessionsStore {
    static let shared = SessionsStore()

    /// Web sort picker: last active, newest, or grouped by folder (sessions.js:29).
    enum Sort: String, CaseIterable, Identifiable {
        case active, newest, group
        var id: String { rawValue }
        var title: String { ["active": "Last Active", "newest": "Newest", "group": "By Folder"][rawValue]! }
    }

    /// sidebar-layout.js: full sidebar, 48px icon rail ("mini"), or hidden ("off").
    enum Layout: String { case full, mini, off }

    static let maxVisible = 10       // SIDEBAR_MAX_VISIBLE
    static let folderMaxVisible = 10 // FOLDER_MAX_VISIBLE
    static let widthRange: ClosedRange<Double> = 200...500
    static let unsorted = "__unsorted__"

    var sort: Sort = Sort(rawValue: UserDefaults.standard.string(forKey: "odysseus-session-sort") ?? "") ?? .active {
        didSet { UserDefaults.standard.set(sort.rawValue, forKey: "odysseus-session-sort") }
    }
    var layout: Layout = Layout(rawValue: UserDefaults.standard.string(forKey: "odysseus-sidebar-mode") ?? "") ?? .full {
        didSet { UserDefaults.standard.set(layout.rawValue, forKey: "odysseus-sidebar-mode") }
    }
    var width: Double = clamp(UserDefaults.standard.object(forKey: "sidebar-width") as? Double ?? 240) {
        didSet { UserDefaults.standard.set(width, forKey: "sidebar-width") }
    }
    /// Folder name → open. Missing means open (the web stores `false` for collapsed).
    var folderOpen: [String: Bool] = Defaults.json("odysseus-folder-state") ?? [:] {
        didSet { Defaults.setJSON(folderOpen, "odysseus-folder-state") }
    }
    var folderOrder: [String] = Defaults.json("odysseus-folder-order") ?? [] {
        didSet { Defaults.setJSON(folderOrder, "odysseus-folder-order") }
    }
    /// Manual drag order of session ids (dragSort.js storageKey "session-order").
    var order: [String] = Defaults.json("session-order") ?? [] {
        didSet { Defaults.setJSON(order, "session-order") }
    }
    /// "session:Today" → collapsed (sessions.js date section headers).
    var collapsedBuckets: [String: Bool] = Defaults.json("odysseus-date-section-collapsed") ?? [:] {
        didSet { Defaults.setJSON(collapsedBuckets, "odysseus-date-section-collapsed") }
    }
    /// Sidebar sections collapsed (section-management.js `section-collapsed`).
    var collapsedSections: [String: Bool] = Defaults.json("section-collapsed") ?? [:] {
        didSet { Defaults.setJSON(collapsedSections, "section-collapsed") }
    }

    var showAll = false
    var expandedFolders: Set<String> = []
    var selecting = false
    var selection: Set<String> = []
    var showArchive = false

    /// Incognito: new chats are created as "Nobody" (hidden server-side) and deleted when left.
    var incognito = false
    @ObservationIgnored private(set) var incognitoIDs: Set<String> = []

    static func clamp(_ w: Double) -> Double { min(max(w, widthRange.lowerBound), widthRange.upperBound) }

    // MARK: Layout

    func toggleSidebar() { layout = layout == .full ? .mini : .full }

    // MARK: Ordering (pure, tested)

    /// Visible sessions in the saved manual order, unknown ones appended (sessions.js:1081-1103).
    static func ordered(_ sessions: [SessionSummary], by order: [String]) -> [SessionSummary] {
        let rank = Dictionary(order.enumerated().map { ($1, $0) }, uniquingKeysWith: { a, _ in a })
        return sessions.enumerated().sorted { a, b in
            (rank[a.element.id] ?? Int.max, a.offset) < (rank[b.element.id] ?? Int.max, b.offset)
        }.map(\.element)
    }

    /// Flat sort: favourites first, then by last message (active) or creation (newest).
    static func flat(_ sessions: [SessionSummary], sort: Sort) -> [SessionSummary] {
        let key: (SessionSummary) -> String = sort == .newest
            ? { $0.createdAt ?? "" }
            : { $0.lastMessageAt ?? $0.updatedAt ?? $0.createdAt ?? "" }
        let sorted = sessions.sorted { key($0) > key($1) }
        return sorted.filter { $0.isImportant == true } + sorted.filter { $0.isImportant != true }
    }

    /// Folders in saved order (new ones after), each with favourites first; then unfiled.
    static func grouped(_ sessions: [SessionSummary], folderOrder: [String])
        -> (folders: [(name: String, sessions: [SessionSummary])], unfiled: [SessionSummary]) {
        func starred(_ a: [SessionSummary]) -> [SessionSummary] {
            a.filter { $0.isImportant == true } + a.filter { $0.isImportant != true }
        }
        var byFolder: [String: [SessionSummary]] = [:]
        var names: [String] = []
        for s in sessions {
            guard let f = s.folder, !f.isEmpty else { continue }
            if byFolder[f] == nil { names.append(f) }
            byFolder[f, default: []].append(s)
        }
        let ordered = folderOrder.filter { byFolder[$0] != nil } + names.filter { !folderOrder.contains($0) }
        return (ordered.map { ($0, starred(byFolder[$0]!)) },
                starred(sessions.filter { ($0.folder ?? "").isEmpty }))
    }

    /// Web `_dateBucketLabel`: Today, Yesterday, weekday, month/day, "N days ago", "N years ago".
    static func bucket(_ iso: String?, now: Date = .now, calendar: Calendar = .current) -> String {
        guard let date = TaskSchedule.date(iso) else { return "Older" }
        let days = calendar.dateComponents([.day], from: calendar.startOfDay(for: date),
                                           to: calendar.startOfDay(for: now)).day ?? 0
        switch days {
        case ..<1: return "Today"
        case 1: return "Yesterday"
        case 2..<7: return date.formatted(.dateTime.weekday(.wide))
        case 365...: let y = days / 365; return "\(y) \(y == 1 ? "year" : "years") ago"
        case 180...: return "6 months ago"
        case 30...: return "\(days / 30 * 30) days ago"
        default:
            let sameYear = calendar.component(.year, from: date) == calendar.component(.year, from: now)
            return sameYear ? date.formatted(.dateTime.month(.wide).day())
                            : date.formatted(.dateTime.month(.wide).day().year())
        }
    }

    /// "5m", "3h", "2d" (sessions.js `_arcRelativeTime`).
    static func relative(_ iso: String?, now: Date = .now) -> String {
        guard let date = TaskSchedule.date(iso) else { return "" }
        let s = max(0, Int(now.timeIntervalSince(date)))
        switch s {
        case ..<60: return "now"
        case ..<3600: return "\(s / 60)m"
        case ..<86_400: return "\(s / 3600)h"
        case ..<(86_400 * 30): return "\(s / 86_400)d"
        case ..<(86_400 * 365): return "\(s / (86_400 * 30))mo"
        default: return "\(s / (86_400 * 365))y"
        }
    }

    static func activity(_ s: SessionSummary) -> String? { s.lastMessageAt ?? s.updatedAt ?? s.createdAt }

    /// Moves `id` to just before `target` in the full visible order (drag-sort drop).
    static func reorder(_ order: [String], move id: String, before target: String) -> [String] {
        guard id != target else { return order }
        var o = order.filter { $0 != id }
        o.insert(id, at: o.firstIndex(of: target) ?? o.endIndex)
        return o
    }

    // MARK: Actions

    func isBucketCollapsed(_ label: String) -> Bool { collapsedBuckets["session:\(label)"] == true }
    func toggleBucket(_ label: String) { collapsedBuckets["session:\(label)"] = !isBucketCollapsed(label) }
    func isFolderOpen(_ name: String) -> Bool { folderOpen[name] != false }
    func toggleFolder(_ name: String) { folderOpen[name] = !isFolderOpen(name) }

    func moveSession(_ id: String, before target: String, in visible: [SessionSummary]) {
        order = Self.reorder(visible.map(\.id), move: id, before: target)
    }

    func moveFolder(_ name: String, before target: String, in names: [String]) {
        folderOrder = Self.reorder(names, move: name, before: target)
    }

    func setFolder(_ ids: [String], _ folder: String?, model: AppModel) async {
        for id in ids { try? await model.client.setFolder(sessionID: id, folder: folder) }
        if folder != nil { sort = .group }  // web flips to By Folder so the move is visible
        await model.refreshSessions()
    }

    func renameFolder(_ name: String, to new: String, model: AppModel) async {
        let new = new.trimmingCharacters(in: .whitespaces)
        guard !new.isEmpty, new != name else { return }
        await setFolder(model.sessions.filter { $0.folder == name }.map(\.id), new, model: model)
        folderOrder = folderOrder.map { $0 == name ? new : $0 }
    }

    func toggleFavorite(_ s: SessionSummary, model: AppModel) async {
        let on = s.isImportant != true
        do {
            try await model.client.setImportant(id: s.id, on)
            Toast.show(on ? "Favorited" : "Unfavorited", style: .success)
        } catch { Toast.show(AppModel.describe(error), style: .error) }
        await model.refreshSessions()
    }

    func archive(_ ids: [String], model: AppModel) async {
        for id in ids { try? await model.client.archiveSession(id: id) }
        if let sid = model.selectedSessionID, ids.contains(sid) { model.newChat() }
        Toast.show(ids.count == 1 ? "Session archived" : "\(ids.count) sessions archived", style: .success)
        await model.refreshSessions()
    }

    /// Deletes, skipping favourites as the web does ("Unfavorite before deleting").
    func delete(_ ids: [String], model: AppModel) async {
        let starred = Set(model.sessions.filter { $0.isImportant == true }.map(\.id))
        let targets = ids.filter { !starred.contains($0) }
        if targets.isEmpty { Toast.show("Unfavorite before deleting"); return }
        for id in targets { await model.delete(id) }
        selection.subtract(targets)
        if targets.count < ids.count { Toast.show("Skipped \(ids.count - targets.count) favorited") }
    }

    func copyTranscript(_ id: String, model: AppModel) async {
        guard let h = try? await model.client.history(sessionID: id), !h.history.isEmpty else {
            Toast.show("No messages to copy"); return
        }
        let text = h.history.map { "\($0.role == "user" ? "You" : "AI"): \($0.text)" }.joined(separator: "\n\n")
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(text, forType: .string)
        Toast.show("Chat copied to clipboard", style: .success)
    }

    // MARK: Incognito

    func markIncognito(_ id: String) { incognitoIDs.insert(id) }

    /// Deletes incognito chats other than the open one (sessions.js `_cleanupIncognitoSessions`).
    func purgeIncognito(keeping current: String?, model: AppModel) async {
        let stale = incognitoIDs.subtracting([current].compactMap { $0 })
        guard !stale.isEmpty else { return }
        incognitoIDs.subtract(stale)
        for id in stale { try? await model.client.deleteSession(id: id) }
    }
}

/// JSON values in UserDefaults, matching the web's `Storage.getJSON/setJSON`.
private enum Defaults {
    static func json<T: Decodable>(_ key: String) -> T? {
        let raw = UserDefaults.standard.string(forKey: key).map { Data($0.utf8) } ?? UserDefaults.standard.data(forKey: key)
        return raw.flatMap { try? JSONDecoder().decode(T.self, from: $0) }
    }

    static func setJSON(_ value: some Encodable, _ key: String) {
        UserDefaults.standard.set((try? JSONEncoder().encode(value)).map { String(decoding: $0, as: UTF8.self) }, forKey: key)
    }
}
