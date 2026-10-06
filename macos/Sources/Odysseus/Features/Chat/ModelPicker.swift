import OdysseusKit
import SwiftUI

/// The composer's model picker (static/js/modelPicker.js): search, favourites,
/// recents, per-endpoint groups once the catalog passes 12 models, offline
/// endpoints dimmed, refresh, and arrow-key navigation.
struct ModelPicker: View {
    @Environment(ThemeStore.self) private var theme
    let model: AppModel
    @State private var open = false

    var body: some View {
        Button { open.toggle() } label: {
            HStack(spacing: 4) {
                Text(model.model.map { ChatMessage.shortModel($0.name) } ?? "Select model").lineLimit(1)
                Image(systemName: "chevron.up").font(.system(size: 8, weight: .bold))
            }
            .font(.ody(11)).foregroundStyle(theme.palette.fg.opacity(0.85))
        }
        .buttonStyle(.plain).fixedSize()
        .help(model.model?.name ?? "")
        .accessibilityLabel("Model: \(model.model?.name ?? "none selected")")
        .popover(isPresented: $open, arrowEdge: .top) { ModelMenu(model: model) { open = false } }
    }
}

struct ModelRow: Identifiable, Equatable {
    var endpoint: ModelEndpoint
    var name: String
    var display: String
    var id: String { "\(endpoint.endpointId)::\(name)" }
    var offline: Bool { endpoint.offline == true }

    static func == (a: Self, b: Self) -> Bool { a.id == b.id }

    /// Flattened catalog: curated then extra models, sorted by display name
    /// (modelPicker.js `_getAllModels`, modelSort.js). Local endpoints dedupe by id.
    static func all(_ endpoints: [ModelEndpoint]) -> [ModelRow] {
        var seen = Set<String>()
        var rows: [ModelRow] = []
        for ep in endpoints {
            let names = ep.models + (ep.modelsExtra ?? [])
            let displays = (ep.modelsDisplay ?? []) + (ep.modelsExtra ?? [])
            for (i, name) in names.enumerated() {
                let key = ep.category == "local" ? name : "\(ep.endpointId)::\(name)"
                guard seen.insert(key).inserted else { continue }
                let d = displays[safe: i] ?? name
                rows.append(ModelRow(endpoint: ep, name: name, display: String(d.split(separator: "/").last ?? Substring(d))))
            }
        }
        return rows.sorted { $0.display.localizedStandardCompare($1.display) == .orderedAscending }
    }
}

struct ModelMenu: View {
    @Environment(ThemeStore.self) private var theme
    let model: AppModel
    let close: () -> Void
    @State private var query = ""
    @State private var active = 0
    @State private var refreshing = false
    @AppStorage("odysseus-model-favorites") private var favoritesRaw = ""
    @AppStorage("odysseus-model-collapsed") private var collapsedRaw = ""
    @FocusState private var searchFocused: Bool

    private var favorites: Set<String> { Set(favoritesRaw.split(separator: "\n").map(String.init)) }
    private var collapsed: Set<String> { Set(collapsedRaw.split(separator: "\n").map(String.init)) }

    /// Sections in display order; the flat visible list drives arrow keys.
    private var sections: [(title: String?, key: String?, rows: [ModelRow])] {
        let all = ModelRow.all(model.endpoints)
        let q = query.lowercased()
        if !q.isEmpty {
            let hits = all.filter {
                $0.name.lowercased().contains(q) || $0.display.lowercased().contains(q)
                    || ($0.endpoint.endpointName ?? "").lowercased().contains(q) || $0.endpoint.url.lowercased().contains(q)
            }
            return [(nil, nil, hits)]
        }
        var out: [(String?, String?, [ModelRow])] = []
        let favs = all.filter { favorites.contains($0.name) }
        if !favs.isEmpty { out.append(("Favorites", nil, favs)) }
        if all.count > 12 {
            let recentKeys = UserDefaults.standard.stringArray(forKey: "odysseus-model-recent") ?? []
            let recent = recentKeys.compactMap { k in all.first { $0.id == k } }.filter { !favorites.contains($0.name) }
            if !recent.isEmpty { out.append(("Recent", nil, Array(recent.prefix(5)))) }
            let groups = Dictionary(grouping: all) { $0.endpoint.endpointName ?? $0.endpoint.url }
            for name in groups.keys.sorted(by: { $0.localizedStandardCompare($1) == .orderedAscending }) {
                out.append((name, name, collapsed.contains(name) ? [] : groups[name]!))
            }
        } else {
            out.append((out.isEmpty ? nil : "All models", nil, all))
        }
        return out
    }

    var body: some View {
        let p = theme.palette
        let secs = sections
        let flat = secs.flatMap(\.rows)
        let offline = model.endpoints.filter { $0.offline == true }
        VStack(spacing: 0) {
            HStack(spacing: 6) {
                Image(systemName: "magnifyingglass").foregroundStyle(p.muted)
                TextField(flat.isEmpty && query.isEmpty ? "No models connected" : "Search models…", text: $query)
                    .textFieldStyle(.plain).font(.ody(12)).focused($searchFocused)
                    .onKeyPress(.downArrow) { active = min(active + 1, max(0, flat.count - 1)); return .handled }
                    .onKeyPress(.upArrow) { active = max(active - 1, 0); return .handled }
                    .onSubmit { if let r = flat[safe: active] ?? flat.first { choose(r) } }
                    .onChange(of: query) { active = 0 }
                if refreshing { ProgressView().controlSize(.mini) } else {
                    OdyIconButton(symbol: "arrow.clockwise", label: "Refresh models") {
                        refreshing = true
                        Task {
                            await model.refreshModels(force: true)
                            refreshing = false
                        }
                    }
                }
            }
            .padding(.horizontal, 10).padding(.vertical, 8)
            Rectangle().fill(p.tint(8)).frame(height: 1)
            ScrollViewReader { proxy in
                ScrollView {
                    LazyVStack(alignment: .leading, spacing: 0) {
                        if flat.isEmpty, !query.isEmpty {
                            Text("No matching models").font(.ody(11)).foregroundStyle(p.muted).padding(10)
                        }
                        ForEach(Array(secs.enumerated()), id: \.offset) { _, sec in
                            if let title = sec.title { header(title, key: sec.key) }
                            ForEach(sec.rows) { row in rowView(row, active: flat[safe: active] == row).id(row.id) }
                        }
                        ForEach(offline) { ep in
                            Text("\(ep.endpointName ?? ep.url) — endpoint offline")
                                .font(.ody(11)).foregroundStyle(p.muted).opacity(0.45)
                                .padding(.horizontal, 10).padding(.vertical, 5)
                                .help("Server appears offline. Relaunch it, then refresh.")
                        }
                    }
                    .padding(.vertical, 4)
                }
                .onChange(of: active) { proxy.scrollTo(flat[safe: active]?.id) }
            }
            .frame(maxHeight: 380)
        }
        .frame(width: 320)
        .onAppear {
            searchFocused = true
            Task { await model.refreshModels(force: false) }
        }
    }

    private func header(_ title: String, key: String?) -> some View {
        let p = theme.palette
        return Button {
            guard let key else { return }
            var c = collapsed
            if c.contains(key) { c.remove(key) } else { c.insert(key) }
            collapsedRaw = c.joined(separator: "\n")
        } label: {
            HStack(spacing: 4) {
                if let key { Image(systemName: "chevron.right").rotationEffect(.degrees(collapsed.contains(key) ? 0 : 90)) }
                Text(title.uppercased()).tracking(0.5)
            }
            .font(.ody(10, .semibold)).foregroundStyle(p.muted)
            .padding(.horizontal, 10).padding(.top, 8).padding(.bottom, 3)
        }
        .buttonStyle(.plain)
    }

    private func rowView(_ row: ModelRow, active: Bool) -> some View {
        let p = theme.palette
        let selected = model.model?.endpoint.endpointId == row.endpoint.endpointId && model.model?.name == row.name
        let fav = favorites.contains(row.name)
        return HStack(spacing: 6) {
            Button { choose(row) } label: {
                HStack(spacing: 6) {
                    Text(row.display).font(.ody(12, selected ? .semibold : .regular)).lineLimit(1)
                        .foregroundStyle(selected ? p.accent : p.fg)
                    if let ep = row.endpoint.endpointName, !row.display.contains(ep) {
                        Text(ep).font(.ody(10)).foregroundStyle(p.muted).lineLimit(1)
                    }
                    Spacer(minLength: 0)
                }
                .contentShape(.rect)
            }
            .buttonStyle(.plain)
            .help(row.name)
            Button {
                var f = favorites
                if fav { f.remove(row.name) } else { f.insert(row.name) }
                favoritesRaw = f.joined(separator: "\n")
            } label: { Text("●").font(.system(size: 8)).foregroundStyle(fav ? p.accent : p.tint(20)) }
                .buttonStyle(.plain).accessibilityLabel(fav ? "Unfavorite \(row.display)" : "Favorite \(row.display)")
        }
        .padding(.horizontal, 10).padding(.vertical, 5)
        .background(active ? p.accent.opacity(0.12) : .clear)
        .opacity(row.offline ? 0.45 : 1)
    }

    private func choose(_ row: ModelRow) {
        close()
        Task { await model.pick(row.endpoint, row.name) }
    }
}
