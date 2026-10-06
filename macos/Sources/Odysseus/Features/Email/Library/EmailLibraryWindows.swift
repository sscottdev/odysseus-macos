import AppKit
import OdysseusKit
import SwiftUI

/// Extra windows for the productivity areas: a message opened "in a new tab"
/// (a native tab on the main window) or "in a new window" (web: emailLibrary.js
/// `_openEmailInNewTab`, the per-email reader modals), and a document opened from
/// an email attachment.
@MainActor
enum OdyWindows {
    private static var open: [ObjectIdentifier: Watcher] = [:]

    /// Keeps a window alive until it closes.
    private final class Watcher: NSObject, NSWindowDelegate {
        let window: NSWindow
        init(_ window: NSWindow) { self.window = window }
        func windowWillClose(_ notification: Notification) {
            MainActor.assumeIsolated { _ = OdyWindows.open.removeValue(forKey: ObjectIdentifier(window)) }
        }
    }

    static func present(_ title: String, tab: Bool, size: CGSize, theme: ThemeStore, @ViewBuilder content: () -> some View) {
        let window = NSWindow(contentRect: NSRect(origin: .zero, size: size),
                              styleMask: [.titled, .closable, .miniaturizable, .resizable], backing: .buffered, defer: false)
        window.title = title
        window.isReleasedWhenClosed = false
        window.contentViewController = NSHostingController(rootView: content().environment(theme))
        window.setContentSize(size)
        let watcher = Watcher(window)
        window.delegate = watcher
        open[ObjectIdentifier(window)] = watcher
        if tab, let main = MainWindow.window {
            main.addTabbedWindow(window, ordered: .above)
        } else {
            window.center()
        }
        window.makeKeyAndOrderFront(nil)
    }

    static func close(_ view: NSView?) { view?.window?.close() }
}

/// One email on its own: the library reader plus the sheets it needs.
struct EmailLibraryDetachedReader: View {
    let model: AppModel
    let store: EmailLibraryStore
    let message: EmailLibrary.Message
    @Environment(ThemeStore.self) private var theme
    @State private var compose: EmailLibCompose?
    @State private var remindTarget: EmailLibRemindTarget?
    @State private var confirmDelete: EmailLibrary.Message?
    @State private var host: NSView?

    var body: some View {
        EmailLibraryReader(store: store, message: store.message(message.uid) ?? message, compose: { compose = $0 },
                           remind: { remindTarget = $0 }, delete: { confirmDelete = $0 },
                           openCalendar: { model.feature = .calendar; MainWindow.show() },
                           onClose: { OdyWindows.close(host) })
            .background(WindowReader(view: $host))
            .background(theme.palette.bg)
            .sheet(item: $compose) { c in
                EmailComposeView(model: model, replyToMessageID: c.uid, forward: c.forward)
                    .frame(minWidth: 620, minHeight: 520)
            }
            .sheet(item: $remindTarget) { t in EmailLibRemindSheet(store: store, target: t) }
            .confirmationDialog("Delete \"\(message.subject.emailLibNonEmpty ?? "(no subject)")\"?",
                                isPresented: Binding(get: { confirmDelete != nil }, set: { if !$0 { confirmDelete = nil } })) {
                Button("Delete", role: .destructive) {
                    Task {
                        await store.removeAction(.trash, message, done: "Moved to Trash")
                        OdyWindows.close(host)
                    }
                }
            }
    }
}

/// Hands back the hosting NSView so a SwiftUI view can close its own window.
struct WindowReader: NSViewRepresentable {
    @Binding var view: NSView?
    func makeNSView(context: Context) -> NSView {
        let v = NSView()
        DispatchQueue.main.async { view = v }
        return v
    }
    func updateNSView(_ nsView: NSView, context: Context) {}
}
