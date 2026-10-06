import Foundation
import Synchronization
import Testing
@testable import OdysseusKit

/// Own stub (not ClientTests' StubProtocol) so this suite can run beside that one.
final class ComposeStub: URLProtocol {
    static let state = Mutex<(reply: Data, status: Int, captured: [(URLRequest, Data)])>((Data(), 200, []))
    static func reset(_ json: String, status: Int = 200) { state.withLock { $0 = (Data(json.utf8), status, []) } }
    static var last: (URLRequest, Data)? { state.withLock { $0.captured.last } }

    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
    override func stopLoading() {}
    override func startLoading() {
        var body = request.httpBody ?? Data()
        if let stream = request.httpBodyStream {
            stream.open()
            var buf = [UInt8](repeating: 0, count: 4096)
            while stream.hasBytesAvailable { let n = stream.read(&buf, maxLength: buf.count); if n <= 0 { break }; body.append(buf, count: n) }
            stream.close()
        }
        let (reply, status) = Self.state.withLock { s in s.captured.append((request, body)); return (s.reply, s.status) }
        client?.urlProtocol(self, didReceive: HTTPURLResponse(url: request.url!, statusCode: status, httpVersion: nil, headerFields: nil)!,
                            cacheStoragePolicy: .notAllowed)
        client?.urlProtocol(self, didLoad: reply)
        client?.urlProtocolDidFinishLoading(self)
    }
}

@Suite(.serialized) struct EmailComposeTests {
    let client: OdysseusClient = {
        let config = URLSessionConfiguration.ephemeral
        config.protocolClasses = [ComposeStub.self]
        return OdysseusClient(baseURL: URL(string: "http://odysseus.test:7860")!, configuration: config)
    }()

    let source = EmailMessage(
        uid: "42", folder: "INBOX", messageId: "<m2@x>", subject: "Re: Plans",
        fromName: "Ann", fromAddress: "ann@x.com", to: "me@odysseus.dev, Bob <bob@x.com>", cc: "Cy <cy@x.com>",
        date: "2026-10-01T09:30:00+00:00", references: "<m1@x>", body: "Line one\nLine two")

    // MARK: Pure logic

    @Test func messageRefParses() {
        #expect(EmailMessageRef("7") == EmailMessageRef(uid: "7"))
        #expect(EmailMessageRef("Sent:42") == EmailMessageRef(uid: "42", folder: "Sent"))
        #expect(EmailMessageRef("acct|[Gmail]/All Mail:5") == EmailMessageRef(uid: "5", folder: "[Gmail]/All Mail", accountID: "acct"))
        #expect(EmailMessageRef(EmailMessageRef(uid: "9", folder: "A:B", accountID: "a").string) == EmailMessageRef(uid: "9", folder: "A:B", accountID: "a"))
    }

    @Test func replyAddressesSenderAndQuotes() {
        let d = EmailCompose.reply(to: source, all: false, mine: ["me@odysseus.dev"], ref: EmailMessageRef("42"))
        #expect(d.to == "ann@x.com")
        #expect(d.cc.isEmpty)
        #expect(d.subject == "Re: Plans")  // not "Re: Re: Plans"
        #expect(d.inReplyTo == "<m2@x>")
        #expect(d.references == "<m1@x> <m2@x>")
        #expect(d.sourceUid == "42" && d.sourceFolder == "INBOX")
        #expect(d.quote.hasPrefix(EmailCompose.previousSeparator + "\nOn "))
        #expect(d.quote.contains("Ann <ann@x.com> wrote:\n> Line one\n> Line two"))
        #expect(d.storageKey == "INBOX|42|<m2@x>")
    }

    @Test func replyAllDropsMyAddressesAndKeepsNames() {
        let d = EmailCompose.reply(to: source, all: true, mine: ["ME@odysseus.dev"], ref: EmailMessageRef("42"))
        #expect(d.to == "ann@x.com")
        #expect(d.cc == "Bob <bob@x.com>, Cy <cy@x.com>")
        #expect(EmailCompose.hasOtherRecipients(source, mine: ["me@odysseus.dev"]))
        // Empty "mine" must not drop everyone (issue #360).
        #expect(EmailCompose.replyAllCc(to: "a@x.com", cc: "", mine: [""]) == "a@x.com")
    }

    @Test func replyFromSentGoesBackToRecipients() {
        var sent = source
        sent.fromAddress = "me@odysseus.dev"
        sent.to = "Bob <bob@x.com>"
        sent.cc = "Cy <cy@x.com>, bob@x.com"
        let d = EmailCompose.reply(to: sent, all: true, mine: ["me@odysseus.dev"], ref: EmailMessageRef("Sent:3"))
        #expect(d.to == "Bob <bob@x.com>")
        #expect(d.cc == "Cy <cy@x.com>")
        #expect(d.sourceFolder == "Sent")
    }

    @Test func forwardHasEmptyToAndForwardedBlock() {
        var msg = source
        msg.subject = "Plans"
        let d = EmailCompose.forward(msg, ref: EmailMessageRef("42"))
        #expect(d.to.isEmpty && d.inReplyTo.isEmpty)
        #expect(d.subject == "Fwd: Plans")
        #expect(d.quote.hasPrefix(EmailCompose.forwardSeparator + "\nFrom: Ann <ann@x.com>\nDate: "))
        #expect(d.quote.hasSuffix("To: me@odysseus.dev, Bob <bob@x.com>\n\nLine one\nLine two"))
        msg.subject = "FW: Plans"
        #expect(EmailCompose.forward(msg, ref: EmailMessageRef("1")).subject == "FW: Plans")
    }

    @Test func htmlOnlyBodyIsStripped() {
        let msg = EmailMessage(bodyHtml: "<style>p{}</style><p>Hi &amp; bye</p><br>Next")
        #expect(EmailCompose.plainBody(msg) == "Hi & bye\n\nNext")
    }

    @Test func outgoingBodyJoinsOwnTextAndQuote() {
        var d = EmailComposeDraft()
        d.body = "Sounds good.\n\n\n\n"
        d.quote = "> old"
        #expect(d.outgoingBody == "Sounds good.\n\n> old")
        d.body = ""
        #expect(d.outgoingBody == "> old")
    }

    @Test func recipientFragmentAndCommit() {
        #expect(EmailCompose.fragment(of: "a@x.com, bo") == "bo")
        #expect(EmailCompose.fragment(of: " bo") == "bo")
        #expect(EmailCompose.commit("bob@x.com", into: "a@x.com, bo") == "a@x.com, bob@x.com, ")
        #expect(EmailCompose.commit("bob@x.com", into: "bo") == "bob@x.com, ")
        #expect(EmailCompose.looksLikeEmail("new@person.org"))
        #expect(!EmailCompose.looksLikeEmail("new@person"))
        #expect(EmailCompose.entered(in: "A <A@x.com>, b@y.com") == ["a@x.com", "b@y.com"])
    }

    @Test func attachmentMentionIgnoresQuote() {
        #expect(EmailCompose.mentionsAttachment("Please see attached."))
        #expect(EmailCompose.mentionsAttachment("Anbei die Datei"))
        #expect(!EmailCompose.mentionsAttachment("Thanks!\n> see attached"))
        #expect(!EmailCompose.mentionsAttachment("Thanks!\nOn Mon, Ann wrote:\nsee attached"))
    }

    @Test func aiReplyIsCleaned() {
        #expect(EmailCompose.cleanAIReply("junk <<<REPLY>>>\nHi Ann,\nSure.\n<<<END>>> tail") == "Hi Ann,\nSure.")
        #expect(EmailCompose.cleanAIReply("Sure.<|assistant|>\n\nOn Mon, Ann wrote:\n> x") == "Sure.")
    }

    @Test func signatureFolding() {
        let bloat = String(repeating: "Acme Corp LLC, 1 Long Street, Springfield. Confidential notice. ", count: 4)
        let delimited = EmailCompose.foldSignature("Hello there\n-- \nAnn\n\(bloat)")
        #expect(delimited.body == "Hello there")
        #expect(delimited.signature?.hasPrefix("Ann\n") == true)

        let closing = EmailCompose.foldSignature("See you then.\n\nBest regards,\nAnn Smith\n\(bloat)")
        #expect(closing.body == "See you then.\n\nBest regards,\nAnn Smith")
        #expect(closing.signature?.hasPrefix("Acme") == true)

        let short = EmailCompose.foldSignature("Ok.\n\nThanks,\nAnn\n")
        #expect(short.signature == nil)

        let hinted = EmailCompose.foldSignature("Body text\nAnn Smith | Director\n\(bloat)", hint: "Ann Smith | Director\nAcme")
        #expect(hinted.body == "Body text")
    }

    // MARK: Requests

    @Test func sendPostsSnakeCaseJSONAndThrowsServerError() async throws {
        var d = EmailComposeDraft()
        d.to = " bob@x.com "
        d.subject = "Hi"
        d.body = "Body"
        d.inReplyTo = "<m@x>"
        d.sourceUid = "42"
        d.sourceFolder = "INBOX"
        d.attachments = [ComposeAttachment(token: "t1_a.pdf", filename: "a.pdf", size: 3)]
        ComposeStub.reset(#"{"success": true, "sent_uid": "9"}"#)
        try await client.sendEmail(d)
        let (req, body) = try #require(ComposeStub.last)
        #expect(req.url?.path == "/api/email/send" && req.httpMethod == "POST")
        let json = try #require(try JSONSerialization.jsonObject(with: body) as? [String: Any])
        #expect(json["to"] as? String == "bob@x.com")
        #expect(json["in_reply_to"] as? String == "<m@x>")
        #expect(json["source_uid"] as? String == "42")
        #expect(json["attachments"] as? [String] == ["t1_a.pdf"])
        #expect(json["wait_for_delivery"] as? Bool == true)
        #expect(json["cc"] == nil)

        ComposeStub.reset(#"{"success": false, "error": "No SMTP-capable email account configured"}"#)
        await #expect(throws: EmailComposeError("No SMTP-capable email account configured")) { try await client.sendEmail(d) }
    }

    @Test func scheduleSendsISODate() async throws {
        ComposeStub.reset(#"{"success": true, "id": "s1"}"#)
        try await client.scheduleEmail(EmailComposeDraft(), at: Date(timeIntervalSince1970: 0))
        let json = try #require(try JSONSerialization.jsonObject(with: ComposeStub.last!.1) as? [String: Any])
        #expect(json["send_at"] as? String == "1970-01-01T00:00:00Z")
        #expect(json["wait_for_delivery"] == nil)
    }

    @Test func uploadIsMultipartAndDecodesToken() async throws {
        let file = FileManager.default.temporaryDirectory.appending(path: "compose-test.txt")
        try Data("hello".utf8).write(to: file)
        ComposeStub.reset(#"{"success": true, "token": "abc_compose-test.txt", "filename": "compose-test.txt", "size": 5}"#)
        let att = try await client.uploadComposeAttachment(file)
        #expect(att == ComposeAttachment(token: "abc_compose-test.txt", filename: "compose-test.txt", size: 5))
        let (req, body) = try #require(ComposeStub.last)
        #expect(req.url?.path == "/api/email/compose-upload")
        #expect(String(decoding: body, as: UTF8.self).contains(#"name="file"; filename="compose-test.txt""#))

        ComposeStub.reset(#"{"detail": "Attachment too large"}"#, status: 413)
        await #expect(throws: OdysseusError.self) { try await client.uploadComposeAttachment(file) }
    }

    @Test func stageAndDeleteAttachmentPaths() async throws {
        ComposeStub.reset(#"{"success": true, "token": "t_x.pdf", "filename": "x.pdf", "size": 10}"#)
        _ = try await client.stageSourceAttachment(EmailMessageRef("acct|Sent:5"), index: 2)
        let url = try #require(ComposeStub.last?.0.url)
        #expect(url.path == "/api/email/compose-from-attachment/5/2")
        #expect(url.query?.contains("folder=Sent") == true && url.query?.contains("account_id=acct") == true)

        ComposeStub.reset(#"{"success": true}"#)
        try await client.deleteComposeAttachment(token: "abc_my file.pdf")
        #expect(ComposeStub.last?.0.httpMethod == "DELETE")
        #expect(ComposeStub.last?.0.url?.path == "/api/email/compose-upload/abc_my file.pdf")
    }

    @Test func readEmailDecodesAndSurfacesError() async throws {
        ComposeStub.reset(#"{"uid": "42", "message_id": "<m@x>", "from_address": "ann@x.com", "body_html": "<p>x</p>", "attachments": [{"index": 1, "filename": "a.pdf", "size": 2048}], "sender_signature": null}"#)
        let msg = try await client.readEmail(EmailMessageRef("Sent:42"), full: true)
        #expect(msg.messageId == "<m@x>" && msg.attachments?.first?.filename == "a.pdf")
        let url = try #require(ComposeStub.last?.0.url)
        #expect(url.path == "/api/email/read/42" && url.query == "folder=Sent&full=1")

        ComposeStub.reset(#"{"error": "Mail operation failed"}"#)
        await #expect(throws: EmailComposeError("Mail operation failed")) { try await client.readEmail(EmailMessageRef("1")) }
    }

    @Test func contactsAndAIReply() async throws {
        ComposeStub.reset(#"{"results": [{"name": "Bob", "emails": ["bob@x.com"], "phones": []}]}"#)
        let found = try await client.searchContacts("bo")
        #expect(found == [ContactMatch(name: "Bob", emails: ["bob@x.com"])])
        #expect(ComposeStub.last?.0.url?.query == "q=bo")

        ComposeStub.reset(#"{"success": true, "reply": "<<<REPLY>>>Sure thing.<<<END>>>", "model_used": "apfel"}"#)
        let r = try await client.aiReply(to: "ann@x.com", subject: "Re: Plans", original: "Hi", hint: "agree",
                                         source: EmailMessageRef("42"), messageID: "<m@x>", model: nil)
        #expect(r.text == "Sure thing." && r.model == "apfel")
        let json = try #require(try JSONSerialization.jsonObject(with: ComposeStub.last!.1) as? [String: Any])
        #expect(json["original_body"] as? String == "Hi" && json["user_hint"] as? String == "agree" && json["fast"] as? Bool == true)
        #expect(json["model"] == nil)
    }
}
