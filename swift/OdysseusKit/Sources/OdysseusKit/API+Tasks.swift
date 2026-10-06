import Foundation

// Scheduled tasks (routes/task/task_routes.py, src/task_scheduler.py).
// Spec for the client side: static/js/tasks.js.

/// One task as `_task_to_dict` returns it. Times are ISO strings in UTC;
/// `scheduledTime` is "HH:MM" UTC wall clock (the web converts to local for display).
public struct ScheduledTask: Decodable, Sendable, Identifiable, Hashable {
    public var id: String
    public var name: String
    public var prompt: String?
    public var taskType: String
    public var action: String?
    public var schedule: String?
    public var scheduledTime: String?
    public var scheduledDay: Int?
    public var scheduledDate: String?
    public var cronExpression: String?
    public var triggerType: String
    public var triggerEvent: String?
    public var triggerCount: Int?
    public var nextRun: String?
    public var lastRun: String?
    /// active | paused | completed
    public var status: String
    public var outputTarget: String?
    public var sessionId: String?
    public var crewMemberId: String?
    public var characterId: String?
    public var model: String?
    public var endpointUrl: String?
    public var runCount: Int
    public var thenTaskId: String?
    public var notificationsEnabled: Bool
    public var webhookToken: String?
    public var isBuiltin: Bool
    public var isModified: Bool
    /// Present only with `include_last_run=true`.
    public var lastRunStatus: String?
    public var lastRunResult: String?
}

/// A run (`_run_to_dict`); the task_* / output fields come only from `/runs/recent`.
public struct TaskRun: Decodable, Sendable, Identifiable, Hashable {
    public var id: String
    public var taskId: String
    public var startedAt: String?
    public var finishedAt: String?
    /// queued | running | success | error | failed | skipped | aborted
    public var status: String
    public var result: String?
    public var error: String?
    public var tokensUsed: Int?
    public var model: String?
    public var taskName: String?
    public var taskType: String?
    public var action: String?
    public var endpointUrl: String?
    public var sessionId: String?
    public var researchId: String?
    public var outputTarget: String?
}

/// Create/update body (TaskCreate / TaskUpdate). Nil fields are omitted, so on
/// update they stay unchanged; an empty string clears model/endpoint/chain/persona.
/// Also the shape `POST /api/tasks/parse` returns as `draft`.
public struct TaskDraft: Codable, Sendable, Equatable {
    public var name: String?
    public var prompt: String?
    public var taskType: String?
    public var action: String?
    public var schedule: String?
    public var scheduledTime: String?
    public var scheduledDay: Int?
    public var scheduledDate: String?
    public var cronExpression: String?
    public var triggerType: String?
    public var triggerEvent: String?
    public var triggerCount: Int?
    public var outputTarget: String?
    public var model: String?
    public var endpointUrl: String?
    public var thenTaskId: String?
    public var notificationsEnabled: Bool?
    public var characterId: String?

    public init() {}

    public init(_ t: ScheduledTask) {
        name = t.name; prompt = t.prompt; taskType = t.taskType; action = t.action
        schedule = t.schedule; scheduledTime = t.scheduledTime; scheduledDay = t.scheduledDay
        scheduledDate = t.scheduledDate; cronExpression = t.cronExpression
        triggerType = t.triggerType; triggerEvent = t.triggerEvent; triggerCount = t.triggerCount
        outputTarget = t.outputTarget; model = t.model; endpointUrl = t.endpointUrl
        thenTaskId = t.thenTaskId; notificationsEnabled = t.notificationsEnabled; characterId = t.characterId
    }
}

/// `/meta/actions` and `/meta/events` rows.
public struct TaskMetaItem: Decodable, Sendable, Hashable {
    public var name: String
    public var description: String
}

/// `/meta/output-targets` row.
public struct TaskOutputTarget: Decodable, Sendable, Hashable {
    public var value: String
    public var label: String
    public var description: String?
}

/// `GET /api/email/accounts` row, for the email output / email-action pickers.
public struct TaskEmailAccount: Decodable, Sendable, Hashable, Identifiable {
    public var id: String
    public var name: String?
    public var fromAddress: String?
    public var isDefault: Bool?
    public var enabled: Bool?

    public var label: String { (name?.isEmpty == false ? name : fromAddress) ?? String(id.prefix(8)) }
}

/// A `task_notification` frame from `/api/events` (TaskScheduler.add_notification).
public struct TaskNotification: Sendable, Equatable {
    public var taskName: String
    public var status: String
    public var taskID: String?
    /// The result text, set when the task's output target is "notification" (or on errors).
    public var body: String?

    public var succeeded: Bool { status == "success" }

    public init?(_ event: ServerEvent) {
        guard event.type == "task_notification" else { return nil }
        let p = event.payload
        taskName = p["task_name"]?.stringValue ?? "Task"
        status = p["status"]?.stringValue ?? ""
        taskID = p["task_id"]?.stringValue
        body = p["body"]?.stringValue
    }
}

extension OdysseusClient {
    public func tasks(includeLastRun: Bool = true) async throws -> [ScheduledTask] {
        struct Reply: Decodable { var tasks: [ScheduledTask] }
        let r: Reply = try await getJSON("api/tasks", query: includeLastRun ? ["include_last_run": "true"] : [:])
        return r.tasks
    }

    public func createTask(_ draft: TaskDraft) async throws -> ScheduledTask {
        try await sendJSON("api/tasks", body: draft)
    }

    public func updateTask(id: String, _ draft: TaskDraft) async throws -> ScheduledTask {
        try await sendJSON("api/tasks/\(id)", method: "PUT", body: draft)
    }

    public func deleteTask(id: String) async throws { try await call("api/tasks/\(id)", method: "DELETE") }
    public func pauseTask(id: String) async throws { try await call("api/tasks/\(id)/pause", method: "POST") }
    public func resumeTask(id: String) async throws { try await call("api/tasks/\(id)/resume", method: "POST") }
    public func revertTask(id: String) async throws { try await call("api/tasks/\(id)/revert", method: "POST") }
    /// 404 when nothing is running.
    public func stopTask(id: String) async throws { try await call("api/tasks/\(id)/stop", method: "POST") }

    /// 409 when the task is already running; `force` starts a parallel run.
    public func runTask(id: String, force: Bool = false) async throws {
        _ = try await raw(request("api/tasks/\(id)/run", method: "POST",
                                  query: force ? [URLQueryItem(name: "force", value: "true")] : []), check: true)
    }

    /// Clears a built-in email task's derived cache; returns rows + files removed.
    public func clearTaskCache(id: String) async throws -> Int {
        struct Reply: Decodable { var cleared: [String: Int]?; var files: Int? }
        let r: Reply = try await sendForm("api/tasks/\(id)/clear-cache", fields: [])
        return (r.cleared ?? [:]).values.reduce(r.files ?? 0, +)
    }

    public func taskRuns(id: String, limit: Int = 10) async throws -> [TaskRun] {
        struct Reply: Decodable { var runs: [TaskRun] }
        let r: Reply = try await getJSON("api/tasks/\(id)/runs", query: ["limit": String(limit)])
        return r.runs
    }

    /// Runs across all tasks, newest first (the Activity / Completed tabs).
    public func recentTaskRuns(limit: Int = 40, maxResultChars: Int = 6000) async throws -> (runs: [TaskRun], hasMore: Bool) {
        struct Reply: Decodable { var runs: [TaskRun]; var hasMore: Bool? }
        let r: Reply = try await getJSON("api/tasks/runs/recent",
                                         query: ["limit": String(limit), "max_result_chars": String(maxResultChars)])
        return (r.runs, r.hasMore ?? false)
    }

    public func taskOutputTargets() async throws -> [TaskOutputTarget] {
        struct Reply: Decodable { var targets: [TaskOutputTarget] }
        let r: Reply = try await getJSON("api/tasks/meta/output-targets")
        return r.targets
    }

    public func taskActions() async throws -> [TaskMetaItem] {
        struct Reply: Decodable { var actions: [TaskMetaItem] }
        let r: Reply = try await getJSON("api/tasks/meta/actions")
        return r.actions
    }

    public func taskEvents() async throws -> [TaskMetaItem] {
        struct Reply: Decodable { var events: [TaskMetaItem] }
        let r: Reply = try await getJSON("api/tasks/meta/events")
        return r.events
    }

    public func taskEmailAccounts() async throws -> [TaskEmailAccount] {
        struct Reply: Decodable { var accounts: [TaskEmailAccount] }
        let r: Reply = try await getJSON("api/email/accounts")
        return r.accounts
    }

    /// Natural language → draft. Throws `.http(422, message)` when the server can't draft one.
    public func parseTask(_ description: String) async throws -> TaskDraft {
        struct Body: Encodable { var description: String }
        struct Reply: Decodable { var success: Bool; var draft: TaskDraft?; var message: String? }
        let r: Reply = try await sendJSON("api/tasks/parse", body: Body(description: description))
        guard r.success, let draft = r.draft else {
            let detail = try JSONEncoder().encode(["detail": r.message ?? "Could not draft task"])
            throw OdysseusError.http(status: 422, body: String(decoding: detail, as: UTF8.self))
        }
        return draft
    }

    /// The web marks Tasks as opened on first visit (seeds the built-in tasks, leaves them paused).
    public func markTasksOnboarded() async throws {
        struct State: Decodable { var opened: Bool }
        struct Body: Encodable { var enabled = false }
        let s: State = try await getJSON("api/tasks/onboarding")
        if !s.opened { let _: Ignored = try await sendJSON("api/tasks/onboarding", body: Body()) }
    }

    /// The check_email_urgency task's triage rules live in app settings.
    public func urgentEmailPrompt() async throws -> String {
        let s: JSONValue = try await getJSON("api/auth/settings")
        return s["urgent_email_prompt"]?.stringValue ?? ""
    }

    public func setUrgentEmailPrompt(_ prompt: String) async throws {
        struct Body: Encodable { var urgentEmailPrompt: String }
        let _: Ignored = try await sendJSON("api/auth/settings", body: Body(urgentEmailPrompt: prompt))
    }

    /// Unauthenticated trigger URL for webhook tasks.
    public func webhookURL(for task: ScheduledTask) -> URL? {
        task.webhookToken.map { url("api/tasks/\(task.id)/webhook/\($0)") }
    }

    /// "Open in chat": a new session seeded with a framing line and the run's result. Returns its id.
    public func openTaskResultInChat(taskName: String, result: String, endpointURL: String?,
                                     endpointID: String?, model: String?) async throws -> String {
        var fields = [("name", String("Task: \(taskName)".prefix(60))), ("skip_validation", "true")]
        if let endpointURL, !endpointURL.isEmpty { fields.append(("endpoint_url", endpointURL)) }
        if let model, !model.isEmpty { fields.append(("model", model)) }
        if let endpointID, !endpointID.isEmpty { fields.append(("endpoint_id", endpointID)) }
        let session: SessionSummary = try await sendForm("api/session", fields: fields)
        struct Message: Encodable { var role, content: String }
        struct Body: Encodable { var messages: [Message] }
        let _: Ignored = try await sendJSON("api/session/\(session.id)/inject_messages", body: Body(messages: [
            Message(role: "user", content: "Here is the latest run of my scheduled task \"\(taskName)\". Let's review it."),
            Message(role: "assistant", content: result.isEmpty ? "(no output)" : result),
        ]))
        return session.id
    }
}

// MARK: - Client-side rules shared with tasks.js

public enum TaskSchedule {
    /// Server timestamps: `isoformat() + "Z"`, often with microseconds.
    public static func date(_ iso: String?) -> Date? {
        guard var s = iso, !s.isEmpty else { return nil }
        if let dot = s.firstIndex(of: ".") {
            let end = s[dot...].firstIndex { !$0.isNumber && $0 != "." } ?? s.endIndex
            s.removeSubrange(dot..<end)
        }
        if !s.hasSuffix("Z"), !s.contains("+") { s += "Z" }
        return ISO8601DateFormatter().date(from: s)
    }

    /// "HH:MM" UTC → local hour/minute on `day` (tasks.js `_utcTimeToLocal`).
    public static func local(fromUTC hhmm: String, on day: Date = .now, in tz: TimeZone = .current) -> (hour: Int, minute: Int) {
        let parts = hhmm.split(separator: ":").compactMap { Int($0) }
        var utc = Calendar(identifier: .gregorian); utc.timeZone = TimeZone(identifier: "UTC")!
        var local = Calendar(identifier: .gregorian); local.timeZone = tz
        var c = utc.dateComponents([.year, .month, .day], from: day)
        c.hour = parts.first ?? 0; c.minute = parts.count > 1 ? parts[1] : 0
        let d = utc.date(from: c) ?? day
        return (local.component(.hour, from: d), local.component(.minute, from: d))
    }

    /// Local hour/minute → "HH:MM" UTC (tasks.js `_localTimeToUtc`).
    public static func utc(hour: Int, minute: Int, on day: Date = .now, in tz: TimeZone = .current) -> String {
        var utc = Calendar(identifier: .gregorian); utc.timeZone = TimeZone(identifier: "UTC")!
        var local = Calendar(identifier: .gregorian); local.timeZone = tz
        var c = local.dateComponents([.year, .month, .day], from: day)
        c.hour = hour; c.minute = minute
        let d = local.date(from: c) ?? day
        return String(format: "%02d:%02d", utc.component(.hour, from: d), utc.component(.minute, from: d))
    }
}

/// The "email" output target's encoded form: `email`, `email:<to|self>[|account=<id>]`,
/// or a bare address (tasks.js `_parseTaskEmailOutputTarget` / `_buildTaskEmailOutputTarget`).
public struct EmailOutputTarget: Equatable, Sendable {
    public var to: String
    public var accountID: String

    public init(to: String = "", accountID: String = "") { self.to = to; self.accountID = accountID }

    /// Nil when `raw` is not an email target.
    public init?(parsing raw: String?) {
        let raw = (raw ?? "").trimmingCharacters(in: .whitespaces)
        if raw == "email" { self.init(); return }
        // Prefix first: tasks.js tests the bare-address regex first, which also
        // matches "email:a@b.co|account=x" and loses the account.
        guard raw.hasPrefix("email:") else {
            if raw.wholeMatch(of: /[^@\s]+@[^@\s]+\.[^@\s]+/) != nil { self.init(to: raw); return }
            return nil
        }
        var payload = String(raw.dropFirst("email:".count)).trimmingCharacters(in: .whitespaces)
        var account = ""
        if let r = payload.range(of: "|account=") {
            account = payload[r.upperBound...].trimmingCharacters(in: .whitespaces)
            payload = payload[..<r.lowerBound].trimmingCharacters(in: .whitespaces)
        }
        self.init(to: payload == "self" ? "" : payload, accountID: account)
    }

    public var encoded: String {
        let to = to.trimmingCharacters(in: .whitespaces), account = accountID.trimmingCharacters(in: .whitespaces)
        let base = "email:\(to.isEmpty ? "self" : to)"
        return !account.isEmpty ? "\(base)|account=\(account)" : (!to.isEmpty ? base : "email")
    }
}
