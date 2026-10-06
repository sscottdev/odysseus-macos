import SwiftUI

/// Placeholder until this area is ported from the web app.
struct BrainView: View {
    let model: AppModel

    var body: some View {
        FeatureScreen(Feature.brain.title, symbol: Feature.brain.symbol) {
            EmptyState(symbol: Feature.brain.symbol, title: "\(Feature.brain.title) is being rebuilt natively")
        }
    }
}
