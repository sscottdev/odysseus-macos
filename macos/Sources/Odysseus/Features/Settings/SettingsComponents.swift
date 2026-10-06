import AppKit
import OdysseusKit
import SwiftUI

// Building blocks shared by every Settings pane. Candidates for DesignSystem/:
// SettingsCard, LabeledRow, OdyMenu, StatusLine, Badge, CopyButton, confirm()/prompt().

/// web .admin-card: panel with an h2 title row (optional trailing controls) and muted description.
struct SettingsCard<Trailing: View, Content: View>: View {
    @Environment(ThemeStore.self) private var theme
    let title: String
    var subtitle: String?
    var dimmed = false
    @ViewBuilder var trailing: Trailing
    @ViewBuilder var content: Content

    init(_ title: String, subtitle: String? = nil, dimmed: Bool = false,
         @ViewBuilder trailing: () -> Trailing = { EmptyView() }, @ViewBuilder content: () -> Content) {
        self.title = title
        self.subtitle = subtitle
        self.dimmed = dimmed
        self.trailing = trailing()
        self.content = content()
    }

    var body: some View {
        OdyPanel {
            HStack(spacing: 8) {
                Text(title).font(.ody(13, .semibold))
                Spacer(minLength: 8)
                trailing
            }
            if let subtitle {
                Text(subtitle).font(.ody(11)).foregroundStyle(theme.palette.muted)
                    .fixedSize(horizontal: false, vertical: true)
            }
            content
        }
        .opacity(dimmed ? 0.55 : 1)
    }
}

/// web .settings-row: fixed-width label on the left, control filling the rest.
struct LabeledRow<Content: View>: View {
    @Environment(ThemeStore.self) private var theme
    let label: String
    var help: String?
    var labelWidth: CGFloat = 110
    @ViewBuilder var content: Content

    init(_ label: String, help: String? = nil, labelWidth: CGFloat = 110, @ViewBuilder content: () -> Content) {
        self.label = label
        self.help = help
        self.labelWidth = labelWidth
        self.content = content()
    }

    var body: some View {
        HStack(alignment: .center, spacing: 10) {
            HStack(spacing: 4) {
                Text(label).font(.ody(11)).foregroundStyle(theme.palette.fg.opacity(0.75))
                if let help {
                    Image(systemName: "questionmark.circle").font(.system(size: 10))
                        .foregroundStyle(theme.palette.muted).help(help).accessibilityLabel(help)
                }
            }
            .frame(width: labelWidth, alignment: .leading)
            content.frame(maxWidth: .infinity, alignment: .leading)
        }
    }
}

/// A select styled like the web's .settings-select (Menu, since stock Picker can't be restyled).
struct OdyMenu<Value: Hashable>: View {
    @Environment(ThemeStore.self) private var theme
    @Binding var selection: Value
    let options: [(value: Value, label: String)]
    var disabled: Set<Value> = []
    var placeholder = "—"

    var body: some View {
        let p = theme.palette
        Menu {
            ForEach(options, id: \.value) { option in
                Button {
                    selection = option.value
                } label: {
                    if option.value == selection { Label(option.label, systemImage: "checkmark") } else { Text(option.label) }
                }
                .disabled(disabled.contains(option.value))
            }
        } label: {
            HStack {
                Text(options.first { $0.value == selection }?.label ?? placeholder)
                    .font(.ody(12)).lineLimit(1).truncationMode(.middle)
                Spacer(minLength: 4)
                Image(systemName: "chevron.up.chevron.down").font(.system(size: 9)).foregroundStyle(p.muted)
                    .accessibilityHidden(true)
            }
            .padding(.horizontal, 8).padding(.vertical, 6)
            .background(p.bg, in: .rect(cornerRadius: 6))
            .overlay(RoundedRectangle(cornerRadius: 6).stroke(p.border))
            .contentShape(.rect)
        }
        .menuStyle(.button)
        .buttonStyle(.plain)
        .menuIndicator(.hidden)
    }
}

/// A one-line result message (web: the `-msg` spans). Errors use the accent, as the web's --red.
struct StatusLine: View {
    @Environment(ThemeStore.self) private var theme
    enum Tone { case neutral, ok, error }
    let text: String
    var tone: Tone = .neutral

    var body: some View {
        if !text.isEmpty {
            Text(text)
                .font(.ody(11))
                .foregroundStyle(tone == .error ? theme.palette.accent : theme.palette.fg.opacity(tone == .ok ? 0.9 : 0.6))
                .fixedSize(horizontal: false, vertical: true)
                .textSelection(.enabled)
        }
    }
}

/// Message + tone pair every pane keeps for its status line.
struct Status: Equatable {
    var text = ""
    var tone: StatusLine.Tone = .neutral
    static func ok(_ t: String) -> Status { Status(text: t, tone: .ok) }
    static func error(_ t: String) -> Status { Status(text: t, tone: .error) }
    static func info(_ t: String) -> Status { Status(text: t, tone: .neutral) }
}

extension StatusLine {
    init(_ status: Status) { self.init(text: status.text, tone: status.tone) }
}

/// web .admin-badge: small uppercase pill.
struct Badge: View {
    @Environment(ThemeStore.self) private var theme
    let text: String
    var accent = false
    var off = false

    init(_ text: String, accent: Bool = false, off: Bool = false) {
        self.text = text
        self.accent = accent
        self.off = off
    }

    var body: some View {
        let p = theme.palette
        Text(text)
            .font(.ody(9, .semibold)).textCase(.uppercase).tracking(0.4)
            .padding(.horizontal, 6).padding(.vertical, 2)
            .foregroundStyle(accent ? p.accent : p.fg.opacity(off ? 0.45 : 0.75))
            .background(accent ? p.accent.opacity(0.14) : p.tint(off ? 4 : 8), in: .rect(cornerRadius: 4))
    }
}

/// Small text-link style button (web: the "All / None / Refresh" anchors).
struct LinkButton: View {
    @Environment(ThemeStore.self) private var theme
    let title: String
    let action: () -> Void
    init(_ title: String, action: @escaping () -> Void) { self.title = title; self.action = action }

    var body: some View {
        Button(title, action: action).buttonStyle(.plain)
            .font(.ody(10)).foregroundStyle(theme.palette.accent)
    }
}

/// Copies `text`, flashing a check for 1.5s.
struct CopyButton: View {
    let text: String
    var label = "Copy"
    @State private var copied = false

    var body: some View {
        OdyIconButton(symbol: copied ? "checkmark" : "doc.on.doc", label: label, tinted: copied) {
            NSPasteboard.general.clearContents()
            NSPasteboard.general.setString(text, forType: .string)
            copied = true
            Task { try? await Task.sleep(for: .seconds(1.5)); copied = false }
        }
    }
}

/// Row with a toggle on the right, title + muted detail on the left (web .admin-toggle-row).
struct ToggleRow: View {
    @Environment(ThemeStore.self) private var theme
    let title: String
    var detail: String?
    @Binding var isOn: Bool

    var body: some View {
        Toggle(isOn: $isOn) {
            VStack(alignment: .leading, spacing: 1) {
                Text(title).font(.ody(12))
                if let detail { Text(detail).font(.ody(10)).foregroundStyle(theme.palette.muted) }
            }
        }
        .toggleStyle(.ody)
    }
}

/// Binding that writes through an async action (save on change, like the web's change listeners).
@MainActor
func asyncBinding<T: Sendable>(_ get: @escaping @MainActor () -> T,
                               _ set: @escaping @MainActor (T) async -> Void) -> Binding<T> {
    Binding(get: { MainActor.assumeIsolated { get() } },
            set: { value in Task { @MainActor in await set(value) } })
}

// MARK: - Native dialogs (web: styledConfirm / styledPrompt)

@MainActor
func confirm(_ message: String, detail: String? = nil, button: String = "OK", destructive: Bool = false) -> Bool {
    let alert = NSAlert()
    alert.messageText = message
    if let detail { alert.informativeText = detail }
    alert.alertStyle = destructive ? .critical : .informational
    let ok = alert.addButton(withTitle: button)
    ok.hasDestructiveAction = destructive
    alert.addButton(withTitle: "Cancel")
    return alert.runModal() == .alertFirstButtonReturn
}

@MainActor
func prompt(_ message: String, defaultValue: String = "", placeholder: String = "", button: String = "OK") -> String? {
    let alert = NSAlert()
    alert.messageText = message
    let field = NSTextField(frame: NSRect(x: 0, y: 0, width: 260, height: 24))
    field.stringValue = defaultValue
    field.placeholderString = placeholder
    alert.accessoryView = field
    alert.addButton(withTitle: button)
    alert.addButton(withTitle: "Cancel")
    alert.window.initialFirstResponder = field
    return alert.runModal() == .alertFirstButtonReturn ? field.stringValue : nil
}

/// Save panel for exports (web: <a download>).
@MainActor
func saveFile(_ data: Data, suggestedName: String) -> Bool {
    let panel = NSSavePanel()
    panel.nameFieldStringValue = suggestedName
    guard panel.runModal() == .OK, let url = panel.url else { return false }
    return (try? data.write(to: url)) != nil
}

/// Open panel (web: <input type=file>).
@MainActor
func pickFiles(types: [String] = [], multiple: Bool = false, directories: Bool = false) -> [URL] {
    let panel = NSOpenPanel()
    panel.allowsMultipleSelection = multiple
    panel.canChooseDirectories = directories
    panel.canChooseFiles = !directories
    if !types.isEmpty { panel.allowedContentTypes = types.compactMap { .init(filenameExtension: $0) } }
    return panel.runModal() == .OK ? panel.urls : []
}
