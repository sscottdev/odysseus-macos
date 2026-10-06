import Testing
@testable import Odysseus

@MainActor struct CompanionTests {
    @Test func qrEncodesPayload() throws {
        let img = try #require(CompanionPairingView.qr(#"{"v":1,"host":"192.168.1.5","port":7000,"token":"ody_x"}"#))
        #expect(img.size.width >= 200 && img.size.width == img.size.height)
    }

    @Test func lanAddressesSkipLoopback() {
        #expect(!CompanionPairingView.lanAddresses().contains("127.0.0.1"))
    }
}
