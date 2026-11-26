import Foundation

/// Reads Claude Pro/Max subscription usage with the claude.ai web session.
///
/// Uses the same request as claude.ai → Settings → Usage:
/// `GET https://claude.ai/api/organizations/{orgId}/usage` with
/// `five_hour` (current session) and `seven_day` (week), each with `utilization` (0–100)
/// and `resets_at` as reported by Claude. Unofficial – may change without notice.
nonisolated struct ClaudeWebClient: AIProviderClient {
    let provider = ProviderID.claude

    private static let baseURL = URL(string: "https://claude.ai/api")!

    private struct Organization: Decodable {
        var uuid: String
        var capabilities: [String]?
    }

    private struct Usage: Decodable {
        struct Window: Decodable {
            var utilization: Double?
            var resets_at: Date?
        }
        var five_hour: Window?
        var seven_day: Window?
    }

    func fetchLimits() async throws -> ProviderLimits {
        guard SessionStore.hasSession(for: provider) else { throw ProviderError.notLoggedIn }

        let organizationID = try await organizationID()
        let usage: Usage = try await get("organizations/\(organizationID)/usage")

        var windows: [LimitWindow] = []
        if let session = usage.five_hour, let utilization = session.utilization {
            windows.append(LimitWindow(period: .session, unit: .percent, used: utilization, limit: 100, resetDate: session.resets_at))
        }
        if let week = usage.seven_day, let utilization = week.utilization {
            windows.append(LimitWindow(period: .weekly, unit: .percent, used: utilization, limit: 100, resetDate: week.resets_at))
        }
        guard !windows.isEmpty else { throw ProviderError.invalidResponse }
        return ProviderLimits(provider: provider, windows: windows)
    }

    /// The active organization: from the `lastActiveOrg` cookie, otherwise the first chat organization.
    private func organizationID() async throws -> String {
        if let cookie = SessionStore.cookies(for: provider).first(where: { $0.name == "lastActiveOrg" }), !cookie.value.isEmpty {
            return cookie.value
        }
        let organizations: [Organization] = try await get("organizations")
        guard let organization = organizations.first(where: { $0.capabilities?.contains("chat") ?? true }) ?? organizations.first else {
            throw ProviderError.invalidResponse
        }
        return organization.uuid
    }

    private func get<T: Decodable>(_ path: String) async throws -> T {
        let url = Self.baseURL.appending(path: path)
        var request = URLRequest(url: url, timeoutInterval: 15)
        request.setValue("application/json", forHTTPHeaderField: "Accept")
        if let cookie = SessionStore.cookieHeader(for: provider, url: url) {
            request.setValue(cookie, forHTTPHeaderField: "Cookie")
        }
        request.httpShouldHandleCookies = false

        let (data, response) = try await HTTPClient.send(request)
        switch response.statusCode {
        case 200..<300: break
        case 401, 403: throw ProviderError.unauthorized
        default: throw ProviderError(statusCode: response.statusCode) ?? .invalidResponse
        }
        return try HTTPClient.decoder.decode(T.self, from: data)
    }
}
