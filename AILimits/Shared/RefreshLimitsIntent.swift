import AppIntents
import WidgetKit

/// Refreshes all providers – used by the interactive widget button (and available in Shortcuts).
nonisolated struct RefreshLimitsIntent: AppIntent {
    static let title: LocalizedStringResource = "Refresh Limits"
    static let description = IntentDescription("Fetches the current daily and weekly limits of all enabled AI providers.")

    func perform() async throws -> some IntentResult {
        await LimitsRefresher.refresh()
        WidgetCenter.shared.reloadAllTimelines()
        return .result()
    }
}
