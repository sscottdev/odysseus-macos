import SwiftUI

/// The Cookbook window (web: #cookbook-modal). Tabs follow the web's tab bar:
/// Launch (serve + schedule), Download (direct download + scan/browse),
/// Dependencies, and Active (running tasks + diagnosis).
struct CookbookView: View {
    let model: AppModel
    @Environment(ThemeStore.self) private var theme
    @AppStorage("cookbook.tab") private var tab = Tab.download

    enum Tab: String, CaseIterable {
        case launch, download, dependencies, active
        var title: String { rawValue.capitalized }
        var symbol: String {
            switch self {
            case .launch: "bolt.fill"
            case .download: "arrow.down.to.line"
            case .dependencies: "shippingbox"
            case .active: "waveform.path.ecg"
            }
        }
    }

    var body: some View {
        FeatureScreen(Feature.cookbook.title, symbol: Feature.cookbook.symbol) {
            HStack(spacing: 2) {
                ForEach(Tab.allCases, id: \.self) { t in TabButton(tab: t, selected: tab == t) { tab = t } }
            }
        } content: {
            Group {
                switch tab {
                case .launch:
                    VSplitView {
                        CookbookServeView(model: model).frame(minHeight: 200)
                        CookbookScheduleView(model: model).frame(minHeight: 120)
                    }
                case .download:
                    VStack(spacing: 0) {
                        CookbookDownloadsView(model: model).fixedSize(horizontal: false, vertical: true)
                        CookbookBrowseView(model: model)
                    }
                case .dependencies:
                    CookbookDepsView(model: model)
                case .active:
                    VSplitView {
                        CookbookRunningView(model: model).frame(minHeight: 200)
                        CookbookDiagnosisView(model: model).frame(minHeight: 120)
                    }
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
        .onReceive(NotificationCenter.default.publisher(for: CookbookHandoff.downloadRequest)) { _ in tab = .download }
        .onReceive(NotificationCenter.default.publisher(for: CookbookHandoff.serveRequest)) { _ in tab = .launch }
    }
}

private struct TabButton: View {
    let tab: CookbookView.Tab
    let selected: Bool
    let action: () -> Void
    @Environment(ThemeStore.self) private var theme
    @State private var hover = false

    var body: some View {
        let p = theme.palette
        Button(action: action) {
            Label(tab.title, systemImage: tab.symbol)
                .labelStyle(.titleAndIcon)
                .font(.ody(11, selected ? .semibold : .regular))
                .foregroundStyle(selected ? p.accent : p.fg.opacity(hover ? 0.9 : 0.6))
                .padding(.horizontal, 10).frame(height: 26)
                .background(selected ? p.accent.opacity(0.12) : hover ? p.tint(6) : .clear, in: .rect(cornerRadius: 6))
                .contentShape(.rect)
        }
        .buttonStyle(.plain)
        .onHover { hover = $0 }
        .accessibilityAddTraits(selected ? .isSelected : [])
    }
}
