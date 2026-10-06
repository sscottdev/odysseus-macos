import AppKit
import OdysseusKit
import SwiftUI

/// Skills tab (index.html skills panel, static/js/skills.js).
struct SkillsTab: View {
    @Environment(ThemeStore.self) private var theme
    @Bindable var store: BrainStore
    /// Pending Audit confirmation: which skills, and whether they were picked by hand.
    @State private var auditAsk: (names: [String], selected: Bool)?

    var body: some View {
        OdyPanel {
            BrainCardHeader(title: "Skills", symbol: "wand.and.stars",
                            count: "\(store.skills.count) skill\(store.skills.count == 1 ? "" : "s")",
                            toggle: store.prefToggle(\.skillsEnabled, "skills_enabled", on: "Skills enabled", off: "Skills disabled"),
                            toggleLabel: "Inject relevant skills into chat context")
            if let name = store.expanded, let skill = store.skills.first(where: { $0.name == name }) {
                SkillCard(store: store, skill: skill, duplicate: store.visibleDuplicates[name], expanded: true,
                          audit: audit)
            } else {
                BrainDesc("Reusable procedures the AI can call via /skill — sort by confidence to surface the proven ones.")
                toolbar
                if let st = store.audit { AuditPanel(store: store, audit: st) }
                if store.skillSelecting { bulkBar }
                Loadable(state: store.skillPhase, retry: { Task { await store.loadSkills() } }) { _ in list }
                BuiltinSkillsSection(store: store)
            }
        }
        .frame(maxHeight: .infinity, alignment: .top)
        .opacity(store.skillsEnabled ? 1 : 0.3)
        .animation(Motion.fast, value: store.skillsEnabled)
        .confirmationDialog("Audit \(auditLabel)?", isPresented: Binding(get: { auditAsk != nil }, set: { if !$0 { auditAsk = nil } }),
                            presenting: auditAsk) { ask in
            Button("Audit, skip already audited") { Task { await store.startAudit(names: ask.names, selected: ask.selected, skipAudited: true) } }
            Button("Audit all, including audited") { Task { await store.startAudit(names: ask.names, selected: ask.selected, skipAudited: false) } }
            Button("Cancel", role: .cancel) {}
        } message: { _ in
            Text("Each is tested from top to bottom, then published or moved to draft using your auto-approve confidence threshold.")
        }
    }

    private var auditLabel: String {
        guard let a = auditAsk else { return "" }
        return "\(a.names.count) \(a.selected ? "selected" : "visible") \(a.names.count == 1 ? "skill" : "skills")"
    }

    /// Asks before auditing; a running audit is just reattached (skills.js _auditAllSkills).
    private func audit(_ names: [String]?) {
        if store.audit?.status == "running" { return }
        let list = names ?? store.visibleSkills.map(\.name)
        if list.isEmpty { store.say(names == nil ? "No visible skills to audit" : "No selected skills to audit"); return }
        auditAsk = (list, names != nil)
    }

    private var toolbar: some View {
        let p = theme.palette
        return VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 6) {
                Menu {
                    Section("Sort") {
                        ForEach(SkillSort.allCases) { s in
                            Toggle(s.title, isOn: Binding(get: { store.skillSort == s }, set: { _ in store.skillSort = s }))
                        }
                    }
                    Section("Filter") {
                        ForEach(SkillFilter.options, id: \.self) { f in
                            Toggle(f.title, isOn: Binding(get: { store.skillFilter == f }, set: { _ in store.skillFilter = f }))
                        }
                    }
                } label: {
                    HStack(spacing: 5) {
                        Text(store.skillFilter == .all ? store.skillSort.title : "\(store.skillSort.title) · \(store.skillFilter.title)")
                            .font(.ody(11))
                        Image(systemName: "chevron.down").font(.system(size: 8, weight: .semibold))
                    }
                    .padding(.horizontal, 8).frame(height: 24)
                    .background(p.tint(4), in: .rect(cornerRadius: 6))
                    .overlay(RoundedRectangle(cornerRadius: 6).stroke(p.border))
                    .contentShape(.rect)
                }
                .menuStyle(.button).buttonStyle(.plain).menuIndicator(.hidden).fixedSize()
                .accessibilityLabel("Sort and filter skills")

                BrainToolButton(title: "Audit", symbol: "play.fill") { audit(nil) }
                    .help("Test every skill, auto-fix the weak ones, flag what still fails")
                BrainToolButton(title: store.skillSelecting ? "Cancel" : "Select",
                                symbol: store.skillSelecting ? "xmark" : "smallcircle.filled.circle",
                                active: store.skillSelecting) {
                    store.skillSelecting.toggle()
                    store.skillSelected = []
                }
                .disabled(store.visibleSkills.isEmpty && !store.skillSelecting)
                .help("Select multiple skills")
                Spacer()
            }
            OdyField("Search skills…", text: $store.skillSearch)
        }
    }

    private var bulkBar: some View {
        let visible = store.visibleSkills.map(\.name)
        let all = !visible.isEmpty && visible.allSatisfy(store.skillSelected.contains)
        let anyDraft = store.skillSelected.contains { n in store.skills.first { $0.name == n }?.isPublished == false }
        let nonPassing = store.nonPassingSelected.count
        return HStack(spacing: 6) {
            Toggle("All", isOn: Binding(get: { all }, set: { on in
                if on { store.skillSelected.formUnion(visible) } else { store.skillSelected.subtract(visible) }
            }))
            .toggleStyle(.checkbox).font(.ody(11))
            Text("\(store.skillSelected.count) Selected").font(.ody(11))
            Spacer()
            BrainToolButton(title: "Approve", symbol: "checkmark") { Task { await store.bulkPublish() } }
                .disabled(!anyDraft).help("Publish selected drafts")
            BrainToolButton(title: "Audit", symbol: "play.fill") {
                let names = store.visibleSkills.map(\.name).filter(store.skillSelected.contains)
                store.skillSelecting = false
                store.skillSelected = []
                audit(names)
            }
            .disabled(store.skillSelected.isEmpty).help("Audit selected skills")
            BrainToolButton(title: "Delete non passing", symbol: "trash", danger: true) {
                store.askBulkDeleteSkills(nonPassingOnly: true)
            }
            .disabled(nonPassing == 0)
            .help(nonPassing > 0 ? "Delete \(nonPassing) selected non-passing \(nonPassing == 1 ? "skill" : "skills")" : "No selected non-passing skills")
            BrainToolButton(title: "Delete", symbol: "trash", danger: true) { store.askBulkDeleteSkills(nonPassingOnly: false) }
                .disabled(store.skillSelected.isEmpty)
            BrainToolButton(title: "", symbol: "xmark") {
                store.skillSelecting = false
                store.skillSelected = []
            }
            .help("Cancel")
        }
        .padding(.horizontal, 8).padding(.vertical, 6)
        .background(theme.palette.tint(5), in: .rect(cornerRadius: 6))
    }

    @ViewBuilder private var list: some View {
        let items = store.visibleSkills
        let dups = store.visibleDuplicates
        if items.isEmpty {
            Text(store.skills.isEmpty ? "No skills yet, use agent for it to auto extract them." : "No matches.")
                .font(.ody(11)).foregroundStyle(theme.palette.fg.opacity(0.4))
                .frame(maxWidth: .infinity).padding(.vertical, 24)
        } else {
            ScrollView {
                LazyVStack(spacing: 6) {
                    ForEach(items) { s in
                        SkillCard(store: store, skill: s, duplicate: dups[s.name], expanded: false, audit: audit)
                    }
                }
                .padding(.vertical, 2)
            }
        }
    }
}

/// A skill (web .skill-card): collapsed bar, or the open card with its SKILL.md,
/// editor or test run filling the panel.
private struct SkillCard: View {
    @Environment(ThemeStore.self) private var theme
    let store: BrainStore
    let skill: Skill
    let duplicate: DuplicateInfo?
    let expanded: Bool
    let audit: ([String]?) -> Void
    @State private var hover = false

    var body: some View {
        let p = theme.palette
        let auditing = store.audit?.status == "running" && store.audit?.current == skill.name
        VStack(alignment: .leading, spacing: 10) {
            header
            if expanded {
                Group {
                    if store.showingTest == skill.name {
                        SkillTestView(store: store, name: skill.name)
                    } else if store.editDraft != nil {
                        BrainCodeEditor(text: Binding(get: { store.editDraft ?? "" }, set: { store.editDraft = $0 }),
                                        font: BrainCodeEditor.firaCode(12), foreground: NSColor(p.fg))
                            .background(p.codeBg, in: .rect(cornerRadius: 6))
                            .overlay(RoundedRectangle(cornerRadius: 6).stroke(p.accent.opacity(0.4)))
                    } else {
                        ScrollView {
                            Text(store.markdown[skill.name] ?? "Loading…")
                                .font(.ody(12)).textSelection(.enabled)
                                .frame(maxWidth: .infinity, alignment: .topLeading).padding(10)
                        }
                        .background(p.codeBg, in: .rect(cornerRadius: 6))
                    }
                }
                .frame(maxHeight: .infinity)
                if store.showingTest != skill.name { footer }
            }
        }
        .padding(.horizontal, 10).padding(.vertical, 8)
        .frame(maxHeight: expanded ? .infinity : nil, alignment: .top)
        .background(p.tint(hover && !expanded ? 5 : 3), in: .rect(cornerRadius: 8))
        .overlay(RoundedRectangle(cornerRadius: 8).stroke(auditing ? p.accent : (hover ? p.tint(16) : p.border)))
        .contentShape(.rect)
        .onTapGesture {
            if store.skillSelecting { toggleSelected() }
            else if !expanded || store.editDraft == nil { Task { await store.toggleExpanded(skill.name) } }
        }
        .onHover { hover = $0 }
        .contextMenu { if !store.skillSelecting { menuItems } }
    }

    private func toggleSelected() {
        if store.skillSelected.contains(skill.name) { store.skillSelected.remove(skill.name) }
        else { store.skillSelected.insert(skill.name) }
    }

    private var header: some View {
        let p = theme.palette
        let conf = Brain.confidencePercent(skill)
        return HStack(alignment: .top, spacing: 8) {
            if store.skillSelecting {
                Toggle("", isOn: Binding(get: { store.skillSelected.contains(skill.name) }, set: { _ in toggleSelected() }))
                    .toggleStyle(.checkbox).labelsHidden().accessibilityLabel("Select skill")
            }
            VStack(alignment: .leading, spacing: 3) {
                HStack(spacing: 6) {
                    Text(skill.name).font(.ody(12, .semibold)).foregroundStyle(p.accent)
                    if store.isTesting(skill.name) { ProgressView().controlSize(.mini) }
                }
                if let d = skill.description, !d.isEmpty {
                    Text(d).font(.ody(11)).foregroundStyle(p.muted).lineLimit(expanded ? nil : 2)
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            FlowPills(skill: skill, duplicate: duplicate)
            HStack(spacing: 3) {
                if skill.auditVerdict == "pass" {
                    Image(systemName: "checkmark").font(.system(size: 9, weight: .bold)).foregroundStyle(.green)
                        .help("Passed an automated test")
                }
                if skill.auditByTeacher == true {
                    Image(systemName: "graduationcap").font(.system(size: 10))
                        .help("Teacher rewrote this skill; audit model passed after the rewrite")
                }
                Text("\(conf)%").foregroundStyle(Self.confidenceColor(conf))
                Text("· \(skill.uses ?? 0)u").foregroundStyle(p.muted)
            }
            .font(.ody(10)).fixedSize()
            if expanded {
                OdyIconButton(symbol: "chevron.up", label: "Collapse") { store.collapse() }
            }
            if !store.skillSelecting { BrainKebab { menuItems } }
        }
    }

    /// skills.js _confColor: hue 120→0 as confidence falls 90%→50%.
    static func confidenceColor(_ conf: Int) -> Color {
        let hue = max(0, min(120, Double(conf - 50) / 40 * 120))
        return Color(hue: hue / 360, saturation: 0.82, brightness: 0.71)
    }

    @ViewBuilder private var menuItems: some View {
        if skill.isPublished {
            Button { Task { await store.setStatus(skill.name, published: false) } } label: { Label("Unpublish", systemImage: "arrow.uturn.down") }
        } else {
            Button { Task { await store.setStatus(skill.name, published: true) } } label: { Label("Publish", systemImage: "checkmark") }
        }
        Button {
            store.skillSelecting = true
            store.skillSelected = [skill.name]
        } label: { Label("Select", systemImage: "smallcircle.filled.circle") }
        Button { Task { await store.startEditing(skill.name) } } label: { Label("Edit", systemImage: "square.and.pencil") }
        Button { Task { await store.test(skill.name) } } label: { Label("Test", systemImage: "play") }
        Button { audit(nil) } label: { Label("Audit", systemImage: "play.square.stack") }
        Divider()
        Button(role: .destructive) { store.askDeleteSkill(skill.name) } label: { Label("Delete", systemImage: "trash") }
    }

    private var footer: some View {
        HStack(spacing: 6) {
            if skill.isPublished {
                BrainToolButton(title: "Unpublish", symbol: "arrow.uturn.down") { Task { await store.setStatus(skill.name, published: false) } }
                    .help("Move back to draft")
            } else {
                BrainToolButton(title: "Publish", symbol: "checkmark", active: true) { Task { await store.setStatus(skill.name, published: true) } }
                    .help("Publish — appears in the skills index")
            }
            Spacer()
            if store.editDraft != nil {
                BrainToolButton(title: "Cancel") { store.editDraft = nil }
                BrainToolButton(title: "Save", symbol: "square.and.arrow.down", active: true) { Task { await store.saveEdit(skill.name) } }
                    .keyboardShortcut("s", modifiers: .command)
            } else {
                BrainToolButton(title: "Test", symbol: "play.fill") { Task { await store.test(skill.name) } }
                    .help("Test this skill — run it + AI judge")
                BrainToolButton(title: "Edit", symbol: "square.and.pencil") { Task { await store.startEditing(skill.name) } }
            }
            BrainToolButton(title: "Delete", symbol: "trash", danger: true) { store.askDeleteSkill(skill.name) }
        }
    }
}

/// Status, source, audit-model, necessity and duplicate pills (skills.js card header).
private struct FlowPills: View {
    @Environment(ThemeStore.self) private var theme
    let skill: Skill
    let duplicate: DuplicateInfo?

    var body: some View {
        let p = theme.palette
        HStack(spacing: 4) {
            BrainBadge(text: skill.status ?? "draft", tint: skill.isPublished ? p.accent : nil)
            if skill.source == "teacher-escalation" {
                BrainBadge(text: "teacher-created", tint: .orange, help: "Created by teacher escalation: \(skill.teacherModel ?? "teacher")")
            }
            if let w = skill.auditWorkerModel, !w.isEmpty {
                BrainBadge(text: "audit", help: "Last audited by default audit model: \(w)")
            }
            if skill.auditByTeacher == true || !(skill.auditTeacherModel ?? "").isEmpty {
                BrainBadge(text: "teacher-fixed", tint: .orange,
                           help: "Teacher rewrote this skill; audit model passed after the rewrite." + (skill.auditTeacherModel.map { " Teacher: \($0)" } ?? ""))
            }
            if let kind = Brain.necessity(skill, duplicate: duplicate) {
                let label = switch kind {
                case .duplicate: duplicate.map { "duplicate #\($0.group)" } ?? "duplicate"
                case .trivial: "generic"
                case .irrelevant: "possibly-irrelevant"
                }
                BrainBadge(text: label, tint: .orange, help: necessityHelp)
            }
            if let d = duplicate {
                BrainBadge(text: d.keep ? "recommended" : "lower-priority", tint: d.keep ? .green : nil,
                           help: d.keep ? "Best duplicate candidate by published status, uses, confidence, and specificity"
                                        : "Lower-priority duplicate. Suggested keeper: \(d.keepName)")
            }
        }
        .fixedSize()
    }

    private var necessityHelp: String {
        if let d = duplicate { return "Duplicate group #\(d.group). Recommended keep: \(d.keepName). Group: \(d.names.joined(separator: ", "))" }
        let nec = skill.necessity
        let dup = (nec?.redundantWith ?? []).filter { !$0.isEmpty }
        return (nec?.reason ?? "May not be worth keeping") + (dup.isEmpty ? "" : " | overlaps: " + dup.joined(separator: ", "))
    }
}

/// A skill's test run: live log, tool-approval prompt, then the judge's verdict (skills.js _renderTestLog).
private struct SkillTestView: View {
    @Environment(ThemeStore.self) private var theme
    let store: BrainStore
    let name: String

    var body: some View {
        let p = theme.palette
        let job = store.tests[name]
        VStack(alignment: .leading, spacing: 8) {
            ScrollViewReader { proxy in
                ScrollView {
                    VStack(alignment: .leading, spacing: 4) {
                        if let err = store.testErrors[name] {
                            Text(err).foregroundStyle(p.accent)
                        } else if let job {
                            ForEach(Array((job.log ?? []).enumerated()), id: \.offset) { _, ev in line(ev) }
                            if job.status == "awaiting_approval", let a = job.approval { approval(a) }
                            if job.status == "running" {
                                Text("…running (you can close this — it keeps going)").foregroundStyle(p.muted)
                            }
                        } else {
                            Text("Starting test…").foregroundStyle(p.muted)
                        }
                        Color.clear.frame(height: 1).id("end")
                    }
                    .font(.ody(11)).textSelection(.enabled)
                    .frame(maxWidth: .infinity, alignment: .leading).padding(10)
                }
                .background(p.codeBg, in: .rect(cornerRadius: 6))
                .onChange(of: job?.log?.count) { proxy.scrollTo("end", anchor: .bottom) }
            }
            if let job, job.status == "done", let v = job.verdict { verdict(v, job: job) }
            else {
                HStack {
                    Spacer()
                    BrainToolButton(title: "Back to SKILL.md") { store.showingTest = nil }
                }
            }
        }
    }

    @ViewBuilder private func line(_ ev: SkillTest.Event) -> some View {
        let p = theme.palette
        switch ev.type {
        case "skill_test_start":
            Text("Task: \(ev.task ?? "")").font(.ody(11, .semibold))
            Text("Model: \(ev.model ?? "")").foregroundStyle(p.muted)
        case "agent_step": Text("— round \(ev.round ?? 0) —").foregroundStyle(p.muted)
        case "tool_start": Text("▸ \(ev.tool ?? "")  \(String((ev.command ?? "").prefix(200)))").foregroundStyle(p.accent)
        case "tool_output": Text(String((ev.output ?? "").prefix(500))).foregroundStyle(p.fg.opacity(0.7))
        case "approval_granted", "approval_denied": Text(ev.text ?? "").foregroundStyle(p.muted)
        case "say": Text(ev.text ?? "")
        case "evaluating": Text("Evaluating run…").foregroundStyle(p.muted)
        case "error": Text("Error: \(ev.error ?? "run failed")").foregroundStyle(p.accent)
        default: EmptyView()
        }
    }

    private func approval(_ a: SkillTest.Approval) -> some View {
        let p = theme.palette
        let action = a.action.map { act in
            [act.tool ?? "tool", act.content ?? "", act.effects.map { "Effects: \($0.joined(separator: ", "))" } ?? "",
             act.workspace.map { "Workspace: \($0)" } ?? "", act.digest.map { "Approval fingerprint: \($0)" } ?? ""]
                .filter { !$0.isEmpty }.joined(separator: "\n")
        }
        return VStack(alignment: .leading, spacing: 6) {
            Text(a.question ?? "Allow this exact action once?").foregroundStyle(p.muted)
            if let action { Text(action).padding(6).background(p.tint(5), in: .rect(cornerRadius: 4)) }
            HStack {
                Spacer()
                OdyButton("Deny") { Task { await store.answerTest(name, approve: false) } }
                OdyButton("Allow once", prominent: true) { Task { await store.answerTest(name, approve: true) } }
            }
        }
        .padding(8).overlay(RoundedRectangle(cornerRadius: 6).stroke(p.accent.opacity(0.4)))
    }

    private func verdict(_ v: SkillVerdict, job: SkillTest) -> some View {
        let p = theme.palette
        let kind = v.verdict ?? "unknown"
        let label = ["pass": "PASS", "needs_work": "NEEDS WORK", "fail": "FAIL", "inconclusive": "INCONCLUSIVE"][kind] ?? "UNCLEAR"
        let color: Color = kind == "pass" ? .green : (kind == "fail" ? .red : .orange)
        let conf = v.confidence.map { "\(Int(($0 * 100).rounded()))%" }
        let published = store.skills.first { $0.name == name }?.isPublished == true
        return VStack(alignment: .leading, spacing: 6) {
            HStack(alignment: .firstTextBaseline, spacing: 8) {
                Text(label + (conf.map { " · \($0)" } ?? "")).font(.ody(11, .semibold)).foregroundStyle(color)
                    .padding(.horizontal, 6).padding(.vertical, 2).background(color.opacity(0.15), in: .rect(cornerRadius: 4))
                Text(v.summary ?? "").font(.ody(11)).fixedSize(horizontal: false, vertical: true)
            }
            ForEach(v.issues ?? [], id: \.self) { Text("• \($0)").font(.ody(11)).foregroundStyle(p.muted) }
            HStack(spacing: 6) {
                BrainToolButton(title: published ? "Approved" : "Approve", active: !published && kind == "pass") {
                    Task { await store.setStatus(name, published: !published) }
                }
                .help(published ? "Already approved — click to unpublish" : "Publish — appears in the skills index")
                Spacer()
                BrainToolButton(title: "Retry") { Task { await store.test(name, fresh: true) } }.help("Run the test again")
                BrainToolButton(title: "Copy") { copy(v, job: job, label: label, conf: conf) }.help("Copy the run output + verdict")
                BrainToolButton(title: "Edit") { Task { await store.startEditing(name) } }
                BrainToolButton(title: "Delete", symbol: "trash", danger: true) { store.askDeleteSkill(name) }
                BrainToolButton(title: "", symbol: "doc.text") { store.showingTest = nil }.help("Back to SKILL.md")
            }
        }
    }

    private func copy(_ v: SkillVerdict, job: SkillTest, label: String, conf: String?) {
        let log = (job.log ?? []).compactMap { ev -> String? in
            switch ev.type {
            case "skill_test_start": "Task: \(ev.task ?? "")\nModel: \(ev.model ?? "")"
            case "agent_step": "— round \(ev.round ?? 0) —"
            case "tool_start": "▸ \(ev.tool ?? "")  \(ev.command ?? "")"
            case "tool_output": ev.output
            case "say", "approval_granted", "approval_denied": ev.text
            case "error": "Error: \(ev.error ?? "run failed")"
            default: nil
            }
        }.joined(separator: "\n")
        let issues = (v.issues ?? []).isEmpty ? "" : "\nIssues:\n- " + (v.issues ?? []).joined(separator: "\n- ")
        let text = log + "\n\n=== Eval: \(label)\(conf.map { " (\($0))" } ?? "") ===\n\(v.summary ?? "")" + issues
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(text, forType: .string)
        store.say("Copied")
    }
}

/// Audit-all progress (skills.js _renderAuditPanel).
private struct AuditPanel: View {
    @Environment(ThemeStore.self) private var theme
    let store: BrainStore
    let audit: SkillAudit

    var body: some View {
        let p = theme.palette
        let done = audit.done ?? 0, total = audit.total ?? 0
        let running = audit.status == "running"
        let head = running ? "Auditing \(done)/\(total)" + (audit.current.map { " — \($0)" } ?? "")
            : audit.status == "cancelled" ? "Audit cancelled — \(done)/\(total)"
            : "Audit complete — \(total) skill\(total == 1 ? "" : "s")"
        var counts: [String: Int] = [:]
        for r in audit.results ?? [] { counts[r.result ?? "", default: 0] += 1 }
        let summary = counts.sorted { $0.key < $1.key }.map { "\($0.value) \($0.key.replacingOccurrences(of: "_", with: " "))" }
            .joined(separator: " · ")
        return VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 8) {
                Text(head).font(.ody(11, .semibold))
                if running { ProgressView().controlSize(.mini) }
                Spacer()
                if running { BrainToolButton(title: "Cancel") { Task { await store.cancelAudit() } } }
                else { BrainToolButton(title: "Close") { store.closeAudit() } }
            }
            ProgressView(value: total > 0 ? Double(done) / Double(total) : 0).tint(p.accent)
            if !summary.isEmpty {
                Text(summary + (audit.teacher.map { " · teacher: \($0)" } ?? "")).font(.ody(10)).foregroundStyle(p.muted)
            }
            ScrollView {
                VStack(alignment: .leading, spacing: 2) {
                    ForEach(Array((audit.log ?? []).suffix(40).enumerated()), id: \.offset) { _, l in Text(l) }
                }
                .font(.ody(10)).foregroundStyle(p.fg.opacity(0.7)).frame(maxWidth: .infinity, alignment: .leading)
            }
            .defaultScrollAnchor(.bottom)
            .frame(maxHeight: 110)
        }
        .padding(8)
        .background(p.tint(4), in: .rect(cornerRadius: 6))
        .overlay(RoundedRectangle(cornerRadius: 6).stroke(p.border))
    }
}
