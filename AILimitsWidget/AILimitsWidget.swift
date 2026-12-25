import AppIntents
import WidgetKit
import SwiftUI

// MARK: - Timeline

struct LimitsEntry: TimelineEntry {
    let date: Date
    let snapshot: LimitsSnapshot
}

struct LimitsTimelineProvider: TimelineProvider {
    /// How long a snapshot counts as current. ~48 reloads a day stay within WidgetKit's budget.
    private static let refreshInterval: TimeInterval = 30 * 60
    /// Reloads may fire a little early; a snapshot this close to `refreshInterval` is refetched anyway.
    private static let tolerance: TimeInterval = 3 * 60
    /// Retry sooner when the background fetch brought no new data (e.g. no network).
    private static let retryInterval: TimeInterval = 10 * 60

    func placeholder(in context: Context) -> LimitsEntry {
        LimitsEntry(date: .now, snapshot: .preview)
    }

    func getSnapshot(in context: Context, completion: @escaping (LimitsEntry) -> Void) {
        if context.isPreview {
            completion(LimitsEntry(date: .now, snapshot: .preview))
        } else {
            completion(LimitsEntry(date: .now, snapshot: SharedStore.loadSnapshot() ?? .preview))
        }
    }

    func getTimeline(in context: Context, completion: @escaping (Timeline<LimitsEntry>) -> Void) {
        Task {
            // Reuse the app's snapshot when it's fresh, otherwise fetch in the background.
            let maxAge = Self.refreshInterval - Self.tolerance
            let snapshot = await LimitsRefresher.refreshIfStale(maxAge: maxAge)
            let now = Date.now

            // Schedule the next reload for when this snapshot goes stale – not a fixed interval from now,
            // otherwise a snapshot the app wrote a while ago would stay on screen for almost two intervals.
            // If the fetch failed, `updatedAt` stays old and we retry sooner.
            let isFresh = now.timeIntervalSince(snapshot.updatedAt) < maxAge
            let nextReload = isFresh
                ? max(snapshot.updatedAt.addingTimeInterval(Self.refreshInterval), now.addingTimeInterval(5 * 60))
                : now.addingTimeInterval(Self.retryInterval)

            // Several entries so the reset countdowns keep moving between refreshes.
            let entries = stride(from: 0, to: nextReload.timeIntervalSince(now), by: 5 * 60).map { offset in
                LimitsEntry(date: now.addingTimeInterval(offset), snapshot: snapshot)
            }
            completion(Timeline(entries: entries, policy: .after(nextReload)))
        }
    }
}

// MARK: - Widget

struct AILimitsWidget: Widget {
    let kind = "AILimitsWidget"

    var body: some WidgetConfiguration {
        StaticConfiguration(kind: kind, provider: LimitsTimelineProvider()) { entry in
            AILimitsWidgetEntryView(entry: entry)
                .containerBackground(for: .widget) { WidgetBackground(snapshot: entry.snapshot) }
        }
        .configurationDisplayName("AI Limits")
        .description("Daily and weekly limits of your AI providers at a glance.")
        .supportedFamilies([.systemSmall, .systemMedium])
        .contentMarginsDisabled()
    }
}

/// Regular widget background, with the API wash when the small widget is all about one API entry.
/// The medium widget colors its cards instead.
private struct WidgetBackground: View {
    let snapshot: LimitsSnapshot
    @Environment(\.widgetFamily) private var family

    var body: some View {
        ZStack {
            Rectangle().fill(.background)
            if family == .systemSmall, snapshot.mostUtilized?.source.isAPI == true {
                Rectangle().fill(APIEntryTint.widget)
            }
        }
    }
}

/// Card background inside the medium widget.
private struct WidgetCardBackground: View {
    let isAPI: Bool

    var body: some View {
        let shape = ConcentricRectangle(corners: .concentric(minimum: 12), isUniform: true)
        ZStack {
            shape.fill(.fill.quaternary)
            if isAPI { shape.fill(APIEntryTint.widget) }
        }
    }
}

struct AILimitsWidgetEntryView: View {
    let entry: LimitsEntry
    @Environment(\.widgetFamily) private var family

    var body: some View {
        switch family {
        case .systemMedium:
            MediumLimitsView(entry: entry)
        default:
            SmallLimitsView(entry: entry)
        }
    }
}

// MARK: - Shared widget pieces

/// Interactive refresh button backed by `RefreshLimitsIntent`.
private struct WidgetRefreshButton: View {
    var size: CGFloat = 26
    var iconFont: Font = .caption.weight(.bold)

    var body: some View {
        Button(intent: RefreshLimitsIntent()) {
            Image(systemName: "arrow.clockwise")
                .font(iconFont)
                .frame(width: size, height: size)
                .background(.fill.tertiary, in: .circle)
        }
        .buttonStyle(.plain)
        .accessibilityLabel("Refresh")
    }
}

private struct WidgetEmptyView: View {
    @Environment(\.widgetContentMargins) private var contentMargins

    var body: some View {
        VStack(spacing: 6) {
            Image(systemName: "gauge.with.dots.needle.0percent")
                .font(.title2)
                .widgetAccentable()
            Text("No Data")
                .font(.headline)
            Text("Open the app or refresh")
                .font(.caption2)
                .foregroundStyle(.secondary)
                .multilineTextAlignment(.center)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .padding(contentMargins)
    }
}

/// Compact icon + reset timestamp row used inside medium widget cards.
private struct WidgetResetLabel: View {
    let text: String
    var fontSize: CGFloat = 9.5
    var iconSize: CGFloat = 7.5

    var body: some View {
        HStack(spacing: 3) {
            Image(systemName: "arrow.counterclockwise")
                .font(.system(size: iconSize, weight: .semibold))
                .accessibilityHidden(true)
            Text(text)
                .font(.system(size: fontSize, weight: .medium))
                .monospacedDigit()
                .lineLimit(1)
                .minimumScaleFactor(0.8)
        }
        .foregroundStyle(.secondary)
    }
}

// MARK: - Small

/// Focuses on the provider with the highest utilization.
struct SmallLimitsView: View {
    let entry: LimitsEntry
    @Environment(\.widgetContentMargins) private var contentMargins

    var body: some View {
        if let result = entry.snapshot.mostUtilized, let limits = result.limits, let first = limits.sortedWindows.first {
            VStack(alignment: .leading, spacing: 6) {
                HStack(spacing: 6) {
                    ProviderIcon(logo: result.source.logo, size: 22)
                    // The badge goes below the name: side by side, even short names would be cut off.
                    VStack(alignment: .leading, spacing: 1) {
                        Text(result.source.displayName)
                            .font(.caption.weight(.semibold))
                            .lineLimit(1)
                            .minimumScaleFactor(0.8)
                        if result.source.isAPI { APIBadge(fontSize: 7.5) }
                    }
                    Spacer(minLength: 0)
                    WidgetRefreshButton()
                }

                // What's left of the most constrained window, otherwise the first absolute value.
                Text(limits.hasFraction ? LimitWindow.remainingText(limits.minRemaining) : first.valueText)
                    .font(.system(size: 30, weight: .bold, design: .rounded))
                    .monospacedDigit()
                    .foregroundStyle(limits.hasFraction ? limits.level.color : .primary)
                    .widgetAccentable()
                    .minimumScaleFactor(0.6)
                    .lineLimit(1)

                Spacer(minLength: 0)

                ForEach(limits.sortedWindows) { window in
                    WidgetWindowCell(window: window, barHeight: 6)
                }

                // Earliest reset the provider reported, if any; amounts without a limit don't count next to real limits.
                if let resetText = limits.sortedWindows
                    .filter({ !limits.hasFraction || $0.remainingFraction != nil })
                    .compactMap({ window in window.resetDate.map { (window, $0) } })
                    .min(by: { $0.1 < $1.1 })?.0
                    .resetText(relativeTo: entry.date) {
                    Text(resetText)
                        .font(.caption2)
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                        .minimumScaleFactor(0.8)
                }
            }
            .padding(contentMargins)
        } else {
            WidgetEmptyView()
        }
    }
}

// MARK: - Medium

/// Displays at most two AI providers with session & weekly remaining limits and reset times.
struct MediumLimitsView: View {
    let entry: LimitsEntry

    private var results: [ProviderResult] {
        Array(entry.snapshot.resultsByUtilization.filter { $0.limits != nil }.prefix(2))
    }

    var body: some View {
        if results.isEmpty {
            WidgetEmptyView()
        } else if results.count == 1, let result = results.first {
            SingleProviderMediumView(result: result, entry: entry)
        } else {
            TwoProvidersMediumView(results: results, entry: entry)
        }
    }
}

/// Expanded two-tile layout when a single provider is active.
private struct SingleProviderMediumView: View {
    let result: ProviderResult
    let entry: LimitsEntry

    @Environment(\.widgetRenderingMode) private var renderingMode

    private var windows: [LimitWindow] {
        Array((result.limits?.sortedWindows ?? []).prefix(2))
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(alignment: .center, spacing: 6) {
                ProviderIcon(logo: result.source.logo, size: 20)
                Text(result.source.displayName)
                    .font(.subheadline.weight(.semibold))
                    .lineLimit(1)
                if result.source.isAPI { APIBadge(fontSize: 9) }
                if result.error != nil {
                    Image(systemName: "exclamationmark.triangle.fill")
                        .font(.caption2.weight(.semibold))
                        .foregroundStyle(renderingMode == .fullColor ? AnyShapeStyle(.orange) : AnyShapeStyle(.primary))
                        .widgetAccentable()
                }
                Text("Left · \(entry.snapshot.updatedTimeText)", comment: "Widget header: values are remaining amounts, followed by the update time, e.g. 'Left · 14:32'")
                    .font(.caption2)
                    .monospacedDigit()
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
                Spacer(minLength: 4)
                WidgetRefreshButton(size: 22, iconFont: .system(size: 10, weight: .bold))
            }
            .padding(.horizontal, 2)

            HStack(spacing: 8) {
                ForEach(windows) { window in
                    SingleProviderWindowTile(window: window, isAPI: result.source.isAPI, referenceDate: entry.date)
                }
            }
        }
        .padding(12)
    }
}

private struct SingleProviderWindowTile: View {
    let window: LimitWindow
    let isAPI: Bool
    let referenceDate: Date

    @Environment(\.widgetRenderingMode) private var renderingMode

    private var valueText: String {
        window.remainingFraction?.formatted(.percent.precision(.fractionLength(0))) ?? window.valueText
    }

    private var valueStyle: AnyShapeStyle {
        if renderingMode == .fullColor, window.remainingFraction != nil, window.level != .normal {
            AnyShapeStyle(window.level.color)
        } else {
            AnyShapeStyle(.primary)
        }
    }

    private var accessibilityDescription: String {
        [window.title, valueText, window.resetText(relativeTo: referenceDate)]
            .compactMap { $0 }
            .joined(separator: ", ")
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            Text(window.compactTitle)
                .font(.caption.weight(.medium))
                .foregroundStyle(.secondary)
                .lineLimit(1)

            Text(valueText)
                .font(.system(size: 24, weight: .bold, design: .rounded))
                .monospacedDigit()
                .foregroundStyle(valueStyle)
                .minimumScaleFactor(0.75)
                .lineLimit(1)
                .padding(.top, 1)

            Spacer(minLength: 4)

            if let remaining = window.remainingFraction {
                LimitBar(fraction: remaining, level: window.level, height: 6)
            }

            if let resetText = window.compactResetText(relativeTo: referenceDate) {
                WidgetResetLabel(text: resetText, fontSize: 10.5, iconSize: 8.5)
                    .padding(.top, 5)
            }
        }
        .padding(.horizontal, 11)
        .padding(.vertical, 9)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .background { WidgetCardBackground(isAPI: isAPI) }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(accessibilityDescription)
    }
}

/// Balanced two-column card layout for two providers side by side.
private struct TwoProvidersMediumView: View {
    let results: [ProviderResult]
    let entry: LimitsEntry

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(alignment: .center, spacing: 6) {
                Text("AI Limits")
                    .font(.footnote.weight(.semibold))
                Text("Left · \(entry.snapshot.updatedTimeText)", comment: "Widget header: values are remaining amounts, followed by the update time, e.g. 'Left · 14:32'")
                    .font(.caption2)
                    .monospacedDigit()
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
                Spacer(minLength: 4)
                WidgetRefreshButton(size: 20, iconFont: .system(size: 9.5, weight: .bold))
            }
            .padding(.horizontal, 3)

            HStack(spacing: 8) {
                ForEach(results) { result in
                    MediumProviderCard(result: result, referenceDate: entry.date)
                }
            }
        }
        .padding(11)
    }
}

private struct MediumProviderCard: View {
    let result: ProviderResult
    let referenceDate: Date

    @Environment(\.widgetRenderingMode) private var renderingMode

    private var windows: [LimitWindow] {
        Array((result.limits?.sortedWindows ?? []).prefix(2))
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack(spacing: 5) {
                ProviderIcon(logo: result.source.logo, size: 16)
                Text(result.source.displayName)
                    .font(.caption.weight(.semibold))
                    .lineLimit(1)
                if result.source.isAPI { APIBadge(fontSize: 8) }
                Spacer(minLength: 2)
                if result.error != nil {
                    Image(systemName: "exclamationmark.triangle.fill")
                        .font(.system(size: 10, weight: .semibold))
                        .foregroundStyle(renderingMode == .fullColor ? AnyShapeStyle(.orange) : AnyShapeStyle(.primary))
                        .widgetAccentable()
                }
            }

            ForEach(windows) { window in
                Spacer(minLength: 4)
                MediumCompactWindowRow(window: window, referenceDate: referenceDate)
            }
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 8)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .background { WidgetCardBackground(isAPI: result.source.isAPI) }
    }
}

private struct MediumCompactWindowRow: View {
    let window: LimitWindow
    let referenceDate: Date

    @Environment(\.widgetRenderingMode) private var renderingMode

    private var valueText: String {
        window.remainingFraction?.formatted(.percent.precision(.fractionLength(0))) ?? window.valueText
    }

    private var valueStyle: AnyShapeStyle {
        if renderingMode == .fullColor, window.remainingFraction != nil, window.level != .normal {
            AnyShapeStyle(window.level.color)
        } else {
            AnyShapeStyle(.primary)
        }
    }

    private var accessibilityDescription: String {
        [window.title, valueText, window.resetText(relativeTo: referenceDate)]
            .compactMap { $0 }
            .joined(separator: ", ")
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 2.5) {
            HStack(alignment: .firstTextBaseline, spacing: 4) {
                Text(window.compactTitle)
                    .font(.system(size: 10.5, weight: .medium))
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
                Spacer(minLength: 2)
                Text(valueText)
                    .font(.system(size: 11.5, weight: .semibold, design: .rounded))
                    .monospacedDigit()
                    .foregroundStyle(valueStyle)
                    .lineLimit(1)
            }

            if let remaining = window.remainingFraction {
                LimitBar(fraction: remaining, level: window.level, height: 4.5)
            }

            if let resetText = window.compactResetText(relativeTo: referenceDate) {
                WidgetResetLabel(text: resetText, fontSize: 9.5, iconSize: 7.5)
            }
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(accessibilityDescription)
    }
}

/// Label + value and, if a limit is known, a bar.
private struct WidgetWindowCell: View {
    let window: LimitWindow
    let barHeight: CGFloat

    var body: some View {
        VStack(spacing: 3) {
            HStack {
                Text(window.compactTitle)
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
                Spacer(minLength: 4)
                // Just the remaining percentage – the header says "left".
                Text(window.remainingFraction?.formatted(.percent.precision(.fractionLength(0))) ?? window.valueText)
                    .fontDesign(.rounded)
                    .monospacedDigit()
                    .lineLimit(1)
            }
            .font(.caption2.weight(.medium))
            if let remaining = window.remainingFraction {
                LimitBar(fraction: remaining, level: window.level, height: barHeight)
            }
        }
    }
}

// MARK: - Previews

private extension LimitsSnapshot {
    static var previewTwoProviders: LimitsSnapshot {
        let now = Date.now
        let calendar = Calendar.current
        let nextWeek = calendar.nextDate(
            after: now,
            matching: DateComponents(hour: 1, minute: 0, weekday: 2),
            matchingPolicy: .nextTime
        ) ?? now.addingTimeInterval(3 * 86_400)

        let claude = ProviderResult(
            source: .subscription(.claude),
            limits: ProviderLimits(
                windows: [
                    LimitWindow(
                        period: .session,
                        unit: .percent,
                        used: 42,
                        limit: 100,
                        resetDate: now.addingTimeInterval(2 * 3600 + 13 * 60)
                    ),
                    LimitWindow(
                        period: .weekly,
                        unit: .percent,
                        used: 78,
                        limit: 100,
                        resetDate: nextWeek
                    )
                ],
                fetchedAt: now
            )
        )
        let gemini = ProviderResult(
            source: .subscription(.gemini),
            limits: ProviderLimits(
                windows: [
                    LimitWindow(
                        period: .session,
                        unit: .percent,
                        used: 16,
                        limit: 100,
                        resetDate: now.addingTimeInterval(4 * 3600 + 5 * 60)
                    ),
                    LimitWindow(
                        period: .weekly,
                        unit: .percent,
                        used: 92,
                        limit: 100,
                        resetDate: nextWeek.addingTimeInterval(2 * 86_400)
                    )
                ],
                fetchedAt: now
            )
        )
        return LimitsSnapshot(results: [claude, gemini], updatedAt: now, isDemo: true)
    }
}

#Preview("Small", as: .systemSmall) {
    AILimitsWidget()
} timeline: {
    LimitsEntry(date: .now, snapshot: .preview)
    LimitsEntry(date: .now, snapshot: .empty)
}

#Preview("Medium", as: .systemMedium) {
    AILimitsWidget()
} timeline: {
    LimitsEntry(date: .now, snapshot: .previewTwoProviders)
    LimitsEntry(date: .now, snapshot: .preview)
    LimitsEntry(date: .now, snapshot: .empty)
}
