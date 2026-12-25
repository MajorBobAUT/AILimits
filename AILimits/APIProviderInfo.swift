import Foundation

/// Everything the "Add API" form tells the user about a provider.
extension APIProvider {
    /// What the app can show, e.g. "Balance and spending limit".
    var summary: LocalizedStringResource {
        switch self {
        case .openAI, .anthropic: "Spend today and this month"
        case .openRouter: "Balance, spend and key limit"
        case .xAI: "Balance, monthly spend and limit"
        case .mistral: "Monthly budget and key limits"
        case .deepSeek, .kimi, .novita, .huggingFace: "Balance"
        case .vercel: "Balance and Token Pass"
        case .groq: "Rate limits per day and minute"
        case .miniMax: "M Plan: session and week"
        case .gitHubCopilot: "AI credits used this month"
        case .together, .deepInfra: "Spend this month"
        case .fireworks: "Monthly spend and limit"
        case .elevenLabs: "Credits used and quota"
        case .stability: "Credit balance"
        }
    }

    /// Which key is needed and with which rights – always the least privileged one that works.
    var keyHint: LocalizedStringResource {
        switch self {
        case .openAI:
            "Costs require an admin key (sk-admin-…), which only organization owners can create. If possible, restrict it to reading usage. A regular key only shows rate limits."
        case .anthropic:
            "Costs require an admin key (sk-ant-admin…). It can manage your whole organization and can’t be restricted, so set an expiration date. A regular key only shows rate limits."
        case .openRouter:
            "Any API key works. Organization members see only the values of their key, not the account balance."
        case .xAI:
            "Requires a management key (Settings → Management Keys) and your team ID. Regular API keys can’t read billing data."
        case .mistral:
            "A regular API key is enough. If your organization doesn’t let you see its budget, only the limits of this key are shown."
        case .deepSeek, .novita, .stability:
            "A regular API key is enough."
        case .kimi:
            "A regular API key is enough. Keys of the international and the Chinese platform are separate."
        case .groq:
            "A regular API key is enough. Groq reports limits only together with a model request."
        case .miniMax:
            "Requires the API key of your M Plan. Pay-as-you-go keys don’t work here."
        case .gitHubCopilot:
            "Create a fine-grained personal access token with the account permission “Plan: Read-only”. This covers Copilot plans you pay for yourself, not those from an organization."
        case .huggingFace:
            "Create a fine-grained token that may only read billing data."
        case .vercel:
            "An AI Gateway API key is enough."
        case .together:
            "Requires an organization-wide API key. Project keys can’t read costs. Values run through yesterday."
        case .fireworks:
            "A regular API key is enough. The first account the key can access is shown."
        case .deepInfra:
            "Create a key with only the “billing:read” scope."
        case .elevenLabs:
            "Create a restricted key with only the “User: Read” permission."
        }
    }

    /// The provider's page for creating keys.
    var keyPageURL: URL {
        let string = switch self {
        case .openAI: "https://platform.openai.com/settings/organization/admin-keys"
        case .anthropic: "https://platform.claude.com/settings/admin-keys"
        case .openRouter: "https://openrouter.ai/settings/keys"
        case .xAI: "https://console.x.ai"
        case .mistral: "https://console.mistral.ai/api-keys"
        case .deepSeek: "https://platform.deepseek.com/api_keys"
        case .groq: "https://console.groq.com/keys"
        case .kimi: "https://platform.kimi.ai/console/api-keys"
        case .miniMax: "https://platform.minimax.io"
        case .gitHubCopilot: "https://github.com/settings/personal-access-tokens/new"
        case .huggingFace: "https://huggingface.co/settings/tokens"
        case .vercel: "https://vercel.com/d?to=%2F%5Bteam%5D%2F%7E%2Fai-gateway"
        case .together: "https://api.together.ai/settings/api-keys"
        case .fireworks: "https://app.fireworks.ai/settings/users/api-keys"
        case .deepInfra: "https://deepinfra.com/dash/api_keys"
        case .novita: "https://novita.ai/settings/key-management"
        case .elevenLabs: "https://elevenlabs.io/app/settings/api-keys"
        case .stability: "https://platform.stability.ai/account/keys"
        }
        return URL(string: string)!
    }

    var needsTeamID: Bool { self == .xAI }
    var hasRegions: Bool { self == .kimi }

    /// Providers that report monthly usage but no limit, so an own budget makes a bar possible.
    func acceptsBudget(keyKind: APIKeyKind) -> Bool {
        switch self {
        case .openAI, .anthropic: keyKind == .admin
        case .together, .deepInfra, .openRouter, .gitHubCopilot: true
        default: false
        }
    }

    /// Whether `monthlyBudget` counts credits instead of US dollars.
    var budgetIsCredits: Bool { self == .gitHubCopilot }
}
