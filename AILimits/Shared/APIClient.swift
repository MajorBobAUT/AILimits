import Foundation

// MARK: - Transport

/// Sends API-key requests. Separate from the web-session requests: no cookies, no cache, and no
/// redirects to other hosts, so a key never leaves the provider it belongs to.
nonisolated enum APITransport {
    typealias Send = @Sendable (URLRequest) async throws -> (Data, HTTPURLResponse)

    static let live: Send = { request in
        let (data, response) = try await session.data(for: request)
        guard let http = response as? HTTPURLResponse else { throw ProviderError.invalidResponse }
        return (data, http)
    }

    private static let session: URLSession = {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.httpCookieStorage = nil
        configuration.urlCache = nil
        configuration.timeoutIntervalForRequest = 15
        return URLSession(configuration: configuration, delegate: SameHostRedirects(), delegateQueue: nil)
    }()

    private final class SameHostRedirects: NSObject, URLSessionTaskDelegate {
        func urlSession(_ session: URLSession, task: URLSessionTask, willPerformHTTPRedirection response: HTTPURLResponse,
                        newRequest request: URLRequest, completionHandler: @escaping (URLRequest?) -> Void) {
            let isSameHost = request.url?.scheme == "https" && request.url?.host() == task.originalRequest?.url?.host()
            completionHandler(isSameHost ? request : nil)
        }
    }
}

/// A number the provider sends either as JSON number or as decimal string.
nonisolated struct FlexibleDouble: Decodable, Sendable {
    let value: Double

    init(from decoder: any Decoder) throws {
        let container = try decoder.singleValueContainer()
        if let number = try? container.decode(Double.self) {
            value = number
        } else if let number = Double(try container.decode(String.self)) {
            value = number
        } else {
            throw DecodingError.dataCorruptedError(in: container, debugDescription: "Not a number")
        }
    }
}

// MARK: - Client

/// Reads the values one API key gives access to. Every endpoint is documented by its provider;
/// the documentation page is linked at each provider's method.
nonisolated struct APIClient: AIProviderClient {
    let connection: APIConnection
    let key: String
    var send: APITransport.Send = APITransport.live
    var now: Date = .now

    func fetchLimits() async throws -> ProviderLimits {
        // Keys are plain ASCII tokens. Anything else is a paste mistake and must not end up in a header.
        guard !key.isEmpty, key.utf8.allSatisfy({ (0x21...0x7E).contains($0) }) else { throw ProviderError.invalidKey }

        var limits = switch connection.provider {
        case .openAI: connection.keyKind == .admin ? try await openAICosts() : try await openAIRateLimits()
        case .anthropic: connection.keyKind == .admin ? try await anthropicCosts() : try await anthropicRateLimits()
        case .openRouter: try await openRouter()
        case .xAI: try await xAI()
        case .mistral: try await mistral()
        case .deepSeek: try await deepSeek()
        case .groq: try await groqRateLimits()
        case .kimi: try await kimi()
        case .miniMax: try await miniMax()
        case .gitHubCopilot: try await gitHubCopilot()
        case .huggingFace: try await huggingFace()
        case .vercel: try await vercel()
        case .together: try await together()
        case .fireworks: try await fireworks()
        case .deepInfra: try await deepInfra()
        case .novita: try await novita()
        case .elevenLabs: try await elevenLabs()
        case .stability: try await stability()
        }
        guard !limits.windows.isEmpty else { throw ProviderError.noUsageData }

        // The user's own budget only fills in where the provider reports no limit.
        if let budget = connection.monthlyBudget, budget > 0,
           let index = limits.windows.firstIndex(where: { $0.period == .monthly && $0.limit == nil }) {
            limits.windows[index].limit = budget
        }
        return limits
    }

    // MARK: Requests

    private func request(_ url: String, query: [URLQueryItem] = [], headers: [String: String]? = nil, body: Data? = nil) throws -> URLRequest {
        guard var url = URL(string: url), url.scheme == "https" else { throw ProviderError.accountNotFound }
        if !query.isEmpty { url.append(queryItems: query) }
        var request = URLRequest(url: url, timeoutInterval: 15)
        for (name, value) in headers ?? ["Authorization": "Bearer \(key)"] {
            request.setValue(value, forHTTPHeaderField: name)
        }
        request.setValue("application/json", forHTTPHeaderField: "Accept")
        if let body {
            request.httpMethod = "POST"
            request.httpBody = body
            request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        }
        return request
    }

    private func get<T: Decodable>(_ url: String, query: [URLQueryItem] = [], headers: [String: String]? = nil) async throws -> T {
        let (data, response) = try await send(request(url, query: query, headers: headers))
        if let error = ProviderError(apiStatusCode: response.statusCode) { throw error }
        return try HTTPClient.decoder.decode(T.self, from: data)
    }

    private var period: UsagePeriod { UsagePeriod(now: now) }

    private func balance(_ amount: Double, currency: String? = nil, group: String? = nil) -> LimitWindow {
        LimitWindow(period: .balance, unit: .money, used: amount, group: group, currency: currency)
    }

    private func spend(_ period: LimitPeriod, _ amount: Double, limit: Double? = nil, resetDate: Date?, currency: String? = nil) -> LimitWindow {
        LimitWindow(period: period, unit: .money, used: amount, limit: limit, resetDate: resetDate, currency: currency)
    }
}

// MARK: - OpenAI

/// https://developers.openai.com/api/reference/resources/admin/subresources/organization/subresources/usage/methods/costs
/// https://developers.openai.com/api/docs/guides/rate-limits
nonisolated extension APIClient {
    private struct OpenAICostPage: Decodable {
        struct Bucket: Decodable {
            struct Result: Decodable {
                struct Amount: Decodable { var value: FlexibleDouble; var currency: String? }
                var amount: Amount?
            }
            var start_time: TimeInterval
            var results: [Result]
        }
        var data: [Bucket]
    }

    private func openAICosts() async throws -> ProviderLimits {
        let page: OpenAICostPage = try await get("https://api.openai.com/v1/organization/costs", query: [
            URLQueryItem(name: "start_time", value: String(Int(period.monthStart.timeIntervalSince1970))),
            URLQueryItem(name: "bucket_width", value: "1d"),
            URLQueryItem(name: "limit", value: "31")
        ])
        func total(_ buckets: [OpenAICostPage.Bucket]) -> Double {
            buckets.flatMap(\.results).compactMap { $0.amount?.value.value }.reduce(0, +)
        }
        let today = page.data.filter { $0.start_time >= period.dayStart.timeIntervalSince1970 }
        return ProviderLimits(windows: [
            spend(.daily, total(today), resetDate: period.dayEnd),
            spend(.monthly, total(page.data), resetDate: period.monthEnd)
        ])
    }

    private struct ModelList: Decodable {
        struct Model: Decodable { var id: String }
        var data: [Model]
    }

    private func openAIRateLimits() async throws -> ProviderLimits {
        let models: ModelList = try await get("https://api.openai.com/v1/models")
        let chat = models.data.map(\.id).filter { id in
            id.hasPrefix("gpt-") && !["audio", "realtime", "image", "transcribe", "tts", "search", "codex"].contains(where: id.contains)
        }.sorted()
        guard let model = chat.last(where: { $0.contains("nano") }) ?? chat.last(where: { $0.contains("mini") }) ?? chat.first else {
            throw ProviderError.missingPermission
        }
        return try await probe("https://api.openai.com/v1/chat/completions", body: [
            "model": model, "max_completion_tokens": 16, "messages": [["role": "user", "content": "."]]
        ], model: model) { [
            rateLimit($0, unit: .requests, name: "requests", period: .minute),
            rateLimit($0, unit: .tokens, name: "tokens", period: .minute)
        ] }
    }
}

// MARK: - Anthropic

/// https://platform.claude.com/docs/en/manage-claude/usage-cost-analytics-api
/// https://platform.claude.com/docs/en/api/rate-limits
nonisolated extension APIClient {
    private struct AnthropicCostReport: Decodable {
        struct Row: Decodable {
            struct Cost: Decodable { var amount: FlexibleDouble; var currency: String? }
            var starting_at: Date
            var cost: Cost
        }
        var data: [Row]
        var data_refreshed_at: Date?
    }

    private var anthropicHeaders: [String: String] {
        ["x-api-key": key, "anthropic-version": "2026-10-21"]
    }

    private func anthropicCosts() async throws -> ProviderLimits {
        var headers = anthropicHeaders
        headers["anthropic-beta"] = "analytics-usage-cost-2026-08-24"
        let report: AnthropicCostReport = try await get("https://api.anthropic.com/v1/organizations/analytics/cost", query: [
            URLQueryItem(name: "starting_at", value: period.monthStart.ISO8601Format()),
            URLQueryItem(name: "ending_at", value: period.dayEnd.ISO8601Format()),
            URLQueryItem(name: "time_bucket_width", value: "1d"),
            URLQueryItem(name: "order_by", value: "time"),
            URLQueryItem(name: "limit", value: "1000")
        ], headers: headers)
        // Amounts are fractional cents as decimal strings, e.g. "41280.000000" = $412.80.
        func total(_ rows: [AnthropicCostReport.Row]) -> Double { rows.map(\.cost.amount.value).reduce(0, +) / 100 }

        var windows = [spend(.monthly, total(report.data), resetDate: period.monthEnd)]
        // Costs arrive hours late. Without data for today yet, "$0.00 today" would be wrong.
        if let refreshed = report.data_refreshed_at, refreshed > period.dayStart {
            windows.append(spend(.daily, total(report.data.filter { $0.starting_at >= period.dayStart }), resetDate: period.dayEnd))
        }
        return ProviderLimits(windows: windows)
    }

    private func anthropicRateLimits() async throws -> ProviderLimits {
        // Newest models come first; Haiku is the cheapest family.
        let models: ModelList = try await get("https://api.anthropic.com/v1/models", query: [URLQueryItem(name: "limit", value: "100")],
                                              headers: anthropicHeaders)
        guard let model = models.data.first(where: { $0.id.contains("haiku") })?.id ?? models.data.last?.id else {
            throw ProviderError.missingPermission
        }
        return try await probe("https://api.anthropic.com/v1/messages", headers: anthropicHeaders, body: [
            "model": model, "max_tokens": 1, "messages": [["role": "user", "content": "."]]
        ], model: model) { response in
            func window(_ unit: LimitUnit, _ name: String) -> LimitWindow? {
                guard let limit = response.doubleHeader("anthropic-ratelimit-\(name)-limit"),
                      let remaining = response.doubleHeader("anthropic-ratelimit-\(name)-remaining") else { return nil }
                let reset = response.value(forHTTPHeaderField: "anthropic-ratelimit-\(name)-reset").flatMap(HTTPClient.parseRFC3339)
                return LimitWindow(period: .minute, unit: unit, used: max(limit - remaining, 0), limit: limit, resetDate: reset)
            }
            return [window(.requests, "requests"), window(.tokens, "tokens") ?? window(.tokens, "input-tokens")]
        }
    }
}

// MARK: - Rate-limit probes

nonisolated extension APIClient {
    /// Sends one tiny, billed model request and reads the rate limits from the response headers.
    private func probe(_ url: String, headers: [String: String]? = nil, body: [String: Any], model: String,
                                   windows: (HTTPURLResponse) -> [LimitWindow?]) async throws -> ProviderLimits {
        let (_, response) = try await send(request(url, headers: headers, body: JSONSerialization.data(withJSONObject: body)))
        // The headers are also present on a 429, which is exactly when they're most interesting.
        let found = windows(response).compactMap { $0 }
        if response.statusCode != 429 || found.isEmpty, let error = ProviderError(apiStatusCode: response.statusCode) { throw error }
        return ProviderLimits(windows: found, note: model)
    }

    /// `x-ratelimit-*` headers as used by OpenAI and Groq; the reset is a duration like "2m59.56s".
    private func rateLimit(_ response: HTTPURLResponse, unit: LimitUnit, name: String, period: LimitPeriod) -> LimitWindow? {
        guard let limit = response.doubleHeader("x-ratelimit-limit-\(name)"),
              let remaining = response.doubleHeader("x-ratelimit-remaining-\(name)") else { return nil }
        let reset = response.value(forHTTPHeaderField: "x-ratelimit-reset-\(name)")
            .flatMap(HTTPClient.parseGoDuration)
            .map { now.addingTimeInterval($0) }
        return LimitWindow(period: period, unit: unit, used: max(limit - remaining, 0), limit: limit, resetDate: reset)
    }

    /// https://console.groq.com/docs/rate-limits – requests are counted per day, tokens per minute.
    private func groqRateLimits() async throws -> ProviderLimits {
        let models: ModelList = try await get("https://api.groq.com/openai/v1/models")
        let chat = models.data.map(\.id).filter { id in !["whisper", "tts", "guard", "orpheus"].contains(where: id.contains) }.sorted()
        guard let model = chat.first(where: { $0.contains("instant") }) ?? chat.first(where: { $0.contains("20b") }) ?? chat.first else {
            throw ProviderError.missingPermission
        }
        return try await probe("https://api.groq.com/openai/v1/chat/completions", body: [
            "model": model, "max_completion_tokens": 1, "messages": [["role": "user", "content": "."]]
        ], model: model) { [
            rateLimit($0, unit: .requests, name: "requests", period: .daily),
            rateLimit($0, unit: .tokens, name: "tokens", period: .minute)
        ] }
    }
}

// MARK: - OpenRouter

/// https://openrouter.ai/docs/api/reference/limits
nonisolated extension APIClient {
    private struct OpenRouterKey: Decodable {
        struct Info: Decodable {
            struct FreeRequests: Decodable { var limit: Double?; var used: Double? }
            var limit: Double?
            var limit_remaining: Double?
            var limit_reset: String?
            var usage_monthly: Double?
            var is_free_tier: Bool?
            var free_model_daily_requests: FreeRequests?
        }
        var data: Info
    }

    private struct OpenRouterCredits: Decodable {
        struct Info: Decodable { var total_credits: Double; var total_usage: Double }
        var data: Info
    }

    private func openRouter() async throws -> ProviderLimits {
        let info = try await (get("https://openrouter.ai/api/v1/key") as OpenRouterKey).data
        var windows: [LimitWindow] = []

        // Keys of organization members may not read the account credits; their own values still count.
        do {
            let credits = try await (get("https://openrouter.ai/api/v1/credits") as OpenRouterCredits).data
            windows.append(balance(credits.total_credits - credits.total_usage))
        } catch ProviderError.missingPermission {}

        if let limit = info.limit, let remaining = info.limit_remaining {
            let (limitPeriod, reset): (LimitPeriod, Date?) = switch info.limit_reset {
            case "daily": (.daily, period.dayEnd)
            case "weekly": (.weekly, period.weekEnd)
            case "monthly": (.monthly, period.monthEnd)
            default: (.total, nil)
            }
            windows.append(spend(limitPeriod, max(limit - remaining, 0), limit: limit, resetDate: reset))
        }
        if let usage = info.usage_monthly, !windows.contains(where: { $0.period == .monthly }) {
            windows.append(spend(.monthly, usage, resetDate: period.monthEnd))
        }
        if info.is_free_tier == true, let free = info.free_model_daily_requests, let limit = free.limit, let used = free.used {
            windows.append(LimitWindow(period: .daily, unit: .requests, used: used, limit: limit, resetDate: period.dayEnd))
        }
        return ProviderLimits(windows: windows)
    }
}

// MARK: - xAI

/// https://docs.x.ai/developers/rest-api-reference/management/billing – amounts are US cents.
nonisolated extension APIClient {
    private struct Cents: Decodable { var val: FlexibleDouble }

    private struct XAIBalance: Decodable { var total: Cents }

    private struct XAIInvoicePreview: Decodable {
        struct Invoice: Decodable { var amountBeforeVat: FlexibleDouble? }
        var coreInvoice: Invoice
        var effectiveSpendingLimit: FlexibleDouble?
    }

    private func xAI() async throws -> ProviderLimits {
        // The ID becomes part of the path, so accept nothing but a UUID.
        guard let teamID = connection.accountID.flatMap(UUID.init(uuidString:))?.uuidString.lowercased() else { throw ProviderError.accountNotFound }
        let base = "https://management-api.x.ai/v1/billing/teams/\(teamID)"
        do {
            async let prepaid: XAIBalance = get("\(base)/prepaid/balance")
            async let preview: XAIInvoicePreview = get("\(base)/postpaid/invoice/preview")
            let (balance, invoice) = try await (prepaid, preview)

            // Purchases are booked as negative amounts: a total of -1000 means $10.00 of credit.
            var windows = [self.balance(0 - balance.total.val.value / 100)]
            let spent = (invoice.coreInvoice.amountBeforeVat?.value ?? 0) / 100
            let limit = (invoice.effectiveSpendingLimit?.value ?? 0) / 100
            if spent > 0 || limit > 0 {
                windows.append(spend(.monthly, spent, limit: limit > 0 ? limit : nil, resetDate: period.monthEnd))
            }
            return ProviderLimits(windows: windows)
        } catch ProviderError.server(statusCode: 404) {
            throw ProviderError.accountNotFound
        }
    }
}

// MARK: - Mistral

/// https://docs.mistral.ai/api/endpoint/beta/billing
nonisolated extension APIClient {
    private struct MistralBudget: Decodable {
        struct Detail: Decodable {
            var usage_percentage: FlexibleDouble
            var initial_budget: FlexibleDouble
            var currency: String?
            var reset_at: Date?
        }
        var api_budget: Detail
        var vibe_budget: Detail
    }

    private struct MistralSpendingLimits: Decodable {
        struct Limit: Decodable {
            var amount: FlexibleDouble
            var used: FlexibleDouble
            var currency: String?
            var period: String
            var period_count: FlexibleDouble?
            var resets_at: Date?
        }
        struct Key: Decodable { var limits: [Limit] }
        var api_keys: [Key]
    }

    private func mistral() async throws -> ProviderLimits {
        var windows: [LimitWindow] = []
        var denied: ProviderError?
        do {
            let budget: MistralBudget = try await get("https://api.mistral.ai/v1/billing/budget")
            for (group, detail) in [("API", budget.api_budget), ("Vibe", budget.vibe_budget)] where detail.initial_budget.value > 0 {
                let limit = detail.initial_budget.value
                windows.append(LimitWindow(period: .monthly, unit: .money, used: limit * detail.usage_percentage.value / 100, limit: limit,
                                           resetDate: detail.reset_at, group: group, currency: detail.currency))
            }
        } catch ProviderError.missingPermission {
            // Members without an own budget: the key's own limits may still be readable.
            denied = .missingPermission
        }

        do {
            let limits: MistralSpendingLimits = try await get("https://api.mistral.ai/v1/billing/spending-limits/me")
            for limit in limits.api_keys.flatMap(\.limits) where (limit.period_count?.value ?? 1) == 1 {
                let limitPeriod: LimitPeriod? = switch limit.period {
                case "day": .daily
                case "week": .weekly
                case "month": .monthly
                case "none": .total
                default: nil
                }
                guard let limitPeriod else { continue }
                let window = LimitWindow(period: limitPeriod, unit: .money, used: limit.used.value, limit: limit.amount.value,
                                         resetDate: limit.resets_at, group: String(localized: "Key", comment: "Values that belong to one API key"),
                                         currency: limit.currency)
                if !windows.contains(where: { $0.id == window.id }) { windows.append(window) }
            }
        } catch ProviderError.missingPermission {
            denied = .missingPermission
        }
        if windows.isEmpty, let denied { throw denied }
        return ProviderLimits(windows: windows)
    }
}

// MARK: - Prepaid balances

nonisolated extension APIClient {
    private struct DeepSeekBalance: Decodable {
        struct Info: Decodable { var currency: String; var total_balance: FlexibleDouble }
        var balance_infos: [Info]
    }

    /// https://api-docs.deepseek.com/api/get-user-balance
    private func deepSeek() async throws -> ProviderLimits {
        let response: DeepSeekBalance = try await get("https://api.deepseek.com/user/balance")
        return ProviderLimits(windows: response.balance_infos.map { balance($0.total_balance.value, currency: $0.currency) })
    }

    private struct KimiBalance: Decodable {
        struct Info: Decodable { var available_balance: Double }
        var data: Info
    }

    /// https://platform.kimi.ai/docs/api/balance (US dollars) and https://platform.kimi.com/docs/api/balance (yuan)
    private func kimi() async throws -> ProviderLimits {
        let isChina = connection.region == .china
        let response: KimiBalance = try await get("https://api.moonshot.\(isChina ? "cn" : "ai")/v1/users/me/balance")
        return ProviderLimits(windows: [balance(response.data.available_balance, currency: isChina ? "CNY" : "USD")])
    }

    private struct NovitaBalance: Decodable { var availableBalance: FlexibleDouble }

    /// https://docs.novita.ai/api-reference/basic-get-user-balance – unit is 1/10000 US dollar.
    private func novita() async throws -> ProviderLimits {
        let response: NovitaBalance = try await get("https://api.novita.ai/openapi/v1/billing/balance/detail")
        return ProviderLimits(windows: [balance(response.availableBalance.value / 10_000)])
    }

    private struct HuggingFaceCredits: Decodable { var balanceUsd: Double }

    /// https://huggingface.co/.well-known/openapi.json → `/api/settings/billing/credits`
    private func huggingFace() async throws -> ProviderLimits {
        let response: HuggingFaceCredits = try await get("https://huggingface.co/api/settings/billing/credits")
        return ProviderLimits(windows: [balance(response.balanceUsd)])
    }

    private struct StabilityBalance: Decodable { var credits: Double }

    /// https://docs.stability.ai/api-reference/user/account-balance
    private func stability() async throws -> ProviderLimits {
        let response: StabilityBalance = try await get("https://api.stability.ai/v1/user/balance")
        return ProviderLimits(windows: [LimitWindow(period: .balance, unit: .credits, used: response.credits)])
    }

    private struct VercelCredits: Decodable {
        struct TokenPass: Decodable {
            struct Window: Decodable { var limit: FlexibleDouble; var used: FlexibleDouble; var resets_at: Date? }
            var remaining: FlexibleDouble?
            var window: Window?
        }
        var balance: FlexibleDouble
        var token_pass: TokenPass?
    }

    /// https://vercel.com/docs/ai-gateway/sdks-and-apis/rest-api
    private func vercel() async throws -> ProviderLimits {
        let credits: VercelCredits = try await get("https://ai-gateway.vercel.sh/v1/credits")
        var windows = [balance(credits.balance.value)]
        if let pass = credits.token_pass {
            if let remaining = pass.remaining { windows.append(balance(remaining.value, group: "Token Pass")) }
            if let window = pass.window {
                windows.append(LimitWindow(period: .session, unit: .money, used: window.used.value, limit: window.limit.value,
                                           resetDate: window.resets_at, group: "Token Pass"))
            }
        }
        return ProviderLimits(windows: windows)
    }
}

// MARK: - Quotas

nonisolated extension APIClient {
    private struct ElevenLabsSubscription: Decodable {
        var character_count: Double
        var character_limit: Double
        var next_character_count_reset_unix: TimeInterval?
        var character_refresh_period: String?
    }

    /// https://elevenlabs.io/docs/api-reference/user/subscription/get
    private func elevenLabs() async throws -> ProviderLimits {
        let plan: ElevenLabsSubscription = try await get("https://api.elevenlabs.io/v1/user/subscription", headers: ["xi-api-key": key])
        let isMonthly = plan.character_refresh_period.map { $0 == "monthly_period" } ?? true
        return ProviderLimits(windows: [
            LimitWindow(period: isMonthly ? .monthly : .total, unit: .credits, used: plan.character_count, limit: plan.character_limit,
                        resetDate: plan.next_character_count_reset_unix.map(Date.init(timeIntervalSince1970:)))
        ])
    }

    private struct MiniMaxPlan: Decodable {
        struct Pool: Decodable {
            var current_interval_used_percent: String?
            var current_interval_status: Int?
            var end_time: Double?
            var current_weekly_used_percent: String?
            var current_weekly_status: Int?
            var weekly_end_time: Double?
        }
        struct Status: Decodable { var status_code: Int }
        var model_remains: [Pool]?
        var base_resp: Status
    }

    /// https://platform.minimax.io/docs/m-plan/usage-rules – errors arrive as HTTP 200 with a status code in the body.
    private func miniMax() async throws -> ProviderLimits {
        let plan: MiniMaxPlan = try await get("https://api.minimax.io/backend/account/token_plan/remains_percent")
        switch plan.base_resp.status_code {
        case 0: break
        case 1004, 1016: throw ProviderError.invalidKey
        case 1003: throw ProviderError.missingPermission
        default: throw ProviderError.invalidResponse
        }
        /// Status 3 means the plan has no limit for this window.
        func window(_ period: LimitPeriod, _ percent: String?, _ status: Int?, _ end: Double?) -> LimitWindow? {
            guard status != 3, let percent, let used = Double(percent.trimmingCharacters(in: CharacterSet(charactersIn: "% "))) else { return nil }
            return LimitWindow(period: period, unit: .percent, used: used, limit: 100, resetDate: end.map { Date(timeIntervalSince1970: $0 / 1000) })
        }
        let pool = plan.model_remains?.first
        return ProviderLimits(windows: [
            window(.session, pool?.current_interval_used_percent, pool?.current_interval_status, pool?.end_time),
            window(.weekly, pool?.current_weekly_used_percent, pool?.current_weekly_status, pool?.weekly_end_time)
        ].compactMap { $0 })
    }

    private struct GitHubUser: Decodable { var login: String }

    private struct GitHubUsage: Decodable {
        struct Item: Decodable { var product: String; var unitType: String; var grossQuantity: Double; var netAmount: Double }
        var usageItems: [Item]
    }

    /// https://docs.github.com/en/rest/billing/usage – the plan's allowance isn't reported, only what was used.
    private func gitHubCopilot() async throws -> ProviderLimits {
        let headers = ["Authorization": "Bearer \(key)", "X-GitHub-Api-Version": "2026-03-10"]
        let user: GitHubUser = try await get("https://api.github.com/user", headers: headers)
        let usage: GitHubUsage
        do {
            usage = try await get("https://api.github.com/users/\(user.login)/settings/billing/ai_credit/usage", headers: headers)
        } catch ProviderError.server(statusCode: 404) {
            // GitHub hides endpoints a token has no permission for.
            throw ProviderError.missingPermission
        }
        let items = usage.usageItems.filter { $0.product.localizedCaseInsensitiveContains("copilot") }
        var windows = [LimitWindow(period: .monthly, unit: .credits, used: items.map(\.grossQuantity).reduce(0, +), resetDate: period.monthEnd)]
        let billed = items.map(\.netAmount).reduce(0, +)
        if billed > 0 { windows.append(spend(.monthly, billed, resetDate: period.monthEnd)) }
        return ProviderLimits(windows: windows)
    }

    private struct FireworksAccounts: Decodable {
        struct Account: Decodable { var name: String }
        var accounts: [Account]?
    }

    private struct FireworksQuotas: Decodable {
        struct Quota: Decodable { var name: String; var value: FlexibleDouble?; var usage: Double? }
        var quotas: [Quota]?
    }

    /// https://docs.fireworks.ai/api-reference/list-quotas and https://docs.fireworks.ai/guides/quotas_usage/account-quotas
    private func fireworks() async throws -> ProviderLimits {
        let accounts: FireworksAccounts = try await get("https://api.fireworks.ai/v1/accounts")
        // `name` is a resource path like "accounts/my-account".
        guard let account = accounts.accounts?.first?.name else { throw ProviderError.noUsageData }
        let quotas: FireworksQuotas = try await get("https://api.fireworks.ai/v1/\(account)/quotas", query: [URLQueryItem(name: "pageSize", value: "200")])
        guard let quota = quotas.quotas?.first(where: { $0.name.hasSuffix("/monthly-spend-usd") }) else { throw ProviderError.noUsageData }
        let limit = quota.value?.value ?? 0
        return ProviderLimits(windows: [spend(.monthly, quota.usage ?? 0, limit: limit > 0 ? limit : nil, resetDate: period.monthEnd)])
    }
}

// MARK: - Monthly costs

nonisolated extension APIClient {
    private struct TogetherUsage: Decodable {
        struct Window: Decodable {
            struct Item: Decodable { var cost: FlexibleDouble }
            var line_items: [Item]
        }
        var data: [Window]
        var next_cursor: String?
    }

    /// https://docs.together.ai/reference/org-billing-usage – finalized days, i.e. through yesterday (UTC).
    private func together() async throws -> ProviderLimits {
        // A month has at most 31 daily windows and a page holds 100, so one page is complete.
        let usage: TogetherUsage = try await get("https://api.together.ai/v1/org/billing/usage", query: [
            URLQueryItem(name: "granularity", value: "day"), URLQueryItem(name: "limit", value: "100")
        ])
        let total = usage.data.flatMap(\.line_items).map(\.cost.value).reduce(0, +)
        return ProviderLimits(windows: [spend(.monthly, total, resetDate: period.monthEnd)])
    }

    private struct DeepInfraUsage: Decodable {
        struct Month: Decodable { var total_cost: Double }
        var months: [Month]
    }

    /// https://docs.deepinfra.com/api-reference/billing/usage – costs in US cents.
    private func deepInfra() async throws -> ProviderLimits {
        let usage: DeepInfraUsage = try await get("https://api.deepinfra.com/payment/usage", query: [URLQueryItem(name: "from", value: "current")])
        let total = usage.months.map(\.total_cost).reduce(0, +) / 100
        return ProviderLimits(windows: [spend(.monthly, total, resetDate: period.monthEnd)])
    }
}
