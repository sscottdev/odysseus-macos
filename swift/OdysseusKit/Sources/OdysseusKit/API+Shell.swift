import Foundation

// App-wide calls the shell makes at launch: the default chat model, the foreground
// activity heartbeat. (The badge inputs reuse the area APIs.)

/// GET /api/default-chat (routes/model_routes.py:2412): the caller's default endpoint + model.
public struct DefaultChat: Decodable, Sendable, Equatable {
    public var endpointId: String?
    public var endpointUrl: String?
    public var model: String?

    public init(endpointId: String?, endpointUrl: String?, model: String?) {
        (self.endpointId, self.endpointUrl, self.model) = (endpointId, endpointUrl, model)
    }
}

extension OdysseusClient {
    public func defaultChat() async throws -> DefaultChat { try await getJSON("api/default-chat") }

    /// app.js `initForegroundActivityHeartbeat`: tells the server a person is here, so
    /// background tasks yield to foreground chat.
    public func activityHeartbeat() async throws {
        let _: Ignored = try await sendJSON("api/activity/heartbeat", body: [String: String]())
    }
}
