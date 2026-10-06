import Foundation
import Synchronization
import Testing
@testable import OdysseusKit

/// Own stub so these run in parallel with the other suites.
final class ShellStub: URLProtocol {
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

    static var client: OdysseusClient {
        let config = URLSessionConfiguration.ephemeral
        config.protocolClasses = [ShellStub.self]
        return OdysseusClient(baseURL: URL(string: "http://odysseus.test")!, configuration: config)
    }

    static var lastBody: String { String(decoding: last?.1 ?? Data(), as: UTF8.self) }
}

@Suite(.serialized) struct SessionsTests {
    let client = ShellStub.client

    @Test func setFolderPatchesForm() async throws {
        ShellStub.reply(#"{"id":"s1","folder":"Work & play"}"#)
        try await client.setFolder(sessionID: "s1", folder: "Work & play")
        #expect(ShellStub.last?.0.httpMethod == "PATCH")
        #expect(ShellStub.last?.0.url?.path == "/api/session/s1")
        #expect(ShellStub.lastBody == "folder=Work%20%26%20play")
        try await client.setFolder(sessionID: "s1", folder: nil)
        #expect(ShellStub.lastBody == "folder=")
    }

    @Test func unarchivePosts() async throws {
        ShellStub.reply(#"{"status":"unarchived"}"#)
        try await client.unarchiveSession(id: "s9")
        #expect(ShellStub.last?.0.httpMethod == "POST")
        #expect(ShellStub.last?.0.url?.path == "/api/session/s9/unarchive")
    }

    @Test func archivedDecodesAndQueries() async throws {
        ShellStub.reply(#"""
        {"sessions":[{"id":"a1","name":"Old trip","model":"qwen3","message_count":12,
          "created_at":"2026-01-02T10:00:00","updated_at":"2026-02-03T10:00:00","is_important":false}],"total":41}
        """#)
        let page = try await client.archivedSessions(search: "trip", sort: "alpha", offset: 20)
        #expect(page.total == 41)
        #expect(page.sessions.first?.messageCount == 12)
        let q = URLComponents(url: ShellStub.last!.0.url!, resolvingAgainstBaseURL: false)!.queryItems ?? []
        #expect(q.contains(.init(name: "search", value: "trip")))
        #expect(q.contains(.init(name: "sort", value: "alpha")))
        #expect(q.contains(.init(name: "offset", value: "20")))
        #expect(q.contains(.init(name: "limit", value: "20")))
    }
}

/// Companion pairing shares ShellStub, so it lives in the same serialized suite.
extension SessionsTests {
    @Test func pairPostsJSONFormatAndBuildsPayload() async throws {
        ShellStub.reply(#"""
        {"host":"192.168.4.80","port":7900,"token":"ody_abc/def","token_id":"45ad077a",
         "hosts":["192.168.4.80","10.0.0.2"],"payload":{"v":1,"host":"192.168.4.80","port":7900,"token":"ody_abc/def"},"qr":null}
        """#)
        let p = try await client.pairCompanion()
        #expect(ShellStub.last?.0.httpMethod == "POST")
        #expect(ShellStub.last?.0.url?.path == "/api/companion/pair")
        #expect(ShellStub.last?.0.url?.query == "format=json")
        #expect(p.tokenId == "45ad077a")
        #expect(p.hosts.count == 2)
        let decoded = try JSONDecoder().decode([String: JSONValue].self, from: Data(p.payload(host: "10.0.0.2").utf8))
        #expect(decoded["host"]?.stringValue == "10.0.0.2")
        #expect(decoded["port"] == .number(7900))
        #expect(decoded["token"]?.stringValue == "ody_abc/def")
        #expect(decoded["v"] == .number(1))
    }
}
