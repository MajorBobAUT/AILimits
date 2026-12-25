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
    /// Host of the frontmost page, so it's clear whose sign-in page is open.
    private(set) var visibleHost: String?
    /// Why the frontmost page couldn't be loaded, e.g. without an internet connection.
    var loadError: String? { loadFailure.flatMap { $0.webView === (popup ?? webView) ? $0.message : nil } }

    private var loadFailure: LoadFailure?

    private struct LoadFailure {
        let webView: WKWebView
        let message: String
        let url: URL?
    }

    @ObservationIgnored private let configuration: WKWebViewConfiguration
    @ObservationIgnored private var observations: [ObjectIdentifier: [NSKeyValueObservation]] = [:]

    var popup: WKWebView? { popups.last }
    var url: URL? { webView.url }

    init(configuration: WKWebViewConfiguration) {
        self.configuration = configuration
        super.init()
        // Popups need a tap, as in Safari.
        configuration.preferences.javaScriptCanOpenWindowsAutomatically = false
        // Popups share this script, since they inherit the configuration.
        configuration.userContentController.addUserScript(
            WKUserScript(source: Self.passkeyScript, injectionTime: .atDocumentStart, forMainFrameOnly: false)
        )
    }

    func load(_ request: URLRequest) {
        webView.load(request)
    }

    /// Loads the page again if it never appeared; otherwise returns to the page shown before,
    /// which may hold a half-filled form.
    func retryLoading() {
        guard let failure = loadFailure else { return }
        loadFailure = nil
        if failure.webView.backForwardList.currentItem == nil, let url = failure.url {
            failure.webView.load(URLRequest(url: url))
        }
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
        webView.navigationDelegate = self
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
        visibleHost = (popup ?? webView).url?.host()
    }

    private func remove(_ popup: WKWebView) {
        guard let index = popups.firstIndex(of: popup) else { return }
        // Popups opened by this popup go with it.
        for closed in popups[index...] {
            observations[ObjectIdentifier(closed)] = nil
            closed.stopLoading()
            closed.uiDelegate = nil
            closed.navigationDelegate = nil
            if loadFailure?.webView === closed { loadFailure = nil }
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

extension LoginBrowser: WKNavigationDelegate {
    func webView(_ webView: WKWebView, didStartProvisionalNavigation navigation: WKNavigation!) {
        if loadFailure?.webView === webView { loadFailure = nil }
    }

    func webView(_ webView: WKWebView, didFailProvisionalNavigation navigation: WKNavigation!, withError error: any Error) {
        let error = error as NSError
        // Not failures: a newer navigation replaced this one, or WebKit handed it over (code 102).
        if error.domain == NSURLErrorDomain, error.code == NSURLErrorCancelled { return }
        if error.domain == "WebKitErrorDomain", error.code == 102 { return }
        loadFailure = LoadFailure(webView: webView, message: error.localizedDescription,
                                  url: error.userInfo[NSURLErrorFailingURLErrorKey] as? URL)
    }

    func webViewWebContentProcessDidTerminate(_ webView: WKWebView) {
        webView.reload()
    }
}

extension LoginBrowser {
    static let googleSignInHost = "accounts.google.com"

    /// WebKit advertises passkeys to every page, but in an app they only work for the app's own
    /// domains. Google would therefore ask for a passkey that can't be used. Reporting passkeys as
    /// unavailable, limited to Google's sign-in, lets it offer the password or a prompt instead.
    fileprivate static let passkeyScript = """
    (function() {
      if (location.hostname !== '\(googleSignInHost)') { return; }
      try { delete window.PublicKeyCredential; } catch (e) {}
      if (!window.CredentialsContainer) { return; }
      const credentials = CredentialsContainer.prototype;
      for (const name of ['get', 'create']) {
        const original = credentials[name];
        if (typeof original !== 'function') { continue; }
        credentials[name] = function(options) {
          if (options && options.publicKey) {
            return Promise.reject(new DOMException('Passkeys are not available in this app.', 'NotSupportedError'));
          }
          return original.apply(this, arguments);
        };
      }
    })();
    """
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
