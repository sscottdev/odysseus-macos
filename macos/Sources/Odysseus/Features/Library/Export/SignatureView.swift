import AppKit
import SwiftUI

/// Contract stub so sibling agents can build against it; the owning agent replaces the body.
struct SignatureView: View {
    let onSave: (NSImage) -> Void

    var body: some View {
        EmptyState(symbol: "hammer", title: "SignatureView")
    }
}
