import Foundation

// MARK: - Protocol

/// A pluggable source of limits for one provider – a real API or a mock.
nonisolated protocol AIProviderClient: Sendable {
    var provider: ProviderID { get }
    func fetchLimits() async throws -> ProviderLimits
}

/// Placeholder for providers whose subscription usage isn't available yet:
/// checks the session and reports that no usage data can be read.
nonisolated struct SessionProviderClient: AIProviderClient {
    let provider: ProviderID

    func fetchLimits() async throws -> ProviderLimits {
        guard SessionStore.hasSession(for: provider) else { throw ProviderError.notLoggedIn }
        throw ProviderError.notSupportedYet
    }
}

// MARK: - Shared helpers

/// The provider-side reporting windows: usage reports bucket by UTC day, the week starts Monday 00:00 UTC.
nonisolated struct UsagePeriod {
    let dayStart: Date
    let dayEnd: Date
    let weekStart: Date
    let weekEnd: Date

    init(now: Date) {
        var utc = Calendar(identifier: .iso8601)
        utc.timeZone = .gmt
        dayStart = utc.startOfDay(for: now)
        dayEnd = utc.date(byAdding: .day, value: 1, to: dayStart) ?? now
        let week = utc.dateInterval(of: .weekOfYear, for: now)
        weekStart = week?.start ?? dayStart
        weekEnd = week?.end ?? dayEnd
    }
}

nonisolated enum HTTPClient {
    static let decoder: JSONDecoder = {
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .custom { decoder in
            let string = try decoder.singleValueContainer().decode(String.self)
            guard let date = parseRFC3339(string) else {
                throw DecodingError.dataCorrupted(.init(codingPath: decoder.codingPath, debugDescription: "Invalid date \(string)"))
            }
            return date
        }
        return decoder
    }()

    static func send(_ request: URLRequest) async throws -> (Data, HTTPURLResponse) {
        let (data, response) = try await URLSession.shared.data(for: request)
        guard let http = response as? HTTPURLResponse else { throw ProviderError.invalidResponse }
        return (data, http)
    }

    /// Parses RFC 3339 timestamps with or without fractional seconds.
    static func parseRFC3339(_ string: String) -> Date? {
        (try? Date(string, strategy: .iso8601))
            ?? (try? Date(string, strategy: .iso8601.year().month().day().time(includingFractionalSeconds: true)))
    }

    /// Parses Go-style durations such as "6m0s", "1.5s", "20ms" or "1h2m3s" into seconds.
    static func parseGoDuration(_ string: String) -> TimeInterval? {
        var total: TimeInterval = 0
        var number = ""
        var index = string.startIndex
        var parsedAny = false
        while index < string.endIndex {
            let character = string[index]
            if character.isNumber || character == "." {
                number.append(character)
                index = string.index(after: index)
                continue
            }
            guard let value = Double(number) else { return nil }
            let rest = string[index...]
            if rest.hasPrefix("ms") {
                total += value / 1000
                index = string.index(index, offsetBy: 2)
            } else {
                switch character {
                case "h": total += value * 3600
                case "m": total += value * 60
                case "s": total += value
                default: return nil
                }
                index = string.index(after: index)
            }
            number = ""
            parsedAny = true
        }
        return parsedAny && number.isEmpty ? total : nil
    }
}

extension HTTPURLResponse {
    nonisolated func doubleHeader(_ name: String) -> Double? {
        value(forHTTPHeaderField: name).flatMap { Double($0.trimmingCharacters(in: .whitespaces)) }
    }
}

// MARK: - Mock (demo mode)

/// Realistic demo data for Claude and Gemini: a rolling session window and a weekly limit,
/// both as percentages with reset times.
nonisolated struct MockProviderClient: AIProviderClient {
    let provider: ProviderID
    var simulatesLatency = true

    static func supports(_ provider: ProviderID) -> Bool { provider == .claude || provider == .gemini }

    func fetchLimits() async throws -> ProviderLimits {
        if simulatesLatency {
            try await Task.sleep(for: .milliseconds(Int.random(in: 350...1_200)))
        }
        return Self.makeLimits(for: provider, jitter: true)
    }

    /// Synchronous generator, also used for previews and widget placeholders.
    static func makeLimits(for provider: ProviderID, jitter: Bool = false, now: Date = .now) -> ProviderLimits {
        func vary(_ value: Double) -> Double {
            let adjusted = jitter ? value + Double.random(in: -3...3) : value
            return min(max(adjusted, 0), 100).rounded()
        }
        let period = UsagePeriod(now: now)
        let geminiWeekEnd = period.weekEnd.timeIntervalSince(now) > 2 * 86_400
            ? period.weekEnd.addingTimeInterval(-2 * 86_400)
            : period.weekEnd.addingTimeInterval(2 * 86_400)
        let windows: [LimitWindow] = switch provider {
        case .gemini:
            [
                LimitWindow(period: .session, unit: .percent, used: vary(18), limit: 100,
                            resetDate: now.addingTimeInterval(3 * 3600 + 45 * 60)),
                LimitWindow(period: .weekly, unit: .percent, used: vary(52), limit: 100,
                            resetDate: geminiWeekEnd)
            ]
        default:
            [
                LimitWindow(period: .session, unit: .percent, used: vary(42), limit: 100,
                            resetDate: now.addingTimeInterval(2 * 3600 + 13 * 60)),
                LimitWindow(period: .weekly, unit: .percent, used: vary(78), limit: 100,
                            resetDate: period.weekEnd)
            ]
        }
        return ProviderLimits(provider: provider, windows: windows, fetchedAt: now)
    }
}

// MARK: - Service

/// Queries all active providers in parallel and merges the results into a snapshot.
nonisolated struct LimitsService {
    /// Hard upper bound per provider, on top of the URL request timeout.
    var perProviderTimeout: Duration = .seconds(30)

    func clients(for settings: AppSettings) -> [any AIProviderClient] {
        settings.activeProviders.map { configuration -> any AIProviderClient in
            settings.isDemoMode
                ? MockProviderClient(provider: configuration.provider)
                : Self.liveClient(for: configuration.provider)
        }
    }

    /// The real client of a provider, independent of demo mode (also used to verify a fresh sign-in).
    static func liveClient(for provider: ProviderID) -> any AIProviderClient {
        switch provider {
        case .claude: ClaudeWebClient()
        case .gemini: GeminiWebClient()
        case .antigravity: AntigravityWebClient()
        case .chatGPT: SessionProviderClient(provider: provider)
        }
    }

    func fetchAll(settings: AppSettings, previous: LimitsSnapshot?) async -> LimitsSnapshot {
        let clients = clients(for: settings)
        let startedAt = Date.now
        // Only reuse stale data if it came from the same mode (demo vs. live).
        let previousResults = previous?.isDemo == settings.isDemoMode ? (previous?.results ?? []) : []
        let timeout = perProviderTimeout

        let results = await withTaskGroup(of: ProviderResult.self) { group in
            for client in clients {
                let fallback = previousResults.first { $0.provider == client.provider }?.limits
                group.addTask {
                    do {
                        let limits = try await Self.withTimeout(timeout) { try await client.fetchLimits() }
                        return ProviderResult(provider: client.provider, limits: limits, error: nil)
                    } catch is CancellationError {
                        // A cancelled refresh isn't a provider failure – keep the previous values silently.
                        return ProviderResult(provider: client.provider, limits: fallback, error: nil)
                    } catch {
                        // Keep the last known values so the UI can still show them (marked as stale).
                        return ProviderResult(provider: client.provider, limits: fallback, error: ProviderError(error))
                    }
                }
            }
            var collected: [ProviderResult] = []
            for await result in group { collected.append(result) }
            return collected
        }

        let order = ProviderID.allCases
        let sorted = results.sorted {
            (order.firstIndex(of: $0.provider) ?? 0) < (order.firstIndex(of: $1.provider) ?? 0)
        }
        // Only advance the timestamp if at least one provider delivered new values. Otherwise the
        // snapshot just carries old data, and marking it fresh would stop the widget from retrying.
        let fetchedAny = sorted.contains { ($0.limits?.fetchedAt ?? .distantPast) >= startedAt }
        let updatedAt = fetchedAny || previousResults.isEmpty ? Date.now : (previous?.updatedAt ?? .now)
        return LimitsSnapshot(results: sorted, updatedAt: updatedAt, isDemo: settings.isDemoMode)
    }

    /// Races `operation` against a timer and throws `ProviderError.timeout` if the timer wins.
    private static func withTimeout<T: Sendable>(_ timeout: Duration, operation: @escaping @Sendable () async throws -> T) async throws -> T {
        try await withThrowingTaskGroup(of: T.self) { group in
            group.addTask { try await operation() }
            group.addTask {
                try await Task.sleep(for: timeout)
                throw ProviderError.timeout
            }
            defer { group.cancelAll() }
            guard let value = try await group.next() else { throw ProviderError.timeout }
            return value
        }
    }
}

// MARK: - Refresher

/// Single entry point used by the app, the widget timeline and the refresh App Intent.
nonisolated enum LimitsRefresher {
    @discardableResult
    static func refresh() async -> LimitsSnapshot {
        let settings = SharedStore.loadSettings()
        let snapshot = await LimitsService().fetchAll(settings: settings, previous: SharedStore.loadSnapshot())
        SharedStore.saveSnapshot(snapshot)
        return snapshot
    }

    /// Returns the stored snapshot, fetching a fresh one if it's older than `maxAge`.
    static func refreshIfStale(maxAge: TimeInterval) async -> LimitsSnapshot {
        if let stored = SharedStore.loadSnapshot(), Date.now.timeIntervalSince(stored.updatedAt) < maxAge {
            return stored
        }
        return await refresh()
    }
}

// MARK: - Preview data

extension LimitsSnapshot {
    /// Demo snapshot for previews and widget placeholders.
    nonisolated static var preview: LimitsSnapshot {
        let results = ProviderID.allCases.filter(MockProviderClient.supports).map {
            ProviderResult(provider: $0, limits: MockProviderClient.makeLimits(for: $0), error: nil)
        }
        return LimitsSnapshot(results: results, updatedAt: .now.addingTimeInterval(-120), isDemo: true)
    }

    /// Snapshot with demo limits plus providers whose usage isn't wired up yet, for previews.
    nonisolated static var previewSignedIn: LimitsSnapshot {
        var snapshot = preview
        let unsupported = ProviderID.allCases.filter { !MockProviderClient.supports($0) }
        snapshot.results += unsupported.map { ProviderResult(provider: $0, limits: nil, error: .notSupportedYet) }
        snapshot.isDemo = false
        return snapshot
    }
}
