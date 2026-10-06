import Foundation
import OdysseusKit
import Testing
@testable import Odysseus

/// The editor's save payload mirrors tasks.js `_showForm` save handler.
@Test func taskEditorRoundTripsAndBuildsPayload() throws {
    var d = TaskDraft()
    d.taskType = "llm"; d.triggerType = "schedule"; d.schedule = "weekly"; d.scheduledDay = 2
    d.scheduledTime = TaskSchedule.utc(hour: 7, minute: 30)
    d.prompt = " Summarize "; d.outputTarget = "email:me@x.io|account=a1"
    d.endpointUrl = "http://127.0.0.1:11435/v1"; d.model = "apple-foundationmodel"
    var s = TaskEditorState(draft: d, taskID: "t1")
    #expect(s.output == "email" && s.emailTo == "me@x.io" && s.emailAccount == "a1")
    #expect(Calendar.current.component(.hour, from: s.time) == 7 && Calendar.current.component(.minute, from: s.time) == 30)
    #expect(s.validationError == nil)

    var p = s.payload()
    #expect(p.prompt == "Summarize" && p.scheduledDay == 2 && p.scheduledTime == d.scheduledTime)
    #expect(p.outputTarget == "email:me@x.io|account=a1")
    #expect(p.endpointUrl == "http://127.0.0.1:11435/v1" && p.model == "apple-foundationmodel")
    #expect(p.name == nil && p.thenTaskId == "" && p.characterId == "")

    s.modelKey = ""
    s.taskType = "action"; s.action = "summarize_emails"; s.emailActionAccount = "a1"
    s.triggerType = "event"; s.event = "message_sent"; s.triggerCount = 3
    p = s.payload()
    #expect(p.endpointUrl == "" && p.model == "")  // explicit clear back to session default
    #expect(p.prompt == #"{"account_id":"a1"}"# && p.triggerEvent == "message_sent" && p.triggerCount == 3)
    #expect(p.schedule == nil && p.scheduledTime == nil)
    #expect(TaskEditorState.promptConfig("account_id = a2\nx=1") == ["account_id": "a2", "x": "1"])

    s.taskType = "llm"; s.prompt = "  "
    #expect(s.validationError == "Prompt is required")
}
