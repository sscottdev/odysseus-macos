import AppKit
import OdysseusKit
import SwiftUI

/// The document editor (static/js/document.js): an NSTextView over the stored
/// text, so markdown / code / CSV round-trip byte for byte. Markdown toolbar,
/// Write/Preview, find & replace (the native find bar), autosave (2s, coalesced
/// server-side), Save = new version, version history with restore, live reload
/// while the agent edits, word count, export and print.
struct DocumentEditorView: View {
    @Environment(ThemeStore.self) private var theme
    let model: AppModel
    let documentID: String
    var onTitle: (String) -> Void = { _ in }
    var onDeleted: () -> Void = {}
    @State private var editor: DocEditorModel?
    @State private var signatures = false
    @AppStorage("library.editorFontSize") private var fontSize = 13.0

    var body: some View {
        Group {
            if let editor {
                Loadable(state: editor.phase, retry: { Task { await editor.load() } }) { _ in content(editor) }
            } else {
                ProgressView().controlSize(.small).frame(maxWidth: .infinity, maxHeight: .infinity)
            }
        }
        .task(id: documentID) {
            let e = DocEditorModel(client: model.client, id: documentID)
            editor = e
            await e.load()
            onTitle(e.title)
            // Live updates: the agent writes through the API while a chat streams;
            // poll fast then, slowly otherwise (picks up edits from other clients too).
            while !Task.isCancelled {
                try? await Task.sleep(for: .seconds(model.isStreaming ? 1.5 : 6))
                await e.poll()
            }
        }
        .onDisappear { if let e = editor, e.dirty { Task { await e.save() } } }
        .sheet(isPresented: $signatures) { LibSignatureManager(client: model.client) }
    }

    @ViewBuilder private func content(_ e: DocEditorModel) -> some View {
        let p = theme.palette
        HStack(spacing: 0) {
            VStack(spacing: 0) {
                header(e)
                if e.isMarkdown || e.isCSV { formatBar(e) }
                if e.pdfBacked {
                    Label("PDF document: the text below holds its extracted text and form values. Export → Filled PDF writes the original with them.",
                          systemImage: "doc.text.image")
                        .font(.ody(10)).foregroundStyle(p.muted)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .padding(.horizontal, 14).padding(.vertical, 6).background(p.tint(4))
                }
                Group {
                    if e.preview && e.isMarkdown {
                        ScrollView {
                            MarkdownView(e.text).frame(maxWidth: 760, alignment: .leading).padding(18)
                                .frame(maxWidth: .infinity)
                        }
                    } else if e.preview && e.isCSV {
                        LibCSVTable(rows: DocEditorModel.parseCSV(e.text))
                    } else {
                        DocTextView(editor: e, font: Self.editorFont(fontSize, mono: !e.isMarkdown),
                                    foreground: NSColor(p.fg), accent: NSColor(p.accent))
                    }
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .background(p.bg)
                footer(e)
            }
            if e.versions != nil {
                Rectangle().fill(p.border).frame(width: 1)
                LibVersionPanel(editor: e)
                    .frame(width: 260)
                    .transition(.move(edge: .trailing).combined(with: .opacity))
            }
        }
        .animation(Motion.fast, value: e.versions != nil)
        .sheet(item: Binding(get: { e.viewingVersion }, set: { e.viewingVersion = $0 })) { v in
            LibVersionSheet(editor: e, version: v)
        }
    }

    // MARK: Header (title, type, live / version state)

    private func header(_ e: DocEditorModel) -> some View {
        let p = theme.palette
        @Bindable var e = e
        return HStack(spacing: 8) {
            Image(systemName: LibIcon.symbol(e.language)).font(.system(size: 12)).foregroundStyle(p.accent)
            TextField("Untitled", text: $e.title)
                .textFieldStyle(.plain).font(.ody(14, .semibold))
                .onSubmit { Task { await e.commitTitle(); onTitle(e.title) } }
                .accessibilityLabel("Document title")
            if e.live {
                HStack(spacing: 4) {
                    Circle().fill(p.accent).frame(width: 6, height: 6)
                    Text("editing").font(.ody(10))
                }
                .foregroundStyle(p.accent).transition(.opacity)
                .help("The agent is updating this document")
            }
            Text(e.statusText).font(.ody(10)).foregroundStyle(p.muted)
            Button { Task { await e.toggleVersions() } } label: {
                Text("v\(e.version)").font(.ody(10, .semibold))
                    .foregroundStyle(p.accent)
                    .padding(.horizontal, 7).padding(.vertical, 2)
                    .background(p.accent.opacity(e.versions != nil ? 0.25 : 0.12), in: .capsule)
                    .overlay(Capsule().stroke(p.accent.opacity(0.45)))
            }
            .buttonStyle(.plain).help("Version history").accessibilityLabel("Version history")
            Menu {
                Picker("Type", selection: Binding(get: { e.language }, set: { l in Task { await e.setLanguage(l) } })) {
                    ForEach(DocEditorModel.languages, id: \.self) { Text($0).tag($0) }
                }
                .pickerStyle(.inline)
            } label: {
                LibToolbarLabel(title: e.language, symbol: "chevron.up.chevron.down")
            }
            .menuStyle(.button).buttonStyle(.plain).menuIndicator(.hidden).fixedSize()
            .help("Document type").accessibilityLabel("Document type")
        }
        .padding(.horizontal, 14).frame(height: 40)
        .overlay(alignment: .bottom) { Rectangle().fill(p.tint(8)).frame(height: 1) }
    }

    // MARK: Markdown toolbar (document.js initMdToolbar)

    private func formatBar(_ e: DocEditorModel) -> some View {
        let p = theme.palette
        return HStack(spacing: 2) {
            HStack(spacing: 0) {
                viewToggle(e, preview: false, title: "Write", symbol: "square.and.pencil")
                viewToggle(e, preview: true, title: e.isCSV ? "Table" : "Preview", symbol: e.isCSV ? "tablecells" : "eye")
            }
            .padding(2).background(p.tint(5), in: .rect(cornerRadius: 6))
            if e.isMarkdown && !e.preview {
                sep
                fmt(e, .bold, text: "B", key: "b", weight: .bold)
                fmt(e, .italic, text: "I", key: "i", italic: true)
                fmt(e, .strike, symbol: "strikethrough")
                sep
                Menu {
                    ForEach([MarkdownFormat.h1, .h2, .h3], id: \.self) { f in Button(f.label) { e.apply(f) } }
                } label: { Text("H").font(.ody(12, .bold)) }
                    .menuStyle(.button).buttonStyle(.plain).fixedSize().frame(width: 30, height: 26)
                    .help("Heading").accessibilityLabel("Heading")
                Menu {
                    ForEach([MarkdownFormat.ul, .ol, .check, .quote], id: \.self) { f in Button(f.label) { e.apply(f) } }
                } label: { Image(systemName: "list.bullet").font(.system(size: 12)) }
                    .menuStyle(.button).buttonStyle(.plain).fixedSize().frame(width: 30, height: 26)
                    .help("List").accessibilityLabel("List")
                sep
                fmt(e, .link, symbol: "link", key: "k")
                Menu {
                    ForEach([MarkdownFormat.code, .codeblock], id: \.self) { f in Button(f.label) { e.apply(f) } }
                } label: { Image(systemName: "chevron.left.forwardslash.chevron.right").font(.system(size: 11)) }
                    .menuStyle(.button).buttonStyle(.plain).fixedSize().frame(width: 30, height: 26)
                    .help("Code").accessibilityLabel("Code")
                fmt(e, .hr, symbol: "minus")
            }
            Spacer()
            if !e.preview {
                if let sel = e.selectionLabel {
                    Button { askAI(e) } label: {
                        Label("Ask AI · \(sel)", systemImage: "sparkle").font(.ody(10))
                            .padding(.horizontal, 7).padding(.vertical, 3)
                            .foregroundStyle(p.accent)
                            .background(p.accent.opacity(0.12), in: .capsule)
                    }
                    .buttonStyle(.plain).help("Ask the agent about the selected lines in a chat")
                }
                OdyIconButton(symbol: "magnifyingglass", label: "Find and replace (⌘F)") { e.showFind() }
            }
            Menu {
                Picker("Font size", selection: $fontSize) {
                    Text("Small").tag(12.0); Text("Medium").tag(13.0); Text("Large").tag(15.0)
                }
                .pickerStyle(.inline)
            } label: { Image(systemName: "textformat.size").font(.system(size: 12)) }
                .menuStyle(.button).buttonStyle(.plain).menuIndicator(.hidden).fixedSize().frame(width: 30, height: 26)
                .help("Font size").accessibilityLabel("Font size")
        }
        .foregroundStyle(p.fg.opacity(0.8))
        .padding(.horizontal, 10).padding(.vertical, 4)
        .overlay(alignment: .bottom) { Rectangle().fill(p.tint(6)).frame(height: 1) }
    }

    private var sep: some View {
        Rectangle().fill(theme.palette.tint(12)).frame(width: 1, height: 16).padding(.horizontal, 4)
    }

    private func viewToggle(_ e: DocEditorModel, preview: Bool, title: String, symbol: String) -> some View {
        let p = theme.palette
        let on = e.preview == preview
        return Button { Task { await e.setPreview(preview) } } label: {
            Label(title, systemImage: symbol).font(.ody(10, on ? .semibold : .regular))
                .padding(.horizontal, 8).padding(.vertical, 3)
                .foregroundStyle(on ? p.accent : p.fg.opacity(0.7))
                .background(on ? p.panel : .clear, in: .rect(cornerRadius: 5))
        }
        .buttonStyle(.plain)
        .keyboardShortcut(preview ? "p" : "e", modifiers: [.command, .option])
    }

    private func fmt(_ e: DocEditorModel, _ f: MarkdownFormat, text: String? = nil, symbol: String? = nil, key: Character? = nil,
                     weight: Font.Weight = .regular, italic: Bool = false) -> some View {
        let b = Button { e.apply(f) } label: {
            Group {
                if let text { Text(text).font(.ody(12, weight)).italic(italic) }
                else if let symbol { Image(systemName: symbol).font(.system(size: 12)) }
            }
            .frame(width: 26, height: 26).contentShape(.rect)
        }
        .buttonStyle(.plain).help(f.label).accessibilityLabel(f.label)
        return Group {
            if let key { b.keyboardShortcut(KeyEquivalent(key), modifiers: .command) } else { b }
        }
    }

    // MARK: Footer (document.js #doc-actions-footer)

    private func footer(_ e: DocEditorModel) -> some View {
        let p = theme.palette
        return HStack(spacing: 8) {
            Button { e.textView?.undoManager?.undo() } label: {
                Label("Undo", systemImage: "arrow.uturn.backward").font(.ody(11))
            }
            .buttonStyle(.plain).foregroundStyle(p.fg.opacity(0.75))
            .disabled(e.preview).help("Undo (⌘Z)")
            Text(e.counts).font(.ody(10)).foregroundStyle(p.muted)
            Spacer()
            Button { signatures = true } label: { Label("Signatures", systemImage: "signature").font(.ody(11)) }
                .buttonStyle(.plain).foregroundStyle(p.fg.opacity(0.75)).help("Manage saved signatures")
            Button { e.print() } label: { Label("Print", systemImage: "printer").font(.ody(11)) }
                .buttonStyle(.plain).foregroundStyle(p.fg.opacity(0.75)).help("Print or save as PDF (⌘P)")
                .keyboardShortcut("p", modifiers: .command)
            DocumentExportMenu(model: model, documentID: e.id, beforeExport: { await e.save() }, pdfBacked: e.pdfBacked)
                .menuStyle(.button).buttonStyle(.plain).menuIndicator(.hidden).fixedSize()
                .font(.ody(11)).foregroundStyle(p.fg.opacity(0.75))
            Menu {
                Button("Delete document", systemImage: "trash", role: .destructive) { onDeleted() }
            } label: { Image(systemName: "ellipsis").frame(width: 22, height: 22).contentShape(.rect) }
                .menuStyle(.button).buttonStyle(.plain).menuIndicator(.hidden).fixedSize()
                .foregroundStyle(p.fg.opacity(0.75)).accessibilityLabel("More")
            Button { Task { await e.save(force: true) } } label: {
                Label("Save", systemImage: "square.and.arrow.down").font(.ody(11, .semibold))
                    .padding(.horizontal, 10).padding(.vertical, 5)
                    .foregroundStyle(p.accent)
                    .background(p.accent.opacity(0.15), in: .rect(cornerRadius: 6))
                    .overlay(RoundedRectangle(cornerRadius: 6).stroke(p.accent.opacity(0.6)))
            }
            .buttonStyle(.plain).help("Save new version (⌘S)").keyboardShortcut("s", modifiers: .command)
        }
        .padding(.horizontal, 14).padding(.vertical, 7)
        .overlay(alignment: .top) { Rectangle().fill(p.tint(8)).frame(height: 1) }
    }

    /// Hands the selected lines to the chat, naming the document so the agent's
    /// document tools can edit it (the web sends them as highlighted selections).
    private func askAI(_ e: DocEditorModel) {
        guard let quote = e.selectionQuote else { return }
        Task {
            await e.save()
            model.draft = "In document \"\(e.title)\" (id \(e.id)), \(e.selectionLabel ?? ""):\n\n\(quote)\n\n"
            model.feature = .chat
        }
    }

    static func editorFont(_ size: Double, mono: Bool) -> NSFont {
        mono ? BrainCodeEditor.firaCode(size)
             : NSFontManager.shared.font(withFamily: "Fira Code", traits: [], weight: 5, size: size) ?? .systemFont(ofSize: size)
    }
}

// MARK: - Editor state

@MainActor @Observable
final class DocEditorModel {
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
    var preview = false
    var selection = NSRange(location: 0, length: 0)
    var versions: [LibraryDocumentVersion]?
    var viewingVersion: LibraryDocumentVersion?
    @ObservationIgnored weak var textView: NSTextView?
    @ObservationIgnored private var saveTask: Task<Void, Never>?
    @ObservationIgnored private var savedTitle = ""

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

    var statusText: String {
        if let error { return error }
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
            title = d.displayTitle
            savedTitle = title
            language = d.language ?? "text"
            text = d.currentContent ?? ""
            lastSynced = text
            version = d.versionCount ?? 1
            preview = isMarkdown && UserDefaults.standard.bool(forKey: "library.mdPreview")
            phase = .loaded(())
        } catch { phase = .failed(AppModel.describe(error)) }
    }

    // MARK: Saving

    /// Called on every edit: autosave after 2s idle (document.js `_autoSaveDebounce`).
    func edited() {
        saveTask?.cancel()
        saveTask = Task {
            try? await Task.sleep(for: .seconds(2))
            guard !Task.isCancelled else { return }
            saveTask = nil  // so save() doesn't cancel the task it runs in
            await save()
        }
    }

    /// `force` = the Save button: always cut a new version.
    func save(force: Bool = false) async {
        saveTask?.cancel()
        saveTask = nil
        guard dirty || force else { return }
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
        if l != "markdown" && l != "csv" { preview = false }
        if (try? await client.patchDocument(id: id, language: l)) == nil { language = old; error = "Couldn't change type" }
    }

    func setPreview(_ on: Bool) async {
        if on { await save() }
        preview = on
        if isMarkdown { UserDefaults.standard.set(on, forKey: "library.mdPreview") }
    }

    /// Live reload: take the server's copy when it changed and nothing local is unsaved.
    func poll() async {
        guard !dirty, !saving, let d = try? await client.document(id: id), let c = d.currentContent else { return }
        guard !dirty, c != lastSynced else { return }
        text = c
        lastSynced = c
        version = d.versionCount ?? version
        if let t = d.title, t != savedTitle { title = t; savedTitle = t }
        live = true
        Task {
            try? await Task.sleep(for: .seconds(4))
            live = false
        }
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

// MARK: - Text view (TextKit 2 NSTextView)

private struct DocTextView: NSViewRepresentable {
    let editor: DocEditorModel
    var font: NSFont
    var foreground: NSColor
    var accent: NSColor

    func makeNSView(context: Context) -> NSScrollView {
        let scroll = NSTextView.scrollableTextView()
        let tv = scroll.documentView as! NSTextView
        tv.isRichText = false
        tv.importsGraphics = false
        tv.allowsUndo = true
        tv.usesFindBar = true
        tv.isIncrementalSearchingEnabled = true
        tv.isAutomaticQuoteSubstitutionEnabled = false
        tv.isAutomaticDashSubstitutionEnabled = false
        tv.isAutomaticTextReplacementEnabled = false
        tv.isAutomaticSpellingCorrectionEnabled = false
        tv.isContinuousSpellCheckingEnabled = editor.isMarkdown
        tv.drawsBackground = false
        tv.textContainerInset = NSSize(width: 14, height: 12)
        tv.delegate = context.coordinator
        scroll.drawsBackground = false
        scroll.hasVerticalScroller = true
        tv.string = editor.text
        apply(tv)
        editor.textView = tv
        DispatchQueue.main.async { tv.window?.makeFirstResponder(tv) }
        return scroll
    }

    func updateNSView(_ scroll: NSScrollView, context: Context) {
        let tv = scroll.documentView as! NSTextView
        if tv.string != editor.text {
            // An external change (agent edit, restore): keep the caret where it was if it still fits.
            let sel = tv.selectedRange()
            tv.string = editor.text
            if NSMaxRange(sel) <= (editor.text as NSString).length { tv.setSelectedRange(sel) }
        }
        apply(tv)
    }

    private func apply(_ tv: NSTextView) {
        if tv.font != font { tv.font = font }
        // Fira Code ligatures would draw "<!--" / "->" as arrows; show the source as typed.
        if let storage = tv.textStorage, storage.length > 0,
           storage.attribute(.ligature, at: 0, effectiveRange: nil) as? Int != 0 {
            storage.addAttribute(.ligature, value: 0, range: NSRange(location: 0, length: storage.length))
        }
        tv.typingAttributes[.ligature] = 0
        tv.textColor = foreground
        tv.insertionPointColor = accent
        tv.selectedTextAttributes = [.backgroundColor: accent.withAlphaComponent(0.25)]
    }

    func makeCoordinator() -> Coordinator { Coordinator(editor: editor) }

    @MainActor final class Coordinator: NSObject, NSTextViewDelegate {
        let editor: DocEditorModel
        init(editor: DocEditorModel) { self.editor = editor }

        func textDidChange(_ note: Notification) {
            guard let tv = note.object as? NSTextView else { return }
            editor.text = tv.string
            editor.edited()
        }

        func textViewDidChangeSelection(_ note: Notification) {
            guard let tv = note.object as? NSTextView else { return }
            editor.selection = tv.selectedRange()
        }
    }
}

// MARK: - CSV table preview (document.js toggleCsvPreview, read-only)

private struct LibCSVTable: View {
    @Environment(ThemeStore.self) private var theme
    let rows: [[String]]

    var body: some View {
        let p = theme.palette
        let width = rows.map(\.count).max() ?? 0
        ScrollView([.horizontal, .vertical]) {
            Grid(alignment: .leading, horizontalSpacing: 0, verticalSpacing: 0) {
                ForEach(rows.indices, id: \.self) { r in
                    GridRow {
                        ForEach(0..<width, id: \.self) { c in
                            Text(c < rows[r].count ? rows[r][c] : "")
                                .font(.ody(11, r == 0 ? .semibold : .regular))
                                .lineLimit(3).frame(minWidth: 60, maxWidth: 260, alignment: .leading)
                                .padding(.horizontal, 8).padding(.vertical, 5)
                                .background(r == 0 ? p.tint(8) : (r.isMultiple(of: 2) ? p.tint(3) : .clear))
                                .overlay(Rectangle().stroke(p.border.opacity(0.6), lineWidth: 0.5))
                        }
                    }
                }
            }
            .padding(14)
        }
        .defaultScrollAnchor(.topLeading)
    }
}

// MARK: - Version history (document.js toggleVersionHistory / loadVersionHistory)

private struct LibVersionPanel: View {
    @Environment(ThemeStore.self) private var theme
    let editor: DocEditorModel

    var body: some View {
        let p = theme.palette
        let versions = editor.versions ?? []
        VStack(alignment: .leading, spacing: 0) {
            HStack {
                Text("Version History").font(.ody(12, .semibold))
                Spacer()
                OdyIconButton(symbol: "xmark", label: "Close version history") { editor.versions = nil }
            }
            .padding(.horizontal, 12).frame(height: 40)
            Rectangle().fill(p.tint(8)).frame(height: 1)
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 4) {
                    ForEach(Array(versions.enumerated()), id: \.element.id) { i, v in
                        OdyRow(action: { editor.viewingVersion = v }) {
                            VStack(alignment: .leading, spacing: 3) {
                                HStack(spacing: 6) {
                                    Text("v\(v.versionNumber)").font(.ody(11, .semibold)).foregroundStyle(p.accent)
                                    Text(i == 0 ? "latest" : (v.source ?? "")).font(.ody(9))
                                        .padding(.horizontal, 5).padding(.vertical, 1)
                                        .background(p.tint(8), in: .capsule)
                                    Spacer()
                                    Text(LibraryDocument.relativeTime(LibraryDocument.parseDate(v.createdAt)))
                                        .font(.ody(9)).foregroundStyle(p.muted)
                                }
                                if let s = v.summary, !s.isEmpty { Text(s).font(.ody(10)).foregroundStyle(p.fg.opacity(0.75)) }
                                if i + 1 < versions.count {
                                    let d = DocEditorModel.diffSummary(old: versions[i + 1].content ?? "", new: v.content ?? "")
                                    if !d.isEmpty { Text(d).font(.ody(9)).foregroundStyle(p.muted) }
                                }
                            }
                        }
                    }
                }
                .padding(8)
            }
        }
        .background(p.panel)
    }
}

private struct LibVersionSheet: View {
    @Environment(ThemeStore.self) private var theme
    @Environment(\.dismiss) private var dismiss
    let editor: DocEditorModel
    let version: LibraryDocumentVersion

    var body: some View {
        let p = theme.palette
        let latest = version.versionNumber == editor.versions?.first?.versionNumber
        VStack(alignment: .leading, spacing: 10) {
            HStack {
                Text("Version \(version.versionNumber)").font(.odySans(15, .semibold)).foregroundStyle(p.accent)
                if let s = version.summary { Text(s).font(.ody(11)).foregroundStyle(p.muted) }
                Spacer()
                OdyIconButton(symbol: "xmark", label: "Close") { dismiss() }
            }
            ScrollView {
                Text(version.content ?? "").font(.ody(11)).textSelection(.enabled)
                    .frame(maxWidth: .infinity, alignment: .topLeading).padding(10)
            }
            .background(p.bg, in: .rect(cornerRadius: 6))
            .overlay(RoundedRectangle(cornerRadius: 6).stroke(p.border))
            HStack {
                Spacer()
                OdyButton("Close") { dismiss() }
                if !latest { OdyButton("Restore v\(version.versionNumber)", prominent: true) { Task { await editor.restore(version) } } }
            }
        }
        .padding(18)
        .frame(width: 640, height: 520)
        .background(p.panel)
    }
}
