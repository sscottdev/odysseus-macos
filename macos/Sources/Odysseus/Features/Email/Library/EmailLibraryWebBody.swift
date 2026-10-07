import AppKit
import OdysseusKit
import SwiftUI
import WebKit

/// The Email Library reader's HTML body: a locked-down WKWebView that renders
/// the sanitized, folded body (`EmailLibraryBody` → `EmailHTML.sanitize`).
/// Page JavaScript is off, nothing persists, and a content rule list blocks
/// every network load, so remote images and CSS can't phone home; they appear
/// only after the user loads them and we inline them as data URIs (web:
/// emailLibrary.js `_prepareEmailInlineImages`, `_wireEmailInlineImages`).
/// Links open in the default browser. The view sizes itself to its content and
/// hands scrolling to the enclosing ScrollView.
struct EmailLibraryWebBody: NSViewRepresentable {
    let html: String
    let colors: ThemeColors
    @Binding var height: CGFloat

    func makeCoordinator() -> Coordinator { Coordinator(height: $height) }

    func makeNSView(context: Context) -> WKWebView {
        let config = WKWebViewConfiguration()
        config.websiteDataStore = .nonPersistent()
        config.defaultWebpagePreferences.allowsContentJavaScript = false
        config.preferences.javaScriptCanOpenWindowsAutomatically = false
        // Reports the content height whenever it changes (a fold opens, the width
        // changes). Runs in the app's own script world, which page JS-off doesn't affect.
        let measure = """
        const post = () => webkit.messageHandlers.height.postMessage(document.documentElement.scrollHeight);
        new ResizeObserver(post).observe(document.documentElement); post();
        """
        config.userContentController.addUserScript(WKUserScript(source: measure, injectionTime: .atDocumentEnd,
                                                                forMainFrameOnly: true, in: .defaultClient))
        config.userContentController.add(context.coordinator, contentWorld: .defaultClient, name: "height")
        let view = PassthroughWebView(frame: .zero, configuration: config)
        view.navigationDelegate = context.coordinator
        view.setValue(false, forKey: "drawsBackground")
        view.setAccessibilityLabel("Message body")
        return view
    }

    func updateNSView(_ view: WKWebView, context: Context) {
        let doc = Self.document(html, colors)
        guard context.coordinator.loaded != doc else { return }
        context.coordinator.loaded = doc
        Task { @MainActor in
            if let rules = await Self.blockAll(), !context.coordinator.ruled {
                view.configuration.userContentController.add(rules)
                context.coordinator.ruled = true
            }
            view.loadHTMLString(doc, baseURL: nil)
        }
    }

    static func dismantleNSView(_ view: WKWebView, coordinator: Coordinator) {
        view.configuration.userContentController.removeScriptMessageHandler(forName: "height", contentWorld: .defaultClient)
    }

    // MARK: Network block

    @MainActor private static var rules: WKContentRuleList?

    /// Blocks every load except inline `data:`/`about:` URLs (defence in depth: the
    /// sanitizer already strips remote sources).
    @MainActor static func blockAll() async -> WKContentRuleList? {
        if let rules { return rules }
        let json = """
        [{"trigger":{"url-filter":".*"},"action":{"type":"block"}},
         {"trigger":{"url-filter":"^(data|about):"},"action":{"type":"ignore-previous-rules"}}]
        """
        rules = try? await WKContentRuleListStore.default().compileContentRuleList(forIdentifier: "odysseus.email.block-all",
                                                                                   encodedContentRuleList: json)
        return rules
    }

    // MARK: Document

    /// Wraps the body in the reader's look (style.css `.email-reader-body`, the
    /// quote/signature folds, inline-image placeholders and chat bubbles). Inline
    /// colours and backgrounds give way to the theme so dark themes stay readable,
    /// as the web's sanitizer does.
    static func document(_ body: String, _ c: ThemeColors) -> String {
        """
        <!doctype html><html><head><meta charset="utf-8">
        <style>
        :root { color-scheme: light dark; }
        html, body { margin: 0; padding: 0; background: transparent; overflow: hidden; }
        body { font: 12px/1.45 -apple-system, system-ui, sans-serif; color: \(c.fg); padding: 12px; word-wrap: break-word; }
        body * { color: inherit !important; background-color: transparent !important; max-width: 100%; }
        a, a * { color: \(c.red) !important; }
        img { height: auto; border-radius: 4px; }
        table { border-collapse: collapse; }
        td, th { border-color: color-mix(in srgb, \(c.fg) 15%, transparent) !important; }
        pre, code { font: 11px ui-monospace, monospace; white-space: pre-wrap; }
        blockquote { margin: 0; padding: 6px 12px; border: 0; border-left: 2px solid \(c.border); }
        details { margin: 8px 0 0; border-top: 1px solid \(c.border); }
        details.email-sig-fold { border-top: 1px dashed \(c.border); }
        summary { list-style: none; cursor: pointer; display: flex; align-items: center; gap: 6px; padding: 6px 0;
                  font-size: 11px; color: color-mix(in srgb, \(c.fg) 60%, transparent) !important; }
        summary::-webkit-details-marker { display: none; }
        summary::after { content: "›"; margin-left: auto; transition: transform .15s; }
        details[open] > summary::after { transform: rotate(90deg); }
        .email-fold-summary-name { font-weight: 600; color: \(c.fg) !important; }
        .email-fold-summary-meta { opacity: .7; }
        .email-thread-turn-body { padding: 4px 0 4px 10px; }
        .email-thread-turn-body .email-thread-turn { margin: 8px 0 4px 8px; padding: 0 8px; border: 1px solid \(c.border); border-radius: 6px; }
        .ody-img-ph { display: inline-block; padding: 4px 8px; margin: 2px 0; font-size: 11px; border-radius: 6px;
                      border: 1px dashed \(c.border); opacity: .75; }
        .ody-img-ph-hidden .ody-img-ph { display: none; }
        .email-bubbles { display: flex; flex-direction: column; gap: 10px; }
        .email-bubble-row { display: flex; gap: 8px; align-items: flex-start; }
        .email-bubble-mine { justify-content: flex-end; }
        .email-bubble { max-width: 82%; padding: 8px 12px; border-radius: 12px; border: 1px solid \(c.border);
                        background: color-mix(in srgb, \(c.fg) 4%, transparent) !important; }
        .email-bubble-mine .email-bubble { background: color-mix(in srgb, \(c.red) 10%, transparent) !important; }
        .email-bubble-avatar { flex: none; width: 26px; height: 26px; border-radius: 13px; display: flex; align-items: center;
                               justify-content: center; font-size: 10px; font-weight: 700; color: #111 !important; }
        .email-bubble-head { display: flex; gap: 8px; align-items: baseline; margin-bottom: 4px; font-size: 11px; }
        .email-bubble-author { font-weight: 700; }
        .email-bubble-date { opacity: .6; font-size: 10px; }
        </style></head><body>\(body)</body></html>
        """
    }

    final class Coordinator: NSObject, WKNavigationDelegate, WKScriptMessageHandler {
        var height: Binding<CGFloat>
        var loaded: String?
        var ruled = false

        init(height: Binding<CGFloat>) { self.height = height }

        func userContentController(_ controller: WKUserContentController, didReceive message: WKScriptMessage) {
            guard let h = message.body as? Double, abs(CGFloat(h) - height.wrappedValue) > 1 else { return }
            height.wrappedValue = CGFloat(h)
        }

        func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) {
            webView.evaluateJavaScript("document.documentElement.scrollHeight", in: nil, in: .defaultClient) { [weak self] result in
                guard let self, case let .success(value) = result, let h = value as? Double else { return }
                self.height.wrappedValue = CGFloat(h)
            }
        }

        /// Only our own document loads in place; links go to the default browser.
        func webView(_ webView: WKWebView, decidePolicyFor action: WKNavigationAction) async -> WKNavigationActionPolicy {
            if action.navigationType == .other, action.request.url?.absoluteString == "about:blank" { return .allow }
            if action.navigationType == .linkActivated, let url = action.request.url,
               ["http", "https", "mailto"].contains(url.scheme?.lowercased() ?? "") {
                NSWorkspace.shared.open(url)
            }
            return .cancel
        }
    }
}

/// Lets wheel events reach the enclosing SwiftUI ScrollView: the body is laid
/// out at full height, so it never needs to scroll itself.
private final class PassthroughWebView: WKWebView {
    override func scrollWheel(with event: NSEvent) { nextResponder?.scrollWheel(with: event) }
}
