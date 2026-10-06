import SwiftUI

/// Placeholder until this area is ported from the web app.
struct ResearchView: View {
    let model: AppModel

    var body: some View {
        FeatureScreen(Feature.research.title, symbol: Feature.research.symbol) {
            EmptyState(symbol: Feature.research.symbol, title: "\(Feature.research.title) is being rebuilt natively")
        }
    }
}
