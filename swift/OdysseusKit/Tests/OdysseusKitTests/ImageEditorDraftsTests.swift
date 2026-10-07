import Foundation
import Synchronization
import Testing
@testable import OdysseusKit

final class EditorDraftStub: URLProtocol {
    static let state = Mutex<(status: Int, body: Data, captured: [(URLRequest, Data)])>((200, Data(), []))
    static func reply(_ json: String, status: Int = 200) { state.withLock { $0 = (status, Data(json.utf8), []) } }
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
        let (status, reply) = Self.state.withLock { s in s.captured.append((request, body)); return (s.status, s.body) }
        let response = HTTPURLResponse(url: request.url!, statusCode: status, httpVersion: "HTTP/1.1", headerFields: [:])!
        client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
        client?.urlProtocol(self, didLoad: reply)
        client?.urlProtocolDidFinishLoading(self)
    }
}

@Suite(.serialized) struct ImageEditorDraftsTests {
    let client: OdysseusClient = {
        let config = URLSessionConfiguration.ephemeral
        config.protocolClasses = [EditorDraftStub.self]
        return OdysseusClient(baseURL: URL(string: "http://odysseus.test:7860")!, configuration: config)
    }()

    @Test func createKeepsThePayloadKeysCamelCase() async throws {
        EditorDraftStub.reply(#"{"id":"d1","name":"Untitled"}"#)
        let body = EditorDraftBody(name: "Poster", sourceImageId: "img-9", width: 640, height: 480,
                                   payload: .object(["imgWidth": .number(640), "activeLayerId": .number(2)]), thumbnail: "data:image/jpeg;base64,AA")
        let id = try await client.createEditorDraft(body)
        #expect(id == "d1")
        let last = try #require(EditorDraftStub.last)
        #expect(last.request.httpMethod == "POST" && last.request.url?.path == "/api/editor-drafts")
        let json = try #require(try JSONSerialization.jsonObject(with: last.body) as? [String: Any])
        #expect(json["source_image_id"] as? String == "img-9")
        let payload = try #require(json["payload"] as? [String: Any])
        #expect(payload["imgWidth"] as? Int == 640 && payload["activeLayerId"] as? Int == 2)
    }

    @Test func listGetUpdateDelete() async throws {
        EditorDraftStub.reply("""
        {"drafts":[{"id":"d1","name":"Poster","source_image_id":null,"width":640,"height":480,"thumbnail":null,
          "created_at":"2026-10-06T10:00:00","updated_at":"2026-10-06T11:00:00"}]}
        """)
        let list = try await client.editorDrafts()
        #expect(list.map(\.id) == ["d1"] && list[0].width == 640 && list[0].updatedAt == "2026-10-06T11:00:00")

        EditorDraftStub.reply(#"{"id":"d1","name":"Poster","width":640,"height":480,"payload":{"imgWidth":640,"layers":[]}}"#)
        let (summary, payload) = try await client.editorDraft("d1")
        #expect(summary.name == "Poster" && payload["imgWidth"]?.intValue == 640)

        EditorDraftStub.reply(#"{"detail":"Draft not found"}"#, status: 404)
        let body = EditorDraftBody(name: "x", sourceImageId: nil, width: 1, height: 1, payload: .object([:]), thumbnail: nil)
        await #expect(throws: EditorDraftError.notFound) { try await client.updateEditorDraft("gone", body) }
        #expect(EditorDraftStub.last?.request.httpMethod == "PUT")

        EditorDraftStub.reply(#"{"ok":"deleted"}"#)
        try await client.deleteEditorDraft("d1")
        #expect(EditorDraftStub.last?.request.httpMethod == "DELETE" && EditorDraftStub.last?.request.url?.path == "/api/editor-drafts/d1")
    }
}
