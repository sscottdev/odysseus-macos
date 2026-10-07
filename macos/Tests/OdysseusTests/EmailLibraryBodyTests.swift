import Foundation
import OdysseusKit
import Testing
@testable import Odysseus

private func detail(_ json: String) throws -> EmailLibrary.Detail {
    let d = JSONDecoder()
    d.keyDecodingStrategy = .convertFromSnakeCase
    return try d.decode(EmailLibrary.Detail.self, from: Data(json.utf8))
}

@Test func htmlBlockquotesFoldAsEarlierThread() throws {
    let html = "<p>Sounds good</p><blockquote>On Mon, Apr 18, 2026 at 9:31 AM, Jane Doe wrote:<blockquote>older</blockquote></blockquote><p>tail</p>"
    let out = EmailLibraryBody.foldQuotedReplies(html)
    #expect(out.hasPrefix("<p>Sounds good</p><details class=\"email-quote-fold last-fold\">"))
    // Nested quotes stay inside the one top-level fold.
    #expect(out.components(separatedBy: "<details").count == 2)
    #expect(out.contains("Jane Doe") && out.hasSuffix("</details><p>tail</p>"))
}

@Test func outlookHeaderFoldsTheTail() {
    let html = "<div>Thanks!</div><div>From: Bob Smith Sent: Tuesday To: me Subject: Re: x</div><div>old body</div>"
    let out = EmailLibraryBody.foldQuotedReplies(html)
    #expect(out.contains("<details class=\"email-quote-fold last-fold\">"))
    #expect(out.contains("Bob Smith"))
    #expect(out.hasPrefix("<div>Thanks!</div>"))
}

@Test func plaintextThreadNestsQuoteLevels() throws {
    let text = "Yes please.\n\nOn Mon, Apr 18, 2026 at 9:31 AM, Jane <j@x.io> wrote:\n> Shall we?\n>> First"
    let out = try #require(EmailLibraryBody.plaintextThread(text))
    #expect(out.hasPrefix("Yes please."))
    #expect(out.components(separatedBy: "<details class=\"email-thread-turn").count == 3)
    #expect(EmailLibraryBody.plaintextThread("just text\nno quotes") == nil)
}

@Test func bloatedSignatureFoldsButShortClosingStays() {
    let disclaimer = String(repeating: "This message is confidential and intended solely for the addressee. ", count: 4)
    let long = "Hi<br>See attached.<br>Best regards,<br>Bob<br>Acme Inc · +1 555 123 4567<br>\(disclaimer)"
    let out = EmailLibraryBody.foldSignature(long, hint: nil)
    #expect(out.contains("Best regards,<br><details class=\"email-sig-fold\">"))
    let short = "Hi<br>Thanks,<br>Bob"
    #expect(EmailLibraryBody.foldSignature(short, hint: nil) == short)
}

@Test func boundariesSliceByCodePoints() throws {
    let d = try detail(#"{"uid":"1","body":"héllo 👋\n-- \nBob","boundaries":{"sig_start":8,"quote_start":-1}}"#)
    let out = try #require(EmailLibraryBody.sliceBoundaries(d.body, d.boundaries!))
    #expect(out.hasPrefix("héllo 👋<br>"))
    #expect(out.contains("Bob") && !out.contains("<details"))  // short signature stays inline
}

@Test func linkifyEscapesAndLinks() {
    let out = EmailLibraryBody.escLinkify("<b> see https://a.io/x. or mail me@x.io")
    #expect(out.hasPrefix("&lt;b&gt; see <a href=\"https://a.io/x\">https://a.io/x</a>."))
    #expect(out.contains("<a href=\"mailto:me@x.io\">me@x.io</a>"))
}

@Test func bubblesPutTheUserOnTheRight() throws {
    let d = try detail("""
    {"uid":"1","from_name":"Me","from_address":"me@x.io","date":"2026-10-06T09:00:00+00:00","body":"",
     "thread_turns":[{"level":0,"body_html":"ok"},{"level":1,"body_html":"<b>hi</b>","meta":"Ann <ann@y.io> · Oct 5"}]}
    """)
    let out = EmailLibraryBody.render(d, mine: ["me@x.io"], bubbles: true)
    let rows = out.components(separatedBy: "<div class=\"email-bubble-row ").dropFirst()
    #expect(rows.map { $0.hasPrefix("email-bubble-mine") } == [true, false])
    #expect(out.contains(">Ann</span>") && out.contains("Oct 5"))
    #expect(EmailLibraryBody.initials("Ann Lee <a@b>") == "AL")
    #expect(EmailLibraryBody.senderHue("ann") == EmailLibraryBody.senderHue("ANN"))
}

@Test func ownMessagesAreNeverFolded() throws {
    let d = try detail(#"{"uid":"1","folder":"Sent","from_address":"me@x.io","body":"Here it is\n\nOn Mon, Apr 1, 2026, Ann wrote:\n> q","body_html":"<blockquote>q</blockquote>"}"#)
    let out = EmailLibraryBody.render(d, mine: [], bubbles: false)
    #expect(out.hasPrefix("Here it is"))
}

@Test func sanitizerReportsInlineCIDImages() {
    let out = EmailHTML.sanitize(#"<img src="cid:logo@x" alt="Logo"><img src="https://t.io/p.gif">"#)
    #expect(out.inlineImages == ["cid:logo@x"])
    #expect(out.blockedImages == ["https://t.io/p.gif"])
    #expect(out.html.contains("class=\"ody-img-ph\""))
    let loaded = EmailHTML.sanitize(#"<img src="cid:logo@x">"#, inlined: ["cid:logo@x": "data:image/png;base64,QQ=="])
    #expect(loaded.inlineImages.isEmpty && loaded.html.contains("data:image/png"))
}
