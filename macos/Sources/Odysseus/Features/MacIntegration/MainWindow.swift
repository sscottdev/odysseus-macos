import AppKit
import SwiftUI

/// Brings the main window forward from anywhere (notifications, menu bar, Dock, Services),
/// reopening it if it was closed. RootView hands over its `openWindow` action at launch.
@MainActor
enum MainWindow {
    static var open: OpenWindowAction?

    static var window: NSWindow? {
        NSApp.windows.first { $0.identifier?.rawValue.hasPrefix("main") == true }
    }

    static func show() {
        NSApp.activate()
        if let w = window, w.isVisible || w.isMiniaturized {
            w.makeKeyAndOrderFront(nil)
        } else {
            open?(id: "main")
        }
    }
}
