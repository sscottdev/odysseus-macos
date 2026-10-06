import AppKit
import Foundation
import Observation
import OdysseusKit

/// State and server calls behind the Brain screen (static/js/memory.js, skills.js).
@MainActor @Observable
final class BrainStore {
    enum Tab: String, CaseIterable { case memories, skills, add, settings }

    /// A pending destructive action, shown as one alert (web: uiModule.styledConfirm).
    struct Confirm: Identifiable {
        let id = UUID()
        var title: String
        var message: String
        var action: String
        var run: @MainActor () async -> Void
    }

    /// Import review list (memory.js handleImportFile).
    struct Review {
        struct Item: Identifiable { let id = UUID(); var text: String; var category: String }
        var filename: String
        var items: [Item]
    }

    let model: AppModel
    var client: OdysseusClient { model.client }

    var tab: Tab = .memories
    var toast: (text: String, error: Bool)?
    var confirm: Confirm?

    init(model: AppModel) { self.model = model }

    func say(_ text: String, error: Bool = false) {
        toast = (text, error)
        Task {
            try? await Task.sleep(for: .seconds(error ? 4 : 2.5))
            if toast?.text == text { toast = nil }
        }
    }

    private func fail(_ prefix: String, _ error: Error) { say("\(prefix): \(AppModel.describe(error))", error: true) }

    // MARK: - Memories

    var memories: [Memory] = []
    var memoryPhase: LoadState<Void> = .loading
    var memorySearch = ""
    var memoryCategory = "all"
    var memorySort: MemorySort = .newest
    var memorySelecting = false
    var memorySelected: Set<String> = []
    var editingMemory: String?
    var tidying = false
    var importing = false
    var review: Review?

    var visibleMemories: [Memory] {
        Brain.filter(memories, search: memorySearch, category: memoryCategory, sort: memorySort)
    }

    /// "N memories" or "shown/total memories" (memory.js updateMemoryCount).
    var memoryCountLabel: String {
        let total = memories.count, shown = visibleMemories.count
        let num = shown == total ? "\(total)" : "\(shown)/\(total)"
        return "\(num) \(total == 1 && shown == total ? "memory" : "memories")"
    }

    func loadMemories() async {
        do {
            memories = try await client.memories()
            memoryPhase = .loaded(())
            if !Brain.categories(in: memories).contains(memoryCategory) { memoryCategory = "all" }
        } catch {
            if case .loading = memoryPhase { memoryPhase = .failed(AppModel.describe(error)) }
            else { fail("Failed to load memories", error) }
        }
    }

    @discardableResult
    func addMemory(_ text: String, category: String) async -> Bool {
        let text = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty else { say("Memory text cannot be empty", error: true); return false }
        do {
            try await client.addMemory(text: text, category: category)
            await loadMemories()
            say("Memory added")
            return true
        } catch { fail("Failed to add memory", error); return false }
    }

    func saveEdit(_ memory: Memory, text: String, category: String) async {
        let text = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty else { return }
        defer { editingMemory = nil }
        guard text != memory.text || category != (memory.category ?? "fact") else { return }
        do {
            try await client.updateMemory(id: memory.id, text: text, category: category)
            await loadMemories()
            say("Memory updated")
        } catch { fail("Failed to update memory", error) }
    }

    func setPinned(_ memory: Memory, _ pinned: Bool) async {
        do {
            try await client.pinMemory(id: memory.id, pinned: pinned)
            if let i = memories.firstIndex(where: { $0.id == memory.id }) { memories[i].pinned = pinned }
            say(pinned ? "Pinned — always in context" : "Unpinned — RAG only")
        } catch { fail("Failed to update pin", error) }
    }

    func askDelete(_ memory: Memory) {
        confirm = Confirm(title: "Delete this memory?", message: "“\(memory.text)”", action: "Delete") { [self] in
            do {
                try await client.deleteMemory(id: memory.id)
                await loadMemories()
                say("Memory deleted")
            } catch { fail("Failed to delete memory", error) }
        }
    }

    func askBulkDelete() {
        let ids = memorySelected
        guard !ids.isEmpty else { return }
        confirm = Confirm(title: "Delete \(ids.count) \(ids.count == 1 ? "memory" : "memories")?", message: "",
                          action: "Delete") { [self] in
            var deleted = 0
            for id in ids where (try? await client.deleteMemory(id: id)) != nil { deleted += 1 }
            memorySelecting = false
            memorySelected = []
            await loadMemories()
            say("Deleted \(deleted) \(deleted == 1 ? "memory" : "memories")")
        }
    }

    func tidy() async {
        tidying = true
        defer { tidying = false }
        do {
            let r = try await client.tidyMemories()
            if r.removed == 0 { say("Already clean"); return }
            await loadMemories()
            say("Tidied: \(r.removed) removed (\(r.before) → \(r.after))")
        } catch { fail("Tidy failed", error) }
    }

    func importFile(_ url: URL) async {
        importing = true
        defer { importing = false }
        do {
            let r = try await client.importMemories(file: url, sessionID: model.selectedSessionID)
            review = Review(filename: r.filename ?? url.lastPathComponent,
                            items: r.suggestions.filter { !$0.text.isEmpty }.map { .init(text: $0.text, category: $0.category) })
            tab = .memories
        } catch { fail("Import failed", error) }
    }

    func saveSuggestion(_ item: Review.Item) async {
        do {
            try await client.addMemory(text: item.text, category: item.category)
            review?.items.removeAll { $0.id == item.id }
            say("Saved to memory")
        } catch { fail("Failed to save", error) }
    }

    func saveAllSuggestions() async {
        guard let items = review?.items else { return }
        var saved = 0
        for item in items where (try? await client.addMemory(text: item.text, category: item.category)) != nil { saved += 1 }
        review = nil
        await loadMemories()
        say("Saved \(saved) memories")
    }

    /// Writes every memory (all server fields) to a JSON file the user picks.
    func export() async {
        guard !memories.isEmpty else { say("No memories to export"); return }
        do {
            let data = try await client.memoriesExport()
            let panel = NSSavePanel()
            panel.nameFieldStringValue = "memories.json"
            panel.allowedContentTypes = [.json]
            guard panel.runModal() == .OK, let url = panel.url else { return }
            try data.write(to: url)
            say("Exported \(memories.count) memories")
        } catch { fail("Export failed", error) }
    }

    // MARK: - Skills

    var skills: [Skill] = []
    var skillPhase: LoadState<Void> = .loading
    var skillSearch = ""
    var skillSort: SkillSort = .confidence
    var skillFilter: SkillFilter = .all
    var skillSelecting = false
    var skillSelected: Set<String> = []
    var approvalThreshold = 0.85

    /// The open card (web: one .doclib-card-expanded at a time).
    var expanded: String?
    var markdown: [String: String] = [:]
    var editDraft: String?
    var tests: [String: SkillTest] = [:]
    var testErrors: [String: String] = [:]
    var showingTest: String?
    var audit: SkillAudit?

    @ObservationIgnored private var testPolls: [String: Task<Void, Never>] = [:]
    @ObservationIgnored private var auditPoll: Task<Void, Never>?

    var visibleSkills: [Skill] { Brain.filter(skills, search: skillSearch, sort: skillSort, filter: skillFilter) }
    var visibleDuplicates: [String: DuplicateInfo] { Brain.duplicates(visibleSkills) }

    var nonPassingSelected: [Skill] {
        Brain.nonPassing(skills, selected: skillSelected, threshold: approvalThreshold, duplicates: visibleDuplicates)
    }

    func loadSkills() async {
        do {
            var seen = Set<String>()
            skills = try await client.skills().filter { seen.insert($0.name.lowercased()).inserted }
            skillPhase = .loaded(())
            if let raw = try? await client.pref("skill_min_confidence").doubleValue { approvalThreshold = min(1, max(0, raw)) }
            if expanded.map({ name in !skills.contains { $0.name == name } }) == true { collapse() }
            if audit == nil, let st = try? await client.skillAuditStatus(), st.status == "running" { attachAudit(st) }
        } catch {
            if case .loading = skillPhase { skillPhase = .failed(AppModel.describe(error)) }
            else { fail("Failed to load skills", error) }
        }
    }

    func toggleExpanded(_ name: String) async {
        if expanded == name { collapse(); return }
        collapse()
        expanded = name
        if markdown[name] == nil { await fetchMarkdown(name) }
    }

    func collapse() {
        expanded = nil
        editDraft = nil
        showingTest = nil
    }

    private func fetchMarkdown(_ name: String) async {
        do { markdown[name] = try await client.skillMarkdown(name: name) }
        catch { markdown[name] = "Failed to load SKILL.md" }
    }

    func startEditing(_ name: String) async {
        if expanded != name { await toggleExpanded(name) }
        showingTest = nil
        editDraft = markdown[name] ?? ""
    }

    func saveEdit(_ name: String) async {
        guard let draft = editDraft else { return }
        do {
            try await client.saveSkillMarkdown(name: name, markdown: draft)
            markdown[name] = draft
            editDraft = nil
            say("Saved")
            await loadSkills()
        } catch { fail("Save failed", error) }
    }

    func setStatus(_ name: String, published: Bool) async {
        do {
            try await client.setSkillStatus(name: name, status: published ? "published" : "draft")
            await loadSkills()
            say(published ? "Skill approved" : "Skill moved to draft")
        } catch { fail("Update failed", error) }
    }

    func askDeleteSkill(_ name: String) {
        confirm = Confirm(title: "Delete skill “\(name)”?", message: "This removes the SKILL.md.", action: "Delete") { [self] in
            do {
                try await client.deleteSkill(name: name)
                markdown[name] = nil
                testPolls[name]?.cancel()
                if expanded == name { collapse() }
                await loadSkills()
                say("Skill deleted")
            } catch { fail("Delete failed", error) }
        }
    }

    func addSkill(title: String, when: String, how: String, tags: String) async -> Bool {
        let title = title.trimmingCharacters(in: .whitespaces)
        guard !title.isEmpty else { say("Description (or name) is required", error: true); return false }
        do {
            try await client.addSkill(NewSkill(name: title, description: title,
                                               whenToUse: when.trimmingCharacters(in: .whitespaces),
                                               procedure: Brain.procedure(from: how), tags: Brain.tags(from: tags)))
            await loadSkills()
            say("Skill added (draft)")
            return true
        } catch { fail("Failed to add skill", error); return false }
    }

    func importSkill(_ url: String) async -> Bool {
        let url = url.trimmingCharacters(in: .whitespaces)
        guard !url.isEmpty else { say("Paste a GitHub or skills.sh URL first", error: true); return false }
        do {
            let r = try await client.importSkill(url: url)
            await loadSkills()
            say("Imported \(r.name) (\(r.files) file(s))")
            tab = .skills
            await toggleExpanded(r.name)
            return true
        } catch { fail("Import failed", error); return false }
    }

    // MARK: Test (sandbox agent run + AI judge)

    /// Shows the skill's test; starts a run unless one exists (or `fresh` forces a new one).
    func test(_ name: String, fresh: Bool = false) async {
        if expanded != name { await toggleExpanded(name) }
        editDraft = nil
        showingTest = name
        var job = fresh ? nil : try? await client.skillTestStatus(name: name)
        if job == nil || job?.status == "none" {
            tests[name] = nil
            testErrors[name] = nil
            do {
                try await client.startSkillTest(name: name, model: model.model?.name, endpointURL: model.model?.endpoint.url)
                job = try await client.skillTestStatus(name: name)
            } catch {
                testErrors[name] = "Test failed: \(AppModel.describe(error))"
                return
            }
        }
        tests[name] = job
        pollTest(name)
    }

    private func pollTest(_ name: String) {
        guard tests[name]?.status == "running", testPolls[name] == nil else { return }
        testPolls[name] = Task { [weak self] in
            while !Task.isCancelled {
                try? await Task.sleep(for: .seconds(1.3))
                guard let self, let s = try? await self.client.skillTestStatus(name: name) else { continue }
                self.tests[name] = s
                if s.status != "running" { break }
            }
            self?.testPolls[name] = nil
            await self?.loadSkills()
        }
    }

    func answerTest(_ name: String, approve: Bool) async {
        guard let id = tests[name]?.approval?.approvalId else { return }
        do {
            try await client.answerSkillTest(name: name, approvalID: id, decision: approve ? "approve" : "deny")
            await test(name)
        } catch { fail("Approval failed", error) }
    }

    func isTesting(_ name: String) -> Bool {
        tests[name]?.status == "running" || (audit?.status == "running" && audit?.current == name)
    }

    // MARK: Audit all

    func startAudit(names: [String], selected: Bool, skipAudited: Bool) async {
        guard !names.isEmpty else { say(selected ? "No selected skills to audit" : "No visible skills to audit"); return }
        do {
            try await client.startSkillAudit(names: names, selected: selected, skipAudited: skipAudited)
            attachAudit(try await client.skillAuditStatus())
        } catch { fail("Audit failed", error) }
    }

    private func attachAudit(_ st: SkillAudit) {
        audit = st
        auditPoll?.cancel()
        guard st.status == "running" else { return }
        auditPoll = Task { [weak self] in
            while !Task.isCancelled {
                try? await Task.sleep(for: .seconds(1.5))
                guard let self, let s = try? await self.client.skillAuditStatus() else { continue }
                guard self.audit != nil else { return }
                self.audit = s
                self.mergeAudit(s)
                if s.status != "running" { await self.loadSkills(); return }
            }
        }
    }

    /// Folds per-skill results into the list as they land (skills.js _applyAuditResults).
    private func mergeAudit(_ st: SkillAudit) {
        for r in st.results ?? [] {
            guard let state = r.skillState, let i = skills.firstIndex(where: { $0.name == state.name }) else { continue }
            skills[i] = state.merged(over: skills[i])
        }
    }

    func cancelAudit() async {
        try? await client.cancelSkillAudit()
        auditPoll?.cancel()
        if let s = try? await client.skillAuditStatus() {
            audit = s
            if s.status == "none" { audit?.status = "cancelled" }
        }
    }

    func closeAudit() {
        auditPoll?.cancel()
        audit = nil
    }

    // MARK: Bulk

    func askBulkDeleteSkills(nonPassingOnly: Bool) {
        let names = nonPassingOnly ? nonPassingSelected.map(\.name) : Array(skillSelected)
        guard !names.isEmpty else { say("No selected non-passing skills"); return }
        let n = names.count, noun = n == 1 ? "skill" : "skills"
        let message = nonPassingOnly
            ? "This removes duplicates, generic/irrelevant skills, failed audits, and anything below \(Int(approvalThreshold * 100))%."
            : "This removes their SKILL.md files."
        confirm = Confirm(title: nonPassingOnly ? "Delete \(n) selected non-passing \(noun)?" : "Delete \(n) \(noun)?",
                          message: message, action: nonPassingOnly ? "Delete non passing" : "Delete") { [self] in
            var deleted = 0
            for name in names where (try? await client.deleteSkill(name: name)) != nil {
                deleted += 1
                markdown[name] = nil
            }
            skillSelecting = false
            skillSelected = []
            collapse()
            await loadSkills()
            say(nonPassingOnly ? "Deleted \(deleted) non-passing" : "Deleted \(deleted)")
        }
    }

    func bulkPublish() async {
        var published = 0
        for name in skillSelected where skills.first(where: { $0.name == name })?.isPublished == false {
            if (try? await client.setSkillStatus(name: name, status: "published")) != nil { published += 1 }
        }
        skillSelecting = false
        skillSelected = []
        await loadSkills()
        say("Published \(published)")
    }

    // MARK: - Prefs (Settings tab + header toggles)

    var memoryEnabled = true
    var skillsEnabled = true
    var autoMemory = true
    var autoSkills = true
    var autoApprove = true
    /// Slider position 50…100; 100 means "All" (pref 0).
    var minConfidence = 85.0
    var maxInjected = 3

    func loadPrefs() async {
        // An unset toggle reads as on (memory.js syncPrefToggle: value !== false).
        func on(_ key: String) async -> Bool { (try? await client.pref(key).boolValue) != false }
        memoryEnabled = await on("memory_enabled")
        skillsEnabled = await on("skills_enabled")
        autoMemory = await on("auto_memory")
        autoSkills = await on("auto_skills")
        autoApprove = await on("auto_approve_skills")
        let conf = (try? await client.pref("skill_min_confidence").doubleValue) ?? 0.85
        minConfidence = conf <= 0 ? 100 : min(100, max(50, (conf * 100).rounded()))
        if let n = try? await client.pref("skill_max_injected").doubleValue { maxInjected = min(12, max(0, Int(n))) }
    }

    /// Saves a pref; on failure reverts via `revert` (web reverts the toggle too).
    func savePref(_ key: String, _ value: JSONValue, toast: String, revert: (() -> Void)? = nil) {
        Task {
            do {
                try await client.setPref(key, value)
                say(toast)
            } catch {
                revert?()
                say("Failed to save preference", error: true)
            }
        }
    }
}

extension Skill {
    /// An audit result's partial `skill_state` laid over the listed skill.
    func merged(over old: Skill) -> Skill {
        var s = old
        if let v = status { s.status = v }
        if let v = confidence { s.confidence = v }
        if let v = auditVerdict { s.auditVerdict = v }
        if let v = auditByTeacher { s.auditByTeacher = v }
        if let v = auditWorkerModel { s.auditWorkerModel = v }
        if let v = auditTeacherModel { s.auditTeacherModel = v }
        if let v = necessity { s.necessity = v }
        return s
    }
}
