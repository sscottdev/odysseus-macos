import Testing
@testable import OdysseusKit

@Suite struct SSEParserTests {
    private func parse(_ chunks: [String]) -> [SSEMessage] {
        var parser = SSEParser()
        return chunks.flatMap { parser.feed(Array($0.utf8)) }
    }

    @Test func basicFrames() {
        #expect(parse(["data: {\"delta\":\"hi\"}\n\ndata: [DONE]\n\n"]) == [
            SSEMessage(data: "{\"delta\":\"hi\"}"),
            SSEMessage(data: "[DONE]"),
        ])
    }

    @Test func splitAcrossChunksAnywhere() {
        let whole = "event: error\ndata: {\"error\":\"x\",\"status\":503}\n\ndata: ok\n\n"
        let expected = parse([whole])
        let bytes = Array(whole.utf8)
        for cut in 1..<bytes.count {
            var parser = SSEParser()
            let got = parser.feed(bytes[..<cut]) + parser.feed(bytes[cut...])
            #expect(got == expected, "cut at \(cut)")
        }
        #expect(expected == [SSEMessage(event: "error", data: "{\"error\":\"x\",\"status\":503}"), SSEMessage(data: "ok")])
    }

    @Test func multibyteUTF8SplitMidCharacter() {
        let bytes = Array("data: héllo 👋\n\n".utf8)
        var parser = SSEParser()
        let got = parser.feed(bytes[..<9]) + parser.feed(bytes[9...])
        #expect(got == [SSEMessage(data: "héllo 👋")])
    }

    @Test func multiLineData() {
        #expect(parse(["data: a\ndata:b\ndata\n\n"]) == [SSEMessage(data: "a\nb\n")])
    }

    @Test func commentsAndHeartbeatsIgnored() {
        // agent_runs.py:259 emits ": heartbeat N\n\n"; src/event_bus.py:160 emits ": ping".
        #expect(parse([": heartbeat 1\n\n: ping\n\ndata: x\n\n"]) == [SSEMessage(data: "x")])
    }

    @Test func crlfAndBareCR() {
        #expect(parse(["data: a\r\n\r\ndata: b\r\rdata: c\r", "\n\r\n"]) == [
            SSEMessage(data: "a"), SSEMessage(data: "b"), SSEMessage(data: "c"),
        ])
    }

    @Test func eventTypeResetsAfterDispatch() {
        #expect(parse(["event: error\ndata: 1\n\ndata: 2\n\n"]) == [
            SSEMessage(event: "error", data: "1"), SSEMessage(data: "2"),
        ])
    }

    @Test func eventWithoutDataIsNotDispatched() {
        #expect(parse(["event: error\n\ndata: x\n\n"]) == [SSEMessage(data: "x")])
    }

    @Test func unterminatedTrailingEventIsHeld() {
        #expect(parse(["data: partial\n"]).isEmpty)
    }
}
