import Foundation
import OdysseusKit
import Testing
@testable import Odysseus

@MainActor
struct CookbookSettingsTests {
    private func servers(_ json: String) throws -> [JSONValue] {
        try JSONDecoder().decode([JSONValue].self, from: Data(json.utf8))
    }

    @Test func entriesSeedLocalFoldLegacyDirAndDropStaleDownloadTarget() throws {
        let raw = try servers(#"""
        [{"name":"Box","host":"me@10.0.0.2","port":2222,"env":"venv","envPath":"~/venv","modelDir":"/data/models",
          "downloadDir":"/gone","platform":"linux"},
         {"host":"me@10.0.0.2","name":"dup"}]
        """#)
        let e = CookbookSettingsModel.entries(from: raw, hostPlatform: "darwin")
        #expect(e.count == 3)
        #expect(e[0].local && e[0].platform == "darwin")
        #expect(e[1].port == "2222" && e[1].modelDirs == ["~/.cache/huggingface/hub", "/data/models"])
        #expect(e[1].downloadDir == "")
    }

    @Test func jsonMatchesTheWebServerShape() throws {
        var s = CookbookServerEntry(name: "Box", host: " me@h ", port: "22", env: "conda", envPath: "base")
        s.modelDirs.append("/data/m")
        s.downloadDir = "/data/m"
        let j = try #require(CookbookSettingsModel.json(s))
        #expect(j["host"]?.stringValue == "me@h")
        #expect(j["modelDir"]?.stringValue == "/data/m" && j["downloadDir"]?.stringValue == "/data/m")
        #expect(j["modelDirs"]?.arrayValue?.count == 2)
        // A remote entry without a host isn't saved yet; Local always is, with an empty host.
        #expect(CookbookSettingsModel.json(CookbookServerEntry()) == nil)
        #expect(CookbookSettingsModel.json(CookbookServerEntry(local: true))?["host"]?.stringValue == "")
    }
}
