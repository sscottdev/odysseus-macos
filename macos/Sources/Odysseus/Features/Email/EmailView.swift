import SwiftUI

/// Placeholder until this area is ported from the web app.
struct EmailView: View {
    let model: AppModel

    var body: some View {
        FeatureScreen(Feature.email.title, symbol: Feature.email.symbol) {
            EmptyState(symbol: Feature.email.symbol, title: "\(Feature.email.title) is being rebuilt natively")
        }
    }
}
