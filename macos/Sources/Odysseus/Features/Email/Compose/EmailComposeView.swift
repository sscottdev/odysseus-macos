import AppKit
import SwiftUI

/// Contract stub so sibling agents can build against it; the owning agent replaces the body.
struct EmailComposeView: View {
    let model: AppModel
    var replyToMessageID: String? = nil
    var forward = false

    var body: some View {
        EmptyState(symbol: "hammer", title: "EmailComposeView")
    }
}
