import AppKit
import SwiftUI

/// Contract stub so sibling agents can build against it; the owning agent replaces the body.
struct DocumentExportMenu: View {
    let model: AppModel
    let documentID: String

    var body: some View {
        EmptyState(symbol: "hammer", title: "DocumentExportMenu")
    }
}
