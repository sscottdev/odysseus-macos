import AppKit
import OdysseusKit
import SwiftUI

/// Menu bar extra: backend status, New Chat, Quick Chat, model switch, open window, Quit.
struct MenuBarMenu: View {
    let supervisor: BackendSupervisor
    let model: AppModel

    var body: some View {
        Text(status)
        Divider()
        Button("New Chat") { MainWindow.show(); model.newChat() }
        Button("Quick Chat") { QuickChatPanel.shared.toggle() }
        if !model.endpoints.isEmpty {
            Picker("Model", selection: Binding(
                get: { model.model.map { "\($0.endpoint.endpointId)::\($0.name)" } ?? "" },
                set: { key in
                    for ep in model.endpoints where key.hasPrefix(ep.endpointId + "::") {
                        Task { await model.pick(ep, String(key.dropFirst(ep.endpointId.count + 2))) }
                    }
                })) {
                ForEach(model.endpoints.filter { $0.offline != true }) { ep in
                    Section(ep.endpointName ?? ep.url) {
                        ForEach(ep.models, id: \.self) { Text(ChatMessage.shortModel($0)).tag("\(ep.endpointId)::\($0)") }
                    }
                }
            }
        }
        let recent = SessionsStore.flat(model.sessions, sort: .active).prefix(5)
        if !recent.isEmpty {
            Divider()
            ForEach(recent) { s in
                Button(s.name?.isEmpty == false ? s.name! : "New chat") { openSession(s.id) }
            }
        }
        Divider()
        Button("Open Odysseus") { MainWindow.show() }
        Button("Quit Odysseus") { NSApp.terminate(nil) }.keyboardShortcut("q")
    }

    private var status: String {
        switch supervisor.state {
        case .ready: "Server running"
        case .starting: "Server starting…"
        case .stopped: "Server stopped"
        case let .failed(m): "Server failed: \(m.prefix(60))"
        }
    }

    private func openSession(_ id: String) {
        MainWindow.show()
        Task { await model.open(id) }
    }
}

/// Dock menu (New Chat, recent chats) and Services ("Send to Odysseus").
@MainActor
final class MacIntegration: NSObject {
    let model: AppModel

    init(model: AppModel) { self.model = model }

    func dockMenu() -> NSMenu {
        let menu = NSMenu()
        menu.addItem(item("New Chat") { [model] in MainWindow.show(); model.newChat() })
        menu.addItem(item("Quick Chat") { QuickChatPanel.shared.show() })
        let recent = SessionsStore.flat(model.sessions, sort: .active).prefix(5)
        if !recent.isEmpty { menu.addItem(.separator()) }
        for s in recent {
            menu.addItem(item(s.name?.isEmpty == false ? s.name! : "New chat") { [model] in
                MainWindow.show()
                Task { await model.open(s.id) }
            })
        }
        return menu
    }

    /// NSServices `sendToOdysseus` (Info.plist): opens a new chat with the selection in the composer.
    @objc func sendToOdysseus(_ pboard: NSPasteboard, userData: String?, error: AutoreleasingUnsafeMutablePointer<NSString?>) {
        guard let text = pboard.string(forType: .string), !text.isEmpty else {
            error.pointee = "No text was selected." as NSString
            return
        }
        MainWindow.show()
        model.newChat()
        model.draft = text
    }

    private func item(_ title: String, _ run: @escaping @MainActor () -> Void) -> NSMenuItem {
        let i = BlockMenuItem(title: title, action: #selector(BlockMenuItem.fire), keyEquivalent: "")
        i.target = i
        i.run = run
        return i
    }

    private final class BlockMenuItem: NSMenuItem {
        var run: (@MainActor () -> Void)?
        @MainActor @objc func fire() { run?() }
    }
}
