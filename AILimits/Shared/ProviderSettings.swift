import Foundation

/// Shared identifiers for the App Group used by the app and the widget extension.
nonisolated enum AppGroup {
    static let identifier = "group.com.oleksandrchernysh.ailimits"
}

// MARK: - Provider configuration

/// Non-secret state per provider. The session cookies live in the Keychain (`SessionStore`).
nonisolated struct ProviderConfiguration: Codable, Hashable, Sendable, Identifiable {
    var provider: ProviderID
    /// Set after a successful sign-in in the app.
    var isLoggedIn = false

    var id: ProviderID { provider }
}

nonisolated struct AppSettings: Codable, Hashable, Sendable {
    var isDemoMode: Bool = true
    var providers: [ProviderConfiguration] = ProviderID.allCases.map { ProviderConfiguration(provider: $0) }
    /// API keys the user added, in the order they were added.
    var connections: [APIConnection] = []

    /// Everything shown on the dashboard, in display order: demo data in demo mode,
    /// otherwise the signed-in subscriptions followed by the API connections.
    var activeSources: [LimitSource] {
        guard !isDemoMode else { return DemoData.sources }
        let order = ProviderID.allCases
        return providers.filter(\.isLoggedIn).map(\.provider)
            .sorted { (order.firstIndex(of: $0) ?? 0) < (order.firstIndex(of: $1) ?? 0) }
            .map(LimitSource.subscription)
            + connections.map(LimitSource.api)
    }

    /// Whether the user signed in anywhere or added a key.
    var hasAnySource: Bool { providers.contains(where: \.isLoggedIn) || !connections.isEmpty }

    func configuration(for provider: ProviderID) -> ProviderConfiguration {
        providers.first { $0.provider == provider } ?? ProviderConfiguration(provider: provider)
    }
}

nonisolated extension AppSettings {
    private enum CodingKeys: String, CodingKey {
        case isDemoMode, providers, connections
    }

    /// Settings of earlier versions have no `connections`. A connection this version can't read
    /// (e.g. after a downgrade) is skipped instead of discarding all settings.
    init(from decoder: any Decoder) throws {
        struct Lossy: Decodable {
            var connection: APIConnection?
            init(from decoder: any Decoder) throws { connection = try? APIConnection(from: decoder) }
        }
        let container = try decoder.container(keyedBy: CodingKeys.self)
        isDemoMode = try container.decode(Bool.self, forKey: .isDemoMode)
        providers = try container.decode([ProviderConfiguration].self, forKey: .providers)
        connections = try container.decodeIfPresent([Lossy].self, forKey: .connections)?.compactMap(\.connection) ?? []
    }
}

// MARK: - Errors

/// Errors surfaced per provider. Codable so they can be persisted with the snapshot.
nonisolated enum ProviderError: Error, Codable, Hashable, Sendable, LocalizedError {
    case notLoggedIn
    /// The usage data of this provider isn't wired up yet (step 2 – endpoint discovery).
    case notSupportedYet
    /// The account works, but its plan reports no usage limits (e.g. ChatGPT without Codex).
    case noUsageLimits
    case unauthorized
    case forbidden
    /// The provider rejected the API key.
    case invalidKey
    /// The key works but may not read usage data.
    case missingPermission
    /// The API key is no longer in the Keychain.
    case missingKey
    /// The team or account ID doesn't exist or doesn't belong to the key.
    case accountNotFound
    /// The key works, but the provider has no values for this account.
    case noUsageData
    case rateLimited
    case timeout
    case offline
    case invalidResponse
    case server(statusCode: Int)
    case unknown(String)

    var errorDescription: String? {
        switch self {
        case .notLoggedIn: String(localized: "Not signed in")
        case .notSupportedYet: String(localized: "Signed in – usage data isn’t available yet")
        case .noUsageLimits: String(localized: "Signed in – this account has no Codex usage limits")
        case .unauthorized: String(localized: "Session expired – please sign in again")
        case .forbidden: String(localized: "Access denied by the provider")
        case .invalidKey: String(localized: "The provider rejected this API key")
        case .missingPermission: String(localized: "This key isn’t allowed to read usage data")
        case .missingKey: String(localized: "API key missing – please enter it again in Settings")
        case .accountNotFound: String(localized: "Team ID not found for this key")
        case .noUsageData: String(localized: "The provider reports no usage data for this account")
        case .rateLimited: String(localized: "Too many requests – please try again later")
        case .timeout: String(localized: "The request timed out")
        case .offline: String(localized: "No internet connection")
        case .invalidResponse: String(localized: "Invalid response from the server")
        case .server(let code): String(localized: "Server error (\(code))", comment: "HTTP status code")
        case .unknown(let message): message
        }
    }

    var symbolName: String {
        switch self {
        case .notLoggedIn: "person.crop.circle.badge.questionmark"
        case .notSupportedYet: "hourglass"
        case .noUsageLimits, .noUsageData: "info.circle"
        case .unauthorized, .forbidden, .missingPermission: "lock.fill"
        case .invalidKey, .missingKey: "key.slash"
        case .accountNotFound: "person.crop.circle.badge.questionmark"
        case .timeout, .rateLimited: "clock.badge.exclamationmark"
        case .offline: "wifi.slash"
        case .invalidResponse, .server, .unknown: "exclamationmark.triangle.fill"
        }
    }

    init(_ error: any Error) {
        if let providerError = error as? ProviderError {
            self = providerError
        } else if let urlError = error as? URLError {
            switch urlError.code {
            case .timedOut: self = .timeout
            case .notConnectedToInternet, .networkConnectionLost, .dataNotAllowed, .internationalRoamingOff:
                self = .offline
            case .userAuthenticationRequired: self = .unauthorized
            default: self = .unknown(urlError.localizedDescription)
            }
        } else if error is DecodingError {
            self = .invalidResponse
        } else {
            self = .unknown(error.localizedDescription)
        }
    }

    /// Maps the HTTP status code of an API-key request to an error, or `nil` for success.
    init?(apiStatusCode: Int) {
        switch apiStatusCode {
        case 401: self = .invalidKey
        case 403: self = .missingPermission
        case 429: self = .rateLimited
        default: self.init(statusCode: apiStatusCode)
        }
    }

    /// Maps an HTTP status code to an error, or `nil` for success.
    init?(statusCode: Int) {
        switch statusCode {
        case 200..<300: return nil
        case 401: self = .unauthorized
        case 403: self = .forbidden
        case 408, 504: self = .timeout
        default: self = .server(statusCode: statusCode)
        }
    }
}
