import SwiftUI

/// App-wide toasts (web: ui.js `showToast`, style.css .toast ~4438-4485): one at a time,
/// top-right, 3px accent bar, slides in over 0.45s, optional checkmark and action.
///
/// Features call `Toast.show("Saved", style: .success)`; RootView hosts `ToastHost`.
@MainActor @Observable
final class Toast {
    static let shared = Toast()

    enum Style { case info, success, error }

    struct Item: Identifiable {
        let id = UUID()
        var text: String
        var style: Style
        var action: (label: String, run: () -> Void)?
    }

    private(set) var current: Item?
    @ObservationIgnored private var hideTask: Task<Void, Never>?

    /// Web defaults: 1.2s plain, 5s with an action; errors linger a little longer.
    static func show(_ text: String, style: Style = .info, duration: Double? = nil,
                     action: (label: String, run: () -> Void)? = nil) {
        shared.show(Item(text: text, style: style, action: action),
                    for: duration ?? (action != nil ? 5 : style == .error ? 4 : 2))
    }

    func show(_ item: Item, for seconds: Double) {
        current = item
        hideTask?.cancel()
        hideTask = Task {
            try? await Task.sleep(for: .seconds(seconds))
            if !Task.isCancelled, current?.id == item.id { current = nil }
        }
    }

    func dismiss() { current = nil }
}

/// Overlay that renders `Toast.shared` in the window's top-right corner.
struct ToastHost: View {
    @Environment(ThemeStore.self) private var theme
    private var toast = Toast.shared

    var body: some View {
        ZStack(alignment: .topTrailing) {
            if let item = toast.current {
                ToastCard(item: item).id(item.id)
                    .transition(.move(edge: .trailing).combined(with: .opacity))
            }
        }
        .padding(.top, 16).padding(.trailing, 16)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topTrailing)
        .animation(.timingCurve(0.22, 1, 0.36, 1, duration: 0.45), value: toast.current?.id)
    }
}

private struct ToastCard: View {
    @Environment(ThemeStore.self) private var theme
    let item: Toast.Item
    @State private var drawn = false

    var body: some View {
        let p = theme.palette
        let bar = item.style == .error ? Color.red : p.accent
        HStack(spacing: 7) {
            if item.style == .success {
                CheckGlyph().trim(from: 0, to: drawn ? 1 : 0)
                    .stroke(Color.green, style: StrokeStyle(lineWidth: 2.2, lineCap: .round, lineJoin: .round))
                    .frame(width: 11, height: 9)
                    .scaleEffect(drawn ? 1 : 0.65)
                    .onAppear { withAnimation(.easeOut(duration: 0.42).delay(0.12)) { drawn = true } }
            } else if item.style == .error {
                Image(systemName: "exclamationmark.triangle.fill").font(.system(size: 11)).foregroundStyle(.red)
            }
            Text(item.text).font(.ody(12)).lineLimit(3)
            if let action = item.action {
                Button(action.label) { action.run(); Toast.shared.dismiss() }
                    .buttonStyle(.plain).font(.ody(11, .semibold)).foregroundStyle(p.accent)
                    .padding(.leading, 6)
            }
        }
        .padding(.horizontal, 12).frame(minWidth: 220, minHeight: 34, alignment: .leading)
        .frame(maxWidth: 360, alignment: .leading)
        .background(.ultraThinMaterial, in: .rect(cornerRadius: 6))
        .background(p.panel.opacity(0.85), in: .rect(cornerRadius: 6))
        .overlay(alignment: .leading) { UnevenRoundedRectangle(topLeadingRadius: 6, bottomLeadingRadius: 6).fill(bar).frame(width: 3) }
        .overlay(RoundedRectangle(cornerRadius: 6).stroke(bar.opacity(0.3)))
        .shadow(color: .black.opacity(0.2), radius: 6, y: 4)
        .onTapGesture { Toast.shared.dismiss() }
        .accessibilityElement(children: .combine)
        .accessibilityAddTraits(.isStaticText)
    }
}

/// The web toast's `polyline points="20 6 9 17 4 12"`, drawn left to right.
private struct CheckGlyph: Shape {
    func path(in r: CGRect) -> Path {
        var p = Path()
        p.move(to: CGPoint(x: r.minX, y: r.minY + r.height * 0.55))
        p.addLine(to: CGPoint(x: r.minX + r.width * 0.31, y: r.maxY))
        p.addLine(to: CGPoint(x: r.maxX, y: r.minY))
        return p
    }
}
