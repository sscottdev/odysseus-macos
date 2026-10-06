import OdysseusKit
import SwiftUI

/// Line-diff review of an AI rewrite (document.js enterDiffMode / _renderDiffOverlay /
/// _renderDiffToolbar): removed and added lines inline, ✓ / ✗ on each change block,
/// Accept All / Reject All. Undecided blocks keep the original until resolved.
struct DocReviewView: View {
    @Environment(ThemeStore.self) private var theme
    let editor: DocEditorModel
    var font: NSFont

    private struct Row: Identifiable {
        let id: Int
        let entry: LineDiff.Entry
        let number: Int?
        let chunkStart: Bool
    }

    var body: some View {
        let p = theme.palette
        if let r = editor.review {
            let rows = Self.rows(r.entries)
            VStack(spacing: 0) {
                HStack(spacing: 8) {
                    Image(systemName: "arrow.left.arrow.right").font(.system(size: 11)).foregroundStyle(p.accent)
                    Text("\(r.resolved) / \(r.count) changes resolved").font(.ody(11)).foregroundStyle(p.fg.opacity(0.8))
                    Spacer()
                    OdyButton("Accept All", prominent: true) { editor.resolveAll(accept: true) }
                    OdyButton("Reject All") { editor.resolveAll(accept: false) }
                    OdyIconButton(symbol: "xmark", label: "Close review, keep the original") { editor.exitReview(discard: true) }
                }
                .padding(.horizontal, 12).padding(.vertical, 6)
                .background(p.tint(4))
                .overlay(alignment: .bottom) { Rectangle().fill(p.tint(8)).frame(height: 1) }
                ScrollViewReader { proxy in
                    ScrollView([.vertical]) {
                        LazyVStack(alignment: .leading, spacing: 0) {
                            ForEach(rows) { row in line(row, r, p) }
                        }
                        .padding(.vertical, 8)
                    }
                    .onAppear { scroll(proxy, rows, r) }
                    .onChange(of: r.resolved) { scroll(proxy, rows, r) }
                }
            }
        }
    }

    private func line(_ row: Row, _ r: DocEditorModel.Review, _ p: Palette) -> some View {
        let e = row.entry
        let c = CodePalette(p, light: theme.isLight)
        let tint: Color = switch e.kind {
        case .equal: .clear
        case .insert: c.builtin.opacity(0.16)
        case .delete: p.accent.opacity(0.14)
        }
        let decided = e.chunk.flatMap { r.decisions[$0] }
        // A decided block fades; the side that lost is struck through.
        let lost = decided.map { ($0 && e.kind == .delete) || (!$0 && e.kind == .insert) } ?? false
        return HStack(alignment: .top, spacing: 0) {
            Text(row.number.map(String.init) ?? (e.kind == .insert ? "+" : "−"))
                .font(Font(BrainCodeEditor.firaCode(max(9, font.pointSize - 2))))
                .foregroundStyle(p.fg.opacity(0.35))
                .frame(width: 38, alignment: .trailing).padding(.trailing, 8)
            Text(e.line.isEmpty ? " " : e.line)
                .font(Font(font))
                .strikethrough(lost)
                .foregroundStyle(p.fg.opacity(decided == nil ? 1 : 0.45))
                .textSelection(.enabled)
                .frame(maxWidth: .infinity, alignment: .leading)
            if row.chunkStart, let chunk = e.chunk, decided == nil {
                HStack(spacing: 4) {
                    chunkButton("checkmark", "Accept change", c.builtin) { editor.resolve(chunk, accept: true) }
                    chunkButton("xmark", "Reject change", p.accent) { editor.resolve(chunk, accept: false) }
                }
                .padding(.trailing, 10)
            }
        }
        .padding(.vertical, 1)
        .background(decided == nil ? tint : tint.opacity(0.4))
        .id(row.id)
    }

    private func chunkButton(_ symbol: String, _ label: String, _ color: Color, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Image(systemName: symbol).font(.system(size: 9, weight: .bold)).foregroundStyle(color)
                .frame(width: 20, height: 18)
                .background(color.opacity(0.14), in: .rect(cornerRadius: 4))
                .overlay(RoundedRectangle(cornerRadius: 4).stroke(color.opacity(0.5)))
        }
        .buttonStyle(.plain).help(label).accessibilityLabel(label)
    }

    private func scroll(_ proxy: ScrollViewProxy, _ rows: [Row], _ r: DocEditorModel.Review) {
        guard let next = r.nextOpen, let row = rows.first(where: { $0.chunkStart && $0.entry.chunk == next }) else { return }
        withAnimation(Motion.fast) { proxy.scrollTo(max(0, row.id - 3), anchor: .top) }
    }

    /// New-side line numbers for kept and added lines (the web gutter), − for removed.
    private static func rows(_ entries: [LineDiff.Entry]) -> [Row] {
        var n = 0, prevChunk: Int?
        return entries.enumerated().map { i, e in
            if e.kind != .delete { n += 1 }
            let start = e.chunk != nil && e.chunk != prevChunk
            prevChunk = e.chunk
            return Row(id: i, entry: e, number: e.kind == .equal ? n : nil, chunkStart: start)
        }
    }
}

/// One AI suggestion at a time (document.js `_showCurrentSuggestion`): n / m with
/// prev / next, the reason, the change inline, Accept / Skip / Accept All.
struct DocSuggestionCard: View {
    @Environment(ThemeStore.self) private var theme
    let editor: DocEditorModel

    var body: some View {
        let p = theme.palette
        let c = CodePalette(p, light: theme.isLight)
        if let s = editor.currentSuggestion {
            let d = s.inlineDiff
            VStack(alignment: .leading, spacing: 8) {
                HStack(spacing: 4) {
                    OdyIconButton(symbol: "chevron.left", label: "Previous suggestion") { editor.rotateSuggestions(forward: false) }
                    Text("\(editor.suggestionNumber) / \(max(editor.suggestionTotal, editor.suggestions.count))")
                        .font(.ody(10, .semibold)).foregroundStyle(p.muted)
                    OdyIconButton(symbol: "chevron.right", label: "Next suggestion") { editor.rotateSuggestions(forward: true) }
                    Spacer()
                    OdyIconButton(symbol: "xmark", label: "Close all suggestions") { editor.clearSuggestions() }
                }
                if let reason = s.reason, !reason.isEmpty {
                    Text(reason).font(.ody(11)).foregroundStyle(p.fg).fixedSize(horizontal: false, vertical: true)
                }
                Text(Self.preview(d, muted: p.muted, removed: p.accent, added: c.string))
                    .font(.ody(10)).lineLimit(6)
                    .padding(6).frame(maxWidth: .infinity, alignment: .leading)
                    .background(p.codeBg, in: .rect(cornerRadius: 6))
                if editor.suggestionRange == nil {
                    Text("This text is no longer in the document.").font(.ody(9)).foregroundStyle(p.muted)
                }
                HStack(spacing: 6) {
                    OdyButton("Accept", prominent: true) { editor.acceptSuggestion() }
                        .disabled(editor.suggestionRange == nil)
                    OdyButton("Skip") { editor.skipSuggestion() }
                    if editor.suggestions.count > 1 { OdyButton("Accept All") { editor.acceptAllSuggestions() } }
                }
            }
            .padding(10)
            .frame(width: 270)
            .background(p.panel, in: .rect(cornerRadius: 10))
            .overlay(RoundedRectangle(cornerRadius: 10).stroke(p.accent.opacity(0.4)))
            .shadow(color: .black.opacity(0.18), radius: 10, y: 3)
            .id(s.id)
        }
    }

    private static func preview(_ d: (prefix: String, removed: String, added: String, suffix: String),
                                muted: Color, removed: Color, added: Color) -> AttributedString {
        var a = AttributedString(clip(d.prefix, tail: true)); a.foregroundColor = muted
        var r = AttributedString(d.removed); r.foregroundColor = removed; r.strikethroughStyle = .single
        var n = AttributedString(d.added); n.foregroundColor = added; n.underlineStyle = .single
        var z = AttributedString(clip(d.suffix, tail: false)); z.foregroundColor = muted
        return a + r + n + z
    }

    /// Keep about 40 characters of context either side of the change.
    private static func clip(_ s: String, tail: Bool) -> String {
        guard s.count > 40 else { return s }
        return tail ? "…" + s.suffix(40) : s.prefix(40) + "…"
    }
}
