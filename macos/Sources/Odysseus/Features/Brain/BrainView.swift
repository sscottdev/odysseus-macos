import AppKit
import OdysseusKit
import SwiftUI

/// The Brain modal (static/index.html #memory-modal): Memories, Skills, Add and
/// Settings tabs over the memory, skills and prefs APIs.
struct BrainView: View {
    let model: AppModel
    @State private var store: BrainStore

    init(model: AppModel) {
        self.model = model
        _store = State(initialValue: BrainStore(model: model))
    }

    var body: some View {
        FeatureScreen(Feature.brain.title, symbol: Feature.brain.symbol) {
            VStack(spacing: 0) {
                BrainTabBar(store: store)
                Group {
                    switch store.tab {
                    case .memories: MemoriesTab(store: store)
                    case .skills: SkillsTab(store: store)
                    case .add: BrainAddTab(store: store)
                    case .settings: BrainSettingsTab(store: store)
                    }
                }
                .padding(.top, 12)
                .frame(maxHeight: .infinity, alignment: .top)
            }
            .padding(.horizontal, 20).padding(.bottom, 16)
            .frame(maxWidth: 780)
            .frame(maxWidth: .infinity)
            .overlay(alignment: .bottom) { BrainToast(store: store) }
        }
        .alert(store.confirm?.title ?? "", isPresented: Binding(get: { store.confirm != nil },
                                                               set: { if !$0 { store.confirm = nil } }),
               presenting: store.confirm) { c in
            Button(c.action, role: .destructive) { Task { await c.run() } }
            Button("Cancel", role: .cancel) {}
        } message: { c in
            if !c.message.isEmpty { Text(c.message) }
        }
        .task {
            await store.loadMemories()
            await store.loadPrefs()
            await store.loadSkills()
        }
    }
}

/// Web .memory-tabs: text tabs with an accent underline on the active one.
private struct BrainTabBar: View {
    @Environment(ThemeStore.self) private var theme
    let store: BrainStore

    var body: some View {
        let p = theme.palette
        HStack(spacing: 0) {
            tab(.memories, "Memories", "lightbulb", count: store.memories.count)
            tab(.skills, "Skills", "wand.and.stars", count: store.skills.count)
            tab(.add, "Add", "plus", count: nil)
            tab(.settings, "Settings", "gearshape", count: nil)
            Spacer()
        }
        .overlay(alignment: .bottom) { Rectangle().fill(p.border).frame(height: 1) }
    }

    private func tab(_ t: BrainStore.Tab, _ title: String, _ symbol: String, count: Int?) -> some View {
        let p = theme.palette
        let active = store.tab == t
        return Button {
            withAnimation(Motion.fast) { store.tab = t }
        } label: {
            HStack(spacing: 5) {
                Image(systemName: symbol).font(.system(size: 11))
                Text(title).font(.ody(12))
                if let count { Text("\(count)").font(.ody(10)).opacity(0.6) }
            }
            .foregroundStyle(active ? p.accent : p.fg)
            .opacity(active ? 1 : 0.55)
            .padding(.horizontal, 14).padding(.vertical, 8)
            .overlay(alignment: .bottom) { Rectangle().fill(active ? p.accent : .clear).frame(height: 2) }
            .contentShape(.rect)
        }
        .buttonStyle(.plain)
        .accessibilityAddTraits(active ? .isSelected : [])
    }
}

private struct BrainToast: View {
    @Environment(ThemeStore.self) private var theme
    let store: BrainStore

    var body: some View {
        let p = theme.palette
        if let toast = store.toast {
            Text(toast.text)
                .font(.ody(12))
                .foregroundStyle(toast.error ? p.accent : p.fg)
                .padding(.horizontal, 14).padding(.vertical, 8)
                .background(p.panel, in: .rect(cornerRadius: 10))
                .overlay(RoundedRectangle(cornerRadius: 10).stroke(toast.error ? p.accent.opacity(0.6) : p.border))
                .shadow(color: .black.opacity(0.2), radius: 8, y: 2)
                .padding(.bottom, 8)
                .transition(.move(edge: .bottom).combined(with: .opacity))
                .animation(Motion.fast, value: toast.text)
        }
    }
}

// MARK: - Area components (candidates for DesignSystem/)

/// Card heading: title, a muted count, and an optional on/off switch (web .admin-card h2 + .admin-switch).
struct BrainCardHeader: View {
    @Environment(ThemeStore.self) private var theme
    let title: String
    let symbol: String
    var count: String? = nil
    var toggle: Binding<Bool>? = nil
    var toggleLabel = ""

    var body: some View {
        let p = theme.palette
        HStack(spacing: 6) {
            Image(systemName: symbol).font(.system(size: 12)).foregroundStyle(p.accent)
            Text(title).font(.ody(13, .semibold))
            if let count { Text(count).font(.ody(10)).foregroundStyle(p.muted) }
            Spacer()
            if let toggle {
                Toggle(isOn: toggle) { EmptyView() }.toggleStyle(.ody).fixedSize()
                    .help(toggleLabel).accessibilityLabel(toggleLabel)
            }
        }
    }
}

/// Muted one-line description under a card heading (web .memory-desc).
struct BrainDesc: View {
    @Environment(ThemeStore.self) private var theme
    let text: String
    init(_ text: String) { self.text = text }
    var body: some View {
        Text(text).font(.ody(11)).foregroundStyle(theme.palette.muted).fixedSize(horizontal: false, vertical: true)
    }
}

/// Small lowercase pill (web .memory-cat-badge). `tint` colours it; nil is the neutral fg wash.
struct BrainBadge: View {
    @Environment(ThemeStore.self) private var theme
    let text: String
    var tint: Color? = nil
    var help: String? = nil

    var body: some View {
        let p = theme.palette
        Text(text.lowercased())
            .font(.ody(10))
            .lineLimit(1)
            .padding(.horizontal, 6).padding(.vertical, 2)
            .foregroundStyle(tint ?? p.fg.opacity(0.55))
            .background((tint ?? p.fg).opacity(tint == nil ? 0.08 : 0.15), in: .rect(cornerRadius: 4))
            .help(help ?? "")
    }
}

/// Compact toolbar button (web .memory-toolbar-btn): 11px label, optional icon, active/danger states.
struct BrainToolButton: View {
    @Environment(ThemeStore.self) private var theme
    @Environment(\.isEnabled) private var enabled
    let title: String
    var symbol: String? = nil
    var active = false
    var danger = false
    let action: () -> Void
    @State private var hover = false

    var body: some View {
        let p = theme.palette
        Button(action: action) {
            HStack(spacing: 4) {
                if let symbol { Image(systemName: symbol).font(.system(size: 10, weight: .semibold)) }
                if !title.isEmpty { Text(title).font(.ody(11)) }
            }
            .foregroundStyle(danger || active ? p.accent : p.fg.opacity(hover ? 1 : 0.8))
            .padding(.horizontal, 8).frame(height: 24)
            .background(active ? p.accent.opacity(0.12) : (hover ? p.tint(8) : p.tint(4)), in: .rect(cornerRadius: 6))
            .overlay(RoundedRectangle(cornerRadius: 6).stroke(active || danger ? p.accent.opacity(0.4) : p.border))
            .opacity(enabled ? 1 : 0.4)
            .contentShape(.rect)
        }
        .buttonStyle(.plain)
        .onHover { hover = $0 }
        .accessibilityLabel(title.isEmpty ? (symbol ?? "") : title)
    }
}

/// Plain-text code editor (Fira Code, no smart quotes/dashes/spelling), for
/// SKILL.md: frontmatter must survive editing byte for byte.
struct BrainCodeEditor: NSViewRepresentable {
    @Binding var text: String
    var font: NSFont
    var foreground: NSColor
    var placeholder = ""
    var autofocus = true

    func makeNSView(context: Context) -> NSScrollView {
        let scroll = NSTextView.scrollableTextView()
        let tv = scroll.documentView as! NSTextView
        tv.isRichText = false
        tv.allowsUndo = true
        tv.isAutomaticQuoteSubstitutionEnabled = false
        tv.isAutomaticDashSubstitutionEnabled = false
        tv.isAutomaticTextReplacementEnabled = false
        tv.isAutomaticSpellingCorrectionEnabled = false
        tv.isContinuousSpellCheckingEnabled = false
        tv.drawsBackground = false
        tv.textContainerInset = NSSize(width: 6, height: 8)
        tv.delegate = context.coordinator
        scroll.drawsBackground = false
        scroll.hasVerticalScroller = true
        tv.string = text
        tv.font = font
        tv.textColor = foreground
        tv.insertionPointColor = foreground
        tv.setAccessibilityPlaceholderValue(placeholder)
        if autofocus { DispatchQueue.main.async { tv.window?.makeFirstResponder(tv) } }
        return scroll
    }

    func updateNSView(_ scroll: NSScrollView, context: Context) {
        let tv = scroll.documentView as! NSTextView
        if tv.string != text { tv.string = text }
        tv.font = font
        tv.textColor = foreground
    }

    func makeCoordinator() -> Coordinator { Coordinator(text: $text) }

    final class Coordinator: NSObject, NSTextViewDelegate {
        var text: Binding<String>
        init(text: Binding<String>) { self.text = text }
        func textDidChange(_ note: Notification) {
            if let tv = note.object as? NSTextView { text.wrappedValue = tv.string }
        }
    }

    static func firaCode(_ size: CGFloat) -> NSFont {
        NSFontManager.shared.font(withFamily: "Fira Code", traits: [], weight: 5, size: size)
            ?? .monospacedSystemFont(ofSize: size, weight: .regular)
    }
}

/// "⋯" menu button used on memory rows and skill cards.
struct BrainKebab<Items: View>: View {
    @Environment(ThemeStore.self) private var theme
    @ViewBuilder var items: Items

    var body: some View {
        Menu { items } label: {
            Image(systemName: "ellipsis").rotationEffect(.degrees(90))
                .font(.system(size: 12, weight: .semibold))
                .foregroundStyle(theme.palette.fg.opacity(0.6))
                .frame(width: 22, height: 22)
                .contentShape(.rect)
        }
        .menuStyle(.button)
        .buttonStyle(.plain)
        .menuIndicator(.hidden)
        .fixedSize()
        .help("Actions")
        .accessibilityLabel("Actions")
    }
}
