import SwiftUI

/// Placeholder until this area is ported from the web app.
struct GalleryView: View {
    let model: AppModel

    var body: some View {
        FeatureScreen(Feature.gallery.title, symbol: Feature.gallery.symbol) {
            EmptyState(symbol: Feature.gallery.symbol, title: "\(Feature.gallery.title) is being rebuilt natively")
        }
    }
}
