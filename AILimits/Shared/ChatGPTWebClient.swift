import Foundation

/// Reads the Codex usage limits of a ChatGPT subscription with the chatgpt.com web session.
///
/// Uses the same requests as chatgpt.com → Codex → Settings → Usage: `GET /api/auth/session` returns
/// a short-lived access token for the session cookies, `GET /backend-api/wham/usage` then returns up
/// to two windows, each with `used_percent`, `limit_window_seconds` and `reset_at`. These are Codex
/// limits; ChatGPT doesn't report chat message limits. Unofficial – may change without notice.
nonisolated struct ChatGPTWebClient: AIProviderClient {
    let provider = ProviderID.chatGPT

    private static let sessionURL = URL(string: "https://chatgpt.com/api/auth/session")!
    private static let usageURL = URL(string: "https://chatgpt.com/backend-api/wham/usage")!

    /// Without a cache or cookie store, so the access token only ever exists in memory.
    private static let urlSession: URLSession = {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.urlCache = nil
        configuration.httpCookieStorage = nil
        return URLSession(configuration: configuration)
    }()

    struct WebSession: Equatable {
        var accessToken: String
        var accountID: String?
    }

    func fetchLimits() async throws -> ProviderLimits {
        guard SessionStore.hasSession(for: provider) else { throw ProviderError.notLoggedIn }

        let (sessionData, sessionResponse) = try await send(URLRequest(url: Self.sessionURL, timeoutInterval: 12))
        try Self.validate(sessionResponse)
        let session = try Self.webSession(from: sessionData)
        // Only a signed-in response may renew the stored cookies; a signed-out one clears them.
        SessionStore.merge(responseHeadersOf: sessionResponse, for: provider)

        var request = URLRequest(url: Self.usageURL, timeoutInterval: 12)
        request.setValue("Bearer \(session.accessToken)", forHTTPHeaderField: "Authorization")
        if let accountID = session.accountID {
            request.setValue(accountID, forHTTPHeaderField: "ChatGPT-Account-Id")
        }
        let (data, response) = try await send(request)
        try Self.validate(response)
        return ProviderLimits(provider: provider, windows: try Self.windows(from: data))
    }

    private func send(_ request: URLRequest) async throws -> (Data, HTTPURLResponse) {
        var request = request
        request.setValue("application/json", forHTTPHeaderField: "Accept")
        if let url = request.url, let cookie = SessionStore.cookieHeader(for: provider, url: url) {
            request.setValue(cookie, forHTTPHeaderField: "Cookie")
        }
        request.httpShouldHandleCookies = false
        let (data, response) = try await Self.urlSession.data(for: request)
        guard let http = response as? HTTPURLResponse else { throw ProviderError.invalidResponse }
        return (data, http)
    }

    // MARK: Decoding

    /// 401 means the session is over. 403 can also be a bot check (an HTML challenge page), so it
    /// must not ask the user to sign in again.
    static func validate(_ response: HTTPURLResponse) throws {
        if let error = ProviderError(statusCode: response.statusCode) { throw error }
    }

    /// A signed-out session is an empty JSON object without an access token.
    static func webSession(from data: Data) throws -> WebSession {
        guard let root = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else {
            throw ProviderError.invalidResponse
        }
        guard let token = root["accessToken"] as? String, !token.isEmpty else { throw ProviderError.unauthorized }
        let accountID = (root["account"] as? [String: Any])?["id"] as? String
        return WebSession(accessToken: token, accountID: accountID.flatMap { $0.isEmpty ? nil : $0 })
    }

    /// Reads the windows by their length, since plans differ in which slot holds which window.
    static func windows(from data: Data, now: Date = .now) throws -> [LimitWindow] {
        guard let root = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              root.keys.contains("rate_limit") || root.keys.contains("plan_type") else {
            throw ProviderError.invalidResponse
        }
        let rateLimit = root["rate_limit"] as? [String: Any]
        let slots = ["primary_window", "secondary_window"].compactMap { rateLimit?[$0] as? [String: Any] }
        var windows: [LimitWindow] = []
        for slot in slots {
            guard let used = number(slot["used_percent"]),
                  let period = number(slot["limit_window_seconds"]).flatMap(period(forSeconds:)),
                  !windows.contains(where: { $0.period == period }) else { continue }
            let resetDate = number(slot["reset_at"]).flatMap { $0 > 0 ? Date(timeIntervalSince1970: $0) : nil }
                ?? number(slot["reset_after_seconds"]).map { now.addingTimeInterval($0) }
            windows.append(LimitWindow(period: period, unit: .percent, used: min(max(used, 0), 100), limit: 100,
                                       resetDate: resetDate, group: "Codex"))
        }
        if windows.isEmpty {
            // Windows in an unknown format are our problem; none at all means the plan has no Codex limits.
            throw slots.isEmpty ? ProviderError.noUsageLimits : ProviderError.invalidResponse
        }
        return windows
    }

    private static func period(forSeconds seconds: Double) -> LimitPeriod? {
        switch seconds / 3_600 {
        case 4...6: .session
        case 23...25: .daily
        case (6 * 24)...(8 * 24): .weekly
        case (27 * 24)...(32 * 24): .monthly
        default: nil
        }
    }

    private static func number(_ value: Any?) -> Double? {
        (value as? NSNumber)?.doubleValue ?? (value as? String).flatMap(Double.init)
    }
}
