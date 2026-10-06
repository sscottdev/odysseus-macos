import Sparkle
import SwiftUI

/// Sparkle updates for the bundled app. The feed URL and EdDSA public key are
/// `SUFeedURL` / `SUPublicEDKey` in Info.plist, filled in by build-app.sh from
/// SPARKLE_FEED_URL / SPARKLE_PUBLIC_KEY (see scripts/macos/appcast.sh). When
/// they're still placeholders, or the app isn't running from a .app (swift
/// run), the updater never starts and the menu item stays disabled.
///
/// Automatic checks follow the user's choice: with SUEnableAutomaticChecks
/// unset, Sparkle asks on the second launch and remembers the answer.
///
/// Installing quits through NSApp.terminate, so AppDelegate's
/// applicationShouldTerminate still stops the backend before the relaunch.
@MainActor
final class Updater: ObservableObject {
    static let shared = Updater()

    @Published private(set) var canCheck = false
    private let controller: SPUStandardUpdaterController?

    private init() {
        guard Self.isConfigured(Bundle.main.infoDictionary ?? [:], bundlePath: Bundle.main.bundlePath) else {
            controller = nil
            return
        }
        let controller = SPUStandardUpdaterController(startingUpdater: true, updaterDelegate: nil, userDriverDelegate: nil)
        self.controller = controller
        controller.updater.publisher(for: \.canCheckForUpdates).assign(to: &$canCheck)
    }

    func checkForUpdates() { controller?.checkForUpdates(nil) }

    nonisolated static func isConfigured(_ info: [String: Any], bundlePath: String) -> Bool {
        let real = { (key: String) in
            (info[key] as? String).map { !$0.isEmpty && !$0.hasPrefix("__") } ?? false
        }
        return bundlePath.hasSuffix(".app") && real("SUFeedURL") && real("SUPublicEDKey")
    }
}

/// "Check for Updates…" under the app menu.
struct UpdateCommands: Commands {
    var body: some Commands {
        CommandGroup(after: .appInfo) { CheckForUpdatesButton(updater: .shared) }
    }
}

private struct CheckForUpdatesButton: View {
    @ObservedObject var updater: Updater

    var body: some View {
        Button("Check for Updates…") { updater.checkForUpdates() }
            .disabled(!updater.canCheck)
    }
}
