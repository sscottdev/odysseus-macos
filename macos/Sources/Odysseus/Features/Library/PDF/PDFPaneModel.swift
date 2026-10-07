import AppKit
import OdysseusKit
import PDFKit
import SwiftUI

/// The interactive PDF view's state (document.js `_renderPdfPane`, `_buildAnnotation`,
/// `_savePdfPaneToMarkdown`, `_aiFillAnnotations`, `_undoPdfPaneAction`). PDFKit draws
/// the pages from the uploaded original; the server's render-pages gives the form
/// fields. Every edit rewrites the doc's markdown, which the editor autosaves (600ms).
@MainActor @Observable
final class PDFPaneModel {
    struct Page: Identifiable {
        let id: Int
        /// Width / height.
        var aspect: Double
        /// Server render size in px; field rects are in these units.
        var size: CGSize
        var fields: [PDFPages.Field]
    }

    /// What a signature pick is for.
    enum SignTarget: Identifiable, Equatable {
        case field(String)
        case annotation(String)
        var id: String { switch self { case let .field(n): "f:" + n; case let .annotation(a): "a:" + a } }
    }

    let editor: DocEditorModel
    var client: OdysseusClient { editor.client }
    var phase: LoadState<Void> = .loading
    var pages: [Page] = []
    var images: [Int: NSImage] = [:]
    /// Why form fields aren't shown (PyMuPDF missing server-side, say).
    var note: String?
    var values: [String: JSONValue] = [:]
    var annotations: [PDFMarkup.Annotation] = []
    var dropMode: PDFMarkup.Annotation.Kind?
    var signatures: [String: NSImage] = [:]
    var signing: SignTarget?
    var aiBusy = false
    var lastLineHeight = 1.3
    var canUndo: Bool { !undoStack.isEmpty }
    private var undoStack: [String] = []

    init(editor: DocEditorModel) { self.editor = editor }

    func load() async {
        let md = editor.text
        annotations = PDFMarkup.annotations(in: md)
        lastLineHeight = annotations.last { $0.kind == .text }?.lineHeight ?? 1.3
        var meta: PDFPages?
        do { meta = try await client.pdfPages(docID: editor.id) } catch {
            note = "Form fields unavailable: \(AppModel.describe(error))"
        }
        var pdf: PDFDocument?
        if let up = PDFMarkup.sourceUploadID(md), let data = try? await client.uploadedFile(id: up) { pdf = PDFDocument(data: data) }
        if let meta {
            pages = meta.pages.map { Page(id: $0.page, aspect: $0.width / max(1, $0.height),
                                          size: CGSize(width: $0.width, height: $0.height), fields: $0.fields) }
            for f in meta.pages.flatMap(\.fields) { values[f.name] = f.value ?? .string("") }
        } else if let pdf {
            pages = (0..<pdf.pageCount).compactMap { i in
                guard let b = pdf.page(at: i)?.bounds(for: .cropBox) else { return nil }
                return Page(id: i + 1, aspect: b.width / max(1, b.height), size: b.size, fields: [])
            }
        }
        guard !pages.isEmpty else {
            phase = .failed(note ?? "Couldn't load the source PDF")
            return
        }
        phase = .loaded(())
        await loadSignatures()
        for page in pages {
            if let p = pdf?.page(at: page.id - 1) {
                images[page.id] = p.thumbnail(of: NSSize(width: 1400, height: 1400 / page.aspect), for: .cropBox)
            } else if let data = try? await client.pdfPagePNG(docID: editor.id, page: page.id) {
                images[page.id] = NSImage(data: data)
            }
        }
    }

    func loadSignatures() async {
        for s in (try? await client.signatures()) ?? [] {
            if let d = s.pngData, let img = NSImage(data: d) { signatures[s.id] = img }
        }
    }

    // MARK: Form fields

    func string(_ f: PDFPages.Field) -> String {
        switch values[f.name] {
        case let .string(s)?: s
        case let .number(n)?: n.formatted()
        default: ""
        }
    }

    func checked(_ f: PDFPages.Field) -> Bool { values[f.name]?.boolValue ?? false }

    func signatureID(_ f: PDFPages.Field) -> String? {
        let s = string(f)
        return s.hasPrefix("signature:") ? String(s.dropFirst("signature:".count)).trimmingCharacters(in: .whitespaces) : nil
    }

    func set(_ f: PDFPages.Field, _ v: PDFMarkup.FieldValue) {
        switch v {
        case let .text(s), let .choice(s): values[f.name] = .string(s)
        case let .checkbox(b): values[f.name] = .bool(b)
        case let .signature(id): values[f.name] = .string(id.map { "signature:\($0)" } ?? "")
        }
        editor.setFromPane(PDFMarkup.setField(editor.text, name: f.name, v))
    }

    // MARK: Annotations

    func drop(page: Int, x: Double, y: Double) {
        guard let kind = dropMode else { return }
        pushUndo()
        let a = PDFMarkup.Annotation.dropped(kind, page: page, at: x, y, lineHeight: lastLineHeight)
        annotations.append(a)
        commit()
        if kind == .signature { signing = .annotation(a.id) }
    }

    func update(_ id: String, snapshot: Bool = false, _ change: (inout PDFMarkup.Annotation) -> Void) {
        guard let i = annotations.firstIndex(where: { $0.id == id }) else { return }
        if snapshot { pushUndo() }
        change(&annotations[i])
        if annotations[i].kind == .text { lastLineHeight = annotations[i].lineHeight }
        commit()
    }

    func remove(_ id: String) {
        pushUndo()
        annotations.removeAll { $0.id == id }
        commit()
    }

    /// Line spacing applies to every text box, like the web's per-doc preference.
    func setLineHeight(_ lh: Double) {
        lastLineHeight = lh
        for i in annotations.indices where annotations[i].kind == .text { annotations[i].lineHeight = lh }
        commit()
    }

    private func commit() {
        editor.setFromPane(PDFMarkup.writeAnnotations(editor.text, annotations))
    }

    private func pushUndo() {
        let md = editor.text
        guard undoStack.last != md else { return }
        undoStack.append(md)
        if undoStack.count > 50 { undoStack.removeFirst() }
    }

    func undo() {
        guard let prev = undoStack.popLast() else { return }
        editor.setFromPane(prev)
        annotations = PDFMarkup.annotations(in: prev)
    }

    func pick(_ sig: SavedSignature) {
        if let d = sig.pngData, let img = NSImage(data: d) { signatures[sig.id] = img }
        UserDefaults.standard.set(sig.id, forKey: Self.lastSignatureKey)
        switch signing {
        case let .field(name)?:
            if let f = pages.flatMap(\.fields).first(where: { $0.name == name }) { set(f, .signature(sig.id)) }
        case let .annotation(id)?:
            update(id) { $0.value = "signature:\(sig.id)" }
        case nil: break
        }
        signing = nil
    }

    static let lastSignatureKey = "library.lastSignature"

    /// The vision model proposes annotations for an instruction (`_aiFillAnnotations`).
    func aiFill() async {
        guard let instruction = prompt("What should the AI fill in?",
                                       placeholder: "My name is Jane Doe, address 123 Main St, dob 1990-01-15", button: "Fill"),
              !instruction.trimmingCharacters(in: .whitespaces).isEmpty else { return }
        aiBusy = true
        defer { aiBusy = false }
        do {
            let proposed = try await client.aiFillAnnotations(docID: editor.id, instruction: instruction)
            guard !proposed.isEmpty else { editor.flash("AI found nothing to fill"); return }
            pushUndo()
            annotations += proposed
            commit()
            await editor.save()
            editor.flash("AI added \(proposed.count) annotations")
        } catch {
            editor.flash("AI fill failed: \(AppModel.describe(error))")
        }
    }
}
