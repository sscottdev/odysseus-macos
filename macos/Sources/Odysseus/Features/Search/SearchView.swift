import SwiftUI

/// Placeholder until this area is ported from the web app.
struct SearchView: View {
    let model: AppModel

    var body: some View {
        FeatureScreen(Feature.search.title, symbol: Feature.search.symbol) {
            EmptyState(symbol: Feature.search.symbol, title: "\(Feature.search.title) is being rebuilt natively")
        }
    }
}
