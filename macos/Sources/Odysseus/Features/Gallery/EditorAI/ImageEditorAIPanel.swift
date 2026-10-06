import AppKit
import SwiftUI

/// Contract stub so sibling agents can build against it; the owning agent replaces the body.
struct ImageEditorAIPanel: View {
    let model: AppModel
    let image: NSImage
    var mask: NSImage? = nil
    let onResult: (NSImage) -> Void

    var body: some View {
        EmptyState(symbol: "hammer", title: "ImageEditorAIPanel")
    }
}
