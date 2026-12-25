import SwiftUI
import WebKit
#if os(iOS)
import UIKit
#endif

/// In-app sign-in to a provider's website. Once the user completes sign-in, user interaction is
/// blocked while the app automatically navigates to the provider's usage page, copies the session
/// cookies to the shared Keychain, verifies that limits can be read, and closes the browser.
struct ProviderLoginView: View {
    private enum AutomationStep: Equatable {
        case openingUsagePage
        case readingLimits

        var title: LocalizedStringResource {
            switch self {
            case .openingUsagePage: "Opening usage page…"
            case .readingLimits: "Reading limits…"
            }
        }
    }

    private enum Phase: Equatable {
        /// User is interacting with the provider's login form.
        case signingIn
        /// Login succeeded; the app is automatically navigating to the usage page and capturing limits.
        case automating(AutomationStep)
        /// Limits (or session for unsupported providers) were captured; briefly shows confirmation.
        case succeeded
        /// Automation timed out (e.g. unexpected consent/CAPTCHA); browser is unlocked for manual finish.
        case manualFallback

        var blocksInteraction: Bool {
            switch self {
            case .automating, .succeeded: true
            case .signingIn, .manualFallback: false
            }
        }
    }

    private enum ReadLimitsOutcome {
        case loaded(ProviderLimits)
        case unsupported
        case notReady
    }

    let provider: ProviderID
    /// Debug helper mode: stays open on the usage page so its data requests can be logged.
    let discoversRequests: Bool
    let onSignedIn: (ProviderLimits?) -> Void

    @Environment(\.dismiss) private var dismiss
    @State private var browser: LoginBrowser
    @State private var isSignedIn = false
    @State private var phase: Phase = .signingIn
    @State private var automationRunID = 0
    @State private var finishTask: Task<Void, Never>?
    @State private var hasCompleted = false

    init(
        provider: ProviderID,
        discoversRequests: Bool = false,
        onSignedIn: @escaping (ProviderLimits?) -> Void
    ) {
        self.provider = provider
        self.discoversRequests = discoversRequests
        self.onSignedIn = onSignedIn

        let configuration = WKWebViewConfiguration()
        configuration.websiteDataStore = .default()
        #if DEBUG
        let contentController = WKUserContentController()
        // Step 2 helper: logs the site's data requests so the usage endpoint can be identified.
        contentController.add(DiscoveryLogger(provider: provider), name: DiscoveryLogger.handlerName)
        contentController.addUserScript(WKUserScript(source: DiscoveryLogger.script, injectionTime: .atDocumentStart, forMainFrameOnly: false))
        configuration.userContentController = contentController
        #endif
        _browser = State(initialValue: LoginBrowser(configuration: configuration))
    }

    private var isFinishingManually: Bool { finishTask != nil }

    private var showsDoneButton: Bool {
        isSignedIn && (discoversRequests || phase == .manualFallback)
    }

    var body: some View {
        // A plain header above the web view instead of a (glass) navigation bar: the bar would float
        // over the page and hide the site's own fixed header and menus.
        VStack(spacing: 0) {
            header
            Divider()
            if phase == .signingIn, let signInHint {
                hintView(signInHint)
                Divider()
            }
            ZStack {
                // The page stays in place below a popup, which reports back to it.
                WebViewContainer(webView: browser.webView)
                    .allowsHitTesting(!phase.blocksInteraction && browser.popup == nil)
                    .disabled(phase.blocksInteraction)
                    .accessibilityHidden(browser.popup != nil)
                    .ignoresSafeArea(edges: .bottom)
                    .overlay {
                        if browser.popup == nil { loadErrorView }
                    }

                if let popup = browser.popup {
                    popupView(popup)
                        .transition(.move(edge: .bottom))
                }

                if phase.blocksInteraction {
                    automationOverlay
                        .transition(.opacity)
                }
            }
            .overlay(alignment: .top) {
                if phase == .manualFallback, browser.popup == nil {
                    manualFallbackBanner
                        .transition(.move(edge: .top).combined(with: .opacity))
                }
            }
            .animation(.smooth(duration: 0.25), value: phase)
            .animation(.smooth(duration: 0.25), value: browser.popups.count)
        }
        .task {
            browser.load(URLRequest(url: provider.loginURL, timeoutInterval: 30))
            await waitForLogin()
        }
        .task(id: automationRunID) {
            guard automationRunID > 0 else { return }
            await automateUsageCapture()
        }
        .onDisappear {
            finishTask?.cancel()
            finishTask = nil
            browser.tearDown()
        }
        .sensoryFeedback(.success, trigger: phase) { _, newPhase in newPhase == .succeeded }
    }

    private var header: some View {
        HStack(spacing: 12) {
            Button("Cancel", systemImage: "xmark") { cancel() }
                .labelStyle(.iconOnly)
                .buttonStyle(.bordered)
                .buttonBorderShape(.circle)

            Spacer()
            HStack(spacing: 8) {
                ProviderIcon(logo: provider.logo, size: 22)
                Text(provider.displayName)
                    .font(.headline)
                if (browser.isLoading || isFinishingManually) && !phase.blocksInteraction {
                    ProgressView()
                        .controlSize(.small)
                }
            }
            Spacer()

            Button("Done", systemImage: "checkmark") { finishManually() }
                .labelStyle(.iconOnly)
                .buttonStyle(.borderedProminent)
                .buttonBorderShape(.circle)
                .opacity(showsDoneButton ? 1 : 0)
                .disabled(!showsDoneButton || isFinishingManually)
        }
        .padding(.horizontal)
        .padding(.vertical, 8)
    }

    /// A popup the page opened (e.g. Google sign-in), with its own bar to close it.
    private func popupView(_ popup: WKWebView) -> some View {
        VStack(spacing: 0) {
            HStack(spacing: 12) {
                Text(verbatim: browser.visibleHost ?? "")
                    .font(.footnote)
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
                    .truncationMode(.middle)
                Spacer(minLength: 0)
                Button("Close") { browser.closePopup() }
                    .buttonStyle(.bordered)
                    .controlSize(.small)
            }
            .padding(.horizontal)
            .padding(.vertical, 8)
            Divider()
            WebViewContainer(webView: popup)
                .id(ObjectIdentifier(popup))
                .ignoresSafeArea(edges: .bottom)
                .overlay { loadErrorView }
        }
        .background(.background)
    }

    /// The one hint that fits the visible page, if any.
    private var signInHint: Text? {
        if browser.visibleHost == LoginBrowser.googleSignInHost {
            Text("Passkeys don’t work in this app. Choose “Try another way”, then use your password or the prompt on your phone.", comment: "Hint above Google's sign-in page; “Try another way” is Google's button (German: “Andere Option wählen”)")
        } else if provider == .claude, browser.popup == nil {
            Text("If Google sign-in doesn’t work, use “Continue with email”.", comment: "Hint above the Claude sign-in page; “Continue with email” is the button on claude.ai")
        } else {
            nil
        }
    }

    /// Shown instead of a blank page, e.g. when offline.
    @ViewBuilder
    private var loadErrorView: some View {
        if let message = browser.loadError {
            ContentUnavailableView {
                Label("Page Couldn’t Be Loaded", systemImage: "wifi.exclamationmark")
            } description: {
                Text(verbatim: message)
            } actions: {
                Button("Retry") { browser.retryLoading() }
                    .buttonStyle(.borderedProminent)
            }
            .background(.background)
        }
    }

    /// Sits above the web view rather than over it, so it never covers the site's own controls.
    private func hintView(_ hint: Text) -> some View {
        hint
            .font(.footnote)
            .foregroundStyle(.secondary)
            .multilineTextAlignment(.center)
            .fixedSize(horizontal: false, vertical: true)
            .frame(maxWidth: .infinity)
            .padding(.horizontal)
            .padding(.vertical, 8)
    }

    /// Blocking overlay shown while the app automatically opens the usage page and verifies limits.
    private var automationOverlay: some View {
        ZStack {
            Rectangle()
                .fill(.ultraThinMaterial)
                .ignoresSafeArea(edges: .bottom)

            VStack(spacing: 14) {
                ProviderIcon(logo: provider.logo, size: 40)

                switch phase {
                case .automating(let step):
                    ProgressView()
                        .controlSize(.regular)
                    Text(step.title)
                        .font(.headline)
                        .multilineTextAlignment(.center)
                    Text("Please wait – this happens automatically.")
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                        .multilineTextAlignment(.center)
                case .succeeded:
                    Image(systemName: "checkmark.circle.fill")
                        .font(.system(size: 32))
                        .foregroundStyle(.green)
                    Text("Successful", comment: "Popup after signing in, once the limits can be read")
                        .font(.headline)
                case .signingIn, .manualFallback:
                    EmptyView()
                }
            }
            .padding(.horizontal, 28)
            .padding(.vertical, 24)
            .frame(maxWidth: 300)
            .glassEffect(.regular, in: .rect(cornerRadius: 24))
            .padding(.horizontal, 24)
        }
        .contentShape(.rect)
        .accessibilityElement(children: .combine)
    }

    private var manualFallbackBanner: some View {
        HStack(spacing: 12) {
            Text("Couldn’t read limits automatically.")
                .font(.footnote.weight(.medium))
                .foregroundStyle(.primary)
            Spacer(minLength: 0)
            Button("Retry") {
                automationRunID += 1
            }
            .font(.footnote.weight(.semibold))
            .buttonStyle(.borderedProminent)
            .controlSize(.small)
            .disabled(isFinishingManually)
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 10)
        .glassEffect(.regular, in: .rect(cornerRadius: 16))
        .padding(.horizontal, 12)
        .padding(.top, 8)
    }

    // MARK: Automated Sign-In & Navigation

    /// Waits until the provider's session cookie is present and the browser has navigated past
    /// the login / OAuth screens, then kicks off the automated usage-page navigation.
    private func waitForLogin() async {
        #if DEBUG
        var lastLoggedURL: URL?
        #endif
        while !Task.isCancelled {
            let cookies = await WKWebsiteDataStore.default().httpCookieStore.allCookies()
            // An open popup means the sign-in isn't finished; the site closes it when it is.
            let completedLogin = browser.popup == nil && Self.hasCompletedLogin(url: browser.url, for: provider)
            if provider.hasSessionCookie(in: cookies), completedLogin {
                SessionStore.save(cookies, for: provider)
                isSignedIn = true
                if discoversRequests {
                    // Open the usage page so the discovery logger captures its data requests.
                    browser.load(URLRequest(url: provider.usagePageURL))
                    return
                }
                automationRunID += 1
                return
            }
            #if DEBUG
            if completedLogin, browser.url != lastLoggedURL {
                lastLoggedURL = browser.url
                let names = cookies
                    .filter { provider.matchesCookieDomain($0.domain) }
                    .map(\.name)
                    .sorted()
                print("[Login:\(provider.rawValue)] waiting on \(browser.url?.absoluteString ?? "nil") – cookies: \(names)")
            }
            #endif
            try? await Task.sleep(for: .milliseconds(500))
        }
    }

    /// Navigates to the provider's usage page without user interaction, waits for the page and
    /// its cookies to settle, verifies that limits can be read, and finishes sign-in.
    private func automateUsageCapture() async {
        dismissKeyboard()
        browser.closeAllPopups()
        phase = .automating(.openingUsagePage)

        if !Self.isAtUsagePage(browser.url, for: provider) {
            await navigate(to: provider.usagePageURL)
        } else {
            await waitUntilPageReady(timeout: .seconds(8))
        }
        guard !Task.isCancelled else { return }

        phase = .automating(.readingLimits)

        let deadline = ContinuousClock.now + .seconds(22)
        var retriedNavigation = false

        while !Task.isCancelled {
            await waitUntilPageReady(timeout: .seconds(4))
            guard !Task.isCancelled else { return }

            let cookies = await WKWebsiteDataStore.default().httpCookieStore.allCookies()
            SessionStore.save(cookies, for: provider)

            switch await tryReadLimits() {
            case .loaded(let limits):
                await completeSignIn(with: limits)
                return
            case .unsupported:
                if Self.isAtUsagePage(browser.url, for: provider) || retriedNavigation || ContinuousClock.now >= deadline {
                    await completeSignIn(with: nil)
                    return
                }
            case .notReady:
                break
            }

            if ContinuousClock.now >= deadline {
                break
            }

            // If an SPA redirect moved away from the usage page (and not into a silent OAuth redirect),
            // navigate to the usage page once more.
            if !retriedNavigation,
               !Self.isAtUsagePage(browser.url, for: provider),
               Self.hasCompletedLogin(url: browser.url, for: provider) {
                retriedNavigation = true
                phase = .automating(.openingUsagePage)
                await navigate(to: provider.usagePageURL)
                phase = .automating(.readingLimits)
                continue
            }

            try? await Task.sleep(for: .milliseconds(1200))
        }

        guard !Task.isCancelled else { return }
        phase = .manualFallback
        await watchManualFallback()
    }

    /// Keeps polling in the background during manual fallback so that once the user resolves a
    /// consent dialog or CAPTCHA, the flow still completes automatically.
    private func watchManualFallback() async {
        while !Task.isCancelled && phase == .manualFallback {
            try? await Task.sleep(for: .seconds(2))
            guard !Task.isCancelled && phase == .manualFallback else { return }
            guard !isFinishingManually, !hasCompleted, browser.popup == nil else { continue }
            let cookies = await WKWebsiteDataStore.default().httpCookieStore.allCookies()
            guard !Task.isCancelled && phase == .manualFallback, !isFinishingManually, !hasCompleted else { return }
            SessionStore.save(cookies, for: provider)
            if case .loaded(let limits) = await tryReadLimits() {
                guard !Task.isCancelled && phase == .manualFallback, !isFinishingManually, !hasCompleted else { return }
                await completeSignIn(with: limits)
                return
            }
        }
    }

    private func navigate(to url: URL) async {
        let previousURL = browser.url
        browser.load(URLRequest(url: url, timeoutInterval: 15))
        // Give WebKit a brief window to start loading before polling `isLoading` / `readyState`,
        // since heavy SPAs may never finish loading.
        let startDeadline = ContinuousClock.now + .seconds(1)
        while !Task.isCancelled && ContinuousClock.now < startDeadline {
            if browser.isLoading || browser.url != previousURL { break }
            try? await Task.sleep(for: .milliseconds(50))
        }
        await waitUntilPageReady(timeout: .seconds(10))
    }

    /// Waits until WebKit reports loading finished and `document.readyState === "complete"`,
    /// capped by `timeout` so long-lived requests never stall automation.
    private func waitUntilPageReady(timeout: Duration) async {
        let deadline = ContinuousClock.now + timeout
        while !Task.isCancelled && ContinuousClock.now < deadline {
            if !browser.isLoading {
                let state = (try? await browser.callJavaScript("return document.readyState")) as? String
                if state == "complete" {
                    // Brief settle pause so immediate JS redirects or cookie writes finish.
                    try? await Task.sleep(for: .milliseconds(400))
                    if !browser.isLoading { return }
                }
            }
            try? await Task.sleep(for: .milliseconds(250))
        }
    }

    private func tryReadLimits() async -> ReadLimitsOutcome {
        do {
            let limits = try await LimitsService.liveClient(for: provider).fetchLimits()
            return .loaded(limits)
        } catch ProviderError.notSupportedYet, ProviderError.noUsageLimits {
            return .unsupported
        } catch {
            return .notReady
        }
    }

    private func cancel() {
        finishTask?.cancel()
        finishTask = nil
        dismiss()
    }

    private func completeSignIn(with limits: ProviderLimits?) async {
        guard !Task.isCancelled, !hasCompleted else { return }
        // Store the final cookie set (sites often refresh cookies right after loading the usage page).
        let cookies = await WKWebsiteDataStore.default().httpCookieStore.allCookies()
        guard !Task.isCancelled, !hasCompleted else { return }
        SessionStore.save(cookies, for: provider)
        hasCompleted = true
        browser.closeAllPopups()
        finishTask?.cancel()
        finishTask = nil
        phase = .succeeded
        try? await Task.sleep(for: .milliseconds(450))
        guard !Task.isCancelled else { return }
        onSignedIn(limits)
        dismiss()
    }

    private func finishManually() {
        guard finishTask == nil, !hasCompleted else { return }
        finishTask = Task {
            defer {
                if !Task.isCancelled {
                    finishTask = nil
                }
            }
            let cookies = await WKWebsiteDataStore.default().httpCookieStore.allCookies()
            guard !Task.isCancelled, !hasCompleted else { return }
            SessionStore.save(cookies, for: provider)
            let limits: ProviderLimits? = if case .loaded(let fetched) = await tryReadLimits() {
                fetched
            } else {
                nil
            }
            guard !Task.isCancelled, !hasCompleted else { return }
            hasCompleted = true
            onSignedIn(limits)
            dismiss()
        }
    }

    private func dismissKeyboard() {
        #if os(iOS)
        UIApplication.shared.sendAction(#selector(UIResponder.resignFirstResponder), to: nil, from: nil, for: nil)
        #endif
    }

    /// Returns `true` for pages of identity providers (OAuth / federated sign-in).
    static func isAuthHost(_ url: URL) -> Bool {
        guard let host = url.host()?.lowercased() else { return false }
        let authHosts = [
            "accounts.google.com",
            "appleid.apple.com",
            "auth.openai.com",
            "auth0.openai.com",
            "login.microsoftonline.com"
        ]
        return authHosts.contains { host == $0 || host.hasSuffix("." + $0) }
    }

    /// Returns `true` once the browser has navigated past the provider's login / OAuth screens.
    private static func hasCompletedLogin(url: URL?, for provider: ProviderID) -> Bool {
        guard let url, let host = url.host()?.lowercased() else { return false }
        let path = url.path().lowercased()

        // Never interrupt active OAuth / federated sign-in flows.
        if isAuthHost(url) {
            return false
        }

        // Only treat login as completed once back on one of the provider's own domains
        // (avoids firing on intermediate SSO / Cloudflare challenge pages).
        guard provider.matchesCookieDomain(host) else {
            return false
        }

        // Never interrupt in-progress login/auth paths on the provider's own host.
        let authPathPrefixes = ["/login", "/signin", "/sign-in", "/signup", "/auth", "/oauth", "/magic-link", "/api/auth", "/verify"]
        if authPathPrefixes.contains(where: { path.hasPrefix($0) }) {
            return false
        }

        return true
    }

    /// Compares both host and path so same-host providers (e.g. `claude.ai/new` vs `/settings/usage`)
    /// still navigate reliably to their usage page.
    private static func isAtUsagePage(_ url: URL?, for provider: ProviderID) -> Bool {
        guard let url else { return false }
        let target = provider.usagePageURL
        return url.host()?.lowercased() == target.host()?.lowercased()
            && url.path().lowercased().hasPrefix(target.path().lowercased())
    }

    /// Copies the current cookies of the in-app browser to the shared Keychain, so rotating session
    /// cookies (Google renews them often) stay valid for the app and the widget.
    static func syncSessions(for providers: [ProviderID]) async {
        guard !providers.isEmpty else { return }
        let cookies = await WKWebsiteDataStore.default().httpCookieStore.allCookies()
        for provider in providers where provider.hasSessionCookie(in: cookies) {
            SessionStore.save(cookies, for: provider)
        }
    }

    /// Removes the stored session and the provider's website data from the in-app browser.
    /// Website data still needed by `remaining` (Gemini and Antigravity share the Google session) stays.
    static func signOut(of provider: ProviderID, remaining: [ProviderID]) async {
        SessionStore.clear(for: provider)
        let store = WKWebsiteDataStore.default()
        let records = await store.dataRecords(ofTypes: WKWebsiteDataStore.allWebsiteDataTypes())
        let domains = provider.cookieDomains(notUsedBy: remaining)
        let matching = records.filter { record in domains.contains { record.displayName.hasSuffix($0) } }
        await store.removeData(ofTypes: WKWebsiteDataStore.allWebsiteDataTypes(), for: matching)
    }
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
      // Auth responses carry access tokens and must never reach the log.
      const interesting = (url) => !/\\/api\\/auth\\//i.test(url) && /\\/api\\/|backend-api|batchexecute|usage|limit|quota|rate/i.test(url);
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
    ProviderLoginView(provider: .claude) { _ in }
}
