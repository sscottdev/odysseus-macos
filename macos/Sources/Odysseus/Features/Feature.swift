import SwiftUI

/// Every area of the web app's sidebar (static/index.html:760-960) plus Settings.
/// Each has its own folder under Features/ and owns its screen and API file.
enum Feature: String, CaseIterable, Identifiable {
    case chat, search, email
    case brain, calendar, compare, cookbook, research, gallery, library, notes, tasks, theme
    case settings

    var id: String { rawValue }

    /// The web sidebar's "Tools" group, in its order.
    static let tools: [Feature] = [.brain, .calendar, .compare, .cookbook, .research, .gallery, .library, .notes, .tasks, .theme]

    var title: String {
        switch self {
        case .chat: "Chat"
        case .search: "Search"
        case .email: "Email"
        case .brain: "Brain"
        case .calendar: "Calendar"
        case .compare: "Compare"
        case .cookbook: "Cookbook"
        case .research: "Deep Research"
        case .gallery: "Gallery"
        case .library: "Library"
        case .notes: "Notes"
        case .tasks: "Tasks"
        case .theme: "Theme"
        case .settings: "Settings"
        }
    }

    /// SF Symbols closest to the web's Lucide icons.
    var symbol: String {
        switch self {
        case .chat: "bubble.left.and.bubble.right"
        case .search: "magnifyingglass"
        case .email: "envelope"
        case .brain: "brain"
        case .calendar: "calendar"
        case .compare: "rectangle.split.2x1"
        case .cookbook: "book"
        case .research: "doc.text.magnifyingglass"
        case .gallery: "photo.on.rectangle"
        case .library: "books.vertical"
        case .notes: "note.text"
        case .tasks: "checklist"
        case .theme: "paintpalette"
        case .settings: "gearshape"
        }
    }

    @MainActor @ViewBuilder
    func screen(_ model: AppModel) -> some View {
        switch self {
        case .chat: ChatView(model: model).docPane(model)
        case .search: SearchView(model: model)
        case .email: EmailView(model: model)
        case .brain: BrainView(model: model)
        case .calendar: CalendarView(model: model)
        case .compare: CompareView(model: model)
        case .cookbook: CookbookView(model: model)
        case .research: ResearchView(model: model)
        case .gallery: GalleryView(model: model)
        case .library: LibraryView(model: model)
        case .notes: NotesView(model: model)
        case .tasks: TasksView(model: model)
        case .theme: ThemeView(model: model)
        case .settings: SettingsView(model: model)
        }
    }
}
