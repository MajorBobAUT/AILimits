import Foundation

// Parked: API-key clients for paid API tokens (costs via Admin key, rate limits via regular key).
// Not compiled for now – the app focuses on subscription limits. Define API_KEY_CLIENTS to re-enable
// (also restore `APIKeyKind`, `.openAI` in `ProviderID` and the key settings UI).
#if API_KEY_CLIENTS

/// Reads OpenAI data with just an API key:
/// - **Admin key** (`sk-admin-…`): today's and this week's cost and tokens from the
///   organization Costs and Usage API. Reset times are the provider's UTC bucket boundaries.
/// - **Regular key**: sends a tiny request to a small model and reads the
///   `x-ratelimit-*` response headers (limit, remaining, reset).
nonisolated struct OpenAIClient: AIProviderClient {
    let provider = ProviderID.openAI
    let key: String
    let kind: APIKeyKind
    var dailyBudget: Double?
    var weeklyBudget: Double?

    private static let baseURL = URL(string: "https://api.openai.com/v1")!

    func fetchLimits() async throws -> ProviderLimits {
        let windows = switch kind {
        case .admin: try await fetchUsage()
        case .standard: try await fetchRateLimits()
        }
        return ProviderLimits(provider: provider, windows: windows)
    }

    // MARK: Admin key – costs & usage

    private struct Page<Result: Decodable>: Decodable {
        struct Bucket: Decodable {
            var start_time: TimeInterval
            var end_time: TimeInterval
            var results: [Result]
        }
        var data: [Bucket]
    }

    private struct CostResult: Decodable {
        struct Amount: Decodable { var value: Double }
        var amount: Amount?
    }

    private struct UsageResult: Decodable {
        var input_tokens: Double?
        var output_tokens: Double?
        var total: Double { (input_tokens ?? 0) + (output_tokens ?? 0) }
    }

    private func fetchUsage() async throws -> [LimitWindow] {
        let period = UsagePeriod(now: .now)
        let query = [
            URLQueryItem(name: "start_time", value: String(Int(period.weekStart.timeIntervalSince1970))),
            URLQueryItem(name: "bucket_width", value: "1d"),
            URLQueryItem(name: "limit", value: "7")
        ]

        async let costs: Page<CostResult> = get("organization/costs", query: query)
        async let usage: Page<UsageResult> = get("organization/usage/completions", query: query)
        let (costPage, usagePage) = try await (costs, usage)

        let dayStart = period.dayStart.timeIntervalSince1970
        func cost(_ bucket: Page<CostResult>.Bucket) -> Double {
            bucket.results.compactMap { $0.amount?.value }.reduce(0, +)
        }
        func tokens(_ bucket: Page<UsageResult>.Bucket) -> Double {
            bucket.results.map(\.total).reduce(0, +)
        }
        let todayCost = costPage.data.filter { $0.start_time >= dayStart }.map(cost).reduce(0, +)
        let weekCost = costPage.data.map(cost).reduce(0, +)
        let todayTokens = usagePage.data.filter { $0.start_time >= dayStart }.map(tokens).reduce(0, +)
        let weekTokens = usagePage.data.map(tokens).reduce(0, +)
        let dayEnd = costPage.data.last.map { Date(timeIntervalSince1970: $0.end_time) } ?? period.dayEnd

        return [
            LimitWindow(period: .daily, unit: .usd, used: todayCost, limit: dailyBudget,
                        resetDate: dayEnd, tokenCount: todayTokens),
            LimitWindow(period: .weekly, unit: .usd, used: weekCost, limit: weeklyBudget,
                        resetDate: period.weekEnd, tokenCount: weekTokens)
        ]
    }

    private func get<T: Decodable>(_ path: String, query: [URLQueryItem] = []) async throws -> T {
        var request = URLRequest(url: Self.baseURL.appending(path: path).appending(queryItems: query), timeoutInterval: 15)
        request.setValue("Bearer \(key)", forHTTPHeaderField: "Authorization")
        let (data, response) = try await HTTPClient.send(request)
        if let error = ProviderError(statusCode: response.statusCode) { throw error }
        return try HTTPClient.decoder.decode(T.self, from: data)
    }

    // MARK: Regular key – rate-limit headers

    private struct ModelList: Decodable {
        struct Model: Decodable { var id: String }
        var data: [Model]
    }

    /// Picks the smallest available chat model for the probe request.
    private func probeModel() async throws -> String {
        let models = try await (get("models") as ModelList).data.map(\.id).filter { $0.hasPrefix("gpt-") }
        for marker in ["nano", "mini"] {
            if let model = models.filter({ $0.contains(marker) && !$0.contains("audio") && !$0.contains("realtime") }).sorted().last {
                return model
            }
        }
        return models.sorted().first ?? "gpt-4o-mini"
    }

    private func fetchRateLimits() async throws -> [LimitWindow] {
        var request = URLRequest(url: Self.baseURL.appending(path: "chat/completions"), timeoutInterval: 20)
        request.httpMethod = "POST"
        request.setValue("Bearer \(key)", forHTTPHeaderField: "Authorization")
        request.setValue("application/json", forHTTPHeaderField: "content-type")
        request.httpBody = try JSONSerialization.data(withJSONObject: [
            "model": try await probeModel(),
            "max_completion_tokens": 16,
            "messages": [["role": "user", "content": "."]]
        ])

        let (_, response) = try await HTTPClient.send(request)
        if response.statusCode == 401 || response.statusCode == 403 {
            throw ProviderError(statusCode: response.statusCode) ?? .unauthorized
        }

        let windows = [
            rateLimitWindow(response, unit: .requests, suffix: "requests"),
            rateLimitWindow(response, unit: .tokens, suffix: "tokens")
        ].compactMap { $0 }

        guard !windows.isEmpty else {
            throw ProviderError(statusCode: response.statusCode) ?? .invalidResponse
        }
        return windows
    }

    private func rateLimitWindow(_ response: HTTPURLResponse, unit: LimitUnit, suffix: String) -> LimitWindow? {
        guard let limit = response.doubleHeader("x-ratelimit-limit-\(suffix)"),
              let remaining = response.doubleHeader("x-ratelimit-remaining-\(suffix)") else { return nil }
        // Reset is a duration like "6m0s", "1.5s" or "20ms".
        let reset = response.value(forHTTPHeaderField: "x-ratelimit-reset-\(suffix)")
            .flatMap(HTTPClient.parseGoDuration)
            .map { Date.now.addingTimeInterval($0) }
        return LimitWindow(period: .minute, unit: unit, used: max(limit - remaining, 0), limit: limit, resetDate: reset)
    }
}

// MARK: - API keys

/// The kind of key determines what the app can read.
nonisolated enum APIKeyKind: String, Codable, Sendable {
    /// Organization Admin key: daily/weekly usage and cost reports.
    case admin
    /// Regular API key: current rate limits from the response headers.
    case standard

    /// Detects the key type from its prefix (`sk-ant-admin…` / `sk-admin-…`).
    init?(key: String, provider: ProviderID) {
        let key = key.trimmingCharacters(in: .whitespacesAndNewlines)
        switch provider {
        case .claude:
            guard key.hasPrefix("sk-ant-") else { return nil }
            self = key.hasPrefix("sk-ant-admin") ? .admin : .standard
        case .openAI:
            guard key.hasPrefix("sk-") else { return nil }
            self = key.hasPrefix("sk-admin-") ? .admin : .standard
        }
    }

    var title: String {
        switch self {
        case .admin: String(localized: "Admin Key · Usage & Costs")
        case .standard: String(localized: "API Key · Rate Limits")
        }
    }
}

#endif
