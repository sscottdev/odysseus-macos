import AppKit
import SwiftUI

/// Contract stub so sibling agents can build against it; the owning agent replaces the body.
struct DocumentEditorView: View {
    let model: AppModel
    let documentID: String

    var body: some View {
        EmptyState(symbol: "hammer", title: "DocumentEditorView")
    }
}
