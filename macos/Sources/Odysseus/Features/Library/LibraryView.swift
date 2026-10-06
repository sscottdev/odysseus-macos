import SwiftUI

/// Placeholder until this area is ported from the web app.
struct LibraryView: View {
    let model: AppModel

    var body: some View {
        FeatureScreen(Feature.library.title, symbol: Feature.library.symbol) {
            EmptyState(symbol: Feature.library.symbol, title: "\(Feature.library.title) is being rebuilt natively")
        }
    }
}
