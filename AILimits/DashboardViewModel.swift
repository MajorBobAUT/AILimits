import Foundation
import Observation
import WidgetKit

enum DashboardFilter: String, CaseIterable, Identifiable {
    case all
    case critical

    var id: String { rawValue }

    var title: String {
        switch self {
        case .all: String(localized: "All", comment: "Filter pill showing all providers")
        case .critical: String(localized: "Critical", comment: "Filter pill showing providers at 75 % or more")
        }
    }
}

@Observable
final class DashboardViewModel {
    private(set) var snapshot: LimitsSnapshot
    private(set) var isRefreshing = false
    /// Incremented after every refresh; drives `.sensoryFeedback`.
    private(set) var refreshCount = 0

    var filter: DashboardFilter = .all

    var settings: AppSettings {
        didSet {
            guard settings != oldValue else { return }
            SharedStore.saveSettings(settings)
        }
    }

    init(snapshot: LimitsSnapshot? = nil, settings: AppSettings? = nil) {
        self.snapshot = snapshot ?? SharedStore.loadSnapshot() ?? .empty
        self.settings = settings ?? SharedStore.loadSettings()
    }

    // MARK: Derived state

    /// Results of the active sources, filtered by the selected pill.
    var visibleResults: [ProviderResult] {
        // Sources missing from the snapshot appear as empty cards until the fetch completes.
        // The settings are the truth for a connection's name; the snapshot may still hold an older one.
        let results = settings.activeSources.map { source in
            let stored = snapshot.results.first { $0.id == source.id }
            return ProviderResult(source: source, limits: stored?.limits, error: stored?.error)
        }
        switch filter {
        case .all: return results
        case .critical: return results.filter { $0.level >= .warning }
        }
    }

    /// Number of providers at or above 75 % – shown on the "Critical" pill.
    var criticalCount: Int {
        let active = Set(settings.activeSources.map(\.id))
        return snapshot.results.filter { active.contains($0.id) && $0.level >= .warning }.count
    }

    // MARK: Actions

    /// Queries all providers in parallel, stores the snapshot in the App Group and reloads widgets.
    /// - Parameter probing: Connection to check although that costs a few tokens – only on the user's request.
    func refresh(probing: APIConnection.ID? = nil) async {
        guard !isRefreshing else { return }
        isRefreshing = true
        defer {
            isRefreshing = false
            refreshCount += 1
        }

        SharedStore.saveSettings(settings)
        await ProviderLoginView.syncSessions(for: settings.providers.filter(\.isLoggedIn).map(\.provider))
        // Unstructured task: SwiftUI may cancel the `.refreshable` task when the view re-renders,
        // which would otherwise abort every in-flight provider request.
        snapshot = await Task { await LimitsRefresher.refresh(probing: probing) }.value
        WidgetCenter.shared.reloadAllTimelines()
    }

    /// Called after a successful sign-in. The first sign-in turns demo mode off and stores
    /// already-fetched limits (if available) so the card appears populated immediately.
    func didSignIn(to provider: ProviderID, limits: ProviderLimits? = nil) {
        guard let index = settings.providers.firstIndex(where: { $0.provider == provider }) else { return }
        settings.providers[index].isLoggedIn = true
        settings.isDemoMode = false

        if let limits { store(limits, for: .subscription(provider)) }
    }

    /// Shows freshly fetched limits immediately, without waiting for the next refresh of everything.
    private func store(_ limits: ProviderLimits, for source: LimitSource) {
        let stored = snapshot.isDemo ? [] : snapshot.results
        let results = settings.activeSources.compactMap { active in
            active.id == source.id
                ? ProviderResult(source: source, limits: limits)
                : stored.first { $0.id == active.id }
        }
        updateSnapshot(LimitsSnapshot(results: results, updatedAt: .now, isDemo: false))
    }

    private func updateSnapshot(_ newValue: LimitsSnapshot) {
        snapshot = newValue
        SharedStore.saveSnapshot(newValue)
        WidgetCenter.shared.reloadAllTimelines()
    }

    // MARK: API connections

    /// Checks the key with a real request, then stores it. `connection` may be new or an edited one;
    /// nothing is saved if the check fails.
    /// - Parameter key: New key, or `nil` to keep the stored one.
    func save(_ connection: APIConnection, key newKey: String?) async throws {
        guard let key = newKey ?? KeychainStore.token(for: connection.keychainAccount) else { throw ProviderError.missingKey }
        let limits: ProviderLimits
        do {
            limits = try await APIClient(connection: connection, key: key).fetchLimits()
        } catch let error as CancellationError {
            throw error
        } catch {
            throw ProviderError(error)
        }
        // The form was closed while the request was running.
        try Task.checkCancellation()

        if let newKey, !KeychainStore.setToken(newKey, for: connection.keychainAccount) {
            throw ProviderError.unknown(String(localized: "The key couldn’t be saved in the Keychain"))
        }
        if let index = settings.connections.firstIndex(where: { $0.id == connection.id }) {
            settings.connections[index] = connection
        } else {
            settings.connections.append(connection)
        }
        settings.isDemoMode = false
        store(limits, for: .api(connection))
    }

    func remove(_ connection: APIConnection) {
        KeychainStore.deleteToken(for: connection.keychainAccount)
        settings.connections.removeAll { $0.id == connection.id }
        removeResult(of: .api(connection))
    }

    private func removeResult(of source: LimitSource) {
        var updated = snapshot
        updated.results.removeAll { $0.id == source.id }
        if !settings.hasAnySource {
            settings.isDemoMode = true
            updated = .empty
        }
        updateSnapshot(updated)
    }

    // MARK: Sign-out

    func signOut(of provider: ProviderID) async {
        let remaining = settings.providers.filter { $0.isLoggedIn && $0.provider != provider }.map(\.provider)
        await ProviderLoginView.signOut(of: provider, remaining: remaining)
        guard let index = settings.providers.firstIndex(where: { $0.provider == provider }) else { return }
        settings.providers[index].isLoggedIn = false
        removeResult(of: .subscription(provider))
    }

    /// Picks up snapshots written by the widget's refresh intent while the app was in the background.
    func reloadFromStore() {
        if let stored = SharedStore.loadSnapshot(), stored.updatedAt > snapshot.updatedAt {
            snapshot = stored
        }
    }
}
