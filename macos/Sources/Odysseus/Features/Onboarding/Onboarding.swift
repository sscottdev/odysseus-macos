import SwiftUI

/// First-run welcome (web /tour in slashCommands.js plus tourHints.js), as a paged sheet.
/// "Seen" persists in UserDefaults; Help → Welcome Tour shows it again.
@MainActor @Observable
final class Onboarding {
    static let shared = Onboarding()
    static let seenKey = "odysseus-onboarding-seen"

    var showing = false

    func show() { showing = true }

    func showIfFirstRun() {
        if !UserDefaults.standard.bool(forKey: Self.seenKey) { showing = true }
    }

    func finish() {
        UserDefaults.standard.set(true, forKey: Self.seenKey)
        showing = false
    }

    struct Step: Identifiable {
        let symbol: String
        let title: String
        let text: String
        var id: String { title }
    }

    /// The web tour's steps (slashCommands.js ~2510), reworded for the Mac app.
    static let steps: [Step] = [
        Step(symbol: "sailboat.fill", title: "Welcome to Odysseus",
             text: "Your private AI workspace: chat, research, email, notes, tasks and more, all running against your own server."),
        Step(symbol: "plus.bubble", title: "Start a chat",
             text: "New Chat (⌘N) is at the top of the sidebar. Right-click a chat to rename, favorite, file it in a folder or archive it."),
        Step(symbol: "cpu", title: "Pick your model",
             text: "Choose a local or API model from the picker in the composer. Add endpoints in Settings → Models."),
        Step(symbol: "wand.and.stars", title: "Agent mode and tools",
             text: "Agent mode lets Odysseus act in the app when your model supports tools. Toggle web search, the shell and more beside the composer."),
        Step(symbol: "text.cursor", title: "Write your prompt",
             text: "Drag and drop files to attach them. Type /prompt for a random prompt or /help for every command."),
        Step(symbol: "menubar.rectangle", title: "Always one keystroke away",
             text: "Press ⌥Space anywhere for Quick Chat, use the menu bar icon, or send selected text from any app with Services → Send to Odysseus. ⌘/ lists every shortcut."),
    ]
}

struct WelcomeSheet: View {
    @Environment(ThemeStore.self) private var theme
    @State private var index = 0

    var body: some View {
        let p = theme.palette
        let steps = Onboarding.steps
        let step = steps[index]
        VStack(spacing: 18) {
            HStack {
                Spacer()
                Button("Skip") { Onboarding.shared.finish() }
                    .buttonStyle(.plain).font(.ody(11)).foregroundStyle(p.muted)
            }
            Image(systemName: step.symbol).font(.system(size: 40, weight: .light)).foregroundStyle(p.accent)
                .frame(height: 56).id(step.id).transition(.opacity.combined(with: .scale(scale: 0.9)))
                .accessibilityHidden(true)
            Text(step.title).font(.odySans(20, .semibold)).foregroundStyle(p.accent)
            Text(step.text).font(.ody(12)).multilineTextAlignment(.center).foregroundStyle(p.fg.opacity(0.85))
                .frame(maxWidth: 380, minHeight: 64, alignment: .top)
            HStack(spacing: 6) {
                ForEach(steps.indices, id: \.self) { i in
                    Capsule().fill(i == index ? p.accent : p.tint(18)).frame(width: i == index ? 16 : 6, height: 6)
                }
            }
            .accessibilityElement().accessibilityLabel("Step \(index + 1) of \(steps.count)")
            HStack {
                if index > 0 { OdyButton("Back") { withAnimation(Motion.fast) { index -= 1 } } }
                Spacer()
                OdyButton(index == steps.count - 1 ? "Get started" : "Next", prominent: true) {
                    if index == steps.count - 1 { Onboarding.shared.finish() } else { withAnimation(Motion.fast) { index += 1 } }
                }
                .keyboardShortcut(.defaultAction)
            }
        }
        .padding(24)
        .frame(width: 480)
        .background(p.panel)
    }
}
