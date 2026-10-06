import SwiftUI

/// Send / stop for the shared compare prompt (the chat composer's button carries mic and queue states).
struct CompareSendButton: View {
    @Environment(ThemeStore.self) private var theme
    let streaming: Bool
    let enabled: Bool
    let action: () -> Void

    var body: some View {
        let p = theme.palette
        Button(action: action) {
            Image(systemName: streaming ? "stop.fill" : "arrow.up")
                .font(.system(size: 13, weight: .bold))
                .foregroundStyle(p.sendBg)
                .contentTransition(.symbolEffect(.replace))
                .frame(width: 32, height: 32)
                .background(p.sendBg.opacity(0.22), in: .rect(cornerRadius: 8))
                .overlay(RoundedRectangle(cornerRadius: 8).stroke(p.sendBg.opacity(0.7)))
        }
        .buttonStyle(.plain)
        .accessibilityLabel(streaming ? "Stop" : "Send")
        .opacity(enabled ? 1 : 0.5)
        .disabled(!enabled)
    }
}
