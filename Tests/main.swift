import Foundation

// Checks for the API connections. Run with Tests/run.sh.

var failures = 0
func check(_ condition: Bool, _ name: String) {
    if condition { print("ok    \(name)") } else { failures += 1; print("FAIL  \(name)") }
}

/// 15 November 2026, 10:00 UTC (a Sunday).
let now = HTTPClient.parseRFC3339("2026-11-15T10:00:00Z")!
func date(_ string: String) -> Date { HTTPClient.parseRFC3339(string)! }

/// Answers requests from a table of "host/path" → (status, headers, body) and records them.
nonisolated final class Stub: @unchecked Sendable {
    struct Response { var status = 200; var headers: [String: String] = [:]; var body = "{}" }
    let responses: [String: Response]
    private let lock = NSLock()
    private var _requests: [URLRequest] = []
    var requests: [URLRequest] { lock.withLock { _requests } }
    init(_ responses: [String: Response]) { self.responses = responses }

    var send: APITransport.Send {
        { request in
            self.lock.withLock { self._requests.append(request) }
            let url = request.url!
            let response = self.responses[url.host()! + url.path()] ?? Response(status: 404)
            return (Data(response.body.utf8), HTTPURLResponse(url: url, statusCode: response.status, httpVersion: nil, headerFields: response.headers)!)
        }
    }
}

let testKey = "test-key-not-real"
func fetch(_ connection: APIConnection, _ responses: [String: Stub.Response], key: String = testKey) async -> (Result<ProviderLimits, ProviderError>, Stub) {
    let stub = Stub(responses)
    do {
        return (.success(try await APIClient(connection: connection, key: key, send: stub.send, now: now).fetchLimits()), stub)
    } catch {
        return (.failure(ProviderError(error)), stub)
    }
}
func windows(_ provider: APIProvider, kind: APIKeyKind = .standard, region: APIRegion = .international, account: String? = nil, budget: Double? = nil,
             _ responses: [String: Stub.Response]) async -> [LimitWindow] {
    let connection = APIConnection(provider: provider, keyKind: kind, region: region, accountID: account, monthlyBudget: budget)
    switch await fetch(connection, responses).0 {
    case .success(let limits): return limits.windows
    case .failure(let error): print("      \(provider): \(error)"); return []
    }
}
func near(_ a: Double?, _ b: Double) -> Bool { a.map { abs($0 - b) < 0.000_1 } ?? false }

// MARK: Sample payloads

let openAI = await windows(.openAI, kind: .admin, budget: 50, ["api.openai.com/v1/organization/costs": .init(body: """
{"object":"page","data":[
 {"object":"bucket","start_time":1793491200,"end_time":1793577600,"results":[{"object":"organization.costs.result","amount":{"value":0.06,"currency":"usd"},"line_item":null,"project_id":null}]},
 {"object":"bucket","start_time":1794700800,"end_time":1794787200,"results":[{"object":"organization.costs.result","amount":{"value":"1.50","currency":"usd"},"line_item":null,"project_id":null}]}],
 "has_more":false,"next_page":null}
""")])
check(openAI.count == 2 && near(openAI[0].used, 1.5) && near(openAI[1].used, 1.56), "OpenAI costs: today and month")
check(openAI.last?.limit == 50 && openAI.first?.limit == nil, "OpenAI: own budget applies to the month only")

let anthropicBody = """
{"data":[{"starting_at":"2026-11-15T00:00:00Z","ending_at":"2026-11-16T00:00:00Z","group":{"model":null},"cost":{"currency":"USD","amount":"250.5","list_amount":"300","requests":null}},
{"starting_at":"2026-11-03T00:00:00Z","ending_at":"2026-11-04T00:00:00Z","group":{"model":null},"cost":{"currency":"USD","amount":"41280.000000","list_amount":"51600.000000","requests":null}}],
"has_more":false,"next_page":null,"data_refreshed_at":"REFRESHED"}
"""
let costPath = "api.anthropic.com/v1/organizations/analytics/cost"
let anthropic = await windows(.anthropic, kind: .admin, [costPath: .init(body: anthropicBody.replacing("REFRESHED", with: "2026-11-15T09:02:11Z"))])
check(anthropic.count == 2 && near(anthropic[0].used, 415.305) && near(anthropic[1].used, 2.505), "Anthropic costs: fractional cents")
let anthropicLate = await windows(.anthropic, kind: .admin, [costPath: .init(body: anthropicBody.replacing("REFRESHED", with: "2026-11-14T22:00:00Z"))])
check(anthropicLate.map(\.period) == [.monthly], "Anthropic: no \"today\" before today's data arrived")

let openRouterKey = """
{"data":{"label":"sk-or-v1-au7...890","limit":100,"limit_remaining":74.5,"limit_reset":"monthly","usage":25.5,"usage_monthly":25.5,"is_free_tier":false,
"free_model_daily_requests":{"limit":50,"remaining":38,"used":12}}}
"""
let openRouter = await windows(.openRouter, ["openrouter.ai/api/v1/key": .init(body: openRouterKey),
    "openrouter.ai/api/v1/credits": .init(body: #"{"data":{"total_credits":100.5,"total_usage":25.75}}"#)])
check(openRouter.count == 2 && near(openRouter[0].used, 74.75) && openRouter[0].limit == nil && near(openRouter[1].used, 25.5) && openRouter[1].limit == 100, "OpenRouter: balance and key limit")
check(openRouter.last?.resetDate == date("2026-12-01T00:00:00Z"), "OpenRouter: monthly limit resets on the 1st, UTC")
let openRouterMember = await windows(.openRouter, ["openrouter.ai/api/v1/key": .init(body: openRouterKey.replacing(#""limit":100,"limit_remaining":74.5,"limit_reset":"monthly""#, with: #""limit":null,"limit_remaining":null,"limit_reset":null"#)),
    "openrouter.ai/api/v1/credits": .init(status: 403)])
check(openRouterMember.map(\.period) == [.monthly] && openRouterMember.first?.limit == nil, "OpenRouter: member key without credits access")

let team = "65c1e471-205f-4566-9c5a-07198bcdf4ce"
let xAIBase = "management-api.x.ai/v1/billing/teams/\(team)"
let xAI = await windows(.xAI, account: team.uppercased(), [
    "\(xAIBase)/prepaid/balance": .init(body: #"{"changes":[],"total":{"val":"-1000"}}"#),
    "\(xAIBase)/postpaid/invoice/preview": .init(body: #"{"coreInvoice":{"lines":[],"amountBeforeVat":"1250","vatCost":"0","amountAfterVat":"1250","prepaidCredits":{"val":"-4500"}},"effectiveSpendingLimit":"20000","defaultCredits":"0","billingCycle":{"year":2026,"month":11}}"#)])
check(xAI.count == 2 && near(xAI[0].used, 10) && near(xAI[1].used, 12.5) && xAI[1].limit == 200, "xAI: credit is booked negative, cents")
let xAIPath = await fetch(APIConnection(provider: .xAI, accountID: "../../evil"), [:])
check(xAIPath.0 == .failure(.accountNotFound) && xAIPath.1.requests.isEmpty, "xAI: an ID that isn't a UUID is never sent")

let mistral = await windows(.mistral, [
    "api.mistral.ai/v1/billing/budget": .init(body: #"{"api_budget":{"initial_budget":300.0,"currency":"EUR","reset_at":"2026-12-01T00:00:00Z","usage_percentage":42.5},"vibe_budget":{"initial_budget":0,"currency":"EUR","reset_at":"2026-12-01T00:00:00Z","usage_percentage":0}}"#),
    "api.mistral.ai/v1/billing/spending-limits/me": .init(body: #"{"api_keys":[{"api_key_id":"3fa85f64-5717-4562-b3fc-2c963f66afa6","limits":[{"amount":100,"anchor":"calendar","currency":"EUR","id":"x","locked":false,"period":"day","period_count":1,"product":"all","products":[],"reached":false,"resets_at":null,"source":"override","used":42.17,"user_group_id":null}]}],"blocked":{"api":null,"vibe":null},"user":null}"#)])
check(mistral.count == 2 && near(mistral[0].used, 127.5) && mistral[0].currency == "EUR" && near(mistral[1].used, 42.17), "Mistral: budget and key limit in euros")
let mistralDenied = await fetch(APIConnection(provider: .mistral), ["api.mistral.ai/v1/billing/budget": .init(status: 403), "api.mistral.ai/v1/billing/spending-limits/me": .init(status: 403)])
check(mistralDenied.0 == .failure(.missingPermission), "Mistral: both denied")

let deepSeek = await windows(.deepSeek, ["api.deepseek.com/user/balance": .init(body: #"{"is_available":true,"balance_infos":[{"currency":"CNY","total_balance":"110.00","granted_balance":"10.00","topped_up_balance":"100.00"},{"currency":"USD","total_balance":"5.00","granted_balance":"0","topped_up_balance":"5.00"}]}"#)])
check(deepSeek.map(\.used) == [110, 5] && Set(deepSeek.map(\.id)).count == 2 && deepSeek[0].valueText.contains("110"), "DeepSeek: one balance per currency")
check(deepSeek.allSatisfy { $0.fraction == nil }, "A balance has no percentage")

let kimiBody = #"{"code":0,"data":{"available_balance":49.58894,"voucher_balance":46.58893,"cash_balance":3.00001},"scode":"0x0","status":true}"#
let kimi = await windows(.kimi, ["api.moonshot.ai/v1/users/me/balance": .init(body: kimiBody)])
let kimiChina = await windows(.kimi, region: .china, ["api.moonshot.cn/v1/users/me/balance": .init(body: kimiBody)])
check(near(kimi.first?.used, 49.58894) && kimi.first?.currency == "USD" && kimiChina.first?.currency == "CNY", "Kimi: host and currency per platform")

let novita = await windows(.novita, ["api.novita.ai/openapi/v1/billing/balance/detail": .init(body: #"{"availableBalance":"1000000","cashBalance":"800000","creditLimit":"200000","pendingCharges":"0","outstandingInvoices":"0"}"#)])
check(near(novita.first?.used, 100), "Novita: unit is 1/10000 dollar")

let huggingFace = await windows(.huggingFace, ["huggingface.co/api/settings/billing/credits": .init(body: #"{"balanceUsd":1.95,"billingMode":"prepaid","balances":[{"type":"included","balanceUsd":1.95}]}"#)])
check(near(huggingFace.first?.used, 1.95), "Hugging Face: credits")

let stability = await windows(.stability, ["api.stability.ai/v1/user/balance": .init(body: #"{"credits":0.6336833840314097}"#)])
check(stability.first?.unit == .credits && near(stability.first?.used, 0.6336833840314097), "Stability: credits, not dollars")

let vercel = await windows(.vercel, ["ai-gateway.vercel.sh/v1/credits": .init(body: #"{"balance":"95.50","token_pass":{"remaining":"12.34","resets_at":"2026-12-01T00:00:00.000Z","window":{"limit":"4.00","used":"1.25","started_at":"2026-11-15T12:00:00.000Z","resets_at":"2026-11-15T17:00:00.000Z"}},"total_used":"4.50"}"#)])
let vercelPlain = await windows(.vercel, ["ai-gateway.vercel.sh/v1/credits": .init(body: #"{"balance":"95.50","token_pass":null,"total_used":"4.50"}"#)])
check(vercel.count == 3 && near(vercel[0].used, 95.5) && vercel[2].limit == 4 && vercel[2].resetDate == date("2026-11-15T17:00:00Z") && vercelPlain.count == 1, "Vercel: with and without Token Pass")

let elevenLabs = await windows(.elevenLabs, ["api.elevenlabs.io/v1/user/subscription": .init(body: #"{"tier":"starter","character_count":1000,"character_limit":10000,"next_character_count_reset_unix":1738356858,"character_refresh_period":"monthly_period","status":"active"}"#)])
check(near(elevenLabs.first?.fraction, 0.1) && elevenLabs.first?.period == .monthly, "ElevenLabs: quota")

let miniMaxPath = "api.minimax.io/backend/account/token_plan/remains_percent"
let miniMax = await windows(.miniMax, [miniMaxPath: .init(body: #"{"model_remains":[{"model_name":"general","current_interval_used_percent":"8%","current_interval_total_percent":"100%","current_interval_status":1,"end_time":1796731215319,"remains_time":1553506,"current_weekly_used_percent":"19%","current_weekly_total_percent":"100%","current_weekly_status":3,"weekly_end_time":1797274352477}],"base_resp":{"status_code":0,"status_msg":"success"}}"#)])
check(miniMax.count == 1 && miniMax[0].used == 8 && miniMax[0].period == .session, "MiniMax: a window without limit is left out")
let miniMaxDenied = await fetch(APIConnection(provider: .miniMax), [miniMaxPath: .init(body: #"{"base_resp":{"status_code":1004,"status_msg":"login fail"}}"#)])
check(miniMaxDenied.0 == .failure(.invalidKey), "MiniMax: error inside HTTP 200")

let gitHub = await windows(.gitHubCopilot, budget: 1000, ["api.github.com/user": .init(body: #"{"login":"octocat"}"#),
    "api.github.com/users/octocat/settings/billing/ai_credit/usage": .init(body: #"{"timePeriod":{"year":2026,"month":11},"user":"octocat","usageItems":[{"product":"Copilot","sku":"Copilot AI Credits","model":"GPT-5","unitType":"ai-credits","pricePerUnit":0.01,"grossQuantity":100,"grossAmount":1,"discountQuantity":0,"discountAmount":0,"netQuantity":100,"netAmount":1}]}"#)])
check(gitHub.count == 2 && gitHub[0].used == 100 && gitHub[0].unit == .credits && gitHub[0].limit == 1000 && gitHub[1].used == 1 && gitHub[1].limit == nil, "GitHub Copilot: credits and billed amount")

let fireworks = await windows(.fireworks, ["api.fireworks.ai/v1/accounts": .init(body: #"{"accounts":[{"name":"accounts/my-account"}],"totalSize":1}"#),
    "api.fireworks.ai/v1/accounts/my-account/quotas": .init(body: #"{"quotas":[{"name":"accounts/my-account/quotas/h100-us-iowa-1","value":"8","usage":0},{"name":"accounts/my-account/quotas/monthly-spend-usd","value":"200","maxValue":"500","usage":50.5}]}"#)])
check(fireworks.count == 1 && near(fireworks[0].used, 50.5) && fireworks[0].limit == 200, "Fireworks: monthly spend quota")

let together = await windows(.together, ["api.together.ai/v1/org/billing/usage": .init(body: #"{"object":"list","organization_id":"o","billing_period":"2026-11","currency":"USD","data":[{"date":"2026-11-01","line_items":[{"type":"usage","cost":"1.25"},{"type":"fixed","cost":"0.75"}]}],"next_cursor":null}"#)])
check(near(together.first?.used, 2), "Together: sum of line items")

let deepInfra = await windows(.deepInfra, ["api.deepinfra.com/payment/usage": .init(body: #"{"months":[{"period":"2026.11","items":[],"total_cost":1234,"invoice_id":"NOT_FINAL"}],"initial_month":"2026.01"}"#)])
check(near(deepInfra.first?.used, 12.34), "DeepInfra: cents")

let groqStub = await fetch(APIConnection(provider: .groq), ["api.groq.com/openai/v1/models": .init(body: #"{"data":[{"id":"whisper-large-v3"},{"id":"llama-3.1-8b-instant"}]}"#),
    "api.groq.com/openai/v1/chat/completions": .init(status: 429, headers: ["x-ratelimit-limit-requests": "14400", "x-ratelimit-remaining-requests": "14370", "x-ratelimit-reset-requests": "2m59.56s", "x-ratelimit-limit-tokens": "18000", "x-ratelimit-remaining-tokens": "17997", "x-ratelimit-reset-tokens": "7.66s"])])
let groq = (try? groqStub.0.get())
check(groq?.windows.first?.period == .daily && groq?.windows.first?.used == 30 && groq?.windows.last?.limit == 18000 && groq?.note == "llama-3.1-8b-instant", "Groq: rate limits, also on 429")
check(near(groq?.windows.first?.resetDate?.timeIntervalSince(now), 179.56), "Groq: reset duration")

// MARK: Errors

for (status, expected) in [(401, ProviderError.invalidKey), (403, .missingPermission), (429, .rateLimited), (500, .server(statusCode: 500)), (504, .timeout)] {
    let result = await fetch(APIConnection(provider: .deepSeek), ["api.deepseek.com/user/balance": .init(status: status, body: #"{"error":{"message":"Your api key: test-key-not-real is invalid"}}"#)])
    check(result.0 == .failure(expected) && !expected.localizedDescription.contains(testKey), "HTTP \(status)")
}
let malformed = await fetch(APIConnection(provider: .deepSeek), ["api.deepseek.com/user/balance": .init(body: "<html>")])
check(malformed.0 == .failure(.invalidResponse), "Unreadable body")
do {
    _ = try await APIClient(connection: APIConnection(provider: .deepSeek), key: testKey, send: { _ in throw URLError(.notConnectedToInternet) }).fetchLimits()
    check(false, "Offline")
} catch { check(ProviderError(error) == .offline, "Offline") }
let pasted = await fetch(APIConnection(provider: .deepSeek), [:], key: "abc\r\nX-Injected: 1")
check(pasted.0 == .failure(.invalidKey) && pasted.1.requests.isEmpty, "A key with line breaks is never sent")

// MARK: Requests

let leak = await fetch(APIConnection(provider: .elevenLabs), ["api.elevenlabs.io/v1/user/subscription": .init()])
check(leak.1.requests.allSatisfy { $0.url?.scheme == "https" && $0.url?.absoluteString.contains(testKey) == false && $0.value(forHTTPHeaderField: "xi-api-key") == testKey }, "Key travels only in a header, over HTTPS")
check(APIKeyKind(key: "sk-admin-x", provider: .openAI) == .admin && APIKeyKind(key: "sk-proj-x", provider: .openAI) == .standard
      && APIKeyKind(key: "sk-ant-admin01-x", provider: .anthropic) == .admin && APIKeyKind(key: "sk-ant-api03-x", provider: .anthropic) == .standard, "Admin keys are recognized")

// MARK: Data of build 5

let oldSettings = #"{"isDemoMode":false,"providers":[{"provider":"claude","isLoggedIn":true},{"provider":"chatGPT","isLoggedIn":false},{"provider":"gemini","isLoggedIn":true},{"provider":"antigravity","isLoggedIn":false}]}"#
let settings = try? JSONDecoder().decode(AppSettings.self, from: Data(oldSettings.utf8))
check(settings?.isDemoMode == false && settings?.connections == [] && settings?.activeSources == [.subscription(.claude), .subscription(.gemini)], "Build 5 settings keep their logins")

let oldSnapshot = #"{"updatedAt":"2026-11-15T09:00:00Z","isDemo":false,"results":[{"provider":"claude","limits":{"provider":"claude","fetchedAt":"2026-11-15T09:00:00Z","windows":[{"period":"session","unit":"percent","used":42,"limit":100,"resetDate":"2026-11-15T12:00:00Z"}]}},{"provider":"gemini","error":{"unauthorized":{}}}]}"#
let decoder = JSONDecoder(); decoder.dateDecodingStrategy = .iso8601
let encoder = JSONEncoder(); encoder.dateEncodingStrategy = .iso8601
let snapshot = try? decoder.decode(LimitsSnapshot.self, from: Data(oldSnapshot.utf8))
check(snapshot?.results.map(\.source) == [.subscription(.claude), .subscription(.gemini)] && snapshot?.results[0].limits?.windows[0].used == 42 && snapshot?.results[1].error == .unauthorized, "Build 5 snapshot")

// MARK: Several connections

var both = settings ?? AppSettings()
both.connections = [APIConnection(provider: .deepSeek, name: "Privat"), APIConnection(provider: .deepSeek, name: "Arbeit"), APIConnection(provider: .groq)]
let restored = try? JSONDecoder().decode(AppSettings.self, from: JSONEncoder().encode(both))
check(restored == both && Set(both.connections.map(\.keychainAccount)).count == 3, "Several keys of one provider stay separate")
let withUnknown = #"{"isDemoMode":false,"providers":[],"connections":[{"id":"0A1D0000-0000-4000-8000-000000000009","provider":"future","keyKind":"standard","region":"international"}]}"#
check((try? JSONDecoder().decode(AppSettings.self, from: Data(withUnknown.utf8)))?.connections == [], "An unknown provider doesn't discard the settings")

nonisolated struct Fixed: AIProviderClient {
    let result: Result<ProviderLimits, ProviderError>
    func fetchLimits() async throws -> ProviderLimits { try result.get() }
}
nonisolated final class Counter: @unchecked Sendable {
    private let lock = NSLock(); private var running = 0; private(set) var peak = 0
    func enter() { lock.withLock { running += 1; peak = max(peak, running) } }
    func leave() { lock.withLock { running -= 1 } }
}
nonisolated struct Slow: AIProviderClient {
    let counter: Counter
    func fetchLimits() async throws -> ProviderLimits {
        counter.enter(); defer { counter.leave() }
        try await Task.sleep(for: .milliseconds(30))
        return ProviderLimits(windows: [LimitWindow(period: .balance, unit: .money, used: 1)])
    }
}
let failing = both.connections[0].id
var service = LimitsService()
service.makeClient = { source, _ in
    Fixed(result: source.connection?.id == failing ? .failure(.invalidKey) : .success(ProviderLimits(windows: [LimitWindow(period: .balance, unit: .money, used: 7)])))
}
let mixed = await service.fetchAll(settings: both, previous: snapshot)
check(mixed.results.map(\.id) == both.activeSources.map(\.id), "Order: subscriptions, then connections as added")
check(mixed.results[2].error == .invalidKey && mixed.results[3].limits?.windows[0].used == 7 && mixed.results[0].error == nil, "One failing key doesn't affect the others")
check(mixed.results[4].limits == nil && mixed.results[4].error == nil, "A paid check never runs automatically")
let probed = await service.fetchAll(settings: both, previous: mixed, probing: both.connections[2].id)
check(probed.results[4].limits != nil, "A paid check runs when asked for")
let kept = await service.fetchAll(settings: both, previous: probed)
check(kept.results[4].limits == probed.results[4].limits, "Its values stay until the next check")
let again = try? decoder.decode(LimitsSnapshot.self, from: encoder.encode(probed))
check(again?.results.map(\.source) == probed.results.map(\.source), "Snapshot with connections round-trips")
check(!String(decoding: (try? encoder.encode(probed)) ?? Data(), as: UTF8.self).contains(testKey), "Snapshot holds no key")

let counter = Counter()
service.makeClient = { _, _ in Slow(counter: counter) }
var many = AppSettings(isDemoMode: false)
many.connections = (0..<20).map { _ in APIConnection(provider: .novita) }
let crowd = await service.fetchAll(settings: many, previous: nil)
check(crowd.results.count == 20 && crowd.results.allSatisfy { $0.limits != nil } && counter.peak <= service.maxConcurrent, "20 connections, at most \(service.maxConcurrent) at once")
service.perSourceTimeout = .milliseconds(5); service.startDeadline = .milliseconds(1)
let late = await service.fetchAll(settings: many, previous: crowd)
check(late.results.count == 20 && late.results.allSatisfy { $0.error == .timeout && $0.limits != nil }, "Timeouts keep the previous values")

// MARK: Demo

check(LimitsSnapshot.preview.results.contains { $0.source.isAPI } && LimitsSnapshot.preview.results.contains { !$0.source.isAPI }, "Demo shows both kinds")
check(ProviderLogo.allCases.allSatisfy {
    FileManager.default.fileExists(atPath: "AILimits/Shared/ProviderLogos.xcassets/\($0.assetName).imageset/Contents.json") == ($0.placeholderSymbol == nil)
}, "Every logo has either artwork or a neutral symbol")

print(failures == 0 ? "\nAll checks passed" : "\n\(failures) checks failed")
exit(failures == 0 ? 0 : 1)
