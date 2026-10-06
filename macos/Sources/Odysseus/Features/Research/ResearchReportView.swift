import AppKit
import OdysseusKit
import SwiftUI

/// A finished report, rendered natively from the saved research JSON
/// (`/api/research/detail`): category hero, stats, sources, then the markdown body.
/// Web: panel.js `_renderResult` and the visual report (src/visual_report.py), which
/// renders the same markdown + sources as an HTML page.
struct ResearchReportView: View {
    @Environment(ThemeStore.self) private var theme
    let model: AppModel
    let store: ResearchStore
    let id: String
    let close: () -> Void

    @State private var state: LoadState<ResearchReport> = .loading
    @State private var showAllSources = false
    @State private var busy: String?
    @State private var actionError: String?
    @State private var confirmDelete = false

    static let categories: [String: (label: String, symbol: String)] = [
        "product": ("Product", "bag"),
        "comparison": ("Comparison", "rectangle.split.2x1"),
        "howto": ("How-to Guide", "checklist"),
        "landscape": ("Landscape", "square.grid.2x2"),
        "factcheck": ("Fact-check", "checkmark.shield"),
    ]

    var body: some View {
        let p = theme.palette
        VStack(spacing: 0) {
            HStack(spacing: 8) {
                OdyButton("‹ All research", action: close).keyboardShortcut(.cancelAction)
                Spacer()
                if let actionError { Text(actionError).font(.ody(11)).foregroundStyle(p.accent).lineLimit(1) }
                OdyButton(busy == "discuss" ? "Creating…" : "Discuss") { Task { await discuss() } }
                    .help("Open a follow-up chat with this research as context")
                OdyButton(busy == "copied" ? "Copied" : "Copy") { copy() }
                    .help("Copy the report, findings and sources as markdown")
                OdyIconButton(symbol: "trash", label: "Delete research") { confirmDelete = true }
            }
            .padding(.horizontal, 20).padding(.vertical, 10)
            Rectangle().fill(p.tint(8)).frame(height: 1)
            Loadable(state: state, retry: { Task { await load() } }) { report in
                ScrollView { content(report).padding(24).frame(maxWidth: 760, alignment: .leading) }
                    .frame(maxWidth: .infinity)
            }
        }
        .task(id: id) { await load() }
        .confirmationDialog("Delete this research? This permanently removes it from disk.", isPresented: $confirmDelete) {
            Button("Delete", role: .destructive) {
                Task {
                    do { try await store.delete(id); close() } catch { actionError = AppModel.describe(error) }
                }
            }
        }
    }

    private func load() async {
        state = .loading
        do {
            var r = try await model.client.researchDetail(id)
            if r.result == nil { r = try await model.client.researchResult(id) }
            state = .loaded(r)
        } catch {
            state = .failed(AppModel.describe(error))
        }
    }

    @ViewBuilder
    private func content(_ r: ResearchReport) -> some View {
        let p = theme.palette
        let sources = (r.sources ?? []).filter { $0.url != nil || $0.title != nil }
        VStack(alignment: .leading, spacing: 16) {
            // Hero (panel.js .research-hero)
            HStack(alignment: .top, spacing: 12) {
                let cat = Self.categories[r.category ?? ""]
                Image(systemName: cat?.symbol ?? "doc.text.magnifyingglass")
                    .font(.system(size: 18, weight: .medium)).foregroundStyle(p.accent)
                    .frame(width: 40, height: 40).background(p.accent.opacity(0.12), in: .rect(cornerRadius: 10))
                VStack(alignment: .leading, spacing: 4) {
                    SectionHeader(cat?.label ?? "Deep Research")
                    Text(r.query ?? "Research").font(.ody(16, .semibold)).textSelection(.enabled)
                }
                Spacer(minLength: 0)
                if let image = sources.lazy.compactMap({ $0.image ?? $0.ogImage }).first(where: { $0.hasPrefix("https://") }),
                   let url = URL(string: image) {
                    AsyncImage(url: url) { $0.resizable().scaledToFill() } placeholder: { p.tint(5) }
                        .frame(width: 120, height: 72).clipShape(.rect(cornerRadius: 6))
                        .accessibilityHidden(true)
                }
            }
            if let stats = r.stats, !stats.isEmpty {
                HStack(spacing: 6) {
                    ForEach(stats.keys.sorted(), id: \.self) { key in
                        let value = stats[key].map(Self.display) ?? ""
                        Text("\(Text(key).foregroundStyle(p.muted)) \(Text(value).fontWeight(.semibold))")
                            .font(.ody(10))
                            .padding(.horizontal, 8).padding(.vertical, 3)
                            .background(p.tint(6), in: .capsule)
                    }
                }
            }
            if !sources.isEmpty {
                VStack(alignment: .leading, spacing: 6) {
                    SectionHeader("Sources (\(sources.count))")
                    FlowLayout(spacing: 6) {
                        ForEach(Array((showAllSources ? sources : Array(sources.prefix(10))).enumerated()), id: \.offset) { _, s in
                            sourceChip(s)
                        }
                        if sources.count > 10 && !showAllSources {
                            Button("+\(sources.count - 10) more") { showAllSources = true }
                                .buttonStyle(.plain).font(.ody(11)).foregroundStyle(p.accent)
                        }
                    }
                }
            }
            Rectangle().fill(p.tint(8)).frame(height: 1)
            if let text = r.result, !text.isEmpty {
                ReportMarkdown(Self.stripThinking(text))
            } else {
                Text("This research produced no report.").font(.ody(12)).foregroundStyle(p.muted)
            }
        }
    }

    private func sourceChip(_ s: ResearchSource) -> some View {
        let p = theme.palette
        let title = s.title?.isEmpty == false ? s.title! : (s.url ?? "")
        let label = Text(title).font(.ody(11)).lineLimit(1).truncationMode(.middle)
            .padding(.horizontal, 8).padding(.vertical, 4).frame(maxWidth: 260)
            .background(p.tint(5), in: .rect(cornerRadius: 6))
            .overlay(RoundedRectangle(cornerRadius: 6).stroke(p.border.opacity(0.6)))
        return Group {
            // Only http(s) links open (panel.js _safeSourceHref).
            if let raw = s.url, let url = URL(string: raw), ["http", "https"].contains(url.scheme) {
                Link(destination: url) { label.foregroundStyle(p.fg) }.help(raw)
            } else {
                label.foregroundStyle(p.muted)
            }
        }
    }

    // MARK: Actions

    private func discuss() async {
        busy = "discuss"
        defer { busy = nil }
        do {
            let sid = try await model.client.researchSpinoff(id)
            await model.refreshSessions()
            await model.open(sid)
        } catch {
            actionError = AppModel.describe(error)
        }
    }

    /// panel.js `_copyResult`: report, then raw findings, then sources.
    private func copy() {
        guard case let .loaded(r) = state, let result = r.result else { return }
        var text = "# \(r.query ?? "")\n\n\(result)"
        if let findings = r.rawFindings, !findings.isEmpty {
            text += "\n\n---\n## Raw Findings\n"
            for f in findings { text += "\n### \(f.title ?? "Untitled")\nSource: \(f.url ?? "")\n\(f.summary ?? "")\n" }
        }
        if let sources = r.sources, !sources.isEmpty {
            text += "\n\n---\n## Sources\n" + sources.map { "- [\($0.title ?? $0.url ?? "")](\($0.url ?? ""))" }.joined(separator: "\n")
        }
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(text, forType: .string)
        busy = "copied"
        Task { try? await Task.sleep(for: .seconds(2)); if busy == "copied" { busy = nil } }
    }

    static func display(_ v: JSONValue) -> String {
        switch v {
        case let .string(s): s
        case let .number(n): n.rounded() == n ? String(Int(n)) : String(format: "%.1f", n)
        case let .bool(b): b ? "yes" : "no"
        default: ""
        }
    }

    static func stripThinking(_ s: String) -> String {
        s.replacing(/<think>[\s\S]*?<\/think>/, with: "").trimmingCharacters(in: .whitespacesAndNewlines)
    }
}

/// Wrapping row layout for chips.
struct FlowLayout: Layout {
    var spacing: CGFloat = 6

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        let rows = arrange(proposal.width ?? .infinity, subviews)
        return CGSize(width: rows.map(\.width).max() ?? 0, height: rows.last.map { $0.y + $0.height } ?? 0)
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        for row in arrange(bounds.width, subviews) {
            var x = bounds.minX
            for i in row.items {
                let size = subviews[i].sizeThatFits(.unspecified)
                subviews[i].place(at: CGPoint(x: x, y: bounds.minY + row.y), proposal: ProposedViewSize(size))
                x += size.width + spacing
            }
        }
    }

    private func arrange(_ width: CGFloat, _ subviews: Subviews) -> [(items: [Int], y: CGFloat, width: CGFloat, height: CGFloat)] {
        var rows: [(items: [Int], y: CGFloat, width: CGFloat, height: CGFloat)] = []
        var cur: (items: [Int], y: CGFloat, width: CGFloat, height: CGFloat) = ([], 0, 0, 0)
        for (i, v) in subviews.enumerated() {
            let s = v.sizeThatFits(.unspecified)
            if !cur.items.isEmpty, cur.width + spacing + s.width > width {
                rows.append(cur)
                cur = ([], cur.y + cur.height + spacing, 0, 0)
            }
            cur.width += (cur.items.isEmpty ? 0 : spacing) + s.width
            cur.height = max(cur.height, s.height)
            cur.items.append(i)
        }
        if !cur.items.isEmpty { rows.append(cur) }
        return rows
    }
}

/// Block-level markdown (headings, lists, quotes, code, tables) from Foundation's
/// parser: `AttributedString(markdown:)` tags every run with its block's
/// `PresentationIntent`, so runs are grouped back into blocks and laid out natively.
/// ponytail: tables render as one line per row with │ separators; a grid needs a real table view.
struct ReportMarkdown: View {
    @Environment(ThemeStore.self) private var theme

    enum Kind: Equatable {
        case paragraph, heading(Int), item(depth: Int, ordinal: Int?), code(String), quote, row(header: Bool), rule
    }
    struct Block { var kind: Kind; var text: AttributedString }

    let blocks: [Block]
    init(_ markdown: String) { blocks = Self.parse(markdown) }

    var body: some View {
        let p = theme.palette
        VStack(alignment: .leading, spacing: 8) {
            ForEach(Array(blocks.enumerated()), id: \.offset) { _, block in
                switch block.kind {
                case let .heading(level):
                    Text(style(block.text, p))
                        .font(.ody(level == 1 ? 17 : level == 2 ? 15 : 13, .semibold))
                        .foregroundStyle(level <= 2 ? p.accent : p.fg)
                        .padding(.top, level <= 2 ? 10 : 4)
                case let .item(depth, ordinal):
                    HStack(alignment: .firstTextBaseline, spacing: 6) {
                        Text(ordinal.map { "\($0)." } ?? "•").foregroundStyle(p.accent)
                        Text(style(block.text, p))
                    }
                    .padding(.leading, CGFloat(depth - 1) * 16)
                case let .code(lang):
                    CodeBlock(lang: lang, code: String(block.text.characters).trimmingCharacters(in: .newlines))
                case .quote:
                    Text(style(block.text, p)).foregroundStyle(p.fg.opacity(0.8))
                        .padding(.leading, 10)
                        .overlay(alignment: .leading) { Rectangle().fill(p.accent.opacity(0.6)).frame(width: 2) }
                case let .row(header):
                    Text(style(block.text, p)).fontWeight(header ? .semibold : .regular)
                        .padding(.horizontal, 8).padding(.vertical, 4)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .background(header ? p.tint(8) : p.tint(3))
                case .rule:
                    Rectangle().fill(p.tint(10)).frame(height: 1).padding(.vertical, 4)
                case .paragraph:
                    Text(style(block.text, p))
                }
            }
        }
        .font(.ody(12))
        .lineSpacing(3)
        .textSelection(.enabled)
    }

    /// Inline code gets the code background; links the accent colour.
    private func style(_ text: AttributedString, _ p: Palette) -> AttributedString {
        var out = text
        for run in out.runs {
            if run.inlinePresentationIntent?.contains(.code) == true { out[run.range].backgroundColor = p.codeBg }
            if run.link != nil { out[run.range].foregroundColor = p.accent }
        }
        return out
    }

    static func parse(_ markdown: String) -> [Block] {
        guard let doc = try? AttributedString(markdown: markdown, options: .init(
            interpretedSyntax: .full, failurePolicy: .returnPartiallyParsedIfPossible))
        else { return [Block(kind: .paragraph, text: AttributedString(markdown))] }

        var blocks: [Block] = []
        var lastBlock: Int?, lastCell: Int?
        for run in doc.runs {
            let comps = run.presentationIntent?.components ?? []  // innermost first
            // Table cells group by their row; everything else by its innermost block.
            let row = comps.first { if case .tableRow = $0.kind { true } else if case .tableHeaderRow = $0.kind { true } else { false } }
            let key = (row ?? comps.first)?.identity ?? -1
            let cell = comps.first { if case .tableCell = $0.kind { true } else { false } }?.identity
            let text = AttributedString(doc[run.range])
            if key == lastBlock, !blocks.isEmpty {
                if row != nil, cell != lastCell { blocks[blocks.count - 1].text += AttributedString("  │  ") }
                blocks[blocks.count - 1].text += text
            } else {
                blocks.append(Block(kind: kind(comps), text: text))
            }
            lastBlock = key
            lastCell = cell
        }
        return blocks
    }

    private static func kind(_ comps: [PresentationIntent.IntentType]) -> Kind {
        var listDepth = 0, ordinal: Int?, isItem = false, quote = false, ordered = false
        for c in comps {
            switch c.kind {
            case let .header(level): return .heading(level)
            case let .codeBlock(lang): return .code(lang ?? "")
            case .thematicBreak: return .rule
            case .tableHeaderRow: return .row(header: true)
            case .tableRow: return .row(header: false)
            case let .listItem(n): if !isItem { isItem = true; ordinal = n }
            case .orderedList: if listDepth == 0 { ordered = true }; listDepth += 1
            case .unorderedList: listDepth += 1
            case .blockQuote: quote = true
            default: break
            }
        }
        if isItem { return .item(depth: max(1, listDepth), ordinal: ordered ? ordinal : nil) }
        return quote ? .quote : .paragraph
    }
}
