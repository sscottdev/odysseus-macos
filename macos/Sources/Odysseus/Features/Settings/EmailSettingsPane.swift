import SwiftUI

/// Email tab (static/index.html EMAIL TAB, static/js/settings.js 2664-2696): shortcuts to
/// where email is actually configured — the Email window, Integrations, and Tasks.
struct EmailSettingsPane: View {
    let store: SettingsStore

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            row("Email Settings", "Auto reply, newsletter unsubscribe, and writing style live in the Email window.",
                "Open Email Settings") { store.model.feature = .email }
            row("Email Accounts", "Add, edit, delete, and test accounts in Integrations.",
                "Open Integrations") { store.tab = .integrations }
            row("Email Tasks", "Manage email background tasks in Tasks.", "Open Tasks") { store.model.feature = .tasks }
        }
    }

    private func row(_ title: String, _ detail: String, _ button: String, action: @escaping () -> Void) -> some View {
        SettingsCard(title) {
            HStack {
                StatusLine(text: detail)
                Spacer()
                OdyButton(button, action: action)
            }
        }
    }
}
