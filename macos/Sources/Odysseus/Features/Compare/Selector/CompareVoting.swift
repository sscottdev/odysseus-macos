import OdysseusKit
import SwiftUI

/// Vote state for one compare round (web compare/vote.js). Panes vote with
/// `vote(.winner(i), …)`; `outcome` tells them who won, `revealed` when to show names.
@MainActor @Observable
final class CompareVoting {
    enum Outcome: Equatable { case winner(Int), tie }

    private(set) var outcome: Outcome?
    var revealed = false
    private(set) var error: String?

    /// Records the vote once per round and reveals the names. `names` come from
    /// `CompareSlot.displayNames`, the same strings the scoreboard aggregates.
    func vote(_ outcome: Outcome, names: [String], prompt: String, blind: Bool,
              mode: CompareVoteMode = .chat, client: OdysseusClient) async {
        guard self.outcome == nil, !prompt.isEmpty else { return }
        if case let .winner(i) = outcome, !names.indices.contains(i) { return }
        self.outcome = outcome
        revealed = true
        let winner = if case let .winner(i) = outcome { names[i] } else { "tie" }
        do {
            let id = try await client.recordCompareVote(prompt: prompt, models: names, winner: winner, isBlind: blind)
            CompareVoteMode.remember(mode, for: id)
        } catch {
            self.error = AppModel.describe(error)
        }
    }

    func reset() {
        outcome = nil
        revealed = false
        error = nil
    }
}

/// Shared round actions under the panes (web vote.js `buildVoteBar`): Score, Tie, Reveal, Reset.
/// Per-model "Vote A" buttons live in each pane and call `voting.vote(.winner(i), …)`.
struct CompareVoteBar: View {
    @Environment(ThemeStore.self) private var theme
    let model: AppModel
    let voting: CompareVoting
    let slots: [CompareSlot]
    let prompt: String
    var blind = true
    var mode: CompareVoteMode = .chat
    let onReset: () -> Void

    @State private var showScoreboard = false

    var body: some View {
        let p = theme.palette
        let canVote = !prompt.isEmpty && voting.outcome == nil
        HStack(spacing: 8) {
            OdyButton("Score") { showScoreboard = true }
            OdyButton("Tie") { Task { await vote(.tie) } }
                .disabled(!canVote).opacity(canVote ? 1 : 0.4)
            if blind && !voting.revealed {
                OdyButton("Reveal") { voting.revealed = true }
                    .disabled(prompt.isEmpty).opacity(prompt.isEmpty ? 0.4 : 1)
            }
            OdyButton("Reset") { voting.reset(); onReset() }
            if let error = voting.error { Text(error).font(.ody(11)).foregroundStyle(p.accent).lineLimit(1) }
        }
        .sheet(isPresented: $showScoreboard) {
            CompareScoreboardSheet(model: model)
        }
    }

    private func vote(_ outcome: CompareVoting.Outcome) async {
        let names = CompareSlot.displayNames(slots, candidates: CompareCandidate.list(model.endpoints))
        await voting.vote(outcome, names: names, prompt: prompt, blind: blind, mode: mode, client: model.client)
    }
}
