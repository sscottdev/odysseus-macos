import AppKit
import SwiftUI

/// Contract stub so sibling agents can build against it; the owning agent replaces the body.
struct CookbookServeView: View {
    let model: AppModel

    var body: some View {
        EmptyState(symbol: "hammer", title: "CookbookServeView")
    }
}
