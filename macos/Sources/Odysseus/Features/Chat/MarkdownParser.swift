import Foundation

/// Block-level markdown, parsed natively (web: static/js/markdown.js). Inline
/// syntax (bold, italics, strike, code, links) is left to `AttributedString`.
indirect enum MDBlock: Equatable {
    case heading(level: Int, text: String)
    case paragraph(String)
    /// `closed` is false while a fence is still streaming in.
    case code(lang: String, text: String, closed: Bool)
    case list(ordered: Bool, start: Int, items: [MDListItem])
    case quote([MDBlock])
    case table(header: [String], align: [MDAlign], rows: [[String]])
    case math(String)
    case image(alt: String, url: String)
    /// `<details>` (open by default, like markdown.js:732-737) with its `<summary>`.
    case details(summary: String, blocks: [MDBlock])
    case rule
}

struct MDListItem: Equatable {
    var checked: Bool?
    var blocks: [MDBlock]
}

enum MDAlign: Equatable { case leading, center, trailing }

enum Markdown {
    static func parse(_ source: String) -> [MDBlock] {
        parse(lines: source.replacingOccurrences(of: "\r\n", with: "\n")
            .split(separator: "\n", omittingEmptySubsequences: false).map(String.init))
    }

    static func parse(lines: [String]) -> [MDBlock] {
        var blocks: [MDBlock] = []
        var para: [String] = []
        var i = 0
        func flushPara() {
            let text = para.joined(separator: "\n").trimmingCharacters(in: .whitespacesAndNewlines)
            if !text.isEmpty { blocks.append(.paragraph(text)) }
            para = []
        }

        while i < lines.count {
            let line = lines[i]
            let trimmed = line.trimmingCharacters(in: .whitespaces)

            // Fenced code (``` or ~~~), unclosed fences run to the end (streaming).
            if let fence = fenceMarker(trimmed) {
                flushPara()
                let lang = String(trimmed.dropFirst(fence.count)).trimmingCharacters(in: .whitespaces)
                var body: [String] = []
                var closed = false
                i += 1
                while i < lines.count {
                    let t = lines[i].trimmingCharacters(in: .whitespaces)
                    if t.hasPrefix(fence), t.allSatisfy({ $0 == fence.first }) { closed = true; i += 1; break }
                    body.append(lines[i])
                    i += 1
                }
                blocks.append(.code(lang: lang, text: body.joined(separator: "\n"), closed: closed))
                continue
            }

            // Display math: $$…$$ or \[…\], single or multi-line.
            if trimmed.hasPrefix("$$") || trimmed.hasPrefix("\\[") {
                flushPara()
                let close = trimmed.hasPrefix("$$") ? "$$" : "\\]"
                var rest = String(trimmed.dropFirst(2))
                var body: [String] = []
                if let r = rest.range(of: close) {
                    body.append(String(rest[..<r.lowerBound]))
                    i += 1
                } else {
                    if !rest.isEmpty { body.append(rest) }
                    i += 1
                    while i < lines.count {
                        rest = lines[i]
                        if let r = rest.range(of: close) {
                            body.append(String(rest[..<r.lowerBound]))
                            i += 1
                            break
                        }
                        body.append(rest)
                        i += 1
                    }
                }
                blocks.append(.math(body.joined(separator: "\n").trimmingCharacters(in: .whitespacesAndNewlines)))
                continue
            }

            if trimmed.isEmpty { flushPara(); i += 1; continue }

            if trimmed.lowercased().hasPrefix("<details") {
                flushPara()
                let (block, next) = details(lines, from: i)
                blocks.append(block)
                i = next
                continue
            }

            if let h = heading(trimmed) { flushPara(); blocks.append(h); i += 1; continue }

            if isRule(trimmed) { flushPara(); blocks.append(.rule); i += 1; continue }

            if trimmed.hasPrefix(">") {
                flushPara()
                var inner: [String] = []
                while i < lines.count {
                    let t = lines[i].trimmingCharacters(in: .whitespaces)
                    guard t.hasPrefix(">") else { break }
                    var s = t.dropFirst()
                    if s.first == " " { s = s.dropFirst() }
                    inner.append(String(s))
                    i += 1
                }
                blocks.append(.quote(parse(lines: inner)))
                continue
            }

            // Table: a pipe row followed by a delimiter row (partial tables stream as text).
            if trimmed.contains("|"), i + 1 < lines.count, let align = delimiterRow(lines[i + 1]) {
                flushPara()
                let header = cells(trimmed)
                i += 2
                var rows: [[String]] = []
                while i < lines.count {
                    let t = lines[i].trimmingCharacters(in: .whitespaces)
                    guard !t.isEmpty, t.contains("|") else { break }
                    var row = cells(t)
                    row += Array(repeating: "", count: max(0, header.count - row.count))
                    rows.append(Array(row.prefix(header.count)))
                    i += 1
                }
                let padded = align + Array(repeating: MDAlign.leading, count: max(0, header.count - align.count))
                blocks.append(.table(header: header, align: Array(padded.prefix(header.count)), rows: rows))
                continue
            }

            if listMarker(line) != nil {
                flushPara()
                let (list, next) = parseList(lines, from: i)
                blocks.append(list)
                i = next
                continue
            }

            if para.isEmpty, let img = image(trimmed) { blocks.append(img); i += 1; continue }

            para.append(line)
            i += 1
        }
        flushPara()
        return blocks
    }

    // MARK: Details

    /// Collects a `<details>` block up to its matching `</details>` (or the end, while
    /// streaming). The web passes the inside through as HTML; natively it's markdown.
    static func details(_ lines: [String], from start: Int) -> (MDBlock, Int) {
        var depth = 0, body: [String] = [], i = start
        while i < lines.count {
            let lower = lines[i].lowercased()
            depth += lower.components(separatedBy: "<details").count - 1
            depth -= lower.components(separatedBy: "</details>").count - 1
            body.append(lines[i])
            i += 1
            if depth <= 0 { break }
        }
        var text = body.joined(separator: "\n")
        var summary = "Details"
        if let r = text.range(of: #"<summary[^>]*>([\s\S]*?)</summary>"#, options: [.regularExpression, .caseInsensitive]) {
            summary = String(text[r]).replacingOccurrences(of: #"</?summary[^>]*>"#, with: "", options: [.regularExpression, .caseInsensitive])
                .trimmingCharacters(in: .whitespacesAndNewlines)
            text.removeSubrange(r)
        }
        // Drop only the outer tags; nested <details> stay for the recursive parse.
        if let open = text.range(of: #"<details[^>]*>"#, options: [.regularExpression, .caseInsensitive]) { text.removeSubrange(open) }
        if let close = text.range(of: "</details>", options: [.caseInsensitive, .backwards]) { text.removeSubrange(close) }
        text = text.replacingOccurrences(of: #"<br\s*/?>"#, with: "\n", options: [.regularExpression, .caseInsensitive])
        return (.details(summary: summary, blocks: parse(text)), i)
    }

    // MARK: Lists

    struct Marker { var indent: Int; var ordered: Bool; var number: Int; var content: String }

    static func listMarker(_ line: String) -> Marker? {
        let indent = line.prefix { $0 == " " || $0 == "\t" }.reduce(0) { $0 + ($1 == "\t" ? 4 : 1) }
        let rest = line.drop { $0 == " " || $0 == "\t" }
        if let c = rest.first, "-*+".contains(c), rest.dropFirst().first == " " {
            return Marker(indent: indent, ordered: false, number: 1, content: String(rest.dropFirst(2)))
        }
        let digits = rest.prefix { $0.isNumber }
        if !digits.isEmpty, digits.count < 10 {
            let after = rest.dropFirst(digits.count)
            if let d = after.first, d == "." || d == ")", after.dropFirst().first == " " {
                return Marker(indent: indent, ordered: true, number: Int(digits) ?? 1,
                              content: String(after.dropFirst(2)))
            }
        }
        return nil
    }

    /// One list at the indent of `lines[start]`; deeper markers and indented
    /// continuation lines nest inside the current item.
    static func parseList(_ lines: [String], from start: Int) -> (MDBlock, Int) {
        guard let first = listMarker(lines[start]) else { return (.paragraph(lines[start]), start + 1) }
        var items: [MDListItem] = []
        var i = start
        while i < lines.count {
            guard let m = listMarker(lines[i]), m.indent <= first.indent + 1, m.ordered == first.ordered else { break }
            var body = [m.content]
            i += 1
            // Collect this item's continuation: deeper-indented lines, or blank lines followed by them.
            while i < lines.count {
                let line = lines[i]
                if line.trimmingCharacters(in: .whitespaces).isEmpty {
                    if i + 1 < lines.count, indentOf(lines[i + 1]) > first.indent,
                       !lines[i + 1].trimmingCharacters(in: .whitespaces).isEmpty {
                        body.append(""); i += 1; continue
                    }
                    break
                }
                if let n = listMarker(line), n.indent <= first.indent + 1 { _ = n; break }
                if indentOf(line) > first.indent || listMarker(line) != nil {
                    body.append(String(line.dropFirst(min(indentOf(line), first.indent + 2))))
                    i += 1
                    continue
                }
                // Lazy paragraph continuation.
                if listMarker(line) == nil, !(body.last?.isEmpty ?? true) { body.append(line); i += 1; continue }
                break
            }
            var checked: Bool?
            if let head = body.first {
                if head.hasPrefix("[ ] ") { checked = false; body[0] = String(head.dropFirst(4)) }
                else if head.lowercased().hasPrefix("[x] ") { checked = true; body[0] = String(head.dropFirst(4)) }
            }
            items.append(MDListItem(checked: checked, blocks: parse(lines: body)))
            // A blank line between items of the same list is allowed.
            if i < lines.count, lines[i].trimmingCharacters(in: .whitespaces).isEmpty,
               i + 1 < lines.count, let n = listMarker(lines[i + 1]), n.indent <= first.indent + 1,
               n.ordered == first.ordered {
                i += 1
            }
        }
        return (.list(ordered: first.ordered, start: first.number, items: items), i)
    }

    static func indentOf(_ line: String) -> Int {
        line.prefix { $0 == " " || $0 == "\t" }.reduce(0) { $0 + ($1 == "\t" ? 4 : 1) }
    }

    // MARK: Line classifiers

    static func fenceMarker(_ t: String) -> String? {
        for f in ["```", "~~~"] where t.hasPrefix(f) {
            let run = t.prefix { $0 == f.first }
            return String(run)
        }
        return nil
    }

    static func heading(_ t: String) -> MDBlock? {
        let hashes = t.prefix { $0 == "#" }.count
        guard (1...6).contains(hashes) else { return nil }
        let rest = t.dropFirst(hashes)
        guard rest.isEmpty || rest.first == " " else { return nil }
        var text = rest.trimmingCharacters(in: .whitespaces)
        while text.hasSuffix("#") { text.removeLast() }
        return .heading(level: hashes, text: text.trimmingCharacters(in: .whitespaces))
    }

    static func isRule(_ t: String) -> Bool {
        let s = t.replacingOccurrences(of: " ", with: "")
        guard s.count >= 3, let c = s.first, "-*_".contains(c) else { return false }
        return s.allSatisfy { $0 == c }
    }

    static func cells(_ row: String) -> [String] {
        var s = Substring(row.trimmingCharacters(in: .whitespaces))
        if s.hasPrefix("|") { s = s.dropFirst() }
        if s.hasSuffix("|"), !s.hasSuffix("\\|") { s = s.dropLast() }
        // Split on unescaped pipes outside inline code.
        var out: [String] = [], cur = "", inCode = false, prev: Character = " "
        for ch in s {
            if ch == "`" { inCode.toggle() }
            if ch == "|", !inCode, prev != "\\" { out.append(cur); cur = "" } else { cur.append(ch) }
            prev = ch
        }
        out.append(cur)
        return out.map { $0.replacingOccurrences(of: "\\|", with: "|").trimmingCharacters(in: .whitespaces) }
    }

    static func delimiterRow(_ line: String) -> [MDAlign]? {
        let t = line.trimmingCharacters(in: .whitespaces)
        guard t.contains("-"), t.allSatisfy({ "|:- ".contains($0) }) else { return nil }
        let parts = cells(t)
        guard !parts.isEmpty, parts.allSatisfy({ $0.contains("-") }) else { return nil }
        return parts.map { p in
            switch (p.hasPrefix(":"), p.hasSuffix(":")) {
            case (true, true): .center
            case (false, true): .trailing
            default: .leading
            }
        }
    }

    static func image(_ t: String) -> MDBlock? {
        guard t.hasPrefix("!["), t.hasSuffix(")"), let mid = t.range(of: "](") else { return nil }
        let alt = String(t[t.index(t.startIndex, offsetBy: 2)..<mid.lowerBound])
        let url = String(t[mid.upperBound..<t.index(before: t.endIndex)]).split(separator: " ").first.map(String.init) ?? ""
        return url.isEmpty ? nil : .image(alt: alt, url: url)
    }
}

// MARK: - Math

/// ponytail: no native LaTeX typesetter on macOS and SwiftMath is a sizeable
/// dependency, so math renders as monospace with common commands mapped to
/// Unicode (\alpha → α, x^2 → x², \frac{a}{b} → (a)/(b)). Add a real typesetter
/// if users need stacked fractions or matrices.
enum LaTeX {
    static let symbols: [String: String] = [
        "alpha": "α", "beta": "β", "gamma": "γ", "delta": "δ", "epsilon": "ε", "varepsilon": "ε", "zeta": "ζ",
        "eta": "η", "theta": "θ", "iota": "ι", "kappa": "κ", "lambda": "λ", "mu": "μ", "nu": "ν", "xi": "ξ",
        "pi": "π", "rho": "ρ", "sigma": "σ", "tau": "τ", "upsilon": "υ", "phi": "φ", "varphi": "φ", "chi": "χ",
        "psi": "ψ", "omega": "ω", "Gamma": "Γ", "Delta": "Δ", "Theta": "Θ", "Lambda": "Λ", "Xi": "Ξ", "Pi": "Π",
        "Sigma": "Σ", "Phi": "Φ", "Psi": "Ψ", "Omega": "Ω",
        "times": "×", "cdot": "·", "div": "÷", "pm": "±", "mp": "∓", "leq": "≤", "le": "≤", "geq": "≥", "ge": "≥",
        "neq": "≠", "ne": "≠", "approx": "≈", "equiv": "≡", "sim": "∼", "propto": "∝", "infty": "∞",
        "sum": "∑", "prod": "∏", "int": "∫", "oint": "∮", "partial": "∂", "nabla": "∇", "sqrt": "√",
        "in": "∈", "notin": "∉", "subset": "⊂", "subseteq": "⊆", "supset": "⊃", "cup": "∪", "cap": "∩",
        "emptyset": "∅", "forall": "∀", "exists": "∃", "neg": "¬", "land": "∧", "lor": "∨",
        "to": "→", "rightarrow": "→", "leftarrow": "←", "Rightarrow": "⇒", "Leftarrow": "⇐",
        "leftrightarrow": "↔", "iff": "⇔", "implies": "⇒", "mapsto": "↦", "ldots": "…", "cdots": "⋯",
        "dots": "…", "circ": "∘", "degree": "°", "prime": "′", "hbar": "ℏ", "ell": "ℓ", "Re": "ℜ", "Im": "ℑ",
        "langle": "⟨", "rangle": "⟩", "lfloor": "⌊", "rfloor": "⌋", "lceil": "⌈", "rceil": "⌉",
        "quad": "  ", "qquad": "    ", ",": " ", ";": " ", "!": "", "left": "", "right": "", "displaystyle": "",
        "{": "{", "}": "}", "%": "%", "$": "$", "\\": "\n",
    ]
    static let doubleStruck: [Character: Character] = [
        "R": "ℝ", "N": "ℕ", "Z": "ℤ", "Q": "ℚ", "C": "ℂ", "P": "ℙ", "H": "ℍ", "E": "𝔼", "1": "𝟙",
    ]
    static let accents: [String: String] = [
        "hat": "\u{0302}", "widehat": "\u{0302}", "bar": "\u{0304}", "overline": "\u{0305}", "vec": "\u{20D7}",
        "dot": "\u{0307}", "ddot": "\u{0308}", "tilde": "\u{0303}", "widetilde": "\u{0303}", "underline": "\u{0332}",
    ]
    static let sup: [Character: Character] = [
        "0": "⁰", "1": "¹", "2": "²", "3": "³", "4": "⁴", "5": "⁵", "6": "⁶", "7": "⁷", "8": "⁸", "9": "⁹",
        "+": "⁺", "-": "⁻", "=": "⁼", "(": "⁽", ")": "⁾", "n": "ⁿ", "i": "ⁱ", "x": "ˣ", "T": "ᵀ",
    ]
    static let sub: [Character: Character] = [
        "0": "₀", "1": "₁", "2": "₂", "3": "₃", "4": "₄", "5": "₅", "6": "₆", "7": "₇", "8": "₈", "9": "₉",
        "+": "₊", "-": "₋", "=": "₌", "(": "₍", ")": "₎", "i": "ᵢ", "j": "ⱼ", "n": "ₙ", "x": "ₓ", "k": "ₖ",
    ]

    static func render(_ tex: String) -> String {
        let s = Array(tex)
        var out = ""
        var i = 0
        func group() -> String {
            // Reads `{…}` or a single token after ^, _, \frac.
            while i < s.count, s[i] == " " { i += 1 }
            guard i < s.count else { return "" }
            if s[i] == "{" {
                var depth = 0, j = i
                while j < s.count {
                    if s[j] == "{" { depth += 1 } else if s[j] == "}" { depth -= 1; if depth == 0 { break } }
                    j += 1
                }
                let inner = String(s[(i + 1)..<min(j, s.count)])
                i = min(j + 1, s.count)
                return render(inner)
            }
            if s[i] == "\\" {
                var j = i + 1
                while j < s.count, s[j].isLetter { j += 1 }
                let name = String(s[(i + 1)..<max(j, i + 2 > s.count ? s.count : j)])
                i = max(j, i + 2)
                return symbols[name] ?? name
            }
            defer { i += 1 }
            return String(s[i])
        }
        func script(_ text: String, _ table: [Character: Character], _ fallback: String) -> String {
            let mapped = text.compactMap { table[$0] }
            return mapped.count == text.count ? String(mapped) : fallback + (text.count > 1 ? "(\(text))" : text)
        }
        while i < s.count {
            let c = s[i]
            switch c {
            case "\\":
                var j = i + 1
                while j < s.count, s[j].isLetter { j += 1 }
                if j == i + 1, j < s.count { j += 1 }  // \{ \, etc.
                let name = String(s[(i + 1)..<j])
                i = j
                switch name {
                case "frac", "dfrac", "tfrac":
                    let a = group(), b = group()
                    out += (a.count > 1 ? "(\(a))" : a) + "/" + (b.count > 1 ? "(\(b))" : b)
                case "sqrt": out += "√(" + group() + ")"
                case "mathbb": out += String(group().map { doubleStruck[$0] ?? $0 })
                case "text", "mathrm", "mathbf", "mathit", "mathcal", "operatorname", "textbf", "boldsymbol", "textit", "mathsf":
                    out += group()
                case let a where accents[a] != nil:
                    // Combining mark after each character: \hat{x} → x̂, \overline{AB} → A̅B̅.
                    let mark = accents[a]!
                    out += group().map { String($0) + mark }.joined()
                case "begin", "end": _ = group()
                default: out += symbols[name] ?? name
                }
            case "^": i += 1; out += script(group(), sup, "^")
            case "_": i += 1; out += script(group(), sub, "_")
            case "{", "}": i += 1
            case "&": i += 1; out += " "
            default: out.append(c); i += 1
            }
        }
        return out
    }

    /// Display math laid out natively: environments (matrix, aligned, cases) become
    /// rows of cells; a top-level `\frac` is stacked. Everything else is linear Unicode.
    enum Piece: Equatable {
        case text(String)
        case frac(String, String)
    }

    /// Rows × cells when the expression is an array-like environment, with its delimiters.
    static func grid(_ tex: String) -> (open: String, rows: [[String]], close: String)? {
        guard let m = tex.firstMatch(of: /\\begin\{(\w+\*?)\}(?:\{[^}]*\})?([\s\S]*?)\\end\{\1\}/) else { return nil }
        let env = String(m.1)
        let brackets: [String: (String, String)] = ["pmatrix": ("(", ")"), "bmatrix": ("[", "]"), "Bmatrix": ("{", "}"),
                                                    "vmatrix": ("|", "|"), "Vmatrix": ("‖", "‖"), "cases": ("{", "")]
        let rows = m.2.components(separatedBy: "\\\\")
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { !$0.isEmpty && $0 != "\\hline" }
            .map { $0.components(separatedBy: "&").map { render($0.trimmingCharacters(in: .whitespaces)) } }
        guard !rows.isEmpty else { return nil }
        let (o, c) = brackets[env] ?? ("", "")
        return (o, rows, c)
    }

    /// Splits at top-level `\frac{a}{b}` so each fraction can stack.
    static func pieces(_ tex: String) -> [Piece] {
        var out: [Piece] = [], buf = ""
        var rest = Substring(tex)
        func braced(_ s: inout Substring) -> String? {
            s = s.drop { $0 == " " }
            guard s.first == "{" else { return nil }
            var depth = 0
            for (k, ch) in zip(s.indices, s) {
                if ch == "{" { depth += 1 } else if ch == "}" { depth -= 1 }
                if depth == 0 {
                    let inner = String(s[s.index(after: s.startIndex)..<k])
                    s = s[s.index(after: k)...]
                    return inner
                }
            }
            return nil
        }
        while !rest.isEmpty {
            if let cmd = ["\\dfrac", "\\tfrac", "\\frac"].first(where: { rest.hasPrefix($0) }) {
                var after = rest.dropFirst(cmd.count)
                if let a = braced(&after), let b = braced(&after) {
                    if !buf.isEmpty { out.append(.text(render(buf))); buf = "" }
                    out.append(.frac(render(a), render(b)))
                    rest = after
                    continue
                }
            }
            buf.append(rest.removeFirst())
        }
        if !buf.isEmpty { out.append(.text(render(buf))) }
        return out
    }

    /// Replaces inline `$…$` and `\(…\)` with backticked Unicode so it renders as
    /// monospace through the inline-markdown path. Skips `$` amounts like "$5".
    static func inline(_ text: String) -> String {
        guard text.contains("$") || text.contains("\\(") else { return text }
        var out = ""
        var rest = Substring(text)
        while !rest.isEmpty {
            if rest.hasPrefix("`"), let end = rest.dropFirst().firstIndex(of: "`") {
                out += rest[...end]; rest = rest[rest.index(after: end)...]; continue
            }
            if rest.hasPrefix("\\("), let end = rest.range(of: "\\)") {
                out += "`" + render(String(rest[rest.index(rest.startIndex, offsetBy: 2)..<end.lowerBound])) + "`"
                rest = rest[end.upperBound...]; continue
            }
            // Pandoc rule (markdown.js:771-791): no space inside either delimiter, no digit
            // right after the closing one, one line only. "$5 to $10" stays text.
            if rest.hasPrefix("$"), !rest.hasPrefix("$$"), let next = rest.dropFirst().firstIndex(of: "$") {
                let body = rest[rest.index(after: rest.startIndex)..<next]
                let after = rest[rest.index(after: next)...].first
                if let f = body.first, let l = body.last, !f.isWhitespace, !l.isWhitespace, !body.contains("\n"),
                   !(after?.isNumber ?? false) {
                    out += "`" + render(String(body)) + "`"
                    rest = rest[rest.index(after: next)...]; continue
                }
            }
            out.append(rest.removeFirst())
        }
        return out
    }
}
