import AppKit
import OdysseusKit
import SwiftUI

/// "Export filled PDF" review (document.js `_openExportPdfModal`): every form field
/// the export will write, grouped by page, editable before download. Signature
/// fields default to the last-used signature. Download writes the values back into
/// the doc's markdown, saves, then fetches `/api/document/{id}/export-pdf`.
struct PDFExportSheet: View {
    @Environment(ThemeStore.self) private var theme
    @Environment(\.dismiss) private var dismiss
    let editor: DocEditorModel
    @State private var phase: LoadState<PDFExportPreview> = .loading
    @State private var values: [String: JSONValue] = [:]
    @State private var signatures: [String: SavedSignature] = [:]
    @State private var saved: [SavedSignature] = []
    @State private var signing: String?
    @State private var status: String?
    @State private var busy = false

    var body: some View {
        let p = theme.palette
        VStack(alignment: .leading, spacing: 10) {
            HStack {
                Text("Export filled PDF").font(.odySans(15, .semibold)).foregroundStyle(p.accent)
                Spacer()
                OdyIconButton(symbol: "xmark", label: "Close") { dismiss() }
            }
            Loadable(state: phase, retry: { Task { await load() } }) { preview in form(preview) }
            HStack {
                if let status { Text(status).font(.ody(10)).foregroundStyle(p.muted) }
                Spacer()
                OdyButton("Cancel") { dismiss() }
                OdyButton(busy ? "Building PDF…" : "Download PDF", prominent: true) { Task { await download() } }
                    .disabled(busy || !loaded)
            }
        }
        .padding(18)
        .frame(width: 680, height: 600)
        .background(p.panel)
        .task { await load() }
        .sheet(item: Binding(get: { signing.map { Name(id: $0) } }, set: { signing = $0?.id })) { n in
            LibSignaturePicker(client: editor.client) { sig in
                signatures[n.id] = sig
                UserDefaults.standard.set(sig.id, forKey: PDFPaneModel.lastSignatureKey)
                signing = nil
            }
        }
    }

    private struct Name: Identifiable { let id: String }

    private var loaded: Bool { if case .loaded = phase { true } else { false } }

    private func form(_ preview: PDFExportPreview) -> some View {
        let p = theme.palette
        let pages = Dictionary(grouping: preview.fields) { $0.page ?? 1 }
        return VStack(alignment: .leading, spacing: 6) {
            Text("\(preview.filled ?? 0) of \(preview.total ?? preview.fields.count) fields filled. Review and adjust below before downloading.")
                .font(.ody(11)).foregroundStyle(p.muted)
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 10) {
                    ForEach(pages.keys.sorted(), id: \.self) { page in
                        SectionHeader("Page \(page)")
                        ForEach(pages[page] ?? []) { f in row(f) }
                    }
                }
                .padding(.vertical, 4)
            }
            .background(p.bg, in: .rect(cornerRadius: 6))
            .overlay(RoundedRectangle(cornerRadius: 6).stroke(p.border))
        }
    }

    private func row(_ f: PDFExportPreview.Field) -> some View {
        let p = theme.palette
        return HStack(spacing: 10) {
            Text(f.label ?? f.name).font(.ody(11)).foregroundStyle(p.fg).lineLimit(2)
                .frame(width: 200, alignment: .leading).help("\(f.name) (\(f.type ?? "text"))")
            if f.isSignature {
                OdyButton(signatures[f.name] == nil ? "Sign here" : "Change") { signing = f.name }
                if let s = signatures[f.name], let d = s.pngData, let img = NSImage(data: d) {
                    Image(nsImage: img).resizable().scaledToFit().frame(maxWidth: 140, maxHeight: 32)
                        .background(Color.white, in: .rect(cornerRadius: 3))
                    OdyIconButton(symbol: "xmark", label: "Remove signature from this field") { signatures[f.name] = nil }
                }
            } else if f.type == "checkbox" {
                Toggle("", isOn: Binding(get: { values[f.name]?.boolValue ?? false }, set: { values[f.name] = .bool($0) }))
                    .toggleStyle(.checkbox).labelsHidden()
            } else if f.type == "choice", let options = f.options, !options.isEmpty {
                Picker("", selection: Binding(get: { values[f.name]?.stringValue ?? "" }, set: { values[f.name] = .string($0) })) {
                    Text("— (none) —").tag("")
                    ForEach(options, id: \.self) { Text($0).tag($0) }
                }
                .labelsHidden().frame(maxWidth: 260)
            } else {
                OdyField("", text: Binding(get: { values[f.name]?.stringValue ?? "" }, set: { values[f.name] = .string($0) }))
                if f.isDate { OdyButton("Today") { values[f.name] = .string(PDFMarkup.today()) } }
            }
            Spacer(minLength: 0)
        }
        .padding(.horizontal, 10)
    }

    private func load() async {
        await editor.save()
        phase = .loading
        saved = (try? await editor.client.signatures()) ?? []
        do {
            let preview = try await editor.client.pdfExportPreview(docID: editor.id)
            let last = UserDefaults.standard.string(forKey: PDFPaneModel.lastSignatureKey).flatMap { id in saved.first { $0.id == id } }
            for f in preview.fields {
                values[f.name] = f.value ?? .string("")
                if f.isSignature {
                    let current = f.value?.stringValue.flatMap { $0.hasPrefix("signature:") ? String($0.dropFirst(10)) : nil }
                    signatures[f.name] = current.flatMap { id in saved.first { $0.id == id } } ?? last
                }
            }
            phase = .loaded(preview)
        } catch { phase = .failed(AppModel.describe(error)) }
    }

    private func download() async {
        guard case let .loaded(preview) = phase else { return }
        busy = true
        defer { busy = false }
        status = "Building PDF…"
        var md = editor.text
        for f in preview.fields {
            let v: PDFMarkup.FieldValue = f.isSignature ? .signature(signatures[f.name]?.id)
                : f.type == "checkbox" ? .checkbox(values[f.name]?.boolValue ?? false)
                : f.type == "choice" ? .choice(values[f.name]?.stringValue ?? "")
                : .text(values[f.name]?.stringValue ?? "")
            md = PDFMarkup.setField(md, name: f.name, v)
        }
        editor.setFromPane(md)
        await editor.save()
        do {
            let data = try await editor.client.exportFilledPDF(id: editor.id)
            if saveFile(data, suggestedName: DocumentExportMenu.fileName(editor.title, ext: "pdf").replacingOccurrences(of: ".pdf", with: "_filled.pdf")) {
                dismiss()
            } else { status = nil }
        } catch {
            status = "Error: \(AppModel.describe(error))"
        }
    }
}
