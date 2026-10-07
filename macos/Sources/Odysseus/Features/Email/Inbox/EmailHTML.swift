import AppKit
import SwiftUI

/// Native email body rendering: sanitize the HTML, convert it with
/// `NSAttributedString(html:)`, restyle it to the theme, show it in a read-only
/// NSTextView. No web view. Remote images are blocked unless the caller has
/// fetched them and passes them in as data URIs (web: emailLibrary.js
/// `_sanitizeHtml`, `_prepareEmailInlineImages`).
enum EmailHTML {
    struct Sanitized: Equatable {
        var html: String
        /// Remote `<img>` sources that were replaced with a placeholder.
        var blockedImages: [String]
        /// `cid:` images that were replaced with a placeholder.
        var inlineImages: [String] = []
    }

    /// Strips everything that can run code or reach the network, except remote
    /// images found in `inlined` (src → data URI).
    static func sanitize(_ html: String, inlined: [String: String] = [:]) -> Sanitized {
        var s = html
        // Elements dropped with their content.
        s.replace(#/(?is)<(script|style|head|iframe|object|embed|noscript|template|svg|video|audio)\b.*?</\1\s*>/#, with: "")
        // Void / stray tags that load or submit things.
        s.replace(#/(?i)</?(script|style|link|meta|base|iframe|object|embed|frame|frameset|form|input|button|select|textarea|source|track|param)\b[^>]*>/#, with: "")
        // Event handlers, srcset, and background= attributes.
        s.replace(#/(?i)\s(on[a-z]+|srcset|background|formaction|ping)\s*=\s*("[^"]*"|'[^']*'|[^\s>]+)/#, with: "")
        // Scripted URLs.
        s.replace(#/(?i)(href|src)\s*=\s*(["']?)\s*(javascript|vbscript|data:text/html)/#) { m in "\(m.1)=\(m.2)#blocked-" }
        // CSS fetches (background-image: url(...), @import) inside style attributes.
        s.replace(#/(?i)url\s*\([^)]*\)/#, with: "none")
        s.replace(#/(?i)@import/#, with: "")

        var blocked: [String] = [], cids: [String] = []
        s.replace(#/(?i)<img\b[^>]*>/#) { m in
            let tag = String(m.0)
            let src = attribute("src", in: tag) ?? ""
            let alt = attribute("alt", in: tag) ?? ""
            if src.lowercased().hasPrefix("data:image/") { return tag }
            // Rebuilt rather than edited so no remote src can survive into the importer.
            if let data = inlined[src] { return "<img src=\"\(data)\" alt=\"\(escape(alt))\">" }
            let remote = src.lowercased().hasPrefix("http")
            if remote { blocked.append(src) }
            if src.lowercased().hasPrefix("cid:") { cids.append(src) }
            let label = alt.isEmpty ? (remote ? "remote image" : "inline image") : alt
            return "<span class=\"ody-img-ph\">[\(escape(label))]</span>"
        }
        return Sanitized(html: s, blockedImages: blocked, inlineImages: cids)
    }

    static func attribute(_ name: String, in tag: String) -> String? {
        let pattern = try! Regex("(?i)\\s\(name)\\s*=\\s*(\"([^\"]*)\"|'([^']*)'|([^\\s>]+))")
        guard let m = tag.firstMatch(of: pattern) else { return nil }
        let value = (m.output[2].substring ?? m.output[3].substring ?? m.output[4].substring).map(String.init)
        return value?.replacing("&amp;", with: "&")
    }

    static func escape(_ s: String) -> String {
        s.replacing("&", with: "&amp;").replacing("<", with: "&lt;").replacing(">", with: "&gt;")
    }

    /// Body text in the reader's look (style.css `.email-reader-body`: system
    /// font 12px, theme fg). HTML keeps bold/italic/size/links/lists/tables but
    /// takes the theme's colours so dark themes stay readable.
    static let maxImageWidth: CGFloat = 520

    @MainActor
    static func render(html: String?, plain: String?, fg: NSColor) -> NSAttributedString {
        let base = NSFont.systemFont(ofSize: 12)
        let paragraph = NSMutableParagraphStyle()
        paragraph.lineHeightMultiple = 1.2
        if let html, !html.isEmpty,
           let out = try? NSMutableAttributedString(
               data: Data(html.utf8),
               options: [.documentType: NSAttributedString.DocumentType.html,
                         .characterEncoding: String.Encoding.utf8.rawValue],
               documentAttributes: nil) {
            let all = NSRange(location: 0, length: out.length)
            out.removeAttribute(.backgroundColor, range: all)
            out.addAttribute(.foregroundColor, value: fg, range: all)
            out.enumerateAttribute(.font, in: all) { value, range, _ in
                let old = value as? NSFont ?? base
                let traits = old.fontDescriptor.symbolicTraits
                let size = min(max(old.pointSize, 11), 22)
                var font = traits.contains(.monoSpace)
                    ? NSFont.monospacedSystemFont(ofSize: size, weight: .regular)
                    : NSFont.systemFont(ofSize: size)
                if traits.contains(.bold) { font = NSFontManager.shared.convert(font, toHaveTrait: .boldFontMask) }
                if traits.contains(.italic) { font = NSFontManager.shared.convert(font, toHaveTrait: .italicFontMask) }
                out.addAttribute(.font, value: font, range: range)
            }
            out.enumerateAttribute(.paragraphStyle, in: all) { value, _, _ in
                for block in (value as? NSParagraphStyle)?.textBlocks ?? [] {
                    block.backgroundColor = nil
                    for edge: NSRectEdge in [.minX, .maxX, .minY, .maxY] {
                        block.setBorderColor(fg.withAlphaComponent(0.15), for: edge)
                    }
                }
            }
            out.enumerateAttribute(.attachment, in: all) { value, _, _ in
                guard let att = value as? NSTextAttachment,
                      let image = att.image ?? att.fileWrapper?.regularFileContents.flatMap(NSImage.init(data:)),
                      image.size.width > 0 else { return }
                let scale = min(1, maxImageWidth / image.size.width)
                att.bounds = CGRect(x: 0, y: 0, width: image.size.width * scale, height: image.size.height * scale)
            }
            linkify(out)
            return out
        }
        let out = NSMutableAttributedString(string: plain ?? "", attributes: [
            .font: base, .foregroundColor: fg, .paragraphStyle: paragraph,
        ])
        linkify(out)
        return out
    }

    /// Bare URLs become links (web: `_escLinkify`); existing anchors are left alone.
    static func linkify(_ out: NSMutableAttributedString) {
        if let detector = try? NSDataDetector(types: NSTextCheckingResult.CheckingType.link.rawValue) {
            for match in detector.matches(in: out.string, range: NSRange(location: 0, length: out.length)) {
                guard let url = match.url,
                      out.attribute(.link, at: match.range.location, effectiveRange: nil) == nil else { continue }
                out.addAttribute(.link, value: url, range: match.range)
            }
        }
    }
}

/// Read-only, selectable text view for an email body. Links open with the
/// system handler.
struct EmailBodyText: NSViewRepresentable {
    let text: NSAttributedString
    let link: NSColor

    func makeNSView(context: Context) -> NSScrollView {
        let scroll = NSTextView.scrollableTextView()
        scroll.drawsBackground = false
        scroll.autohidesScrollers = true
        if let tv = scroll.documentView as? NSTextView {
            tv.isEditable = false
            tv.isSelectable = true
            tv.drawsBackground = false
            tv.textContainerInset = NSSize(width: 10, height: 12)
            tv.setAccessibilityLabel("Message body")
        }
        return scroll
    }

    func updateNSView(_ scroll: NSScrollView, context: Context) {
        guard let tv = scroll.documentView as? NSTextView else { return }
        tv.linkTextAttributes = [.foregroundColor: link, .underlineStyle: NSUnderlineStyle.single.rawValue,
                                 .cursor: NSCursor.pointingHand]
        if tv.textStorage?.isEqual(to: text) != true {
            tv.textStorage?.setAttributedString(text)
            tv.scroll(.zero)
        }
    }
}
