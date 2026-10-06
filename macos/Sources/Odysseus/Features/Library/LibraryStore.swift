import AppKit
import Observation
import OdysseusKit
import SwiftUI

/// Library state and actions (static/js/documentLibrary.js): the paged document
/// list with search, sort, language chips and archive view, select mode with bulk
/// actions, import, tidy, and the editor tabs opened from it.
@MainActor @Observable
final class LibraryStore {
    struct Toast: Identifiable, Equatable {
        let id = UUID()
        var text: String
        var error = false
    }

    let client: OdysseusClient

    var phase: LoadState<Void> = .loading
    var docs: [LibraryDocument] = []
    var total = 0
    var languages: [String: Int] = [:]
    var search = "" { didSet { if search != oldValue { scheduleSearch() } } }
    var sort: LibrarySort = .recent { didSet { if sort != oldValue { Task { await load() } } } }
    var language: String? { didSet { if language != oldValue { Task { await load() } } } }
    var archived = false
    /// Cards revealed so far (documentLibrary.js reveals 20 at a time).
    var visibleLimit = 20
    var grid = UserDefaults.standard.bool(forKey: "library.grid") {
        didSet { UserDefaults.standard.set(grid, forKey: "library.grid") }
    }
    var expandedID: String?
    var expandedContent: [String: String] = [:]
    var selecting = false
    var selected: Set<String> = []
    var busy: String?
    var toast: Toast?
    var renaming: LibraryDocument?
    var confirmDelete: [String]?

    /// Editor tabs, kept across feature switches like the web's open doc tabs.
    var openTabs: [LibraryDocument] = [] { didSet { persistTabs() } }
    var activeTab: String? { didSet { UserDefaults.standard.set(activeTab, forKey: "library.activeTab") } }

    @ObservationIgnored private var searchTask: Task<Void, Never>?

    init(client: OdysseusClient) {
        self.client = client
        let ids = UserDefaults.standard.stringArray(forKey: "library.openTabs") ?? []
        let titles = UserDefaults.standard.stringArray(forKey: "library.openTitles") ?? []
        let langs = UserDefaults.standard.stringArray(forKey: "library.openLanguages") ?? []
        openTabs = ids.enumerated().map { i, id in
            LibraryDocument(id: id, title: i < titles.count ? titles[i] : nil, language: i < langs.count && !langs[i].isEmpty ? langs[i] : nil)
        }
        activeTab = UserDefaults.standard.string(forKey: "library.activeTab").flatMap { id in
            openTabs.contains { $0.id == id } ? id : nil
        }
    }

    var totalAll: Int { languages.values.reduce(0, +) }

    /// documentLibrary.js libraryRenderStats.
    var stats: String {
        let n = totalAll
        let docs = "\(n) document\(n == 1 ? "" : "s")"
        return search.isEmpty && language == nil ? docs : "\(total) of \(docs)"
    }

    var visible: ArraySlice<LibraryDocument> { docs.prefix(visibleLimit) }

    // MARK: Loading

    func load() async {
        do {
            let page = try await client.documentLibrary(search: search, language: language, sort: sort, archived: archived)
            docs = page.documents
            total = page.total
            languages = page.languages
            visibleLimit = 20
            phase = .loaded(())
        } catch {
            if case .loaded = phase { flash(AppModel.describe(error), error: true) } else { phase = .failed(AppModel.describe(error)) }
        }
    }

    /// "Load more": reveal 20 more, fetching the next server page when needed.
    func loadMore() async {
        visibleLimit += 20
        guard visibleLimit > docs.count, docs.count < total else { return }
        if let page = try? await client.documentLibrary(search: search, language: language, sort: sort,
                                                        offset: docs.count, archived: archived) {
            let have = Set(docs.map(\.id))
            docs += page.documents.filter { !have.contains($0.id) }
            total = page.total
        }
    }

    private func scheduleSearch() {
        searchTask?.cancel()
        searchTask = Task {
            try? await Task.sleep(for: .milliseconds(300))
            guard !Task.isCancelled else { return }
            await load()
        }
    }

    func toggleArchived() async {
        archived.toggle()
        exitSelect()
        expandedID = nil
        if language != nil { language = nil } else { await load() }
    }

    func flash(_ text: String, error: Bool = false) {
        let t = Toast(text: text, error: error)
        toast = t
        Task {
            try? await Task.sleep(for: .seconds(3))
            if toast == t { toast = nil }
        }
    }

    // MARK: Card expand (libraryExpandCard)

    func toggleExpand(_ doc: LibraryDocument) async {
        if expandedID == doc.id { expandedID = nil; return }
        expandedID = doc.id
        guard expandedContent[doc.id] == nil else { return }
        if let full = try? await client.document(id: doc.id) { expandedContent[doc.id] = full.currentContent ?? "" }
    }

    // MARK: Single-document actions

    private func removeLocally(_ ids: Set<String>) {
        for d in docs where ids.contains(d.id) {
            let lang = d.displayLanguage
            if let n = languages[lang] { languages[lang] = n > 1 ? n - 1 : nil }
        }
        docs.removeAll { ids.contains($0.id) }
        total = max(0, total - ids.count)
        selected.subtract(ids)
        if let e = expandedID, ids.contains(e) { expandedID = nil }
    }

    func create() async {
        do {
            let doc = try await client.createDocument(title: "Untitled", language: "markdown", content: "")
            open(doc)
            await load()
        } catch { flash("Failed to create document", error: true) }
    }

    func rename(_ doc: LibraryDocument, to title: String) async {
        let t = title.trimmingCharacters(in: .whitespaces)
        guard !t.isEmpty, t != doc.title else { return }
        do {
            _ = try await client.patchDocument(id: doc.id, title: t)
            if let i = docs.firstIndex(where: { $0.id == doc.id }) { docs[i].title = t }
            retitleTab(doc.id, t)
        } catch { flash("Rename failed", error: true) }
    }

    /// Clone (libraryImportDocument): a copy with a deduplicated title.
    @discardableResult
    func duplicate(_ doc: LibraryDocument, reload: Bool = true) async -> Bool {
        do {
            let src = try await client.document(id: doc.id)
            let title = LibraryDocument.copyTitle(src.displayTitle, existing: Set(docs.compactMap(\.title)))
            _ = try await client.createDocument(title: title, language: src.language ?? doc.language ?? "markdown",
                                                content: src.currentContent ?? "")
            if reload { flash("Document cloned"); await load() }
            return true
        } catch {
            if reload { flash("Failed to clone document", error: true) }
            return false
        }
    }

    func setArchived(_ ids: [String], _ value: Bool) async {
        var done = Set<String>()
        for id in ids where (try? await client.archiveDocument(id: id, archived: value)) != nil { done.insert(id) }
        removeLocally(done)
        let failed = ids.count - done.count
        let verb = value ? "Archived" : "Restored"
        flash(failed > 0 ? "\(verb) \(done.count) · \(failed) failed" : ids.count == 1 ? verb : "\(verb) \(done.count) documents",
              error: failed > 0)
        exitSelect()
    }

    func delete(_ ids: [String]) async {
        var done = Set<String>()
        for id in ids where (try? await client.deleteDocument(id: id)) != nil { done.insert(id) }
        removeLocally(done)
        for id in done { close(id) }
        let failed = ids.count - done.count
        flash(failed > 0 ? "Deleted \(done.count) · \(failed) failed" : "Deleted \(done.count) document\(done.count == 1 ? "" : "s")",
              error: failed > 0)
        exitSelect()
    }

    func bulkClone() async {
        let ids = selected
        var done = 0
        for d in docs where ids.contains(d.id) { if await duplicate(d, reload: false) { done += 1 } }
        let failed = ids.count - done
        flash(failed > 0 ? "Cloned \(done) · \(failed) failed" : "Cloned \(done) document\(done == 1 ? "" : "s")", error: failed > 0)
        exitSelect()
        await load()
    }

    /// Bulk export: more than 5 → one server-built zip, otherwise one file each (libraryBulkExport).
    func bulkExport() async {
        let chosen = docs.filter { selected.contains($0.id) }
        guard !chosen.isEmpty else { return }
        if chosen.count > 5 {
            busy = "Zipping \(chosen.count) documents…"
            defer { busy = nil }
            guard let zip = try? await client.exportDocumentsZip(ids: chosen.map(\.id)) else {
                flash("Export failed", error: true); return
            }
            if saveFile(zip, suggestedName: "documents.zip") { flash("Exported \(chosen.count) documents") }
        } else {
            let panel = NSOpenPanel()
            panel.canChooseDirectories = true
            panel.canChooseFiles = false
            panel.prompt = "Export"
            guard panel.runModal() == .OK, let dir = panel.url else { return }
            var done = 0
            for d in chosen {
                guard let data = try? await client.exportDocument(id: d.id, format: .md) else { continue }
                let name = DocumentExportMenu.fileName(d.displayTitle, ext: DocumentExportFormat.md.fileExtension(language: d.language))
                if (try? data.write(to: dir.appending(path: name))) != nil { done += 1 }
            }
            flash(done == chosen.count ? "Exported \(done) document\(done == 1 ? "" : "s")" : "Exported \(done) · \(chosen.count - done) failed",
                  error: done != chosen.count)
        }
        exitSelect()
    }

    // MARK: Import (libraryImportFiles) and tidy

    func importFiles(_ urls: [URL]) async {
        guard !urls.isEmpty else { return }
        busy = "Importing…"
        defer { busy = nil }
        var imported = 0, failed = 0
        var firstError = ""
        var last: LibraryDocument?
        for url in urls {
            do {
                last = try await client.importDocument(file: url)
                imported += 1
            } catch {
                failed += 1
                if firstError.isEmpty { firstError = "\(url.lastPathComponent): \(AppModel.describe(error))" }
            }
        }
        let msg = "Imported \(imported) file\(imported == 1 ? "" : "s")" + (failed > 0 ? ", \(failed) failed — \(firstError)" : "")
        flash(msg, error: failed > 0)
        if urls.count == 1, let last { open(last) }
        await load()
    }

    func tidy() async {
        busy = "Tidying…"
        defer { busy = nil }
        do {
            let r = try await client.tidyDocuments()
            if r.deleted == 0, r.fixed == 0 { flash("Already tidy"); return }
            flash(r.message ?? "Removed \(r.deleted) document\(r.deleted == 1 ? "" : "s")")
            await load()
        } catch { flash("Tidy failed", error: true) }
    }

    // MARK: Select mode

    func exitSelect() {
        selecting = false
        selected = []
    }

    func toggleSelected(_ id: String) {
        if selected.contains(id) { selected.remove(id) } else { selected.insert(id) }
    }

    // MARK: Editor tabs

    func open(_ doc: LibraryDocument) {
        if !openTabs.contains(where: { $0.id == doc.id }) { openTabs.append(doc) }
        activeTab = doc.id
    }

    func close(_ id: String) {
        guard let i = openTabs.firstIndex(where: { $0.id == id }) else { return }
        openTabs.remove(at: i)
        if activeTab == id { activeTab = openTabs.isEmpty ? nil : openTabs[min(i, openTabs.count - 1)].id }
    }

    func retitleTab(_ id: String, _ title: String) {
        if let i = openTabs.firstIndex(where: { $0.id == id }), openTabs[i].title != title { openTabs[i].title = title }
        if let i = docs.firstIndex(where: { $0.id == id }), docs[i].title != title { docs[i].title = title }
    }

    private func persistTabs() {
        UserDefaults.standard.set(openTabs.map(\.id), forKey: "library.openTabs")
        UserDefaults.standard.set(openTabs.map { $0.title ?? "" }, forKey: "library.openTitles")
        UserDefaults.standard.set(openTabs.map { $0.language ?? "" }, forKey: "library.openLanguages")
    }
}
