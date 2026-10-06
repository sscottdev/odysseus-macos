import AppKit
import OdysseusKit
import SwiftUI

/// Export submenu (document.js showExportMenu): pick a format, the server converts
/// (`GET /api/documents/{id}/export`), then an NSSavePanel writes the file. PDF-backed
/// documents also offer the filled + signed original (`/api/document/{id}/export-pdf`).
struct DocumentExportMenu: View {
    let model: AppModel
    let documentID: String
    /// Lets an open editor flush unsaved edits before the server renders the file.
    var beforeExport: (() async -> Void)? = nil
    var pdfBacked = false

    var body: some View {
        Menu {
            if pdfBacked {
                Button("Filled PDF (.pdf)") { run(filled: true, format: .pdf) }
                Divider()
            }
            ForEach(DocumentExportFormat.allCases, id: \.self) { f in
                Button(f.label) { run(filled: false, format: f) }
            }
        } label: {
            Label("Export", systemImage: "square.and.arrow.up")
        }
        .help("Export as…")
    }

    private func run(filled: Bool, format: DocumentExportFormat) {
        Task { @MainActor in
            await beforeExport?()
            do {
                let doc = try await model.client.document(id: documentID)
                let data = filled ? try await model.client.exportFilledPDF(id: documentID)
                                  : try await model.client.exportDocument(id: documentID, format: format)
                let ext = filled ? "pdf" : format.fileExtension(language: doc.language)
                _ = saveFile(data, suggestedName: Self.fileName(doc.displayTitle, version: doc.versionCount, ext: ext))
            } catch {
                let alert = NSAlert()
                alert.messageText = "Export failed"
                alert.informativeText = AppModel.describe(error)
                alert.runModal()
            }
        }
    }

    /// document.js `_getExportBaseName`: unsafe characters → "_", plus "_vN".
    nonisolated static func fileName(_ title: String, version: Int? = nil, ext: String) -> String {
        let safe = title.replacingOccurrences(of: #"[^A-Za-z0-9_\-. ]"#, with: "_", options: .regularExpression)
            .trimmingCharacters(in: .whitespaces)
        return (safe.isEmpty ? "document" : safe) + (version.map { "_v\($0)" } ?? "") + "." + ext
    }
}
