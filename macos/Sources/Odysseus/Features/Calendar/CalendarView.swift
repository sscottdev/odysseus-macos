import SwiftUI

/// Placeholder until this area is ported from the web app.
struct CalendarView: View {
    let model: AppModel

    var body: some View {
        FeatureScreen(Feature.calendar.title, symbol: Feature.calendar.symbol) {
            EmptyState(symbol: Feature.calendar.symbol, title: "\(Feature.calendar.title) is being rebuilt natively")
        }
    }
}
