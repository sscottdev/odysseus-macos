import AppKit
import JavaScriptCore
import OdysseusKit
import SwiftUI

/// Renders a reply's markdown natively (web: markdown.js + style.css .msg rules).
/// Blocks are equatable, so while a reply streams only the growing last block
/// re-lays out; finished blocks are left alone (web: streamingRenderer.js freeze).
struct MarkdownView: View {
    let text: String

    init(_ text: String) { self.text = text }

    var body: some View {
        let blocks = Markdown.parse(text)
        VStack(alignment: .leading, spacing: 8) {
            ForEach(Array(blocks.enumerated()), id: \.offset) { _, block in
                BlockView(block: block).equatable()
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }
}

struct BlockView: View, Equatable {
    @Environment(ThemeStore.self) private var theme
    @Environment(\.chatLook) private var look
    let block: MDBlock

    nonisolated static func == (a: Self, b: Self) -> Bool { a.block == b.block }

    var body: some View {
        let p = theme.palette
        let c = CodePalette(p, light: theme.isLight)
        switch block {
        case let .heading(level, text):
            let sizes: [CGFloat] = [15, 14.3, 13.7, 13.3, 13, 12.4]
            let colors = [c.keyword, c.function, c.string, c.builtin, c.variable, c.number]
            Text(Inline.attributed(text, p, c, emoji: look.shortcodes))
                .font(.ody(sizes[level - 1], level == 1 ? .bold : .semibold))
                .foregroundStyle(colors[level - 1])
                .padding(.top, 4)
                .textSelection(.enabled)
        case let .paragraph(text):
            Text(Inline.attributed(text, p, c, emoji: look.shortcodes)).lineSpacing(3).textSelection(.enabled)
                .fixedSize(horizontal: false, vertical: true)
        case let .code(lang, text, closed):
            CodeBlock(lang: lang, code: text, highlighted: closed)
        case let .list(ordered, start, items):
            VStack(alignment: .leading, spacing: 3) {
                ForEach(Array(items.enumerated()), id: \.offset) { i, item in
                    HStack(alignment: .firstTextBaseline, spacing: 6) {
                        if let checked = item.checked {
                            Image(systemName: checked ? "checkmark.square.fill" : "square")
                                .font(.system(size: 11)).foregroundStyle(checked ? p.accent : p.fg.opacity(0.45))
                        } else {
                            Text(ordered ? "\(start + i)." : "•").foregroundStyle(c.function)
                                .frame(minWidth: ordered ? 16 : 8, alignment: .trailing)
                        }
                        VStack(alignment: .leading, spacing: 4) {
                            ForEach(Array(item.blocks.enumerated()), id: \.offset) { _, b in BlockView(block: b) }
                        }
                        .opacity(item.checked == true ? 0.6 : 1)
                    }
                }
            }
            .padding(.leading, 4)
        case let .quote(blocks):
            VStack(alignment: .leading, spacing: 4) {
                ForEach(Array(blocks.enumerated()), id: \.offset) { _, b in BlockView(block: b) }
            }
            .foregroundStyle(p.fg.opacity(0.75))
            .padding(.horizontal, 12).padding(.vertical, 4)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(p.tint(3), in: UnevenRoundedRectangle(bottomTrailingRadius: 6, topTrailingRadius: 6))
            .overlay(alignment: .leading) { Rectangle().fill(c.function).frame(width: 3) }
        case let .table(header, align, rows):
            ViewThatFits(in: .horizontal) {
                TableBlock(header: header, align: align, rows: rows)
                ScrollView(.horizontal) { TableBlock(header: header, align: align, rows: rows) }
            }
        case let .math(tex):
            ScrollView(.horizontal) {
                MathBlock(tex: tex).font(.ody(14)).textSelection(.enabled)
                    .padding(.vertical, 6).padding(.horizontal, 10)
            }
            .frame(maxWidth: .infinity)
            .background(p.tint(3), in: .rect(cornerRadius: 6))
            .help(tex)
        case let .image(alt, url):
            ChatImage(path: url).accessibilityLabel(alt.isEmpty ? "Image" : alt)
        case let .details(summary, blocks):
            DetailsBlock(summary: summary, blocks: blocks)
        case .rule:
            LinearGradient(colors: [.clear, p.border, .clear], startPoint: .leading, endPoint: .trailing)
                .frame(height: 1).padding(.vertical, 4)
        }
    }
}

/// Inline markdown via AttributedString, recoloured to the web's `.msg` rules.
enum Inline {
    static func attributed(_ s: String, _ p: Palette, _ c: CodePalette, emoji: Bool = false) -> AttributedString {
        let src = LaTeX.inline(emoji ? Emoji.expand(s) : s)
        var a = (try? AttributedString(markdown: src, options: .init(
            interpretedSyntax: .inlineOnlyPreservingWhitespace, failurePolicy: .returnPartiallyParsedIfPossible)))
            ?? AttributedString(src)
        var edits: [(Range<AttributedString.Index>, InlinePresentationIntent?, Bool)] = []
        for run in a.runs { edits.append((run.range, run.inlinePresentationIntent, run.link != nil)) }
        for (range, intent, link) in edits {
            if let intent {
                if intent.contains(.code) {
                    a[range].foregroundColor = c.string
                    a[range].backgroundColor = p.tint(8)
                } else if intent.contains(.stronglyEmphasized), intent.contains(.emphasized) {
                    a[range].foregroundColor = c.keyword
                } else if intent.contains(.stronglyEmphasized) {
                    a[range].foregroundColor = c.builtin
                } else if intent.contains(.emphasized) {
                    a[range].foregroundColor = c.params
                }
                if intent.contains(.strikethrough) {
                    a[range].foregroundColor = p.fg.opacity(0.45)
                    a[range].strikethroughStyle = .single
                }
            }
            if link { a[range].foregroundColor = c.function }
        }
        return a
    }
}

/// Display math: matrices and aligned rows as a grid, top-level fractions stacked,
/// the rest as Unicode (see `LaTeX`).
struct MathBlock: View {
    @Environment(ThemeStore.self) private var theme
    let tex: String

    var body: some View {
        if let g = LaTeX.grid(tex) {
            HStack(spacing: 6) {
                if !g.open.isEmpty { Text(g.open).font(.ody(14 + CGFloat(g.rows.count) * 6, .light)) }
                Grid(alignment: .leading, horizontalSpacing: 14, verticalSpacing: 4) {
                    ForEach(Array(g.rows.enumerated()), id: \.offset) { _, row in
                        GridRow { ForEach(Array(row.enumerated()), id: \.offset) { _, cell in Text(cell) } }
                    }
                }
                if !g.close.isEmpty { Text(g.close).font(.ody(14 + CGFloat(g.rows.count) * 6, .light)) }
            }
        } else {
            HStack(alignment: .center, spacing: 2) {
                ForEach(Array(LaTeX.pieces(tex).enumerated()), id: \.offset) { _, piece in
                    switch piece {
                    case let .text(t): Text(t)
                    case let .frac(a, b):
                        VStack(spacing: 1) {
                            Text(a)
                            Rectangle().fill(theme.palette.fg.opacity(0.7)).frame(height: 1)
                            Text(b)
                        }
                        .fixedSize()
                    }
                }
            }
        }
    }
}

/// `<details>`: open by default; the summary toggles it.
struct DetailsBlock: View {
    @Environment(ThemeStore.self) private var theme
    let summary: String
    let blocks: [MDBlock]
    @State private var open = true

    var body: some View {
        let p = theme.palette
        VStack(alignment: .leading, spacing: 6) {
            Button { withAnimation(Motion.fast) { open.toggle() } } label: {
                HStack(spacing: 6) {
                    Image(systemName: "chevron.right").font(.system(size: 9, weight: .semibold))
                        .rotationEffect(.degrees(open ? 90 : 0))
                    Text(summary).font(.ody(12, .semibold))
                }
                .foregroundStyle(p.fg)
            }
            .buttonStyle(.plain)
            if open {
                VStack(alignment: .leading, spacing: 6) {
                    ForEach(Array(blocks.enumerated()), id: \.offset) { _, b in BlockView(block: b) }
                }
                .padding(.leading, 15)
            }
        }
        .padding(8).frame(maxWidth: .infinity, alignment: .leading)
        .background(p.tint(3), in: .rect(cornerRadius: 6))
        .overlay(RoundedRectangle(cornerRadius: 6).stroke(p.border))
    }
}

struct TableBlock: View {
    @Environment(ThemeStore.self) private var theme
    @Environment(\.chatLook) private var look
    let header: [String]
    let align: [MDAlign]
    let rows: [[String]]

    var body: some View {
        let p = theme.palette
        let c = CodePalette(p, light: theme.isLight)
        Grid(horizontalSpacing: 0, verticalSpacing: 0) {
            GridRow {
                ForEach(header.indices, id: \.self) { i in
                    cell(header[i], i).font(.ody(12, .semibold)).foregroundStyle(c.keyword).background(p.tint(7))
                }
            }
            ForEach(rows.indices, id: \.self) { r in
                GridRow { ForEach(rows[r].indices, id: \.self) { i in cell(rows[r][i], i).font(.ody(12)) } }
            }
        }
        .overlay(Rectangle().stroke(p.border, lineWidth: 1))
        .textSelection(.enabled)
    }

    private func cell(_ s: String, _ i: Int) -> some View {
        let a: Alignment = switch align[safe: i] ?? .leading { case .leading: .leading; case .center: .center; case .trailing: .trailing }
        return Text(Inline.attributed(s, theme.palette, CodePalette(theme.palette, light: theme.isLight), emoji: look.shortcodes))
            .padding(.horizontal, 10).padding(.vertical, 6)
            .frame(minWidth: 72, maxWidth: .infinity, maxHeight: .infinity, alignment: a)
            .overlay(Rectangle().stroke(theme.palette.border.opacity(0.7), lineWidth: 0.5))
    }
}

// MARK: - Code

/// Web `pre` block: language label, Run (python/bash via the server, JS via
/// JavaScriptCore), Edit and Copy; highlighted once the fence has closed.
struct CodeBlock: View {
    @Environment(ThemeStore.self) private var theme
    @Environment(\.chatClient) private var client
    let lang: String
    let code: String
    var highlighted = true
    @State private var copied = false
    @State private var editing = false
    @State private var edited: String?
    @State private var output: (text: String, error: Bool)?
    @State private var running = false
    @State private var showSource = false

    static let runnable: Set<String> = ["python", "py", "bash", "sh", "shell", "zsh", "javascript", "js"]

    var body: some View {
        let p = theme.palette
        let source = edited ?? code
        let mermaid = lang.lowercased() == "mermaid"
        // Drawn once the fence closes, like the web (chat.js:4166 renders after streaming).
        let chart = mermaid && highlighted ? Flowchart(source) : nil
        VStack(alignment: .leading, spacing: 0) {
            HStack(spacing: 12) {
                Text(lang.isEmpty ? "code" : lang).font(.ody(10)).foregroundStyle(p.muted)
                Spacer()
                if highlighted, Self.runnable.contains(lang.lowercased()) {
                    headerButton(running ? "Running…" : "Run") { run(source) }.disabled(running)
                }
                if chart != nil { headerButton(showSource ? "Diagram" : "Source") { showSource.toggle() } }
                if highlighted { headerButton(editing ? "Save" : "Edit") { editing.toggle() } }
                headerButton(copied ? "Copied" : "Copy") {
                    NSPasteboard.general.clearContents()
                    NSPasteboard.general.setString(source, forType: .string)
                    copied = true
                    Task { try? await Task.sleep(for: .seconds(1.5)); copied = false }
                }
            }
            .padding(.horizontal, 10).padding(.vertical, 5)
            if mermaid, highlighted, chart == nil {
                Text("Only Mermaid flowcharts are drawn natively; showing the source.")
                    .font(.ody(10)).foregroundStyle(p.muted).padding(.horizontal, 10).padding(.bottom, 4)
            }
            if let chart, !showSource, !editing {
                ScrollView(.horizontal) { FlowchartView(chart: chart) }
                    .frame(maxWidth: .infinity)
            } else if editing {
                TextEditor(text: Binding(get: { edited ?? code }, set: { edited = $0 }))
                    .font(.ody(12)).scrollContentBackground(.hidden)
                    .frame(minHeight: 80).padding(.horizontal, 6).padding(.bottom, 8)
            } else {
                Text(highlighted ? SyntaxHighlighter.highlight(source, lang: lang, palette: CodePalette(p, light: theme.isLight))
                                 : AttributedString(source))
                    .font(.ody(12)).lineSpacing(3).textSelection(.enabled)
                    .fixedSize(horizontal: false, vertical: true)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(.horizontal, 10).padding(.bottom, 10)
            }
            if let output {
                VStack(alignment: .leading, spacing: 4) {
                    HStack {
                        Text("Output").font(.ody(10, .semibold)).foregroundStyle(p.muted)
                        Spacer()
                        headerButton("Copy") {
                            NSPasteboard.general.clearContents()
                            NSPasteboard.general.setString(output.text, forType: .string)
                        }
                        OdyIconButton(symbol: "xmark", label: "Close output") { self.output = nil }
                    }
                    ScrollView {
                        Text(output.text).font(.ody(11)).foregroundStyle(output.error ? p.accent : p.fg)
                            .textSelection(.enabled).frame(maxWidth: .infinity, alignment: .leading)
                    }
                    .frame(maxHeight: 300).fixedSize(horizontal: false, vertical: true)
                }
                .padding(.horizontal, 10).padding(.vertical, 6)
                .background(p.bg)
                .overlay(alignment: .top) { Rectangle().fill(CodePalette(p, light: theme.isLight).function).frame(height: 2) }
            }
        }
        .background(p.codeBg, in: .rect(cornerRadius: 6))
        .clipShape(.rect(cornerRadius: 6))
        .overlay(RoundedRectangle(cornerRadius: 6).stroke(editing ? p.accent : p.border, lineWidth: editing ? 2 : 1))
    }

    private func headerButton(_ title: String, action: @escaping () -> Void) -> some View {
        Button(title, action: action).buttonStyle(.plain).font(.ody(10)).foregroundStyle(theme.palette.muted)
    }

    private func run(_ source: String) {
        let l = lang.lowercased()
        if l == "javascript" || l == "js" {
            output = Self.runJavaScript(source)
            return
        }
        guard let client else { return }
        running = true
        Task {
            defer { running = false }
            do {
                let r = try await client.runCode(source, language: l)
                let err = r.stderr ?? "", out = r.stdout ?? ""
                var text = [err, out].filter { !$0.isEmpty }.joined(separator: "\n")
                if text.isEmpty { text = "(no output)" }
                if let code = r.exitCode, code != 0 { text += "\nExit code: \(code)" }
                output = (text, !err.isEmpty || (r.exitCode ?? 0) != 0)
            } catch {
                output = ("Execution failed: \(AppModel.describe(error))", true)
            }
        }
    }

    /// The web runs JS in a sandboxed iframe; natively JavaScriptCore does the same
    /// job with no DOM. console.log/warn/error are captured.
    static func runJavaScript(_ source: String) -> (String, Bool) {
        guard let ctx = JSContext() else { return ("JavaScript unavailable", true) }
        nonisolated(unsafe) var logs: [String] = []
        let log: @convention(block) (String) -> Void = { logs.append($0) }
        ctx.setObject(log, forKeyedSubscript: "__log" as NSString)
        ctx.evaluateScript("""
        var console = { log: function() { __log(Array.from(arguments).map(a => typeof a === 'object' ? JSON.stringify(a) : String(a)).join(' ')) } };
        console.warn = function() { console.log.apply(null, ['[warn]'].concat(Array.from(arguments))) };
        console.error = function() { console.log.apply(null, ['[error]'].concat(Array.from(arguments))) };
        """)
        var failed = false
        ctx.exceptionHandler = { _, e in logs.append(e?.toString() ?? "Error"); failed = true }
        let result = ctx.evaluateScript(source)
        if logs.isEmpty, let r = result, !r.isUndefined { logs.append(r.toString()) }
        return (logs.isEmpty ? "(no output)" : logs.joined(separator: "\n"), failed)
    }
}

/// An image from the server (uploads, generated images) or the web.
struct ChatImage: View {
    @Environment(\.chatClient) private var client
    @Environment(ThemeStore.self) private var theme
    let path: String
    var maxSize = CGSize(width: 420, height: 320)

    var body: some View {
        let url = path.hasPrefix("data:") ? URL(string: path) : client?.url(path) ?? URL(string: path)
        AsyncImage(url: url) { phase in
            switch phase {
            case let .success(img):
                img.resizable().scaledToFit()
                    .frame(maxWidth: maxSize.width, maxHeight: maxSize.height, alignment: .leading)
                    .clipShape(.rect(cornerRadius: 8))
            case .failure:
                Label("Image unavailable", systemImage: "photo").font(.ody(11)).foregroundStyle(theme.palette.muted)
            default:
                RoundedRectangle(cornerRadius: 8).fill(theme.palette.tint(6)).frame(width: 160, height: 100)
                    .overlay(ProgressView().controlSize(.small))
            }
        }
    }
}

extension EnvironmentValues {
    /// The backend client, for leaf views (code runner, images) that call the API.
    @Entry var chatClient: OdysseusClient?
}
