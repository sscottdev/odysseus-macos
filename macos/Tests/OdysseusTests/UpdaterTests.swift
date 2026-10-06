import Testing
@testable import Odysseus

@Test func updaterStartsOnlyInAConfiguredBundle() {
    let real: [String: Any] = ["SUFeedURL": "https://example.com/appcast.xml", "SUPublicEDKey": "pfIShU4dEXqPd5ObYNfDBiQWcXozk7estwzTnF9BamQ="]
    #expect(Updater.isConfigured(real, bundlePath: "/Applications/Odysseus.app"))
    #expect(!Updater.isConfigured(real, bundlePath: "/src/macos/.build/debug"))
    let placeholder: [String: Any] = ["SUFeedURL": "__SPARKLE_FEED_URL__", "SUPublicEDKey": "__SPARKLE_PUBLIC_KEY__"]
    #expect(!Updater.isConfigured(placeholder, bundlePath: "/Applications/Odysseus.app"))
    #expect(!Updater.isConfigured([:], bundlePath: "/Applications/Odysseus.app"))
}
