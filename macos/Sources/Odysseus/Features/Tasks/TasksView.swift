import SwiftUI

/// Placeholder until this area is ported from the web app.
struct TasksView: View {
    let model: AppModel

    var body: some View {
        FeatureScreen(Feature.tasks.title, symbol: Feature.tasks.symbol) {
            EmptyState(symbol: Feature.tasks.symbol, title: "\(Feature.tasks.title) is being rebuilt natively")
        }
    }
}
