import SwiftUI
import WebKit

/// In-app sign-in to a provider's website. As soon as the session cookie appears it's copied to
/// the shared Keychain, so the app and the widget can read the subscription usage in the background.
/// The browser closes by itself once the limits can be read with that session.
struct ProviderLoginView: View {
    let provider: ProviderID
    /// Debug helper mode: stays open on the usage page so its data requests can be logged.
    let discoversRequests: Bool
    let onSignedIn: () -> Void

    @Environment(\.dismiss) private var dismiss
    @State private var page: WebPage
    @State private var isSignedIn = false

    init(provider: ProviderID, discoversRequests: Bool = false, onSignedIn: @escaping () -> Void) {
        self.provider = provider
        self.discoversRequests = discoversRequests
        self.onSignedIn = onSignedIn

        var configuration = WebPage.Configuration()
        configuration.websiteDataStore = .default()
        let contentController = WKUserContentController()
        contentController.addUserScript(WKUserScript(source: SameWindowNavigationDecider.windowOpenScript, injectionTime: .atDocumentStart, forMainFrameOnly: true))
        #if DEBUG
        // Step 2 helper: logs the site's data requests so the usage endpoint can be identified.
        contentController.add(DiscoveryLogger(provider: provider), name: DiscoveryLogger.handlerName)
        contentController.addUserScript(WKUserScript(source: DiscoveryLogger.script, injectionTime: .atDocumentStart, forMainFrameOnly: false))
        #endif
        configuration.userContentController = contentController
        let decider = SameWindowNavigationDecider()
        let page = WebPage(configuration: configuration, navigationDecider: decider)
        decider.page = page
        _page = State(initialValue: page)
    }

    var body: some View {
        // A plain header above the web view instead of a (glass) navigation bar: the bar would float
        // over the page and hide the site's own fixed header and menus.
        VStack(spacing: 0) {
            header
            Divider()
            WebView(page)
                .ignoresSafeArea(edges: .bottom)
        }
        .task {
            _ = page.load(URLRequest(url: provider.loginURL))
            await waitForSession()
        }
        .sensoryFeedback(.success, trigger: isSignedIn) { _, signedIn in signedIn }
    }

    private var header: some View {
        HStack(spacing: 12) {
            Button("Cancel", systemImage: "xmark") { dismiss() }
                .labelStyle(.iconOnly)
                .buttonStyle(.bordered)
                .buttonBorderShape(.circle)

            Spacer()
            HStack(spacing: 8) {
                ProviderIcon(provider: provider, size: 22)
                Text(provider.displayName)
                    .font(.headline)
                if page.isLoading {
                    ProgressView()
                        .controlSize(.small)
                }
            }
            Spacer()

            Button("Done", systemImage: "checkmark") { finish() }
                .labelStyle(.iconOnly)
                .buttonStyle(.borderedProminent)
                .buttonBorderShape(.circle)
                .opacity(isSignedIn ? 1 : 0)
                .disabled(!isSignedIn)
        }
        .padding(.horizontal)
        .padding(.vertical, 8)
    }

    /// Polls the cookie store until the provider's session cookie shows up and the limits can be
    /// read with it, then closes the browser. Sites often set further required cookies (e.g. bot
    /// protection) shortly after the session cookie, so a failed check is simply retried.
    private func waitForSession() async {
        let names = provider.sessionCookieNames
        var openedUsagePage = false
        while !Task.isCancelled {
            let cookies = await WKWebsiteDataStore.default().httpCookieStore.allCookies()
            if cookies.contains(where: { names.contains($0.name) }) {
                SessionStore.save(cookies, for: provider)
                isSignedIn = true
                if discoversRequests {
                    // Open the usage page so the discovery logger captures its data requests.
                    _ = page.load(URLRequest(url: provider.usagePageURL))
                    return
                }
                if await canReadLimits() {
                    finish()
                    return
                }
                // Some sites (e.g. Antigravity) only set the cookies the usage request needs once
                // their own page was visited, so open it once after signing in.
                if !openedUsagePage, page.url?.host() != provider.usagePageURL.host() {
                    openedUsagePage = true
                    _ = page.load(URLRequest(url: provider.usagePageURL))
                }
            }
            try? await Task.sleep(for: .seconds(isSignedIn ? 2 : 1))
        }
    }

    /// Whether the stored session is enough to read the limits. Providers without usage support
    /// yet only need the session itself.
    private func canReadLimits() async -> Bool {
        do {
            _ = try await LimitsService.liveClient(for: provider).fetchLimits()
            return true
        } catch ProviderError.notSupportedYet {
            return true
        } catch {
            return false
        }
    }

    private func finish() {
        Task {
            // Store the final cookie set (sites often refresh cookies right after sign-in).
            SessionStore.save(await WKWebsiteDataStore.default().httpCookieStore.allCookies(), for: provider)
            onSignedIn()
            dismiss()
        }
    }

    /// Copies the current cookies of the in-app browser to the shared Keychain, so rotating session
    /// cookies (Google renews them often) stay valid for the app and the widget.
    static func syncSessions(for providers: [ProviderID]) async {
        guard !providers.isEmpty else { return }
        let cookies = await WKWebsiteDataStore.default().httpCookieStore.allCookies()
        for provider in providers where cookies.contains(where: { provider.sessionCookieNames.contains($0.name) }) {
            SessionStore.save(cookies, for: provider)
        }
    }

    /// Removes the stored session and the provider's website data from the in-app browser.
    static func signOut(of provider: ProviderID) async {
        SessionStore.clear(for: provider)
        let store = WKWebsiteDataStore.default()
        let records = await store.dataRecords(ofTypes: WKWebsiteDataStore.allWebsiteDataTypes())
        let matching = records.filter { record in provider.cookieDomains.contains { record.displayName.hasSuffix($0) } }
        await store.removeData(ofTypes: WKWebsiteDataStore.allWebsiteDataTypes(), for: matching)
    }
}

/// The in-app browser has no tabs, so links that ask for a new window (`target="_blank"`, e.g.
/// "Open web app" on antigravity.google) would do nothing. They're loaded in the same page instead.
private final class SameWindowNavigationDecider: WebPage.NavigationDeciding {
    weak var page: WebPage?

    func decidePolicy(for action: WebPage.NavigationAction, preferences: inout WebPage.NavigationPreferences) async -> WKNavigationActionPolicy {
        // Only plain GET links are reloaded: re-issuing a form POST (e.g. Google sign-in) would lose its body.
        let method = action.request.httpMethod ?? "GET"
        guard action.target == nil, method == "GET", let page else { return .allow }
        #if DEBUG
        print("[Navigation] new-window link opened in place: \(action.request.url?.absoluteString ?? "?")")
        #endif
        _ = page.load(action.request)
        return .cancel
    }

    /// `window.open` creates a new window without asking the navigation decider, so it's
    /// redirected to the current page as well – except Google account pages: OAuth popups only work
    /// as real popups and fail with "400 invalid_request" in the main window.
    static let windowOpenScript = """
    (function() {
      const originalOpen = window.open;
      window.open = function(url) {
        const target = url ? new URL(String(url), location.href) : null;
        if (!target || target.hostname === 'accounts.google.com') { return originalOpen.apply(window, arguments); }
        window.location.href = target.href;
        return window;
      };
    })();
    """
}

#if DEBUG
/// Debug-only: logs JSON/data responses of the provider's website to the console
/// (prefix `[Discovery]`) to find the request that carries the subscription usage.
final class DiscoveryLogger: NSObject, WKScriptMessageHandler {
    static let handlerName = "discovery"

    let provider: ProviderID

    init(provider: ProviderID) {
        self.provider = provider
    }

    func userContentController(_ userContentController: WKUserContentController, didReceive message: WKScriptMessage) {
        guard let entry = message.body as? [String: Any] else { return }
        let method = entry["method"] as? String ?? "GET"
        let url = entry["url"] as? String ?? "?"
        let status = entry["status"] as? Int ?? 0
        let body = entry["body"] as? String ?? ""
        let requestHeaders = entry["requestHeaders"] as? String ?? ""
        let requestBody = entry["requestBody"] as? String ?? ""
        let page = entry["page"] as? String ?? ""
        print("[Discovery] \(provider.rawValue) \(method) \(status) \(url)\n> page: \(page)\n> headers: \(requestHeaders)\n> body: \(requestBody)\n\(body)\n[/Discovery]")
    }

    /// Wraps `fetch` and `XMLHttpRequest` and forwards requests (headers, body) and responses of
    /// data-looking URLs. Authorization values are shortened to their scheme.
    static let script = """
    (function() {
      const post = (entry) => { entry.page = location.href; try { window.webkit.messageHandlers.\(handlerName).postMessage(entry); } catch (e) {} };
      const interesting = (url) => /\\/api\\/|backend-api|batchexecute|usage|limit|quota|rate/i.test(url);
      const mask = (name, value) => /^authorization$/i.test(name) ? String(value).split(' ')[0] + ' …' : String(value);
      const describeHeaders = (headers) => {
        const parts = [];
        try { new Headers(headers || {}).forEach((value, name) => parts.push(name + ': ' + mask(name, value))); } catch (e) {}
        return parts.join(' | ');
      };
      const describeBody = (body) => typeof body === 'string' ? body.slice(0, 2000) : (body ? Object.prototype.toString.call(body) : '');
      const originalFetch = window.fetch;
      window.fetch = async function(input, init) {
        const response = await originalFetch.apply(this, arguments);
        try {
          const url = typeof input === 'string' ? input : (input && input.url) || String(input);
          if (interesting(url)) {
            const headers = describeHeaders((init && init.headers) || (input && input.headers));
            const requestBody = describeBody(init && init.body);
            response.clone().text().then(text => post({ method: (init && init.method) || (input && input.method) || 'GET', url: url, status: response.status, requestHeaders: headers, requestBody: requestBody, body: text.slice(0, 6000) }));
          }
        } catch (e) {}
        return response;
      };
      const open = XMLHttpRequest.prototype.open;
      const send = XMLHttpRequest.prototype.send;
      const setRequestHeader = XMLHttpRequest.prototype.setRequestHeader;
      XMLHttpRequest.prototype.open = function(method, url) { this.__method = method; this.__url = String(url); this.__headers = []; return open.apply(this, arguments); };
      XMLHttpRequest.prototype.setRequestHeader = function(name, value) { (this.__headers = this.__headers || []).push(name + ': ' + mask(name, value)); return setRequestHeader.apply(this, arguments); };
      XMLHttpRequest.prototype.send = function(body) {
        const requestBody = describeBody(body);
        this.addEventListener('load', () => {
          if (interesting(this.__url)) {
            post({ method: this.__method, url: this.__url, status: this.status, requestHeaders: (this.__headers || []).join(' | '), requestBody: requestBody, body: String(this.responseText || '').slice(0, 6000) });
          }
        });
        return send.apply(this, arguments);
      };
    })();
    """
}
#endif

#Preview {
    ProviderLoginView(provider: .claude) {}
}
