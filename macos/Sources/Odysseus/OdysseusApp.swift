import AppKit
import SwiftUI

@main
struct OdysseusApp: App {
    @NSApplicationDelegateAdaptor(AppDelegate.self) private var delegate
    @State private var theme = ThemeStore()

    init() { OdyFont.register() }

    var body: some Scene {
        Window("Odysseus", id: "main") {
            RootView(supervisor: delegate.supervisor, model: delegate.model)
                .environment(theme)
        }
        .windowStyle(.hiddenTitleBar)
        .defaultSize(width: 1200, height: 800)
        .commands {
            OdysseusCommands(model: delegate.model)
            UpdateCommands()
        }

        MenuBarExtra("Odysseus", systemImage: "sailboat") {
            MenuBarMenu(supervisor: delegate.supervisor, model: delegate.model)
        }
    }
}

@MainActor
final class AppDelegate: NSObject, NSApplicationDelegate {
    let supervisor = BackendSupervisor()
    let model = AppModel()
    private lazy var integration = MacIntegration(model: model)
    private var sigterm: DispatchSourceSignal?

    // A binary run outside a .app bundle (swift build output) launches BackgroundOnly:
    // its windows show but never become key, so no text field gets keystrokes. No
    // activate() here: a click activates a regular app, and test launches shouldn't steal focus.
    func applicationWillFinishLaunching(_ notification: Notification) {
        NSApp.setActivationPolicy(.regular)
        // No bundle means no CFBundleIconFile, so the Dock shows a generic exec icon.
        if Bundle.main.bundleURL.pathExtension != "app",
           let repo = ProcessInfo.processInfo.environment["ODYSSEUS_DEV_REPO"],
           let icon = NSImage(contentsOfFile: repo + "/macos/Resources/AppIcon.png") {
            NSApp.applicationIconImage = icon
        }
    }

    func applicationDidFinishLaunching(_ notification: Notification) {
        // A bare SIGTERM would kill us and orphan the server; route it through a
        // normal quit instead. terminate: must not run inside this main-queue
        // block: its .terminateLater wait needs the main queue free for stop().
        signal(SIGTERM, SIG_IGN)
        let source = DispatchSource.makeSignalSource(signal: SIGTERM, queue: .main)
        source.setEventHandler {
            RunLoop.main.perform {
                MainActor.assumeIsolated {
                    // An open sheet makes AppKit ignore terminate:; close them first.
                    for w in NSApp.windows { if let sheet = w.attachedSheet { w.endSheet(sheet) } }
                    NSApp.terminate(nil)
                }
            }
        }
        source.resume()
        sigterm = source
        Task { await supervisor.start() }
        QuickChatPanel.shared.model = model
        GlobalHotKey.register { QuickChatPanel.shared.toggle() }
        NSApp.servicesProvider = integration
        NSUpdateDynamicServices()
    }

    func applicationWillTerminate(_ notification: Notification) { GlobalHotKey.unregister() }

    // Dock icon click with no window open (closed with ⌘W) brings the main window back.
    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows flag: Bool) -> Bool {
        if !flag { MainWindow.show() }
        return true
    }

    func applicationDockMenu(_ sender: NSApplication) -> NSMenu? { integration.dockMenu() }

    // Keep serving (the phone companion, browser tabs) after the window closes.
    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool { false }

    func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply {
        guard supervisor.ownsProcesses else { return .terminateNow }
        Task {
            await supervisor.stop()
            sender.reply(toApplicationShouldTerminate: true)
        }
        return .terminateLater
    }
}
