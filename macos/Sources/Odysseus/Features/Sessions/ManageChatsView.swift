import OdysseusKit
import SwiftUI

/// Manage Chats (the sidebar's "Manage Chats (Library)" button → documentLibrary.js Chats
/// panel 1617-2291): every chat as a card with sort, search, folder chips, a preview,
/// select + bulk archive/delete, and Tidy (AI), which files chats into folders.
struct ManageChatsView: View {
    @Environment(ThemeStore.self) private var theme
    @Environment(\.dismiss) private var dismiss
    let model: AppModel
    private var store: SessionsStore { .shared }
    @State private var search = ""
    @State private var sort = "recent"
    @State private var folder = ""
    @State private var selecting = false
    @State private var selected: Set<String> = []
    @State private var preview: [String: [HistoryMessage]] = [:]
    @State private var open: String?
    @State private var tidying = false
    @State private var confirmDelete: [String]?

    private static let sorts = [("recent", "Recent"), ("oldest", "Oldest"), ("most-messages", "Most messages"), ("alpha", "A–Z")]

    init(model: AppModel) { self.model = model }

    var body: some View {
        let p = theme.palette
        let items = Self.filter(model.sessions.filter { $0.folder != "Assistant" }, search: search, folder: folder, sort: sort)
        FeatureScreen("Chats", symbol: "bubble.left.and.bubble.right") {
            Text("\(model.sessions.count)").font(.ody(11)).foregroundStyle(p.muted)
            OdyButton(tidying ? "Tidying…" : "Tidy (AI)") { tidy() }
                .disabled(tidying)
                .help("Delete junk chats and file the rest into folders")
            OdyIconButton(symbol: "xmark", label: "Close") { dismiss() }
        } content: {
            VStack(alignment: .leading, spacing: 10) {
                chips
                HStack(spacing: 6) {
                    Picker("Sort", selection: $sort) {
                        ForEach(Self.sorts, id: \.0) { Text($0.1).tag($0.0) }
                    }
                    .labelsHidden().fixedSize().font(.ody(11))
                    OdyField("Search chats…", text: $search)
                    OdyButton(selecting ? "Cancel" : "Select") { selecting.toggle(); selected = [] }
                }
                if selecting { bulkBar(items) }
                if items.isEmpty {
                    EmptyState(symbol: "bubble.left.and.bubble.right", title: search.isEmpty ? "No chats" : "No matching chats")
                } else {
                    ScrollView {
                        LazyVGrid(columns: [GridItem(.adaptive(minimum: 220), spacing: 8, alignment: .top)], spacing: 8) {
                            ForEach(items) { card($0) }
                        }
                    }
                }
            }
            .padding(16)
        }
        .frame(minWidth: 680, minHeight: 500)
        .background(p.bg)
        .task { await model.refreshSessions() }
        .confirmationDialog("Delete \(confirmDelete?.count ?? 0) chat(s)? Favorites are skipped.",
                            isPresented: Binding(get: { confirmDelete != nil }, set: { if !$0 { confirmDelete = nil } })) {
            Button("Delete", role: .destructive) {
                if let ids = confirmDelete { Task { await store.delete(ids, model: model); selected.subtract(ids) } }
            }
        }
    }

    /// documentLibrary.js `_renderChatsGrid`: search name/model, folder chip, then sort.
    static func filter(_ sessions: [SessionSummary], search: String, folder: String, sort: String) -> [SessionSummary] {
        let q = search.lowercased()
        let hits = sessions.filter { s in
            (q.isEmpty || (s.name ?? "").lowercased().contains(q) || (s.model ?? "").lowercased().contains(q))
                && (folder.isEmpty || s.folder == folder)
        }
        let when: (SessionSummary) -> String = { SessionsStore.activity($0) ?? "" }
        switch sort {
        case "oldest": return hits.sorted { when($0) < when($1) }
        case "most-messages": return hits.sorted { ($0.messageCount ?? 0) > ($1.messageCount ?? 0) }
        case "alpha": return hits.sorted { ($0.name ?? "").localizedCaseInsensitiveCompare($1.name ?? "") == .orderedAscending }
        default: return hits.sorted { when($0) > when($1) }
        }
    }

    @ViewBuilder private var chips: some View {
        let counts = Dictionary(grouping: model.sessions.compactMap(\.folder).filter { !$0.isEmpty && $0 != "Assistant" }, by: { $0 })
            .mapValues(\.count)
        if !counts.isEmpty {
            FlowLayout(spacing: 6) {
                chip("All", on: folder.isEmpty) { folder = "" }
                ForEach(counts.keys.sorted(), id: \.self) { f in chip("\(f) \(counts[f]!)", on: folder == f) { folder = f } }
            }
        }
    }

    private func chip(_ title: String, on: Bool, action: @escaping () -> Void) -> some View {
        let p = theme.palette
        return Button(action: action) {
            Text(title).font(.ody(10)).padding(.horizontal, 8).padding(.vertical, 3)
                .background(on ? p.accent.opacity(0.15) : p.tint(6), in: .capsule)
                .overlay(Capsule().stroke(on ? p.accent.opacity(0.6) : p.border))
        }
        .buttonStyle(.plain)
    }

    private func bulkBar(_ items: [SessionSummary]) -> some View {
        let p = theme.palette
        let ids = Array(selected)
        return HStack(spacing: 8) {
            Button(selected.count == items.count ? "None" : "All") {
                selected = selected.count == items.count ? [] : Set(items.map(\.id))
            }
            .buttonStyle(.plain).font(.ody(11, .semibold)).foregroundStyle(p.accent)
            Text("\(selected.count) selected").font(.ody(10)).foregroundStyle(p.muted)
            Spacer()
            OdyButton("Archive") { Task { await store.archive(ids, model: model); selected = [] } }.disabled(ids.isEmpty)
            OdyButton("Delete") { confirmDelete = ids }.disabled(ids.isEmpty)
        }
    }

    private func card(_ s: SessionSummary) -> some View {
        let p = theme.palette
        let on = selected.contains(s.id)
        return OdyPanel(padding: 10) {
            HStack(alignment: .top) {
                if selecting {
                    Image(systemName: on ? "checkmark.circle.fill" : "circle").foregroundStyle(on ? p.accent : p.muted)
                }
                SessionRow.typeIcon(s, p)
                Text(SessionRow.displayName(s)).font(.ody(12, .semibold)).lineLimit(2)
                Spacer()
                Text(SessionsStore.relative(SessionsStore.activity(s))).font(.ody(10)).foregroundStyle(p.muted)
            }
            Text([s.model.map(shortModel), s.messageCount.map { "\($0) messages" }, s.folder.flatMap { $0.isEmpty ? nil : $0 }]
                .compactMap { $0 }.joined(separator: " · "))
                .font(.ody(10)).foregroundStyle(p.muted).lineLimit(1)
            if open == s.id && !selecting {
                VStack(alignment: .leading, spacing: 4) {
                    if let msgs = preview[s.id] {
                        if msgs.isEmpty { Text("No messages").font(.ody(10)).foregroundStyle(p.muted) }
                        ForEach(Array(msgs.prefix(4).enumerated()), id: \.offset) { _, m in
                            Text("\(m.role == "user" ? "You" : "AI"): \(m.text)").font(.ody(10)).lineLimit(3)
                                .foregroundStyle(p.fg.opacity(0.8))
                        }
                    } else {
                        ProgressView().controlSize(.small)
                    }
                    HStack(spacing: 6) {
                        OdyButton("Open", prominent: true) { dismiss(); Task { await model.open(s.id) } }
                        OdyButton("Copy") { Task { await store.copyTranscript(s.id, model: model) } }
                        Spacer()
                        OdyIconButton(symbol: "archivebox", label: "Archive chat") { Task { await store.archive([s.id], model: model) } }
                        OdyIconButton(symbol: "trash", label: "Delete chat") { confirmDelete = [s.id] }
                    }
                }
                .padding(.top, 4)
            }
        }
        .overlay(RoundedRectangle(cornerRadius: 10).stroke(on ? p.accent : .clear))
        .contentShape(.rect)
        .onTapGesture {
            if selecting { selected.formSymmetricDifference([s.id]); return }
            open = open == s.id ? nil : s.id
            if open == s.id, preview[s.id] == nil {
                Task { preview[s.id] = (try? await model.client.history(sessionID: s.id, limit: 4, offset: 0))?.history ?? [] }
            }
        }
        .contextMenu {
            Button("Open") { dismiss(); Task { await model.open(s.id) } }
            Button("Archive") { Task { await store.archive([s.id], model: model) } }
            Button("Delete", role: .destructive) { confirmDelete = [s.id] }
        }
    }

    /// POST /api/sessions/auto-sort (documentLibrary.js:2274).
    private func tidy() {
        tidying = true
        Task {
            defer { tidying = false }
            do {
                let r = try await model.client.autoSortSessions()
                let updated = r["updated"]?.intValue ?? 0
                let folders = r["folders"]?.arrayValue?.count ?? 0
                Toast.show(r["status"]?.stringValue == "ok" ? "Sorted \(updated) sessions into \(folders) folders"
                                                            : (r["message"]?.stringValue ?? "Nothing to tidy"), style: .success)
                await model.refreshSessions()
            } catch { Toast.show("Tidy failed: \(AppModel.describe(error))", style: .error) }
        }
    }
}
