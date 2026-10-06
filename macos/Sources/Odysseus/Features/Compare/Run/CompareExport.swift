import AppKit
import OdysseusKit
import SwiftUI
import UniformTypeIdentifiers

/// Compare's Export menu (web: index.js _toggleExportMenu): copy as Markdown, save .md,
/// and print, which lays out a native view on paper instead of opening a browser window.
enum CompareExport {
    @MainActor static func copyMarkdown(_ run: CompareRun) {
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(run.exportMarkdown(), forType: .string)
    }

    @MainActor static func saveMarkdown(_ run: CompareRun) {
        let panel = NSSavePanel()
        panel.allowedContentTypes = [UTType(filenameExtension: "md") ?? .plainText]
        let stamp = Date.now.formatted(.iso8601.year().month().day().time(includingFractionalSeconds: false)
            .dateSeparator(.dash).timeSeparator(.omitted).dateTimeSeparator(.standard))
        panel.nameFieldStringValue = "compare-\(stamp).md"
        guard panel.runModal() == .OK, let url = panel.url else { return }
        try? Data(run.exportMarkdown().utf8).write(to: url)
    }

    /// Prints a paper-styled native view of the comparison through NSPrintOperation.
    @MainActor static func print(_ run: CompareRun) {
        let info = NSPrintInfo.shared.copy() as? NSPrintInfo ?? NSPrintInfo()
        info.horizontalPagination = .fit
        info.verticalPagination = .automatic
        info.isVerticallyCentered = false
        let width = info.paperSize.width - info.leftMargin - info.rightMargin
        let host = NSHostingView(rootView: ComparePrintView(
            prompt: run.lastPrompt, mode: run.mode, blind: run.blind, entries: run.exportEntries)
            .frame(width: width))
        host.appearance = NSAppearance(named: .aqua)  // paper is white whatever the app theme
        host.frame = NSRect(origin: .zero, size: CGSize(width: width, height: host.fittingSize.height))
        let op = NSPrintOperation(view: host, printInfo: info)
        op.jobTitle = "Compare"
        if let window = NSApp.keyWindow {
            op.runModal(for: window, delegate: nil, didRun: nil, contextInfo: nil)
        } else {
            op.run()
        }
    }
}

/// The printed page: prompt, then each model's answer with its metrics. Uses system
/// label colours so ink stays dark on white regardless of the on-screen theme.
struct ComparePrintView: View {
    let prompt: String
    let mode: CompareMode
    let blind: Bool
    let entries: [CompareRun.ExportEntry]

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text("Compare").font(.odySans(20, .semibold))
            Text("\(Date.now.formatted(date: .abbreviated, time: .shortened)) · \(mode.rawValue)\(blind ? " (blind)" : "")")
                .font(.ody(10)).foregroundStyle(.secondary)
            Text(prompt.isEmpty ? "(no prompt yet)" : prompt)
                .font(.ody(11)).padding(10)
                .frame(maxWidth: .infinity, alignment: .leading)
                .overlay(RoundedRectangle(cornerRadius: 6).stroke(.separator))
            ForEach(Array(entries.enumerated()), id: \.offset) { _, entry in
                VStack(alignment: .leading, spacing: 6) {
                    Text(entry.name).font(.ody(13, .semibold))
                    if let metrics = entry.metrics { Text(metrics).font(.ody(9)).foregroundStyle(.secondary) }
                    Divider()
                    Text(entry.text.isEmpty ? AttributedString("(no response)") : ((try? AttributedString(markdown: entry.text, options: .init(interpretedSyntax: .inlineOnlyPreservingWhitespace))) ?? AttributedString(entry.text)))
                        .font(.ody(10)).lineSpacing(2)
                        .fixedSize(horizontal: false, vertical: true)
                }
                .padding(.top, 8)
            }
        }
        .foregroundStyle(.primary)
        .padding(.vertical, 4)
        .frame(maxWidth: .infinity, alignment: .leading)
    }
}
