import OdysseusKit
import SwiftUI

/// Archived chats browser (sessions.js `openArchive`, `_arc*`): card grid with sort,
/// filter, model chips, select + bulk restore/delete, and load more.
struct ArchiveView: View {
    @Environment(ThemeStore.self) private var theme
    @Environment(\.dismiss) private var dismiss
    let model: AppModel
    @State private var items: [SessionSummary] = []
    @State private var total = 0
    @State private var error: String?
    @State private var search = ""
    @State private var sort = "recent"
    @State private var modelFilter = ""
    @State private var selecting = false
    @State private var selected: Set<String> = []

    private static let sorts = [("recent", "Recent"), ("oldest", "Oldest"), ("most-messages", "Most messages"), ("alpha", "A–Z")]

    var body: some View {
        let p = theme.palette
        FeatureScreen("Archive", symbol: "archivebox") {
            Text("\(total)").font(.ody(11)).foregroundStyle(p.muted)
            OdyIconButton(symbol: "xmark", label: "Close") { dismiss() }
        } content: {
            VStack(alignment: .leading, spacing: 10) {
                chips
                HStack(spacing: 6) {
                    Picker("Sort", selection: $sort) {
                        ForEach(Self.sorts, id: \.0) { Text($0.1).tag($0.0) }
                    }
                    .labelsHidden().fixedSize().font(.ody(11))
                    OdyField("Filter…", text: $search)
                    OdyButton(selecting ? "Done" : "Select") { selecting.toggle(); selected = [] }
                }
                if selecting { bulkBar }
                if let error {
                    EmptyState(symbol: "archivebox", title: "Couldn't load the archive", detail: error)
                } else if items.isEmpty {
                    EmptyState(symbol: "archivebox", title: "No archived chats")
                } else {
                    ScrollView {
                        LazyVGrid(columns: [GridItem(.adaptive(minimum: 200), spacing: 8)], spacing: 8) {
                            ForEach(items) { card($0) }
                        }
                        if items.count < total {
                            OdyButton("Load more") { Task { await load(append: true) } }.padding(.top, 8)
                        }
                    }
                }
            }
            .padding(16)
        }
        .frame(minWidth: 640, minHeight: 480)
        .background(p.bg)
        .task(id: "\(sort)|\(modelFilter)|\(search)") {
            if !search.isEmpty { try? await Task.sleep(for: .milliseconds(300)) }  // web debounce
            guard !Task.isCancelled else { return }
            await load(append: false)
        }
    }

    /// Model filter chips from what's loaded (web `_arcRenderChips`).
    @ViewBuilder private var chips: some View {
        let counts = Dictionary(grouping: items.compactMap(\.model), by: { $0 }).mapValues(\.count)
        if counts.count > 1 || !modelFilter.isEmpty {
            FlowLayout(spacing: 6) {
                chip("All", on: modelFilter.isEmpty) { modelFilter = "" }
                ForEach(counts.keys.sorted(), id: \.self) { m in
                    chip("\(m.split(separator: "/").last.map(String.init) ?? m) \(counts[m]!)", on: modelFilter == m) { modelFilter = m }
                }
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

    private var bulkBar: some View {
        let p = theme.palette
        return HStack(spacing: 8) {
            Button(selected.count == items.count ? "None" : "All") {
                selected = selected.count == items.count ? [] : Set(items.map(\.id))
            }
            .buttonStyle(.plain).font(.ody(11, .semibold)).foregroundStyle(p.accent)
            Text("\(selected.count) selected").font(.ody(10)).foregroundStyle(p.muted)
            Spacer()
            OdyButton("Restore") { Task { await restore(Array(selected)) } }.disabled(selected.isEmpty)
            OdyButton("Delete") { Task { await delete(Array(selected)) } }.disabled(selected.isEmpty)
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
                Text(s.name?.isEmpty == false ? s.name! : "Untitled").font(.ody(12, .semibold)).lineLimit(2)
                Spacer()
                Text(SessionsStore.relative(s.updatedAt)).font(.ody(10)).foregroundStyle(p.muted)
            }
            Text([s.model?.split(separator: "/").last.map(String.init), s.messageCount.map { "\($0) messages" }]
                .compactMap { $0 }.joined(separator: " · "))
                .font(.ody(10)).foregroundStyle(p.muted).lineLimit(1)
            if !selecting {
                HStack(spacing: 6) {
                    OdyButton("Open") { dismiss(); Task { await model.open(s.id) } }
                    OdyButton("Restore", prominent: true) { Task { await restore([s.id]) } }
                    Spacer()
                    OdyIconButton(symbol: "trash", label: "Delete \(s.name ?? "chat")") { Task { await delete([s.id]) } }
                }
            }
        }
        .overlay(RoundedRectangle(cornerRadius: 10).stroke(on ? p.accent : .clear))
        .contentShape(.rect)
        .onTapGesture { if selecting { selected.formSymmetricDifference([s.id]) } }
    }

    private func load(append: Bool) async {
        do {
            let page = try await model.client.archivedSessions(search: search, sort: sort, model: modelFilter,
                                                               offset: append ? items.count : 0)
            items = append ? items + page.sessions : page.sessions
            total = page.total
            error = nil
        } catch { self.error = AppModel.describe(error) }
    }

    private func restore(_ ids: [String]) async {
        for id in ids { try? await model.client.unarchiveSession(id: id) }
        Toast.show(ids.count == 1 ? "Chat restored" : "\(ids.count) chats restored", style: .success)
        selected = []
        await model.refreshSessions()
        await load(append: false)
    }

    private func delete(_ ids: [String]) async {
        guard confirm(ids.count == 1 ? "Delete this chat permanently?" : "Delete \(ids.count) chats permanently?",
                      detail: "This can't be undone.", button: "Delete", destructive: true) else { return }
        for id in ids { try? await model.client.deleteSession(id: id) }
        selected = []
        await load(append: false)
    }
}
