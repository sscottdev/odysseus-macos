import AppKit
import OdysseusKit
import SwiftUI

/// One model column in Compare: the endpoint and model it streams from.
struct CompareSlot: Hashable, Identifiable {
    var id = UUID()
    var endpointID: String
    var model: String
    /// Search mode: the web-search provider id; `endpointID`/`model` are then the
    /// optional analysis model (empty = results only).
    var provider = ""

    /// Slot label: letters (A, B, …) like the web's parallel mode.
    static func letter(_ i: Int) -> String { String(Character(UnicodeScalar(UInt8(65 + i)))) }

    /// Names to record and reveal (web models.js `_modelDisplayNames`): the short model
    /// name, plus the endpoint when the same name is selected from two providers.
    static func displayNames(_ slots: [CompareSlot], candidates: [CompareCandidate]) -> [String] {
        let found = slots.map { s in candidates.first { $0.endpointID == s.endpointID && $0.model == s.model } }
        let short = zip(slots, found).map { s, c in c?.name ?? CompareCandidate.shortName(s.model) }
        return zip(short, found).map { name, c in
            if short.filter({ $0 == name }).count > 1, let ep = c?.endpointName, !ep.isEmpty { return "\(name) (\(ep))" }
            return name
        }
    }
}

/// A chat model offered by one endpoint (web models.js `fetchModels` entries).
struct CompareCandidate: Hashable, Identifiable {
    var endpointID: String
    var endpointName: String
    var model: String
    var name: String

    var id: String { endpointID + "\u{1}" + model }
    var label: String { endpointName.isEmpty ? name : "\(name) (\(endpointName))" }
    var slot: CompareSlot { CompareSlot(endpointID: endpointID, model: model) }

    static func shortName(_ model: String) -> String { model.split(separator: "/").last.map(String.init) ?? model }

    /// Chat models from /api/models: curated `models` first, then `models_extra`.
    static func list(_ endpoints: [ModelEndpoint]) -> [CompareCandidate] {
        endpoints.flatMap { ep in
            let ids = ep.models + (ep.modelsExtra ?? [])
            return ids.enumerated().map { i, id in
                CompareCandidate(endpointID: ep.endpointId, endpointName: ep.endpointName ?? "", model: id,
                                 name: shortName(i < ep.models.count ? ep.modelsDisplay?[safe: i] ?? id : id))
            }
        }
        .filter { CompareModelKind(modelID: $0.model) == .chat }
    }

    /// Saved `[endpointID, model]` pairs matched against what's available now (exact, then by
    /// model id); unknown ones dropped, padded to two slots with the first models.
    static func restore(_ saved: [[String]], from list: [CompareCandidate]) -> [CompareSlot] {
        guard !list.isEmpty else { return [] }
        var slots = saved.prefix(8).compactMap { pair -> CompareSlot? in
            guard pair.count >= 2 else { return nil }
            var slot = (list.first { $0.endpointID == pair[0] && $0.model == pair[1] } ?? list.first { $0.model == pair[1] })?.slot
            slot?.provider = pair.count > 2 ? pair[2] : ""
            return slot
        }
        while slots.count < 2 { slots.append(list[min(slots.count, list.count - 1)].slot) }
        return slots
    }
}

/// Picks up to 8 models to compare (web compare/selector.js model rows, + Add Model, Shuffle).
struct CompareModelSelector: View {
    @Environment(ThemeStore.self) private var theme
    let model: AppModel
    @Binding var selection: [CompareSlot]
    var mode: CompareMode = .chat
    var providers: [SearchProvider] = []
    /// Tallest the rows get before they scroll.
    var maxRowsHeight: CGFloat = .infinity

    static let maxSlots = 8
    static let storageKey = "odysseus-compare-selections-chat"

    @State private var candidates: LoadState<[CompareCandidate]> = .loading
    @State private var shuffled = false
    @State private var showScoreboard = false
    @State private var contentHeight: CGFloat = 0

    var body: some View {
        Loadable(state: candidates, retry: { Task { await load() } }) { list in
            if list.isEmpty {
                EmptyState(symbol: "cpu", title: "No chat models available")
            } else {
                // Inset like every other screen's content (PARITY.md visual defect 1).
                // Content height when it fits, scrolling beyond that (no empty band below).
                ScrollView {
                    rows(list).padding(.horizontal, 20).padding(.vertical, 12)
                        .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { contentHeight = $0 }
                }
                .frame(height: contentHeight > 0 ? min(contentHeight, maxRowsHeight) : nil)
            }
        }
        .task { await load() }
        .onChange(of: selection) { _, slots in
            UserDefaults.standard.set(slots.map { [$0.endpointID, $0.model, $0.provider] }, forKey: Self.storageKey)
        }
        .sheet(isPresented: $showScoreboard) {
            CompareScoreboardSheet(model: model)
        }
    }

    private func load() async {
        let endpoints = (try? await model.client.models()) ?? model.endpoints
        let list = CompareCandidate.list(endpoints)
        if selection.isEmpty {
            let saved = UserDefaults.standard.array(forKey: Self.storageKey) as? [[String]] ?? []
            selection = CompareCandidate.restore(saved, from: list)
        }
        candidates = .loaded(list)
    }

    private func rows(_ list: [CompareCandidate]) -> some View {
        let p = theme.palette
        return VStack(alignment: .leading, spacing: 8) {
            ForEach(Array(selection.enumerated()), id: \.element.id) { i, slot in
                HStack(spacing: 8) {
                    Text(CompareSlot.letter(i))
                        .font(.ody(11, .semibold)).foregroundStyle(p.muted).frame(width: 14)
                    if shuffled {
                        Text("Hidden")
                            .font(.ody(12)).italic().foregroundStyle(p.muted)
                            .padding(.horizontal, 8).padding(.vertical, 6)
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .background(p.bg, in: .rect(cornerRadius: 6))
                            .overlay(RoundedRectangle(cornerRadius: 6).stroke(p.border))
                            .accessibilityLabel("Model \(CompareSlot.letter(i)) hidden by shuffle")
                    } else {
                        if mode == .search { providerMenu(slot) }
                        CompareModelPicker(candidates: list, slot: slot, letter: CompareSlot.letter(i),
                                           noneLabel: mode == .search ? "Results only (no analysis)" : nil) { c in
                            guard let j = selection.firstIndex(where: { $0.id == slot.id }) else { return }
                            selection[j].endpointID = c?.endpointID ?? ""
                            selection[j].model = c?.model ?? ""
                        }
                    }
                    if selection.count > 2 {
                        OdyIconButton(symbol: "xmark", label: "Remove model \(CompareSlot.letter(i))") {
                            withAnimation(Motion.fast) { selection.removeAll { $0.id == slot.id } }
                        }
                    }
                }
            }
            if selection.count < Self.maxSlots {
                Button { withAnimation(Motion.fast) { add(list) } } label: {
                    Text("+ Add Model")
                        .font(.ody(11)).foregroundStyle(p.fg.opacity(0.7))
                        .frame(maxWidth: .infinity).padding(.vertical, 6)
                        .overlay(RoundedRectangle(cornerRadius: 6).stroke(p.border, style: StrokeStyle(lineWidth: 1, dash: [4, 3])))
                        .contentShape(.rect)
                }
                .buttonStyle(.plain)
            }
            HStack(spacing: 8) {
                OdyButton(shuffled ? "Shuffle on" : "Shuffle", prominent: shuffled) { shuffle(list) }
                    .help("Shuffle — randomly pick models for each slot")
                Text("\(selection.count) of \(Self.maxSlots)").font(.ody(10)).foregroundStyle(p.muted)
                Spacer()
                OdyButton("Scoreboard") { showScoreboard = true }
            }
        }
    }

    /// Search mode: which web-search provider this pane queries (web selector.js:568-668).
    private func providerMenu(_ slot: CompareSlot) -> some View {
        let p = theme.palette
        let current = providers.first { $0.id == slot.provider }
        return Menu {
            ForEach(providers) { prov in
                Button(prov.label + (prov.available == false ? " (not configured)" : "")) {
                    if let j = selection.firstIndex(where: { $0.id == slot.id }) { selection[j].provider = prov.id }
                }
                .disabled(prov.available == false)
            }
        } label: {
            HStack(spacing: 6) {
                Image(systemName: "magnifyingglass").font(.system(size: 10)).foregroundStyle(p.muted)
                Text(current?.label ?? "Provider").lineLimit(1)
                Image(systemName: "chevron.down").font(.system(size: 9, weight: .semibold)).foregroundStyle(p.muted)
            }
            .font(.ody(12)).foregroundStyle(p.fg)
            .padding(.horizontal, 8).padding(.vertical, 6)
            .background(p.bg, in: .rect(cornerRadius: 6))
            .overlay(RoundedRectangle(cornerRadius: 6).stroke(p.border))
        }
        .menuStyle(.button).buttonStyle(.plain).menuIndicator(.hidden).fixedSize()
        .accessibilityLabel("Search provider")
    }

    /// New slot: the next model in the list, or a random unused one while shuffled.
    private func add(_ list: [CompareCandidate]) {
        guard selection.count < Self.maxSlots else { return }
        if shuffled {
            let used = Set(selection.map { $0.endpointID + "\u{1}" + $0.model })
            selection.append((list.filter { !used.contains($0.id) }.randomElement() ?? list.randomElement()!).slot)
        } else {
            selection.append(list[min(selection.count, list.count - 1)].slot)
        }
    }

    /// Web dice: random model per slot, names hidden until toggled off.
    private func shuffle(_ list: [CompareCandidate]) {
        if shuffled { shuffled = false; return }
        let pool = list.shuffled()
        for i in selection.indices {
            selection[i].endpointID = pool[i % pool.count].endpointID
            selection[i].model = pool[i % pool.count].model
        }
        shuffled = true
    }
}

/// Searchable, endpoint-grouped model picker for one slot (web `_buildSearchablePicker`).
struct CompareModelPicker: View {
    @Environment(ThemeStore.self) private var theme
    let candidates: [CompareCandidate]
    let slot: CompareSlot
    let letter: String
    /// Offers a "no model" row first (Search mode's results-only panes).
    var noneLabel: String? = nil
    let onSelect: (CompareCandidate?) -> Void

    @State private var open = false
    @State private var query = ""

    private var current: CompareCandidate? {
        candidates.first { $0.endpointID == slot.endpointID && $0.model == slot.model }
    }

    var body: some View {
        let p = theme.palette
        let label = current?.label ?? (slot.model.isEmpty ? noneLabel ?? "—" : CompareCandidate.shortName(slot.model))
        Button { query = ""; open = true } label: {
            HStack(spacing: 6) {
                Text(label).lineLimit(1).truncationMode(.middle)
                Spacer(minLength: 4)
                Image(systemName: "chevron.down").font(.system(size: 9, weight: .semibold)).foregroundStyle(p.muted)
            }
            .font(.ody(12)).foregroundStyle(p.fg)
            .padding(.horizontal, 8).padding(.vertical, 6)
            .background(p.bg, in: .rect(cornerRadius: 6))
            .overlay(RoundedRectangle(cornerRadius: 6).stroke(open ? p.accent.opacity(0.6) : p.border))
            .contentShape(.rect)
        }
        .buttonStyle(.plain)
        .accessibilityLabel("Model \(letter): \(label)")
        .popover(isPresented: $open, arrowEdge: .bottom) { list }
    }

    private var matches: [CompareCandidate] {
        let q = query.trimmingCharacters(in: .whitespaces).lowercased()
        return q.isEmpty ? candidates : candidates.filter { $0.label.lowercased().contains(q) || $0.model.lowercased().contains(q) }
    }

    /// Matches grouped by endpoint, in /api/models order.
    private var groups: [(name: String, items: [CompareCandidate])] {
        var out: [(id: String, name: String, items: [CompareCandidate])] = []
        for c in matches {
            if let i = out.firstIndex(where: { $0.id == c.endpointID }) { out[i].items.append(c) }
            else { out.append((c.endpointID, c.endpointName.isEmpty ? "Models" : c.endpointName, [c])) }
        }
        return out.map { ($0.name, $0.items) }
    }

    private var list: some View {
        let p = theme.palette
        return VStack(alignment: .leading, spacing: 8) {
            OdyField("Search models…", text: $query)
                .onSubmit { if let first = matches.first { pick(first) } }
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 2) {
                    if let noneLabel {
                        OdyRow(selected: slot.model.isEmpty, action: { onSelect(nil); open = false }) {
                            Text(noneLabel).font(.ody(12)).italic().foregroundStyle(p.muted)
                        }
                    }
                    if matches.isEmpty {
                        Text("No matches").font(.ody(11)).italic().foregroundStyle(p.muted).padding(8)
                    }
                    ForEach(groups, id: \.name) { group in
                        SectionHeader(group.name).padding(.horizontal, 10).padding(.top, 6)
                        ForEach(group.items) { c in
                            OdyRow(selected: c == current, action: { pick(c) }) {
                                Text(c.name).font(.ody(12)).foregroundStyle(p.fg).lineLimit(1)
                                Spacer(minLength: 0)
                                if c == current { Image(systemName: "checkmark").font(.system(size: 10)).foregroundStyle(p.accent) }
                            }
                        }
                    }
                }
            }
            .frame(maxHeight: 280)
        }
        .padding(10)
        .frame(width: 300)
        .background(p.panel)
    }

    private func pick(_ c: CompareCandidate) {
        onSelect(c)
        open = false
    }
}
