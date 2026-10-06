import Foundation
import Synchronization
import Testing
@testable import OdysseusKit

/// Own stub so this suite runs beside the others.
final class R4Stub: URLProtocol {
    static let state = Mutex<(status: Int, body: Data, captured: [(URLRequest, Data)])>((200, Data(), []))
    static func reply(_ json: String, status: Int = 200) { state.withLock { $0 = (status, Data(json.utf8), []) } }
    static var last: (URLRequest, Data)? { state.withLock { $0.captured.last } }
    static var lastJSON: [String: Any] {
        (try? JSONSerialization.jsonObject(with: last?.1 ?? Data()) as? [String: Any]) ?? [:]
    }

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
        let (status, reply) = Self.state.withLock { st in st.captured.append((request, body)); return (st.status, st.body) }
        client?.urlProtocol(self, didReceive: HTTPURLResponse(url: request.url!, statusCode: status, httpVersion: nil, headerFields: nil)!,
                            cacheStoragePolicy: .notAllowed)
        client?.urlProtocol(self, didLoad: reply)
        client?.urlProtocolDidFinishLoading(self)
    }
}

@Suite(.serialized) struct ShellR4Tests {
    let client: OdysseusClient = {
        let config = URLSessionConfiguration.ephemeral
        config.protocolClasses = [R4Stub.self]
        return OdysseusClient(baseURL: URL(string: "http://odysseus.test")!, configuration: config)
    }()

    @Test func defaultChatAndHeartbeat() async throws {
        R4Stub.reply(#"{"endpoint_id":"ep1","endpoint_url":"http://x/v1/chat/completions","model":"qwen3"}"#)
        let dc = try await client.defaultChat()
        #expect(R4Stub.last?.0.url?.path == "/api/default-chat")
        #expect(dc == DefaultChat(endpointId: "ep1", endpointUrl: "http://x/v1/chat/completions", model: "qwen3"))
        R4Stub.reply(#"{"ok":true}"#)
        try await client.activityHeartbeat()
        #expect(R4Stub.last?.0.httpMethod == "POST")
        #expect(R4Stub.last?.0.url?.path == "/api/activity/heartbeat")
    }

    @Test func signupPostsJSON() async throws {
        R4Stub.reply(#"{"ok":true,"message":"Account created"}"#)
        try await client.signup(username: "ann", password: "hunter2hunter2")
        #expect(R4Stub.last?.0.url?.path == "/api/auth/signup")
        #expect(R4Stub.lastJSON["username"] as? String == "ann")
        #expect(R4Stub.lastJSON["password"] as? String == "hunter2hunter2")
        R4Stub.reply(#"{"detail":"Registration is disabled. Ask an admin for an account."}"#, status: 403)
        await #expect(throws: OdysseusError.self) { try await client.signup(username: "ann", password: "x") }
    }

    @Test func vaultCallsAndSoftFailures() async throws {
        R4Stub.reply(#"{"server_url":"https://vault.example.com","email":"a@b.c","unlocked":false,"unlocked_at":"","bw_installed":true}"#)
        let c = try await client.vaultConfig()
        #expect(c.serverUrl == "https://vault.example.com" && c.bwInstalled == true && c.unlocked == false)
        R4Stub.reply(#"{"ok":false,"error":"Unlock failed: bad password"}"#)
        let r = try await client.vaultUnlock(masterPassword: "pw")
        #expect(R4Stub.last?.0.url?.path == "/api/vault/unlock")
        #expect(R4Stub.lastJSON["master_password"] as? String == "pw")
        #expect(r.ok == false && r.error == "Unlock failed: bad password")
        R4Stub.reply(#"{"ok":true,"already":true}"#)
        let l = try await client.vaultLogin(email: "a@b.c", masterPassword: "pw")
        #expect(R4Stub.lastJSON["email"] as? String == "a@b.c" && l.already == true)
        R4Stub.reply(#"{"ok":true}"#)
        _ = try await client.saveVaultConfig(serverURL: "https://v", email: "e")
        #expect(R4Stub.lastJSON["server_url"] as? String == "https://v")
    }

    @Test func builtinSkills() async throws {
        R4Stub.reply(#"{"builtin":[{"name":"bash","description":"Run shell","is_overridden":true}],"count":1}"#)
        let list = try await client.builtinSkills()
        #expect(list.first?.name == "bash" && list.first?.isOverridden == true)
        R4Stub.reply(#"{"name":"bash","text":"custom","default":"shipped","is_overridden":true}"#)
        let d = try await client.builtinSkill("bash")
        #expect(d.text == "custom" && d.default == "shipped")
        R4Stub.reply(#"{"ok":true,"name":"bash","is_overridden":true}"#)
        try await client.overrideBuiltinSkill("bash", text: "new text")
        #expect(R4Stub.last?.0.httpMethod == "PUT" && R4Stub.lastJSON["text"] as? String == "new text")
        R4Stub.reply(#"{"ok":true}"#)
        try await client.revertBuiltinSkill("bash")
        #expect(R4Stub.last?.0.httpMethod == "DELETE" && R4Stub.last?.0.url?.path == "/api/skills/builtin/bash")
    }

    @Test func memoryTransfer() async throws {
        R4Stub.reply(#"{"id":"abc","token":"tok","expires_in":1200}"#)
        let t = try await client.startMemoryTransfer()
        #expect(R4Stub.last?.0.httpMethod == "POST" && t.id == "abc" && t.expiresIn == 1200)
        #expect(client.memoryTransferReceiveURL("abc").absoluteString == "http://odysseus.test/api/memory/transfers/abc/receive")
        R4Stub.reply(#"{"status":"pending"}"#)
        #expect(try await client.pollMemoryTransfer("abc").received == false)
        R4Stub.reply(#"{"status":"received","suggestions":[{"text":"Likes tea","category":"preference"},"Lives in Oslo"],"filename":"AI memory transfer"}"#)
        let r = try await client.pollMemoryTransfer("abc")
        #expect(r.received && r.suggestions == [MemorySuggestion(text: "Likes tea", category: "preference"), MemorySuggestion(text: "Lives in Oslo")])
        R4Stub.reply(#"{"detail":"Memory transfer expired or cancelled. Copy a new prompt."}"#, status: 404)
        await #expect(throws: OdysseusError.self) { try await client.pollMemoryTransfer("abc") }
    }

    @Test func customFontsKeepFamilyNames() async throws {
        R4Stub.reply(#"{"fonts":{"My_Font Bold":[{"file":"My_Font-Bold.ttf","url":"/static/fonts/custom/My_Font-Bold.ttf","format":"ttf"}]}}"#)
        let fonts = try await client.customFonts()
        #expect(fonts.keys.first == "My_Font Bold")
        #expect(fonts["My_Font Bold"]?.first?.url == "/static/fonts/custom/My_Font-Bold.ttf")
    }

    @Test func customFontRoundTripsThroughTheTheme() throws {
        let json = ##"{"name":"custom","colors":{"bg":"#000000","fg":"#ffffff","panel":"#111111","border":"#222222","red":"#ff0000"},"font":"Recursive"}"##
        let t = try JSONDecoder().decode(SavedTheme.self, from: Data(json.utf8))
        #expect(t.options.customFont == "Recursive" && t.options.font == .mono)
        let back = try #require(JSONSerialization.jsonObject(with: JSONEncoder().encode(t)) as? [String: Any])
        #expect(back["font"] as? String == "Recursive")
        var builtIn = t
        builtIn.options.customFont = nil
        builtIn.options.font = .serif
        let b = try #require(JSONSerialization.jsonObject(with: JSONEncoder().encode(builtIn)) as? [String: Any])
        #expect(b["font"] as? String == "serif")
    }

    @Test func sessionsCarryDocumentAndImageFlags() throws {
        let decoder = JSONDecoder()
        decoder.keyDecodingStrategy = .convertFromSnakeCase
        let s = try decoder.decode(SessionSummary.self, from: Data(#"{"id":"s","has_documents":true,"has_images":false,"mode":"agent"}"#.utf8))
        #expect(s.hasDocuments == true && s.hasImages == false && s.mode == "agent")
    }
}
