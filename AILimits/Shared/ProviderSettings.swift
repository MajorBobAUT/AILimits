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

    /// Providers shown on the dashboard: demo data in demo mode, otherwise those the user signed in to.
    var activeProviders: [ProviderConfiguration] {
        isDemoMode ? providers.filter { MockProviderClient.supports($0.provider) } : providers.filter(\.isLoggedIn)
    }

    var hasAnyLogin: Bool { providers.contains(where: \.isLoggedIn) }

    func configuration(for provider: ProviderID) -> ProviderConfiguration {
        providers.first { $0.provider == provider } ?? ProviderConfiguration(provider: provider)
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
        case .noUsageLimits: "info.circle"
        case .unauthorized, .forbidden: "lock.fill"
        case .timeout: "clock.badge.exclamationmark"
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
