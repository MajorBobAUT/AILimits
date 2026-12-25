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
    var isBusy = false
    /// Runs a rate-limit check that costs a few tokens, for connections that offer nothing else.
    var onProbe: ((APIConnection) -> Void)?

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

            if let connection = result.source.connection, connection.requiresPaidProbe, let onProbe {
                probeFooter(connection, onProbe: onProbe)
            }

            if let error = result.error {
                Label(error.localizedDescription, systemImage: error.symbolName)
                    .font(.footnote)
                    .foregroundStyle(.orange)
            }
        }
        .padding(16)
        .background {
            RoundedRectangle(cornerRadius: 24, style: .continuous)
                .fill(Color.cardBackground)
                .overlay {
                    if result.source.isAPI {
                        RoundedRectangle(cornerRadius: 24, style: .continuous).fill(APIEntryTint())
                    }
                }
        }
        .accessibilityElement(children: .contain)
    }

    private var header: some View {
        HStack(spacing: 12) {
            ProviderIcon(logo: result.source.logo)
            VStack(alignment: .leading, spacing: 1) {
                HStack(spacing: 6) {
                    Text(result.source.displayName)
                        .font(.headline)
                        .lineLimit(1)
                    if result.source.isAPI { APIBadge() }
                }
                // With a name of its own, the card still says which provider it is.
                if let connection = result.source.connection, connection.name != nil {
                    Text(connection.provider.displayName)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
            }
            Spacer(minLength: 8)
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

extension ProviderCardView {
    private func probeFooter(_ connection: APIConnection, onProbe: @escaping (APIConnection) -> Void) -> some View {
        HStack {
            VStack(alignment: .leading, spacing: 2) {
                if let limits = result.limits {
                    Text("Checked \(limits.fetchedAt.formatted(.relative(presentation: .named)))", comment: "When the rate limits were last checked, e.g. 'Checked 5 minutes ago'")
                    if let note = limits.note { Text(verbatim: note) }
                }
                Text("Each check costs a few tokens")
            }
            .font(.caption)
            .foregroundStyle(.secondary)
            Spacer()
            Button("Check Now") { onProbe(connection) }
                .buttonStyle(.bordered)
                .controlSize(.small)
                .disabled(isBusy)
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
