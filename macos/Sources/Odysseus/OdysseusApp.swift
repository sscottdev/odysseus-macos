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
            CommandGroup(replacing: .newItem) {
                Button("New Chat") { delegate.model.newChat() }.keyboardShortcut("n")
            }
            UpdateCommands()
        }
    }
}

@MainActor
final class AppDelegate: NSObject, NSApplicationDelegate {
    let supervisor = BackendSupervisor()
    let model = AppModel()
    private var sigterm: DispatchSourceSignal?

    func applicationDidFinishLaunching(_ notification: Notification) {
        // A bare SIGTERM would kill us and orphan the server; route it through a
        // normal quit instead. terminate: must not run inside this main-queue
        // block: its .terminateLater wait needs the main queue free for stop().
        signal(SIGTERM, SIG_IGN)
        let source = DispatchSource.makeSignalSource(signal: SIGTERM, queue: .main)
        source.setEventHandler { RunLoop.main.perform { MainActor.assumeIsolated { NSApp.terminate(nil) } } }
        source.resume()
        sigterm = source
        Task { await supervisor.start() }
    }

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
