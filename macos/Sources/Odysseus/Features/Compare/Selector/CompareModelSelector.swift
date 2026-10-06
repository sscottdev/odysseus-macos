import AppKit
import SwiftUI

/// One model column in Compare: the endpoint and model it streams from.
struct CompareSlot: Hashable, Identifiable {
    var id = UUID()
    var endpointID: String
    var model: String
}

/// Contract stub so sibling agents can build against it; the owning agent replaces the body.
struct CompareModelSelector: View {
    let model: AppModel
    @Binding var selection: [CompareSlot]

    var body: some View {
        EmptyState(symbol: "hammer", title: "CompareModelSelector")
    }
}
