import Foundation
import Synchronization
import Testing
@testable import OdysseusKit

/// Own stub so these run in parallel with the other suites.
final class LibraryStub: URLProtocol {
    static let state = Mutex<(body: Data, captured: [(URLRequest, Data)])>((Data(), []))
    static var last: (URLRequest, Data)? { state.withLock { $0.captured.last } }
    static var all: [(URLRequest, Data)] { state.withLock { $0.captured } }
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

/// A real `/api/documents/library` row (document_routes.py documents_library).
let libraryJSON = #"""
{"documents":[{"id":"d1","session_id":null,"session_name":null,"title":"Plan","language":"markdown",
 "preview":"# Plan\n\nShip it","version_count":3,"created_at":"2026-10-01T09:00:00.123456Z",
 "updated_at":"2026-10-06T10:00:00Z"}],
 "total":1,"languages":{"markdown":1,"pdf":2},"session_count":0}
"""#

/// A real `_doc_to_dict` row (routes/document/document_helpers.py).
let documentJSON = #"""
{"id":"d1","session_id":"s1","title":"Plan","language":"markdown","current_content":"# Plan",
 "version_count":2,"is_active":true,"archived":false,"created_at":"2026-10-01T09:00:00Z",
 "updated_at":"2026-10-06T10:00:00Z","source_email_uid":null,"source_email_folder":null,
 "source_email_account_id":null,"source_email_message_id":null}
"""#

@Suite(.serialized) struct LibraryTests {
    let client: OdysseusClient = {
        let config = URLSessionConfiguration.ephemeral
        config.protocolClasses = [LibraryStub.self]
        return OdysseusClient(baseURL: URL(string: "http://odysseus.test")!, configuration: config)
    }()

    private func json(_ data: Data) -> [String: Any] {
        (try? JSONSerialization.jsonObject(with: data) as? [String: Any]) ?? [:]
    }

    @Test func libraryQueryAndDecode() async throws {
        LibraryStub.reply(libraryJSON)
        let page = try await client.documentLibrary(search: " plan ", language: "pdf", sort: .edits, offset: 50, archived: true)
        let url = try #require(LibraryStub.last?.0.url)
        let items = Set(URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems?.map { "\($0.name)=\($0.value ?? "")" } ?? [])
        #expect(url.path == "/api/documents/library")
        #expect(items == ["sort=edits", "offset=50", "limit=50", "search=plan", "language=pdf", "archived=true"])
        #expect(page.total == 1 && page.languages == ["markdown": 1, "pdf": 2])
        let d = try #require(page.documents.first)
        #expect(d.displayTitle == "Plan" && d.versionCount == 3 && d.sessionId == nil)
        #expect(d.updated == Date(timeIntervalSince1970: 1_791_280_800))
        #expect(LibraryDocument.parseDate(d.createdAt) != nil)
    }

    @Test func createSaveAndPatchBodies() async throws {
        LibraryStub.reply(documentJSON)
        let doc = try await client.createDocument(title: "Plan", language: nil, content: "# Plan")
        #expect(doc.currentContent == "# Plan" && doc.archived == false)
        #expect(LibraryStub.last?.0.httpMethod == "POST" && LibraryStub.last?.0.url?.path == "/api/document")
        #expect(json(LibraryStub.last!.1) as NSDictionary == ["title": "Plan", "content": "# Plan"] as NSDictionary)

        _ = try await client.saveDocument(id: "d1", content: "x", forceVersion: true)
        #expect(LibraryStub.last?.0.httpMethod == "PUT")
        #expect(json(LibraryStub.last!.1) as NSDictionary == ["content": "x", "force_version": true] as NSDictionary)

        _ = try await client.patchDocument(id: "d1", title: "New")
        #expect(LibraryStub.last?.0.httpMethod == "PATCH" && LibraryStub.last?.0.url?.path == "/api/document/d1")
        #expect(json(LibraryStub.last!.1) as NSDictionary == ["title": "New"] as NSDictionary)
    }

    @Test func archiveZipAndExportRequests() async throws {
        LibraryStub.reply("{}")
        try await client.archiveDocument(id: "d1", archived: false)
        #expect(LibraryStub.last?.0.url?.absoluteString == "http://odysseus.test/api/document/d1/archive?archived=false")

        _ = try await client.exportDocumentsZip(ids: ["a", "b"])
        #expect(json(LibraryStub.last!.1)["ids"] as? [String] == ["a", "b"])

        _ = try await client.exportDocument(id: "d1", format: .docx)
        #expect(LibraryStub.last?.0.url?.absoluteString == "http://odysseus.test/api/documents/d1/export?format=docx")
        #expect(DocumentExportFormat.md.fileExtension(language: "python") == "py")
        #expect(DocumentExportFormat.pdf.fileExtension(language: "python") == "pdf")
    }

    @Test func importIsMultipartFileField() async throws {
        LibraryStub.reply(documentJSON)
        let file = FileManager.default.temporaryDirectory.appending(path: "lib-import-\(UUID()).md")
        try Data("# hi".utf8).write(to: file)
        defer { try? FileManager.default.removeItem(at: file) }
        _ = try await client.importDocument(file: file)
        let (req, body) = try #require(LibraryStub.last)
        #expect(req.url?.path == "/api/documents/import")
        #expect(req.value(forHTTPHeaderField: "Content-Type")?.hasPrefix("multipart/form-data") == true)
        let text = String(decoding: body, as: UTF8.self)
        #expect(text.contains(#"name="file"; filename="\#(file.lastPathComponent)""#) && text.contains("# hi"))
    }

    @Test func tidyRunsBothPasses() async throws {
        LibraryStub.reply(#"{"deleted":1,"fixed_titles":2,"message":"m"}"#)
        let r = try await client.tidyDocuments()
        #expect(r.deleted == 2 && r.fixed == 2 && r.message == "m")
        #expect(LibraryStub.all.map { $0.0.url?.path ?? "" } == ["/api/documents/tidy", "/api/documents/ai-tidy"])
    }

    @Test func versionsAndSignaturesDecode() async throws {
        LibraryStub.reply(#"[{"id":"v","version_number":2,"content":"b","summary":"Manual edit","source":"user","created_at":"2026-10-06T10:00:00"}]"#)
        let v = try await client.documentVersions(id: "d1")
        #expect(v.first?.versionNumber == 2 && v.first?.source == "user")

        LibraryStub.reply(#"{"signatures":[{"id":"s","name":"Me","data_url":"data:image/png;base64,iVBORw0K","width":10,"height":4,"created_at":null}]}"#)
        let sig = try #require(try await client.signatures().first)
        #expect(sig.pngData?.prefix(4) == Data([0x89, 0x50, 0x4E, 0x47]))

        _ = try? await client.saveSignature(png: Data([1, 2]), width: 3, height: 4)
        #expect(json(LibraryStub.last!.1)["data"] as? String == "data:image/png;base64,AQI=")
    }

    @Test func helpers() {
        #expect(LibraryDocument.copyTitle("Plan", existing: []) == "Plan")
        #expect(LibraryDocument.copyTitle("Plan", existing: ["Plan", "Plan (2)"]) == "Plan (3)")
        #expect(LibraryDocument.copyTitle("Plan (2)", existing: ["Plan (2)"]) == "Plan (3)")
        #expect(LibraryDocument.isPDFBacked(#"x <!-- pdf_form_source upload_id="u1" --> y"#))
        #expect(!LibraryDocument.isPDFBacked("# Plan"))
        let now = Date(timeIntervalSince1970: 1_000_000)
        #expect(LibraryDocument.relativeTime(now.addingTimeInterval(-30), now: now) == "just now")
        #expect(LibraryDocument.relativeTime(now.addingTimeInterval(-3600 * 5), now: now) == "5h ago")
        #expect(LibraryDocument.relativeTime(now.addingTimeInterval(-86400 * 1.5), now: now) == "yesterday")
        #expect(LibraryDocument.relativeTime(now.addingTimeInterval(-86400 * 20), now: now) == "2w ago")
        #expect(LibraryDocument(id: "x").displayLanguage == "text")
    }
}
