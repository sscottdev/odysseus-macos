import SwiftUI
import WebKit

/// Renders a model-generated HTML document, like the web's `<iframe sandbox="allow-scripts"
/// srcdoc=…>` (compare/panes.js:217-240): scripts run, but the page gets no cookies or
/// storage (non-persistent store), no origin of its own, and can't navigate the view away.
/// Used by Compare panes and the Research visual report; a candidate for DesignSystem.
struct HTMLPreview: NSViewRepresentable {
    let html: String
    var baseURL: URL?

    func makeCoordinator() -> Coordinator { Coordinator() }

    func makeNSView(context: Context) -> WKWebView {
        let config = WKWebViewConfiguration()
        config.websiteDataStore = .nonPersistent()
        config.defaultWebpagePreferences.allowsContentJavaScript = true
        let view = WKWebView(frame: .zero, configuration: config)
        view.navigationDelegate = context.coordinator
        view.setAccessibilityLabel("HTML preview")
        return view
    }

    func updateNSView(_ view: WKWebView, context: Context) {
        guard context.coordinator.loaded != html else { return }
        context.coordinator.loaded = html
        view.loadHTMLString(html, baseURL: baseURL)
    }

    final class Coordinator: NSObject, WKNavigationDelegate {
        var loaded: String?

        /// Only the document itself (and in-page anchors) load; clicked links open nothing.
        func webView(_ webView: WKWebView, decidePolicyFor action: WKNavigationAction,
                     decisionHandler: @escaping @MainActor (WKNavigationActionPolicy) -> Void) {
            decisionHandler(action.navigationType == .other || action.targetFrame?.isMainFrame == false ? .allow : .cancel)
        }
    }
}
