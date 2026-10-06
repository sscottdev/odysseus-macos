/// One dispatched Server-Sent Event.
public struct SSEMessage: Sendable, Equatable {
    /// The `event:` field, or nil for the default ("message") type.
    public var event: String?
    public var data: String

    public init(event: String? = nil, data: String) {
        self.event = event
        self.data = data
    }
}

/// Incremental SSE parser (WHATWG HTML §9.2.6). Feed bytes as they arrive.
/// Handles LF / CRLF / CR line endings, comments, multi-line `data:`, and
/// chunk boundaries anywhere (including inside a UTF-8 sequence).
/// ponytail: `id:` and `retry:` are ignored; add when we do Last-Event-ID reconnects.
public struct SSEParser: Sendable {
    private var line: [UInt8] = []
    private var lastWasCR = false
    private var event: String?
    private var data = ""
    private var hasData = false

    public init() {}

    public mutating func feed(_ bytes: some Sequence<UInt8>) -> [SSEMessage] {
        bytes.compactMap { feed($0) }
    }

    public mutating func feed(_ byte: UInt8) -> SSEMessage? {
        switch byte {
        case UInt8(ascii: "\n") where lastWasCR:
            lastWasCR = false
            return nil
        case UInt8(ascii: "\n"), UInt8(ascii: "\r"):
            lastWasCR = byte == UInt8(ascii: "\r")
            let text = String(decoding: line, as: UTF8.self)
            line.removeAll(keepingCapacity: true)
            return processLine(text)
        default:
            lastWasCR = false
            line.append(byte)
            return nil
        }
    }

    private mutating func processLine(_ text: String) -> SSEMessage? {
        if text.isEmpty {
            defer { event = nil; data = ""; hasData = false }
            guard hasData else { return nil }
            return SSEMessage(event: event, data: data)
        }
        if text.hasPrefix(":") { return nil }  // comment / keepalive

        let field: Substring
        var value: Substring
        if let colon = text.firstIndex(of: ":") {
            field = text[..<colon]
            value = text[text.index(after: colon)...]
            if value.hasPrefix(" ") { value = value.dropFirst() }
        } else {
            field = Substring(text)
            value = ""
        }
        switch field {
        case "event": event = String(value)
        case "data":
            if hasData { data += "\n" }
            data += value
            hasData = true
        default: break
        }
        return nil
    }
}
