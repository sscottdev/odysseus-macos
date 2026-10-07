import AppKit
import OdysseusKit
import SwiftUI

/// Picks what the window shows: backend start-up, first-run setup, login, or the app.
struct RootView: View {
    @Environment(ThemeStore.self) private var theme
    @Environment(\.openWindow) private var openWindow
    let supervisor: BackendSupervisor
    let model: AppModel

    var body: some View {
        let p = theme.palette
        Group {
            if supervisor.state != .ready {
                StartingView(supervisor: supervisor)
            } else {
                switch model.phase {
                case .connecting: StartingView(supervisor: supervisor)
                case .setup: AuthView(model: model, creatingAdmin: true)
                case .login: AuthView(model: model, creatingAdmin: false)
                case .ready: MainView(model: model)
                }
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background { ThemeBackdrop(model: model) }
        .overlay { ToastHost() }
        .foregroundStyle(p.fg)
        .font(.ody(13))
        .preferredColorScheme(theme.isLight ? .light : .dark)
        .modifier(ScreenshotTour(model: model))
        .task(id: supervisor.state) {
            if supervisor.state == .ready {
                await model.connect()
                // Background status for sidebar indicators (cookbook + research packages).
                CookbookActivity.shared.start(model.client)
                ResearchStore.shared(model.client).monitor()
            }
        }
        .onAppear {
            MainWindow.open = openWindow
            QuickChatPanel.shared.theme = theme
        }
    }
}

/// The brand mark from the web app's empty state: sail glyph + "Odysseus".
struct BrandMark: View {
    @Environment(ThemeStore.self) private var theme
    var size: CGFloat = 36

    var body: some View {
        HStack(spacing: size * 0.3) {
            Image(systemName: "sailboat.fill").font(.system(size: size * 0.6))
            Text("Odysseus").font(.ody(size, .semibold))
        }
        .foregroundStyle(theme.palette.brandColor)
    }
}

struct StartingView: View {
    @Environment(ThemeStore.self) private var theme
    let supervisor: BackendSupervisor

    var body: some View {
        VStack(spacing: 14) {
            BrandMark()
            if case let .failed(message) = supervisor.state {
                Text(message)
                    .foregroundStyle(theme.palette.muted)
                    .multilineTextAlignment(.center)
                    .textSelection(.enabled)
                HStack {
                    OdyButton("Retry", prominent: true) { Task { await supervisor.start() } }
                    OdyButton("Show Logs") { NSWorkspace.shared.open(supervisor.logDir) }
                }
            } else {
                Text("Starting…").foregroundStyle(theme.palette.muted)
                ProgressView().controlSize(.small)
            }
        }
        .frame(maxWidth: 420)
    }
}

/// First-run admin creation and login, in the web app's card style.
struct AuthView: View {
    @Environment(ThemeStore.self) private var theme
    let model: AppModel
    let creatingAdmin: Bool
    @State private var username = ""
    @State private var password = ""
    @State private var confirm = ""
    @State private var totp = ""
    @State private var needsTotp = false
    @State private var busy = false
    /// login.html sign-up mode, offered when the admin opened sign-up (status.signup_enabled).
    @State private var signingUp = false
    @State private var policy: AuthPolicy?

    private var newAccount: Bool { creatingAdmin || signingUp }

    var body: some View {
        let p = theme.palette
        VStack(spacing: 22) {
            BrandMark()
            VStack(alignment: .leading, spacing: 10) {
                Text(creatingAdmin ? "Create the admin account" : needsTotp ? "Two-factor code" : signingUp ? "Create an account" : "Sign in")
                    .font(.ody(13, .semibold))
                if needsTotp {
                    OdyField("6-digit code", text: $totp)
                } else {
                    OdyField("Username", text: $username)
                    OdyField("Password", text: $password, secure: true)
                    if newAccount { OdyField("Confirm password", text: $confirm, secure: true) }
                }
                if let error = model.authError ?? mismatch {
                    Text(error).font(.ody(11)).foregroundStyle(p.accent)
                }
                HStack {
                    if !creatingAdmin, !needsTotp, policy?.signupEnabled == true {
                        Button(signingUp ? "Have an account? Sign in" : "No account? Sign up") {
                            signingUp.toggle()
                            confirm = ""
                            model.authError = nil
                        }
                        .buttonStyle(.plain).font(.ody(11)).foregroundStyle(p.accent)
                    }
                    Spacer()
                    OdyButton(newAccount ? "Create account" : "Sign in", prominent: true, action: submit)
                        .disabled(!canSubmit)
                }
            }
            .padding(18)
            .frame(width: 320)
            .background(p.panel, in: .rect(cornerRadius: 10))
            .overlay(RoundedRectangle(cornerRadius: 10).stroke(p.border))
            .shadow(color: .black.opacity(0.45), radius: 16, y: 8)
            .onSubmit(submit)
        }
        .task { policy = try? await model.client.authPolicy() }
    }

    /// login.html:448-468 checks before sending.
    private var mismatch: String? {
        guard newAccount, !needsTotp else { return nil }
        if !confirm.isEmpty && confirm != password { return "Passwords don't match." }
        if signingUp, let min = policy?.passwordMinLength, !password.isEmpty, password.count < min {
            return "Password must be at least \(min) characters."
        }
        if signingUp, (policy?.reservedUsernames ?? []).contains(username.trimmingCharacters(in: .whitespaces).lowercased()) {
            return "This username is reserved."
        }
        return nil
    }

    /// Shared by the button and Return, so Return can't submit a half-filled form.
    private var canSubmit: Bool {
        if busy { return false }
        if needsTotp { return !totp.isEmpty }
        return !username.isEmpty && !password.isEmpty && (!newAccount || (confirm == password && mismatch == nil))
    }

    private func submit() {
        guard canSubmit else { return }
        busy = true
        Task {
            if creatingAdmin {
                await model.setup(username: username, password: password)
            } else if signingUp {
                needsTotp = await model.signup(username: username, password: password)
                signingUp = false
            } else {
                needsTotp = await model.login(username: username, password: password,
                                              totp: needsTotp ? totp : nil)
            }
            busy = false
        }
    }
}
