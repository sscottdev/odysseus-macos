import SwiftUI

/// Placeholder until this area is ported from the web app.
struct SettingsView: View {
    let model: AppModel

    var body: some View {
        FeatureScreen(Feature.settings.title, symbol: Feature.settings.symbol) {
            EmptyState(symbol: Feature.settings.symbol, title: "\(Feature.settings.title) is being rebuilt natively")
        }
    }
}
