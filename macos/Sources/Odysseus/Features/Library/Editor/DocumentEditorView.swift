import AppKit
import OdysseusKit
import SwiftUI

/// The document editor (static/js/document.js): the text with syntax colours and
/// line numbers, markdown toolbar and image insert, Write/Preview (markdown, CSV
/// table, HTML/SVG render), Run for python/bash/JS, the PDF pages view, find &
/// replace, autosave (2s, coalesced server-side), Save = new version, version
/// history and compare, the agent's live edits (diff review) and AI suggestions.
struct DocumentEditorView: View {
    private struct SignedReply: Identifiable {
        let id = UUID()
        let compose: EmailComposeModel
    }

    @Environment(ThemeStore.self) private var theme
    let model: AppModel
    let documentID: String
    var onTitle: (String) -> Void = { _ in }
    var onDeleted: () -> Void = {}
    @State private var editor: DocEditorModel?
    @State private var signatures = false
    @State private var exportPDF = false
    @State private var previewPDF = false
    @State private var signedReply: SignedReply?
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
            model.docPane.register(e)
            await e.load()
            onTitle(e.title)
            // Agent edits arrive as doc_* events through the doc pane; this slow
            // refresh only picks up edits made from other clients.
            while !Task.isCancelled {
                try? await Task.sleep(for: .seconds(15))
                await e.refresh()
            }
        }
        .onDisappear { if let e = editor, e.dirty { Task { await e.save() } } }
        .sheet(isPresented: $signatures) { LibSignatureManager(client: model.client) }
        .sheet(isPresented: $exportPDF) { if let editor { PDFExportSheet(editor: editor) } }
        .sheet(isPresented: $previewPDF) { if let editor { PDFFilledPreview(editor: editor) } }
        .sheet(item: $signedReply) { r in
            EmailComposeScreen(app: model, compose: r.compose).frame(minWidth: 680, minHeight: 540)
        }
    }

    @ViewBuilder private func content(_ e: DocEditorModel) -> some View {
        let p = theme.palette
        HStack(spacing: 0) {
            VStack(spacing: 0) {
                header(e)
                if e.review == nil { toolbar(e) }
                main(e)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                    .background(p.bg)
                    .overlay(alignment: .topTrailing) {
                        if e.review == nil, e.view == .write, e.currentSuggestion != nil {
                            DocSuggestionCard(editor: e).padding(12).transition(.opacity.combined(with: .move(edge: .top)))
                        }
                    }
                    .overlay(alignment: .bottom) {
                        if let t = e.toast {
                            Text(t).font(.ody(11)).padding(.horizontal, 12).padding(.vertical, 6)
                                .background(p.panel, in: .rect(cornerRadius: 8))
                                .overlay(RoundedRectangle(cornerRadius: 8).stroke(p.border))
                                .padding(.bottom, 12).transition(.opacity)
                        }
                    }
                if let out = e.runOutput, e.isRunnable { runPanel(e, out) }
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
        .animation(Motion.fast, value: e.suggestions.count)
        .animation(Motion.fast, value: e.toast)
        .sheet(item: Binding(get: { e.viewingVersion }, set: { e.viewingVersion = $0 })) { v in
            LibVersionSheet(editor: e, version: v)
        }
    }

    @ViewBuilder private func main(_ e: DocEditorModel) -> some View {
        if e.review != nil {
            DocReviewView(editor: e, font: Self.editorFont(fontSize, mono: true))
        } else if e.view == .pages, e.pdfBacked {
            PDFPaneView(editor: e)
        } else if e.view == .preview, e.isMarkdown {
            ScrollView {
                MarkdownView(e.text).frame(maxWidth: 760, alignment: .leading).padding(18)
                    .frame(maxWidth: .infinity)
            }
            .environment(\.chatClient, model.client)
        } else if e.view == .preview, e.isCSV {
            LibCSVTable(rows: DocEditorModel.parseCSV(e.text))
        } else if e.view == .preview, e.isRenderable {
            DocHTMLPreview(source: e.text, language: e.language)
        } else {
            DocCodeTextView(editor: e, font: Self.editorFont(fontSize, mono: !e.isMarkdown), palette: theme.palette,
                            light: theme.isLight, lineNumbers: !e.isMarkdown || e.pdfBacked,
                            highlight: e.suggestionRange)
        }
    }

    // MARK: Header (title, type, live / version state)

    private func header(_ e: DocEditorModel) -> some View {
        let p = theme.palette
        @Bindable var e = e
        return HStack(spacing: 8) {
            Image(systemName: LibIcon.symbol(e.pdfBacked ? "pdf" : e.language)).font(.system(size: 12)).foregroundStyle(p.accent)
            TextField("Untitled", text: $e.title)
                .textFieldStyle(.plain).font(.ody(14, .semibold))
                .onSubmit { Task { await e.commitTitle(); onTitle(e.title) } }
                .accessibilityLabel("Document title")
            if e.live {
                HStack(spacing: 4) {
                    Circle().fill(p.accent).frame(width: 6, height: 6)
                    Text("updated").font(.ody(10))
                }
                .foregroundStyle(p.accent).transition(.opacity)
                .help("The agent updated this document")
            }
            Text(e.statusText).font(.ody(10)).foregroundStyle(p.muted)
            if e.version > 1 {
                OdyIconButton(symbol: "arrow.left.arrow.right", label: e.review != nil ? "Close compare" : "Compare with previous version",
                              tinted: e.review != nil) { Task { await e.compareWithPrevious() } }
            }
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

    // MARK: Toolbar (document.js initMdToolbar + the Code / Run-or-View toggle)

    private func toolbar(_ e: DocEditorModel) -> some View {
        let p = theme.palette
        let writing = e.view == .write
        return HStack(spacing: 2) {
            viewToggles(e)
            if e.isMarkdown && writing {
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
                Button {
                    let urls = pickFiles(types: ["png", "jpg", "jpeg", "gif", "webp", "svg", "bmp", "avif", "heic"], multiple: true)
                    Task { await e.insertImages(urls) }
                } label: { Image(systemName: "photo").font(.system(size: 12)).frame(width: 26, height: 26).contentShape(.rect) }
                    .buttonStyle(.plain).help("Insert image").accessibilityLabel("Insert image")
                Menu {
                    ForEach([MarkdownFormat.code, .codeblock], id: \.self) { f in Button(f.label) { e.apply(f) } }
                } label: { Image(systemName: "chevron.left.forwardslash.chevron.right").font(.system(size: 11)) }
                    .menuStyle(.button).buttonStyle(.plain).fixedSize().frame(width: 30, height: 26)
                    .help("Code").accessibilityLabel("Code")
                fmt(e, .hr, symbol: "minus")
            }
            Spacer()
            if writing {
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

    /// Markdown Write/Preview, CSV Edit/Table, HTML Code/Preview, code Code + Run, PDF Pages/Source.
    @ViewBuilder private func viewToggles(_ e: DocEditorModel) -> some View {
        let p = theme.palette
        let pair: (String, String, String, String)? =
            e.pdfBacked ? ("Source", "chevron.left.forwardslash.chevron.right", "Pages", "doc.richtext") :
            e.isMarkdown ? ("Write", "square.and.pencil", "Preview", "eye") :
            e.isCSV ? ("Edit", "square.and.pencil", "Table", "tablecells") :
            e.isRenderable ? ("Code", "chevron.left.forwardslash.chevron.right", "Preview", "play.fill") : nil
        if let pair {
            HStack(spacing: 0) {
                viewToggle(e, .write, title: pair.0, symbol: pair.1)
                viewToggle(e, e.pdfBacked ? .pages : .preview, title: pair.2, symbol: pair.3)
            }
            .padding(2).background(p.tint(5), in: .rect(cornerRadius: 6))
        }
        if e.isRunnable {
            Button { e.run() } label: {
                Label(e.running ? "Running…" : "Run", systemImage: "play.fill").font(.ody(10, .semibold))
                    .padding(.horizontal, 8).padding(.vertical, 3)
                    .foregroundStyle(p.accent)
                    .background(p.accent.opacity(0.12), in: .rect(cornerRadius: 5))
            }
            .buttonStyle(.plain).disabled(e.running)
            .keyboardShortcut(.return, modifiers: .command)
            .help(e.language == "javascript" ? "Run with JavaScriptCore (⌘↩)" : "Run on the server (⌘↩)")
        }
    }

    private var sep: some View {
        Rectangle().fill(theme.palette.tint(12)).frame(width: 1, height: 16).padding(.horizontal, 4)
    }

    private func viewToggle(_ e: DocEditorModel, _ v: DocEditorModel.View, title: String, symbol: String) -> some View {
        let p = theme.palette
        let on = e.view == v
        return Button { Task { await e.setView(v) } } label: {
            Label(title, systemImage: symbol).font(.ody(10, on ? .semibold : .regular))
                .padding(.horizontal, 8).padding(.vertical, 3)
                .foregroundStyle(on ? p.accent : p.fg.opacity(0.7))
                .background(on ? p.panel : .clear, in: .rect(cornerRadius: 5))
        }
        .buttonStyle(.plain)
        .keyboardShortcut(v == .write ? "e" : "p", modifiers: [.command, .option])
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

    // MARK: Run output (codeRunner.js output panel)

    private func runPanel(_ e: DocEditorModel, _ out: (text: String, error: Bool)) -> some View {
        let p = theme.palette
        return VStack(alignment: .leading, spacing: 4) {
            HStack {
                Text("Output").font(.ody(10, .semibold)).foregroundStyle(p.muted)
                Spacer()
                OdyIconButton(symbol: "xmark", label: "Close output") { e.runOutput = nil }
            }
            ScrollView {
                Text(out.text).font(.ody(11)).foregroundStyle(out.error ? p.accent : p.fg)
                    .textSelection(.enabled).frame(maxWidth: .infinity, alignment: .leading)
            }
            .frame(maxHeight: 180).fixedSize(horizontal: false, vertical: true)
        }
        .padding(.horizontal, 12).padding(.vertical, 6)
        .background(p.codeBg)
        .overlay(alignment: .top) { Rectangle().fill(p.tint(10)).frame(height: 1) }
    }

    // MARK: Footer (document.js #doc-actions-footer)

    private func footer(_ e: DocEditorModel) -> some View {
        let p = theme.palette
        return HStack(spacing: 8) {
            Button { e.textView?.undoManager?.undo() } label: {
                Label("Undo", systemImage: "arrow.uturn.backward").font(.ody(11))
            }
            .buttonStyle(.plain).foregroundStyle(p.fg.opacity(0.75))
            .disabled(e.view != .write || e.review != nil).help("Undo (⌘Z)")
            Text(e.counts).font(.ody(10)).foregroundStyle(p.muted).lineLimit(1)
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
                if e.pdfBacked {
                    Button("Review & export filled PDF…", systemImage: "square.and.arrow.up.on.square") { exportPDF = true }
                    Button("Preview filled PDF", systemImage: "doc.viewfinder") { Task { await e.save(); previewPDF = true } }
                    if e.canSendSignedReply {
                        Button("Send signed reply", systemImage: "arrowshape.turn.up.left") { Task { await sendSignedReply(e) } }
                    }
                    Button("Re-extract text (OCR)", systemImage: "text.viewfinder") { Task { await e.extractPDFTextOnce(force: true) } }
                    Divider()
                }
                Button("Copy all", systemImage: "doc.on.doc") {
                    NSPasteboard.general.clearContents()
                    NSPasteboard.general.setString(e.text, forType: .string)
                }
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
            .disabled(e.review != nil)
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
            model.docPane.open(id: e.id, title: e.title, language: e.language)
            model.draft = "In document \"\(e.title)\" (id \(e.id)), \(e.selectionLabel ?? ""):\n\n\(quote)\n\n"
            model.feature = .chat
        }
    }

    /// document.js `_sendSignedReply`: the server bakes the filled + signed PDF into a
    /// compose attachment; a reply to the source email opens with it attached.
    private func sendSignedReply(_ e: DocEditorModel) async {
        await e.save()
        e.flash("Preparing signed reply…")
        do {
            let r = try await model.client.prepareSignedReply(docID: e.id)
            guard r.ok != false, let att = r.attachment, let uid = r.reply?.sourceUid ?? e.meta?.sourceEmailUid else {
                throw OdysseusError.decoding(r.error ?? "No attachment returned")
            }
            let ref = EmailComposeView.messageID(uid: uid, folder: r.reply?.sourceFolder ?? e.meta?.sourceEmailFolder ?? "INBOX",
                                                 accountID: r.reply?.accountId ?? e.meta?.sourceEmailAccountId)
            let compose = EmailComposeModel(client: model.client, replyTo: ref, forward: false)
            await compose.load()
            var d = compose.draft
            if !d.attachments.contains(where: { $0.filename == att.filename }) { d.attachments.append(att) }
            if d.body.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                let first = (r.reply?.toName ?? "").split(separator: " ").first.map { " \($0)" } ?? ""
                d.body = "Hi\(first),\n\nPlease find the signed copy attached.\n\nBest,\n"
            }
            d.updatedAt = .now
            // The compose screen reloads on appear and restores this stored draft.
            if let data = try? JSONEncoder().encode(d) {
                UserDefaults.standard.set(data, forKey: EmailComposeModel.storePrefix + d.storageKey)
            }
            compose.draft = d
            signedReply = SignedReply(compose: compose)
        } catch {
            e.flash("Couldn't prepare signed reply: \(AppModel.describe(error))")
        }
    }

    static func editorFont(_ size: Double, mono: Bool) -> NSFont {
        mono ? BrainCodeEditor.firaCode(size)
             : NSFontManager.shared.font(withFamily: "Fira Code", traits: [], weight: 5, size: size) ?? .systemFont(ofSize: size)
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
