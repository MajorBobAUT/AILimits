import Foundation
import SwiftUI

// MARK: - Period & Unit

/// The window a value refers to.
/// `session` is a rolling usage window of a subscription (e.g. 5 hours for Claude Pro),
/// `minute` is an API rate limit.
nonisolated enum LimitPeriod: String, Codable, Sendable {
    case session
    case daily
    case weekly
    case monthly
    case minute
    /// A fixed total that never resets, e.g. the lifetime spending cap of an API key.
    case total
    /// Money or credits still available right now – not a window, so `used` holds the amount left.
    case balance
}

/// What a window is counted in.
nonisolated enum LimitUnit: String, Codable, Sendable {
    /// Utilization in percent as reported by the provider (`used` 0–100, `limit` 100).
    case percent
    /// An amount of money in `LimitWindow.currencyCode`.
    case money = "usd"
    case tokens
    case requests
    /// Credits of the provider's own unit.
    case credits
}

// MARK: - Traffic-light level

/// Traffic-light logic: green < 75 %, orange from 75 %, red from 90 %.
nonisolated enum UsageLevel: Int, Comparable, Sendable {
    case normal
    case warning
    case critical

    init(fraction: Double) {
        switch fraction {
        case ..<0.75: self = .normal
        case ..<0.90: self = .warning
        default: self = .critical
        }
    }

    var color: Color {
        switch self {
        case .normal: .green
        case .warning: .orange
        case .critical: .red
        }
    }

    static func < (lhs: UsageLevel, rhs: UsageLevel) -> Bool {
        lhs.rawValue < rhs.rawValue
    }
}

// MARK: - LimitWindow

/// A single value shown as one row in a card, e.g. today's cost or the requests-per-minute limit.
nonisolated struct LimitWindow: Codable, Hashable, Sendable, Identifiable {
    var period: LimitPeriod
    var unit: LimitUnit
    var used: Double
    /// The limit or budget the usage is measured against. Without one, no bar or percentage is shown.
    var limit: Double?
    /// Reset time as reported by the provider; `nil` if the provider doesn't report one.
    var resetDate: Date?
    /// Total tokens in this window (usage reports only), shown next to the cost.
    var tokenCount: Double?
    /// Model group the window belongs to, for providers with separate quotas per group
    /// (e.g. Antigravity: "Gemini", "Claude & GPT"). Shown in front of the title.
    var group: String?
    /// ISO 4217 code for `.money`; US dollars if the provider doesn't report another currency.
    var currency: String?

    var currencyCode: String { currency ?? "USD" }

    var id: String { [group, period.rawValue, unit.rawValue, currency].compactMap { $0 }.joined(separator: "-") }

    /// Display order: session, day, week, month, then the rate limits.
    var sortKey: Int {
        switch (period, unit) {
        case (.balance, _): -1
        case (.session, _): 0
        case (.daily, _): 1
        case (.weekly, _): 2
        case (.monthly, _): 3
        case (.total, _): 4
        case (.minute, .requests): 5
        default: 6
        }
    }

    /// Utilization between 0 and 1, or `nil` if there's nothing to compare against.
    var fraction: Double? {
        guard let limit, limit > 0 else { return nil }
        return min(max(used / limit, 0), 1)
    }

    var level: UsageLevel { UsageLevel(fraction: fraction ?? 0) }

    /// What's left between 0 and 1 – shown in the UI (battery-style), while the traffic-light
    /// level is still derived from usage.
    var remainingFraction: Double? { fraction.map { 1 - $0 } }

    var title: String { group.map { "\($0) · \(periodTitle)" } ?? periodTitle }

    private var periodTitle: String {
        switch (period, unit) {
        case (.balance, _): String(localized: "Balance", comment: "Prepaid credit still available with an API provider")
        case (.daily, .money): String(localized: "Spent Today", comment: "API cost of the current day")
        case (.weekly, .money): String(localized: "Spent This Week", comment: "API cost of the current week")
        case (.monthly, .money): String(localized: "Spent This Month", comment: "API cost of the current month")
        case (.daily, .requests): String(localized: "Requests per Day")
        case (.total, _): String(localized: "Total Limit", comment: "Fixed cap that never resets, e.g. of an API key")
        case (.session, _): String(localized: "Current Session", comment: "Rolling usage window of a subscription, e.g. 5 hours")
        case (.daily, _): String(localized: "Today", comment: "Usage of the current day")
        case (.weekly, _): String(localized: "This Week", comment: "Usage of the current week")
        case (.monthly, _): String(localized: "This Month", comment: "Usage of the current month")
        case (.minute, .requests): String(localized: "Requests per Minute")
        case (.minute, _): String(localized: "Tokens per Minute")
        }
    }

    /// Short label for the widget.
    var compactTitle: String { group.map { "\($0) · \(compactPeriodTitle)" } ?? compactPeriodTitle }

    private var compactPeriodTitle: String {
        switch (period, unit) {
        case (.balance, _): String(localized: "Balance", comment: "Prepaid credit still available with an API provider")
        case (.daily, .requests): String(localized: "Requests/day", comment: "Short label for requests per day")
        case (.total, _): String(localized: "Total", comment: "Short label for a fixed cap that never resets")
        case (.session, _): String(localized: "Session", comment: "Short label for the current usage session")
        case (.daily, _): String(localized: "Today", comment: "Usage of the current day")
        case (.weekly, _): String(localized: "Week", comment: "Short label for the current week")
        case (.monthly, _): String(localized: "Month", comment: "Short label for the current month")
        case (.minute, .requests): String(localized: "Requests/min", comment: "Short label for requests per minute")
        case (.minute, _): String(localized: "Tokens/min", comment: "Short label for tokens per minute")
        }
    }

    /// The prominent value: what's left ("80 % left") if a limit is known, otherwise the absolute amount.
    var valueText: String {
        if let remainingFraction {
            return Self.remainingText(remainingFraction)
        }
        return format(used)
    }

    /// "80 % left"
    static func remainingText(_ remaining: Double) -> String {
        let percent = remaining.formatted(.percent.precision(.fractionLength(0)))
        return String(localized: "\(percent) left", comment: "Remaining share of a limit, e.g. '80 % left'")
    }

    /// Secondary line, e.g. "$3.42 of $10.00 · 1.2M tokens" or "88 / 4,000 requests".
    var detailText: String? {
        switch unit {
        case .percent:
            return nil
        case .money:
            var parts: [String] = []
            if let limit {
                parts.append(String(localized: "\(format(used)) of \(format(limit))", comment: "Cost against budget, e.g. '$3.42 of $10.00'"))
            }
            if let tokenCount {
                parts.append(String(localized: "\(Self.format(tokenCount, unit: .tokens)) tokens", comment: "Total tokens, e.g. '1.2M tokens'"))
            }
            return parts.isEmpty ? nil : parts.joined(separator: " · ")
        case .tokens:
            guard let limit else { return nil }
            return String(localized: "\(Self.format(used, unit: .tokens)) / \(Self.format(limit, unit: .tokens)) tokens", comment: "Used / total tokens")
        case .credits:
            guard let limit else { return nil }
            let usedText = Self.format(used, unit: .credits, showsUnit: false)
            return String(localized: "\(usedText) of \(format(limit))", comment: "Cost against budget, e.g. '$3.42 of $10.00'")
        case .requests:
            guard let limit else { return nil }
            return String(localized: "\(Self.format(used, unit: .requests)) / \(Self.format(limit, unit: .requests)) requests", comment: "Used / total requests")
        }
    }

    /// Countdown ("Resets in 4 hr, 12 min") or, for weekly windows, weekday and time ("Resets Mon 01:00").
    /// Formatted in the system language and region.
    func resetText(relativeTo now: Date = .now) -> String? {
        guard let resetDate else { return nil }
        let seconds = resetDate.timeIntervalSince(now)
        // Rate limits are a momentary reading; once the minute is over, its reset time means nothing.
        if period == .minute, seconds < 1 { return nil }
        guard seconds >= 1 else {
            return String(localized: "Resets soon", comment: "Limit resets in a moment")
        }
        if period == .weekly {
            let date = resetDate.formatted(.dateTime.weekday(.abbreviated).hour().minute())
            return String(localized: "Resets \(date)", comment: "Weekday and time the weekly window resets, e.g. 'Resets Mon 01:00'")
        }
        let fields: Set<Duration.UnitsFormatStyle.Unit> = switch seconds {
        case 86_400...: [.days, .hours]
        case 3_600...: [.hours, .minutes]
        default: [.minutes, .seconds]
        }
        let countdown = Duration.seconds(seconds).formatted(.units(allowed: fields, width: .abbreviated, maximumUnitCount: 2))
        return String(localized: "Resets in \(countdown)", comment: "Countdown until the window resets, e.g. 'Resets in 4 hr, 12 min'")
    }

    /// Concise reset label without the "Resets" prefix, suited for tight widget cells
    /// alongside a reset symbol (e.g. "in 2h 13m" or "Mon, 01:00").
    func compactResetText(relativeTo now: Date = .now) -> String? {
        guard let resetDate else { return nil }
        let seconds = resetDate.timeIntervalSince(now)
        if period == .minute, seconds < 1 { return nil }
        guard seconds >= 60 else {
            return String(localized: "Soon", comment: "Compact reset time when a limit resets in under a minute")
        }
        if period == .weekly {
            return resetDate.formatted(.dateTime.weekday(.abbreviated).hour().minute())
        }
        let fields: Set<Duration.UnitsFormatStyle.Unit> = switch seconds {
        case 86_400...: [.days, .hours]
        case 3_600...: [.hours, .minutes]
        default: [.minutes]
        }
        let countdown = Duration.seconds(seconds).formatted(.units(allowed: fields, width: .narrow, maximumUnitCount: 2))
        return String(localized: "in \(countdown)", comment: "Compact countdown until a limit resets, e.g. 'in 2h 13m'")
    }

    private func format(_ value: Double) -> String {
        Self.format(value, unit: unit, currencyCode: currencyCode)
    }

    private static func creditsText(_ value: Double, showsUnit: Bool) -> String {
        let number = value.formatted(.number.precision(.fractionLength(0...(abs(value) < 100 ? 1 : 0))))
        guard showsUnit else { return number }
        return String(localized: "\(number) credits", comment: "Amount in the provider's own credits, e.g. '4,120 credits'")
    }

    static func format(_ value: Double, unit: LimitUnit, currencyCode: String = "USD", showsUnit: Bool = true) -> String {
        switch unit {
        case .percent:
            (value / 100).formatted(.percent.precision(.fractionLength(0)))
        case .money:
            value.formatted(.currency(code: currencyCode).precision(.fractionLength(2)))
        case .credits:
            creditsText(value, showsUnit: showsUnit)
        case .tokens, .requests:
            value.formatted(.number.precision(.fractionLength(0...1)).notation(.compactName))
        }
    }
}

// MARK: - Provider

/// Subscription providers the user signs in to.
nonisolated enum ProviderID: String, Codable, Sendable, CaseIterable, Identifiable {
    case claude
    case chatGPT
    case gemini
    case antigravity

    var id: String { rawValue }

    var displayName: String {
        switch self {
        case .claude: "Claude"
        case .chatGPT: "ChatGPT"
        case .gemini: "Gemini"
        case .antigravity: "Antigravity"
        }
    }

    var logo: ProviderLogo {
        switch self {
        case .claude: .claude
        case .chatGPT: .openAI
        case .gemini: .gemini
        case .antigravity: .antigravity
        }
    }

    /// Whether live usage reading is implemented for this provider.
    var isUsageSupported: Bool {
        switch self {
        case .claude, .chatGPT, .gemini, .antigravity: true
        }
    }
}

/// The values returned by one `AIProviderClient`.
nonisolated struct ProviderLimits: Codable, Hashable, Sendable {
    var windows: [LimitWindow]
    var fetchedAt: Date = .now
    /// What the values refer to, if not the whole account (the model of a rate-limit check).
    var note: String?

    /// Windows in display order: grouped by model group (in the provider's order), then by period.
    var sortedWindows: [LimitWindow] {
        var groupOrder: [String: Int] = [:]
        for window in windows where groupOrder[window.group ?? ""] == nil {
            groupOrder[window.group ?? ""] = groupOrder.count
        }
        return windows.sorted {
            let lhs = (groupOrder[$0.group ?? ""] ?? 0, $0.sortKey)
            let rhs = (groupOrder[$1.group ?? ""] ?? 0, $1.sortKey)
            return lhs < rhs
        }
    }

    var maxFraction: Double { windows.compactMap(\.fraction).max() ?? 0 }
    /// What's left of the most constrained window.
    var minRemaining: Double { 1 - maxFraction }
    var hasFraction: Bool { windows.contains { $0.fraction != nil } }
    var level: UsageLevel { UsageLevel(fraction: maxFraction) }
}

/// The result for one provider in a snapshot – may contain stale values plus an error.
nonisolated struct ProviderResult: Codable, Hashable, Sendable, Identifiable {
    var source: LimitSource
    var limits: ProviderLimits?
    var error: ProviderError?

    /// `source` is stored under the key earlier versions used for the provider.
    private enum CodingKeys: String, CodingKey {
        case source = "provider"
        case limits, error
    }

    var id: String { source.id }

    var level: UsageLevel { limits?.level ?? .normal }
    var maxFraction: Double { limits?.maxFraction ?? 0 }
}

/// Everything the app and widget display, persisted in the App Group container.
nonisolated struct LimitsSnapshot: Codable, Hashable, Sendable {
    var results: [ProviderResult]
    var updatedAt: Date
    var isDemo: Bool

    static let empty = LimitsSnapshot(results: [], updatedAt: .distantPast, isDemo: false)

    var hasData: Bool { updatedAt != .distantPast }

    /// Time of the last update ("14:32"), with the date if it wasn't today ("24 Nov, 14:32").
    var updatedTimeText: String {
        Calendar.current.isDateInToday(updatedAt)
            ? updatedAt.formatted(.dateTime.hour().minute())
            : updatedAt.formatted(.dateTime.day().month(.abbreviated).hour().minute())
    }

    /// Provider with the highest utilization – the focus of the small widget.
    var mostUtilized: ProviderResult? {
        results.filter { $0.limits != nil }.max { $0.maxFraction < $1.maxFraction }
    }

    /// Results ordered by utilization, highest first.
    var resultsByUtilization: [ProviderResult] {
        results.sorted { $0.maxFraction > $1.maxFraction }
    }
}
