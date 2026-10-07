import AppKit
import OdysseusKit
import SwiftUI
import UniformTypeIdentifiers

/// Add tab: a memory (+ file import/export) and a skill (URL import or by hand).
struct BrainAddTab: View {
    @Environment(ThemeStore.self) private var theme
    let store: BrainStore
    @State private var memoryText = ""
    @State private var memoryCategory = "fact"
    @State private var importURL = ""
    @State private var title = ""
    @State private var when = ""
    @State private var how = ""
    @State private var tags = ""
    @State private var picking = false

    /// memory_routes.py import allow-list.
    private static let importTypes = ["txt", "md", "pdf", "csv", "log", "json", "py", "js", "html"]
        .compactMap { UTType(filenameExtension: $0) }

    var body: some View {
        ScrollView {
            VStack(spacing: 12) {
                OdyPanel {
                    HStack(spacing: 6) {
                        BrainCardHeader(title: "Add Memory", symbol: "plus.circle")
                        if store.importing {
                            ProgressView().controlSize(.small)
                            Text("Importing").font(.ody(11))
                        } else {
                            BrainToolButton(title: "Import", symbol: "square.and.arrow.down") { picking = true }
                                .help("Import memories from a file")
                        }
                        BrainToolButton(title: "Export", symbol: "square.and.arrow.up") { Task { await store.export() } }
                            .help("Export all memories as JSON")
                    }
                    BrainDesc("Import a .txt, .md, .pdf, .csv, .log, .json, .py, .js, or .html file — the AI reads it and suggests candidate memories you can approve.")
                    HStack(spacing: 6) {
                        OdyField("Add a memory — e.g. 'I prefer concise replies'", text: $memoryText)
                            .onSubmit(addMemory)
                        CategoryPicker(category: $memoryCategory)
                        OdyButton("Add", action: addMemory)
                    }
                }
                MemoryTransferCard(store: store)
                OdyPanel {
                    BrainCardHeader(title: "Add Skill", symbol: "wand.and.stars")
                    BrainDesc("Import a skill from GitHub or skills.sh (folder with SKILL.md and optional templates).")
                    HStack(spacing: 6) {
                        OdyField("Import URL — e.g. GitHub tree link to a skill folder", text: $importURL)
                            .onSubmit(importSkill)
                        OdyButton("Import", action: importSkill)
                    }
                    BrainDesc("Or create a skill by hand — title, what it solves, and an approach.")
                    OdyField("Title — short name, e.g. “build-vllm-wheel”", text: $title).onSubmit(addSkill)
                    OdyField("When to use — what problem does this skill solve?", text: $when)
                    howEditor
                    OdyField("Tags — comma-separated, e.g. python, build, vllm", text: $tags)
                    HStack {
                        Spacer()
                        OdyButton("Add Skill", prominent: true, action: addSkill)
                    }
                }
            }
        }
        .fileImporter(isPresented: $picking, allowedContentTypes: Self.importTypes) { result in
            if case let .success(url) = result {
                Task {
                    let scoped = url.startAccessingSecurityScopedResource()
                    defer { if scoped { url.stopAccessingSecurityScopedResource() } }
                    await store.importFile(url)
                }
            }
        }
    }

    /// Multi-line, one step per line (web textarea); a plain TextField would eat Return.
    private var howEditor: some View {
        let p = theme.palette
        let prompt = "How — the approach, steps, commands, or rules to follow"
        return BrainCodeEditor(text: $how, font: BrainCodeEditor.firaCode(12), foreground: NSColor(p.fg),
                               placeholder: prompt, autofocus: false)
            .frame(height: 70)
            .overlay(alignment: .topLeading) {
                if how.isEmpty {
                    Text(prompt).font(.ody(12)).foregroundStyle(p.fg.opacity(0.35))
                        .padding(.horizontal, 11).padding(.vertical, 8).allowsHitTesting(false)
                }
            }
            .background(p.bg, in: .rect(cornerRadius: 6))
            .overlay(RoundedRectangle(cornerRadius: 6).stroke(p.border))
    }

    private func addMemory() {
        Task { if await store.addMemory(memoryText, category: memoryCategory) { memoryText = "" } }
    }

    private func importSkill() {
        Task { if await store.importSkill(importURL) { importURL = "" } }
    }

    private func addSkill() {
        Task {
            if await store.addSkill(title: title, when: when, how: how, tags: tags) {
                title = ""; when = ""; how = ""; tags = ""
            }
        }
    }
}

/// Settings tab: auto-extraction, auto-approve threshold and skill injection prefs.
struct BrainSettingsTab: View {
    @Environment(ThemeStore.self) private var theme
    @Bindable var store: BrainStore

    var body: some View {
        let p = theme.palette
        ScrollView {
            VStack(spacing: 12) {
                card("Auto-extract memories", "text.badge.plus",
                     store.prefToggle(\.autoMemory, "auto_memory", on: "Auto-extract memories enabled", off: "Auto-extract memories disabled"),
                     "Automatically extract memories from conversations.")
                card("Auto-extract skills", "wand.and.stars",
                     store.prefToggle(\.autoSkills, "auto_skills", on: "Auto-extract skills enabled", off: "Auto-extract skills disabled"),
                     "Automatically draft reusable skills from your workflows. Audit all can publish passing skills using the threshold below.",
                     "The library can grow; cleanup retires weak/duplicate skills only after review.")
                OdyPanel {
                    header("Auto-approve skills", "checkmark.seal",
                           store.prefToggle(\.autoApprove, "auto_approve_skills", on: "Auto-approve skills enabled", off: "Auto-approve skills disabled"))
                    BrainDesc("Audit all publishes passing, necessary skills at or above this confidence. Off = keep audit results as drafts unless manually approved.")
                    HStack(spacing: 8) {
                        Text("Minimum confidence").font(.ody(11)).foregroundStyle(p.muted)
                        Spacer()
                        Text(store.minConfidence >= 100 ? "All" : "≥ \(Int(store.minConfidence))%")
                            .font(.ody(11)).monospacedDigit().frame(minWidth: 42, alignment: .trailing)
                        Slider(value: $store.minConfidence, in: 50...100, step: 5) { editing in
                            guard !editing else { return }
                            let pref = store.minConfidence >= 100 ? 0 : store.minConfidence / 100
                            store.approvalThreshold = pref
                            store.savePref("skill_min_confidence", .number(pref),
                                           toast: pref == 0 ? "Skill confidence: All" : "Skill confidence ≥ \(Int(store.minConfidence))%")
                        }
                        .frame(width: 120).tint(p.accent)
                        .accessibilityLabel("Minimum confidence")
                    }
                }
                OdyPanel {
                    BrainCardHeader(title: "Inject Skills", symbol: "syringe")
                    BrainDesc("Controls how many relevant published or approved skills are added to each agent request.")
                    HStack {
                        Text("Max skills per request").font(.ody(11)).foregroundStyle(p.muted)
                        Spacer()
                        Text("\(store.maxInjected)").font(.ody(12)).monospacedDigit()
                        Stepper("Max skills to inject", value: Binding(get: { store.maxInjected }, set: { v in
                            store.maxInjected = v
                            store.savePref("skill_max_injected", .number(Double(v)),
                                           toast: v == 0 ? "No skills injected" : "Max injected skills: \(v)")
                        }), in: 0...12).labelsHidden()
                    }
                    BrainDesc("Set to 0 to disable skill injection.")
                }
            }
        }
    }

    private func header(_ title: String, _ symbol: String, _ toggle: Binding<Bool>) -> some View {
        BrainCardHeader(title: title, symbol: symbol, toggle: toggle, toggleLabel: title)
    }

    private func card(_ title: String, _ symbol: String, _ toggle: Binding<Bool>, _ lines: String...) -> some View {
        OdyPanel {
            header(title, symbol, toggle)
            ForEach(lines, id: \.self) { BrainDesc($0) }
        }
        .opacity(toggle.wrappedValue ? 1 : 0.6)
    }
}

extension BrainStore {
    /// A switch bound to a Bool pref: saves on change, reverts if the save fails.
    func prefToggle(_ kp: ReferenceWritableKeyPath<BrainStore, Bool>, _ key: String, on: String, off: String) -> Binding<Bool> {
        Binding(get: { self[keyPath: kp] }, set: { v in
            self[keyPath: kp] = v
            self.savePref(key, .bool(v), toast: v ? on : off) { self[keyPath: kp] = !v }
        })
    }
}
