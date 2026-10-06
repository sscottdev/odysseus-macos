import OdysseusKit
import SwiftUI

/// Conversation search (web: the Ctrl+K palette, static/js/search-chat.js +
/// #search-overlay in index.html + .search-* in style.css). Type to search every
/// chat transcript; hits are grouped by chat with the match highlighted.
/// ↑↓ move the selection, Return opens the chat, ⌘K focuses the field.
struct SearchView: View {
    @Environment(ThemeStore.self) private var theme
    let model: AppModel

    enum RoleFilter: String, CaseIterable { case all = "All", user = "You", assistant = "AI" }

    @State private var query = ""
    @State private var hits: [MessageSearchHit] = []
    @State private var searched = ""
    @State private var error: String?
    @State private var role = RoleFilter.all
    @State private var limit = 20
    @State private var selected: Int?
    @FocusState private var focused: Bool

    /// Hits after the role filter, in display order (grouped by chat, first-seen order).
    private var visible: [MessageSearchHit] {
        let filtered = hits.filter { role == .all || ($0.role == "user") == (role == .user) }
        var order: [String] = []
        var groups: [String: [MessageSearchHit]] = [:]
        for h in filtered {
            if groups[h.sessionId] == nil { order.append(h.sessionId) }
            groups[h.sessionId, default: []].append(h)
        }
        return order.flatMap { groups[$0]! }
    }

    var body: some View {
        let p = theme.palette
        let rows = visible
        FeatureScreen(Feature.search.title, symbol: Feature.search.symbol) {
            // ⌘K is the web's search shortcut (keyboard-shortcuts.js default `ctrl+k`).
            Button("Focus search") { focused = true }
                .keyboardShortcut("k")
                .opacity(0).frame(width: 0, height: 0)
                .accessibilityHidden(true)
        } content: {
            VStack(spacing: 0) {
                VStack(spacing: 0) {
                    HStack(spacing: 10) {
                        Image(systemName: "magnifyingglass").foregroundStyle(p.muted)
                        TextField("Search conversations...", text: $query)
                            .textFieldStyle(.plain)
                            .font(.ody(16))
                            .focused($focused)
                            .onKeyPress(.downArrow) { move(1, count: rows.count); return .handled }
                            .onKeyPress(.upArrow) { move(-1, count: rows.count); return .handled }
                            .onSubmit { if let i = selected, rows.indices.contains(i) { open(rows[i]) } }
                        if !query.isEmpty {
                            OdyIconButton(symbol: "xmark.circle.fill", label: "Clear search") { query = ""; focused = true }
                        }
                    }
                    .frame(height: 26)
                    .padding(.horizontal, 16).padding(.vertical, 12)
                    Rectangle().fill(p.border).frame(height: 1)
                    filters.padding(.horizontal, 12).padding(.vertical, 8)
                    Rectangle().fill(p.tint(8)).frame(height: 1)
                    results(rows)
                }
                .background(p.bg, in: .rect(cornerRadius: 12))
                .overlay(RoundedRectangle(cornerRadius: 12).stroke(p.border))
                .frame(maxWidth: 640)
                .padding(20)
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
        }
        .onAppear { focused = true }
        .task(id: "\(query)|\(limit)") { await search() }
        .onChange(of: role) { selected = nil }
    }

    private var filters: some View {
        let p = theme.palette
        return HStack(spacing: 6) {
            ForEach(RoleFilter.allCases, id: \.self) { r in
                Button { role = r } label: {
                    Text(r.rawValue).font(.ody(11, .semibold))
                        .padding(.horizontal, 10).padding(.vertical, 4)
                        .foregroundStyle(role == r ? p.accent : p.fg.opacity(0.7))
                        .background(role == r ? p.accent.opacity(0.15) : p.tint(5), in: .capsule)
                }
                .buttonStyle(.plain)
            }
            Spacer()
            Picker("Results", selection: $limit) {
                ForEach([20, 50, 100], id: \.self) { Text("\($0) results").tag($0) }
            }
            .labelsHidden().pickerStyle(.menu).font(.ody(11)).fixedSize()
        }
    }

    @ViewBuilder
    private func results(_ rows: [MessageSearchHit]) -> some View {
        let p = theme.palette
        if let error {
            EmptyState(symbol: "exclamationmark.triangle", title: "Search failed", detail: error).frame(height: 160)
        } else if rows.isEmpty {
            Group {
                if searched.isEmpty {
                    EmptyState(symbol: "magnifyingglass", title: "Search every conversation",
                               detail: "↑↓ to move, Return to open")
                } else {
                    Text("No results found").font(.ody(13)).foregroundStyle(p.fg.opacity(0.35)).padding(24)
                }
            }
            .frame(maxWidth: .infinity, minHeight: 160)
        } else {
            ScrollViewReader { proxy in
                ScrollView {
                    LazyVStack(alignment: .leading, spacing: 0) {
                        ForEach(Array(rows.enumerated()), id: \.element.id) { i, hit in
                            if i == 0 || rows[i - 1].sessionId != hit.sessionId {
                                SectionHeader(hit.sessionName.isEmpty ? "Untitled" : hit.sessionName)
                                    .padding(.horizontal, 12).padding(.top, 10).padding(.bottom, 4)
                            }
                            row(hit, selected: selected == i).id(i)
                        }
                    }
                    .padding(4)
                }
                .onChange(of: selected) { _, i in if let i { proxy.scrollTo(i) } }
            }
        }
    }

    private func row(_ hit: MessageSearchHit, selected: Bool) -> some View {
        let p = theme.palette
        return Button { open(hit) } label: {
            HStack(alignment: .firstTextBaseline, spacing: 8) {
                Text(hit.role == "user" ? "You" : "AI")
                    .font(.ody(10, .semibold)).foregroundStyle(p.muted).frame(minWidth: 24, alignment: .leading)
                Text(Self.highlight(hit.contentSnippet.replacing(/\s+/, with: " "), searched, p))
                    .font(.ody(12)).lineLimit(1).truncationMode(.tail)
                    .frame(maxWidth: .infinity, alignment: .leading)
                Text(Self.relative(hit.date)).font(.ody(10)).foregroundStyle(p.fg.opacity(0.35))
            }
            .padding(.horizontal, 12).padding(.vertical, 8)
            .background(selected ? p.accent.opacity(0.1) : .clear, in: .rect(cornerRadius: 6))
            .contentShape(.rect)
        }
        .buttonStyle(.plain)
        .onHover { if $0 { self.selected = visible.firstIndex { $0.id == hit.id } } }
        .help(context(hit))
    }

    // MARK: Behaviour

    private func search() async {
        let q = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !q.isEmpty else { hits = []; searched = ""; error = nil; selected = nil; return }
        try? await Task.sleep(for: .milliseconds(300))  // the web's debounce
        guard !Task.isCancelled else { return }
        do {
            let found = try await model.client.searchMessages(q, limit: limit)
            guard !Task.isCancelled else { return }
            hits = found; searched = q; error = nil; selected = nil
        } catch {
            if !Task.isCancelled { self.error = AppModel.describe(error) }
        }
    }

    private func move(_ delta: Int, count: Int) {
        guard count > 0 else { return }
        selected = min(max((selected ?? -1) + delta, 0), count - 1)
    }

    private func open(_ hit: MessageSearchHit) {
        Task { await model.open(hit.sessionId) }
    }

    /// Surrounding turns, shown as the row's tooltip.
    private func context(_ hit: MessageSearchHit) -> String {
        let around = (hit.contextBefore ?? []) + (hit.contextAfter ?? [])
        return around.map { "\($0.role == "user" ? "You" : "AI"): \($0.content.prefix(160))" }.joined(separator: "\n")
    }

    /// Every case-insensitive occurrence of `query` gets the web's `mark.search-highlight`:
    /// solid accent fill, bg-coloured bold text.
    static func highlight(_ text: String, _ query: String, _ p: Palette) -> AttributedString {
        var out = AttributedString(text)
        guard !query.isEmpty else { return out }
        var from = text.startIndex
        while let r = text.range(of: query, options: [.caseInsensitive, .diacriticInsensitive], range: from..<text.endIndex) {
            if let ar = Range(r, in: out) {
                out[ar].backgroundColor = p.accent
                out[ar].foregroundColor = p.bg
                out[ar].font = .ody(12, .semibold)
            }
            from = r.upperBound
        }
        return out
    }

    /// search-chat.js formatTimestamp: time today, weekday+time this week, else the date.
    static func relative(_ date: Date?, now: Date = .now) -> String {
        guard let date else { return "" }
        let age = now.timeIntervalSince(date)
        if age < 86_400 { return date.formatted(date: .omitted, time: .shortened) }
        if age < 604_800 { return date.formatted(.dateTime.weekday(.abbreviated).hour().minute()) }
        return date.formatted(.dateTime.month(.abbreviated).day().year())
    }
}
