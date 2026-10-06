import OdysseusKit
import SwiftUI

/// Vaultwarden / Bitwarden password vault (settings.js:4738-4864, routes/vault/vault_routes.py):
/// the server drives the `bw` CLI and keeps the session so the agent's vault tools can read
/// passwords. Admin only (every /api/vault route calls require_admin).
struct VaultCard: View {
    @Environment(ThemeStore.self) private var theme
    let store: SettingsStore
    @State private var config: VaultConfig?
    @State private var url = ""
    @State private var email = ""
    @State private var password = ""
    @State private var status = Status()
    @State private var busy = false
    @State private var confirmLogout = false

    var body: some View {
        SettingsCard("Password Vault", subtitle: "Vaultwarden or Bitwarden, through the bw CLI on the server.") {
            StatusLine(text: Self.summary(config))
            LabeledRow("Server URL") { OdyField("https://vault.example.com", text: $url) }
            LabeledRow("Email") { OdyField("you@example.com", text: $email) }
            LabeledRow("Master Password", help: "Only required for Login / Unlock") {
                OdyField("Master password", text: $password, secure: true)
            }
            HStack(spacing: 6) {
                OdyButton("Save Config") { run { try await store.client.saveVaultConfig(serverURL: url, email: email) } ok: { _ in "Saved" } }
                OdyButton("Login") { login() }
                OdyButton("Unlock", prominent: true) { unlock() }
                OdyButton("Lock") { run { try await store.client.vaultLock() } ok: { _ in "Locked" } }
                OdyButton("Logout") { confirmLogout = true }
                if busy { ProgressView().controlSize(.small) }
            }
            .disabled(busy)
            StatusLine(text: "Login registers this device with your account (once per account). Unlock decrypts the vault — required after restart or Lock. The session is saved so the assistant can read passwords.")
            StatusLine(status)
        }
        .task { await load() }
        .confirmationDialog("Log out of Bitwarden CLI?", isPresented: $confirmLogout) {
            Button("Log Out", role: .destructive) { run { try await store.client.vaultLogout() } ok: { _ in "Logged out" } }
        } message: { Text("You'll need to re-enter your master password to log back in.") }
    }

    /// settings.js:4770-4788.
    static func summary(_ c: VaultConfig?) -> String {
        guard let c else { return "Loading…" }
        var parts = ["bw CLI: " + (c.bwInstalled == true ? "installed" : "NOT installed (install nodejs-bitwarden-cli)")]
        parts.append("Status: " + (c.unlocked == true ? "UNLOCKED" : "locked"))
        if let at = c.unlockedAt, !at.isEmpty { parts.append("Last unlock: \(at)") }
        return parts.joined(separator: " — ")
    }

    private func load() async {
        guard let c = try? await store.client.vaultConfig() else { config = VaultConfig(); return }
        config = c
        if url.isEmpty { url = c.serverUrl ?? "" }
        if email.isEmpty { email = c.email ?? "" }
    }

    private func login() {
        guard !email.isEmpty, !password.isEmpty else { status = .error("Email + master password required"); return }
        run { try await store.client.vaultLogin(email: email, masterPassword: password) } ok: { r in
            password = ""
            return r.already == true ? "Already logged in — use Unlock" : "Logged in"
        }
    }

    private func unlock() {
        guard !password.isEmpty else { status = .error("Master password required"); return }
        run { try await store.client.vaultUnlock(masterPassword: password) } ok: { _ in
            password = ""
            return "Vault unlocked"
        }
    }

    /// bw failures come back as 200 `{ok:false, error}`; HTTP errors as thrown.
    private func run(_ action: @escaping () async throws -> VaultReply, ok: @escaping (VaultReply) -> String) {
        busy = true
        Task {
            defer { busy = false }
            do {
                let r = try await action()
                status = r.ok == false ? .error(r.error ?? "Failed") : .ok(ok(r))
            } catch { status = .error(AppModel.describe(error)) }
            await load()
        }
    }
}
