import Foundation
import OdysseusKit

// Pure list logic copied from static/js/memory.js and static/js/skills.js, kept
// free of SwiftUI so BrainTests can pin it down.

enum MemorySort: String, CaseIterable, Identifiable {
    case newest, oldest, alpha, uses
    var id: String { rawValue }
    var title: String { ["newest": "Newest", "oldest": "Oldest", "alpha": "A-Z", "uses": "Most used"][rawValue]! }
    var symbol: String {
        switch self {
        case .newest: "clock"
        case .oldest: "clock.arrow.circlepath"
        case .alpha: "textformat.abc"
        case .uses: "flame"
        }
    }
}

enum SkillSort: String, CaseIterable, Identifiable {
    case confidence, uses, alpha, recent
    var id: String { rawValue }
    var title: String { ["confidence": "Confidence", "uses": "Most used", "alpha": "A-Z", "recent": "Recent"][rawValue]! }
}

/// The Filter half of the web's skills dropdown.
enum SkillFilter: Hashable {
    case all, drafts, published
    case maxConfidence(Int)   // "Confidence ≤ X%"

    static let options: [SkillFilter] = [.all, .drafts, .published] + [95, 90, 85, 80, 75, 70].map { .maxConfidence($0) }

    var title: String {
        switch self {
        case .all: "All skills"
        case .drafts: "Drafts only"
        case .published: "Published only"
        case let .maxConfidence(p): "Confidence ≤ \(p)%"
        }
    }
}

/// A duplicate cluster a skill belongs to (skills.js `_duplicateMeta`).
struct DuplicateInfo: Equatable {
    var group: Int
    var keep: Bool
    var keepName: String
    var names: [String]
}

enum Brain {
    // MARK: Memories

    /// memory.js `getFilteredMemories`: substring search, category, sort, pinned first.
    static func filter(_ memories: [Memory], search: String, category: String, sort: MemorySort) -> [Memory] {
        let q = search.trimmingCharacters(in: .whitespaces).lowercased()
        var out = memories.filter { m in
            (q.isEmpty || m.text.lowercased().contains(q)) && (category == "all" || (m.category ?? "fact") == category)
        }
        let t = { (m: Memory) in m.timestamp ?? 0 }
        out = out.enumerated().sorted { a, b in
            let (x, y) = (a.element, b.element)
            if (x.pinned ?? false) != (y.pinned ?? false) { return x.pinned ?? false }
            switch sort {
            case .newest: if t(x) != t(y) { return t(x) > t(y) }
            case .oldest: if t(x) != t(y) { return t(x) < t(y) }
            case .alpha:
                let c = x.text.localizedStandardCompare(y.text)
                if c != .orderedSame { return c == .orderedAscending }
            case .uses:
                if (x.uses ?? 0) != (y.uses ?? 0) { return (x.uses ?? 0) > (y.uses ?? 0) }
                if t(x) != t(y) { return t(x) > t(y) }
            }
            return a.offset < b.offset
        }.map(\.element)
        return out
    }

    /// Categories present in the store, for the filter chips ("all" first).
    static func categories(in memories: [Memory]) -> [String] {
        memories.isEmpty ? [] : ["all"] + Set(memories.map { $0.category ?? "fact" }).sorted()
    }

    /// memory.js `relativeTime`.
    static func relativeTime(_ timestamp: Double, now: Double = Date().timeIntervalSince1970) -> String {
        let d = Int(now - timestamp)
        switch d {
        case ..<60: return "just now"
        case ..<3600: return "\(d / 60)m ago"
        case ..<86400: return "\(d / 3600)h ago"
        case ..<604_800: return "\(d / 86400)d ago"
        case ..<2_592_000: return "\(d / 604_800)w ago"
        case ..<31_536_000: return "\(d / 2_592_000)mo ago"
        default: return "\(d / 31_536_000)y ago"
        }
    }

    // MARK: Skills

    static func confidencePercent(_ s: Skill) -> Int { Int(((s.confidence ?? 0) * 100).rounded()) }

    /// skills.js `_getFilteredSkills` (+ `_matches`, `_sortSkills`).
    static func filter(_ skills: [Skill], search: String, sort: SkillSort, filter: SkillFilter) -> [Skill] {
        let q = search.lowercased()
        let list = skills.filter { s in
            let matches = q.isEmpty || [s.name, s.description ?? "", s.whenToUse ?? "", s.category ?? ""]
                .contains { $0.lowercased().contains(q) } || (s.tags ?? []).contains { $0.lowercased().contains(q) }
            guard matches else { return false }
            switch filter {
            case .all: return true
            case .drafts: return !s.isPublished
            case .published: return s.isPublished
            case let .maxConfidence(p): return confidencePercent(s) <= p
            }
        }
        let byName = { (a: Skill, b: Skill) in a.name.localizedStandardCompare(b.name) == .orderedAscending }
        return list.sorted { a, b in
            switch sort {
            case .confidence: (a.confidence ?? 0) != (b.confidence ?? 0) ? (a.confidence ?? 0) > (b.confidence ?? 0) : byName(a, b)
            case .uses: (a.uses ?? 0) != (b.uses ?? 0) ? (a.uses ?? 0) > (b.uses ?? 0) : byName(a, b)
            // The web sorts by updated_at/created_at, which the API never sends; `created` is ISO-8601.
            case .recent: (a.created ?? "") != (b.created ?? "") ? (a.created ?? "") > (b.created ?? "") : byName(a, b)
            case .alpha: byName(a, b)
            }
        }
    }

    private static let stopWords: Set<String> = ["the", "and", "with", "for", "from", "using"]

    static func tokens(_ s: Skill) -> Set<String> {
        let raw = ([s.name, s.description ?? "", s.whenToUse ?? ""] + (s.tags ?? [])).joined(separator: " ").lowercased()
        let stripped = raw.replacing(/-\d+\b/, with: "")
        return Set(stripped.split { !($0.isASCII && ($0.isLetter || $0.isNumber)) }.map(String.init)
            .filter { $0.count > 2 && !stopWords.contains($0) })
    }

    static func similarity(_ a: Skill, _ b: Skill) -> Double {
        let (x, y) = (tokens(a), tokens(b))
        guard !x.isEmpty, !y.isEmpty else { return 0 }
        let inter = x.intersection(y).count
        return Double(inter) / Double(x.count + y.count - inter)
    }

    static func baseName(_ name: String) -> String { name.replacing(/-\d+$/, with: "") }

    private static func keeperScore(_ s: Skill) -> Double {
        (s.isPublished ? 100_000 : 0) + Double((s.uses ?? 0) * 100) + Double(confidencePercent(s))
            + (s.auditByTeacher == true ? -5 : 0) - Double(s.name.count) / 1000
    }

    /// skills.js `_duplicateMeta`: same base name or token Jaccard ≥ 0.38 joins a group.
    static func duplicates(_ list: [Skill]) -> [String: DuplicateInfo] {
        var parent = Dictionary(list.map { ($0.name, $0.name) }, uniquingKeysWith: { a, _ in a })
        func find(_ x: String) -> String {
            var p = parent[x] ?? x
            while p != parent[p] ?? p { p = parent[p] ?? p }
            return p
        }
        for i in list.indices {
            for j in list.indices where j > i {
                let (a, b) = (list[i], list[j])
                if baseName(a.name) == baseName(b.name) || similarity(a, b) >= 0.38 {
                    let (pa, pb) = (find(a.name), find(b.name))
                    if pa != pb { parent[pb] = pa }
                }
            }
        }
        var groups: [String: [Skill]] = [:]
        var order: [String] = []
        for s in list {
            let root = find(s.name)
            if groups[root] == nil { order.append(root) }
            groups[root, default: []].append(s)
        }
        var meta: [String: DuplicateInfo] = [:]
        var idx = 1
        for root in order {
            guard let group = groups[root], group.count > 1 else { continue }
            let sorted = group.sorted { keeperScore($0) > keeperScore($1) }
            let keep = sorted[0].name
            for s in sorted {
                meta[s.name] = DuplicateInfo(group: idx, keep: s.name == keep, keepName: keep, names: sorted.map(\.name))
            }
            idx += 1
        }
        return meta
    }

    enum Necessity: String { case duplicate, trivial, irrelevant }

    /// skills.js `_necessityKind`.
    static func necessity(_ s: Skill, duplicate: DuplicateInfo?) -> Necessity? {
        if duplicate != nil { return .duplicate }
        guard let nec = s.necessity, nec.necessary == false else { return nil }
        let reason = (nec.reason ?? "").lowercased()
        if !(nec.redundantWith ?? []).filter({ !$0.isEmpty }).isEmpty
            || reason.contains(/duplicat|redundan|overlap|same skill|same procedure/) { return .duplicate }
        if reason.contains(/trivial|generic|capable assistant|without a saved|not need|unnecessary/) { return .trivial }
        return .irrelevant
    }

    /// skills.js `_selectedNonPassingSkills`. Unlike the web, the recommended
    /// keeper of a duplicate group is not counted as a duplicate here, so
    /// "Delete non passing" can't wipe out every copy of a skill.
    static func nonPassing(_ skills: [Skill], selected: Set<String>, threshold: Double,
                           duplicates: [String: DuplicateInfo]) -> [Skill] {
        skills.filter { s in
            guard selected.contains(s.name) else { return false }
            let dup = duplicates[s.name].flatMap { $0.keep ? nil : $0 }
            if necessity(s, duplicate: dup) != nil { return true }
            if s.auditVerdict != "pass" { return true }
            return (s.confidence ?? 0) < threshold
        }
    }

    /// The Add Skill "How" box: one step per line, list markers stripped.
    static func procedure(from text: String) -> [String] {
        text.split(separator: "\n").map { $0.replacing(/^\s*(?:[-*]|\d+[.)])\s+/, with: "").trimmingCharacters(in: .whitespaces) }
            .filter { !$0.isEmpty }
    }

    static func tags(from text: String) -> [String] {
        text.split(separator: ",").map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty }
    }
}
