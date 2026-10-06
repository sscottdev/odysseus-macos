import SwiftUI

/// Placeholder until this area is ported from the web app.
struct ThemeView: View {
    let model: AppModel

    var body: some View {
        FeatureScreen(Feature.theme.title, symbol: Feature.theme.symbol) {
            EmptyState(symbol: Feature.theme.symbol, title: "\(Feature.theme.title) is being rebuilt natively")
        }
    }
}
