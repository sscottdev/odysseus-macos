import OdysseusKit
import SwiftUI

/// One header row of the compose form (web: `.email-field`): a muted prefix label,
/// a borderless input, an optional trailing control, and a hairline below.
struct ComposeFieldRow<Field: View, Accessory: View>: View {
    @Environment(ThemeStore.self) private var theme
    let label: String
    @ViewBuilder var field: Field
    @ViewBuilder var accessory: Accessory

    init(_ label: String, @ViewBuilder field: () -> Field, @ViewBuilder accessory: () -> Accessory = { EmptyView() }) {
        self.label = label
        self.field = field()
        self.accessory = accessory()
    }

    var body: some View {
        let p = theme.palette
        HStack(spacing: 8) {
            Text(label).font(.ody(11, .medium)).foregroundStyle(p.muted).frame(width: 54, alignment: .leading)
            field
            accessory
        }
        .frame(minHeight: 32)
        .overlay(alignment: .bottom) { Rectangle().fill(p.tint(8)).frame(height: 1) }
    }
}

/// To / Cc / Bcc input with contact autocomplete on the fragment after the last comma
/// (document.js `_wireRecipientAutocomplete`): ↑/↓ to move, Return / Tab / comma to take
/// the highlighted contact, Return on a complete address commits it, Esc closes the list.
/// Candidate for promotion: any "pick people by email" field can reuse it.
struct RecipientField<Accessory: View>: View {
    @Environment(ThemeStore.self) private var theme
    let label: String
    @Binding var text: String
    let client: OdysseusClient
    var placeholder = ""
    var autofocus = false
    @ViewBuilder var accessory: Accessory

    private struct Suggestion: Identifiable, Equatable { var name: String; var email: String; var id: String { email } }
    @State private var suggestions: [Suggestion] = []
    @State private var highlighted: Int?
    @State private var searchTask: Task<Void, Never>?
    @FocusState private var focused: Bool

    var body: some View {
        ComposeFieldRow(label) {
            TextField(placeholder, text: $text)
                .textFieldStyle(.plain)
                .font(.ody(12))
                .focused($focused)
                .accessibilityLabel(label)
                .onChange(of: text) { search() }
                .onChange(of: focused) { if !focused { close() } }
                .onKeyPress(.downArrow) { move(1) }
                .onKeyPress(.upArrow) { move(-1) }
                .onKeyPress(.return) { commitHighlighted(orTyped: true) }
                .onKeyPress(.tab) { commitHighlighted(orTyped: false) }
                .onKeyPress(",") { commitHighlighted(orTyped: false) }
                .onKeyPress(.escape) {
                    guard !suggestions.isEmpty else { return .ignored }
                    close()
                    return .handled
                }
        } accessory: {
            accessory
        }
        .overlay(alignment: .topLeading) {
            if !suggestions.isEmpty { list.offset(x: 62, y: 33) }
        }
        .zIndex(suggestions.isEmpty ? 0 : 10)
        .task {
            guard autofocus else { return }
            try? await Task.sleep(for: .milliseconds(150))
            focused = true
        }
    }

    private var list: some View {
        let p = theme.palette
        return VStack(alignment: .leading, spacing: 0) {
            ForEach(Array(suggestions.enumerated()), id: \.element.id) { i, s in
                Button { commit(s.email) } label: {
                    HStack(spacing: 8) {
                        Text(s.name).font(.ody(12, .medium)).lineLimit(1)
                        Text(s.email).font(.ody(11)).foregroundStyle(p.muted).lineLimit(1)
                        Spacer(minLength: 0)
                    }
                    .padding(.horizontal, 10).padding(.vertical, 6)
                    .background(highlighted == i ? p.tint(10) : .clear, in: .rect(cornerRadius: 6))
                    .contentShape(.rect)
                }
                .buttonStyle(.plain)
                .onHover { if $0 { highlighted = i } }
                .accessibilityLabel("\(s.name), \(s.email)")
            }
        }
        .padding(4)
        .frame(width: 340, alignment: .leading)
        .background(p.panel, in: .rect(cornerRadius: 10))
        .overlay(RoundedRectangle(cornerRadius: 10).stroke(p.border))
        .shadow(color: .black.opacity(0.25), radius: 12, y: 6)
    }

    private func search() {
        searchTask?.cancel()
        let fragment = EmailCompose.fragment(of: text)
        guard focused, !fragment.isEmpty else { close(); return }
        let already = EmailCompose.entered(in: text)
        searchTask = Task {
            try? await Task.sleep(for: .milliseconds(150))
            guard !Task.isCancelled, let found = try? await client.searchContacts(fragment), !Task.isCancelled else { return }
            suggestions = found.flatMap { c in
                (c.emails ?? []).filter { !already.contains($0.lowercased()) }.map { Suggestion(name: c.name, email: $0) }
            }
            highlighted = nil
        }
    }

    private func move(_ delta: Int) -> KeyPress.Result {
        guard !suggestions.isEmpty else { return .ignored }
        highlighted = min(max((highlighted ?? (delta > 0 ? -1 : 0)) + delta, 0), suggestions.count - 1)
        return .handled
    }

    private func commitHighlighted(orTyped: Bool) -> KeyPress.Result {
        if let i = highlighted, suggestions.indices.contains(i) {
            commit(suggestions[i].email)
            return .handled
        }
        let typed = EmailCompose.fragment(of: text)
        if orTyped, EmailCompose.looksLikeEmail(typed) {
            commit(typed)
            return .handled
        }
        return .ignored
    }

    private func commit(_ email: String) {
        searchTask?.cancel()
        text = EmailCompose.commit(email, into: text)
        close()
    }

    private func close() {
        searchTask?.cancel()
        suggestions = []
        highlighted = nil
    }
}
