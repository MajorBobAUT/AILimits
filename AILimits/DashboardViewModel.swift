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

    /// Results of the active providers, filtered by the selected pill.
    var visibleResults: [ProviderResult] {
        // Providers missing from the snapshot (e.g. a key was just added) appear as empty cards until the fetch completes.
        let results = settings.activeProviders.map { configuration in
            snapshot.results.first { $0.provider == configuration.provider }
                ?? ProviderResult(provider: configuration.provider)
        }
        switch filter {
        case .all: return results
        case .critical: return results.filter { $0.level >= .warning }
        }
    }

    /// Number of providers at or above 75 % – shown on the "Critical" pill.
    var criticalCount: Int {
        let active = Set(settings.activeProviders.map(\.provider))
        return snapshot.results.filter { active.contains($0.provider) && $0.level >= .warning }.count
    }

    // MARK: Actions

    /// Queries all providers in parallel, stores the snapshot in the App Group and reloads widgets.
    func refresh() async {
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
        snapshot = await Task { await LimitsRefresher.refresh() }.value
        WidgetCenter.shared.reloadAllTimelines()
    }

    /// Called after a successful sign-in. The first sign-in turns demo mode off and stores
    /// already-fetched limits (if available) so the card appears populated immediately.
    func didSignIn(to provider: ProviderID, limits: ProviderLimits? = nil) {
        guard let index = settings.providers.firstIndex(where: { $0.provider == provider }) else { return }
        settings.providers[index].isLoggedIn = true
        settings.isDemoMode = false

        if let limits {
            var results = snapshot.isDemo ? [] : snapshot.results
            let entry = ProviderResult(provider: provider, limits: limits, error: nil)
            if let existing = results.firstIndex(where: { $0.provider == provider }) {
                results[existing] = entry
            } else {
                results.append(entry)
            }
            let order = ProviderID.allCases
            results.sort { (order.firstIndex(of: $0.provider) ?? 0) < (order.firstIndex(of: $1.provider) ?? 0) }
            snapshot = LimitsSnapshot(results: results, updatedAt: .now, isDemo: false)
            SharedStore.saveSnapshot(snapshot)
            WidgetCenter.shared.reloadAllTimelines()
        }
    }

    func signOut(of provider: ProviderID) async {
        let remaining = settings.providers.filter { $0.isLoggedIn && $0.provider != provider }.map(\.provider)
        await ProviderLoginView.signOut(of: provider, remaining: remaining)
        guard let index = settings.providers.firstIndex(where: { $0.provider == provider }) else { return }
        settings.providers[index].isLoggedIn = false
        snapshot.results.removeAll { $0.provider == provider }
        if !settings.hasAnyLogin {
            settings.isDemoMode = true
            snapshot = .empty
        }
        SharedStore.saveSnapshot(snapshot)
        WidgetCenter.shared.reloadAllTimelines()
    }

    /// Picks up snapshots written by the widget's refresh intent while the app was in the background.
    func reloadFromStore() {
        if let stored = SharedStore.loadSnapshot(), stored.updatedAt > snapshot.updatedAt {
            snapshot = stored
        }
    }
}
