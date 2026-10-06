import SwiftUI

/// Placeholder until this area is ported from the web app.
struct CompareView: View {
    let model: AppModel

    var body: some View {
        FeatureScreen(Feature.compare.title, symbol: Feature.compare.symbol) {
            EmptyState(symbol: Feature.compare.symbol, title: "\(Feature.compare.title) is being rebuilt natively")
        }
    }
}
