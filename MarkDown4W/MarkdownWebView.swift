import SwiftUI
import WebKit
import AppKit

/// A find result: 1-based `current` match and `total` count (both 0 = none).
struct FindResult {
    var current: Int
    var total: Int
    static let none = FindResult(current: 0, total: 0)
}

/// Bridge that lets `ContentView`'s find bar drive the in-page find engine
/// (`window.mdFind` / `mdFindStep` / `mdFindClear`), which highlights and boxes
/// all matches and reports a count. The web-view reference is assigned in
/// `MarkdownWebView.makeNSView`.
final class WebViewProxy: ObservableObject {
    weak var webView: WKWebView?

    /// Highlight all matches of `query`; reports the count and current index.
    func find(_ query: String, completion: ((FindResult) -> Void)? = nil) {
        guard let webView = webView, !query.isEmpty else { completion?(.none); return }
        let b64 = Data(query.utf8).base64EncodedString()
        webView.evaluateJavaScript("window.mdFind('\(b64)');") { value, _ in
            completion?(Self.parse(value))
        }
    }

    /// Move to the next/previous match; reports the new count and current index.
    func findStep(forward: Bool, completion: ((FindResult) -> Void)? = nil) {
        guard let webView = webView else { completion?(.none); return }
        webView.evaluateJavaScript("window.mdFindStep(\(forward ? "true" : "false"));") { value, _ in
            completion?(Self.parse(value))
        }
    }

    /// Clear all find highlights (on closing the find bar).
    func clearFind() {
        webView?.evaluateJavaScript("window.mdFindClear();", completionHandler: nil)
    }

    /// Truly hide/show the web view (AppKit `isHidden`, not SwiftUI opacity).
    /// A transparent-but-present WKWebView keeps its tracking areas alive and
    /// fights the raw editor for the mouse cursor; a hidden one does not. The
    /// web content process keeps running, so renders/scrolls issued while
    /// hidden still take effect.
    func setSurfaceHidden(_ hidden: Bool) {
        webView?.isHidden = hidden
    }

    /// Scroll the rendered document so the block stamped with `line` (a 1-based
    /// source line) sits at the top. No-op if the page isn't ready.
    func scrollToSourceLine(_ line: Int) {
        webView?.evaluateJavaScript("window.scrollToSourceLine(\(line));", completionHandler: nil)
    }

    /// Read back the source line of the topmost visible block (0 when nothing is
    /// stamped / the page isn't ready). Parses Int/NSNumber like `parse`.
    func topSourceLine(_ completion: @escaping (Int) -> Void) {
        guard let webView = webView else { completion(0); return }
        webView.evaluateJavaScript("window.topSourceLine();") { value, _ in
            let n = (value as? Int) ?? (value as? NSNumber)?.intValue ?? 0
            completion(n)
        }
    }

    private static func parse(_ value: Any?) -> FindResult {
        guard let dict = value as? [String: Any] else { return .none }
        let total = (dict["count"] as? Int) ?? (dict["count"] as? NSNumber)?.intValue ?? 0
        let current = (dict["current"] as? Int) ?? (dict["current"] as? NSNumber)?.intValue ?? 0
        return FindResult(current: current, total: total)
    }
}

/// Thin weak forwarder for `WKScriptMessageHandler`. `WKUserContentController`
/// retains its message handlers STRONGLY, so registering the Coordinator
/// directly would form a retain cycle (controller → handler → … → web view →
/// coordinator) that leaks a whole web view per window. This proxy is what the
/// controller retains; it forwards to the Coordinator through a weak reference,
/// so the cycle is broken and the web view deallocates with its window.
final class WeakScriptMessageHandler: NSObject, WKScriptMessageHandler {
    weak var delegate: WKScriptMessageHandler?
    init(delegate: WKScriptMessageHandler) { self.delegate = delegate }
    func userContentController(_ userContentController: WKUserContentController,
                               didReceive message: WKScriptMessage) {
        delegate?.userContentController(userContentController, didReceive: message)
    }
}

/// Hosts the bundled HTML renderer (`Renderer/index.html`) in a `WKWebView`
/// and drives it via JavaScript.
///
/// The page exposes:
///   window.renderMarkdownB64(b64)  // b64 = base64 of UTF-8 markdown
///   window.applySettings({ bodyFont, codeFont, fontSizePx, theme })
///
/// Rendering is always ordered: render markdown first, then apply settings.
struct MarkdownWebView: NSViewRepresentable {

    /// Raw markdown source to display.
    let markdown: String
    /// Body font identifier ("system" | "newyork" | "georgia" | "helvetica").
    let bodyFont: String
    /// Body font size in px.
    let fontSizePx: Int
    /// Concrete shade — resolved to "light", "sepia", or "dark" by the caller.
    let theme: String
    /// Bridge for the find bar; receives the web-view reference on creation.
    var proxy: WebViewProxy? = nil
    /// Quick edit: called when a task-list checkbox is toggled in the rendered
    /// view. `line` is the 0-based source line of the item; `checked` is the
    /// box's NEW state. Returns the new full markdown text if the source line
    /// held a toggleable marker, or `nil` on a desync (no marker to flip). The
    /// Coordinator uses the return value to suppress a re-render (see
    /// `didReceive`). Only the rendered surface can fire this — the raw editor
    /// has hit-testing disabled — so no mode gating is needed here.
    var onCheckboxToggle: ((_ line: Int, _ checked: Bool) -> String?)? = nil

    func makeCoordinator() -> Coordinator {
        Coordinator()
    }

    func makeNSView(context: Context) -> WKWebView {
        let config = WKWebViewConfiguration()
        // Offline, read-only viewer: keep all website data in memory only, with
        // no persistent on-disk cache/cookies/storage. This trims the process's
        // memory + disk footprint and leaves nothing behind between sessions.
        config.websiteDataStore = .nonPersistent()
        config.suppressesIncrementalRendering = false
        // Serve the bundled renderer through a custom scheme so it loads
        // correctly inside the App Sandbox (see BundleResourceSchemeHandler).
        config.setURLSchemeHandler(context.coordinator.schemeHandler,
                                   forURLScheme: BundleResourceSchemeHandler.scheme)

        // Quick edit bridge: register the checkbox message handler via a weak
        // proxy so the strongly-retaining WKUserContentController can't pin the
        // Coordinator (and thus the web view) alive — see WeakScriptMessageHandler.
        let weakHandler = WeakScriptMessageHandler(delegate: context.coordinator)
        config.userContentController.add(weakHandler, name: "md4wCheckbox")

        let webView = WKWebView(frame: .zero, configuration: config)
        webView.navigationDelegate = context.coordinator
        webView.allowsBackForwardNavigationGestures = false

        // Reduce overscroll "bounce" so the document scrolls like a native view.
        if let scrollView = webView.enclosingScrollView {
            scrollView.verticalScrollElasticity = .none
            scrollView.horizontalScrollElasticity = .none
        }

        proxy?.webView = webView

        loadRenderer(into: webView)
        return webView
    }

    func updateNSView(_ webView: WKWebView, context: Context) {
        let coordinator = context.coordinator
        // The page may not be ready yet; the navigation delegate performs the
        // initial push on didFinish using the latest values it reads back.
        coordinator.latestMarkdown = markdown
        coordinator.latestBodyFont = bodyFont
        coordinator.latestFontSizePx = fontSizePx
        coordinator.latestTheme = theme
        // Refresh the quick-edit callback each update; the struct (and its
        // captured binding) is recreated on every SwiftUI pass.
        coordinator.onCheckboxToggle = onCheckboxToggle

        guard coordinator.isLoaded else { return }

        // Only re-render markdown if it actually changed (avoids reflow churn).
        if coordinator.lastPushedMarkdown != markdown {
            coordinator.lastPushedMarkdown = markdown
            Self.renderMarkdown(markdown, in: webView)
        }
        // Settings are cheap to re-apply and idempotent; always push.
        Self.applySettings(bodyFont: bodyFont,
                           fontSizePx: fontSizePx,
                           theme: theme,
                           in: webView)
    }

    // MARK: Loading

    private func loadRenderer(into webView: WKWebView) {
        guard let url = URL(string: BundleResourceSchemeHandler.baseURL + "index.html") else {
            assertionFailure("Invalid renderer base URL")
            return
        }
        webView.load(URLRequest(url: url))
    }

    // MARK: JavaScript bridge

    /// Render markdown by passing a base64-encoded UTF-8 payload. Base64 is
    /// safe to embed directly inside a JS single-quoted string.
    private static func renderMarkdown(_ markdown: String, in webView: WKWebView) {
        let b64 = Data(markdown.utf8).base64EncodedString()
        let js = "window.renderMarkdownB64('\(b64)');"
        webView.evaluateJavaScript(js, completionHandler: nil)
    }

    /// Apply display settings. The settings object is built via
    /// `JSONSerialization` so values are escaped correctly.
    private static func applySettings(bodyFont: String,
                                      fontSizePx: Int,
                                      theme: String,
                                      in webView: WKWebView) {
        // Animate the theme cross-fade only when this window is actually on
        // screen. A background tab's compositor is suspended, so its CSS
        // transition would replay on tab activation — each tab re-running the
        // theme change. Occlusion (not key-ness) is the right test: two
        // windows side by side should both animate live.
        let isVisible = webView.window?.occlusionState.contains(.visible) ?? false
        let settings: [String: Any] = [
            "bodyFont": bodyFont,
            "codeFont": "sfmono",
            "fontSizePx": fontSizePx,
            "theme": theme,
            "animate": isVisible,
        ]

        let json: String
        if let data = try? JSONSerialization.data(withJSONObject: settings),
           let string = String(data: data, encoding: .utf8) {
            json = string
        } else {
            // Fallback — values are constrained, so this is a safe literal.
            json = "{\"bodyFont\":\"system\",\"codeFont\":\"sfmono\",\"fontSizePx\":17,\"theme\":\"light\"}"
        }

        let js = "window.applySettings(\(json));"
        webView.evaluateJavaScript(js, completionHandler: nil)
    }

    // MARK: Coordinator

    final class Coordinator: NSObject, WKNavigationDelegate, WKScriptMessageHandler {
        /// Serves bundled renderer assets via the custom scheme.
        let schemeHandler = BundleResourceSchemeHandler()
        /// True once the page has finished its initial load.
        var isLoaded = false
        /// Last markdown actually pushed to the page (change-detection).
        var lastPushedMarkdown: String?
        /// Quick-edit callback, refreshed by `updateNSView` each pass.
        var onCheckboxToggle: ((_ line: Int, _ checked: Bool) -> String?)?

        // Latest values from SwiftUI, used for the initial post-load push.
        var latestMarkdown: String = ""
        var latestBodyFont: String = "system"
        var latestFontSizePx: Int = 17
        var latestTheme: String = "light"

        func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) {
            isLoaded = true
            // Initial push — render first, then settings (ordered).
            lastPushedMarkdown = latestMarkdown
            MarkdownWebView.renderMarkdown(latestMarkdown, in: webView)
            MarkdownWebView.applySettings(bodyFont: latestBodyFont,
                                          fontSizePx: latestFontSizePx,
                                          theme: latestTheme,
                                          in: webView)
        }

        func webView(_ webView: WKWebView,
                     decidePolicyFor navigationAction: WKNavigationAction,
                     decisionHandler: @escaping (WKNavigationActionPolicy) -> Void) {
            // Open clicked web links in the user's default browser instead of
            // navigating the embedded renderer away from the document.
            if navigationAction.navigationType == .linkActivated,
               let url = navigationAction.request.url,
               let scheme = url.scheme?.lowercased(),
               scheme == "http" || scheme == "https" {
                NSWorkspace.shared.open(url)
                decisionHandler(.cancel)
                return
            }
            // Allow the initial load and in-page "#anchor" scrolls.
            decisionHandler(.allow)
        }

        /// Quick edit: a task-list checkbox was toggled in the rendered view.
        /// Validate the payload, apply the toggle, and manage re-rendering.
        func userContentController(_ userContentController: WKUserContentController,
                                   didReceive message: WKScriptMessage) {
            guard message.name == "md4wCheckbox",
                  let body = message.body as? [String: Any],
                  let line = (body["line"] as? Int) ?? (body["line"] as? NSNumber)?.intValue,
                  line >= 0,
                  let checked = (body["checked"] as? Bool) ?? (body["checked"] as? NSNumber)?.boolValue
            else { return }

            // WKScriptMessageHandler callbacks are delivered on the main thread,
            // so we run synchronously here — this is REQUIRED for the re-render
            // suppression below to be race-free (the binding write and the
            // lastPushedMarkdown update must both complete before SwiftUI's next
            // updateNSView runs; an async hop would let updateNSView interleave).
            let newText = onCheckboxToggle?(line, checked)

            if let newText = newText {
                // SUCCESS. onCheckboxToggle already wrote `newText` into the
                // document binding, which schedules an updateNSView. Record it
                // as already-pushed NOW, synchronously, so that when
                // updateNSView runs it finds markdown == lastPushedMarkdown and
                // skips renderMarkdown — preserving the page scroll. The DOM
                // checkbox is already in its new state natively, so no DOM
                // mutation is needed. This ordering is the whole point of the
                // closure's return value.
                lastPushedMarkdown = newText
            } else {
                // DESYNC. The line no longer holds a toggleable marker (e.g. the
                // user edited the raw text since this preview was stamped). The
                // closure did NOT change the binding, so no updateNSView is
                // scheduled — clearing state alone wouldn't repaint. Force a
                // corrective re-render from the authoritative markdown so the
                // DOM checkbox (which the user just flipped) snaps back to the
                // source's truth.
                if let webView = message.webView {
                    lastPushedMarkdown = latestMarkdown
                    MarkdownWebView.renderMarkdown(latestMarkdown, in: webView)
                }
            }
        }

        /// Recover if the web content process is terminated (e.g. under memory
        /// pressure): reload so the document reappears instead of going blank.
        func webViewWebContentProcessDidTerminate(_ webView: WKWebView) {
            isLoaded = false
            lastPushedMarkdown = nil
            webView.reload()
        }
    }
}
