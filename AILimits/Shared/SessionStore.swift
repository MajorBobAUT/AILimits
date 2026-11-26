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

    /// Cookies whose presence means the user is signed in.
    nonisolated var sessionCookieNames: Set<String> {
        switch self {
        case .claude: ["sessionKey"]
        case .chatGPT: ["__Secure-next-auth.session-token"]
        case .gemini: ["__Secure-1PSID"]
        case .antigravity: ["__Secure-1PSID"]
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
        let domain = domain.hasPrefix(".") ? String(domain.dropFirst()) : domain
        return host == domain || host.hasSuffix("." + domain)
    }
}

/// Keeps the signed-in web session of each provider in the Keychain (shared with the widget).
nonisolated enum SessionStore {
    static func save(_ cookies: [HTTPCookie], for provider: ProviderID) {
        // Keep only cookies of the provider's own domains (e.g. ".claude.ai", "chatgpt.com").
        let relevant = cookies.filter { cookie in
            let cookieDomain = cookie.domain.hasPrefix(".") ? String(cookie.domain.dropFirst()) : cookie.domain
            return provider.cookieDomains.contains { cookieDomain == $0 || cookieDomain.hasSuffix("." + $0) }
        }
        .map(StoredCookie.init)
        guard let data = try? JSONEncoder().encode(relevant), let json = String(data: data, encoding: .utf8) else { return }
        KeychainStore.setToken(json, for: provider)
    }

    static func cookies(for provider: ProviderID) -> [StoredCookie] {
        guard let json = KeychainStore.token(for: provider), let data = json.data(using: .utf8),
              let cookies = try? JSONDecoder().decode([StoredCookie].self, from: data) else { return [] }
        return cookies.filter { !$0.isExpired }
    }

    static func hasSession(for provider: ProviderID) -> Bool {
        let names = provider.sessionCookieNames
        return cookies(for: provider).contains { names.contains($0.name) }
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
        KeychainStore.setToken(json, for: provider)
    }

    /// Keeps rotating session cookies (Google renews them frequently) by taking over `Set-Cookie` headers.
    static func merge(responseHeadersOf response: HTTPURLResponse, for provider: ProviderID) {
        guard let url = response.url,
              let fields = response.allHeaderFields as? [String: String] else { return }
        let cookies = HTTPCookie.cookies(withResponseHeaderFields: fields, for: url)
        update(with: cookies.map(StoredCookie.init), for: provider)
    }

    static func clear(for provider: ProviderID) {
        KeychainStore.deleteToken(for: provider)
    }

    /// `Cookie` header value for a request to `url`.
    static func cookieHeader(for provider: ProviderID, url: URL) -> String? {
        guard let host = url.host() else { return nil }
        let matching = cookies(for: provider).filter { $0.matches(host: host) }
        guard !matching.isEmpty else { return nil }
        return matching.map { "\($0.name)=\($0.value)" }.joined(separator: "; ")
    }
}
