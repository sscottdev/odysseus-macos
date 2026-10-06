import Foundation

/// One frame from `GET /api/events`. Types aren't final, so it stays generic.
public struct ServerEvent: Sendable, Equatable {
    public var type: String
    public var payload: JSONValue

    public init(type: String, payload: JSONValue) {
        self.type = type
        self.payload = payload
    }
}

extension OdysseusClient {
    /// Server-wide event feed. Expects `data: {"type": "...", ...}` frames; `: ping` comments are skipped.
    /// ponytail: no auto-reconnect; the caller re-calls on end/error until the endpoint settles.
    public func events() async throws -> AsyncThrowingStream<ServerEvent, Error> {
        try await sse(request("api/events")) { message in
            let payload = (try? JSONDecoder().decode(JSONValue.self, from: Data(message.data.utf8)))
                ?? .string(message.data)
            return ServerEvent(type: payload["type"]?.stringValue ?? message.event ?? "message", payload: payload)
        }.1
    }
}
