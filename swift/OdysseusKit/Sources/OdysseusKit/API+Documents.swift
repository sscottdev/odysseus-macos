import Foundation

// Documents beside the chat (static/js/document.js): a session's doc tabs, the
// doc_* events a chat stream carries, AI suggestions and the line-diff review.

/// One proposed edit from the agent's `suggest` action (src/agent_tools/document_tools.py:278).
public struct DocSuggestion: Codable, Sendable, Equatable, Identifiable {
    public var id: String
    public var find: String
    public var replace: String
    public var reason: String?

    public init(id: String, find: String, replace: String, reason: String? = nil) {
        self.id = id
        self.find = find
        self.replace = replace
        self.reason = reason
    }

    /// The changed middle once the common prefix and suffix are cut (document.js `_showInlineDiff`).
    public var inlineDiff: (prefix: String, removed: String, added: String, suffix: String) {
        let a = Array(find), b = Array(replace)
        var pre = 0
        while pre < a.count, pre < b.count, a[pre] == b[pre] { pre += 1 }
        var suf = 0
        while suf < a.count - pre, suf < b.count - pre, a[a.count - 1 - suf] == b[b.count - 1 - suf] { suf += 1 }
        return (String(a[..<pre]), String(a[pre..<(a.count - suf)]), String(b[pre..<(b.count - suf)]),
                String(a[(a.count - suf)...]))
    }
}

/// A document the server just saved (`doc_update`).
public struct DocUpdate: Sendable, Equatable {
    public var docID: String
    public var title: String
    public var language: String
    public var content: String
    public var version: Int?

    public init(docID: String, title: String = "", language: String = "", content: String, version: Int? = nil) {
        self.docID = docID
        self.title = title
        self.language = language
        self.content = content
        self.version = version
    }
}

/// The document events in a chat stream (static/js/chat.js:3745-3806).
public enum DocStreamEvent: Sendable, Equatable {
    /// The agent started writing (`doc_stream_open`). An empty title means it is
    /// rewriting the open document rather than creating one.
    case open(title: String, language: String)
    /// The whole text so far (`doc_stream_delta` carries full content, not a diff).
    case delta(String)
    /// Saved server-side: `doc_update`, or a create/update/edit_document `tool_output`
    /// carrying the doc (chat.js:3750, so a missed doc_update still opens the doc).
    case update(DocUpdate)
    case suggestions(docID: String?, [DocSuggestion])

    public init?(_ event: ChatEvent) {
        switch event {
        case let .toolOutput(t):
            guard ["create_document", "update_document", "edit_document"].contains(t.tool),
                  let id = t.raw["doc_id"]?.stringValue, !id.isEmpty else { return nil }
            self = .update(DocUpdate(docID: id, title: t.raw["document_title"]?.stringValue ?? "",
                                     language: t.raw["document_language"]?.stringValue ?? "",
                                     content: t.raw["document_content"]?.stringValue ?? "",
                                     version: t.raw["document_version"]?.intValue))
        case let .unknown(type, raw):
            switch type {
            case "doc_stream_open":
                self = .open(title: raw["title"]?.stringValue ?? "", language: raw["language"]?.stringValue ?? "")
            case "doc_stream_delta":
                self = .delta(raw["content"]?.stringValue ?? "")
            case "doc_update":
                guard let id = raw["doc_id"]?.stringValue, !id.isEmpty else { return nil }
                self = .update(DocUpdate(docID: id, title: raw["title"]?.stringValue ?? "",
                                         language: raw["language"]?.stringValue ?? "",
                                         content: raw["content"]?.stringValue ?? "", version: raw["version"]?.intValue))
            case "doc_suggestions":
                let list = (raw["suggestions"]?.arrayValue ?? []).compactMap { v -> DocSuggestion? in
                    guard let o = v.objectValue, let find = o["find"]?.stringValue else { return nil }
                    return DocSuggestion(id: o["id"]?.stringValue ?? UUID().uuidString, find: find,
                                         replace: o["replace"]?.stringValue ?? "", reason: o["reason"]?.stringValue)
                }
                self = .suggestions(docID: raw["doc_id"]?.stringValue, list)
            default: return nil
            }
        default: return nil
        }
    }
}

/// Line-level diff for reviewing an AI rewrite (document.js `_computeLineDiff`,
/// `_buildDiffChunks`, `exitDiffMode`).
public enum LineDiff {
    public enum Kind: Sendable, Equatable { case equal, insert, delete }

    public struct Entry: Sendable, Equatable {
        public var kind: Kind
        public var line: String
        /// Which change block this line belongs to (nil for unchanged lines).
        public var chunk: Int?
    }

    /// LCS over lines; the common head and tail are matched first so long docs with a
    /// small edit stay cheap.
    public static func entries(old: String, new: String) -> [Entry] {
        let a = old.components(separatedBy: "\n"), b = new.components(separatedBy: "\n")
        var head = 0
        while head < a.count, head < b.count, a[head] == b[head] { head += 1 }
        var tail = 0
        while tail < a.count - head, tail < b.count - head, a[a.count - 1 - tail] == b[b.count - 1 - tail] { tail += 1 }
        let am = Array(a[head..<(a.count - tail)]), bm = Array(b[head..<(b.count - tail)])
        let m = am.count, n = bm.count
        // ponytail: O(m·n) table like the web; fine for docs, a Myers diff if huge rewrites appear.
        var dp = [Int32](repeating: 0, count: (m + 1) * (n + 1))
        if m > 0, n > 0 {
            for i in 1...m {
                for j in 1...n {
                    dp[i * (n + 1) + j] = am[i - 1] == bm[j - 1] ? dp[(i - 1) * (n + 1) + j - 1] + 1
                        : max(dp[(i - 1) * (n + 1) + j], dp[i * (n + 1) + j - 1])
                }
            }
        }
        var mid: [Entry] = []
        var i = m, j = n
        while i > 0 || j > 0 {
            if i > 0, j > 0, am[i - 1] == bm[j - 1] {
                mid.append(Entry(kind: .equal, line: am[i - 1])); i -= 1; j -= 1
            } else if j > 0, i == 0 || dp[i * (n + 1) + j - 1] >= dp[(i - 1) * (n + 1) + j] {
                mid.append(Entry(kind: .insert, line: bm[j - 1])); j -= 1
            } else {
                mid.append(Entry(kind: .delete, line: am[i - 1])); i -= 1
            }
        }
        var out = a[..<head].map { Entry(kind: .equal, line: $0) } + mid.reversed()
            + a[(a.count - tail)...].map { Entry(kind: .equal, line: $0) }
        // Number the change blocks: a run of non-equal lines is one chunk.
        var chunk = -1, inChange = false
        for k in out.indices {
            if out[k].kind == .equal { inChange = false; continue }
            if !inChange { chunk += 1; inChange = true }
            out[k].chunk = chunk
        }
        return out
    }

    public static func chunkCount(_ entries: [Entry]) -> Int {
        (entries.compactMap(\.chunk).max() ?? -1) + 1
    }

    /// The text with each chunk's new lines when `accept(chunk)` is true, else its old lines.
    public static func merge(_ entries: [Entry], accept: (Int) -> Bool) -> String {
        entries.compactMap { e -> String? in
            switch e.kind {
            case .equal: e.line
            case .insert: accept(e.chunk ?? 0) ? e.line : nil
            case .delete: accept(e.chunk ?? 0) ? nil : e.line
            }
        }
        .joined(separator: "\n")
    }

    /// document.js handleDocUpdate: lines that differ position by position. Three or more
    /// opens the diff review; fewer just applies the edit.
    public static func changedLines(old: String, new: String) -> Int {
        let a = old.components(separatedBy: "\n"), b = new.components(separatedBy: "\n")
        return (0..<max(a.count, b.count)).filter { ($0 < a.count ? a[$0] : nil) != ($0 < b.count ? b[$0] : nil) }.count
    }

    public static let reviewThreshold = 3
}

extension OdysseusClient {
    /// `GET /api/documents/{session_id}`: the session's docs, newest first.
    public func sessionDocuments(sessionID: String) async throws -> [LibraryDocument] {
        try await getJSON("api/documents/\(sessionID)")
    }
}
