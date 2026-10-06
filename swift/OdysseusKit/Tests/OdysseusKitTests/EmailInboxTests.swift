import Foundation
import Testing
@testable import OdysseusKit

/// Shares StubProtocol with ClientTests, so it runs inside that suite's serialization.
extension ClientTests {
    private func query(_ captured: StubProtocol.Captured?) -> [String: String] {
        let items = URLComponents(url: captured!.request.url!, resolvingAgainstBaseURL: false)?.queryItems ?? []
        return Dictionary(uniqueKeysWithValues: items.map { ($0.name, $0.value ?? "") })
    }

    @Test func emailListDecodesRowsAndSendsAccount() async throws {
        let body = #"""
        {"emails":[
          {"uid":"42","subject":"Hi","from_name":"Ann","from_address":"ann@x.io","date":"2026-10-06T09:00:00+00:00",
           "date_epoch":1791277200.0,"is_read":false,"is_answered":false,"is_flagged":true,"has_attachments":true,
           "tags":["urgent"],"is_spam_verdict":false,"size":120},
          {"uid":7,"subject":null,"from_address":"bob@x.io"}
        ],"total":2,"folder":"INBOX","offset":0}
        """#
        StubProtocol.reset(.init(body: Data(body.utf8)))
        let page = try await client.emailList(folder: "INBOX", accountID: "acc 1", cachedOnly: true)
        let req = try #require(StubProtocol.last)
        #expect(req.request.url?.path == "/api/email/list")
        #expect(query(req) == ["folder": "INBOX", "limit": "50", "offset": "0", "account_id": "acc 1", "cached_only": "1"])
        #expect(page.total == 2)
        #expect(page.emails[0].uid == "42" && page.emails[0].isFlagged && !page.emails[0].isRead)
        #expect(page.emails[0].tags == ["urgent"] && page.emails[0].sender == "Ann")
        #expect(page.emails[1].uid == "7" && page.emails[1].sender == "bob@x.io" && page.emails[1].tags.isEmpty)
    }

    @Test func emailListOmitsEmptyAccountAndThrowsServerError() async throws {
        StubProtocol.reset(.init(body: Data(#"{"emails":[],"error":"IMAP login failed"}"#.utf8)))
        await #expect(throws: EmailError(message: "IMAP login failed")) {
            _ = try await client.emailList(folder: "Sent", accountID: "")
        }
        #expect(query(StubProtocol.last)["account_id"] == nil)
    }

    @Test func emailReadDecodesMessage() async throws {
        let body = #"""
        {"uid":"42","subject":"Hi","from_name":"Ann","from_address":"ann@x.io","to":"me@x.io","cc":"",
         "body":"plain","body_html":"<p>html</p>","attachments":[{"index":1,"filename":"a.pdf",
         "content_type":"application/pdf","size":2048,"is_inline":false,"content_id":""}],
         "attachments_deferred":false,"mark_seen_failed":true}
        """#
        StubProtocol.reset(.init(body: Data(body.utf8)))
        let msg = try await client.emailRead(uid: "42", folder: "INBOX", accountID: nil)
        let req = try #require(StubProtocol.last)
        #expect(req.request.url?.path == "/api/email/read/42")
        #expect(query(req) == ["folder": "INBOX", "mark_seen": "true"])
        #expect(msg.bodyHtml == "<p>html</p>" && msg.markSeenFailed == true)
        #expect(msg.attachments?.first?.filename == "a.pdf" && msg.attachments?.first?.size == 2048)
    }

    @Test func emailActionsBuildRoutes() async throws {
        StubProtocol.reset(.init(body: Data(#"{"success":true,"flagged":true}"#.utf8)))
        try await client.emailAction(.star(true), uid: "9", folder: "INBOX", accountID: "a")
        var req = try #require(StubProtocol.last)
        #expect(req.request.httpMethod == "POST" && req.request.url?.path == "/api/email/flag/9")
        #expect(query(req) == ["folder": "INBOX", "account_id": "a", "on": "true"])

        try await client.emailAction(.trash, uid: "9", folder: "INBOX", accountID: nil)
        req = try #require(StubProtocol.last)
        #expect(req.request.httpMethod == "DELETE" && req.request.url?.path == "/api/email/delete/9")

        try await client.emailAction(.notSpam, uid: "9", folder: "INBOX", accountID: nil)
        #expect(StubProtocol.last?.request.url?.path == "/api/email/9/unflag-spam")

        StubProtocol.reset(.init(body: Data(#"{"success":false,"error":"Email not found"}"#.utf8)))
        await #expect(throws: EmailError(message: "Email not found")) {
            try await client.emailAction(.archive, uid: "9", folder: "INBOX", accountID: nil)
        }
    }

    @Test func emailAttachmentDataRejectsJSONError() async throws {
        StubProtocol.reset(.init(headers: ["Content-Type": "application/octet-stream"], body: Data("%PDF".utf8)))
        let data = try await client.emailAttachmentData(uid: "9", index: 2, folder: "INBOX", accountID: nil)
        #expect(String(decoding: data, as: UTF8.self) == "%PDF")
        #expect(StubProtocol.last?.request.url?.path == "/api/email/attachment/9/2")

        StubProtocol.reset(.init(headers: ["Content-Type": "application/json"], body: Data(#"{"error":"Attachment index 2 not found"}"#.utf8)))
        await #expect(throws: EmailError.self) {
            _ = try await client.emailAttachmentData(uid: "9", index: 2, folder: "INBOX", accountID: nil)
        }
    }

    @Test func urgencyMatchesUIDSuffix() throws {
        let json = #"{"max_score":3,"per_uid":{"acc:42":{"score":3,"reason":"deadline"},"acc:142":{"score":2}}}"#
        let state: EmailUrgencyState = try client.decode(Data(json.utf8))
        #expect(state.entry(uid: "42")?.score == 3)
        #expect(state.entry(uid: "142")?.score == 2)
        #expect(state.entry(uid: "2") == nil)
    }
}
