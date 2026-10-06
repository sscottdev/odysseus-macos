import AppKit
import OdysseusKit
import SwiftUI

/// The editor's text view (document.js textarea + highlight.js overlay + line-number
/// gutter): a plain-text TextKit 1 NSTextView, so markdown / code / CSV round-trip byte
/// for byte. Colours go on as layout-manager temporary attributes, which never touch
/// the text or the undo stack.
struct DocCodeTextView: NSViewRepresentable {
    let editor: DocEditorModel
    var font: NSFont
    var palette: Palette
    var light: Bool
    var lineNumbers: Bool
    /// Text the current AI suggestion targets.
    var highlight: NSRange?

    func makeNSView(context: Context) -> NSScrollView {
        let tv = NSTextView(usingTextLayoutManager: false)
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
        tv.textContainerInset = NSSize(width: 10, height: 12)
        tv.isVerticallyResizable = true
        tv.isHorizontallyResizable = false
        tv.autoresizingMask = [.width]
        tv.maxSize = NSSize(width: CGFloat.greatestFiniteMagnitude, height: CGFloat.greatestFiniteMagnitude)
        tv.textContainer?.widthTracksTextView = true
        tv.delegate = context.coordinator

        let scroll = NSScrollView()
        scroll.drawsBackground = false
        scroll.hasVerticalScroller = true
        scroll.documentView = tv
        let ruler = LineNumberRuler(scrollView: scroll, textView: tv)
        scroll.verticalRulerView = ruler
        scroll.hasVerticalRuler = true
        context.coordinator.ruler = ruler
        NotificationCenter.default.addObserver(context.coordinator, selector: #selector(Coordinator.scrolled),
                                               name: NSView.boundsDidChangeNotification, object: scroll.contentView)
        scroll.contentView.postsBoundsChangedNotifications = true

        tv.string = editor.text
        apply(tv, context: context, recolor: true)
        editor.textView = tv
        DispatchQueue.main.async { tv.window?.makeFirstResponder(tv) }
        return scroll
    }

    func updateNSView(_ scroll: NSScrollView, context: Context) {
        let tv = scroll.documentView as! NSTextView
        var recolor = false
        if tv.string != editor.text {
            // An external change (agent edit, restore, PDF pane): keep the caret if it still fits.
            let sel = tv.selectedRange()
            tv.string = editor.text
            if NSMaxRange(sel) <= (editor.text as NSString).length { tv.setSelectedRange(sel) }
            recolor = true
        }
        let c = context.coordinator
        let key = "\(editor.language)|\(light)|\(palette.colors)|\(font.pointSize)"
        if key != c.styleKey { c.styleKey = key; recolor = true }
        apply(tv, context: context, recolor: recolor)
        if c.highlight != highlight {
            c.highlight = highlight
            c.paintHighlight(tv)
            if let r = highlight { tv.scrollRangeToVisible(r) }
        }
    }

    private func apply(_ tv: NSTextView, context: Context, recolor: Bool) {
        let c = context.coordinator
        c.palette = palette
        c.light = light
        c.language = editor.language
        if tv.font != font { tv.font = font }
        // Fira Code ligatures would draw "<!--" / "->" as arrows; show the source as typed.
        if let storage = tv.textStorage, storage.length > 0,
           storage.attribute(.ligature, at: 0, effectiveRange: nil) as? Int != 0 {
            storage.addAttribute(.ligature, value: 0, range: NSRange(location: 0, length: storage.length))
        }
        tv.typingAttributes[.ligature] = 0
        tv.textColor = NSColor(palette.fg)
        tv.insertionPointColor = NSColor(palette.accent)
        tv.selectedTextAttributes = [.backgroundColor: NSColor(palette.accent).withAlphaComponent(0.25)]
        if let ruler = c.ruler {
            ruler.font = BrainCodeEditor.firaCode(max(9, font.pointSize - 2))
            ruler.color = NSColor(palette.fg).withAlphaComponent(0.35)
            ruler.border = NSColor(palette.fg).withAlphaComponent(0.08)
            tv.enclosingScrollView?.rulersVisible = lineNumbers
            ruler.needsDisplay = true
        }
        if recolor { c.recolor(tv) }
    }

    func makeCoordinator() -> Coordinator { Coordinator(editor: editor) }

    @MainActor final class Coordinator: NSObject, NSTextViewDelegate {
        let editor: DocEditorModel
        weak var ruler: LineNumberRuler?
        var palette: Palette?
        var light = false
        var language = ""
        var styleKey = ""
        var highlight: NSRange?
        private var colorTask: Task<Void, Never>?

        init(editor: DocEditorModel) { self.editor = editor }

        func textDidChange(_ note: Notification) {
            guard let tv = note.object as? NSTextView else { return }
            editor.text = tv.string
            editor.edited()
            ruler?.needsDisplay = true
            colorTask?.cancel()
            colorTask = Task { [weak tv] in
                try? await Task.sleep(for: .milliseconds(150))
                guard !Task.isCancelled, let tv else { return }
                self.recolor(tv)
            }
        }

        func textViewDidChangeSelection(_ note: Notification) {
            guard let tv = note.object as? NSTextView else { return }
            editor.selection = tv.selectedRange()
        }

        @objc func scrolled() { ruler?.needsDisplay = true }

        func recolor(_ tv: NSTextView) {
            guard let lm = tv.layoutManager, let palette else { return }
            let all = NSRange(location: 0, length: (tv.string as NSString).length)
            lm.removeTemporaryAttribute(.foregroundColor, forCharacterRange: all)
            for (range, color) in DocHighlighter.spans(tv.string, language: language, palette: CodePalette(palette, light: light)) {
                lm.addTemporaryAttribute(.foregroundColor, value: NSColor(color), forCharacterRange: range)
            }
            paintHighlight(tv)
        }

        func paintHighlight(_ tv: NSTextView) {
            guard let lm = tv.layoutManager, let palette else { return }
            let all = NSRange(location: 0, length: (tv.string as NSString).length)
            lm.removeTemporaryAttribute(.backgroundColor, forCharacterRange: all)
            if let r = highlight, NSMaxRange(r) <= all.length {
                lm.addTemporaryAttribute(.backgroundColor, value: NSColor(palette.accent).withAlphaComponent(0.22), forCharacterRange: r)
            }
        }
    }
}

/// Line numbers per logical line (document.js updateLineNumbers), wrapped lines
/// numbered once at their first fragment.
final class LineNumberRuler: NSRulerView {
    var font = NSFont.monospacedSystemFont(ofSize: 10, weight: .regular)
    var color = NSColor.secondaryLabelColor
    var border = NSColor.separatorColor

    init(scrollView: NSScrollView, textView: NSTextView) {
        super.init(scrollView: scrollView, orientation: .verticalRuler)
        clientView = textView
        ruleThickness = 38
    }

    required init(coder: NSCoder) { fatalError("unused") }

    override var isOpaque: Bool { false }

    override func draw(_ dirtyRect: NSRect) {
        border.setFill()
        NSRect(x: bounds.maxX - 1, y: dirtyRect.minY, width: 1, height: dirtyRect.height).fill()
        drawHashMarksAndLabels(in: dirtyRect)
    }

    override func drawHashMarksAndLabels(in rect: NSRect) {
        guard let tv = clientView as? NSTextView, let lm = tv.layoutManager, let tc = tv.textContainer else { return }
        let ns = tv.string as NSString
        let visible = tv.visibleRect
        let glyphs = lm.glyphRange(forBoundingRect: visible, in: tc)
        let chars = lm.characterRange(forGlyphRange: glyphs, actualGlyphRange: nil)
        // ponytail: counts newlines up to the viewport on each draw; cache line starts if huge docs lag.
        var line = 1
        ns.enumerateSubstrings(in: NSRange(location: 0, length: chars.location), options: [.byLines, .substringNotRequired]) { _, _, _, _ in
            line += 1
        }
        if chars.location > 0, ns.character(at: chars.location - 1) != 10 { line -= 1 }
        let attrs: [NSAttributedString.Key: Any] = [.font: font, .foregroundColor: color]
        let width = ruleThickness - 8
        func label(_ n: Int, atY y: CGFloat, height: CGFloat) {
            let s = NSAttributedString(string: "\(n)", attributes: attrs)
            let size = s.size()
            let p = convert(NSPoint(x: 0, y: y), from: tv)
            s.draw(at: NSPoint(x: width - size.width, y: p.y + (height - size.height) / 2))
        }
        var index = ns.lineRange(for: NSRange(location: chars.location, length: 0)).location
        while index < ns.length, index <= NSMaxRange(chars) {
            let frag = lm.lineFragmentRect(forGlyphAt: lm.glyphIndexForCharacter(at: index), effectiveRange: nil)
            label(line, atY: frag.minY + tv.textContainerOrigin.y, height: frag.height)
            line += 1
            index = NSMaxRange(ns.lineRange(for: NSRange(location: index, length: 0)))
        }
        let extra = lm.extraLineFragmentRect
        if extra.height > 0 { label(line, atY: extra.minY + tv.textContainerOrigin.y, height: extra.height) }
    }
}

/// Token colours for the editor: the chat's highlight.js stand-in for code, plus
/// markdown and markup (html/xml/svg) passes of its own.
enum DocHighlighter {
    static func spans(_ text: String, language: String, palette c: CodePalette) -> [(NSRange, Color)] {
        let ns = text as NSString
        guard ns.length > 0, ns.length < 400_000 else { return [] }
        switch language {
        case "text", "csv", "email", "": return []
        case "markdown": return markdown(text, c)
        case "html", "xml", "svg": return markup(text, c)
        default:
            let attr = SyntaxHighlighter.highlight(text, lang: language, palette: c)
            return attr.runs.compactMap { run in
                guard let color = run.foregroundColor, color != c.plain else { return nil }
                return (NSRange(run.range, in: attr), color)
            }
        }
    }

    private static func matches(_ pattern: String, _ text: String, _ opts: NSRegularExpression.Options = .anchorsMatchLines,
                                group: Int = 0) -> [NSRange] {
        guard let re = try? NSRegularExpression(pattern: pattern, options: opts) else { return [] }
        return re.matches(in: text, range: NSRange(location: 0, length: (text as NSString).length)).map { $0.range(at: group) }
    }

    static func markdown(_ t: String, _ c: CodePalette) -> [(NSRange, Color)] {
        var out: [(NSRange, Color)] = []
        out += matches(#"^\s*(?:[-*+]|\d+\.)\s(?:\[[ xX]\]\s)?"#, t).map { ($0, c.number) }
        out += matches(#"^>.*$"#, t).map { ($0, c.comment) }
        out += matches(#"\[[^\]\n]*\]\([^)\n]*\)"#, t).map { ($0, c.builtin) }
        out += matches(#"(\*\*|__)[^\n]+?\1|(?<![*\w])\*[^*\n]+\*(?!\*)|~~[^\n]+?~~"#, t).map { ($0, c.keyword) }
        out += matches(#"`[^`\n]+`"#, t).map { ($0, c.string) }
        out += matches(#"^#{1,6}\s.*$"#, t).map { ($0, c.function) }
        out += matches(#"^(```|~~~)[\s\S]*?^\1\s*$"#, t).map { ($0, c.string) }
        out += matches(#"<!--[\s\S]*?-->"#, t, []).map { ($0, c.comment) }
        return out
    }

    static func markup(_ t: String, _ c: CodePalette) -> [(NSRange, Color)] {
        var out: [(NSRange, Color)] = []
        out += matches(#"</?[A-Za-z][\w:.-]*|/?>"#, t, []).map { ($0, c.keyword) }
        out += matches(#"\s([A-Za-z_:][\w:.-]*)(?=\s*=)"#, t, [], group: 1).map { ($0, c.builtin) }
        out += matches(#""[^"\n]*"|'[^'\n]*'"#, t, []).map { ($0, c.string) }
        out += matches(#"<!--[\s\S]*?-->"#, t, []).map { ($0, c.comment) }
        return out
    }
}
