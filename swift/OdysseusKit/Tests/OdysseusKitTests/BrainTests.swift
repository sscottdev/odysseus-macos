import Foundation
import Synchronization
import Testing
@testable import OdysseusKit

/// Own stub so these tests don't share ClientTests' static state across parallel suites.
final class BrainStub: URLProtocol {
    struct Captured: Sendable { var method: String; var path: String; var contentType: String?; var body: Data }
    static let state = Mutex<(reply: Data, captured: [Captured])>((Data(), []))

    static func reset(_ json: String) { state.withLock { $0 = (Data(json.utf8), []) } }
    static var last: Captured? { state.withLock { $0.captured.last } }

    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
    override func stopLoading() {}

    override func startLoading() {
        var body = request.httpBody ?? Data()
        if let stream = request.httpBodyStream {
            stream.open()
            var buf = [UInt8](repeating: 0, count: 4096)
            while stream.hasBytesAvailable {
                let n = stream.read(&buf, maxLength: buf.count)
                if n <= 0 { break }
                body.append(buf, count: n)
            }
            stream.close()
        }
        let reply = Self.state.withLock { s in
            s.captured.append(Captured(method: request.httpMethod ?? "", path: request.url?.path ?? "",
                                       contentType: request.value(forHTTPHeaderField: "Content-Type"), body: body))
            return s.reply
        }
        client?.urlProtocol(self, didReceive: HTTPURLResponse(url: request.url!, statusCode: 200, httpVersion: nil, headerFields: nil)!,
                            cacheStoragePolicy: .notAllowed)
        client?.urlProtocol(self, didLoad: reply)
        client?.urlProtocolDidFinishLoading(self)
    }
}

@Suite(.serialized) struct BrainTests {
    let client: OdysseusClient = {
        let config = URLSessionConfiguration.ephemeral
        config.protocolClasses = [BrainStub.self]
        return OdysseusClient(baseURL: URL(string: "http://odysseus.test:7860")!, configuration: config)
    }()

    private func json(_ c: BrainStub.Captured?) throws -> [String: Any] {
        try #require(JSONSerialization.jsonObject(with: c?.body ?? Data()) as? [String: Any])
    }

    @Test func decodesMemoriesIncludingLegacyIntIDs() async throws {
        BrainStub.reset(#"{"memory":[{"id":"a1","text":"Likes tea","category":"preference","source":"auto","timestamp":1700000000,"uses":3,"pinned":true,"owner":"sean"},{"id":7,"text":"Old"}]}"#)
        let m = try await client.memories()
        #expect(BrainStub.last?.path == "/api/memory")
        #expect(m.count == 2)
        #expect(m[0].id == "a1" && m[0].pinned == true && m[0].uses == 3 && m[0].timestamp == 1_700_000_000)
        #expect(m[1].id == "7" && m[1].category == nil)
    }

    @Test func addMemorySendsJSON() async throws {
        BrainStub.reset(#"{"ok":true,"count":1}"#)
        try await client.addMemory(text: "Likes tea", category: "preference")
        let c = try #require(BrainStub.last)
        #expect(c.method == "POST" && c.path == "/api/memory/add" && c.contentType == "application/json")
        let body = try json(c)
        #expect(body["text"] as? String == "Likes tea" && body["category"] as? String == "preference")
    }

    @Test func editAndPinUseForms() async throws {
        BrainStub.reset(#"{"ok":true}"#)
        try await client.updateMemory(id: "a1", text: "Likes green tea", category: "fact")
        var c = try #require(BrainStub.last)
        #expect(c.method == "PUT" && c.path == "/api/memory/a1")
        #expect(String(decoding: c.body, as: UTF8.self) == "text=Likes%20green%20tea&category=fact")
        try await client.pinMemory(id: "a1", pinned: false)
        c = try #require(BrainStub.last)
        #expect(c.path == "/api/memory/a1/pin" && String(decoding: c.body, as: UTF8.self) == "pinned=false")
        try await client.deleteMemory(id: "a1")
        #expect(BrainStub.last?.method == "DELETE")
    }

    @Test func importSuggestionsAcceptStringsAndObjects() async throws {
        BrainStub.reset(#"{"suggestions":["Lives in Austin",{"text":"Works on Odysseus","category":"project"},{"text":"x","category":""}],"filename":"notes.md"}"#)
        let file = FileManager.default.temporaryDirectory.appending(path: "brain-notes.md")
        try Data("hi".utf8).write(to: file)
        let r = try await client.importMemories(file: file, sessionID: "s1")
        let c = try #require(BrainStub.last)
        #expect(c.path == "/api/memory/import" && c.contentType?.hasPrefix("multipart/form-data") == true)
        let body = String(decoding: c.body, as: UTF8.self)
        #expect(body.contains(#"name="session""#) && body.contains(#"filename="brain-notes.md""#))
        #expect(r.filename == "notes.md")
        #expect(r.suggestions == [.init(text: "Lives in Austin"), .init(text: "Works on Odysseus", category: "project"), .init(text: "x")])
    }

    @Test func exportKeepsEveryServerField() async throws {
        BrainStub.reset(#"{"memory":[{"id":"a1","text":"t","owner":"sean","session_id":"s9"}]}"#)
        let data = try await client.memoriesExport()
        let list = try #require(JSONSerialization.jsonObject(with: data) as? [[String: Any]])
        #expect(list.first?["session_id"] as? String == "s9" && list.first?["owner"] as? String == "sean")
    }

    @Test func decodesSkillsWithAuditFields() async throws {
        BrainStub.reset(#"""
        {"skills":[{"id":"build-wheel","name":"build-wheel","description":"Build a wheel","status":"published","confidence":0.95,
          "uses":4,"tags":["python"],"when_to_use":"packaging","audit_verdict":"pass","audit_by_teacher":true,
          "audit_teacher_model":"big","necessity":{"necessary":false,"reason":"duplicate of x","redundant_with":["x"]},"created":"2026-05-09T21:43:00Z"}],"count":1}
        """#)
        let s = try #require(try await client.skills().first)
        #expect(s.name == "build-wheel" && s.isPublished && s.confidence == 0.95 && s.whenToUse == "packaging")
        #expect(s.auditVerdict == "pass" && s.auditByTeacher == true && s.necessity?.redundantWith == ["x"])
    }

    @Test func skillWritesSendSnakeCaseJSON() async throws {
        BrainStub.reset(#"{"ok":true,"skill":{"name":"my-skill"}}"#)
        try await client.addSkill(NewSkill(name: "My skill", description: "My skill", whenToUse: "when",
                                           procedure: ["a", "b"], tags: ["t"]))
        var body = try json(BrainStub.last)
        #expect(BrainStub.last?.path == "/api/skills/add")
        #expect(body["when_to_use"] as? String == "when" && body["procedure"] as? [String] == ["a", "b"])
        #expect(body["status"] as? String == "draft" && body["category"] as? String == "general")

        try await client.setSkillStatus(name: "my-skill", status: "published")
        #expect(BrainStub.last?.method == "PUT" && BrainStub.last?.path == "/api/skills/my-skill")
        #expect(try json(BrainStub.last)["status"] as? String == "published")

        try await client.saveSkillMarkdown(name: "my-skill", markdown: "---\nname: my-skill\n---\n")
        #expect(BrainStub.last?.method == "POST" && BrainStub.last?.path == "/api/skills/my-skill/markdown")

        try await client.answerSkillTest(name: "my-skill", approvalID: "ap1", decision: "approve")
        body = try json(BrainStub.last)
        #expect(body["approval_id"] as? String == "ap1" && body["decision"] as? String == "approve")

        try await client.startSkillAudit(names: ["my-skill"], selected: true, skipAudited: true)
        body = try json(BrainStub.last)
        #expect(body["scope"] as? String == "selected" && body["skip_audited"] as? Bool == true)
    }

    @Test func decodesTestAndAuditJobs() async throws {
        BrainStub.reset(#"""
        {"status":"awaiting_approval","task":"t","model":"m","log":[{"type":"skill_test_start","task":"t","model":"m"},
          {"type":"agent_step","round":2},{"type":"tool_output","output":"ok","exit_code":0}],
         "verdict":null,"approval":{"approval_id":"ap1","question":"Allow?","action":{"tool":"bash","effects":["write"]}}}
        """#)
        let t = try await client.skillTestStatus(name: "s")
        #expect(t.status == "awaiting_approval" && t.log?.count == 3 && t.log?[1].round == 2)
        #expect(t.approval?.approvalId == "ap1" && t.approval?.action?.effects == ["write"])

        BrainStub.reset(#"""
        {"status":"running","total":3,"done":1,"current":"b","results":[{"skill":"a","result":"published",
          "verdict":{"verdict":"pass","confidence":0.9},"skill_state":{"name":"a","status":"published","confidence":0.95}}],"log":["x"]}
        """#)
        let a = try await client.skillAuditStatus()
        #expect(a.current == "b" && a.results?.first?.skillState?.confidence == 0.95 && a.results?.first?.verdict?.verdict == "pass")
    }

    @Test func prefsRoundTrip() async throws {
        BrainStub.reset(#"{"key":"skill_min_confidence","value":0.85}"#)
        #expect(try await client.pref("skill_min_confidence").doubleValue == 0.85)
        BrainStub.reset(#"{"key":"auto_skills","value":null}"#)
        #expect(try await client.pref("auto_skills") == .null)
        try await client.setPref("auto_skills", .bool(false))
        #expect(BrainStub.last?.method == "PUT" && BrainStub.last?.path == "/api/prefs/auto_skills")
        #expect(try json(BrainStub.last)["value"] as? Bool == false)
    }
}
