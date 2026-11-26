import CryptoKit
import Foundation

/// Reads Antigravity quota limits with the Google web session.
///
/// Uses the same request as the Antigravity web app's limits page: `GetUserQuotaSummary` returns
/// model groups (e.g. "Gemini Models", "Claude and GPT models"), each with a `5h` and a `weekly`
/// window holding the remaining fraction and the reset time in Unix seconds. Unofficial – the
/// API key and the response layout may change with Antigravity web updates.
nonisolated struct AntigravityWebClient: AIProviderClient {
    let provider = ProviderID.antigravity

    private static let quotaURL = URL(string: "https://aicode.clients6.google.com/$rpc/google.gca.aicode.v1alpha.JetskiRemoteAgentProxyService/GetUserQuotaSummary")!
    /// Public browser key of the Antigravity web app (sent by the page itself).
    private static let apiKey = "AIzaSyCUicsvglkMf8CM2MPlGjopIcIxu3VJEDU"
    /// Origin of the web app; part of the `SAPISIDHASH` and checked against the API key's referrers.
    private static let origin = "https://antigravity.google.com"

    func fetchLimits() async throws -> ProviderLimits {
        guard SessionStore.hasSession(for: provider) else { throw ProviderError.notLoggedIn }
        let cookies = SessionStore.cookies(for: provider)
        guard let authorization = Self.authorization(cookies: cookies) else {
            #if DEBUG
            print("[Antigravity] no SAPISID cookie – stored: \(cookies.map { "\($0.name)@\($0.domain)" })")
            #endif
            throw ProviderError.unauthorized
        }

        var request = URLRequest(url: Self.quotaURL, timeoutInterval: 20)
        request.httpMethod = "POST"
        request.httpBody = Data("[]".utf8)
        request.setValue("application/json+protobuf", forHTTPHeaderField: "Content-Type")
        request.setValue(Self.apiKey, forHTTPHeaderField: "X-Goog-Api-Key")
        request.setValue("0", forHTTPHeaderField: "X-Goog-AuthUser")
        request.setValue("grpc-web-javascript/0.1", forHTTPHeaderField: "X-User-Agent")
        request.setValue(authorization, forHTTPHeaderField: "Authorization")
        request.setValue(Self.origin, forHTTPHeaderField: "Origin")
        request.setValue(Self.origin + "/", forHTTPHeaderField: "Referer")
        if let cookie = SessionStore.cookieHeader(for: provider, url: Self.quotaURL) {
            request.setValue(cookie, forHTTPHeaderField: "Cookie")
        }
        request.httpShouldHandleCookies = false

        let (data, response) = try await HTTPClient.send(request)
        SessionStore.merge(responseHeadersOf: response, for: provider)
        #if DEBUG
        let cookieList = cookies.map { "\($0.name)@\($0.domain)" }.filter { $0.contains("APISID") }.joined(separator: ", ")
        print("[Antigravity] \(response.statusCode) origin=\(Self.origin) cookies=[\(cookieList)]\n\(String(decoding: data.prefix(1500), as: UTF8.self))\n[/Antigravity]")
        #endif
        switch response.statusCode {
        case 200..<300: break
        case 401: throw ProviderError.unauthorized
        default: throw ProviderError(statusCode: response.statusCode) ?? .invalidResponse
        }

        guard let root = try? JSONSerialization.jsonObject(with: data) else { throw ProviderError.invalidResponse }
        let windows = Self.windows(in: root)
        guard !windows.isEmpty else { throw ProviderError.invalidResponse }
        return ProviderLimits(provider: provider, windows: windows)
    }

    /// Google's cookie-based API auth: `SAPISIDHASH <ts>_<sha1("<ts> <SAPISID> <origin>")>`,
    /// plus the 1P/3P variants the web app sends alongside it.
    private static func authorization(cookies: [StoredCookie], now: Date = .now) -> String? {
        let timestamp = String(Int(now.timeIntervalSince1970))
        func hash(_ cookieName: String, scheme: String) -> String? {
            guard let value = cookies.first(where: { $0.name == cookieName })?.value else { return nil }
            let digest = Insecure.SHA1.hash(data: Data("\(timestamp) \(value) \(origin)".utf8))
            let hex = digest.map { String(format: "%02x", $0) }.joined()
            return "\(scheme) \(timestamp)_\(hex)"
        }
        let parts = [
            hash("SAPISID", scheme: "SAPISIDHASH"),
            hash("__Secure-1PAPISID", scheme: "SAPISID1PHASH"),
            hash("__Secure-3PAPISID", scheme: "SAPISID3PHASH")
        ].compactMap { $0 }
        return parts.isEmpty ? nil : parts.joined(separator: " ")
    }

    /// The response is a positional (JSPB) array. Each model group looks like
    /// `[[window, …], "Gemini Models", description]` and each window like
    /// `[id, title, "5h" | "weekly", remainingFraction, null, ["<reset unix seconds>"], message]`.
    /// Every group gets its own windows, in the order the provider lists them.
    fileprivate static func windows(in root: Any) -> [LimitWindow] {
        var result: [LimitWindow] = []

        func window(from node: Any, group: String?) -> LimitWindow? {
            guard let array = node as? [Any], array.count >= 4, let kind = array[2] as? String,
                  let remaining = (array[3] as? NSNumber)?.doubleValue,
                  let period: LimitPeriod = kind == "5h" ? .session : kind == "weekly" ? .weekly : nil else { return nil }
            let reset = (array.count > 5 ? array[5] as? [Any] : nil)?.first
                .flatMap { ($0 as? String).flatMap(Double.init) ?? ($0 as? NSNumber)?.doubleValue }
                .map { Date(timeIntervalSince1970: $0) }
            return LimitWindow(period: period, unit: .percent, used: (1 - min(max(remaining, 0), 1)) * 100, limit: 100,
                               resetDate: reset, group: group)
        }

        func visit(_ node: Any) {
            guard let array = node as? [Any] else { return }
            if array.count >= 2, let list = array[0] as? [Any], let name = array[1] as? String {
                let windows = list.compactMap { window(from: $0, group: shortGroupName(name)) }
                if !windows.isEmpty {
                    result += windows
                    return
                }
            }
            array.forEach(visit)
        }
        visit(root)
        return result
    }

    /// "Gemini Models" → "Gemini", "Claude and GPT models" → "Claude & GPT".
    private static func shortGroupName(_ name: String) -> String {
        var short = name.trimmingCharacters(in: .whitespaces)
        if short.lowercased().hasSuffix(" models") { short = String(short.dropLast(" models".count)) }
        return short.replacingOccurrences(of: " and ", with: " & ")
    }
}
