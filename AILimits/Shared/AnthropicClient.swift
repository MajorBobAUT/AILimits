import Foundation

// Parked: API-key clients for paid API tokens (costs via Admin key, rate limits via regular key).
// Not compiled for now – the app focuses on subscription limits. Define API_KEY_CLIENTS to re-enable
// (also restore `APIKeyKind`, `.openAI` in `ProviderID` and the key settings UI).
#if API_KEY_CLIENTS

/// Reads Claude data with just an API key:
/// - **Admin key** (`sk-ant-admin…`): today's and this week's cost and tokens from the
///   Usage & Cost Admin API. Reset times are the provider's UTC bucket boundaries.
/// - **Regular key**: sends a 1-token request to the cheapest model and reads the
///   `anthropic-ratelimit-*` response headers (limit, remaining, reset).
nonisolated struct AnthropicClient: AIProviderClient {
    let provider = ProviderID.claude
    let key: String
    let kind: APIKeyKind
    var dailyBudget: Double?
    var weeklyBudget: Double?

    private static let baseURL = URL(string: "https://api.anthropic.com/v1")!
    private static let apiVersion = "2023-06-01"
    /// Cheapest model, used only for the rate-limit probe.
    private static let probeModel = "claude-haiku-4-5"

    func fetchLimits() async throws -> ProviderLimits {
        let windows = switch kind {
        case .admin: try await fetchUsage()
        case .standard: try await fetchRateLimits()
        }
        return ProviderLimits(provider: provider, windows: windows)
    }

    // MARK: Admin key – usage & cost reports

    private struct Report<Result: Decodable>: Decodable {
        struct Bucket: Decodable {
            var starting_at: Date
            var ending_at: Date
            var results: [Result]
        }
        var data: [Bucket]
    }

    private struct CostResult: Decodable {
        /// Cents as a decimal string, e.g. "123.45" = $1.23.
        var amount: String
    }

    private struct UsageResult: Decodable {
        struct CacheCreation: Decodable {
            var ephemeral_1h_input_tokens: Double?
            var ephemeral_5m_input_tokens: Double?
        }
        var uncached_input_tokens: Double?
        var cache_read_input_tokens: Double?
        var cache_creation: CacheCreation?
        var output_tokens: Double?

        var total: Double {
            (uncached_input_tokens ?? 0) + (cache_read_input_tokens ?? 0) + (output_tokens ?? 0)
                + (cache_creation?.ephemeral_1h_input_tokens ?? 0) + (cache_creation?.ephemeral_5m_input_tokens ?? 0)
        }
    }

    private func fetchUsage() async throws -> [LimitWindow] {
        let period = UsagePeriod(now: .now)
        let query = [
            URLQueryItem(name: "starting_at", value: period.weekStart.ISO8601Format()),
            URLQueryItem(name: "ending_at", value: period.dayEnd.ISO8601Format()),
            URLQueryItem(name: "bucket_width", value: "1d"),
            URLQueryItem(name: "limit", value: "7")
        ]

        async let costs: Report<CostResult> = get("organizations/cost_report", query: query)
        async let usage: Report<UsageResult> = get("organizations/usage_report/messages", query: query)
        let (costReport, usageReport) = try await (costs, usage)

        func cost(_ bucket: Report<CostResult>.Bucket) -> Double {
            bucket.results.compactMap { Double($0.amount) }.reduce(0, +) / 100
        }
        func tokens(_ bucket: Report<UsageResult>.Bucket) -> Double {
            bucket.results.map(\.total).reduce(0, +)
        }
        let todayCost = costReport.data.filter { $0.starting_at >= period.dayStart }.map(cost).reduce(0, +)
        let weekCost = costReport.data.map(cost).reduce(0, +)
        let todayTokens = usageReport.data.filter { $0.starting_at >= period.dayStart }.map(tokens).reduce(0, +)
        let weekTokens = usageReport.data.map(tokens).reduce(0, +)

        return [
            LimitWindow(period: .daily, unit: .usd, used: todayCost, limit: dailyBudget,
                        resetDate: costReport.data.last?.ending_at ?? period.dayEnd, tokenCount: todayTokens),
            LimitWindow(period: .weekly, unit: .usd, used: weekCost, limit: weeklyBudget,
                        resetDate: period.weekEnd, tokenCount: weekTokens)
        ]
    }

    private func get<T: Decodable>(_ path: String, query: [URLQueryItem]) async throws -> T {
        var request = URLRequest(url: Self.baseURL.appending(path: path).appending(queryItems: query), timeoutInterval: 15)
        request.setValue(key, forHTTPHeaderField: "x-api-key")
        request.setValue(Self.apiVersion, forHTTPHeaderField: "anthropic-version")
        let (data, response) = try await HTTPClient.send(request)
        if let error = ProviderError(statusCode: response.statusCode) { throw error }
        return try HTTPClient.decoder.decode(T.self, from: data)
    }

    // MARK: Regular key – rate-limit headers

    private func fetchRateLimits() async throws -> [LimitWindow] {
        var request = URLRequest(url: Self.baseURL.appending(path: "messages"), timeoutInterval: 15)
        request.httpMethod = "POST"
        request.setValue(key, forHTTPHeaderField: "x-api-key")
        request.setValue(Self.apiVersion, forHTTPHeaderField: "anthropic-version")
        request.setValue("application/json", forHTTPHeaderField: "content-type")
        request.httpBody = try JSONSerialization.data(withJSONObject: [
            "model": Self.probeModel,
            "max_tokens": 1,
            "messages": [["role": "user", "content": "."]]
        ])

        let (_, response) = try await HTTPClient.send(request)
        if response.statusCode == 401 || response.statusCode == 403 {
            throw ProviderError(statusCode: response.statusCode) ?? .unauthorized
        }

        // Headers are also present on a 429, which is exactly when they're most interesting.
        let windows = [
            rateLimitWindow(response, unit: .requests, prefix: "anthropic-ratelimit-requests"),
            rateLimitWindow(response, unit: .tokens, prefix: "anthropic-ratelimit-tokens")
                ?? rateLimitWindow(response, unit: .tokens, prefix: "anthropic-ratelimit-input-tokens")
        ].compactMap { $0 }

        guard !windows.isEmpty else {
            throw ProviderError(statusCode: response.statusCode) ?? .invalidResponse
        }
        return windows
    }

    private func rateLimitWindow(_ response: HTTPURLResponse, unit: LimitUnit, prefix: String) -> LimitWindow? {
        guard let limit = response.doubleHeader("\(prefix)-limit"),
              let remaining = response.doubleHeader("\(prefix)-remaining") else { return nil }
        let reset = response.value(forHTTPHeaderField: "\(prefix)-reset").flatMap(HTTPClient.parseRFC3339)
        return LimitWindow(period: .minute, unit: unit, used: max(limit - remaining, 0), limit: limit, resetDate: reset)
    }
}

#endif
