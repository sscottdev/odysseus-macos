import SwiftUI

/// Placeholder until this area is ported from the web app.
struct NotesView: View {
    let model: AppModel

    var body: some View {
        FeatureScreen(Feature.notes.title, symbol: Feature.notes.symbol) {
            EmptyState(symbol: Feature.notes.symbol, title: "\(Feature.notes.title) is being rebuilt natively")
        }
    }
}
