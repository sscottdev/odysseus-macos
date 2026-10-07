import Foundation

// Document library + editor + import/export (routes/document/document_routes.py,
// routes/document_io_routes.py, routes/signature_routes.py; web:
// static/js/documentLibrary.js, static/js/document.js, static/js/signature.js).

/// A library row (`GET /api/documents/library`), or a full document
/// (`/api/document/{id}`) when `currentContent` is set.
public struct LibraryDocument: Decodable, Sendable, Identifiable, Hashable {
    public var id: String
    public var sessionId: String?
    public var sessionName: String?
    public var title: String?
    /// Library rows report "pdf" for PDF-backed docs; full docs carry the stored language.
    public var language: String?
    /// First 500 characters (library rows only).
    public var preview: String?
    public var currentContent: String?
    public var versionCount: Int?
    public var archived: Bool?
    public var createdAt: String?
    public var updatedAt: String?
    /// Set by `/api/documents/import` when a workbook became one doc per sheet.
    public var importedIds: [String]?
    /// Session tabs only show active docs (document.js loadSessionDocs).
    public var isActive: Bool?
    /// Set when the doc came from an email attachment; drives "Send signed reply".
    public var sourceEmailUid: String?
    public var sourceEmailFolder: String?
    public var sourceEmailAccountId: String?
    public var sourceEmailMessageId: String?

    public init(id: String, title: String? = nil, language: String? = nil, currentContent: String? = nil) {
        self.id = id
        self.title = title
        self.language = language
        self.currentContent = currentContent
    }

    public var displayTitle: String { (title?.isEmpty == false ? title : nil) ?? "Untitled" }
    /// "text" for NULL, like the library's language facet.
    public var displayLanguage: String { (language?.isEmpty == false ? language : nil) ?? "text" }
    public var updated: Date? { Self.parseDate(updatedAt) }

    /// PDF-backed docs keep a marker comment in their markdown (document.js `_isFormBackedDoc`).
    public static func isPDFBacked(_ content: String) -> Bool {
        content.range(of: #"<!--\s*pdf_(?:form_)?source\s+upload_id=""#, options: .regularExpression) != nil
    }

    /// Server timestamps are naive ISO with an optional "Z" and fractional seconds.
    public static func parseDate(_ s: String?) -> Date? {
        guard var s, !s.isEmpty else { return nil }
        if !s.hasSuffix("Z"), !s.contains("+") { s += "Z" }
        let f = ISO8601DateFormatter()
        f.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        if let d = f.date(from: s) { return d }
        f.formatOptions = [.withInternetDateTime]
        return f.date(from: s)
    }

    /// documentLibrary.js `libraryRelativeTime`.
    public static func relativeTime(_ date: Date?, now: Date = .now) -> String {
        guard let date else { return "" }
        let s = Int(now.timeIntervalSince(date))
        if s < 60 { return "just now" }
        let m = s / 60
        if m < 60 { return "\(m)m ago" }
        let h = m / 60
        if h < 24 { return "\(h)h ago" }
        let d = h / 24
        if d == 1 { return "yesterday" }
        if d < 14 { return "\(d)d ago" }
        if d / 7 < 8 { return "\(d / 7)w ago" }
        return date.formatted(date: .numeric, time: .omitted)
    }

    /// document.js `exportDocument` extMap.
    public static func fileExtension(language: String?) -> String {
        let map = ["javascript": "js", "python": "py", "html": "html", "css": "css", "markdown": "md",
                   "json": "json", "yaml": "yml", "bash": "sh", "sql": "sql", "rust": "rs", "go": "go",
                   "java": "java", "c": "c", "cpp": "cpp", "csharp": "cs", "typescript": "ts", "ruby": "rb",
                   "php": "php", "xml": "xml", "toml": "toml", "ini": "ini", "csv": "csv"]
        return map[language ?? ""] ?? "txt"
    }

    /// documentLibrary.js `libraryImportDocument` dedupe: "Plan" → "Plan (2)", "Plan (2)" → "Plan (3)".
    public static func copyTitle(_ title: String, existing: Set<String>) -> String {
        guard existing.contains(title) else { return title }
        let root = title.replacingOccurrences(of: #"\s*\(\d+\)$"#, with: "", options: .regularExpression)
        var n = 2
        while existing.contains("\(root) (\(n))") { n += 1 }
        return "\(root) (\(n))"
    }
}

public struct LibraryPage: Decodable, Sendable {
    public var documents: [LibraryDocument]
    public var total: Int
    /// Display language → count, for the filter chips.
    public var languages: [String: Int]
    public var sessionCount: Int?
}

public struct LibraryDocumentVersion: Decodable, Sendable, Identifiable, Hashable {
    public var id: String
    public var versionNumber: Int
    public var content: String?
    public var summary: String?
    /// "user" or "ai".
    public var source: String?
    public var createdAt: String?
}

public struct LibraryTidyResult: Decodable, Sendable {
    public var deleted: Int?
    public var fixedTitles: Int?
    public var message: String?
}

/// A saved signature (`/api/signatures`). `dataUrl` is `data:image/png;base64,…`.
public struct SavedSignature: Decodable, Sendable, Identifiable, Hashable {
    public var id: String
    public var name: String?
    public var dataUrl: String
    public var width: Int?
    public var height: Int?

    public var pngData: Data? {
        dataUrl.split(separator: ",", maxSplits: 1).last.flatMap { Data(base64Encoded: String($0)) }
    }
}

public enum LibrarySort: String, CaseIterable, Sendable {
    case recent, oldest, edits, alpha

    public var label: String {
        switch self {
        case .recent: "Recent"
        case .oldest: "Oldest"
        case .edits: "Most edits"
        case .alpha: "A–Z"
        }
    }
}

/// `GET /api/documents/{id}/export?format=`.
public enum DocumentExportFormat: String, CaseIterable, Sendable {
    case md, docx, pdf, xlsx

    public var label: String {
        switch self {
        case .md: "Markdown / source"
        case .docx: "Word (.docx)"
        case .pdf: "PDF (.pdf)"
        case .xlsx: "Excel (.xlsx)"
        }
    }

    /// File extension; `md` keeps the doc's own type (.py, .csv, …) like the web.
    public func fileExtension(language: String?) -> String {
        self == .md ? LibraryDocument.fileExtension(language: language) : rawValue
    }
}

extension OdysseusClient {
    // MARK: Library

    public func documentLibrary(search: String = "", language: String? = nil, sort: LibrarySort = .recent,
                                offset: Int = 0, limit: Int = 50, archived: Bool = false) async throws -> LibraryPage {
        var q = ["sort": sort.rawValue, "offset": String(offset), "limit": String(min(limit, 50))]
        let s = search.trimmingCharacters(in: .whitespaces)
        if !s.isEmpty { q["search"] = s }
        if let language { q["language"] = language }
        if archived { q["archived"] = "true" }
        return try await getJSON("api/documents/library", query: q)
    }

    public func document(id: String) async throws -> LibraryDocument {
        try await getJSON("api/document/\(id)")
    }

    /// `POST /api/document`. Session-less docs live in the library on their own.
    public func createDocument(title: String, language: String?, content: String,
                               sessionID: String? = nil) async throws -> LibraryDocument {
        struct Body: Encodable { var title: String; var language: String?; var content: String; var sessionId: String? }
        return try await sendJSON("api/document", body: Body(title: title, language: language, content: content,
                                                             sessionId: sessionID))
    }

    /// `PUT /api/document/{id}`: the server coalesces saves within 60s into one
    /// version unless `forceVersion` asks for a checkpoint.
    public func saveDocument(id: String, content: String, summary: String? = nil,
                             forceVersion: Bool = false) async throws -> LibraryDocument {
        struct Body: Encodable { var content: String; var summary: String?; var forceVersion: Bool }
        return try await sendJSON("api/document/\(id)", method: "PUT",
                                  body: Body(content: content, summary: summary, forceVersion: forceVersion))
    }

    /// `PATCH /api/document/{id}` (title / language only).
    public func patchDocument(id: String, title: String? = nil, language: String? = nil) async throws -> LibraryDocument {
        struct Body: Encodable { var title: String?; var language: String? }
        return try await sendJSON("api/document/\(id)", method: "PATCH", body: Body(title: title, language: language))
    }

    public func deleteDocument(id: String) async throws {
        try await call("api/document/\(id)", method: "DELETE")
    }

    public func archiveDocument(id: String, archived: Bool) async throws {
        _ = try await raw(request("api/document/\(id)/archive", method: "POST",
                                  query: [URLQueryItem(name: "archived", value: archived ? "true" : "false")]), check: true)
    }

    /// Regex tidy then AI tidy, like the library's Tidy button. The AI pass is optional.
    public func tidyDocuments() async throws -> (deleted: Int, fixed: Int, message: String?) {
        let first: LibraryTidyResult = try await sendJSON("api/documents/tidy", body: [String: String]())
        let ai: LibraryTidyResult? = try? await sendJSON("api/documents/ai-tidy", body: [String: String]())
        return ((first.deleted ?? 0) + (ai?.deleted ?? 0), first.fixedTitles ?? 0, ai?.message)
    }

    /// `POST /api/documents/export-zip` → zip bytes.
    public func exportDocumentsZip(ids: [String]) async throws -> Data {
        var req = request("api/documents/export-zip", method: "POST")
        req.setValue("application/json", forHTTPHeaderField: "Content-Type")
        req.httpBody = try JSONEncoder().encode(["ids": ids])
        return try await raw(req, check: true).0
    }

    // MARK: Versions

    public func documentVersions(id: String) async throws -> [LibraryDocumentVersion] {
        try await getJSON("api/document/\(id)/versions")
    }

    public func restoreDocumentVersion(id: String, number: Int) async throws -> LibraryDocument {
        try await sendJSON("api/document/\(id)/restore/\(number)", body: [String: String]())
    }

    // MARK: Import / export (routes/document_io_routes.py)

    /// Imports docx, xlsx, pdf, md, txt or code files as library documents.
    public func importDocument(file: URL, sessionID: String? = nil) async throws -> LibraryDocument {
        try await upload("api/documents/import", files: [(field: "file", url: file)],
                         fields: sessionID.map { [("session_id", $0)] } ?? [])
    }

    public func exportDocument(id: String, format: DocumentExportFormat) async throws -> Data {
        try await data("api/documents/\(id)/export", query: ["format": format.rawValue])
    }

    /// The filled + signed original for PDF-backed docs (needs PyMuPDF server-side).
    public func exportFilledPDF(id: String) async throws -> Data {
        try await data("api/document/\(id)/export-pdf")
    }

    // MARK: Signatures

    public func signatures() async throws -> [SavedSignature] {
        struct Reply: Decodable { var signatures: [SavedSignature] }
        let r: Reply = try await getJSON("api/signatures")
        return r.signatures
    }

    public func saveSignature(png: Data, width: Int, height: Int, name: String = "Signature") async throws -> SavedSignature {
        struct Body: Encodable { var name: String; var data: String; var width: Int; var height: Int }
        return try await sendJSON("api/signatures", body: Body(
            name: name, data: "data:image/png;base64," + png.base64EncodedString(), width: width, height: height))
    }

    public func deleteSignature(id: String) async throws {
        try await call("api/signatures/\(id)", method: "DELETE")
    }
}
