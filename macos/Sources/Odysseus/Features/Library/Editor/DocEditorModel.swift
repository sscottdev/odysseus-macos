import AppKit
import OdysseusKit
import SwiftUI

/// One open document (static/js/document.js): text, autosave and versions, plus
/// the agent's live edits (doc_update → line-diff review), AI suggestions, the
/// code runner and the PDF pages view.
@MainActor @Observable
final class DocEditorModel {
    /// A line-diff review of an AI rewrite (document.js enterDiffMode).
    struct Review {
        var old: String
        var new: String
        var entries: [LineDiff.Entry]
        var count: Int
        /// chunk → accepted?
        var decisions: [Int: Bool] = [:]
        var resolved: Int { decisions.count }
        var nextOpen: Int? { (0..<count).first { decisions[$0] == nil } }
        /// Undecided chunks keep the original until the user picks (`_applyResolvedChunksToTextarea`).
        var merged: String { LineDiff.merge(entries) { decisions[$0] == true } }
    }

    enum View: String { case write, preview, pages }

    let client: OdysseusClient
    let id: String
    var phase: LoadState<Void> = .loading
    var title = ""
    var language = "markdown"
    var text = ""
    /// The content the server last confirmed; `text != lastSynced` means unsaved edits.
    var lastSynced = ""
    var version = 1
    var saving = false
    var savedAt: Date?
    var error: String?
    var live = false
    var view: View = .write
    var selection = NSRange(location: 0, length: 0)
    var versions: [LibraryDocumentVersion]?
    var viewingVersion: LibraryDocumentVersion?
    var meta: LibraryDocument?
    var review: Review?
    var suggestions: [DocSuggestion] = [] { didSet { persistSuggestions() } }
    var suggestionTotal = 0
    var runOutput: (text: String, error: Bool)?
    var running = false
    var toast: String?
    @ObservationIgnored weak var textView: NSTextView?
    @ObservationIgnored private var saveTask: Task<Void, Never>?
    @ObservationIgnored private var savedTitle = ""
    /// PDFs whose text was re-extracted this run (document.js `_ocrTriggered`).
    private static var ocrDone: Set<String> = []

    /// The web's type picker (document.js #doc-language-select), plus "text".
    static let languages = ["markdown", "text", "python", "javascript", "typescript", "html", "css", "json", "yaml",
                            "bash", "sql", "rust", "go", "java", "c", "cpp", "csharp", "xml", "svg", "toml", "ini",
                            "ruby", "php", "csv", "email"]

    init(client: OdysseusClient, id: String) {
        self.client = client
        self.id = id
    }

    var dirty: Bool { text != lastSynced }
    var isMarkdown: Bool { language == "markdown" }
    var isCSV: Bool { language == "csv" }
    var pdfBacked: Bool { LibraryDocument.isPDFBacked(text) }
    /// HTML / SVG / XML render in the preview (document.js `_isRenderLang`).
    var isRenderable: Bool { ["html", "svg", "xml"].contains(language) }
    var isRunnable: Bool { ["python", "javascript", "bash"].contains(language) }
    var canSendSignedReply: Bool { pdfBacked && meta?.sourceEmailUid?.isEmpty == false }

    var statusText: String {
        if let error { return error }
        if review != nil { return "Reviewing changes" }
        if saving { return "Saving…" }
        if dirty { return "Edited" }
        return savedAt.map { "Saved \(LibraryDocument.relativeTime($0))" } ?? ""
    }

    var counts: String {
        let words = text.split { $0.isWhitespace || $0.isNewline }.count
        return "\(words) word\(words == 1 ? "" : "s") · \(text.count) chars"
    }

    func load() async {
        do {
            let d = try await client.document(id: id)
            meta = d
            title = d.displayTitle
            savedTitle = title
            language = d.language ?? "text"
            text = d.currentContent ?? ""
            lastSynced = text
            version = d.versionCount ?? 1
            if pdfBacked { view = .pages }
            else if isMarkdown && UserDefaults.standard.bool(forKey: "library.mdPreview") { view = .preview }
            restoreSuggestions()
            phase = .loaded(())
            if pdfBacked { Task { await extractPDFTextOnce() } }
        } catch { phase = .failed(AppModel.describe(error)) }
    }

    func flash(_ s: String) {
        toast = s
        Task {
            try? await Task.sleep(for: .seconds(3))
            if toast == s { toast = nil }
        }
    }

    // MARK: Saving

    /// Called on every edit: autosave after 2s idle (document.js `_autoSaveDebounce`).
    func edited(delay: Duration = .seconds(2)) {
        saveTask?.cancel()
        saveTask = Task {
            try? await Task.sleep(for: delay)
            guard !Task.isCancelled else { return }
            saveTask = nil  // so save() doesn't cancel the task it runs in
            await save()
        }
    }

    /// `force` = the Save button: always cut a new version.
    func save(force: Bool = false) async {
        saveTask?.cancel()
        saveTask = nil
        guard review == nil, dirty || force else { return }
        let sent = text
        saving = true
        defer { saving = false }
        do {
            let d = try await client.saveDocument(id: id, content: sent, summary: force ? "Saved version" : nil, forceVersion: force)
            lastSynced = d.currentContent ?? sent
            version = d.versionCount ?? version
            savedAt = .now
            error = nil
            if versions != nil { versions = try? await client.documentVersions(id: id) }
        } catch { self.error = "Save failed" }
    }

    func commitTitle() async {
        let t = title.trimmingCharacters(in: .whitespaces)
        guard !t.isEmpty else { title = savedTitle; return }
        guard t != savedTitle else { return }
        if (try? await client.patchDocument(id: id, title: t)) != nil { savedTitle = t; title = t } else { error = "Rename failed" }
    }

    func setLanguage(_ l: String) async {
        guard l != language else { return }
        let old = language
        language = l
        runOutput = nil
        if view == .preview, !(isMarkdown || isCSV || isRenderable) { view = .write }
        if (try? await client.patchDocument(id: id, language: l)) == nil { language = old; error = "Couldn't change type" }
    }

    func setView(_ v: View) async {
        if v != .write { await save() }
        view = v
        if isMarkdown, v != .pages { UserDefaults.standard.set(v == .preview, forKey: "library.mdPreview") }
    }

    /// Re-read the server copy (another client, or a tool_output without content).
    func refresh() async {
        guard !dirty, !saving, review == nil, let d = try? await client.document(id: id), let c = d.currentContent else { return }
        guard !dirty, c != lastSynced else { return }
        take(c, version: d.versionCount, title: d.title)
    }

    private func take(_ content: String, version v: Int?, title t: String?) {
        text = content
        lastSynced = content
        version = v ?? version
        if let t, !t.isEmpty, t != savedTitle { title = t; savedTitle = t }
        live = true
        Task {
            try? await Task.sleep(for: .seconds(4))
            live = false
        }
    }

    // MARK: Agent edits (document.js handleDocUpdate)

    /// The server saved a new copy. A rewrite of three or more lines opens the diff
    /// review; smaller edits (or streamed docs) apply straight away.
    func applyRemote(_ u: DocUpdate, streamed: Bool) {
        if !u.language.isEmpty { language = u.language }
        guard !u.content.isEmpty else { Task { await refresh() }; return }
        if review != nil { exitReview(discard: true) }
        let old = text
        if !streamed, !old.isEmpty, old != u.content,
           LineDiff.changedLines(old: old, new: u.content) >= LineDiff.reviewThreshold {
            lastSynced = u.content
            version = u.version ?? version
            enterReview(old: old, new: u.content)
            return
        }
        take(u.content, version: u.version, title: u.title)
        if streamed, isMarkdown { view = .preview }
    }

    func enterReview(old: String, new: String) {
        let entries = LineDiff.entries(old: old, new: new)
        let n = LineDiff.chunkCount(entries)
        guard n > 0 else { flash("No changes"); return }
        saveTask?.cancel()
        if view == .preview { view = .write }
        review = Review(old: old, new: new, entries: entries, count: n)
        text = old
    }

    /// The header's compare button: current text against the previous version.
    func compareWithPrevious() async {
        if review != nil { exitReview(discard: true); return }
        await save()
        guard let vs = try? await client.documentVersions(id: id) else { flash("Failed to load version history"); return }
        guard vs.count >= 2 else { flash("No previous version to compare"); return }
        let prev = vs[1].content ?? ""
        guard prev != text else { flash("No changes from previous version"); return }
        enterReview(old: prev, new: text)
    }

    func resolve(_ chunk: Int, accept: Bool) {
        guard var r = review, r.decisions[chunk] == nil else { return }
        r.decisions[chunk] = accept
        review = r
        text = r.merged
        if r.resolved == r.count { finishReview() } else { Task { await saveReviewProgress() } }
    }

    func resolveAll(accept: Bool) {
        guard var r = review else { return }
        for c in 0..<r.count where r.decisions[c] == nil { r.decisions[c] = accept }
        review = r
        text = r.merged
        finishReview()
    }

    /// Discard = keep the original text (document.js exitDiffMode(true)).
    func exitReview(discard: Bool) {
        guard let r = review else { return }
        text = discard ? r.old : r.merged
        finishReview()
    }

    private func finishReview() {
        let acceptedAny = review?.decisions.values.contains(true) == true
        review = nil
        Task { await save() }
        if acceptedAny, isMarkdown { view = .preview }
    }

    private func saveReviewProgress() async {
        let r = review
        review = nil
        await save()
        if review == nil, let r, r.resolved < r.count { review = r }
    }

    // MARK: Suggestions (document.js handleDocSuggestions / _showCurrentSuggestion)

    nonisolated static func suggestionsKey(_ id: String) -> String { "odysseus-suggestions-" + id }

    /// Queue new suggestions behind any pending ones; a re-sent batch doesn't duplicate.
    func addSuggestions(_ list: [DocSuggestion]) {
        if review != nil { exitReview(discard: true) }
        let merged = Self.merge(suggestions, list)
        suggestionTotal += merged.count - suggestions.count
        suggestions = merged
        if view == .preview || view == .pages { view = .write }
    }

    nonisolated static func merge(_ a: [DocSuggestion], _ b: [DocSuggestion]) -> [DocSuggestion] {
        var out = a
        for s in b where !out.contains(where: { $0.id == s.id || ($0.find == s.find && $0.replace == s.replace) }) { out.append(s) }
        return out
    }

    /// For a doc that isn't open yet: queue in storage, it shows when the editor loads.
    nonisolated static func storeSuggestions(_ list: [DocSuggestion], for id: String) {
        let key = suggestionsKey(id)
        let old = UserDefaults.standard.data(forKey: key).flatMap { try? JSONDecoder().decode([DocSuggestion].self, from: $0) } ?? []
        if let data = try? JSONEncoder().encode(merge(old, list)) { UserDefaults.standard.set(data, forKey: key) }
    }

    private func persistSuggestions() {
        let key = Self.suggestionsKey(id)
        if suggestions.isEmpty { UserDefaults.standard.removeObject(forKey: key); return }
        if let data = try? JSONEncoder().encode(suggestions) { UserDefaults.standard.set(data, forKey: key) }
    }

    private func restoreSuggestions() {
        guard let data = UserDefaults.standard.data(forKey: Self.suggestionsKey(id)),
              let list = try? JSONDecoder().decode([DocSuggestion].self, from: data), !list.isEmpty else { return }
        suggestions = list
        suggestionTotal = list.count
        view = .write
    }

    var currentSuggestion: DocSuggestion? { suggestions.first }
    var suggestionNumber: Int { max(1, suggestionTotal - suggestions.count + 1) }

    /// Where the current suggestion's text sits, for the highlight.
    var suggestionRange: NSRange? {
        guard let s = currentSuggestion, !s.find.isEmpty else { return nil }
        let r = (text as NSString).range(of: s.find)
        return r.location == NSNotFound ? nil : r
    }

    func acceptSuggestion() {
        guard let s = currentSuggestion else { return }
        apply(s)
        suggestions.removeFirst()
        finishSuggestionsIfDone()
    }

    func skipSuggestion() {
        guard !suggestions.isEmpty else { return }
        suggestions.removeFirst()
        finishSuggestionsIfDone()
    }

    func acceptAllSuggestions() {
        for s in suggestions { apply(s) }
        suggestions = []
        finishSuggestionsIfDone()
    }

    func rotateSuggestions(forward: Bool) {
        guard suggestions.count > 1 else { return }
        if forward { suggestions.append(suggestions.removeFirst()) } else { suggestions.insert(suggestions.removeLast(), at: 0) }
    }

    func clearSuggestions() {
        suggestions = []
        suggestionTotal = 0
    }

    private func finishSuggestionsIfDone() {
        if suggestions.isEmpty { suggestionTotal = 0 }
    }

    /// Replace the first occurrence, through the text view so ⌘Z undoes it.
    private func apply(_ s: DocSuggestion) {
        let r = (text as NSString).range(of: s.find)
        guard !s.find.isEmpty, r.location != NSNotFound else { return }
        replace(r, with: s.replace)
        edited(delay: .milliseconds(300))
    }

    func replace(_ range: NSRange, with string: String) {
        if let tv = textView, tv.string == text {
            if tv.shouldChangeText(in: range, replacementString: string) {
                tv.textStorage?.replaceCharacters(in: range, with: string)
                tv.didChangeText()
            }
        } else {
            text = (text as NSString).replacingCharacters(in: range, with: string)
        }
    }

    // MARK: Run (document.js runDocument → codeRunner.js)

    func run() {
        if isRenderable { Task { await setView(view == .preview ? .write : .preview) }; return }
        guard !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return }
        if language == "javascript" {
            runOutput = CodeBlock.runJavaScript(text)
            return
        }
        running = true
        Task {
            defer { running = false }
            do {
                let r = try await client.runCode(text, language: language)
                let err = r.stderr ?? "", out = r.stdout ?? ""
                var s = [err, out].filter { !$0.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }.joined(separator: "\n")
                if s.isEmpty { s = "(no output)" }
                if let code = r.exitCode, code != 0 { s += "\nExit code: \(code)" }
                runOutput = (s, !err.isEmpty || (r.exitCode ?? 0) != 0)
            } catch {
                runOutput = ("Execution failed: \(AppModel.describe(error))", true)
            }
        }
    }

    // MARK: PDF

    /// Re-run extraction once per app run so the agent sees scanned pages (document.js:4521-4546).
    func extractPDFTextOnce(force: Bool = false) async {
        guard force || !Self.ocrDone.contains(id) else { return }
        Self.ocrDone.insert(id)
        guard let r = try? await client.extractPDFText(docID: id) else {
            if force { flash("Text extraction failed") }
            return
        }
        if r.extracted == true {
            await refresh()
            if force { flash("Extracted \(r.chars ?? 0) characters") }
        } else if force {
            flash(r.reason ?? "No readable text found")
        }
    }

    /// The PDF pane rewrote the markdown (a field value or an annotation).
    func setFromPane(_ md: String) {
        guard md != text else { return }
        text = md
        edited(delay: .milliseconds(600))
    }

    // MARK: Versions

    func toggleVersions() async {
        if versions != nil { versions = nil; return }
        await save()
        versions = (try? await client.documentVersions(id: id)) ?? []
    }

    func restore(_ v: LibraryDocumentVersion) async {
        do {
            let d = try await client.restoreDocumentVersion(id: id, number: v.versionNumber)
            text = d.currentContent ?? ""
            lastSynced = text
            version = d.versionCount ?? version
            versions = try? await client.documentVersions(id: id)
            viewingVersion = nil
        } catch { self.error = "Restore failed" }
    }

    /// document.js `_buildDiffSummary`, by lines: "+3 −1".
    nonisolated static func diffSummary(old: String, new: String) -> String {
        let d = new.components(separatedBy: "\n").difference(from: old.components(separatedBy: "\n"))
        let add = d.insertions.count, del = d.removals.count
        return add == 0 && del == 0 ? "" : "+\(add) −\(del)"
    }

    // MARK: Text view actions

    func apply(_ f: MarkdownFormat) {
        guard let tv = textView else { return }
        let edit = f.apply(to: tv.string, selection: tv.selectedRange())
        if tv.shouldChangeText(in: edit.range, replacementString: edit.replacement) {
            tv.textStorage?.replaceCharacters(in: edit.range, with: edit.replacement)
            tv.didChangeText()
        }
        tv.setSelectedRange(edit.selection)
        tv.window?.makeFirstResponder(tv)
    }

    /// Markdown image insert (document.js `_uploadMarkdownImages` / `_insertMarkdownImages`).
    func insertImages(_ urls: [URL]) async {
        let images = urls.filter { ["avif", "bmp", "gif", "jpg", "jpeg", "png", "svg", "webp", "heic"].contains($0.pathExtension.lowercased()) }
        guard !images.isEmpty else { flash("Choose an image file"); return }
        guard isMarkdown else { flash("Switch the document to markdown before inserting images"); return }
        do {
            let files = try await client.uploadFiles(images, sessionID: nil)
            guard !files.isEmpty else { throw OdysseusError.decoding("No uploaded files returned") }
            let sel = textView?.selectedRange() ?? NSRange(location: (text as NSString).length, length: 0)
            let insert = Self.imageMarkdown(files.map { ($0.id, $0.name) }, text: text, at: sel)
            replace(sel, with: insert)
            textView?.setSelectedRange(NSRange(location: sel.location + (insert as NSString).length, length: 0))
            edited(delay: .milliseconds(800))
            flash(files.count == 1 ? "Image inserted" : "Images inserted")
        } catch { flash("Failed to insert image") }
    }

    /// `![alt](/api/upload/id)` lines, on their own lines around the caret.
    nonisolated static func imageMarkdown(_ files: [(id: String, name: String)], text: String, at sel: NSRange) -> String {
        let ns = text as NSString
        let lines = files.map { f -> String in
            var alt = f.name.replacingOccurrences(of: #"\.[^.]+$"#, with: "", options: .regularExpression)
                .replacingOccurrences(of: #"[\[\]\n\r]"#, with: " ", options: .regularExpression)
            alt = alt.replacingOccurrences(of: #"\s+"#, with: " ", options: .regularExpression).trimmingCharacters(in: .whitespaces)
            let id = f.id.addingPercentEncoding(withAllowedCharacters: .urlPathAllowed) ?? f.id
            return "![\(alt.isEmpty ? "image" : alt)](/api/upload/\(id))"
        }
        let before = sel.location > 0 ? ns.substring(with: NSRange(location: sel.location - 1, length: 1)) : ""
        let after = NSMaxRange(sel) < ns.length ? ns.substring(with: NSRange(location: NSMaxRange(sel), length: 1)) : ""
        return (before.isEmpty || before == "\n" ? "" : "\n") + lines.joined(separator: "\n\n") + (after.isEmpty || after == "\n" ? "" : "\n")
    }

    func showFind() {
        guard let tv = textView else { return }
        let item = NSMenuItem()
        item.tag = NSTextFinder.Action.showReplaceInterface.rawValue
        tv.window?.makeFirstResponder(tv)
        tv.performTextFinderAction(item)
    }

    /// "L3" / "L3-7", like the web's selection badge; nil without a selection.
    var selectionLabel: String? {
        guard selection.length > 0, NSMaxRange(selection) <= (text as NSString).length else { return nil }
        let ns = text as NSString
        let start = ns.substring(to: selection.location).components(separatedBy: "\n").count
        let end = ns.substring(to: NSMaxRange(selection)).components(separatedBy: "\n").count
        return start == end ? "L\(start)" : "L\(start)-\(end)"
    }

    var selectionQuote: String? {
        guard selection.length > 0, NSMaxRange(selection) <= (text as NSString).length else { return nil }
        return (text as NSString).substring(with: selection).components(separatedBy: "\n").map { "> " + $0 }.joined(separator: "\n")
    }

    /// Prints on white paper; markdown keeps inline bold/italic, lines stay as written.
    func print() {
        let size = NSPrintInfo.shared.paperSize
        let tv = NSTextView(frame: NSRect(x: 0, y: 0, width: size.width - 72, height: size.height))
        let font = isMarkdown ? NSFont.systemFont(ofSize: 11) : BrainCodeEditor.firaCode(9.5)
        let body = isMarkdown
            ? (try? NSMutableAttributedString(markdown: text, options: .init(interpretedSyntax: .inlineOnlyPreservingWhitespace)))
            : nil
        let s = body ?? NSMutableAttributedString(string: text)
        let all = NSRange(location: 0, length: s.length)
        s.enumerateAttribute(.font, in: all) { value, range, _ in
            let traits = (value as? NSFont)?.fontDescriptor.symbolicTraits ?? []
            var mask: NSFontTraitMask = []
            if traits.contains(.bold) { mask.insert(.boldFontMask) }
            if traits.contains(.italic) { mask.insert(.italicFontMask) }
            let f = NSFontManager.shared.convert(font, toHaveTrait: mask)
            s.addAttribute(.font, value: f, range: range)
        }
        s.addAttribute(.foregroundColor, value: NSColor.black, range: all)
        tv.textStorage?.setAttributedString(s)
        tv.sizeToFit()
        let op = NSPrintOperation(view: tv)
        op.jobTitle = title
        op.run()
    }

    // MARK: CSV (document.js parseCSV)

    nonisolated static func parseCSV(_ text: String) -> [[String]] {
        var rows: [[String]] = [], row: [String] = [], field = ""
        var quoted = false
        var it = Array(text).makeIterator()
        var pending: Character?
        func next() -> Character? { if let p = pending { pending = nil; return p }; return it.next() }
        while let ch = next() {
            if quoted {
                if ch == "\"" {
                    let n = next()
                    if n == "\"" { field.append("\"") } else { quoted = false; pending = n }
                } else { field.append(ch) }
            } else if ch == "\"" { quoted = true }
            else if ch == "," { row.append(field); field = "" }
            else if ch == "\n" || ch == "\r\n" {
                row.append(field); field = ""
                if row.contains(where: { !$0.trimmingCharacters(in: .whitespaces).isEmpty }) { rows.append(row) }
                row = []
            } else { field.append(ch) }
        }
        row.append(field)
        if row.contains(where: { !$0.trimmingCharacters(in: .whitespaces).isEmpty }) { rows.append(row) }
        return rows
    }
}
