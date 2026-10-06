import SwiftUI

/// A compose sheet request: new, reply (to an inbox uid) or forward.
struct EmailComposeRequest: Identifiable {
    let id = UUID()
    var replyTo: String?
    var forward = false

    var title: String { replyTo == nil ? "New message" : forward ? "Forward" : "Reply" }
}

/// The Email area: Inbox and Library tabs, plus the compose sheet
/// (web: the sidebar email section, static/index.html, and the email library modal).
struct EmailView: View {
    enum Tab: String, CaseIterable { case inbox = "Inbox", library = "Library" }

    let model: AppModel
    @Environment(ThemeStore.self) private var theme
    @State private var tab = Tab.inbox
    @State private var inbox: EmailInboxModel
    @State private var compose: EmailComposeRequest?

    init(model: AppModel) {
        self.model = model
        _inbox = State(initialValue: EmailInboxModel(client: model.client))
    }

    var body: some View {
        FeatureScreen(Feature.email.title, symbol: Feature.email.symbol) {
            HStack(spacing: 6) {
                ForEach(Tab.allCases, id: \.self) { t in
                    OdyButton(t.rawValue, prominent: tab == t) { tab = t }
                }
                OdyIconButton(symbol: "square.and.pencil", label: "Compose") { compose = EmailComposeRequest() }
            }
        } content: {
            switch tab {
            case .inbox: EmailInboxView(inbox: inbox) { compose = $0 }
            case .library: EmailLibraryView(model: model)
            }
        }
        .sheet(item: $compose) { request in
            VStack(spacing: 0) {
                HStack {
                    Text(request.title).font(.odySans(14, .semibold)).foregroundStyle(theme.palette.accent)
                    Spacer()
                    OdyIconButton(symbol: "xmark", label: "Close") { compose = nil }
                }
                .padding(.horizontal, 14).frame(height: 40)
                Rectangle().fill(theme.palette.tint(8)).frame(height: 1)
                EmailComposeView(model: model, replyToMessageID: request.replyTo, forward: request.forward)
            }
            .frame(minWidth: 680, minHeight: 540)
            .background(theme.palette.bg)
            .onExitCommand { compose = nil }
        }
    }
}
