import Foundation

// MARK: - Web endpoints per provider

extension ProviderID {
    /// Page shown in the in-app browser to sign in.
    nonisolated var loginURL: URL {
        switch self {
        case .claude: URL(string: "https://claude.ai/login")!
        case .chatGPT: URL(string: "https://chatgpt.com/auth/login")!
        case .gemini: URL(string: "https://accounts.google.com/ServiceLogin?continue=https%3A%2F%2Fgemini.google.com%2Fapp")!
        // Google rejects antigravity.google as `continue` target (400), so sign in to the Google account itself.
        case .antigravity: URL(string: "https://accounts.google.com/ServiceLogin?continue=https%3A%2F%2Fmyaccount.google.com%2F")!
        }
    }

    /// Page on which the provider shows usage (used to discover the underlying data request).
    nonisolated var usagePageURL: URL {
        switch self {
        case .claude: URL(string: "https://claude.ai/settings/usage")!
        case .chatGPT: URL(string: "https://chatgpt.com/codex/settings/usage")!
        case .gemini: URL(string: "https://gemini.google.com/app")!
        case .antigravity: URL(string: "https://antigravity.google.com/remote?settingsOpen=true&settingsScreen=General")!
        }
    }

    /// Cookie domains that belong to the session.
    nonisolated var cookieDomains: [String] {
        switch self {
        case .claude: ["claude.ai"]
        case .chatGPT: ["chatgpt.com", "openai.com"]
        case .gemini: ["google.com"]
        case .antigravity: ["google.com", "antigravity.google"]
        }
    }

    /// Cookie domains that can be cleared on sign-out without ending the session of `others`.
    nonisolated func cookieDomains(notUsedBy others: [ProviderID]) -> [String] {
        let shared = Set(others.flatMap(\.cookieDomains))
        return cookieDomains.filter { !shared.contains($0) }
    }

    /// Cookies whose presence means the user is signed in.
    nonisolated var sessionCookieNames: Set<String> {
        switch self {
        case .claude: ["sessionKey"]
        case .chatGPT: ["__Secure-next-auth.session-token", "next-auth.session-token"]
        case .gemini: ["__Secure-1PSID"]
        case .antigravity: ["__Secure-1PSID"]
        }
    }

    /// Returns `true` if `cookieName` identifies a signed-in session for this provider.
    /// ChatGPT uses NextAuth, which splits large session JWTs into numbered chunks (`….0`, `….1`, …).
    nonisolated func isSessionCookie(_ cookieName: String) -> Bool {
        if sessionCookieNames.contains(cookieName) { return true }
        guard self == .chatGPT else { return false }
        return sessionCookieNames.contains { baseName in
            let prefix = baseName + "."
            guard cookieName.hasPrefix(prefix) else { return false }
            let suffix = cookieName.dropFirst(prefix.count)
            return !suffix.isEmpty && suffix.allSatisfy(\.isNumber)
        }
    }

    /// Returns `true` if `domain` (with or without a leading dot) belongs to this provider.
    nonisolated func matchesCookieDomain(_ domain: String) -> Bool {
        let normalized = (domain.hasPrefix(".") ? String(domain.dropFirst()) : domain).lowercased()
        return cookieDomains.contains { normalized == $0 || normalized.hasSuffix("." + $0) }
    }

    /// Returns `true` if `cookies` contains a non-expired session cookie on one of this provider's domains.
    nonisolated func hasSessionCookie(in cookies: [HTTPCookie]) -> Bool {
        cookies.contains { cookie in
            isSessionCookie(cookie.name)
                && matchesCookieDomain(cookie.domain)
                && (cookie.expiresDate.map { $0 > .now } ?? true)
        }
    }
}

// MARK: - Session storage

/// A Codable copy of an `HTTPCookie`, so sessions can be stored in the shared Keychain
/// and used by the widget for background requests.
nonisolated struct StoredCookie: Codable, Hashable, Sendable {
    var name: String
    var value: String
    var domain: String
    var path: String
    var expires: Date?
    var isSecure: Bool

    init(_ cookie: HTTPCookie) {
        name = cookie.name
        value = cookie.value
        domain = cookie.domain
        path = cookie.path
        expires = cookie.expiresDate
        isSecure = cookie.isSecure
    }

    var isExpired: Bool { expires.map { $0 < .now } ?? false }

    func matches(host: String) -> Bool {
        let host = host.lowercased()
        let domain = (domain.hasPrefix(".") ? String(domain.dropFirst()) : domain).lowercased()
        return host == domain || host.hasSuffix("." + domain)
    }
}

/// Keeps the signed-in web session of each provider in the Keychain (shared with the widget).
nonisolated enum SessionStore {
    static func save(_ cookies: [HTTPCookie], for provider: ProviderID) {
        // Keep only cookies of the provider's own domains (e.g. ".claude.ai", "chatgpt.com").
        let relevant = cookies.filter { provider.matchesCookieDomain($0.domain) }
            .map(StoredCookie.init)
        guard let data = try? JSONEncoder().encode(relevant), let json = String(data: data, encoding: .utf8) else { return }
        KeychainStore.setToken(json, for: provider.rawValue)
    }

    static func cookies(for provider: ProviderID) -> [StoredCookie] {
        guard let json = KeychainStore.token(for: provider.rawValue), let data = json.data(using: .utf8),
              let cookies = try? JSONDecoder().decode([StoredCookie].self, from: data) else { return [] }
        return cookies.filter { !$0.isExpired }
    }

    static func hasSession(for provider: ProviderID) -> Bool {
        cookies(for: provider).contains { provider.isSessionCookie($0.name) }
    }

    /// Replaces the stored session with a fresh cookie set (e.g. from the in-app browser), keeping
    /// cookies that aren't part of the new set.
    static func update(with cookies: [StoredCookie], for provider: ProviderID) {
        guard !cookies.isEmpty else { return }
        var merged = Self.cookies(for: provider)
        for cookie in cookies {
            merged.removeAll { $0.name == cookie.name && $0.domain == cookie.domain && $0.path == cookie.path }
            merged.append(cookie)
        }
        guard let data = try? JSONEncoder().encode(merged), let json = String(data: data, encoding: .utf8) else { return }
        KeychainStore.setToken(json, for: provider.rawValue)
    }

    /// Keeps rotating session cookies (Google renews them frequently) by taking over `Set-Cookie` headers.
    static func merge(responseHeadersOf response: HTTPURLResponse, for provider: ProviderID) {
        guard let url = response.url,
              let fields = response.allHeaderFields as? [String: String] else { return }
        let cookies = HTTPCookie.cookies(withResponseHeaderFields: fields, for: url)
        update(with: cookies.map(StoredCookie.init), for: provider)
    }

    static func clear(for provider: ProviderID) {
        KeychainStore.deleteToken(for: provider.rawValue)
    }

    /// `Cookie` header value for a request to `url`.
    static func cookieHeader(for provider: ProviderID, url: URL) -> String? {
        guard let host = url.host() else { return nil }
        let matching = cookies(for: provider).filter { $0.matches(host: host) }
        guard !matching.isEmpty else { return nil }
        return matching.map { "\($0.name)=\($0.value)" }.joined(separator: "; ")
    }
}
