import AppKit
import OdysseusKit
import SwiftUI

/// Settings → Account (settings.js initAccount 1955-2139): who you are, logout,
/// password change and two-factor setup with QR code and backup codes.
struct AccountPane: View {
    @Environment(ThemeStore.self) private var theme
    let store: SettingsStore
    @State private var minLength = 8
    @State private var current = ""
    @State private var new = ""
    @State private var confirmPw = ""
    @State private var pwStatus = Status()
    @State private var saving = false

    var body: some View {
        let p = theme.palette
        let name = store.status?.username
        VStack(alignment: .leading, spacing: 14) {
            SettingsCard("Account") {
                HStack(spacing: 12) {
                    Text(String((name ?? "?").prefix(1)).uppercased())
                        .font(.ody(16, .semibold)).foregroundStyle(p.accent)
                        .frame(width: 40, height: 40)
                        .background(p.accent.opacity(0.18), in: .circle)
                    VStack(alignment: .leading, spacing: 2) {
                        Text(name ?? "Unknown").font(.ody(13, .semibold))
                        Text(store.isAdmin ? "Admin" : "User").font(.ody(11)).foregroundStyle(p.muted)
                    }
                    Spacer()
                    OdyButton("Logout", action: logout)
                }
            }
            SettingsCard("Change Password") {
                OdyField("Current password", text: $current, secure: true)
                OdyField("New password (min \(minLength))", text: $new, secure: true)
                OdyField("Confirm new password", text: $confirmPw, secure: true).onSubmit(changePassword)
                HStack {
                    StatusLine(pwStatus)
                    Spacer()
                    OdyButton("Update Password", prominent: true, action: changePassword).disabled(saving)
                }
            }
            TwoFactorCard(store: store)
        }
        .task {
            if let policy = try? await store.client.authPolicy() { minLength = policy.passwordMinLength }
        }
    }

    private func changePassword() {
        guard !current.isEmpty, !new.isEmpty else { pwStatus = .error("Fill in all fields"); return }
        guard new.count >= minLength else { pwStatus = .error("Min \(minLength) characters"); return }
        guard new == confirmPw else { pwStatus = .error("Passwords don't match"); return }
        saving = true
        Task {
            defer { saving = false }
            do {
                try await store.client.changePassword(current: current, new: new)
                pwStatus = .ok("Password updated")
                current = ""; new = ""; confirmPw = ""
            } catch { pwStatus = .error(AppModel.describe(error)) }
        }
    }

    /// Server logout, drop the cookie, then let AppModel route back to sign-in.
    private func logout() {
        Task {
            try? await store.client.logout()
            await store.model.connect()
        }
    }
}

private struct TwoFactorCard: View {
    @Environment(ThemeStore.self) private var theme
    let store: SettingsStore

    enum Phase { case loading, failed, on, off, setup(TwoFactorSetup), done([String]) }
    @State private var phase = Phase.loading
    @State private var password = ""
    @State private var code = ""
    @State private var status = Status()

    var body: some View {
        let p = theme.palette
        SettingsCard("Two-Factor Authentication") {
            switch phase {
            case .loading:
                ProgressView().controlSize(.small)
            case .failed:
                Text("Could not load 2FA status").font(.ody(11)).foregroundStyle(p.muted)
            case .on:
                HStack(spacing: 8) {
                    Text("✓ Enabled").font(.ody(12, .semibold)).foregroundStyle(p.accent)
                    Text("Authenticator app required on login").font(.ody(11)).foregroundStyle(p.muted)
                }
                OdyField("Enter password to disable", text: $password, secure: true)
                HStack { StatusLine(status); Spacer(); OdyButton("Disable 2FA", action: disable) }
            case .off:
                Text("Add an extra layer of security with an authenticator app (Aegis, Google Authenticator, etc.)")
                    .font(.ody(12)).foregroundStyle(p.muted)
                HStack { StatusLine(status); Spacer(); OdyButton("Set Up 2FA", prominent: true, action: setup) }
            case let .setup(s):
                VStack(spacing: 8) {
                    if let image = qrImage(s.qrCode) {
                        Image(nsImage: image).interpolation(.none).resizable().frame(width: 180, height: 180)
                            .clipShape(.rect(cornerRadius: 8)).accessibilityLabel("QR code")
                    }
                    Text("Scan with your authenticator app, or enter manually:").font(.ody(11)).foregroundStyle(p.muted)
                    Text(s.secret).font(.ody(12)).textSelection(.enabled)
                        .padding(6).frame(maxWidth: .infinity)
                        .background(p.bg, in: .rect(cornerRadius: 6))
                        .overlay(RoundedRectangle(cornerRadius: 6).stroke(p.border))
                    OdyField("Enter 6-digit code to verify", text: $code).onSubmit(verify)
                }
                HStack {
                    StatusLine(status); Spacer()
                    OdyButton("Cancel") { Task { await refresh() } }
                    OdyButton("Verify & Enable", prominent: true, action: verify)
                }
            case let .done(codes):
                Text("✓ 2FA Enabled!").font(.ody(13, .semibold)).foregroundStyle(p.accent)
                Text("Save these backup codes somewhere safe. Each can be used once if you lose your authenticator:")
                    .font(.ody(12)).foregroundStyle(p.muted)
                LazyVGrid(columns: [GridItem(.flexible()), GridItem(.flexible())], alignment: .leading) {
                    ForEach(codes, id: \.self) { Text($0).font(.ody(12)).textSelection(.enabled) }
                }
                .padding(8).background(p.bg, in: .rect(cornerRadius: 6))
                HStack {
                    CopyButton(text: codes.joined(separator: "\n"), label: "Copy backup codes")
                    Spacer()
                    OdyButton("Done") { Task { await refresh() } }
                }
            }
        }
        .task { await refresh() }
    }

    private func refresh() async {
        status = Status(); password = ""; code = ""
        if let on = try? await store.client.twoFactorEnabled() { phase = on ? .on : .off } else { phase = .failed }
    }

    private func setup() {
        Task {
            do { phase = .setup(try await store.client.twoFactorSetup()); status = Status() }
            catch { status = .error(AppModel.describe(error)) }
        }
    }

    private func verify() {
        let c = code.trimmingCharacters(in: .whitespaces)
        guard !c.isEmpty else { status = .error("Enter the code"); return }
        Task {
            do { phase = .done(try await store.client.twoFactorConfirm(code: c)); status = Status() }
            catch { status = .error(AppModel.describe(error)) }
        }
    }

    private func disable() {
        guard !password.isEmpty else { status = .error("Enter your password"); return }
        Task {
            do { try await store.client.twoFactorDisable(password: password); await refresh() }
            catch { status = .error(AppModel.describe(error)) }
        }
    }

    /// Only raster data: URLs, as the web's safeRasterDataUrl.
    private func qrImage(_ dataURL: String?) -> NSImage? {
        guard let s = dataURL, s.range(of: "^data:image/(png|jpe?g|gif|webp);base64,", options: .regularExpression) != nil,
              let comma = s.firstIndex(of: ","), let data = Data(base64Encoded: String(s[s.index(after: comma)...]))
        else { return nil }
        return NSImage(data: data)
    }
}
