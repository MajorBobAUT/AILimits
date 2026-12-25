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

#Preview("Bars") {
    VStack(spacing: 16) {
        LimitBar(fraction: 0.42, level: .normal)
        LimitBar(fraction: 0.8, level: .warning)
        LimitBar(fraction: 0.95, level: .critical)
        HStack {
            ForEach(ProviderLogo.allCases, id: \.self) { ProviderIcon(logo: $0) }
        }
    }
    .padding()
}
