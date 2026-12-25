import Foundation

// MARK: - Providers readable with an API key

/// Providers whose API reports spend, credits, quotas or rate limits to a key holder.
/// Raw values are persisted – never rename them.
nonisolated enum APIProvider: String, Codable, Sendable, CaseIterable, Identifiable {
    case openAI
    case anthropic
    case openRouter
    case xAI
    case mistral
    case deepSeek
    case groq
    case kimi
    case miniMax
    case gitHubCopilot
    case huggingFace
    case vercel
    case together
    case fireworks
    case deepInfra
    case novita
    case elevenLabs
    case stability

    var id: String { rawValue }

    var displayName: String {
        switch self {
        case .openAI: "OpenAI"
        case .anthropic: "Anthropic"
        case .openRouter: "OpenRouter"
        case .xAI: "xAI"
        case .mistral: "Mistral AI"
        case .deepSeek: "DeepSeek"
        case .groq: "Groq"
        case .kimi: "Kimi"
        case .miniMax: "MiniMax"
        case .gitHubCopilot: "GitHub Copilot"
        case .huggingFace: "Hugging Face"
        case .vercel: "Vercel AI Gateway"
        case .together: "Together AI"
        case .fireworks: "Fireworks AI"
        case .deepInfra: "DeepInfra"
        case .novita: "Novita AI"
        case .elevenLabs: "ElevenLabs"
        case .stability: "Stability AI"
        }
    }

    var logo: ProviderLogo {
        switch self {
        case .openAI: .openAI
        case .anthropic: .anthropic
        case .openRouter: .openRouter
        case .xAI: .xAI
        case .mistral: .mistral
        case .deepSeek: .deepSeek
        case .groq: .groq
        case .kimi: .kimi
        case .miniMax: .miniMax
        case .gitHubCopilot: .gitHub
        case .huggingFace: .huggingFace
        case .vercel: .vercel
        case .together: .together
        case .fireworks: .fireworks
        case .deepInfra: .deepInfra
        case .novita: .novita
        case .elevenLabs: .elevenLabs
        case .stability: .stability
        }
    }
}

/// What a key may read. Only OpenAI and Anthropic distinguish the two.
nonisolated enum APIKeyKind: String, Codable, Sendable {
    /// Organization admin key: cost reports.
    case admin
    /// Regular key: whatever the provider reports to it.
    case standard

    /// Detects the kind from the documented key prefixes.
    init(key: String, provider: APIProvider) {
        switch provider {
        case .openAI: self = key.hasPrefix("sk-admin-") ? .admin : .standard
        case .anthropic: self = key.hasPrefix("sk-ant-admin") ? .admin : .standard
        default: self = .standard
        }
    }
}

/// Platforms with separate accounts, hosts and currencies per region.
nonisolated enum APIRegion: String, Codable, Sendable, CaseIterable, Identifiable {
    case international
    case china

    var id: String { rawValue }
}

// MARK: - Connection

/// One API key the user added. Holds no secret: the key lives in the Keychain under `keychainAccount`.
nonisolated struct APIConnection: Codable, Hashable, Sendable, Identifiable {
    /// Stable identity of the connection's results, settings and Keychain item.
    var id = UUID()
    var provider: APIProvider
    /// Optional name chosen by the user, e.g. to tell several keys of one provider apart.
    var name: String?
    var keyKind: APIKeyKind = .standard
    var region: APIRegion = .international
    /// Team ID, for providers that need one (xAI).
    var accountID: String?
    /// The user's own monthly budget (or credit allowance), used where the provider reports no limit.
    var monthlyBudget: Double?

    var displayName: String { name ?? provider.displayName }

    static let keychainPrefix = "api."
    var keychainAccount: String { Self.keychainPrefix + id.uuidString }

    /// The provider only reports its rate limits in the headers of a real model request, which costs tokens.
    /// Such connections are never read automatically, only when the user asks for it.
    var requiresPaidProbe: Bool {
        switch provider {
        case .groq: true
        case .openAI, .anthropic: keyKind == .standard
        default: false
        }
    }
}

// MARK: - Source

/// Where a result comes from: a subscription the user signed in to, or an API key.
nonisolated enum LimitSource: Hashable, Sendable, Identifiable {
    case subscription(ProviderID)
    case api(APIConnection)

    var id: String {
        switch self {
        case .subscription(let provider): provider.rawValue
        case .api(let connection): connection.keychainAccount
        }
    }

    var displayName: String {
        switch self {
        case .subscription(let provider): provider.displayName
        case .api(let connection): connection.displayName
        }
    }

    var logo: ProviderLogo {
        switch self {
        case .subscription(let provider): provider.logo
        case .api(let connection): connection.provider.logo
        }
    }

    var connection: APIConnection? {
        if case .api(let connection) = self { connection } else { nil }
    }

    var isAPI: Bool { connection != nil }
}

/// Subscriptions keep the plain string of earlier versions ("claude"), so stored snapshots stay readable.
nonisolated extension LimitSource: Codable {
    init(from decoder: any Decoder) throws {
        let container = try decoder.singleValueContainer()
        if let provider = try? container.decode(ProviderID.self) {
            self = .subscription(provider)
        } else {
            self = .api(try container.decode(APIConnection.self))
        }
    }

    func encode(to encoder: any Encoder) throws {
        var container = encoder.singleValueContainer()
        switch self {
        case .subscription(let provider): try container.encode(provider)
        case .api(let connection): try container.encode(connection)
        }
    }
}
