import AppKit
import SwiftUI

/// Contract stub so sibling agents can build against it; the owning agent replaces the body.
struct CalendarEventEditor: View {
    let model: AppModel
    var eventID: String? = nil
    var day: Date = .now

    var body: some View {
        EmptyState(symbol: "hammer", title: "CalendarEventEditor")
    }
}
