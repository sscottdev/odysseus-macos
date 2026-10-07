import Foundation

// PDF-backed documents (routes/document/document_routes.py:501-1810, src/pdf_form_doc.py;
// web: static/js/document.js `_renderPdfPane`, `_savePdfPaneToMarkdown`,
// `_openExportPdfModal`, `_sendSignedReply`). The doc's markdown is the state: AcroForm
// values live in `<!-- field=… -->` bullets, freeform marks in an "## Annotations" list.

/// `GET /api/document/{id}/render-pages` (needs PyMuPDF server-side).
public struct PDFPages: Decodable, Sendable, Equatable {
    public var scale: Double?
    public var pages: [Page]

    public struct Page: Decodable, Sendable, Equatable {
        public var page: Int
        public var width: Double
        public var height: Double
        public var fields: [Field]
    }

    public struct Field: Decodable, Sendable, Equatable, Identifiable {
        public var name: String
        public var type: String
        public var label: String?
        public var options: [String]?
        public var value: JSONValue?
        /// x0, y0, x1, y1 in rendered-image pixels (same scale as `Page.width/height`).
        public var rectPx: [Double]
        public var id: String { name }

        public var isSignature: Bool { PDFMarkup.isSignature(name: name, label: label, type: type) }
        public var isDate: Bool { PDFMarkup.isDate(name: name, label: label, type: type) }
    }
}

/// `POST /api/document/{id}/export-pdf/preview`: the values export would write.
public struct PDFExportPreview: Decodable, Sendable {
    public var fields: [Field]
    public var unknownFields: [String]?
    public var total: Int?
    public var filled: Int?

    public struct Field: Decodable, Sendable, Equatable, Identifiable {
        public var name: String
        public var label: String?
        public var type: String?
        public var options: [String]?
        public var page: Int?
        public var value: JSONValue?
        public var id: String { name }
        public var isSignature: Bool { PDFMarkup.isSignature(name: name, label: label, type: type ?? "text") }
        public var isDate: Bool { PDFMarkup.isDate(name: name, label: label, type: type ?? "text") }
    }
}

/// `POST /api/document/{id}/prepare-signed-reply`.
public struct PDFSignedReply: Decodable, Sendable {
    public var ok: Bool?
    public var error: String?
    public var attachment: ComposeAttachment?
    public var reply: Reply?

    public struct Reply: Decodable, Sendable {
        public var to: String?
        public var toName: String?
        public var subject: String?
        public var inReplyTo: String?
        public var references: String?
        public var accountId: String?
        public var sourceUid: String?
        public var sourceFolder: String?
        public var sourceMessageId: String?
    }
}

/// `POST /api/document/{id}/extract-pdf-text` (pypdf, then the vision model for scans).
public struct PDFExtractResult: Decodable, Sendable {
    public var extracted: Bool?
    public var chars: Int?
    public var reason: String?
}

/// Markdown ↔ PDF state, mirroring src/pdf_form_doc.py and the document.js helpers.
public enum PDFMarkup {
    /// A freeform mark placed on a page; coordinates are page percentages (0–100).
    public struct Annotation: Sendable, Equatable, Identifiable {
        public enum Kind: String, Sendable { case text, check, signature }
        public var id: String
        public var page: Int
        public var x, y, w, h: Double
        public var kind: Kind
        public var lineHeight: Double
        /// Text, "✓" for checks, `signature:<id>` for signatures ("" = unsigned).
        public var value: String

        public init(id: String = PDFMarkup.newID(), page: Int, x: Double, y: Double, w: Double, h: Double,
                    kind: Kind = .text, lineHeight: Double = 1.3, value: String = "") {
            self.id = id; self.page = page; self.x = x; self.y = y; self.w = w; self.h = h
            self.kind = kind; self.lineHeight = lineHeight; self.value = value
        }

        public var signatureID: String? {
            value.hasPrefix("signature:") ? String(value.dropFirst("signature:".count)).trimmingCharacters(in: .whitespaces) : nil
        }

        /// Default box per kind when dropped at a click (document.js `_renderPdfPane` sizes).
        public static func dropped(_ kind: Kind, page: Int, at x: Double, _ y: Double, lineHeight: Double = 1.3) -> Annotation {
            let (w, h): (Double, Double) = switch kind {
            case .text: (8, 2.5)
            case .check: (2.5, 2.5)
            case .signature: (22, 6)
            }
            // Checks centre on the click; text and signatures anchor top-left there.
            let cx = kind == .check ? x - w / 2 : x, cy = kind == .check ? y - h / 2 : y
            return Annotation(page: page, x: min(max(0, cx), 100 - w), y: min(max(0, cy), 100 - h), w: w, h: h,
                              kind: kind, lineHeight: lineHeight, value: kind == .check ? "✓" : "")
        }
    }

    public static func newID() -> String {
        "ann-" + String(Int(Date().timeIntervalSince1970 * 1000), radix: 36) + "-" + String(UUID().uuidString.prefix(5)).lowercased()
    }

    private static let annotationRegex = try! NSRegularExpression(
        pattern: #"^[ \t]*-\s+(.*?)\s*<!--\s*annotation\s+id=([\w-]+)\s+page=(\d+)\s+x=([\d.]+)\s+y=([\d.]+)\s+w=([\d.]+)\s+h=([\d.]+)(?:\s+kind=(\w+))?(?:\s+lh=([\d.]+))?\s*-->[ \t]*$"#,
        options: .anchorsMatchLines)

    /// The upload id of the source PDF (`pdf_form_source` or `pdf_source` marker).
    public static func sourceUploadID(_ md: String) -> String? {
        guard let r = md.range(of: #"<!--\s*pdf_(?:form_)?source\s+upload_id="([^"]+)"\s*-->"#, options: .regularExpression)
        else { return nil }
        let s = String(md[r])
        guard let q1 = s.firstIndex(of: "\""), let q2 = s[s.index(after: q1)...].firstIndex(of: "\"") else { return nil }
        let id = String(s[s.index(after: q1)..<q2])
        // Same guard as is_valid_upload_id: no path pieces.
        return id.isEmpty || id.contains("/") || id.contains("..") ? nil : id
    }

    public static func annotations(in md: String) -> [Annotation] {
        let ns = md as NSString
        return annotationRegex.matches(in: md, range: NSRange(location: 0, length: ns.length)).compactMap { m in
            func g(_ i: Int) -> String? { m.range(at: i).location == NSNotFound ? nil : ns.substring(with: m.range(at: i)) }
            guard let id = g(2), let page = g(3).flatMap(Int.init), let x = g(4).flatMap(Double.init),
                  let y = g(5).flatMap(Double.init), let w = g(6).flatMap(Double.init), let h = g(7).flatMap(Double.init)
            else { return nil }  // a malformed bullet is skipped, the rest survive (parse_markdown_annotations)
            let raw = g(1) ?? ""
            return Annotation(id: id, page: page, x: x, y: y, w: w, h: h,
                              kind: Annotation.Kind(rawValue: g(8) ?? "text") ?? .text,
                              lineHeight: g(9).flatMap(Double.init) ?? 1.3,
                              value: raw == "_(empty)_" ? "" : unescape(raw))
        }
    }

    /// Strip every annotation bullet and the "## Annotations" heading, then re-emit
    /// the live set at the end (document.js `_writeAnnotations`).
    public static func writeAnnotations(_ md: String, _ list: [Annotation]) -> String {
        var out = annotationRegex.stringByReplacingMatches(in: md, range: NSRange(location: 0, length: (md as NSString).length),
                                                           withTemplate: "")
        out = out.replacingOccurrences(of: #"\n##\s+Annotations\s*\r?\n+"#, with: "\n", options: .regularExpression)
        out = out.replacingOccurrences(of: #"\n{3,}"#, with: "\n\n", options: .regularExpression)
        guard !list.isEmpty else { return out }
        if !out.hasSuffix("\n") { out += "\n" }
        out += "\n## Annotations\n\n"
        for a in list { out += line(a) + "\n" }
        return out
    }

    static func line(_ a: Annotation) -> String {
        let v = a.value.isEmpty ? "_(empty)_" : escape(a.value)
        func f(_ d: Double) -> String { String(format: "%.2f", d) }
        return "- \(v) <!-- annotation id=\(a.id) page=\(a.page) x=\(f(a.x)) y=\(f(a.y)) w=\(f(a.w)) h=\(f(a.h)) kind=\(a.kind.rawValue) lh=\(f(a.lineHeight)) -->"
    }

    static func escape(_ s: String) -> String {
        s.replacingOccurrences(of: "\\", with: "\\\\").replacingOccurrences(of: "\n", with: "\\n")
    }

    static func unescape(_ s: String) -> String {
        var out = "", it = s.makeIterator()
        while let c = it.next() {
            guard c == "\\", let n = it.next() else { out.append(c); continue }
            out.append(n == "n" ? "\n" : n)
        }
        return out
    }

    /// src/pdf_form_doc.py `_encode_name`: keep A-Za-z0-9 _ . -, percent-encode the rest.
    public static func encodeFieldName(_ name: String) -> String {
        var out = ""
        for ch in name.unicodeScalars {
            if (ch.isASCII && (CharacterSet.alphanumerics.contains(ch))) || "_.-".unicodeScalars.contains(ch) {
                out.unicodeScalars.append(ch)
            } else {
                for b in String(ch).utf8 { out += String(format: "%%%02X", b) }
            }
        }
        return out
    }

    /// A form field's new value, as the pane edits it.
    public enum FieldValue: Sendable, Equatable {
        case text(String)
        case checkbox(Bool)
        case choice(String)
        /// A saved signature id, or nil to clear.
        case signature(String?)
    }

    /// Rewrite one field bullet's value in place (document.js `_savePdfPaneToMarkdown`).
    /// Unknown fields leave the markdown unchanged.
    public static func setField(_ md: String, name: String, _ value: FieldValue) -> String {
        let enc = NSRegularExpression.escapedPattern(for: encodeFieldName(name))
        guard let re = try? NSRegularExpression(pattern: #"^(\s*-\s+)(.*?)(\s*<!--\s*field="# + enc + #"\s+type=\w+\s*-->\s*)$"#,
                                                options: .anchorsMatchLines) else { return md }
        let ns = md as NSString
        guard let m = re.firstMatch(in: md, range: NSRange(location: 0, length: ns.length)) else { return md }
        let body = ns.substring(with: m.range(at: 2))
        // JS `body.replace(/(sep)…$/, `$1${v}`)`: keep the separator group, replace the rest.
        func swapTail(_ pattern: String, _ v: String) -> String {
            let b = body as NSString
            guard let re = try? NSRegularExpression(pattern: pattern),
                  let m = re.firstMatch(in: body, range: NSRange(location: 0, length: b.length)) else { return body }
            return b.substring(to: m.range.location) + b.substring(with: m.range(at: 1)) + v
        }
        let newBody: String
        switch value {
        case let .checkbox(on):
            newBody = body.replacingOccurrences(of: #"^\s*\[[ xX]\]"#, with: on ? "[x]" : "[ ]", options: .regularExpression)
        case let .choice(v):
            newBody = swapTail(#"(\][\s]*:[ ]*).*$"#, v.isEmpty ? "_(not selected)_" : v)
        case let .signature(id):
            newBody = swapTail(#"(:\*\*[ ]*).*$"#, id.map { "signature:\($0)" } ?? "_(unsigned)_")
        case let .text(v):
            newBody = swapTail(#"(:\*\*[ ]*).*$"#, v.isEmpty ? "_(empty)_" : v.replacingOccurrences(of: "\n", with: " "))
        }
        guard newBody != body else { return md }
        return ns.replacingCharacters(in: m.range(at: 2), with: newBody)
    }

    /// document.js: a signature by type or by a name/label hint.
    public static func isSignature(name: String, label: String?, type: String) -> Bool {
        type == "signature" || "\(name) \(label ?? "")".range(of: #"sign(?:ed|ature)"#, options: [.regularExpression, .caseInsensitive]) != nil
    }

    /// Text fields whose name or label mention a date get a Today button.
    public static func isDate(name: String, label: String?, type: String) -> Bool {
        type == "text" && "\(name) \(label ?? "")".range(of: #"\b(date|dated)\b"#, options: [.regularExpression, .caseInsensitive]) != nil
    }

    /// "06/10/2026" like the web's Today button (dd/mm/yyyy).
    public static func today(_ date: Date = .now) -> String {
        let c = Calendar.current.dateComponents([.day, .month, .year], from: date)
        return String(format: "%02d/%02d/%04d", c.day ?? 1, c.month ?? 1, c.year ?? 2000)
    }
}

extension OdysseusClient {
    public func pdfPages(docID: String) async throws -> PDFPages {
        try await getJSON("api/document/\(docID)/render-pages")
    }

    /// One page as PNG at the server's render scale.
    public func pdfPagePNG(docID: String, page: Int) async throws -> Data {
        try await data("api/document/\(docID)/page/\(page).png")
    }

    /// The source PDF as uploaded (`GET /api/upload/{id}`), for PDFKit to render locally.
    public func uploadedFile(id: String) async throws -> Data {
        try await data("api/upload/\(id)")
    }

    /// The PDF filled with the markdown's values and annotations (no field signatures).
    public func renderFilledPDF(docID: String) async throws -> Data {
        try await data("api/document/\(docID)/render-pdf", query: ["t": String(Int(Date().timeIntervalSince1970))])
    }

    public func pdfExportPreview(docID: String) async throws -> PDFExportPreview {
        try await sendJSON("api/document/\(docID)/export-pdf/preview", body: [String: String]())
    }

    /// Re-run text extraction (OCR for scanned pages); the doc gains a new version.
    public func extractPDFText(docID: String) async throws -> PDFExtractResult {
        try await sendJSON("api/document/\(docID)/extract-pdf-text", body: [String: String]())
    }

    public func prepareSignedReply(docID: String) async throws -> PDFSignedReply {
        try await sendJSON("api/document/\(docID)/prepare-signed-reply", body: [String: String]())
    }

    /// The vision model proposes freeform annotations for an instruction.
    public func aiFillAnnotations(docID: String, instruction: String) async throws -> [PDFMarkup.Annotation] {
        struct Reply: Decodable {
            struct A: Decodable { var page: Int?; var x, y, w, h: Double?; var value: String? }
            var annotations: [A]
        }
        let r: Reply = try await sendJSON("api/document/\(docID)/ai-fill-annotations", body: ["instruction": instruction])
        return r.annotations.map { a in
            let x = min(100, max(0, a.x ?? 0)), y = min(100, max(0, a.y ?? 0))
            return PDFMarkup.Annotation(page: max(1, a.page ?? 1), x: x, y: y,
                                        w: min(100, max(0.5, a.w ?? 22)), h: min(100, max(0.3, a.h ?? 3.5)),
                                        value: a.value ?? "")
        }
    }
}
