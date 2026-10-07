import Foundation
import Synchronization
import Testing
@testable import OdysseusKit

/// Own stub so this suite can run in parallel with ClientTests' shared StubProtocol.
final class EmailLibStub: URLProtocol {
    static let state = Mutex<(body: Data, captured: [(URLRequest, Data)])>((Data(), []))
    static func reset(_ json: String) { state.withLock { $0 = (Data(json.utf8), []) } }
    static var last: (request: URLRequest, body: Data)? { state.withLock { $0.captured.last.map { ($0.0, $0.1) } } }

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
        let reply = Self.state.withLock { s in s.captured.append((request, body)); return s.body }
        let response = HTTPURLResponse(url: request.url!, statusCode: 200, httpVersion: "HTTP/1.1", headerFields: [:])!
        client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
        client?.urlProtocol(self, didLoad: reply)
        client?.urlProtocolDidFinishLoading(self)
    }
}

@Suite(.serialized) struct EmailLibraryTests {
    let client: OdysseusClient = {
        let config = URLSessionConfiguration.ephemeral
        config.protocolClasses = [EmailLibStub.self]
        return OdysseusClient(baseURL: URL(string: "http://odysseus.test:7860")!, configuration: config)
    }()

    private func query(_ r: URLRequest?) -> [String: String] {
        let items = URLComponents(url: r!.url!, resolvingAgainstBaseURL: false)?.queryItems ?? []
        return Dictionary(uniqueKeysWithValues: items.map { ($0.name, $0.value ?? "") })
    }

    private func json(_ data: Data?) -> [String: Any] {
        (try? JSONSerialization.jsonObject(with: data ?? Data()) as? [String: Any]) ?? [:]
    }

    // MARK: Requests + decoding

    @Test func readDecodesThreadTurnsBoundariesAndHTML() async throws {
        EmailLibStub.reset("""
        {"uid":"9","subject":"Re: plan","from_name":"Ann","from_address":"ann@x.io","body":"Yes\\n> earlier",
         "body_html":"<p>Yes</p><blockquote>earlier</blockquote>","boundaries":{"sig_start":-1,"quote_start":4},
         "thread_turns":[{"level":0,"body_html":"<p>Yes</p>","meta":""},{"level":1,"body_html":"earlier","meta":"Bob <b@x.io> · Mon"}],
         "sender_signature":null,"attachments":[]}
        """)
        let d = try await client.emailLibRead(uid: "9", folder: "INBOX", accountID: nil)
        #expect(d.bodyHtml == "<p>Yes</p><blockquote>earlier</blockquote>")
        #expect(d.boundaries == EmailLibrary.Boundaries(sigStart: -1, quoteStart: 4))
        #expect(d.threadTurns?.map(\.level) == [0, 1])
        #expect(d.threadTurns?.last?.meta == "Bob <b@x.io> · Mon")
    }

    @Test func attachmentAsDocPostsAndReturnsDocID() async throws {
        EmailLibStub.reset(#"{"doc_id":"d-1","title":"report"}"#)
        let id = try await client.emailLibAttachmentAsDoc(uid: "12", index: 2, folder: "Sent", accountID: "acc")
        let req = try #require(EmailLibStub.last?.request)
        #expect(id == "d-1")
        #expect(req.httpMethod == "POST")
        #expect(req.url?.path == "/api/email/attachment-as-doc/12/2")
        #expect(query(req) == ["folder": "Sent", "account_id": "acc"])
        EmailLibStub.reset(#"{"error":"Unsupported type"}"#)
        await #expect(throws: (any Error).self) { try await client.emailLibAttachmentAsDoc(uid: "12", index: 0, folder: "INBOX", accountID: nil) }
        #expect(EmailLibrary.opensAsDocument("Q3.PDF") && EmailLibrary.opensAsDocument("notes.md") && !EmailLibrary.opensAsDocument("a.png"))
    }

    @Test func addressBookFlattensEmails() async throws {
        EmailLibStub.reset(#"{"contacts":[{"name":"Ann","emails":["Ann@X.io","ann@home.io"]},{"name":"NoMail","emails":[]}],"count":2}"#)
        let book = try await client.emailLibAddressBook()
        #expect(EmailLibStub.last?.request.url?.path == "/api/contacts/list")
        #expect(book == [EmailLibrary.Contact(name: "Ann", address: "ann@x.io"), EmailLibrary.Contact(name: "Ann", address: "ann@home.io")])
    }


    @Test func listBuildsQueryAndDecodesMixedShapes() async throws {
        EmailLibStub.reset("""
        {"emails":[{"uid":"42","subject":"Invoice","from_name":"Ann","from_address":"ann@x.io","to":"me@x.io",
          "date":"2026-10-06T09:00:00+00:00","is_read":false,"is_answered":false,"is_flagged":true,
          "has_attachments":true,"tags":["bills","urgent"],"is_spam_verdict":false,"cached_summary":"Pay by Friday"},
          {"uid":7,"subject":"Hi","from_address":"b@x.io","tags":null}],
         "total":2,"folder":"INBOX","sync":{"source":"index","updated_at":"2026-10-06T10:00:00Z"}}
        """)
        let page = try await client.emailLibList(folder: "INBOX", filter: "tag:bills", accountID: "acc1", hasAttachments: true)
        let q = query(EmailLibStub.last?.request)
        #expect(EmailLibStub.last?.request.url?.path == "/api/email/list")
        #expect(q == ["folder": "INBOX", "filter": "tag:bills", "account_id": "acc1", "limit": "100", "offset": "0", "has_attachments": "1"])
        #expect(page.total == 2 && page.sync?.source == "index")
        #expect(page.emails[0].uid == "42" && page.emails[0].isFlagged && page.emails[0].tags == ["bills", "urgent"])
        #expect(page.emails[0].cachedSummary == "Pay by Friday")
        #expect(page.emails[1].uid == "7" && page.emails[1].tags.isEmpty && page.emails[1].isRead)
    }

    @Test func forceAddsCacheBusterAndSearchScopes() async throws {
        EmailLibStub.reset(#"{"emails":[],"total":0}"#)
        _ = try await client.emailLibList(folder: "Sent", filter: "all", accountID: nil, force: true)
        let q = query(EmailLibStub.last?.request)
        #expect(q["_"] != nil && q["account_id"] == nil && q["has_attachments"] == nil)
        _ = try await client.emailLibSearch("quarterly report", folder: "INBOX", scope: "all", accountID: "a")
        #expect(EmailLibStub.last?.request.url?.path == "/api/email/search")
        #expect(query(EmailLibStub.last?.request) == ["q": "quarterly report", "folder": "INBOX", "scope": "all", "limit": "100", "account_id": "a"])
    }

    @Test func actionsMapToRoutes() async throws {
        EmailLibStub.reset(#"{"success":true}"#)
        try await client.emailLib(.trash, uid: "5", folder: "INBOX", accountID: "a")
        #expect(EmailLibStub.last?.request.httpMethod == "DELETE")
        #expect(EmailLibStub.last?.request.url?.path == "/api/email/delete/5")
        try await client.emailLib(.flag(false), uid: "5", folder: "[Gmail]/All Mail", accountID: nil)
        #expect(EmailLibStub.last?.request.url?.path == "/api/email/flag/5")
        #expect(query(EmailLibStub.last?.request) == ["folder": "[Gmail]/All Mail", "on": "false"])
        try await client.emailLib(.move("Junk"), uid: "9", folder: "INBOX", accountID: nil)
        #expect(query(EmailLibStub.last?.request)["dest"] == "Junk")
        try await client.emailLib(.deletePermanently, uid: "9", folder: "INBOX", accountID: nil)
        #expect(EmailLibStub.last?.request.url?.path == "/api/email/delete-permanent/9")

        EmailLibStub.reset(#"{"success":false,"error":"Email not found"}"#)
        await #expect(throws: OdysseusError.self) { try await client.emailLib(.archive, uid: "1", folder: "INBOX", accountID: nil) }
    }

    @Test func readDecodesDetailWithAttachments() async throws {
        EmailLibStub.reset("""
        {"uid":"3","folder":"INBOX","message_id":"<m@x>","subject":"Files","from_name":"Ann","from_address":"a@x",
         "to":"me@x, \\"Doe, J\\" <j@x>","cc":"","date":"Tue, 6 Oct 2026 09:00:00 +0000","body":"See attached",
         "attachments":[{"index":1,"filename":"report.pdf","size":120000},{"index":2,"filename":"image001.png","size":5000}],
         "related_attachments":[],"attachments_deferred":false,"cached_summary":null,"mark_seen_failed":true}
        """)
        let d = try await client.emailLibRead(uid: "3", folder: "INBOX", accountID: nil)
        #expect(query(EmailLibStub.last?.request)["mark_seen"] == "true")
        #expect(d.markSeenFailed && d.messageId == "<m@x>" && d.attachments.count == 2)
        #expect(!d.attachments[0].isLikelySignatureImage && d.attachments[1].isLikelySignatureImage)
        #expect(EmailLibrary.parseDate(d.date) != nil)
    }

    @Test func summarizeAndTranslateSendJSON() async throws {
        EmailLibStub.reset(#"{"uid":"3","subject":"S","from_name":"Ann","from_address":"a@x","body":"Hello"}"#)
        let d = try await client.emailLibRead(uid: "3", folder: "INBOX", accountID: nil)
        EmailLibStub.reset(#"{"success":true,"summary":"Short."}"#)
        #expect(try await client.emailLibSummarize(d, folder: "INBOX", accountID: "acc") == "Short.")
        let body = json(EmailLibStub.last?.body)
        #expect(body["from"] as? String == "Ann <a@x>" && body["account_id"] as? String == "acc" && body["uid"] as? String == "3")

        EmailLibStub.reset(#"{"success":true,"translation":"<<<TRANSLATION>>> Hej <<<END>>>"}"#)
        #expect(try await client.emailLibTranslate(body: "Hi", subject: "", from: "", language: "Swedish") == "Hej")
        #expect(json(EmailLibStub.last?.body)["target_language"] as? String == "Swedish")
        EmailLibStub.reset(#"{"success":true,"same_language":true}"#)
        #expect(try await client.emailLibTranslate(body: "Hi", subject: "", from: "", language: "English") == nil)
    }

    @Test func autoReplyRoundTripsSnakeCase() async throws {
        EmailLibStub.reset(#"{"email_auto_reply":true,"email_auto_reply_start":"2026-10-01","email_auto_reply_end":"","email_auto_reply_subject":"","email_auto_reply_scope":"account","email_auto_reply_account_id":"a1"}"#)
        let cfg = try await client.emailLibAutoReply(accountID: "a1")
        #expect(cfg.emailAutoReply && cfg.emailAutoReplySubject == EmailLibrary.AutoReply.defaultSubject && cfg.emailAutoReplyExcludeAutomated)
        let today = EmailLibrary.parseDate("2026-10-06T12:00:00Z")!
        #expect(cfg.isActive(accountID: "a1", today: today))
        #expect(!cfg.isActive(accountID: "other", today: today))
        #expect(!cfg.isActive(accountID: "a1", today: EmailLibrary.parseDate("2026-09-20T12:00:00Z")!))

        EmailLibStub.reset(#"{"success":true}"#)
        try await client.emailLibSaveAutoReply(cfg, accountID: "a1")
        let sent = json(EmailLibStub.last?.body)
        #expect(EmailLibStub.last?.request.httpMethod == "PUT")
        #expect(sent["email_auto_reply_account_id"] as? String == "a1" && sent["email_auto_reply"] as? Bool == true)
    }

    @Test func reminderPostsTodoNote() async throws {
        EmailLibStub.reset(#"{"id":"n1"}"#)
        var c = DateComponents(); c.year = 2026; c.month = 10; c.day = 7; c.hour = 8; c.minute = 5
        try await client.emailLibReminder(subject: "Lunch", itemText: "Reply to Ann: Lunch", link: "x", due: Calendar.current.date(from: c))
        let body = json(EmailLibStub.last?.body)
        #expect(EmailLibStub.last?.request.url?.path == "/api/notes")
        #expect(body["due_date"] as? String == "2026-10-07T08:05" && body["note_type"] as? String == "todo")
        #expect(body["title"] as? String == "Reply: Lunch")
    }

    @Test func unsubscribeCandidatesDedupe() async throws {
        EmailLibStub.reset("""
        {"success":true,"scanned":40,"candidates":[
          {"uid":"1","list_id":"news.shop","subject":"Sale","can_execute":true,"methods":[{"kind":"mailto","target":"u@shop","executable":true}],
           "recommended_method":{"kind":"mailto","target":"u@shop","executable":true},"score":80,"reasons":["bulk"]},
          {"uid":"2","list_id":"NEWS.shop","subject":"Sale 2","methods":[]},
          {"uid":"3","from_address":"x@y","methods":[{"kind":"url","target":"https://y/unsub"}]}]}
        """)
        let scan = try await client.emailLibUnsubscribeScan(folder: "INBOX", accountID: nil)
        let rows = EmailLibrary.UnsubscribeCandidate.deduped(scan.candidates ?? [])
        #expect(rows.count == 2 && rows[0].uids == ["1", "2"] && rows[0].recommendedMethod?.label == "Request Unsubscribe")
        #expect(rows[1].urlMethod?.target == "https://y/unsub")

        EmailLibStub.reset(#"{"success":true,"changed":2}"#)
        #expect(try await client.emailLibUnsubscribeCleanup("junk", uids: ["1", "2"], folder: "INBOX", accountID: nil) == 2)
        #expect(json(EmailLibStub.last?.body)["uids"] as? [String] == ["1", "2"])
    }

    // MARK: Pure helpers

    @Test func foldersSortAndName() {
        let s = EmailLibrary.sortedFolders(["Work", "[Gmail]/Trash", "INBOX", "[Gmail]/Sent Mail", "[Gmail]/All Mail", "[Gmail]/Spam"])
        #expect(s.priority == ["INBOX", "[Gmail]/Sent Mail", "[Gmail]/All Mail", "[Gmail]/Spam", "[Gmail]/Trash"])
        #expect(s.others == ["Work"])
        #expect(EmailLibrary.folderDisplayName("[Gmail]/All Mail") == "Archive / All Mail")
        #expect(EmailLibrary.folderDisplayName(EmailLibrary.scheduledFolder) == "Scheduled")
    }

    @Test func dateBucketsAndPinnedGrouping() {
        let cal = Calendar.current
        let now = cal.date(from: DateComponents(year: 2026, month: 10, day: 6, hour: 12))!
        #expect(EmailLibrary.dateBucket(now, now: now) == "Today")
        #expect(EmailLibrary.dateBucket(cal.date(byAdding: .day, value: -1, to: now), now: now) == "Yesterday")
        #expect(EmailLibrary.dateBucket(cal.date(byAdding: .day, value: -45, to: now), now: now) == "30 days ago")
        #expect(EmailLibrary.dateBucket(cal.date(byAdding: .day, value: -800, to: now), now: now) == "2 years ago")
        #expect(EmailLibrary.dateBucket(nil, now: now) == "Older")

        let iso = ISO8601DateFormatter()
        func msg(_ uid: String, _ date: Date, flagged: Bool = false) throws -> EmailLibrary.Message {
            try JSONDecoder.emailLibSnake.decode(EmailLibrary.Message.self, from: Data(
                #"{"uid":"\#(uid)","date":"\#(iso.string(from: date))","is_flagged":\#(flagged)}"#.utf8))
        }
        let older = cal.date(byAdding: .day, value: -1, to: now)!
        let groups = EmailLibrary.grouped([try! msg("a", now), try! msg("b", now, flagged: true), try! msg("c", older)], now: now)
        #expect(groups.map(\.label) == ["Today", "Yesterday"])
        #expect(groups[0].messages.map(\.uid) == ["b", "a"])
    }

    @Test func searchScopeAndMatching() throws {
        let sent = EmailLibrary.searchScope("#sent invoice", sentFolder: "[Gmail]/Sent Mail")
        #expect(sent.q == "invoice" && sent.folder == "[Gmail]/Sent Mail" && sent.scope == "folder" && sent.forced)
        let all = EmailLibrary.searchScope(" invoice ", sentFolder: "Sent")
        #expect(all.q == "invoice" && all.scope == "all" && !all.forced)

        let m = try JSONDecoder.emailLibSnake.decode(EmailLibrary.Message.self, from: Data(
            #"{"uid":"1","subject":"Q3 Report","from_name":"Ann","from_address":"ann@x.io","to":"me@x.io, bob@y.io","tags":["urgent","reply_soon","calendar"],"is_answered":true}"#.utf8))
        #expect(EmailLibrary.matches(m, "report") && EmailLibrary.matches(m, "BOB@") && !EmailLibrary.matches(m, "zzz"))
        #expect(EmailLibrary.involves(m, address: "Bob@y.io") && !EmailLibrary.involves(m, address: "carl@y.io"))
        #expect(EmailLibrary.visibleTags(m).isEmpty) // done hides response tags; calendar needs an event uid
    }

    @Test func recipientsAndQuoteSplit() {
        let r = EmailLibrary.splitRecipients(#"Ann <a@x>, "Doe, J" <j@x>, plain@x"#)
        #expect(r.count == 3)
        #expect(EmailLibrary.displayName(r[1]) == "Doe, J" && EmailLibrary.address(r[1]) == "j@x")
        #expect(EmailLibrary.displayName("plain@x") == "plain@x")

        let body = "Sounds good.\n\nOn Mon, Oct 5, 2026 Ann wrote:\n> Lunch?\n> Tue"
        let parts = EmailLibrary.splitQuoted(body)
        #expect(parts.main == "Sounds good." && parts.quoted?.hasPrefix("On Mon") == true)
        #expect(EmailLibrary.splitQuoted("Just text\nno quote").quoted == nil)
    }
}

extension JSONDecoder {
    static var emailLibSnake: JSONDecoder {
        let d = JSONDecoder()
        d.keyDecodingStrategy = .convertFromSnakeCase
        return d
    }
}
