import SwiftUI

@main struct AILimitsApp: App {
    @State private var viewModel = DashboardViewModel()

    var body: some Scene {
        #if os(macOS)
        // A single compact window, never larger than an iPhone display (Pro Max: 440 × 956 pt).
        Window("AI Limits", id: "main") {
            DashboardView(viewModel: viewModel)
                .frame(minWidth: 340, idealWidth: 390, maxWidth: 440,
                       minHeight: 500, idealHeight: 760, maxHeight: 956)
        }
        .defaultSize(width: 390, height: 760)
        .windowResizability(.contentSize)
        #else
        WindowGroup {
            DashboardView(viewModel: viewModel)
        }
        #endif
    }
}
