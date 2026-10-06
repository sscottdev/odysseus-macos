import AppKit
import SwiftUI

/// Contract stub so sibling agents can build against it; the owning agent replaces the body.
struct ImageEditorView: View {
    let model: AppModel
    let imageURL: URL

    var body: some View {
        EmptyState(symbol: "hammer", title: "ImageEditorView")
    }
}
