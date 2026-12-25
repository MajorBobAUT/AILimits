import Foundation

// MARK: - Protocol

/// A pluggable source of limits for one provider – a real API or a mock.
nonisolated protocol AIProviderClient: Sendable {
    func fetchLimits() async throws -> ProviderLimits
}

// MARK: - Shared helpers

/// The provider-side reporting windows: usage reports bucket by UTC day, the week starts Monday 00:00 UTC.
nonisolated struct UsagePeriod {
    let dayStart: Date
    let dayEnd: Date
    let weekStart: Date
    let weekEnd: Date
    let monthStart: Date
    let monthEnd: Date

    init(now: Date) {
        var utc = Calendar(identifier: .iso8601)
        utc.timeZone = .gmt
        dayStart = utc.startOfDay(for: now)
        dayEnd = utc.date(byAdding: .day, value: 1, to: dayStart) ?? now
        let week = utc.dateInterval(of: .weekOfYear, for: now)
        weekStart = week?.start ?? dayStart
        weekEnd = week?.end ?? dayEnd
        let month = utc.dateInterval(of: .month, for: now)
        monthStart = month?.start ?? dayStart
        monthEnd = month?.end ?? dayEnd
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

// MARK: - Demo mode

/// Realistic sample data: two subscriptions and a few API connections, none of them real.
nonisolated enum DemoData {
    static let sources: [LimitSource] = [
        .subscription(.claude),
        .subscription(.gemini),
        .api(connection("0A1D0000-0000-4000-8000-000000000001", .elevenLabs)),
        .api(connection("0A1D0000-0000-4000-8000-000000000002", .openAI, budget: 50)),
        .api(connection("0A1D0000-0000-4000-8000-000000000003", .openRouter)),
        .api(connection("0A1D0000-0000-4000-8000-000000000004", .deepSeek))
    ]

    /// Fixed IDs, so demo cards keep their identity across refreshes.
    private static func connection(_ id: String, _ provider: APIProvider, budget: Double? = nil) -> APIConnection {
        APIConnection(id: UUID(uuidString: id) ?? UUID(), provider: provider, keyKind: .admin, monthlyBudget: budget)
    }

    static func limits(for source: LimitSource, jitter: Bool = false, now: Date = .now) -> ProviderLimits {
        let period = UsagePeriod(now: now)
        func percent(_ value: Double) -> Double {
            min(max(jitter ? value + Double.random(in: -3...3) : value, 0), 100).rounded()
        }
        func amount(_ value: Double) -> Double { jitter ? value * Double.random(in: 0.98...1.02) : value }

        let windows: [LimitWindow]
        switch source {
        case .subscription(.gemini):
            let weekEnd = period.weekEnd.addingTimeInterval(period.weekEnd.timeIntervalSince(now) > 2 * 86_400 ? -2 * 86_400 : 2 * 86_400)
            windows = [
                LimitWindow(period: .session, unit: .percent, used: percent(18), limit: 100, resetDate: now.addingTimeInterval(3 * 3600 + 45 * 60)),
                LimitWindow(period: .weekly, unit: .percent, used: percent(52), limit: 100, resetDate: weekEnd)
            ]
        case .subscription:
            windows = [
                LimitWindow(period: .session, unit: .percent, used: percent(42), limit: 100, resetDate: now.addingTimeInterval(2 * 3600 + 13 * 60)),
                LimitWindow(period: .weekly, unit: .percent, used: percent(78), limit: 100, resetDate: period.weekEnd)
            ]
        case .api(let connection):
            windows = switch connection.provider {
            case .elevenLabs:
                [LimitWindow(period: .monthly, unit: .credits, used: amount(64_200), limit: 100_000, resetDate: now.addingTimeInterval(9 * 86_400 + 5 * 3600))]
            case .openAI:
                [
                    LimitWindow(period: .daily, unit: .money, used: amount(1.84), resetDate: period.dayEnd),
                    LimitWindow(period: .monthly, unit: .money, used: amount(21.37), limit: connection.monthlyBudget, resetDate: period.monthEnd)
                ]
            case .openRouter:
                [
                    LimitWindow(period: .balance, unit: .money, used: amount(74.75)),
                    LimitWindow(period: .weekly, unit: .money, used: amount(6.2), limit: 20, resetDate: period.weekEnd)
                ]
            default:
                [LimitWindow(period: .balance, unit: .money, used: amount(12.48))]
            }
        }
        return ProviderLimits(windows: windows, fetchedAt: now)
    }
}

nonisolated struct DemoClient: AIProviderClient {
    let source: LimitSource

    func fetchLimits() async throws -> ProviderLimits {
        try await Task.sleep(for: .milliseconds(Int.random(in: 350...1_200)))
        return DemoData.limits(for: source, jitter: true)
    }
}

/// Stands in for a connection whose key is gone from the Keychain.
nonisolated private struct MissingKeyClient: AIProviderClient {
    func fetchLimits() async throws -> ProviderLimits { throw ProviderError.missingKey }
}

// MARK: - Service

/// Queries all active sources in parallel and merges the results into a snapshot.
nonisolated struct LimitsService {
    /// Hard upper bound per source, on top of the URL request timeout.
    var perSourceTimeout: Duration = .seconds(30)
    /// Requests in flight at once, so many connections don't exhaust the widget's memory and time.
    var maxConcurrent = 6
    /// Sources that haven't started by then keep their previous values, so a widget refresh always finishes.
    var startDeadline: Duration = .seconds(45)
    /// Replaceable in tests.
    var makeClient: @Sendable (LimitSource, _ isDemo: Bool) -> any AIProviderClient = { source, isDemo in
        isDemo ? DemoClient(source: source) : Self.liveClient(for: source)
    }

    /// The real client of a source, independent of demo mode.
    static func liveClient(for source: LimitSource) -> any AIProviderClient {
        switch source {
        case .subscription(let provider):
            return liveClient(for: provider)
        case .api(let connection):
            guard let key = KeychainStore.token(for: connection.keychainAccount) else { return MissingKeyClient() }
            return APIClient(connection: connection, key: key)
        }
    }

    /// The real client of a subscription (also used to verify a fresh sign-in).
    static func liveClient(for provider: ProviderID) -> any AIProviderClient {
        switch provider {
        case .claude: ClaudeWebClient()
        case .gemini: GeminiWebClient()
        case .antigravity: AntigravityWebClient()
        case .chatGPT: ChatGPTWebClient()
        }
    }

    /// - Parameter probing: Connection the user explicitly asked to check although that costs tokens.
    ///   All others with `requiresPaidProbe` keep their previous values.
    func fetchAll(settings: AppSettings, previous: LimitsSnapshot?, probing: APIConnection.ID? = nil) async -> LimitsSnapshot {
        let startedAt = Date.now
        // Only reuse stale data if it came from the same mode (demo vs. live).
        let previousResults = previous?.isDemo == settings.isDemoMode ? (previous?.results ?? []) : []
        let isDemo = settings.isDemoMode

        var results: [String: ProviderResult] = [:]
        var pending: [LimitSource] = []
        for source in settings.activeSources {
            let earlier = previousResults.first { $0.id == source.id }
            // Until new values arrive (or if none do), show the previous ones.
            results[source.id] = ProviderResult(source: source, limits: earlier?.limits, error: earlier?.error)
            if isDemo || source.connection?.requiresPaidProbe != true || source.connection?.id == probing {
                pending.append(source)
            }
        }
        let hasPending = !pending.isEmpty
        let deadline = ContinuousClock.now + startDeadline

        await withTaskGroup(of: ProviderResult.self) { group in
            func startNext() {
                guard !pending.isEmpty else { return }
                let source = pending.removeFirst()
                let fallback = results[source.id]?.limits
                guard ContinuousClock.now < deadline else {
                    results[source.id] = ProviderResult(source: source, limits: fallback, error: .timeout)
                    return startNext()
                }
                let client = makeClient(source, isDemo)
                let timeout = perSourceTimeout
                group.addTask {
                    do {
                        let limits = try await Self.withTimeout(timeout) { try await client.fetchLimits() }
                        return ProviderResult(source: source, limits: limits, error: nil)
                    } catch is CancellationError {
                        // A cancelled refresh isn't a provider failure – keep the previous values silently.
                        return ProviderResult(source: source, limits: fallback, error: nil)
                    } catch {
                        // Keep the last known values so the UI can still show them (marked as stale).
                        return ProviderResult(source: source, limits: fallback, error: ProviderError(error))
                    }
                }
            }
            for _ in 0..<maxConcurrent { startNext() }
            for await result in group {
                results[result.id] = result
                startNext()
            }
        }

        let sorted = settings.activeSources.compactMap { results[$0.id] }
        // Only advance the timestamp if at least one source delivered new values. Otherwise the
        // snapshot just carries old data, and marking it fresh would stop the widget from retrying.
        let fetchedAny = sorted.contains { ($0.limits?.fetchedAt ?? .distantPast) >= startedAt }
        let updatedAt = fetchedAny || previousResults.isEmpty || !hasPending ? Date.now : (previous?.updatedAt ?? .now)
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
    static func refresh(probing: APIConnection.ID? = nil) async -> LimitsSnapshot {
        let settings = SharedStore.loadSettings()
        var snapshot = await LimitsService().fetchAll(settings: settings, previous: SharedStore.loadSnapshot(), probing: probing)
        // Something may have been removed or renamed while the requests were running.
        let current = SharedStore.loadSettings()
        if current != settings, current.isDemoMode == settings.isDemoMode {
            snapshot.results = current.activeSources.compactMap { source in
                snapshot.results.first { $0.id == source.id }.map {
                    ProviderResult(source: source, limits: $0.limits, error: $0.error)
                }
            }
        }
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
        let results = DemoData.sources.map { ProviderResult(source: $0, limits: DemoData.limits(for: $0)) }
        return LimitsSnapshot(results: results, updatedAt: .now.addingTimeInterval(-120), isDemo: true)
    }

    /// Snapshot with demo limits plus signed-in providers without usage limits, for previews.
    nonisolated static var previewSignedIn: LimitsSnapshot {
        var snapshot = preview
        snapshot.results += [ProviderID.chatGPT, .antigravity].map { ProviderResult(source: .subscription($0), error: .noUsageLimits) }
        snapshot.isDemo = false
        return snapshot
    }
}
