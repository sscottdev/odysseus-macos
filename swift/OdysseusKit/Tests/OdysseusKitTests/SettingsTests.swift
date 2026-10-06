import Foundation
import Synchronization
import Testing
@testable import OdysseusKit

/// Own stub (not StubProtocol) so this suite can run beside ClientTests without sharing state.
final class SettingsStub: URLProtocol {
    struct Captured: Sendable { var request: URLRequest; var body: Data }
    static let state = Mutex<(status: Int, headers: [String: String], body: Data, captured: [Captured])>((200, [:], Data(), []))

    static func reply(_ json: String, status: Int = 200, headers: [String: String] = [:]) {
        state.withLock { $0 = (status, headers, Data(json.utf8), []) }
    }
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
        let captured = Captured(request: request, body: body)
        let (status, headers, data) = Self.state.withLock { s in
            s.captured.append(captured)
            return (s.status, s.headers, s.body)
        }
        let response = HTTPURLResponse(url: request.url!, statusCode: status, httpVersion: "HTTP/1.1", headerFields: headers)!
        client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
        client?.urlProtocol(self, didLoad: data)
        client?.urlProtocolDidFinishLoading(self)
    }
}

@Suite(.serialized) struct SettingsTests {
    let client: OdysseusClient = {
        let config = URLSessionConfiguration.ephemeral
        config.protocolClasses = [SettingsStub.self]
        return OdysseusClient(baseURL: URL(string: "http://odysseus.test:7860")!, configuration: config)
    }()

    private func json(_ c: SettingsStub.Captured?) throws -> [String: Any] {
        try #require(JSONSerialization.jsonObject(with: c?.body ?? Data()) as? [String: Any])
    }

    private func form(_ c: SettingsStub.Captured?) -> [String: String] {
        var out: [String: String] = [:]
        for pair in String(decoding: c?.body ?? Data(), as: UTF8.self).split(separator: "&") {
            let kv = pair.split(separator: "=", maxSplits: 1).map { String($0).removingPercentEncoding! }
            out[kv[0]] = kv.count > 1 ? kv[1] : ""
        }
        return out
    }

    @Test func settingsKeepSnakeCaseKeys() async throws {
        SettingsStub.reply(#"{"default_model":"qwen3","search_result_count":5,"utility_model_fallbacks":[{"endpoint_id":"e1","model":"m"}]}"#)
        let s = try await client.updateSettings(["default_model": .string("qwen3"), "search_fallback_chain": .array([.string("brave")])])
        let req = try #require(SettingsStub.last)
        #expect(req.request.httpMethod == "POST")
        #expect(req.request.url?.path == "/api/auth/settings")
        let body = try json(req)
        #expect(body["default_model"] as? String == "qwen3")
        #expect(body["search_fallback_chain"] as? [String] == ["brave"])
        #expect(s["default_model"]?.stringValue == "qwen3")
        #expect(s["search_result_count"]?.intValue == 5)
        #expect(s["utility_model_fallbacks"]?.arrayValue?.first?["endpoint_id"]?.stringValue == "e1")
    }

    @Test func addEndpointSendsForm() async throws {
        SettingsStub.reply(#"{"id":"ep1","name":"Apfel","models":["apple-on-device"],"online":true,"status":"online"}"#)
        let r = try await client.addEndpoint(NewEndpoint(baseURL: "http://127.0.0.1:11435/v1", apiKey: "",
                                                         endpointKind: "local", modelRefreshMode: "auto", modelType: "llm"))
        let req = try #require(SettingsStub.last)
        #expect(req.request.url?.path == "/api/model-endpoints")
        let f = form(req)
        #expect(f["base_url"] == "http://127.0.0.1:11435/v1")
        #expect(f["endpoint_kind"] == "local")
        #expect(f["model_refresh_mode"] == "auto")
        #expect(f["skip_probe"] == "false")
        #expect(f["api_key"] == nil)
        #expect(r.id == "ep1" && r.models == ["apple-on-device"] && r.online == true)
    }

    @Test func decodesEndpointList() async throws {
        SettingsStub.reply(#"""
        [{"id":"a","name":"Apfel","base_url":"http://127.0.0.1:11435/v1","has_key":false,"api_key_fingerprint":null,
          "is_enabled":true,"models":["m1"],"model_count":2,"picker_requires_pinning":false,"pinned_models":[],
          "hidden_count":1,"online":true,"status":"online","ping_error":null,"model_type":"llm","supports_tools":null,
          "endpoint_kind":"local","category":"local","model_refresh_mode":"auto","model_refresh_interval":null,"model_refresh_timeout":null}]
        """#)
        let eps = try await client.modelEndpoints()
        #expect(eps.first?.baseUrl == "http://127.0.0.1:11435/v1")
        #expect(eps.first?.modelCount == 2 && eps.first?.hiddenCount == 1 && eps.first?.category == "local")
    }

    @Test func endpointModelsReadsRefreshHeaders() async throws {
        SettingsStub.reply(#"[{"id":"org/m","display":"m","is_hidden":false,"is_pinned":true,"picker_requires_pinning":true}]"#,
                           headers: ["X-Model-Refresh-Status": "failed", "X-Model-Refresh-Warning": "kept cached"])
        let r = try await client.endpointModels(id: "e1", refresh: true, timeout: 20)
        let url = try #require(SettingsStub.last?.request.url)
        #expect(url.path == "/api/model-endpoints/e1/models")
        #expect(url.query?.contains("refresh=true") == true && url.query?.contains("refresh_timeout=20") == true)
        #expect(r.failed && r.warning == "kept cached" && r.models.first?.isPinned == true)
    }

    @Test func createTokenAndScopes() async throws {
        SettingsStub.reply(#"{"id":"t1","name":"Codex Agent","owner":null,"token":"ody_abc","token_prefix":"ody_abc","scopes":["chat"]}"#)
        let t = try await client.createAPIToken(name: "Codex Agent", scopes: ["chat"])
        #expect(form(SettingsStub.last) == ["name": "Codex Agent", "scopes": "chat"])
        #expect(t.token == "ody_abc")

        SettingsStub.reply(#"{"id":"t1","scopes":["chat","todos:read"]}"#)
        try await client.updateAPIToken(id: "t1", scopes: ["chat", "todos:read"])
        let req = try #require(SettingsStub.last)
        #expect(req.request.httpMethod == "PATCH")
        #expect(try json(req)["scopes"] as? [String] == ["chat", "todos:read"])
    }

    @Test func deleteUserSendsJSONBody() async throws {
        SettingsStub.reply(#"{"ok":true}"#)
        try await client.deleteUser("bob")
        let req = try #require(SettingsStub.last)
        #expect(req.request.httpMethod == "DELETE" && req.request.url?.path == "/api/auth/users")
        #expect(try json(req)["username"] as? String == "bob")
    }

    @Test func setAdminReadsSelfFlag() async throws {
        SettingsStub.reply(#"{"ok":true,"is_admin":false,"self":true}"#)
        #expect(try await client.setAdmin("me", false))
        #expect(try json(SettingsStub.last)["is_admin"] as? Bool == false)
    }

    @Test func deviceFlowStartAndPoll() async throws {
        SettingsStub.reply(#"{"poll_id":"p1","user_code":"ABCD-1234","verification_uri":"https://github.com/login/device","verification_uri_complete":"https://github.com/login/device?code=ABCD","interval":5,"expires_in":900}"#)
        let start = try await client.deviceFlowStart(.copilot)
        #expect(SettingsStub.last?.request.url?.path == "/api/copilot/device/start")
        #expect(start.authURL(for: .copilot)?.absoluteString == "https://github.com/login/device?code=ABCD")
        #expect(start.authURL(for: .chatgptSubscription)?.absoluteString == "https://github.com/login/device")

        SettingsStub.reply(#"{"status":"authorized","endpoint":{"id":"e9","models":["gpt-4.1"]}}"#)
        let poll = try await client.deviceFlowPoll(.chatgptSubscription, pollID: "p1")
        #expect(SettingsStub.last?.request.url?.path == "/api/chatgpt-subscription/device/poll")
        #expect(form(SettingsStub.last) == ["poll_id": "p1"])
        #expect(poll.status == "authorized" && poll.endpoint?.models == ["gpt-4.1"])
    }

    @Test func mcpServerFormAndDecode() async throws {
        SettingsStub.reply(#"{"id":"s1","name":"fs","connected":true,"status":"connected","tool_count":4,"error":null,"needs_oauth":false,"needs_auth":false,"auth_url":null}"#)
        let r = try await client.addMCPServer(name: "fs", transport: "stdio", command: "npx", args: #"["-y","pkg"]"#)
        let f = form(SettingsStub.last)
        #expect(f["transport"] == "stdio" && f["command"] == "npx" && f["args"] == #"["-y","pkg"]"# && f["env"] == "{}")
        #expect(f["url"] == nil)
        #expect(r.connected == true && r.toolCount == 4)
    }

    @Test func emailAccountTestDecodesHalves() async throws {
        SettingsStub.reply(#"{"ok":false,"imap":{"ok":true},"smtp":{"ok":false,"error":"auth failed"}}"#)
        let r = try await client.testEmailAccount(["account_id": .string("a1"), "imap_host": .string("imap.example.com")])
        #expect(!r.ok && r.imap?.ok == true && r.smtp?.error == "auth failed")
        #expect(try json(SettingsStub.last)["account_id"] as? String == "a1")
    }

    @Test func personalDirectoryRemovalUsesQuery() async throws {
        SettingsStub.reply(#"{"ok":true}"#)
        try await client.removePersonalDirectory("/Users/me/Docs & Notes")
        let url = try #require(SettingsStub.last?.request.url)
        #expect(url.path == "/api/personal/remove_directory")
        #expect(URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems?.first?.value == "/Users/me/Docs & Notes")
    }

    @Test func normalizesEndpointURLs() {
        #expect(EndpointURL.normalize("localhost:11434") == "http://localhost:11434/v1")
        #expect(EndpointURL.normalize("https:/api.openai.com/v1/chat/completions") == "https://api.openai.com/v1")
        #expect(EndpointURL.normalize("http://127.0.0.1:11435/v1/models/") == "http://127.0.0.1:11435/v1")
        #expect(EndpointURL.normalize("http://box:11434/api/tags") == "http://box:11434/api")
        #expect(EndpointURL.normalize("http://host:8000/v1/v1") == "http://host:8000/v1")
        #expect(EndpointURL.normalize("https://ollama.com/v1/whatever") == "https://ollama.com/api")
        #expect(EndpointURL.normalize("htps://openrouter.ai/api/v1?x=1") == "https://openrouter.ai/api/v1")
    }

    @Test func classifiesLocalHosts() {
        #expect(EndpointURL.isLocal("http://127.0.0.1:11435/v1"))
        #expect(EndpointURL.isLocal("http://192.168.1.4:8000/v1"))
        #expect(EndpointURL.isLocal("http://100.101.2.3:8000/v1"))
        #expect(EndpointURL.isLocal("http://gpubox:8000/v1"))
        #expect(!EndpointURL.isLocal("https://api.openai.com/v1"))
        #expect(!EndpointURL.isLocal("http://100.200.1.1/v1"))
    }
}
