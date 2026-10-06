import SwiftUI
import WebKit

/// Run / Preview for HTML, SVG and XML docs (document.js toggleHtmlPreview: the
/// source as `srcdoc` of an iframe sandboxed to scripts + modals). Rendering a
/// user's own markup needs a web engine, so this is the one embedded WKWebView:
/// ephemeral storage, no base URL, and navigation away from the doc is refused.
struct DocHTMLPreview: NSViewRepresentable {
    let source: String
    let language: String

    func makeNSView(context: Context) -> WKWebView {
        let config = WKWebViewConfiguration()
        config.websiteDataStore = .nonPersistent()
        let web = WKWebView(frame: .zero, configuration: config)
        web.navigationDelegate = context.coordinator
        web.loadHTMLString(source, baseURL: nil)
        context.coordinator.loaded = source
        return web
    }

    func updateNSView(_ web: WKWebView, context: Context) {
        guard context.coordinator.loaded != source else { return }
        context.coordinator.loaded = source
        web.loadHTMLString(source, baseURL: nil)
    }

    func makeCoordinator() -> Coordinator { Coordinator() }

    final class Coordinator: NSObject, WKNavigationDelegate {
        var loaded = ""

        func webView(_ webView: WKWebView, decidePolicyFor action: WKNavigationAction) async -> WKNavigationActionPolicy {
            // The doc itself (about:blank) and in-page anchors only.
            let scheme = action.request.url?.scheme ?? "about"
            return scheme == "about" || action.navigationType == .other && scheme == "data" ? .allow : .cancel
        }
    }
}
