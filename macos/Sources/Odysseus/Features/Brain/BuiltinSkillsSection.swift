import AppKit
import OdysseusKit
import SwiftUI

/// "Built-in capabilities" (skills.js:463-606): the agent's native tool instructions, each
/// viewable, editable (an override saved server-wide) and revertible to the shipped text.
/// Editing is admin only on the server; a 403 shows as the save error.
struct BuiltinSkillsSection: View {
    @Environment(ThemeStore.self) private var theme
    let store: BrainStore
    @AppStorage("brain.builtinOpen") private var open = false
    @State private var items: [BuiltinSkill] = []
    @State private var expanded: String?
    @State private var detail: BuiltinSkillDetail?
    @State private var editing: String?
    @State private var reverting: String?

    var body: some View {
        let p = theme.palette
        VStack(alignment: .leading, spacing: 6) {
            Button { withAnimation(Motion.fast) { open.toggle() } } label: {
                HStack(spacing: 6) {
                    Image(systemName: "chevron.right").font(.system(size: 9, weight: .bold))
                        .rotationEffect(.degrees(open ? 90 : 0))
                    Text("Built-in capabilities").font(.ody(11, .semibold))
                    Text("\(items.count)").font(.ody(10)).foregroundStyle(p.muted)
                    Spacer()
                }
                .foregroundStyle(p.fg.opacity(0.8)).contentShape(.rect)
            }
            .buttonStyle(.plain)
            .accessibilityLabel(open ? "Hide built-in capabilities" : "Show built-in capabilities")
            if open {
                ScrollView {
                    LazyVStack(spacing: 4) { ForEach(items) { row($0) } }
                }
                .frame(maxHeight: 360)
            }
        }
        .padding(.top, 8)
        .task { await load() }
        .confirmationDialog("Revert \"\(reverting ?? "")\" to its original built-in instructions?",
                            isPresented: Binding(get: { reverting != nil }, set: { if !$0 { reverting = nil } })) {
            Button("Revert", role: .destructive) { if let name = reverting { revert(name) } }
        }
    }

    private func load() async {
        items = (try? await store.client.builtinSkills()) ?? []
    }

    private func row(_ item: BuiltinSkill) -> some View {
        let p = theme.palette
        let isOpen = expanded == item.name
        return VStack(alignment: .leading, spacing: 6) {
            Button { toggle(item.name) } label: {
                HStack(spacing: 6) {
                    Text(item.name).font(.ody(11, .medium))
                        .padding(.horizontal, 5).padding(.vertical, 1)
                        .background(p.codeBg, in: .rect(cornerRadius: 4))
                    BrainBadge(text: "built-in")
                    if item.isOverridden == true { BrainBadge(text: "edited", tint: p.accent) }
                    Spacer()
                }
                .contentShape(.rect)
            }
            .buttonStyle(.plain)
            if let d = item.description, !d.isEmpty, !isOpen {
                Text(d).font(.ody(10)).foregroundStyle(p.muted).lineLimit(1)
            }
            if isOpen { details(item, p) }
        }
        .padding(8)
        .background(p.tint(isOpen ? 5 : 2), in: .rect(cornerRadius: 6))
    }

    @ViewBuilder private func details(_ item: BuiltinSkill, _ p: Palette) -> some View {
        Text("⚠ This is a built-in capability. Editing changes how the assistant is instructed to use this native tool — it can break or alter core behaviour. Use Revert to restore the shipped default.")
            .font(.ody(10)).foregroundStyle(p.accent).fixedSize(horizontal: false, vertical: true)
        if let editing {
            BrainCodeEditor(text: Binding(get: { editing }, set: { self.editing = $0 }),
                            font: BrainCodeEditor.firaCode(11), foreground: NSColor(p.fg))
                .frame(minHeight: 200)
                .overlay(RoundedRectangle(cornerRadius: 6).stroke(p.border))
        } else if let detail, detail.name == item.name {
            ScrollView {
                Text(detail.text).font(.ody(10)).textSelection(.enabled)
                    .frame(maxWidth: .infinity, alignment: .leading).padding(8)
            }
            .frame(maxHeight: 260)
            .background(p.codeBg, in: .rect(cornerRadius: 6))
        } else {
            ProgressView().controlSize(.small)
        }
        HStack(spacing: 6) {
            if editing != nil {
                BrainToolButton(title: "Save", symbol: "checkmark", active: true) { save(item.name) }
                BrainToolButton(title: "Cancel") { editing = nil }
            } else {
                BrainToolButton(title: "Edit", symbol: "pencil") { editing = detail?.text ?? "" }
                    .disabled(detail?.name != item.name)
            }
            if item.isOverridden == true {
                BrainToolButton(title: "Revert", symbol: "arrow.counterclockwise", danger: true) { reverting = item.name }
            }
            Spacer()
        }
    }

    private func toggle(_ name: String) {
        editing = nil
        if expanded == name { expanded = nil; return }
        expanded = name
        detail = nil
        Task {
            do { detail = try await store.client.builtinSkill(name) }
            catch { store.say("Failed to load: \(AppModel.describe(error))", error: true) }
        }
    }

    private func save(_ name: String) {
        guard let text = editing, !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            store.say("Instructions can't be empty", error: true); return
        }
        Task {
            do {
                try await store.client.overrideBuiltinSkill(name, text: text)
                editing = nil
                store.say("Built-in capability updated")
                detail = try? await store.client.builtinSkill(name)
                await load()
            } catch { store.say("Save failed: \(AppModel.describe(error))", error: true) }
        }
    }

    private func revert(_ name: String) {
        Task {
            do {
                try await store.client.revertBuiltinSkill(name)
                store.say("Reverted to default")
                detail = try? await store.client.builtinSkill(name)
                await load()
            } catch { store.say("Revert failed: \(AppModel.describe(error))", error: true) }
        }
    }
}
