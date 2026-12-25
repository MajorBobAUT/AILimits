import SwiftUI
import WidgetKit

/// The providers' own logos, unmodified, from `ProviderLogos.xcassets`, or a neutral symbol where the brand
/// terms require a permission we don't have.
/// Sources and brand terms of every file: `docs/LOGOS.md`.
nonisolated enum ProviderLogo: String, CaseIterable, Sendable {
    case claude, anthropic, gemini, antigravity, mistral, groq, kimi, vercel, together, fireworks, novita, stability
    case openAI = "openai"
    case openRouter = "openrouter"
    case xAI = "xai"
    case deepSeek = "deepseek"
    case miniMax = "minimax"
    case gitHub = "github"
    case huggingFace = "huggingface"
    case deepInfra = "deepinfra"
    case elevenLabs = "elevenlabs"

    var assetName: String { "Logo-\(rawValue)" }

    /// Generic stand-in for a logo that may only be used with the owner's permission.
    /// To use the real logo, add `Logo-<name>.imageset` to the catalog and remove its case here.
    var placeholderSymbol: String? {
        switch self {
        case .openAI: "text.bubble"
        case .gitHub: "chevron.left.forwardslash.chevron.right"
        default: nil
        }
    }

    /// Size of the artwork relative to its tile. Files that already include the brand's clear space
    /// (or their own tile) fill it completely.
    var scale: CGFloat {
        switch self {
        case .elevenLabs, .deepInfra, .fireworks: 1
        case .mistral, .huggingFace, .stability: 0.8
        case .vercel, .kimi, .xAI: 0.56
        default: 0.66
        }
    }

    /// Dark artwork without an official light version stays on a white tile in dark mode.
    var needsLightTile: Bool { self == .deepInfra }
}

/// A provider's logo on a neutral rounded tile, so the brand's own colors stay untouched.
struct ProviderIcon: View {
    let logo: ProviderLogo
    var size: CGFloat = 32

    @Environment(\.widgetRenderingMode) private var renderingMode
    @Environment(\.colorScheme) private var colorScheme

    private var tile: AnyShapeStyle {
        guard renderingMode == .fullColor else { return AnyShapeStyle(.quaternary) }
        return AnyShapeStyle(colorScheme == .dark && !logo.needsLightTile ? Color(white: 0.2) : .white)
    }

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: size * 0.24, style: .continuous)
        artwork
            .frame(width: size, height: size)
            .background(tile, in: shape)
            .overlay { shape.strokeBorder(.primary.opacity(0.1), lineWidth: 0.5) }
            .accessibilityHidden(true)
    }

    @ViewBuilder
    private var artwork: some View {
        if let symbol = logo.placeholderSymbol {
            Image(systemName: symbol)
                .font(.system(size: size * 0.44, weight: .medium))
                .foregroundStyle(.secondary)
        } else {
            Image(logo.assetName)
                .resizable()
                .widgetAccentedRenderingMode(.desaturated)
                .scaledToFit()
                .frame(width: size * logo.scale, height: size * logo.scale)
        }
    }
}

// MARK: - API entries

/// The one definition of how entries added by API key differ from signed-in subscriptions:
/// a barely visible blue wash over the regular background, in the app and in the widget.
nonisolated struct APIEntryTint: ShapeStyle {
    /// Widgets are small and their cards already gray, so the same wash looks stronger there.
    static let widget = APIEntryTint(strength: 0.5)

    var strength = 1.0

    func resolve(in environment: EnvironmentValues) -> Color {
        // Tinted and clear widgets define their own backgrounds.
        guard environment.widgetRenderingMode == .fullColor else { return .clear }
        return environment.colorScheme == .dark
            ? Color(red: 0.45, green: 0.62, blue: 1).opacity(0.07 * strength)
            : Color(red: 0.2, green: 0.42, blue: 1).opacity(0.045 * strength)
    }
}

/// Small "API" label, so the difference never depends on the background color alone.
struct APIBadge: View {
    var fontSize: CGFloat = 10

    var body: some View {
        Text(verbatim: "API")
            .font(.system(size: fontSize, weight: .semibold))
            .foregroundStyle(.secondary)
            .padding(.horizontal, fontSize * 0.45)
            .padding(.vertical, fontSize * 0.12)
            .background(.quaternary.opacity(0.6), in: .rect(cornerRadius: fontSize * 0.4, style: .continuous))
            .fixedSize()
            .accessibilityLabel("Added with an API key")
    }
}
