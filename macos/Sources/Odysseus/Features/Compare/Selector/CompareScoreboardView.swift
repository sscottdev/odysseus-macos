import AppKit
import OdysseusKit
import SwiftUI

/// Compare mode tabs shared by the scoreboard and vote records (web scoreboard.js `modes`).
enum CompareVoteMode: String, CaseIterable, Identifiable {
    case chat, agent, search, research
    var id: String { rawValue }
    var title: String { rawValue.capitalized }
    var symbol: String {
        switch self {
        case .chat: "bubble.left"
        case .agent: "apple.terminal"
        case .search: "magnifyingglass"
        case .research: "plus.magnifyingglass"
        }
    }

    /// The backend doesn't store a vote's mode, so it's kept locally per record id.
    static let storageKey = "odysseus-compare-vote-modes"

    static func remember(_ mode: CompareVoteMode, for id: String) {
        var map = UserDefaults.standard.dictionary(forKey: storageKey) as? [String: String] ?? [:]
        map[id] = mode.rawValue
        UserDefaults.standard.set(map, forKey: storageKey)
    }

    /// The recorded mode, else the web's legacy guess: search-provider names mean Search.
    static func of(_ record: CompareRecord, modes: [String: String]) -> CompareVoteMode {
        if let m = modes[record.id].flatMap(CompareVoteMode.init(rawValue:)) { return m }
        let providers: Set = ["brave search", "duckduckgo", "google", "searxng", "bing", "tavily"]
        return record.models.contains { providers.contains($0.lowercased()) } ? .search : .chat
    }
}

/// The scoreboard as a sheet with a close button and Esc (web: the draggable modal).
struct CompareScoreboardSheet: View {
    @Environment(\.dismiss) private var dismiss
    let model: AppModel

    var body: some View {
        CompareScoreboardView(model: model)
            .overlay(alignment: .topTrailing) {
                OdyIconButton(symbol: "xmark", label: "Close scoreboard") { dismiss() }.padding(12)
            }
            .onExitCommand { dismiss() }
            .frame(width: 520, height: 460)
    }
}

/// Vote leaderboard per compare mode, read from GET /api/compare/history (web compare/scoreboard.js).
struct CompareScoreboardView: View {
    @Environment(ThemeStore.self) private var theme
    let model: AppModel

    @State private var records: LoadState<[CompareRecord]> = .loading
    @State private var mode: CompareVoteMode = .chat
    @State private var confirmClear = false
    @State private var clearError: String?

    var body: some View {
        let p = theme.palette
        VStack(alignment: .leading, spacing: 12) {
            HStack(spacing: 6) {
                Image(systemName: "square.grid.2x2").font(.system(size: 13, weight: .medium))
                Text("Scoreboard").font(.odySans(15, .semibold))
                Spacer()
            }
            .foregroundStyle(p.accent)
            tabs
            Loadable(state: records, retry: { Task { await load() } }) { all in
                let modes = UserDefaults.standard.dictionary(forKey: CompareVoteMode.storageKey) as? [String: String] ?? [:]
                let votes = all.filter { $0.winnerName != nil && CompareVoteMode.of($0, modes: modes) == mode }
                content(votes)
            }
        }
        .padding(16)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .background(p.bg)
        .task { await load() }
    }

    private var tabs: some View {
        let p = theme.palette
        return HStack(spacing: 4) {
            ForEach(CompareVoteMode.allCases) { m in
                Button { withAnimation(Motion.fast) { mode = m } } label: {
                    Label(m.title, systemImage: m.symbol)
                        .font(.ody(11, mode == m ? .semibold : .regular))
                        .foregroundStyle(mode == m ? p.fg : p.muted)
                        .padding(.horizontal, 10).padding(.vertical, 5)
                        .background(mode == m ? p.tint(10) : .clear, in: .rect(cornerRadius: 6))
                        .overlay(RoundedRectangle(cornerRadius: 6).stroke(mode == m ? p.border : .clear))
                        .contentShape(.rect)
                }
                .buttonStyle(.plain)
            }
        }
    }

    @ViewBuilder private func content(_ votes: [CompareRecord]) -> some View {
        let p = theme.palette
        let standings = CompareStanding.from(votes)
        VStack(spacing: 12) {
            if standings.isEmpty {
                Text("No \(mode.rawValue) votes yet. Run a comparison and vote!")
                    .font(.ody(12)).foregroundStyle(p.muted)
                    .frame(maxWidth: .infinity).padding(.vertical, 24)
            } else {
                ScrollView { table(standings) }
            }
            Text("\(votes.count) vote\(votes.count == 1 ? "" : "s") recorded")
                .font(.ody(10)).foregroundStyle(p.fg.opacity(0.4))
                .frame(maxWidth: .infinity)
            Spacer(minLength: 0)
            clearRow
        }
    }

    private func table(_ standings: [CompareStanding]) -> some View {
        let p = theme.palette
        return Grid(alignment: .leading, horizontalSpacing: 14, verticalSpacing: 7) {
            GridRow {
                Text("Model")
                ForEach(["Win%", "W", "L", "T", "Games"], id: \.self) { Text($0).gridColumnAlignment(.trailing) }
            }
            .font(.ody(10, .semibold)).foregroundStyle(p.muted)
            Rectangle().fill(p.border).frame(height: 1).gridCellUnsizedAxes(.horizontal)
            ForEach(Array(standings.enumerated()), id: \.element.id) { rank, s in
                GridRow {
                    HStack(spacing: 6) {
                        if rank == 0 { Image(systemName: "crown.fill").font(.system(size: 9)).foregroundStyle(p.accent) }
                        Text(s.model).lineLimit(1).truncationMode(.middle)
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                    Text("\(s.winPercent)%").fontWeight(.semibold).foregroundStyle(p.accent)
                    Text("\(s.wins)")
                    Text("\(s.losses)")
                    Text("\(s.ties)")
                    Text("\(s.games)")
                }
                .font(.ody(12)).foregroundStyle(p.fg)
                .accessibilityElement(children: .combine)
            }
        }
        .padding(12)
        .background(p.panel, in: .rect(cornerRadius: 10))
        .overlay(RoundedRectangle(cornerRadius: 10).stroke(p.border.opacity(0.8)))
    }

    @ViewBuilder private var clearRow: some View {
        let p = theme.palette
        if confirmClear {
            HStack(spacing: 8) {
                Text("Clear all vote history?").font(.ody(12)).foregroundStyle(p.fg.opacity(0.7))
                OdyButton("Clear", prominent: true) { Task { await clearAll() } }
                OdyButton("Cancel") { confirmClear = false }
            }
            .padding(8)
            .frame(maxWidth: .infinity)
            .background(p.accent.opacity(0.05), in: .rect(cornerRadius: 6))
            .overlay(RoundedRectangle(cornerRadius: 6).stroke(p.accent.opacity(0.4)))
        } else {
            HStack {
                if let clearError { Text(clearError).font(.ody(11)).foregroundStyle(p.accent) }
                Spacer()
                OdyButton("Clear History") { confirmClear = true }.opacity(0.6)
            }
        }
    }

    private func load() async {
        do { records = .loaded(try await model.client.compareHistory()) } catch { records = .failed(AppModel.describe(error)) }
    }

    /// Deletes every comparison; history returns 50 at a time, so repeat until empty.
    private func clearAll() async {
        clearError = nil
        do {
            for _ in 0..<100 {
                let batch = try await model.client.compareHistory()
                if batch.isEmpty { break }
                for r in batch { try await model.client.deleteComparison(id: r.id) }
            }
            UserDefaults.standard.removeObject(forKey: CompareVoteMode.storageKey)
        } catch {
            clearError = AppModel.describe(error)
        }
        confirmClear = false
        await load()
    }
}
