import SwiftUI

// The Odysseus design system in SwiftUI. Every feature screen builds from these so
// the whole app keeps the web app's look: Fira Code, the five-colour palette with
// fg-tinted fills, 6px controls, 10px panels, 0.15s motion. Read colours from
// `theme.palette` (Theme.swift); never hard-code hex in a feature.

// MARK: - Restyled stock controls (web: .settings-select, buttons)

struct OdyField: View {
    @Environment(ThemeStore.self) private var theme
    let placeholder: String
    @Binding var text: String
    var secure = false

    init(_ placeholder: String, text: Binding<String>, secure: Bool = false) {
        self.placeholder = placeholder
        _text = text
        self.secure = secure
    }

    var body: some View {
        let p = theme.palette
        Group {
            if secure { SecureField(placeholder, text: $text) } else { TextField(placeholder, text: $text) }
        }
        .textFieldStyle(.plain)
        .font(.ody(12))
        .padding(.horizontal, 8).padding(.vertical, 6)
        .background(p.bg, in: .rect(cornerRadius: 6))
        .overlay(RoundedRectangle(cornerRadius: 6).stroke(p.border))
    }
}

struct OdyButton: View {
    @Environment(ThemeStore.self) private var theme
    let title: String
    var prominent = false
    let action: () -> Void

    init(_ title: String, prominent: Bool = false, action: @escaping () -> Void) {
        self.title = title
        self.prominent = prominent
        self.action = action
    }

    var body: some View {
        let p = theme.palette
        Button(action: action) {
            Text(title)
                .font(.ody(12, .semibold))
                .padding(.horizontal, 12).padding(.vertical, 6)
                .foregroundStyle(prominent ? p.accent : p.fg)
                .background(prominent ? p.accent.opacity(0.15) : p.tint(6), in: .rect(cornerRadius: 6))
                .overlay(RoundedRectangle(cornerRadius: 6).stroke(prominent ? p.accent.opacity(0.6) : p.border))
        }
        .buttonStyle(.plain)
    }
}

/// Round icon-only button (web: modal close/minimise, toolbar icons). Always pass a label.
struct OdyIconButton: View {
    @Environment(ThemeStore.self) private var theme
    let symbol: String
    let label: String
    var tinted = false
    let action: () -> Void
    @State private var hover = false

    var body: some View {
        let p = theme.palette
        Button(action: action) {
            Image(systemName: symbol)
                .font(.system(size: 12, weight: .medium))
                .foregroundStyle(tinted ? p.accent : p.fg.opacity(hover ? 1 : 0.7))
                .frame(width: 26, height: 26)
                .background(hover ? p.tint(8) : .clear, in: .circle)
        }
        .buttonStyle(.plain)
        .help(label)
        .accessibilityLabel(label)
        .onHover { hover = $0 }
    }
}

/// Multi-line input (web: textarea in settings, notes, tasks).
struct OdyTextArea: View {
    @Environment(ThemeStore.self) private var theme
    let placeholder: String
    @Binding var text: String
    var minHeight: CGFloat = 80

    init(_ placeholder: String, text: Binding<String>, minHeight: CGFloat = 80) {
        self.placeholder = placeholder
        _text = text
        self.minHeight = minHeight
    }

    var body: some View {
        let p = theme.palette
        TextField(placeholder, text: $text, axis: .vertical)
            .textFieldStyle(.plain)
            .font(.ody(12))
            .lineLimit(4...)
            .frame(minHeight: minHeight, alignment: .topLeading)
            .padding(8)
            .background(p.bg, in: .rect(cornerRadius: 6))
            .overlay(RoundedRectangle(cornerRadius: 6).stroke(p.border))
    }
}

/// The web toggle: 30×16 track, 12px knob, accent when on, 0.08s.
struct OdyToggleStyle: ToggleStyle {
    @Environment(ThemeStore.self) private var theme

    func makeBody(configuration: Configuration) -> some View {
        let p = theme.palette
        HStack(spacing: 8) {
            configuration.label.font(.ody(12))
            Spacer(minLength: 8)
            Capsule()
                .fill(configuration.isOn ? p.accent : p.tint(18))
                .frame(width: 30, height: 16)
                .overlay(alignment: configuration.isOn ? .trailing : .leading) {
                    Circle().fill(p.panel).frame(width: 12, height: 12).padding(2)
                }
                .animation(.easeOut(duration: 0.08), value: configuration.isOn)
                .onTapGesture { configuration.isOn.toggle() }
                .accessibilityAddTraits(.isButton)
        }
    }
}

extension ToggleStyle where Self == OdyToggleStyle {
    static var ody: OdyToggleStyle { OdyToggleStyle() }
}

/// A feature screen's frame (web: .modal-content): Inter title in the accent
/// colour, optional toolbar on the right, content below on the bg.
struct FeatureScreen<Toolbar: View, Content: View>: View {
    @Environment(ThemeStore.self) private var theme
    let title: String
    let symbol: String
    @ViewBuilder var toolbar: Toolbar
    @ViewBuilder var content: Content

    init(_ title: String, symbol: String, @ViewBuilder toolbar: () -> Toolbar = { EmptyView() },
         @ViewBuilder content: () -> Content) {
        self.title = title
        self.symbol = symbol
        self.toolbar = toolbar()
        self.content = content()
    }

    var body: some View {
        let p = theme.palette
        VStack(spacing: 0) {
            HStack(spacing: 8) {
                Image(systemName: symbol).font(.system(size: 13, weight: .medium))
                Text(title).font(.odySans(15, .semibold)).tracking(-0.2)
                Spacer()
                toolbar
            }
            .foregroundStyle(p.accent)
            .padding(.horizontal, 20).frame(height: 48)
            Rectangle().fill(p.tint(8)).frame(height: 1)
            content.frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        }
    }
}

/// Grouped surface (web: settings sections, cards): panel fill, 1px border, radius 10.
struct OdyPanel<Content: View>: View {
    @Environment(ThemeStore.self) private var theme
    var padding: CGFloat = 14
    @ViewBuilder var content: Content

    var body: some View {
        let p = theme.palette
        VStack(alignment: .leading, spacing: 10) { content }
            .padding(padding)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(p.panel, in: .rect(cornerRadius: 10))
            .overlay(RoundedRectangle(cornerRadius: 10).stroke(p.border.opacity(0.8)))
    }
}

/// Small uppercase label above a group (web: section titles, 10px 600, tracked).
struct SectionHeader: View {
    @Environment(ThemeStore.self) private var theme
    let title: String
    init(_ title: String) { self.title = title }

    var body: some View {
        Text(title.uppercased())
            .font(.ody(10, .semibold)).tracking(0.5)
            .foregroundStyle(theme.palette.muted)
    }
}

/// Centered placeholder for empty lists (web: muted 13px text + icon).
struct EmptyState: View {
    @Environment(ThemeStore.self) private var theme
    let symbol: String
    let title: String
    var detail: String? = nil

    var body: some View {
        let p = theme.palette
        VStack(spacing: 8) {
            Image(systemName: symbol).font(.system(size: 26, weight: .light)).foregroundStyle(p.accent.opacity(0.8))
            Text(title).font(.ody(13, .semibold))
            if let detail { Text(detail).font(.ody(11)).foregroundStyle(p.muted).multilineTextAlignment(.center) }
        }
        .frame(maxWidth: 360)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }
}

/// Selectable list row (web: list items with fg-tinted hover/selection, radius 6).
struct OdyRow<Content: View>: View {
    @Environment(ThemeStore.self) private var theme
    var selected = false
    let action: () -> Void
    @ViewBuilder var content: Content
    @State private var hover = false

    var body: some View {
        let p = theme.palette
        Button(action: action) {
            HStack(spacing: 8) { content }
                .padding(.horizontal, 10).padding(.vertical, 7)
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(selected ? p.tint(10) : (hover ? p.tint(5) : .clear), in: .rect(cornerRadius: 6))
                .contentShape(.rect)
        }
        .buttonStyle(.plain)
        .onHover { hover = $0 }
    }
}

/// Load-state wrapper every feature uses for its first fetch.
struct Loadable<Value, Content: View>: View {
    @Environment(ThemeStore.self) private var theme
    let state: LoadState<Value>
    let retry: () -> Void
    @ViewBuilder var content: (Value) -> Content

    var body: some View {
        switch state {
        case .loading: ProgressView().controlSize(.small).frame(maxWidth: .infinity, maxHeight: .infinity)
        case let .failed(message):
            VStack(spacing: 10) {
                Text(message).font(.ody(12)).foregroundStyle(theme.palette.muted).multilineTextAlignment(.center)
                OdyButton("Retry", action: retry)
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        case let .loaded(value): content(value)
        }
    }
}

enum LoadState<Value> {
    case loading
    case failed(String)
    case loaded(Value)

    /// Runs `load`, mapping errors to a readable message.
    static func run(_ load: () async throws -> Value) async -> LoadState {
        do { return .loaded(try await load()) } catch { return .failed(AppModel.describe(error)) }
    }
}
