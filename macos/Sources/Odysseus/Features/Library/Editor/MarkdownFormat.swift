import Foundation

/// The markdown toolbar's text edits (document.js `applyMdFormat` and its
/// `_applyWrapToggle` / `_applyHeadingToggle` / `_applyLinePrefixToggle` /
/// `_applyOrderedList` helpers). Pure: given the text and selection (UTF-16, as
/// NSTextView reports them) it returns one replacement, so the editor applies it
/// as a single undoable change and the document stays plain markdown.
enum MarkdownFormat: String, CaseIterable {
    case bold, italic, strike, code, h1, h2, h3, ul, ol, check, quote, link, codeblock, hr

    struct Edit: Equatable {
        var range: NSRange
        var replacement: String
        var selection: NSRange
    }

    var label: String {
        switch self {
        case .bold: "Bold"
        case .italic: "Italic"
        case .strike: "Strikethrough"
        case .code: "Inline code"
        case .h1: "Heading 1"
        case .h2: "Heading 2"
        case .h3: "Heading 3"
        case .ul: "Bullet list"
        case .ol: "Numbered list"
        case .check: "Checklist"
        case .quote: "Quote"
        case .link: "Link"
        case .codeblock: "Code block"
        case .hr: "Divider"
        }
    }

    func apply(to text: String, selection r: NSRange) -> Edit {
        let ns = text as NSString
        let sel = ns.substring(with: r)
        switch self {
        case .bold: return Self.wrap(ns, r, sel, "**")
        case .italic: return Self.wrap(ns, r, sel, "*")
        case .strike: return Self.wrap(ns, r, sel, "~~")
        case .code: return Self.wrap(ns, r, sel, "`")
        case .h1, .h2, .h3: return Self.heading(ns, caret: r.location, level: Int(String(rawValue.last!))!)
        case .ul: return Self.prefix(ns, r, sel, "- ")
        case .check: return Self.prefix(ns, r, sel, "- [ ] ")
        case .quote: return Self.prefix(ns, r, sel, "> ")
        case .ol: return Self.ordered(ns, r, sel)
        case .link:
            let insert = sel.isEmpty ? "[text](url)" : "[\(sel)](url)"
            let len = sel.isEmpty ? 4 : sel.utf16.count
            return Edit(range: r, replacement: insert, selection: NSRange(location: r.location + 1, length: len))
        case .hr:
            let insert = Self.newlineIfNeeded(ns, r.location) + "---\n"
            return Edit(range: r, replacement: insert, selection: NSRange(location: r.location + insert.utf16.count, length: 0))
        case .codeblock: return Self.codeblock(ns, r, sel)
        }
    }

    // MARK: Helpers

    private static func newlineIfNeeded(_ ns: NSString, _ at: Int) -> String {
        at > 0 && ns.character(at: at - 1) != 10 ? "\n" : ""
    }

    private static func lineStart(_ ns: NSString, _ at: Int) -> Int {
        guard at > 0 else { return 0 }
        let r = ns.range(of: "\n", options: .backwards, range: NSRange(location: 0, length: at))
        return r.location == NSNotFound ? 0 : r.location + 1
    }

    private static func lineEnd(_ ns: NSString, _ at: Int) -> Int {
        let r = ns.range(of: "\n", range: NSRange(location: at, length: ns.length - at))
        return r.location == NSNotFound ? ns.length : r.location
    }

    private static func wrap(_ ns: NSString, _ r: NSRange, _ sel: String, _ mark: String) -> Edit {
        let m = mark.utf16.count
        // Selected "**bold**" → "bold".
        if sel.hasPrefix(mark), sel.hasSuffix(mark), sel.utf16.count > m * 2 {
            let inner = String(sel.utf16.dropFirst(m).dropLast(m))!
            return Edit(range: r, replacement: inner, selection: NSRange(location: r.location, length: inner.utf16.count))
        }
        // **|bold|** → bold.
        if r.location >= m, NSMaxRange(r) + m <= ns.length,
           ns.substring(with: NSRange(location: r.location - m, length: m)) == mark,
           ns.substring(with: NSRange(location: NSMaxRange(r), length: m)) == mark {
            return Edit(range: NSRange(location: r.location - m, length: r.length + 2 * m), replacement: sel,
                        selection: NSRange(location: r.location - m, length: r.length))
        }
        return Edit(range: r, replacement: mark + sel + mark, selection: NSRange(location: r.location + m, length: r.length))
    }

    private static func heading(_ ns: NSString, caret: Int, level: Int) -> Edit {
        let start = lineStart(ns, caret), end = lineEnd(ns, caret)
        let line = ns.substring(with: NSRange(location: start, length: end - start))
        let prefix = String(repeating: "#", count: level) + " "
        var newLine = prefix + line
        if let m = line.range(of: #"^#{1,6} "#, options: .regularExpression) {
            let rest = String(line[m.upperBound...])
            newLine = line.distance(from: m.lowerBound, to: m.upperBound) - 1 == level ? rest : prefix + rest
        }
        let pos = max(start, caret + newLine.utf16.count - line.utf16.count)
        return Edit(range: NSRange(location: start, length: end - start), replacement: newLine,
                    selection: NSRange(location: pos, length: 0))
    }

    private static func prefix(_ ns: NSString, _ r: NSRange, _ sel: String, _ prefix: String) -> Edit {
        let p = prefix.utf16.count
        if !sel.isEmpty {
            let lines = sel.components(separatedBy: "\n")
            let filled = lines.filter { !$0.trimmingCharacters(in: .whitespaces).isEmpty }
            let all = !filled.isEmpty && filled.allSatisfy { $0.hasPrefix(prefix) }
            let out = lines.map { l in
                all ? (l.hasPrefix(prefix) ? String(l.dropFirst(prefix.count)) : l)
                    : (l.trimmingCharacters(in: .whitespaces).isEmpty ? l : prefix + l)
            }.joined(separator: "\n")
            return Edit(range: r, replacement: out, selection: NSRange(location: r.location, length: out.utf16.count))
        }
        let start = lineStart(ns, r.location)
        let before = ns.substring(with: NSRange(location: start, length: r.location - start))
        if before.hasPrefix(prefix) {
            return Edit(range: NSRange(location: start, length: p), replacement: "",
                        selection: NSRange(location: r.location - p, length: 0))
        }
        return Edit(range: NSRange(location: start, length: 0), replacement: prefix,
                    selection: NSRange(location: r.location + p, length: 0))
    }

    private static let numbered = #"^\d+\.\s"#

    private static func ordered(_ ns: NSString, _ r: NSRange, _ sel: String) -> Edit {
        if !sel.isEmpty {
            let lines = sel.components(separatedBy: "\n")
            let filled = lines.filter { !$0.trimmingCharacters(in: .whitespaces).isEmpty }
            let all = !filled.isEmpty && filled.allSatisfy { $0.range(of: numbered, options: .regularExpression) != nil }
            var n = 0
            let out = lines.map { l -> String in
                if all { return l.replacingOccurrences(of: numbered, with: "", options: .regularExpression) }
                guard !l.trimmingCharacters(in: .whitespaces).isEmpty else { return l }
                n += 1
                return "\(n). \(l)"
            }.joined(separator: "\n")
            return Edit(range: r, replacement: out, selection: NSRange(location: r.location, length: out.utf16.count))
        }
        let start = lineStart(ns, r.location)
        let before = ns.substring(with: NSRange(location: start, length: r.location - start))
        if let m = before.range(of: numbered, options: .regularExpression) {
            let len = before[m].utf16.count
            return Edit(range: NSRange(location: start, length: len), replacement: "",
                        selection: NSRange(location: r.location - len, length: 0))
        }
        // Continue the previous line's number.
        let prev = ns.substring(to: start)
        var num = 1
        if let m = prev.range(of: #"(\d+)\.\s[^\n]*\n$"#, options: .regularExpression),
           let n = Int(prev[m].prefix { $0.isNumber }) { num = n + 1 }
        let insert = "\(num). "
        return Edit(range: NSRange(location: start, length: 0), replacement: insert,
                    selection: NSRange(location: r.location + insert.utf16.count, length: 0))
    }

    private static func codeblock(_ ns: NSString, _ r: NSRange, _ sel: String) -> Edit {
        // Inside a fence → drop the opening and closing fence lines.
        let before = ns.substring(to: r.location).components(separatedBy: "\n")
        let after = ns.substring(from: NSMaxRange(r)).components(separatedBy: "\n")
        let fence = #"^```\s*$"#
        if let o = before.lastIndex(where: { $0.hasPrefix("```") }),
           let c = after.firstIndex(where: { $0.range(of: fence, options: .regularExpression) != nil }) {
            let openStart = before[..<o].reduce(0) { $0 + $1.utf16.count + 1 }
            let openEnd = openStart + before[o].utf16.count + 1
            let closeStart = NSMaxRange(r) + after[..<c].reduce(0) { $0 + $1.utf16.count + 1 }
            let closeEnd = closeStart + after[c].utf16.count + (c < after.count - 1 ? 1 : 0)
            if openEnd <= closeStart {
                let inner = ns.substring(with: NSRange(location: openEnd, length: closeStart - openEnd))
                return Edit(range: NSRange(location: openStart, length: closeEnd - openStart), replacement: inner,
                            selection: NSRange(location: openStart, length: inner.utf16.count))
            }
        }
        let nl = newlineIfNeeded(ns, r.location)
        let insert = nl + "```\n" + sel + "\n```\n"
        return Edit(range: r, replacement: insert,
                    selection: NSRange(location: r.location + nl.utf16.count + 4, length: sel.utf16.count))
    }
}
