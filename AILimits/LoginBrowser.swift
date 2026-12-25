import SwiftUI
import WebKit

/// The in-app sign-in browser: one page plus the popups it opens.
///
/// Uses `WKWebView` because SwiftUI's `WebPage` can't show popups: `window.open` returns `null`
/// there, which breaks sign-ins that report back to the page that opened them (Claude with Google).
@Observable
final class LoginBrowser: NSObject {
    @ObservationIgnored private(set) lazy var webView = makeWebView()
    /// Open popups, the frontmost one last.
    private(set) var popups: [WKWebView] = []
    private(set) var isLoading = false
    /// Host shown above the popup, so it's clear whose sign-in page is open.
    private(set) var popupHost: String?

    @ObservationIgnored private let configuration: WKWebViewConfiguration
    @ObservationIgnored private var observations: [ObjectIdentifier: [NSKeyValueObservation]] = [:]

    var popup: WKWebView? { popups.last }
    var url: URL? { webView.url }

    init(configuration: WKWebViewConfiguration) {
        self.configuration = configuration
        super.init()
        // Popups need a tap, as in Safari.
        configuration.preferences.javaScriptCanOpenWindowsAutomatically = false
    }

    func load(_ request: URLRequest) {
        webView.load(request)
    }

    func callJavaScript(_ script: String) async throws -> Any? {
        try await webView.callAsyncJavaScript(script, contentWorld: .page)
    }

    /// Closes the frontmost popup. The page that opened it notices this and stays usable.
    func closePopup() {
        guard let popup else { return }
        remove(popup)
    }

    func closeAllPopups() {
        while let popup { remove(popup) }
    }

    /// Stops everything once the sign-in screen goes away.
    func tearDown() {
        closeAllPopups()
        webView.stopLoading()
    }

    private func makeWebView() -> WKWebView {
        let webView = WKWebView(frame: .zero, configuration: configuration)
        prepare(webView)
        return webView
    }

    private func prepare(_ webView: WKWebView) {
        webView.uiDelegate = self
        webView.allowsBackForwardNavigationGestures = true
        #if DEBUG
        webView.isInspectable = true
        #endif
        // WebKit changes these properties on the main thread.
        observations[ObjectIdentifier(webView)] = [
            webView.observe(\.isLoading) { [weak self] _, _ in
                MainActor.assumeIsolated { self?.updateState() }
            },
            webView.observe(\.url) { [weak self] _, _ in
                MainActor.assumeIsolated { self?.updateState() }
            }
        ]
    }

    private func updateState() {
        isLoading = (popup ?? webView).isLoading
        popupHost = popup?.url?.host()
    }

    private func remove(_ popup: WKWebView) {
        guard let index = popups.firstIndex(of: popup) else { return }
        // Popups opened by this popup go with it.
        for closed in popups[index...] {
            observations[ObjectIdentifier(closed)] = nil
            closed.stopLoading()
            closed.uiDelegate = nil
        }
        popups.removeSubrange(index...)
        updateState()
    }
}

extension LoginBrowser: WKUIDelegate {
    func webView(
        _ webView: WKWebView,
        createWebViewWith configuration: WKWebViewConfiguration,
        for navigationAction: WKNavigationAction,
        windowFeatures: WKWindowFeatures
    ) -> WKWebView? {
        if Self.opensInPlace(navigationAction, windowFeatures: windowFeatures) {
            #if DEBUG
            print("[Navigation] new-window link opened in place: \(navigationAction.request.url?.absoluteString ?? "?")")
            #endif
            webView.load(navigationAction.request)
            return nil
        }
        // Only a web view with exactly this configuration stays connected to its opener
        // (`window.opener`, `postMessage`, copied session storage). WebKit loads the request itself.
        let popup = WKWebView(frame: webView.bounds, configuration: configuration)
        prepare(popup)
        popups.append(popup)
        updateState()
        return popup
    }

    func webViewDidClose(_ webView: WKWebView) {
        remove(webView)
    }

    /// The browser has no tabs, so links that ask for a new one (`target="_blank"`, e.g. "Open web app"
    /// on antigravity.google) load in the same page. Everything else becomes a popup: sized windows,
    /// blank ones the site fills in later, sign-in pages, and form POSTs, whose body would get lost.
    private static func opensInPlace(_ action: WKNavigationAction, windowFeatures: WKWindowFeatures) -> Bool {
        guard action.request.httpMethod ?? "GET" == "GET",
              let url = action.request.url,
              let scheme = url.scheme?.lowercased(), scheme == "https" || scheme == "http" else { return false }
        if action.navigationType == .linkActivated { return true }
        return windowFeatures.width == nil && windowFeatures.height == nil && !ProviderLoginView.isAuthHost(url)
    }
}

/// Shows an existing web view in SwiftUI.
struct WebViewContainer {
    let webView: WKWebView
}

#if os(macOS)
extension WebViewContainer: NSViewRepresentable {
    func makeNSView(context: Context) -> WKWebView { webView }
    func updateNSView(_ nsView: WKWebView, context: Context) {}
}
#else
extension WebViewContainer: UIViewRepresentable {
    func makeUIView(context: Context) -> WKWebView { webView }
    func updateUIView(_ uiView: WKWebView, context: Context) {}
}
#endif
