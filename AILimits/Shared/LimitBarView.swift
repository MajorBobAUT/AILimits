import SwiftUI
import WidgetKit

/// Compact capsule progress bar in the style of the Battery widget.
/// Shared by the app and the widget; adapts to accented (tinted / clear) widget rendering.
struct LimitBar: View {
    let fraction: Double
    let level: UsageLevel
    var height: CGFloat = 8

    @Environment(\.widgetRenderingMode) private var renderingMode

    var body: some View {
        GeometryReader { proxy in
            ZStack(alignment: .leading) {
                Capsule()
                    .fill(.quaternary)
                Capsule()
                    .fill(renderingMode == .fullColor ? AnyShapeStyle(level.color.gradient) : AnyShapeStyle(.primary))
                    .frame(width: max(height, proxy.size.width * fraction))
                    .widgetAccentable()
            }
        }
        .frame(height: height)
        .animation(.smooth, value: fraction)
        .accessibilityElement()
        .accessibilityValue(fraction.formatted(.percent.precision(.fractionLength(0))))
    }
}

/// Provider icon on a tinted rounded square, like the icons in Settings.
struct ProviderIcon: View {
    let provider: ProviderID
    var size: CGFloat = 32

    @Environment(\.widgetRenderingMode) private var renderingMode

    var body: some View {
        Image(systemName: provider.symbolName)
            .font(.system(size: size * 0.5, weight: .semibold))
            .foregroundStyle(renderingMode == .fullColor ? AnyShapeStyle(.white) : AnyShapeStyle(.primary))
            .frame(width: size, height: size)
            .background {
                RoundedRectangle(cornerRadius: size * 0.28, style: .continuous)
                    .fill(renderingMode == .fullColor ? AnyShapeStyle(provider.tint.gradient) : AnyShapeStyle(.quaternary))
            }
            .widgetAccentable()
            .accessibilityHidden(true)
    }
}

#Preview("Bars") {
    VStack(spacing: 16) {
        LimitBar(fraction: 0.42, level: .normal)
        LimitBar(fraction: 0.8, level: .warning)
        LimitBar(fraction: 0.95, level: .critical)
        HStack {
            ForEach(ProviderID.allCases) { ProviderIcon(provider: $0) }
        }
    }
    .padding()
}
