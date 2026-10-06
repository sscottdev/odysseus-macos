import Foundation
import Synchronization
import Testing
@testable import OdysseusKit

/// Own stub so this suite can run in parallel with ClientTests.
final class TasksStub: URLProtocol {
    static let state = Mutex<(body: String, status: Int, captured: [(URLRequest, Data)])>(("{}", 200, []))
    static func reset(_ body: String, status: Int = 200) { state.withLock { $0 = (body, status, []) } }
    static var last: (URLRequest, Data)? { state.withLock { $0.captured.last } }

    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
    override func stopLoading() {}
    override func startLoading() {
        var body = request.httpBody ?? Data()
        if let s = request.httpBodyStream {
            s.open()
            var buf = [UInt8](repeating: 0, count: 4096)
            while s.hasBytesAvailable { let n = s.read(&buf, maxLength: buf.count); if n <= 0 { break }; body.append(buf, count: n) }
            s.close()
        }
        let (reply, status) = Self.state.withLock { st in st.captured.append((request, body)); return (st.body, st.status) }
        client?.urlProtocol(self, didReceive: HTTPURLResponse(url: request.url!, statusCode: status, httpVersion: nil, headerFields: nil)!,
                            cacheStoragePolicy: .notAllowed)
        client?.urlProtocol(self, didLoad: Data(reply.utf8))
        client?.urlProtocolDidFinishLoading(self)
    }
}

@Suite(.serialized) struct TasksTests {
    let client: OdysseusClient = {
        let config = URLSessionConfiguration.ephemeral
        config.protocolClasses = [TasksStub.self]
        return OdysseusClient(baseURL: URL(string: "http://odysseus.test:7885")!, configuration: config)
    }()

    // Real shape from _task_to_dict with include_last_run.
    static let taskJSON = """
    {"id":"t1","name":"Morning brief","prompt":"Summarize","task_type":"llm","action":null,"schedule":"daily",
     "scheduled_time":"13:00","scheduled_day":null,"scheduled_date":null,"cron_expression":null,
     "trigger_type":"schedule","trigger_event":null,"trigger_count":null,"trigger_counter":0,
     "next_run":"2026-10-07T13:00:00Z","last_run":"2026-10-06T13:00:01.123456Z","status":"active",
     "output_target":"session","session_id":"s1","crew_member_id":null,"character_id":null,"model":null,
     "endpoint_url":null,"run_count":3,"then_task_id":null,"notifications_enabled":true,"webhook_token":null,
     "created_at":"2026-10-01T10:00:00Z","updated_at":null,"is_builtin":false,"is_modified":false,
     "last_run_status":"success","last_run_result":"All good"}
    """

    @Test func listDecodesAndAsksForLastRun() async throws {
        TasksStub.reset(#"{"tasks":[\#(Self.taskJSON)]}"#)
        let tasks = try await client.tasks()
        let url = try #require(TasksStub.last?.0.url)
        #expect(url.path == "/api/tasks" && url.query == "include_last_run=true")
        #expect(tasks.first?.runCount == 3 && tasks.first?.lastRunResult == "All good" && tasks.first?.notificationsEnabled == true)
    }

    @Test func createSendsSnakeCaseJSONOmittingNils() async throws {
        TasksStub.reset(Self.taskJSON)
        var d = TaskDraft()
        d.taskType = "llm"; d.triggerType = "schedule"; d.schedule = "daily"; d.scheduledTime = "13:00"
        d.prompt = "Summarize"; d.endpointUrl = ""; d.thenTaskId = ""; d.notificationsEnabled = false
        _ = try await client.createTask(d)
        let (req, body) = try #require(TasksStub.last)
        #expect(req.httpMethod == "POST" && req.url?.path == "/api/tasks")
        let json = try #require(try JSONSerialization.jsonObject(with: body) as? [String: Any])
        #expect(json["scheduled_time"] as? String == "13:00")
        #expect(json["endpoint_url"] as? String == "" && json["then_task_id"] as? String == "")
        #expect(json["notifications_enabled"] as? Bool == false)
        #expect(json["name"] == nil && json["cron_expression"] == nil)
    }

    @Test func runForceAndRecentRuns() async throws {
        TasksStub.reset(#"{"ok":true}"#)
        try await client.runTask(id: "t1", force: true)
        #expect(TasksStub.last?.0.url?.absoluteString == "http://odysseus.test:7885/api/tasks/t1/run?force=true")

        TasksStub.reset(#"{"has_more":true,"runs":[{"id":"r1","task_id":"t1","started_at":"2026-10-06T13:00:00.5Z","finished_at":null,"status":"running","result":null,"error":null,"tokens_used":null,"model":"apfel","task_name":"Morning brief","task_type":"llm","action":null,"endpoint_url":"http://127.0.0.1:11435/v1","session_id":"s1","research_id":"","output_target":"notification"}]}"#)
        let r = try await client.recentTaskRuns(limit: 40, maxResultChars: 10000)
        #expect(r.hasMore && r.runs.first?.taskName == "Morning brief" && r.runs.first?.outputTarget == "notification")
        #expect(TasksStub.last?.0.url?.query?.contains("max_result_chars=10000") == true)
    }

    @Test func alreadyRunningIs409() async throws {
        TasksStub.reset(#"{"detail":"Task is already running"}"#, status: 409)
        await #expect(throws: OdysseusError.http(status: 409, body: #"{"detail":"Task is already running"}"#)) {
            try await client.runTask(id: "t1")
        }
    }

    @Test func parseFailureCarriesMessage() async throws {
        TasksStub.reset(#"{"success":false,"message":"No \"model\" endpoint configured"}"#)
        do { _ = try await client.parseTask("every day"); Issue.record("expected throw") } catch let OdysseusError.http(status, body) {
            #expect(status == 422)
            let detail = try JSONSerialization.jsonObject(with: Data(body.utf8)) as? [String: String]
            #expect(detail?["detail"] == #"No "model" endpoint configured"#)
        }
        TasksStub.reset(#"{"success":true,"draft":{"task_type":"llm","prompt":"News","schedule":"daily","scheduled_time":"07:00","trigger_type":"schedule"}}"#)
        let d = try await client.parseTask("news at 7")
        #expect(d.prompt == "News" && d.scheduledTime == "07:00" && d.triggerType == "schedule")
    }

    @Test func notificationFromEvent() throws {
        let ev = ServerEvent(type: "task_notification", payload: .object([
            "type": .string("task_notification"), "task_name": .string("Brief"), "status": .string("success"),
            "task_id": .string("t1"), "body": .null, "timestamp": .string("2026-10-06T13:00:00Z"),
        ]))
        let n = try #require(TaskNotification(ev))
        #expect(n.taskName == "Brief" && n.succeeded && n.body == nil)
        #expect(TaskNotification(ServerEvent(type: "session_created", payload: .object([:]))) == nil)
    }

    @Test func datesAndTimeConversion() throws {
        let d = try #require(TaskSchedule.date("2026-10-06T13:00:01.123456Z"))
        #expect(d == ISO8601DateFormatter().date(from: "2026-10-06T13:00:01Z"))
        #expect(TaskSchedule.date("2026-10-06T13:00:00") != nil)
        let ny = TimeZone(identifier: "America/New_York")!
        let day = ISO8601DateFormatter().date(from: "2026-10-06T12:00:00Z")!  // EDT, UTC-4
        #expect(TaskSchedule.utc(hour: 9, minute: 5, on: day, in: ny) == "13:05")
        let local = TaskSchedule.local(fromUTC: "13:05", on: day, in: ny)
        #expect(local.hour == 9 && local.minute == 5)
    }

    @Test func emailOutputTargetRoundTrips() {
        #expect(EmailOutputTarget(parsing: "session") == nil)
        #expect(EmailOutputTarget(parsing: "email") == EmailOutputTarget())
        #expect(EmailOutputTarget(parsing: "a@b.co") == EmailOutputTarget(to: "a@b.co"))
        #expect(EmailOutputTarget(parsing: "email:self|account=acc1") == EmailOutputTarget(accountID: "acc1"))
        #expect(EmailOutputTarget(parsing: "email:a@b.co|account=acc1") == EmailOutputTarget(to: "a@b.co", accountID: "acc1"))
        #expect(EmailOutputTarget().encoded == "email")
        #expect(EmailOutputTarget(to: "a@b.co").encoded == "email:a@b.co")
        #expect(EmailOutputTarget(accountID: "acc1").encoded == "email:self|account=acc1")
    }
}
