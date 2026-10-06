import Foundation
import Synchronization
import Testing
@testable import OdysseusKit

private func sse(_ json: String) -> ChatEvent { ChatEvent(SSEMessage(data: json)) }

@Test func docStreamEventsDecode() {
    #expect(DocStreamEvent(sse(#"{"type":"doc_stream_open","title":"Plan","language":"markdown"}"#)) == .open(title: "Plan", language: "markdown"))
    #expect(DocStreamEvent(sse(##"{"type":"doc_stream_delta","content":"# Pl"}"##)) == .delta("# Pl"))
    #expect(DocStreamEvent(sse(##"{"type":"doc_update","doc_id":"d1","title":"Plan","language":"markdown","content":"# Plan","version":3}"##))
            == .update(DocUpdate(docID: "d1", title: "Plan", language: "markdown", content: "# Plan", version: 3)))
    // agent_loop.py:6010 tool_output carries the doc when doc_update is missed.
    #expect(DocStreamEvent(sse(#"{"type":"tool_output","tool":"edit_document","doc_id":"d2","document_title":"T","document_content":"x","document_version":2}"#))
            == .update(DocUpdate(docID: "d2", title: "T", content: "x", version: 2)))
    #expect(DocStreamEvent(sse(#"{"type":"tool_output","tool":"bash","doc_id":"d2"}"#)) == nil)
    let s = DocStreamEvent(sse(#"{"type":"doc_suggestions","doc_id":"d1","suggestions":[{"id":"sugg-1","find":"teh","replace":"the","reason":"typo"}]}"#))
    #expect(s == .suggestions(docID: "d1", [DocSuggestion(id: "sugg-1", find: "teh", replace: "the", reason: "typo")]))
    #expect(DocStreamEvent(sse(#"{"delta":"hi"}"#)) == nil)
}

@Test func suggestionInlineDiff() {
    let d = DocSuggestion(id: "1", find: "the quick fox", replace: "the slow fox").inlineDiff
    #expect(d.prefix == "the " && d.removed == "quick" && d.added == "slow" && d.suffix == " fox")
    let e = DocSuggestion(id: "1", find: "aaa", replace: "aaaa").inlineDiff
    #expect(e.removed == "" && e.added == "a" && e.prefix + e.removed + e.suffix == "aaa")
}

@Test func lineDiffChunksAndMerge() {
    let old = "a\nb\nc\nd\ne", new = "a\nB\nc\nd\nE\nf"
    let entries = LineDiff.entries(old: old, new: new)
    #expect(LineDiff.chunkCount(entries) == 2)
    #expect(LineDiff.merge(entries) { _ in true } == new)
    #expect(LineDiff.merge(entries) { _ in false } == old)
    #expect(LineDiff.merge(entries) { $0 == 0 } == "a\nB\nc\nd\ne")
    #expect(entries.filter { $0.chunk == 1 }.map(\.line).sorted() == ["E", "e", "f"])
    #expect(LineDiff.chunkCount(LineDiff.entries(old: old, new: old)) == 0)
    #expect(LineDiff.changedLines(old: old, new: new) == 3)
    #expect(LineDiff.merge(LineDiff.entries(old: "", new: "x\ny")) { _ in true } == "x\ny")
}

private let formMD = """
<!-- pdf_form_source upload_id="abc123" -->

# Lease

- **Full name:** _(empty)_ <!-- field=full%20name type=text -->
- **State** [CA, NY]: _(not selected)_ <!-- field=state type=choice -->
- [ ] **Agree** <!-- field=agree type=checkbox -->
- **Signature:** _(unsigned)_ <!-- field=sig type=signature -->

## Annotations

- Jane\\nDoe <!-- annotation id=ann-1 page=1 x=10.00 y=20.00 w=8.00 h=2.50 kind=text lh=1.60 -->
- ✓ <!-- annotation id=ann-2 page=2 x=1.00 y=2.00 w=2.50 h=2.50 kind=check lh=1.30 -->
"""

@Test func pdfMarkupFieldsAndAnnotations() {
    #expect(PDFMarkup.sourceUploadID(formMD) == "abc123")
    #expect(PDFMarkup.sourceUploadID(#"<!-- pdf_source upload_id="../x" -->"#) == nil)
    #expect(PDFMarkup.encodeFieldName("full name(1)") == "full%20name%281%29")

    let anns = PDFMarkup.annotations(in: formMD)
    #expect(anns.count == 2)
    #expect(anns[0].value == "Jane\nDoe" && anns[0].lineHeight == 1.6 && anns[0].kind == .text)
    #expect(anns[1].kind == .check && anns[1].page == 2)

    // Rewrite keeps the rest of the doc and round-trips the values.
    var moved = anns
    moved[0].x = 50
    moved.removeLast()
    let out = PDFMarkup.writeAnnotations(formMD, moved)
    #expect(out.components(separatedBy: "## Annotations").count == 2)
    #expect(PDFMarkup.annotations(in: out) == moved)
    #expect(!PDFMarkup.writeAnnotations(formMD, []).contains("Annotations"))

    var md = PDFMarkup.setField(formMD, name: "full name", .text("Jane Doe"))
    md = PDFMarkup.setField(md, name: "state", .choice("NY"))
    md = PDFMarkup.setField(md, name: "agree", .checkbox(true))
    md = PDFMarkup.setField(md, name: "sig", .signature("s9"))
    #expect(md.contains("- **Full name:** Jane Doe <!-- field=full%20name type=text -->"))
    #expect(md.contains("- **State** [CA, NY]: NY <!-- field=state type=choice -->"))
    #expect(md.contains("- [x] **Agree** <!-- field=agree type=checkbox -->"))
    #expect(md.contains("- **Signature:** signature:s9 <!-- field=sig type=signature -->"))
    #expect(PDFMarkup.setField(md, name: "full name", .text("")).contains("**Full name:** _(empty)_"))
    #expect(PDFMarkup.setField(md, name: "nope", .text("x")) == md)
}

@Test func droppedAnnotationClampsAndCentres() {
    let c = PDFMarkup.Annotation.dropped(.check, page: 1, at: 50, 50)
    #expect(c.x == 48.75 && c.y == 48.75 && c.value == "✓")
    let s = PDFMarkup.Annotation.dropped(.signature, page: 1, at: 95, 99)
    #expect(s.x == 78 && s.y == 94)
    #expect(PDFMarkup.today(Date(timeIntervalSince1970: 1_791_280_800)).hasSuffix("/2026"))
}


/// Own stub so this suite runs in parallel with LibraryTests.
final class PDFStub: URLProtocol {
    static let state = Mutex<(body: Data, captured: [(URLRequest, Data)])>((Data(), []))
    static var last: (URLRequest, Data)? { state.withLock { $0.captured.last } }
    static func reply(_ json: String) { state.withLock { $0 = (Data(json.utf8), []) } }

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
        let reply = Self.state.withLock { st in st.captured.append((request, body)); return st.body }
        client?.urlProtocol(self, didReceive: HTTPURLResponse(url: request.url!, statusCode: 200, httpVersion: nil, headerFields: nil)!,
                            cacheStoragePolicy: .notAllowed)
        client?.urlProtocol(self, didLoad: reply)
        client?.urlProtocolDidFinishLoading(self)
    }
}

@Suite(.serialized) struct PDFRequestTests {
    let client: OdysseusClient = {
        let config = URLSessionConfiguration.ephemeral
        config.protocolClasses = [PDFStub.self]
        return OdysseusClient(baseURL: URL(string: "http://odysseus.test")!, configuration: config)
    }()

    @Test func renderPagesDecodes() async throws {
        PDFStub.reply(#"{"doc_id":"d1","scale":2.0,"pages":[{"page":1,"width":1224,"height":1584,"fields":[{"name":"Date signed","type":"text","label":"Date","options":[],"value":"","rect_px":[10,20,110,40]}]}]}"#)
        let p = try await client.pdfPages(docID: "d1")
        #expect(PDFStub.last?.0.url?.path == "/api/document/d1/render-pages")
        let f = try #require(p.pages.first?.fields.first)
        #expect(f.rectPx == [10, 20, 110, 40] && f.isDate && f.isSignature)
    }

    @Test func signedReplyAndAIFill() async throws {
        PDFStub.reply(#"{"ok":true,"attachment":{"token":"t_x.pdf","filename":"x_signed.pdf","size":10},"reply":{"to":"a@b.c","to_name":"Ann","subject":"Re: Lease","in_reply_to":"<m1>","references":"<m1>","account_id":null,"source_uid":"7","source_folder":"INBOX","source_message_id":"<m1>"}}"#)
        let r = try await client.prepareSignedReply(docID: "d1")
        #expect(PDFStub.last?.0.httpMethod == "POST" && PDFStub.last?.0.url?.path == "/api/document/d1/prepare-signed-reply")
        #expect(r.attachment?.token == "t_x.pdf" && r.reply?.sourceUid == "7" && r.reply?.toName == "Ann")

        PDFStub.reply(#"{"annotations":[{"page":2,"x":120,"y":5,"w":10,"h":2,"value":"Jane"}]}"#)
        let a = try await client.aiFillAnnotations(docID: "d1", instruction: "fill")
        #expect(a.count == 1 && a[0].x == 100 && a[0].page == 2 && a[0].value == "Jane")
        let body = try JSONSerialization.jsonObject(with: PDFStub.last!.1) as? [String: String]
        #expect(body == ["instruction": "fill"])
    }
}
