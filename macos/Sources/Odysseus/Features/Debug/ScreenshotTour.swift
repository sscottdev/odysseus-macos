import AppKit
import SwiftUI

/// With ODYSSEUS_TOUR_DIR=<dir>: once signed in, shows every `Feature` in the dark
/// and light themes, renders the main window to `<dir>/<feature>-<theme>.png`,
/// writes `<dir>/index.html` (a contact sheet for the reviewer), restores the
/// theme and quits. Driven by scripts/macos/screenshot-tour.sh. Inert otherwise.
struct ScreenshotTour: ViewModifier {
    @Environment(ThemeStore.self) private var theme
    let model: AppModel

    static let dir = ProcessInfo.processInfo.environment["ODYSSEUS_TOUR_DIR"].map { URL(filePath: $0) }
    static let themes = ["dark", "light"]

    func body(content: Content) -> some View {
        content.task(id: model.phase) {
            guard model.phase == .ready, let dir = Self.dir else { return }
            await run(into: dir)
        }
    }

    private func run(into dir: URL) async {
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let original = theme.saved
        try? await Task.sleep(for: .seconds(2))  // let the first theme sync land
        for name in Self.themes {
            theme.select(name)
            for feature in Feature.allCases {
                model.feature = feature
                // ponytail: fixed settle time; screens have no shared "loaded" signal.
                try? await Task.sleep(for: .seconds(3))
                Self.capture(to: dir.appending(path: "\(feature.rawValue)-\(name).png"))
            }
        }
        theme.set(original)
        model.feature = .chat
        try? Self.contactSheet().write(to: dir.appending(path: "index.html"), atomically: true, encoding: .utf8)
        try? await Task.sleep(for: .seconds(1))  // let the theme restore reach the server
        NSApp.terminate(nil)
    }

    /// The largest visible window is the main one (a bare SwiftPM run also opens a small helper window).
    private static func capture(to url: URL) {
        guard let view = NSApp.windows.filter(\.isVisible)
            .max(by: { $0.frame.width * $0.frame.height < $1.frame.width * $1.frame.height })?.contentView,
            let rep = view.bitmapImageRepForCachingDisplay(in: view.bounds) else { return }
        view.cacheDisplay(in: view.bounds, to: rep)
        try? rep.representation(using: .png, properties: [:])?.write(to: url)
    }

    static func contactSheet() -> String {
        let rows = Feature.allCases.map { f in
            "<tr><th>\(f.title)</th>" + themes.map { "<td><a href=\"\(f.rawValue)-\($0).png\"><img src=\"\(f.rawValue)-\($0).png\"></a></td>" }.joined() + "</tr>"
        }.joined(separator: "\n")
        return """
        <!doctype html><meta charset="utf-8"><title>Odysseus screenshot tour</title>
        <style>body{font:13px -apple-system,sans-serif;background:#222;color:#ddd;margin:16px}
        th{text-align:left;padding-right:12px;vertical-align:top}td{padding:4px}img{width:560px;border:1px solid #555}</style>
        <h1>Odysseus screenshot tour</h1>
        <table><tr><th></th>\(themes.map { "<th>\($0)</th>" }.joined())</tr>
        \(rows)
        </table>
        """
    }
}
