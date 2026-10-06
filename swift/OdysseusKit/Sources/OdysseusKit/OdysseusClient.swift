import Foundation

public enum OdysseusError: Error, Sendable, Equatable {
    case unauthorized
    case http(status: Int, body: String)
    case decoding(String)
}

public enum ChatMode: String, Sendable { case chat, agent }

/// Answer to an `.approvalRequired` card (src/tool_approval_scopes.py:16-18).
public struct ToolApproval: Sendable {
    public enum Decision: String, Sendable {
        case approve           // allow for this chat session
        case approveTask = "approve_task"
        case deny
    }
    public var id: String
    public var decision: Decision
    public init(id: String, decision: Decision) { self.id = id; self.decision = decision }
}

/// HTTP client for the Odysseus FastAPI backend. Auth is the httponly
/// `odysseus_session` cookie, kept by the URLSession's cookie storage
/// (`HTTPCookieStorage.shared` with the default configuration, so it persists).
public final class OdysseusClient: Sendable {
    public typealias ChatStream = (runID: String?, events: AsyncThrowingStream<ChatEvent, Error>)

    public let baseURL: URL
    let session: URLSession

    public init(baseURL: URL, configuration: URLSessionConfiguration = .default) {
        self.baseURL = baseURL
        self.session = URLSession(configuration: configuration)
    }

    // MARK: Health & auth

    public func health() async throws -> Health {
        try await get("api/health")
    }

    /// Auth-exempt in the working tree (app.py:286); on HEAD it still needs a session.
    public func ready() async throws -> Readiness {
        let (data, status) = try await raw(request("api/ready"))
        guard status == 200 || status == 503 else { throw Self.error(status, data) }
        return try decode(data)
    }

    public func authStatus() async throws -> AuthStatus {
        try await get("api/auth/status")
    }

    /// Creates the first admin account. Only works while `authStatus().configured`
    /// is false (routes/auth_routes.py:127); bad input throws `.http(400, …)`.
    public func setup(username: String, password: String) async throws {
        struct Body: Encodable { var username, password: String }
        struct Reply: Decodable { var ok: Bool }
        var req = request("api/auth/setup", method: "POST")
        req.setValue("application/json", forHTTPHeaderField: "Content-Type")
        req.httpBody = try JSONEncoder().encode(Body(username: username, password: password))
        let _: Reply = try await send(req)
    }

    /// Wrong password or TOTP code throws `.unauthorized`.
    public func login(username: String, password: String, totp: String? = nil) async throws -> LoginResult {
        struct Body: Encodable { var username, password: String; var remember = true; var totpCode: String? }
        struct Reply: Decodable { var ok: Bool; var requiresTotp: Bool?; var username: String? }
        let encoder = JSONEncoder()
        encoder.keyEncodingStrategy = .convertToSnakeCase
        var req = request("api/auth/login", method: "POST")
        req.setValue("application/json", forHTTPHeaderField: "Content-Type")
        req.httpBody = try encoder.encode(Body(username: username, password: password, totpCode: totp))
        let reply: Reply = try await send(req)
        if reply.requiresTotp == true { return .totpRequired }
        return .loggedIn(username: reply.username ?? username)
    }

    // MARK: Sessions & models

    public func sessions() async throws -> [SessionSummary] {
        try await get("api/sessions")
    }

    /// Prefer `endpointID` (from `models()`); non-admins get 403 for a raw `endpointURL`.
    /// An empty `model` makes the server pick the endpoint's first chat model.
    public func createSession(name: String = "", endpointID: String? = nil, model: String? = nil,
                              endpointURL: String? = nil) async throws -> SessionSummary {
        var fields = [("name", name)]
        if let endpointID { fields.append(("endpoint_id", endpointID)) }
        if let model { fields.append(("model", model)) }
        if let endpointURL { fields.append(("endpoint_url", endpointURL)) }
        return try await send(request("api/session", method: "POST", form: fields))
    }

    public func renameSession(id: String, name: String) async throws {
        _ = try await raw(request("api/session/\(id)", method: "PATCH", form: [("name", name)]), check: true)
    }

    /// Starred sessions return 403.
    public func deleteSession(id: String) async throws {
        _ = try await raw(request("api/session/\(id)", method: "DELETE"), check: true)
    }

    /// Without `limit` the server returns the whole history; `limit` is clamped to 1...100,
    /// and a nil `offset` with a limit means "the last page".
    public func history(sessionID: String, limit: Int? = nil, offset: Int? = nil) async throws -> History {
        var query: [URLQueryItem] = []
        if let limit { query.append(URLQueryItem(name: "limit", value: String(limit))) }
        if let offset { query.append(URLQueryItem(name: "offset", value: String(offset))) }
        return try await send(request("api/history/\(sessionID)", query: query))
    }

    public func models() async throws -> [ModelEndpoint] {
        struct Reply: Decodable { var items: [ModelEndpoint] }
        let reply: Reply = try await get("api/models")
        return reply.items
    }

    // MARK: Chat

    /// Starts a turn. The run is detached server-side: dropping the stream does not stop it;
    /// call `stop(sessionID:runID:)`. To answer an `.approvalRequired` card, pass `approval`
    /// (message may be empty).
    public func chatStream(sessionID: String, message: String, mode: ChatMode = .chat,
                           webSearch: Bool = false, attachments: [String] = [],
                           approval: ToolApproval? = nil) async throws -> ChatStream {
        var fields = [("message", message), ("session", sessionID), ("mode", mode.rawValue)]
        // Mirrors static/js/chat.js:1902-1909: chat mode pre-searches via use_web,
        // agent mode gates the web tool via allow_web_search.
        if mode == .agent {
            fields.append(("allow_web_search", webSearch ? "true" : "false"))
        } else if webSearch {
            fields.append(("use_web", "true"))
        }
        if !attachments.isEmpty, let json = try? JSONEncoder().encode(attachments) {
            fields.append(("attachments", String(decoding: json, as: UTF8.self)))
        }
        if let approval {
            fields.append(("tool_approval_id", approval.id))
            fields.append(("tool_approval_decision", approval.decision.rawValue))
        }
        return try await chatEvents(request("api/chat_stream", method: "POST", form: fields))
    }

    /// Replays the active run from its start, then streams live. 404 when no run is active.
    public func resume(sessionID: String) async throws -> ChatStream {
        try await chatEvents(request("api/chat/resume/\(sessionID)"))
    }

    /// The server only stops the run whose id matches (fails closed otherwise), so `runID` is required.
    @discardableResult
    public func stop(sessionID: String, runID: String) async throws -> Bool {
        struct Reply: Decodable { var stopped: Bool }
        var req = request("api/chat/stop/\(sessionID)", method: "POST")
        req.setValue(runID, forHTTPHeaderField: "X-Odysseus-Run-Id")
        let reply: Reply = try await send(req)
        return reply.stopped
    }

    /// True while a run is in flight for the session (then `resume` to reattach).
    public func isStreaming(sessionID: String) async throws -> Bool {
        let (data, status) = try await raw(request("api/chat/stream_status/\(sessionID)"))
        if status == 404 { return false }
        guard (200..<300).contains(status) else { throw Self.error(status, data) }
        return true
    }

    private func chatEvents(_ req: URLRequest) async throws -> ChatStream {
        let (response, stream) = try await sse(req) { ChatEvent($0) }
        return (response.value(forHTTPHeaderField: "X-Odysseus-Run-Id"), stream)
    }

    // MARK: Plumbing

    func request(_ path: String, method: String = "GET", query: [URLQueryItem] = [],
                 form: [(String, String)]? = nil) -> URLRequest {
        var url = baseURL.appending(path: path)
        if !query.isEmpty { url.append(queryItems: query) }
        var req = URLRequest(url: url)
        req.httpMethod = method
        if let form {
            req.setValue("application/x-www-form-urlencoded", forHTTPHeaderField: "Content-Type")
            req.httpBody = Data(form.map { "\(Self.formEscape($0))=\(Self.formEscape($1))" }
                .joined(separator: "&").utf8)
        }
        return req
    }

    private static let formSafe = CharacterSet(
        charactersIn: "ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789-._~")

    static func formEscape(_ s: String) -> String {
        s.addingPercentEncoding(withAllowedCharacters: formSafe) ?? ""
    }

    func get<T: Decodable>(_ path: String) async throws -> T {
        try await send(request(path))
    }

    func send<T: Decodable>(_ req: URLRequest) async throws -> T {
        try decode(try await raw(req, check: true).0)
    }

    func raw(_ req: URLRequest, check: Bool = false) async throws -> (Data, Int) {
        let (data, response) = try await session.data(for: req)
        let status = (response as? HTTPURLResponse)?.statusCode ?? 0
        if check, !(200..<300).contains(status) { throw Self.error(status, data) }
        return (data, status)
    }

    func decode<T: Decodable>(_ data: Data) throws -> T {
        let decoder = JSONDecoder()
        decoder.keyDecodingStrategy = .convertFromSnakeCase
        do { return try decoder.decode(T.self, from: data) }
        catch { throw OdysseusError.decoding(String(describing: error)) }
    }

    static func error(_ status: Int, _ data: Data) -> OdysseusError {
        status == 401 ? .unauthorized : .http(status: status, body: String(decoding: data, as: UTF8.self))
    }

    /// Opens an SSE request and maps each message; `transform` returning nil drops it.
    func sse<T: Sendable>(_ req: URLRequest, _ transform: @escaping @Sendable (SSEMessage) -> T?)
        async throws -> (HTTPURLResponse, AsyncThrowingStream<T, Error>)
    {
        var req = req
        req.setValue("text/event-stream", forHTTPHeaderField: "Accept")
        let (bytes, response) = try await session.bytes(for: req)
        let http = response as? HTTPURLResponse
        let status = http?.statusCode ?? 0
        guard let http, (200..<300).contains(status) else {
            var body = Data()
            for try await byte in bytes { body.append(byte) }
            throw Self.error(status, body)
        }
        let (stream, continuation) = AsyncThrowingStream.makeStream(of: T.self)
        let task = Task {
            var parser = SSEParser()
            do {
                for try await byte in bytes {
                    if let message = parser.feed(byte), let value = transform(message) {
                        continuation.yield(value)
                    }
                }
                continuation.finish()
            } catch {
                continuation.finish(throwing: error)
            }
        }
        continuation.onTermination = { _ in task.cancel() }
        return (http, stream)
    }
}
