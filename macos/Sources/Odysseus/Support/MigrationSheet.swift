import AppKit
import SwiftUI

/// Offers to import an existing checkout into `dataDir`, as a sheet on the main
/// window (or a standalone window before it exists). Returns when the user
/// imports or skips.
@MainActor
func offerMigration(into dataDir: URL) async {
    await withCheckedContinuation { (done: CheckedContinuation<Void, Never>) in
        let window = NSWindow(contentRect: .zero, styleMask: [.titled], backing: .buffered, defer: false)
        let parent = NSApp.windows.first { $0.isVisible && $0.canBecomeMain }
        let finish = {
            if let parent { parent.endSheet(window) } else { window.close() }
            done.resume()
        }
        window.contentViewController = NSHostingController(
            rootView: MigrationSheet(dataDir: dataDir, finish: finish).environment(ThemeStore()))
        window.title = "Import"
        if let parent {
            parent.beginSheet(window)
        } else {
            window.isReleasedWhenClosed = false
            window.center()
            window.makeKeyAndOrderFront(nil)
            NSApp.activate()
        }
    }
}

struct MigrationSheet: View {
    @Environment(ThemeStore.self) private var theme
    let dataDir: URL
    let finish: () -> Void

    private enum Phase { case choose, confirmStop([(pid: pid_t, name: String)]), copying, failed(String) }
    @State private var checkout = MigrationPlan.suggestedCheckout
    @State private var phase = Phase.choose

    var body: some View {
        let p = theme.palette
        VStack(alignment: .leading, spacing: 14) {
            Text("Import an existing Odysseus").font(.odySans(16, .semibold))
            Text("Copy the chats, documents, settings and keys from an Odysseus checkout into this app. The checkout itself is left untouched.")
                .font(.ody(12)).foregroundStyle(p.muted).fixedSize(horizontal: false, vertical: true)
            OdyPanel {
                HStack {
                    Text(checkout?.path ?? "No folder chosen").font(.ody(12))
                        .lineLimit(1).truncationMode(.middle)
                    Spacer()
                    OdyButton("Choose…", action: choose)
                }
            }
            switch phase {
            case .choose:
                EmptyView()
            case let .confirmStop(procs):
                Text("These processes are using that checkout and must stop before copying:\n"
                     + procs.map { "\($0.name) (\($0.pid))" }.joined(separator: ", "))
                    .font(.ody(12)).foregroundStyle(p.accent).fixedSize(horizontal: false, vertical: true)
            case .copying:
                HStack { ProgressView().controlSize(.small); Text("Copying…").font(.ody(12)) }
            case let .failed(message):
                Text(message).font(.ody(12)).foregroundStyle(p.accent).textSelection(.enabled)
                    .fixedSize(horizontal: false, vertical: true)
            }
            HStack {
                Spacer()
                OdyButton("Skip", action: finish).disabled(isCopying)
                if case let .confirmStop(procs) = phase {
                    OdyButton("Stop Them and Import", prominent: true) { run(stopping: procs.map(\.pid)) }
                } else {
                    OdyButton("Import", prominent: true) { run(stopping: nil) }
                        .disabled(checkout == nil || isCopying)
                }
            }
        }
        .padding(22)
        .frame(width: 480)
        .background(p.bg)
    }

    private var isCopying: Bool { if case .copying = phase { true } else { false } }

    private func choose() {
        let panel = NSOpenPanel()
        panel.canChooseDirectories = true
        panel.canChooseFiles = false
        panel.directoryURL = checkout ?? FileManager.default.homeDirectoryForCurrentUser
        panel.prompt = "Choose"
        if panel.runModal() == .OK, let url = panel.url {
            checkout = url
            phase = .choose
        }
    }

    /// First pass (`stopping == nil`) asks before stopping anything that uses
    /// the checkout; the confirmed pass stops those pids, then copies.
    private func run(stopping: [pid_t]?) {
        guard let checkout else { return }
        let dest = dataDir
        Task {
            do {
                let plan = try MigrationPlan.make(checkout: checkout, dest: dest)
                if let stopping {
                    phase = .copying
                    await MigrationPlan.stop(stopping)
                } else {
                    let busy = await Task.detached { MigrationPlan.processesUsing(checkout: checkout) }.value
                    if !busy.isEmpty { phase = .confirmStop(busy); return }
                    phase = .copying
                }
                try await Task.detached { try plan.execute() }.value
                finish()
            } catch {
                phase = .failed(String(describing: error))
            }
        }
    }
}
