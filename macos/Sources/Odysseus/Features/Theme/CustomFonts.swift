import CoreText
import Foundation
import Observation
import OdysseusKit

/// Custom font families from the server's static/fonts/custom/ (theme.js:358-389): downloaded,
/// registered for this process with CoreText, and offered in Theme → Font.
@MainActor @Observable
final class CustomFonts {
    static let shared = CustomFonts()

    /// Server family name (what the theme stores) → the family CoreText registered.
    private(set) var families: [String: String] = [:]

    func load(_ client: OdysseusClient) async {
        guard let listing = try? await client.customFonts() else { return }
        let dir = FileManager.default.temporaryDirectory.appending(path: "odysseus-custom-fonts")
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        var found: [String: String] = [:]
        for (family, files) in listing {
            for f in files {
                let local = dir.appending(path: f.file)
                if !FileManager.default.fileExists(atPath: local.path) {
                    guard let data = try? await client.data(f.url) else { continue }
                    try? data.write(to: local)
                }
                CTFontManagerRegisterFontsForURL(local as CFURL, .process, nil)  // already registered → harmless error
                if found[family] == nil, let name = Self.familyName(local) { found[family] = name }
            }
        }
        families = found
    }

    nonisolated static func familyName(_ url: URL) -> String? {
        guard let descriptors = CTFontManagerCreateFontDescriptorsFromURL(url as CFURL) as? [CTFontDescriptor],
              let first = descriptors.first else { return nil }
        return CTFontDescriptorCopyAttribute(first, kCTFontFamilyNameAttribute) as? String
    }
}
