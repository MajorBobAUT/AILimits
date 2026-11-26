import Foundation

/// Persists settings (UserDefaults) and the last snapshot (JSON file) in the shared App Group container,
/// so the app and the widget always read the same state.
nonisolated enum SharedStore {
    private static let settingsKey = "appSettings.v1"
    private static let snapshotFileName = "limits-snapshot.json"

    private static var defaults: UserDefaults {
        UserDefaults(suiteName: AppGroup.identifier) ?? .standard
    }

    private static var snapshotURL: URL {
        let container = FileManager.default.containerURL(forSecurityApplicationGroupIdentifier: AppGroup.identifier)
            ?? URL.applicationSupportDirectory
        return container.appending(path: snapshotFileName)
    }

    // MARK: Settings

    static func loadSettings() -> AppSettings {
        guard let data = defaults.data(forKey: settingsKey),
              var settings = try? JSONDecoder().decode(AppSettings.self, from: data) else {
            return AppSettings()
        }
        // Add providers introduced in newer versions.
        for provider in ProviderID.allCases where !settings.providers.contains(where: { $0.provider == provider }) {
            settings.providers.append(ProviderConfiguration(provider: provider))
        }
        return settings
    }

    static func saveSettings(_ settings: AppSettings) {
        guard let data = try? JSONEncoder().encode(settings) else { return }
        defaults.set(data, forKey: settingsKey)
    }

    // MARK: Snapshot

    static func loadSnapshot() -> LimitsSnapshot? {
        guard let data = try? Data(contentsOf: snapshotURL) else { return nil }
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        return try? decoder.decode(LimitsSnapshot.self, from: data)
    }

    static func saveSnapshot(_ snapshot: LimitsSnapshot) {
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        guard let data = try? encoder.encode(snapshot) else { return }
        try? FileManager.default.createDirectory(at: snapshotURL.deletingLastPathComponent(), withIntermediateDirectories: true)
        try? data.write(to: snapshotURL, options: [.atomic])
    }
}
