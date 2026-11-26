import Foundation

/// Reads Google AI Pro (Gemini) usage limits with the Google web session.
///
/// Uses the same request as gemini.google.com → Settings → Account → Usage limits: a GraphQL
/// query (`getUsageInfo`) returning the pools `GXU_FIVE_HOURLY` and `GXU_WEEKLY`, each with
/// `percentageUsed` and `gxu.windowRefreshesAt` as reported by Google. Unofficial – the
/// persisted query signature may change with Gemini web updates.
nonisolated struct GeminiWebClient: AIProviderClient {
    let provider = ProviderID.gemini

    private static let usageURL: URL = {
        let signature = "2/oee4e7iJB+YlSRDtGuxpv36rfWVddgii370z2JvCuVM="
        let variables = #"{"g1Request":{"entrypoints":["GEMINI_USAGE_SETTINGS_UPGRADE_BANNER","GEMINI_USAGE_SETTINGS_AI_CREDITS_UPSELL_CARD","GEMINI_USAGE_SETTINGS_UPGRADE_AND_CREDITS_BANNER"]},"workspaceRequest":{"recommendationsForSurfaceRequests":[{"recommendationSurface":{"rpOnramp":"GEMINI_CHAT_USAGE_LIMITS_UPSELL","version":"1"},"maxRecommendationCount":1}]}}"#
        // Strict encoding: `+`, `/` and `=` in the signature must be percent-encoded too.
        let unreserved = CharacterSet.alphanumerics.union(CharacterSet(charactersIn: "-._~"))
        func encode(_ value: String) -> String { value.addingPercentEncoding(withAllowedCharacters: unreserved) ?? value }
        return URL(string: "https://gemini.google.com/_/BardChatUi/graphql/schemas/GEMINI_WEB_GRAPHQL/executeQuery"
                   + "?query_signature=\(encode(signature))&variables=\(encode(variables))")!
    }()

    func fetchLimits() async throws -> ProviderLimits {
        guard SessionStore.hasSession(for: provider) else { throw ProviderError.notLoggedIn }

        var request = URLRequest(url: Self.usageURL, timeoutInterval: 20)
        request.setValue("*/*", forHTTPHeaderField: "Accept")
        request.setValue("1", forHTTPHeaderField: "x-same-domain")
        if let cookie = SessionStore.cookieHeader(for: provider, url: Self.usageURL) {
            request.setValue(cookie, forHTTPHeaderField: "Cookie")
        }
        request.httpShouldHandleCookies = false

        let (data, response) = try await HTTPClient.send(request)
        SessionStore.merge(responseHeadersOf: response, for: provider)
        switch response.statusCode {
        case 200..<300: break
        case 401, 403: throw ProviderError.unauthorized
        default: throw ProviderError(statusCode: response.statusCode) ?? .invalidResponse
        }

        let text = String(decoding: data, as: UTF8.self)
        let windows = [
            Self.window(in: text, pool: "GXU_FIVE_HOURLY", period: .session),
            Self.window(in: text, pool: "GXU_WEEKLY", period: .weekly)
        ].compactMap { $0 }

        guard !windows.isEmpty else {
            // A login page or an empty payload means the session is no longer valid.
            throw text.contains("getUsageInfo") ? ProviderError.invalidResponse : ProviderError.unauthorized
        }
        return ProviderLimits(provider: provider, windows: windows)
    }

    /// The response is a stream of JSON chunks (incremental delivery), so the pools are read with a
    /// tolerant pattern instead of decoding the whole document.
    private static func window(in text: String, pool: String, period: LimitPeriod) -> LimitWindow? {
        let pattern = #""poolType"\s*:\s*"\#(pool)"\s*,\s*"percentageUsed"\s*:\s*([0-9.eE+-]+)\s*,\s*"gxu"\s*:\s*\{\s*"windowRefreshesAt"\s*:\s*"([^"]+)""#
        guard let regex = try? NSRegularExpression(pattern: pattern),
              let match = regex.firstMatch(in: text, range: NSRange(text.startIndex..., in: text)),
              let valueRange = Range(match.range(at: 1), in: text),
              let dateRange = Range(match.range(at: 2), in: text),
              let fraction = Double(text[valueRange]) else { return nil }
        // `percentageUsed` is a fraction between 0 and 1.
        return LimitWindow(period: period, unit: .percent, used: min(max(fraction, 0), 1) * 100, limit: 100,
                           resetDate: HTTPClient.parseRFC3339(String(text[dateRange])))
    }
}
