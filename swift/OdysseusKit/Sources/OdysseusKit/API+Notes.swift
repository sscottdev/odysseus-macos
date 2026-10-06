import Foundation

// Notes (routes/note/note_routes.py, static/js/notes.js): Keep-style notes and
// checklists with colours, tags, pinning, archive, reminders and manual order.

/// One checklist row. Stored as the raw JSON object so fields this client doesn't
/// know (agent_status, agent_session_id, …) survive a save round-trip.
public struct NoteItem: Codable, Hashable, Sendable {
    public var fields: [String: JSONValue]

    public init(text: String = "", done: Bool = false, indent: Int = 0) {
        fields = ["id": .string(String(UUID().uuidString.prefix(8)).lowercased()),
                  "text": .string(text), "done": .bool(done), "indent": .number(Double(indent))]
    }

    public init(from decoder: Decoder) throws { fields = try [String: JSONValue](from: decoder) }
    public func encode(to encoder: Encoder) throws { try fields.encode(to: encoder) }

    public var text: String {
        get { fields["text"]?.stringValue ?? "" }
        set { fields["text"] = .string(newValue) }
    }
    public var done: Bool {
        get { fields["done"]?.boolValue ?? fields["checked"]?.boolValue ?? false }
        set { fields["done"] = .bool(newValue) }
    }
    /// 0...3 levels of nesting (notes.js caps at 3).
    public var indent: Int {
        get { min(max(fields["indent"]?.intValue ?? 0, 0), 3) }
        set { fields["indent"] = .number(Double(min(max(newValue, 0), 3))) }
    }
}

public struct Note: Decodable, Sendable, Identifiable, Hashable {
    public var id: String
    public var title: String
    public var content: String?
    public var items: [NoteItem]?
    public var noteType: String
    /// "" / nil, a preset name (red, orange, …) or "bg:<image url>".
    public var color: String?
    /// Space-separated tags without '#'.
    public var label: String?
    public var pinned: Bool
    public var archived: Bool
    /// "YYYY-MM-DD" (due date) or "YYYY-MM-DDTHH:MM" (reminder), local time.
    public var dueDate: String?
    public var repeatRule: String?
    public var sortOrder: Int
    public var imageUrl: String?
    public var agentSessionId: String?
    public var updatedAt: String?

    enum CodingKeys: String, CodingKey {
        case id, title, content, items, noteType, color, label, pinned, archived, dueDate,
             sortOrder, imageUrl, agentSessionId, updatedAt
        case repeatRule = "repeat"
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = try c.decode(String.self, forKey: .id)
        title = try c.decodeIfPresent(String.self, forKey: .title) ?? ""
        content = try c.decodeIfPresent(String.self, forKey: .content)
        items = try c.decodeIfPresent([NoteItem].self, forKey: .items)
        noteType = try c.decodeIfPresent(String.self, forKey: .noteType) ?? "note"
        color = try c.decodeIfPresent(String.self, forKey: .color)
        label = try c.decodeIfPresent(String.self, forKey: .label)
        pinned = try c.decodeIfPresent(Bool.self, forKey: .pinned) ?? false
        archived = try c.decodeIfPresent(Bool.self, forKey: .archived) ?? false
        dueDate = try c.decodeIfPresent(String.self, forKey: .dueDate)
        repeatRule = try c.decodeIfPresent(String.self, forKey: .repeatRule)
        sortOrder = try c.decodeIfPresent(Int.self, forKey: .sortOrder) ?? 0
        imageUrl = try c.decodeIfPresent(String.self, forKey: .imageUrl)
        agentSessionId = try c.decodeIfPresent(String.self, forKey: .agentSessionId)
        updatedAt = try c.decodeIfPresent(String.self, forKey: .updatedAt)
    }

    /// Todo, legacy goal and checklist notes carry `items`.
    public var hasItems: Bool { ["todo", "goal", "checklist"].contains(noteType) }
    /// Tags parsed from `label` (notes.js `_visibleNoteTags`).
    public var tags: [String] {
        var seen = Set<String>()
        return (label ?? "").split(whereSeparator: \.isWhitespace)
            .map { String($0.drop { $0 == "#" }) }
            .filter { !$0.isEmpty && $0 != "reminder" && seen.insert($0).inserted }
    }
    /// A due date with a time is a reminder; a bare date is just a due badge.
    public var isReminder: Bool { dueDate.map(NoteSchedule.hasTime) ?? false }
    public var reminderDate: Date? { isReminder ? dueDate.flatMap(NoteSchedule.parse) : nil }

    /// Notification title/body (note_routes.py `_reminder_text_from_note`).
    public var reminderText: (title: String, body: String) {
        let t = title.trimmingCharacters(in: .whitespaces)
        let heading = t.isEmpty ? "Note reminder" : t
        if let items, hasItems {
            let pending = items.filter { !$0.done }.map { $0.text.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty }
            if pending.isEmpty { return (heading, "\(items.count) item\(items.count == 1 ? "" : "s")") }
            let shown = pending.prefix(8).map { "- \($0)" }.joined(separator: "\n")
            let extra = pending.count > 8 ? "\n…and \(pending.count - 8) more" : ""
            return (heading, "Pending (\(pending.count)):\n\(shown)\(extra)")
        }
        return (heading, String((content ?? "").trimmingCharacters(in: .whitespacesAndNewlines).prefix(400)))
    }

    /// Markdown-ish text for the clipboard (notes.js `_serializeNoteForCopy`).
    public var copyText: String {
        var lines: [String] = []
        if !title.isEmpty { lines.append(title) }
        if let content, !content.isEmpty { lines.append(content) }
        let rows = (items ?? []).filter { !$0.text.trimmingCharacters(in: .whitespaces).isEmpty }
        if !rows.isEmpty {
            if !lines.isEmpty { lines.append("") }
            lines += rows.map { "- [\($0.done ? "x" : " ")] \($0.text.trimmingCharacters(in: .whitespaces))" }
        }
        return lines.joined(separator: "\n").trimmingCharacters(in: .whitespacesAndNewlines)
    }
}

/// Body for create (POST) and update (PUT). nil fields are omitted; the PUT route
/// ignores omitted/null fields, so clear a value with "" (or `[]` for items).
public struct NotePatch: Encodable, Sendable {
    public var title: String?
    public var content: String?
    public var items: [NoteItem]?
    public var noteType: String?
    public var color: String?
    public var label: String?
    public var pinned: Bool?
    public var archived: Bool?
    public var dueDate: String?
    public var repeatRule: String?
    public var imageUrl: String?
    public var sortOrder: Int?
    public var agentSessionId: String?

    enum CodingKeys: String, CodingKey {
        case title, content, items, noteType, color, label, pinned, archived, dueDate, imageUrl, sortOrder,
             agentSessionId
        case repeatRule = "repeat"
    }

    public init(title: String? = nil, content: String? = nil, items: [NoteItem]? = nil, noteType: String? = nil,
                color: String? = nil, label: String? = nil, pinned: Bool? = nil, archived: Bool? = nil,
                dueDate: String? = nil, repeatRule: String? = nil, imageUrl: String? = nil, sortOrder: Int? = nil,
                agentSessionId: String? = nil) {
        self.title = title; self.content = content; self.items = items; self.noteType = noteType
        self.color = color; self.label = label; self.pinned = pinned; self.archived = archived
        self.dueDate = dueDate; self.repeatRule = repeatRule; self.imageUrl = imageUrl; self.sortOrder = sortOrder
        self.agentSessionId = agentSessionId
    }
}

public struct ReminderDispatch: Decodable, Sendable {
    public var synthesis: String?
    public var emailSent: Bool?
}

extension OdysseusClient {
    /// Active notes (pinned first, then manual order) or the archive (newest first).
    public func notes(archived: Bool = false) async throws -> [Note] {
        struct Reply: Decodable { var notes: [Note] }
        let reply: Reply = try await getJSON("api/notes", query: archived ? ["archived": "true"] : [:])
        return reply.notes
    }

    public func createNote(_ note: NotePatch) async throws -> Note {
        try await sendJSON("api/notes", body: note)
    }

    @discardableResult
    public func updateNote(id: String, _ patch: NotePatch) async throws -> Note {
        try await sendJSON("api/notes/\(id)", method: "PUT", body: patch)
    }

    public func deleteNote(id: String) async throws {
        try await call("api/notes/\(id)", method: "DELETE")
    }

    /// Sets sort_order = position for each id.
    public func reorderNotes(ids: [String]) async throws {
        struct Body: Encodable { var ids: [String] }
        let _: Ignored = try await sendJSON("api/notes/reorder", body: Body(ids: ids))
    }

    /// Server-side dispatch of a due reminder (email/webhook per settings, optional LLM line).
    public func fireReminder(noteID: String) async throws -> ReminderDispatch {
        struct Body: Encodable { var noteId: String }
        return try await sendJSON("api/notes/fire-reminder", body: Body(noteId: noteID))
    }

    /// Uploads an image and returns its server path (`/api/upload/<id>`), the form
    /// notes store in `image_url` and `bg:` colours.
    public func uploadNoteImage(_ file: URL) async throws -> String {
        struct Reply: Decodable { struct File: Decodable { var id: String }; var files: [File] }
        let reply: Reply = try await upload("api/upload", files: [("files", file)])
        guard let id = reply.files.first?.id else { throw OdysseusError.decoding("upload returned no file") }
        return "/api/upload/\(id)"
    }

    /// Starts a background agent run on `prompt` in a new session (notes.js `_agentSolveNote`)
    /// and returns the session id. The run is detached server-side; this drains its stream
    /// in the background so it completes. The notes tool is disabled so the agent can't edit
    /// the source note.
    public func startNoteAgent(prompt: String, name: String) async throws -> String {
        struct DefaultChat: Decodable { var endpointUrl: String?; var model: String?; var endpointId: String? }
        struct Session: Decodable { var id: String }
        let dc: DefaultChat = try await getJSON("api/default-chat")
        guard let url = dc.endpointUrl, !url.isEmpty, let model = dc.model, !model.isEmpty else {
            throw OdysseusError.http(status: 400, body: #"{"detail":"No default chat model configured"}"#)
        }
        var fields = [("name", name), ("endpoint_url", url), ("model", model), ("skip_validation", "true")]
        if let id = dc.endpointId { fields.append(("endpoint_id", id)) }
        let session: Session = try await sendForm("api/session", fields: fields)
        let run = request("api/chat_stream", method: "POST", form: [
            ("message", prompt), ("session", session.id), ("mode", "agent"),
            ("disabled_tools", #"["manage_notes"]"#),
        ])
        Task.detached { [self] in _ = try? await raw(run) }
        return session.id
    }
}

// MARK: - Reminder scheduling (notes.js reminder presets and recurrence)

/// Reminder dates and repeat rules. Dates are local "YYYY-MM-DDTHH:MM" strings, as
/// the web stores them. Repeat values:
/// `none`, `daily`, `weekly:W`, `monthly:day:D`, `monthly:nth:N:W`, `monthly:last:W`, `yearly`
/// (W = 0…6 from Sunday). Legacy bare `weekly`/`monthly`/… are read via `normalize`.
public enum NoteSchedule {
    public static let weekdays = ["Sunday", "Monday", "Tuesday", "Wednesday", "Thursday", "Friday", "Saturday"]
    static let ordinals = ["1st", "2nd", "3rd", "4th", "5th"]
    static var cal: Calendar { Calendar.current }

    public static func hasTime(_ s: String) -> Bool { s.range(of: #"T\d{2}:\d{2}"#, options: .regularExpression) != nil }

    /// Parses the local forms the web writes, plus full ISO-8601 from agents.
    public static func parse(_ s: String) -> Date? {
        for format in ["yyyy-MM-dd'T'HH:mm", "yyyy-MM-dd'T'HH:mm:ss", "yyyy-MM-dd"] {
            let f = DateFormatter()
            f.locale = Locale(identifier: "en_US_POSIX")
            f.dateFormat = format
            if let d = f.date(from: s) { return d }
        }
        return try? Date(s, strategy: .iso8601)
    }

    public static func format(_ d: Date) -> String {
        let c = cal.dateComponents([.year, .month, .day, .hour, .minute], from: d)
        return String(format: "%04d-%02d-%02dT%02d:%02d", c.year!, c.month!, c.day!, c.hour!, c.minute!)
    }

    // Presets (notes.js `_laterTodayDate` / `_tomorrowDate` / `_nextWeekDate`).
    public static func laterToday(_ now: Date = .now) -> Date {
        let six = cal.date(bySettingHour: 18, minute: 0, second: 0, of: now)!
        return six.timeIntervalSince(now) < 3600 ? now.addingTimeInterval(3 * 3600) : six
    }
    public static func tomorrow(_ now: Date = .now) -> Date {
        cal.date(bySettingHour: 8, minute: 0, second: 0, of: cal.date(byAdding: .day, value: 1, to: now)!)!
    }
    public static func nextWeek(_ now: Date = .now) -> Date {
        let wd = cal.component(.weekday, from: now) - 1
        let days = (8 - wd) % 7 == 0 ? 7 : (8 - wd) % 7
        return cal.date(bySettingHour: 8, minute: 0, second: 0, of: cal.date(byAdding: .day, value: days, to: now)!)!
    }

    static func weekday(_ d: Date) -> Int { cal.component(.weekday, from: d) - 1 }
    static func nth(_ d: Date) -> Int { (cal.component(.day, from: d) + 6) / 7 }

    public static func normalize(_ repeat: String?, original: Date) -> String {
        guard let r = `repeat`, r != "none", !r.isEmpty else { return "none" }
        if r == "daily" || r == "yearly" || r.hasPrefix("weekly:") || r.hasPrefix("monthly:") { return r }
        switch r {
        case "weekly": return "weekly:\(weekday(original))"
        case "monthly": return "monthly:day:\(cal.component(.day, from: original))"
        case "monthly_nth_weekday": return "monthly:nth:\(nth(original)):\(weekday(original))"
        case "monthly_last_weekday": return "monthly:last:\(weekday(original))"
        default: return r
        }
    }

    public static func label(_ repeat: String?, original: Date) -> String {
        let norm = normalize(`repeat`, original: original)
        let p = norm.split(separator: ":").map(String.init)
        func day(_ s: String) -> String { Int(s).flatMap { weekdays.indices.contains($0) ? weekdays[$0] : nil } ?? "?" }
        func ord(_ s: String) -> String { Int(s).map { ordinals.indices.contains($0 - 1) ? ordinals[$0 - 1] : "\($0)th" } ?? "?" }
        switch (p.first, p.count) {
        case ("none", _): return ""
        case ("daily", _): return "Daily"
        case ("yearly", _): return "Yearly"
        case ("weekly", 2): return "Weekly on \(day(p[1]))s"
        case ("monthly", 3) where p[1] == "day": return "Monthly on day \(p[2])"
        case ("monthly", 4) where p[1] == "nth": return "Monthly on \(ord(p[2])) \(day(p[3]))"
        case ("monthly", 3) where p[1] == "last": return "Monthly on last \(day(p[2]))"
        default: return norm
        }
    }

    /// The `n`th `weekday` of a month (a missing 5th falls back to the 4th).
    static func nthWeekday(year: Int, month: Int, weekday: Int, n: Int) -> Date {
        let first = cal.date(from: DateComponents(year: year, month: month, day: 1))!
        var day = 1 + (weekday - self.weekday(first) + 7) % 7 + (n - 1) * 7
        if day > cal.range(of: .day, in: .month, for: first)!.count { day -= 7 }
        return cal.date(from: DateComponents(year: year, month: month, day: day))!
    }

    static func lastWeekday(year: Int, month: Int, weekday: Int) -> Date {
        let first = cal.date(from: DateComponents(year: year, month: month, day: 1))!
        let last = cal.range(of: .day, in: .month, for: first)!.count
        let lastDate = cal.date(from: DateComponents(year: year, month: month, day: last))!
        return cal.date(byAdding: .day, value: -((self.weekday(lastDate) - weekday + 7) % 7), to: lastDate)!
    }

    /// The monthly slot for `norm` in the given month, at `time` (hour, minute).
    static func monthlySlot(_ p: [String], year: Int, month: Int, time: (Int, Int)) -> Date? {
        var base: Date?
        switch p[1] {
        case "day":
            guard p.count > 2, let want = Int(p[2]) else { return nil }
            let first = cal.date(from: DateComponents(year: year, month: month, day: 1))!
            let last = cal.range(of: .day, in: .month, for: first)!.count
            base = cal.date(from: DateComponents(year: year, month: month, day: min(want, last)))
        case "nth":
            guard p.count > 3, let n = Int(p[2]), let wd = Int(p[3]) else { return nil }
            base = nthWeekday(year: year, month: month, weekday: wd, n: n)
        case "last":
            guard p.count > 2, let wd = Int(p[2]) else { return nil }
            base = lastWeekday(year: year, month: month, weekday: wd)
        default: return nil
        }
        return base.flatMap { cal.date(bySettingHour: time.0, minute: time.1, second: 0, of: $0) }
    }

    /// Next occurrence strictly after `now` for a recurring reminder (notes.js
    /// `_advanceRecurring`), or nil when it doesn't repeat.
    public static func advance(_ dueDate: String, repeat: String?, now: Date = .now) -> String? {
        guard let orig = parse(dueDate) else { return nil }
        let norm = normalize(`repeat`, original: orig)
        let p = norm.split(separator: ":").map(String.init)
        let time = (cal.component(.hour, from: orig), cal.component(.minute, from: orig))
        var d = orig
        func step() -> Bool {
            switch p.first {
            case "daily": d = cal.date(byAdding: .day, value: 1, to: d)!
            case "yearly": d = cal.date(byAdding: .year, value: 1, to: d)!
            case "weekly":
                guard p.count > 1, let wd = Int(p[1]) else { return false }
                let delta = (wd - weekday(d) + 7) % 7
                d = cal.date(bySettingHour: time.0, minute: time.1, second: 0,
                             of: cal.date(byAdding: .day, value: delta == 0 ? 7 : delta, to: d)!)!
            case "monthly":
                guard p.count > 1 else { return false }
                let next = cal.date(byAdding: .month, value: 1, to: cal.date(from: cal.dateComponents([.year, .month], from: d))!)!
                let c = cal.dateComponents([.year, .month], from: next)
                guard let slot = monthlySlot(p, year: c.year!, month: c.month!, time: time) else { return false }
                d = slot
            default: return false
            }
            return true
        }
        guard step() else { return nil }
        var budget = 5000  // catch-up cap for a malformed or very old date
        while d <= now {
            budget -= 1
            guard budget > 0, step() else { return nil }
        }
        return format(d)
    }

    /// Moves `date` forward to the next slot matching a weekly/monthly rule, keeping its
    /// time (notes.js `_snapToRepeat`). nil for daily/yearly/none.
    public static func snap(_ date: Date, to norm: String, now: Date = .now) -> Date? {
        let p = norm.split(separator: ":").map(String.init)
        let time = (cal.component(.hour, from: date), cal.component(.minute, from: date))
        let anchor = date > now ? date : now
        switch p.first {
        case "weekly":
            guard p.count > 1, let wd = Int(p[1]) else { return nil }
            var d = cal.date(bySettingHour: time.0, minute: time.1, second: 0, of: anchor)!
            d = cal.date(byAdding: .day, value: (wd - weekday(d) + 7) % 7, to: d)!
            return d <= now ? cal.date(byAdding: .day, value: 7, to: d) : d
        case "monthly":
            var c = cal.dateComponents([.year, .month], from: anchor)
            for _ in 0..<14 {
                guard let t = monthlySlot(p, year: c.year!, month: c.month!, time: time) else { return nil }
                if t > now, t >= anchor { return t }
                let next = cal.date(byAdding: .month, value: 1, to: cal.date(from: c)!)!
                c = cal.dateComponents([.year, .month], from: next)
            }
            return nil
        default: return nil
        }
    }
}
