import Foundation
import OdysseusKit

/// Builds the reader's body HTML the way the web does (static/js/emailLibrary.js
/// `_renderEmailBody`, `_renderPlaintextThread`, `_foldQuotedReplies`,
/// `_renderTurnsAsBubbles`; emailLibrary/signatureFold.js `_foldSignature`):
/// quoted history folds into "Earlier thread" `<details>`, boilerplate
/// signatures into a "Signature" fold, and a thread can render as chat bubbles.
/// The result still goes through `EmailHTML.sanitize` before display.
enum EmailLibraryBody {
    static func render(_ d: EmailLibrary.Detail, mine: Set<String>, bubbles: Bool) -> String {
        let plain = d.body
        let folder = (d.folder ?? "").lowercased()
        let from = d.fromAddress.lowercased().trimmingCharacters(in: .whitespaces)
        // The user's own messages are current authored text: never hide them behind a fold.
        if !plain.isEmpty, folder.contains("sent") || (!from.isEmpty && mine.contains(from)) {
            if let turns = plaintextThread(plain), !turns.trimmingCharacters(in: .whitespaces).hasPrefix("<details") {
                return foldSignature(turns, hint: nil)
            }
            return foldSignature(lines(escLinkify(plain)), hint: nil)
        }
        if bubbles, let turns = d.threadTurns, !turns.isEmpty {
            return foldSignature(self.bubbles(turns, d, mine: mine), hint: d.senderSignature)
        }
        if let b = d.boundaries, !plain.isEmpty, let cut = sliceBoundaries(plain, b) { return cut }
        let hint = d.senderSignature
        if let html = d.bodyHtml, !html.isEmpty {
            return foldSignature(foldQuotedReplies(html), hint: hint)
        }
        if let turns = plaintextThread(plain) { return foldSignature(turns, hint: hint) }
        return foldSignature(lines(escLinkify(plain)), hint: hint)
    }

    // MARK: Cached boundaries

    /// Offsets are Python code-point indices into the plain body.
    static func sliceBoundaries(_ plain: String, _ b: EmailLibrary.Boundaries) -> String? {
        let scalars = Array(plain.unicodeScalars)
        var sig = b.sigStart ?? -1, quote = b.quoteStart ?? -1
        if sig >= scalars.count { sig = -1 }
        if quote >= scalars.count { quote = -1 }
        guard sig >= 0 || quote >= 0 else { return nil }
        func slice(_ a: Int, _ z: Int) -> String {
            var v = String.UnicodeScalarView(); v.append(contentsOf: scalars[a..<z]); return String(v)
        }
        var head = plain, sigText = "", quoteText = ""
        if sig >= 0, quote >= 0 {
            head = slice(0, min(sig, quote))
            if sig < quote { sigText = slice(sig, quote); quoteText = slice(quote, scalars.count) }
            else { quoteText = slice(quote, sig); sigText = slice(sig, scalars.count) }
        } else if sig >= 0 {
            head = slice(0, sig); sigText = slice(sig, scalars.count)
        } else {
            head = slice(0, quote); quoteText = slice(quote, scalars.count)
        }
        var out = lines(escLinkify(head))
        if !quoteText.isEmpty {
            out += "<details class=\"email-quote-fold\">" + foldSummary("Earlier thread", meta: extractQuoteMeta(quoteText))
                + lines(escLinkify(quoteText)) + "</details>"
        }
        if !sigText.isEmpty {
            let sigHTML = lines(escLinkify(sigText))
            out += isBloatedSig(sigHTML) ? "<details class=\"email-sig-fold\">" + foldSummary("Signature") + sigHTML + "</details>" : sigHTML
        }
        return out
    }

    // MARK: Text helpers

    static func esc(_ s: String) -> String {
        s.replacing("&", with: "&amp;").replacing("<", with: "&lt;").replacing(">", with: "&gt;")
            .replacing("\"", with: "&quot;").replacing("'", with: "&#39;")
    }

    static func lines(_ s: String) -> String { s.replacing("\n", with: "<br>") }

    /// `_escLinkify`: escape, then link bare URLs and email addresses.
    static func escLinkify(_ text: String) -> String {
        var s = esc(text)
        s = replace(#"\b((?:https?://|www\.)[^\s<>"']+[^\s<>"'.,;:!?)\]])"#, in: s) { g in
            let m = g[0]
            let href = m.hasPrefix("www.") ? "https://\(m)" : m
            return "<a href=\"\(href)\">\(m)</a>"
        }
        // Skip addresses already inside a link built above.
        s = replace(#"(<a [^>]*>.*?</a>)|\b([A-Za-z0-9._%+-]+@[A-Za-z0-9.-]+\.[A-Za-z]{2,})\b"#, in: s) { g in
            g[1].isEmpty ? "<a href=\"mailto:\(g[2])\">\(g[2])</a>" : g[1]
        }
        return s
    }

    static func stripTags(_ html: String) -> String {
        var t = replace(#"(?s)<style.*?</style>"#, in: html) { _ in "" }
        t = replace("<[^>]+>", in: t) { _ in " " }
        for (e, c) in [("&nbsp;", " "), ("&amp;", "&"), ("&lt;", "<"), ("&gt;", ">"), ("&quot;", "\"")] {
            t = t.replacingOccurrences(of: e, with: c, options: .caseInsensitive)
        }
        return replace(#"\s+"#, in: t) { _ in " " }.trimmingCharacters(in: .whitespaces)
    }

    // MARK: Fold headers

    static let quoteIcon = #"<svg width="11" height="11" viewBox="0 0 24 24" fill="none" stroke="currentColor" stroke-width="2" stroke-linecap="round" stroke-linejoin="round"><polyline points="9 17 4 12 9 7"/><path d="M20 18v-2a4 4 0 0 0-4-4H4"/></svg>"#

    /// `_foldSummary`: the sender name from `meta` becomes the headline.
    static func foldSummary(_ label: String, meta: String = "") -> String {
        var primary = label, sub = meta
        if let r = meta.range(of: " · "), r.lowerBound > meta.startIndex {
            primary = String(meta[..<r.lowerBound]); sub = String(meta[r.upperBound...])
        } else if !meta.isEmpty, meta.count <= 80, meta.first?.isNumber == false {
            primary = meta; sub = ""
        }
        let icon = label == "Signature" ? "" : quoteIcon
        return "<summary class=\"email-fold-summary\">\(icon)<span class=\"email-fold-summary-name\">\(esc(primary))</span>"
            + (sub.isEmpty ? "" : "<span class=\"email-fold-summary-meta\">\(esc(sub))</span>") + "</summary>"
    }

    static let fromWords = "(?:From|Från|Von|De|Da|От|Od|Van)"
    static let sentWords = "(?:Sent|Skickat|Gesendet|Envoyé|Inviato|Enviado|Verzonden|Отправлено|Wysłane|Date)"
    static let subjectWords = "(?:Subject|Ämne|Betreff|Objet|Oggetto|Asunto|Onderwerp|Тема|Temat)"
    static let wroteWords = "(?:wrote|écrit|escribió|scrisse|schrieb|skrev|schreef|napisał|написал|napsal|kirjoitti|escreveu|hat geschrieben)"
    static let originalRE = #"(?:^|\n)[\s>]*[-_=]{3,}\s*(?:Original\s+Message|Forwarded\s+message|Ursprüngliche\s+Nachricht|Mensaje\s+original|Messaggio\s+originale|Message\s+d['’]origine|Oorspronkelijk\s+bericht|Original\s+meddelande)\s*[-_=]{3,}"#

    /// `_extractQuoteMeta`: "Sender · Date" from an Outlook header or a Gmail "On … wrote:" line.
    static func extractQuoteMeta(_ html: String) -> String {
        let txt = String(stripTags(html).prefix(1500))
        let stop = "(?=\\s+(?:To|Cc|Bcc|\(subjectWords.dropFirst(3).dropLast())|\(sentWords.dropFirst(3).dropLast()))\\s*:)"
        var from = groups("\(fromWords)\\s*:\\s*(.+?)\(stop)", in: txt)?[1] ?? ""
        var date = groups("\(sentWords)\\s*:\\s*([^\\n]+?)(?=\\s+(?:To|Cc|Bcc|\(subjectWords.dropFirst(3).dropLast()))\\s*:)", in: txt)?[1] ?? ""
        if from.isEmpty, date.isEmpty, let g = groups(#"On\s+((?:[^,]*,){0,3}?[^,]*?\d{4}[^,]*),?\s+(.+?)\s+wrote\s*:"#, in: txt) {
            date = g[1]; from = g[2]
        }
        from = replace(#"\s+"#, in: from.replacing("<", with: "").replacing(">", with: "")) { _ in " " }.trimmingCharacters(in: .whitespaces)
        date = replace(#"\s+"#, in: date) { _ in " " }.trimmingCharacters(in: .whitespaces)
        if from.count > 60 { from = from.prefix(57) + "…" }
        if date.count > 28 { date = date.prefix(25) + "…" }
        return [from, date].filter { !$0.isEmpty }.joined(separator: " · ")
    }

    // MARK: Plain-text threads

    /// `_renderPlaintextThread`: `>` quote levels and "On … wrote:" lines become nested turn cards.
    static func plaintextThread(_ text: String) -> String? {
        guard !text.isEmpty, text.count <= 200_000 else { return nil }
        let rows = text.components(separatedBy: .newlines)
        let levels = rows.map { row -> Int in
            guard let g = groups(#"^((?:>\s?)+)"#, in: row) else { return 0 }
            return g[1].filter { $0 == ">" }.count
        }
        let attrib = "^\\s*On\\s.+?\\s\(wroteWords)\\s*:\\s*$"
        let hasAttrib = groups("(?m)\(attrib)", in: text) != nil || groups(originalRE, in: text) != nil
        guard levels.contains(where: { $0 > 0 }) || hasAttrib else { return nil }

        struct Turn { var level: Int; var text: String; var meta: String? }
        var turns: [Turn] = [], buf: [String] = [], level = 0
        var pendingMeta: String?
        func flush() {
            guard !buf.isEmpty else { return }
            let t = buf.joined(separator: "\n").replacing(#/\s+$/#, with: "")
            if !t.isEmpty || level > 0 { turns.append(Turn(level: level, text: t, meta: pendingMeta)) }
            buf = []; pendingMeta = nil
        }
        for (i, row) in rows.enumerated() {
            let lvl = levels[i]
            let stripped = lvl > 0 ? replace(#"^(?:>\s?)+"#, in: row) { _ in "" } : row
            let separator = lvl == 0 && groups(#"^-{5,}\s*Previous message\s*-{5,}$"#, in: row.trimmingCharacters(in: .whitespaces)) != nil
            let isAttrib = lvl == 0 && (groups(attrib, in: row) != nil || groups(originalRE, in: "\n" + row) != nil)
            if separator || isAttrib {
                flush()
                pendingMeta = separator ? nil : (extractQuoteMeta(row).nonEmpty ?? row.trimmingCharacters(in: .whitespaces))
                level = 1
                continue
            }
            if lvl != level { flush(); level = lvl }
            buf.append(stripped)
        }
        flush()
        guard !turns.isEmpty, !(turns.count == 1 && turns[0].level == 0) else { return nil }

        func wrap(_ t: (level: Int, meta: String?, html: String)) -> String {
            "<details class=\"email-thread-turn email-quote-fold\" open>" + foldSummary("Earlier reply", meta: t.meta ?? "")
                + "<div class=\"email-thread-turn-body\">\(t.html)</div></details>"
        }
        var out = ""
        var stack: [(level: Int, meta: String?, html: String)] = []
        func pop() {
            let top = stack.removeLast()
            if stack.isEmpty { out += wrap(top) } else { stack[stack.count - 1].html += wrap(top) }
        }
        for t in turns {
            if t.level == 0 {
                while !stack.isEmpty { pop() }
                out += lines(escLinkify(t.text))
            } else {
                while let top = stack.last, top.level > t.level { pop() }
                if let top = stack.last, top.level == t.level {
                    stack[stack.count - 1].html += "<br>" + lines(escLinkify(t.text))
                    if stack[stack.count - 1].meta == nil { stack[stack.count - 1].meta = t.meta }
                } else {
                    stack.append((t.level, t.meta, lines(escLinkify(t.text))))
                }
            }
        }
        while !stack.isEmpty { pop() }
        return out
    }

    // MARK: HTML quote folding

    /// `_foldQuotedReplies`: each top-level `<blockquote>` goes into a collapsed
    /// "Earlier thread" fold; without one, an Outlook "From:/Sent:/Subject:" tail does.
    static func foldQuotedReplies(_ html: String) -> String {
        guard html.count <= 200_000 else { return html }
        let ns = html as NSString
        let tags = try! NSRegularExpression(pattern: "<(/?)blockquote\\b[^>]*>", options: .caseInsensitive)
        var spans: [NSRange] = [], depth = 0, start = 0
        for m in tags.matches(in: html, range: NSRange(location: 0, length: ns.length)) {
            let closing = m.range(at: 1).length > 0
            if !closing { if depth == 0 { start = m.range.location }; depth += 1 }
            else if depth > 0 {
                depth -= 1
                if depth == 0 { spans.append(NSRange(location: start, length: NSMaxRange(m.range) - start)) }
            }
        }
        if depth > 0 { spans.append(NSRange(location: start, length: ns.length - start)) }
        if !spans.isEmpty {
            var out = "", cursor = 0
            for (i, r) in spans.enumerated() {
                out += ns.substring(with: NSRange(location: cursor, length: r.location - cursor))
                let quote = ns.substring(with: r)
                let last = i == spans.count - 1 ? " last-fold" : ""
                out += "<details class=\"email-quote-fold\(last)\">" + foldSummary("Earlier thread", meta: extractQuoteMeta(quote)) + quote + "</details>"
                cursor = NSMaxRange(r)
            }
            return out + ns.substring(from: cursor)
        }
        let outlook = "(<br\\s*/?>|</p>|</div>|<p[^>]*>|<div[^>]*>|\\n)\\s*((?:<[^>]+>\\s*)*\(fromWords)\\s*:\\s*[^<\\n]+(?:<[^>]+>\\s*|\\s)*\(sentWords)\\s*:[\\s\\S]+?\(subjectWords)\\s*:[\\s\\S]+)$"
        guard let m = match(outlook, in: html) else { return html }
        let tail = ns.substring(with: m.range(at: 2))
        return ns.substring(to: m.range.location) + ns.substring(with: m.range(at: 1))
            + "<details class=\"email-quote-fold last-fold\">" + foldSummary("Earlier thread", meta: extractQuoteMeta(tail)) + tail + "</details>"
    }

    // MARK: Signatures

    static func isBloatedSig(_ html: String) -> Bool { stripTags(html).count >= 200 }

    static func sigFold(_ body: String) -> String {
        "<details class=\"email-sig-fold\">" + foldSummary("Signature") + body + "</details>"
    }

    /// `_foldSignature`: tries the learned sender signature, then known signature
    /// containers, "-- ", closings ("Best regards"), "Sent from my iPhone" and disclaimers.
    static func foldSignature(_ html: String, hint: String?) -> String {
        guard !html.isEmpty, html.count <= 80_000 else { return html }
        if let hint, let folded = foldHintSignature(html, hint) { return folded }
        let ns = html as NSString
        func wrap(_ m: NSTextCheckingResult, marker: Int?, rest: Int) -> String {
            let restText = ns.substring(with: m.range(at: rest))
            guard isBloatedSig(restText) else { return html }
            let markerText = marker.map { ns.substring(with: m.range(at: $0)) } ?? ""
            return ns.substring(to: m.range.location) + markerText + sigFold(restText)
        }
        for container in [#"<div[^>]*class=["'][^"']*\bgmail_signature\b[^"']*["'][\s\S]*$"#,
                          #"<div[^>]*data-smartmail=["']gmail_signature["'][\s\S]*$"#,
                          #"<div[^>]*id=["'](?:Signature|signature|divRplyFwdMsg)["'][\s\S]*$"#] {
            if let m = match("(\(container))", in: html) { return wrap(m, marker: nil, rest: 1) }
        }
        if let m = match(#"(<br\s*/?>|\n)\s*--\s*(?:<br\s*/?>|\n)([\s\S]*)$"#, in: html) { return wrap(m, marker: 1, rest: 2) }
        let boundary = #"(?:<br\s*/?>|</p>|</div>|</li>|<p[^>]*>|<div[^>]*>|<span[^>]*>|\n)"#
        let closings = #"(?:Best regards|Best wishes|Kind regards|Yours truly|Yours sincerely|Yours faithfully|Best,|Best\s|Cheers,|Cheers\s|Thanks,|Thanks\s|Thank you,|Regards,|Regards\s|Sincerely[, ]|Warm regards|Many thanks|Talk soon|Take care)"#
        if let m = match("(\(boundary))\\s*(\(closings))([\\s\\S]+)$", in: html) {
            let (pre, bloat) = peelNameLine(ns.substring(with: m.range(at: 3)))
            guard isBloatedSig(bloat) else { return html }
            return ns.substring(to: m.range.location) + ns.substring(with: m.range(at: 1)) + ns.substring(with: m.range(at: 2))
                + pre + sigFold(bloat)
        }
        if let m = match("(\(boundary))\\s*((?:Sent from my (?:iPhone|iPad|Android|Galaxy|Pixel|phone|mobile)|Get Outlook for (?:iOS|Android))[\\s\\S]*)$", in: html) {
            return wrap(m, marker: 1, rest: 2)
        }
        if let m = match("(\(boundary))\\s*((?:CONFIDENTIALITY NOTICE|DISCLAIMER|This e-?mail (?:is confidential|may contain confidential)|The information (?:contained )?in this e-?mail|This message and any attachments)[\\s\\S]*)$", in: html) {
            return wrap(m, marker: 1, rest: 2)
        }
        return html
    }

    /// `_peelSigNameLine`: the signer's name line stays visible above the fold.
    static func peelNameLine(_ after: String) -> (String, String) {
        let ns = after as NSString
        let breaks = try! NSRegularExpression(pattern: #"<br\s*/?>|</p>|</div>|\n"#, options: .caseInsensitive)
        var cursor = 0
        for m in breaks.matches(in: after, range: NSRange(location: 0, length: ns.length)) {
            let seg = stripTags(ns.substring(with: NSRange(location: cursor, length: m.range.location - cursor)))
            if !seg.isEmpty {
                if match(#"[@]|tel\.?:|mobile:|phone:|www\.|https?://|sent from|^\+?\d[\d \-().]{6,}$"#, in: seg) != nil {
                    return (ns.substring(to: cursor), ns.substring(from: cursor))
                }
                let off = NSMaxRange(m.range)
                return (ns.substring(to: off), ns.substring(from: off))
            }
            cursor = NSMaxRange(m.range)
        }
        return (after, "")
    }

    /// `_tryFoldHintSig`: find the learned signature's first distinctive line in
    /// the body's text and fold from there.
    static func foldHintSignature(_ html: String, _ hint: String) -> String? {
        guard hint.count >= 20 else { return nil }
        let hintLines = hint.components(separatedBy: .newlines).map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty }
        let closing = #"^(?:Best regards|Best wishes|Kind regards|Yours (?:truly|sincerely|faithfully)|Sincerely|Cheers|Thanks|Thank you|Regards|Warm regards|Many thanks|Take care)[,!.\s]*$"#
        let anchor = hintLines.first { $0.count >= 8 && match(closing, in: $0) == nil } ?? hintLines.first ?? ""
        guard anchor.count >= 8 else { return nil }
        // Map each plain-text UTF-16 unit back to its HTML offset.
        let u = Array(html.utf16)
        var plain: [UInt16] = [], map: [Int] = []
        var i = 0
        let lt = UInt16(UInt8(ascii: "<")), gt = UInt16(UInt8(ascii: ">")), amp = UInt16(UInt8(ascii: "&")), semi = UInt16(UInt8(ascii: ";"))
        while i < u.count {
            if u[i] == lt {
                guard let e = u[i...].firstIndex(of: gt) else { break }
                if String(decoding: u[i...e], as: UTF16.self).range(of: #"^<br\s*/?\s*>$"#, options: [.regularExpression, .caseInsensitive]) != nil {
                    plain.append(10); map.append(i)
                }
                i = e + 1; continue
            }
            if u[i] == amp, let s = u[i..<min(u.count, i + 8)].firstIndex(of: semi) {
                let ent = String(decoding: u[(i + 1)..<s], as: UTF16.self)
                if let dec = ["nbsp": " ", "amp": "&", "lt": "<", "gt": ">", "quot": "\"", "apos": "'"][ent] {
                    plain.append(dec.utf16.first!); map.append(i); i = s + 1; continue
                }
            }
            plain.append(u[i]); map.append(i); i += 1
        }
        let plainStr = String(decoding: plain, as: UTF16.self)
        guard let r = plainStr.range(of: anchor, options: .backwards) else { return nil }
        let idx = plainStr.utf16.distance(from: plainStr.startIndex, to: r.lowerBound)
        guard idx < map.count else { return nil }
        let start = map[idx]
        let before = String(decoding: u[..<start], as: UTF16.self), sig = String(decoding: u[start...], as: UTF16.self)
        guard isBloatedSig(sig) else { return nil }
        return before + sigFold(sig)
    }

    // MARK: Bubbles

    /// `_parseTurnMeta`: "Author <email> · Date".
    static func parseTurnMeta(_ meta: String) -> (author: String, email: String, date: String) {
        guard !meta.isEmpty else { return ("", "", "") }
        let email = (groups(#"<([^<>\s]+@[^<>\s]+)>"#, in: meta) ?? groups(#"\b([\w.+-]+@[\w.-]+\.[A-Za-z]{2,})\b"#, in: meta))?[1]
            .lowercased().trimmingCharacters(in: .whitespaces) ?? ""
        let parts = meta.components(separatedBy: " · ").flatMap { $0.components(separatedBy: " • ") }
        let clean = { (s: String) in replace("<[^>]+>", in: s) { _ in "" }.trimmingCharacters(in: .whitespaces) }
        if parts.count >= 2 { return (clean(parts[0]), email, parts.dropFirst().joined(separator: " · ").trimmingCharacters(in: .whitespaces)) }
        return (clean(meta), email, "")
    }

    /// `_senderColor`: the same hash as the web so a sender keeps their hue.
    static func senderHue(_ name: String) -> Int {
        guard !name.isEmpty else { return 220 }
        var hash: Int32 = 0
        for c in name.lowercased().utf16 { hash = (hash &<< 5) &- hash &+ Int32(c) }
        return ((Int(hash) % 360) + 360) % 360
    }

    static func initials(_ s: String) -> String {
        let clean = replace("<[^>]+>", in: s) { _ in "" }
        let words = clean.split { !$0.isLetter }.map(String.init)
        guard let first = words.first?.first else { return "?" }
        let last = words.count > 1 ? words.last!.first.map(String.init) ?? "" : ""
        return (String(first) + last).uppercased()
    }

    /// `_renderTurnsAsBubbles`: the user's turns on the right, everyone else on the
    /// left; with no user turn, the two most frequent senders take opposite sides.
    static func bubbles(_ turns: [EmailLibrary.ThreadTurn], _ d: EmailLibrary.Detail, mine: Set<String>) -> String {
        let lvl0Email = d.fromAddress.lowercased().trimmingCharacters(in: .whitespaces)
        let lvl0Author = d.fromName.isEmpty ? d.fromAddress : d.fromName
        let lvl0Date = EmailLibrary.parseDate(d.date)?.formatted(.dateTime.month(.abbreviated).day().hour().minute()) ?? ""
        let ids = turns.map { t -> (email: String, author: String) in
            t.level == 0 ? (lvl0Email, lvl0Author) : { let p = parseTurnMeta(t.meta ?? ""); return (p.email, p.author) }()
        }
        let anyMine = ids.contains { !$0.email.isEmpty && mine.contains($0.email) }
        var sideFor: ((String) -> Bool)?
        if !anyMine {
            var freq: [String: (count: Int, first: Int)] = [:]
            for (i, x) in ids.enumerated() {
                let key = (x.email.isEmpty ? x.author : x.email).lowercased()
                guard !key.isEmpty else { continue }
                freq[key] = ((freq[key]?.count ?? 0) + 1, freq[key]?.first ?? i)
            }
            let sorted = freq.sorted { $0.value.count != $1.value.count ? $0.value.count > $1.value.count : $0.value.first < $1.value.first }
            let left = sorted.first?.key, right = sorted.dropFirst().first?.key
            sideFor = { key in
                if key.isEmpty || key == left { return false }
                if key == right { return true }
                var h: Int32 = 0
                for c in key.utf16 { h = (h &<< 5) &- h &+ Int32(c) }
                return h & 1 == 1
            }
        }
        let rows = turns.enumerated().map { i, t -> String in
            var isMine: Bool, author: String, date: String
            if t.level == 0 {
                isMine = mine.contains(lvl0Email); author = lvl0Author.isEmpty ? "Me" : lvl0Author; date = lvl0Date
            } else {
                let p = parseTurnMeta(t.meta ?? "")
                isMine = !p.email.isEmpty && mine.contains(p.email)
                author = p.author.isEmpty ? (t.meta ?? "Earlier reply") : p.author
                date = p.date
            }
            if let sideFor {
                let id = ids[i]
                isMine = sideFor((id.email.isEmpty ? id.author : id.email).lowercased())
            }
            let color = "hsl(\(senderHue(author.isEmpty ? lvl0Email : author)), 55%, 65%)"
            let avatar = "<div class=\"email-bubble-avatar\" style=\"background:\(color) !important\">\(esc(initials(author)))</div>"
            let head = "<div class=\"email-bubble-head\"><span class=\"email-bubble-author\" style=\"color:\(color) !important\">\(esc(author))</span>"
                + (date.isEmpty ? "" : "<span class=\"email-bubble-date\">\(esc(date))</span>") + "</div>"
            return "<div class=\"email-bubble-row email-bubble-\(isMine ? "mine" : "theirs")\">" + (isMine ? "" : avatar)
                + "<div class=\"email-bubble\">\(head)<div class=\"email-bubble-body\">\(t.bodyHtml ?? "")</div></div>"
                + (isMine ? avatar : "") + "</div>"
        }
        return "<div class=\"email-bubbles\">\(rows.joined())</div>"
    }

    // MARK: Regex plumbing

    private static func match(_ pattern: String, in s: String) -> NSTextCheckingResult? {
        guard let re = try? NSRegularExpression(pattern: pattern, options: [.caseInsensitive]) else { return nil }
        return re.firstMatch(in: s, range: NSRange(location: 0, length: (s as NSString).length))
    }

    /// Capture groups of the first match ("" for a group that didn't take part).
    private static func groups(_ pattern: String, in s: String) -> [String]? {
        guard let m = match(pattern, in: s) else { return nil }
        let ns = s as NSString
        return (0..<m.numberOfRanges).map { m.range(at: $0).location == NSNotFound ? "" : ns.substring(with: m.range(at: $0)) }
    }

    private static func replace(_ pattern: String, in s: String, _ with: ([String]) -> String) -> String {
        guard let re = try? NSRegularExpression(pattern: pattern, options: [.caseInsensitive]) else { return s }
        let ns = s as NSString
        var out = "", cursor = 0
        for m in re.matches(in: s, range: NSRange(location: 0, length: ns.length)) {
            out += ns.substring(with: NSRange(location: cursor, length: m.range.location - cursor))
            out += with((0..<m.numberOfRanges).map { m.range(at: $0).location == NSNotFound ? "" : ns.substring(with: m.range(at: $0)) })
            cursor = NSMaxRange(m.range)
        }
        return out + ns.substring(from: cursor)
    }
}

private extension String {
    var nonEmpty: String? { isEmpty ? nil : self }
}
