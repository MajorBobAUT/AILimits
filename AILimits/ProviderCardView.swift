import SwiftUI
#if os(macOS)
import AppKit
#else
import UIKit
#endif

extension Color {
    /// Screen background behind the cards.
    static var groupedBackground: Color {
        #if os(macOS)
        Color(nsColor: .windowBackgroundColor)
        #else
        Color(.systemGroupedBackground)
        #endif
    }

    /// Solid card background on top of `groupedBackground`.
    static var cardBackground: Color {
        #if os(macOS)
        Color(nsColor: .controlBackgroundColor)
        #else
        Color(.secondarySystemGroupedBackground)
        #endif
    }
}

/// Content card for one provider: name + icon and one row per window (today, this week or rate limits).
/// Deliberately uses a solid grouped background instead of Liquid Glass to keep content legible.
struct ProviderCardView: View {
    let result: ProviderResult

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            header

            if let limits = result.limits {
                ForEach(limits.sortedWindows) { window in
                    LimitWindowRow(window: window)
                }
                .opacity(result.error == nil ? 1 : 0.55)
            } else if result.error == nil {
                Text("No data available yet")
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
            }

            if let error = result.error {
                Label(error.localizedDescription, systemImage: error.symbolName)
                    .font(.footnote)
                    .foregroundStyle(.orange)
            }
        }
        .padding(16)
        .background(Color.cardBackground, in: .rect(cornerRadius: 24, style: .continuous))
        .accessibilityElement(children: .contain)
    }

    private var header: some View {
        HStack(spacing: 12) {
            ProviderIcon(provider: result.provider)
            Text(result.provider.displayName)
                .font(.headline)
            Spacer()
            if let limits = result.limits, limits.hasFraction {
                Text(LimitWindow.remainingText(limits.minRemaining))
                    .font(.subheadline.weight(.semibold))
                    .fontDesign(.rounded)
                    .monospacedDigit()
                    .foregroundStyle(limits.level.color)
                    .padding(.horizontal, 10)
                    .padding(.vertical, 4)
                    .background(limits.level.color.opacity(0.15), in: .capsule)
                    .accessibilityLabel(LimitWindow.remainingText(limits.minRemaining))
            }
        }
    }
}

/// One window: title, value, bar (if a limit is known), details and the provider's reset time.
struct LimitWindowRow: View {
    let window: LimitWindow

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(alignment: .firstTextBaseline) {
                Text(window.title)
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
                Spacer()
                Text(window.valueText)
                    .font(.title3.weight(.semibold))
                    .fontDesign(.rounded)
                    .monospacedDigit()
                    .contentTransition(.numericText(value: window.used))
                    .foregroundStyle(window.level == .normal ? Color.primary : window.level.color)
            }

            if let remaining = window.remainingFraction {
                LimitBar(fraction: remaining, level: window.level)
            }

            HStack {
                if let detail = window.detailText {
                    Text(detail)
                        .monospacedDigit()
                }
                Spacer()
                if window.resetDate != nil {
                    // Re-render periodically so the countdown stays current.
                    TimelineView(.periodic(from: .now, by: window.period == .minute ? 5 : 60)) { context in
                        if let resetText = window.resetText(relativeTo: context.date) {
                            Label(resetText, systemImage: "arrow.counterclockwise")
                                .labelStyle(.titleAndIcon)
                        }
                    }
                }
            }
            .font(.caption)
            .foregroundStyle(.secondary)
        }
        .accessibilityElement(children: .combine)
    }
}

#Preview("Card – Claude Pro") {
    ProviderCardView(result: LimitsSnapshot.preview.results[0])
        .padding()
        .background(Color.groupedBackground)
}

#Preview("Card – angemeldet, noch ohne Daten") {
    ProviderCardView(result: LimitsSnapshot.previewSignedIn.results.first { $0.error != nil } ?? LimitsSnapshot.previewSignedIn.results[0])
        .padding()
        .background(Color.groupedBackground)
}

#Preview("Card – Dark Mode") {
    ProviderCardView(result: LimitsSnapshot.preview.results[0])
        .padding()
        .background(Color.groupedBackground)
        .preferredColorScheme(.dark)
}
