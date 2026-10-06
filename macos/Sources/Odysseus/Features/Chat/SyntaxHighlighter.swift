import AppKit
import SwiftUI

/// The web's highlight.js token colours (`--hl-*`, static/style.css:33-42),
/// derived from the active palette instead of One Dark hex: each role is the
/// accent rotated round the hue wheel, so every theme gets a coherent set.
/// Candidate for promotion into Theme.swift (headings and inline code use it too).
struct CodePalette {
    var keyword, string, function, number, builtin, variable, params, comment, plain: Color

    init(_ p: Palette, light: Bool) {
        func hue(_ shift: Double) -> Color { Self.rotate(p.accent, by: shift, light: light) }
        keyword = hue(0.80)    // purple-ish
        string = hue(0.12)     // gold
        function = hue(0.58)   // blue
        number = hue(0.06)     // orange
        builtin = hue(0.48)    // cyan
        variable = p.fg.opacity(0.85)
        params = Color.mix(p.fg, hue(0.58), 0.6)
        comment = p.fg.opacity(0.5)
        plain = p.fg
    }

    /// Accent hue + `shift`, at a saturation/brightness that reads on the theme's bg.
    static func rotate(_ c: Color, by shift: Double, light: Bool) -> Color {
        let ns = NSColor(c).usingColorSpace(.sRGB) ?? .gray
        var h: CGFloat = 0, s: CGFloat = 0, b: CGFloat = 0, a: CGFloat = 0
        ns.getHue(&h, saturation: &s, brightness: &b, alpha: &a)
        let hue = (Double(h) + shift).truncatingRemainder(dividingBy: 1)
        return Color(hue: hue, saturation: max(0.45, min(0.7, Double(s))), brightness: light ? 0.55 : 0.85)
    }
}

/// A small regex tokenizer standing in for highlight.js: comments, strings,
/// numbers, keywords, types and calls, across the common languages.
enum SyntaxHighlighter {
    private static let keywords: Set<String> = [
        // C family, Swift, JS/TS, Go, Rust, Java, Kotlin
        "if", "else", "for", "while", "do", "switch", "case", "default", "break", "continue", "return", "func",
        "function", "fn", "let", "var", "const", "class", "struct", "enum", "interface", "protocol", "extension",
        "impl", "trait", "import", "from", "export", "package", "public", "private", "protected", "internal",
        "static", "final", "override", "async", "await", "throw", "throws", "try", "catch", "finally", "new",
        "this", "self", "super", "in", "of", "is", "as", "typeof", "instanceof", "void", "guard", "defer",
        "where", "match", "mut", "pub", "use", "mod", "type", "go", "chan", "select", "yield", "lambda",
        // Python, Ruby, shell, SQL
        "def", "elif", "pass", "with", "not", "and", "or", "global", "nonlocal", "raise", "except", "assert",
        "del", "print", "end", "then", "fi", "esac", "done", "until", "local", "export", "echo", "begin",
        "SELECT", "FROM", "WHERE", "INSERT", "INTO", "UPDATE", "DELETE", "CREATE", "TABLE", "JOIN", "ON",
        "GROUP", "BY", "ORDER", "LIMIT", "AND", "OR", "NOT", "VALUES", "SET", "AS", "LEFT", "INNER",
    ]
    private static let literals: Set<String> = [
        "true", "false", "nil", "null", "None", "True", "False", "undefined", "NULL", "NaN",
    ]
    private static let hashComment: Set<String> = [
        "python", "py", "bash", "sh", "shell", "zsh", "ruby", "rb", "yaml", "yml", "toml", "perl", "r",
        "dockerfile", "makefile", "conf", "ini", "powershell", "ps1", "nim", "elixir", "ex",
    ]

    // One alternation, in priority order: comments, strings, numbers, words.
    private static func pattern(hash: Bool) -> NSRegularExpression {
        let comment = hash ? #"#[^\n]*"# : #"//[^\n]*|/\*[\s\S]*?\*/|--[^\n]*"#
        let p = "(?<c>\(comment))|(?<s>\"\"\"[\\s\\S]*?\"\"\"|\"(?:\\\\.|[^\"\\\\\\n])*\"|'(?:\\\\.|[^'\\\\\\n])*'|`(?:\\\\.|[^`\\\\])*`)"
            + #"|(?<n>\b(?:0x[0-9a-fA-F]+|\d+(?:\.\d+)?(?:[eE][+-]?\d+)?)\b)|(?<w>[A-Za-z_][A-Za-z0-9_]*)"#
        return try! NSRegularExpression(pattern: p)
    }
    private static let hashPattern = pattern(hash: true)
    private static let slashPattern = pattern(hash: false)

    static func highlight(_ code: String, lang: String, palette c: CodePalette) -> AttributedString {
        var out = AttributedString(code)
        out.foregroundColor = c.plain
        let ns = code as NSString
        let regex = hashComment.contains(lang.lowercased()) ? hashPattern : slashPattern
        let plainText = ["text", "txt", "plain", "markdown", "md", ""].contains(lang.lowercased())
        if plainText && lang.lowercased() != "" { return out }
        for m in regex.matches(in: code, range: NSRange(location: 0, length: ns.length)) {
            let color: Color?
            if m.range(withName: "c").location != NSNotFound { color = c.comment }
            else if m.range(withName: "s").location != NSNotFound { color = c.string }
            else if m.range(withName: "n").location != NSNotFound { color = c.number }
            else {
                let word = ns.substring(with: m.range)
                if keywords.contains(word) { color = c.keyword }
                else if literals.contains(word) { color = c.number }
                else if let f = word.first, f.isUppercase { color = c.builtin }
                else if m.range.upperBound < ns.length, ns.character(at: m.range.upperBound) == 40 /* ( */ { color = c.function }
                else { color = nil }
            }
            guard let color, let r = Range(m.range, in: code),
                  let lo = AttributedString.Index(r.lowerBound, within: out),
                  let hi = AttributedString.Index(r.upperBound, within: out) else { continue }
            out[lo..<hi].foregroundColor = color
        }
        return out
    }
}
