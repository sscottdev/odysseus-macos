import SwiftUI

/// Placeholder until this area is ported from the web app.
struct CookbookView: View {
    let model: AppModel

    var body: some View {
        FeatureScreen(Feature.cookbook.title, symbol: Feature.cookbook.symbol) {
            EmptyState(symbol: Feature.cookbook.symbol, title: "\(Feature.cookbook.title) is being rebuilt natively")
        }
    }
}
