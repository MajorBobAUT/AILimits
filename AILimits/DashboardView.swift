import SwiftUI

/// Dashboard: list of provider cards plus a floating Liquid Glass control layer.
struct DashboardView: View {
    @Bindable var viewModel: DashboardViewModel

    @State private var isShowingSettings = false
    @State private var signedInSuccessProvider: ProviderID?
    @State private var refreshTapCount = 0
    @Environment(\.scenePhase) private var scenePhase
    @Namespace private var glassNamespace

    var body: some View {
        NavigationStack {
            // Re-evaluated every minute so "2 min ago" stays accurate.
            TimelineView(.everyMinute) { context in
                content
                    .navigationSubtitle(subtitle(at: context.date))
            }
            .navigationTitle("AI Limits")
            .background(Color.groupedBackground)
            .refreshable { await viewModel.refresh() }
            .toolbar {
                ToolbarItem(placement: .primaryAction) {
                    Button("Settings", systemImage: "gearshape") {
                        isShowingSettings = true
                    }
                }
            }
            .safeAreaInset(edge: .bottom) { floatingControls }
            .sheet(isPresented: $isShowingSettings) {
                SettingsView(viewModel: viewModel) { provider in
                    isShowingSettings = false
                    signedInSuccessProvider = provider
                }
            }
        }
        .overlay(alignment: .top) {
            if let provider = signedInSuccessProvider {
                SignInSuccessToast(provider: provider)
                    .transition(.move(edge: .top).combined(with: .opacity))
            }
        }
        .animation(.spring(duration: 0.4), value: signedInSuccessProvider)
        .task(id: signedInSuccessProvider) {
            guard signedInSuccessProvider != nil else { return }
            try? await Task.sleep(for: .seconds(3))
            signedInSuccessProvider = nil
        }
        .sensoryFeedback(.impact(weight: .light), trigger: refreshTapCount)
        .sensoryFeedback(.success, trigger: viewModel.refreshCount)
        .sensoryFeedback(.success, trigger: signedInSuccessProvider) { _, provider in provider != nil }
        .task {
            // Fetch on launch when there's no data yet or it's older than 5 minutes.
            if !viewModel.snapshot.hasData || Date.now.timeIntervalSince(viewModel.snapshot.updatedAt) > 300 {
                await viewModel.refresh()
            }
        }
        .onChange(of: scenePhase) { _, phase in
            if phase == .active { viewModel.reloadFromStore() }
        }
    }

    // MARK: Content

    private var content: some View {
        ScrollView {
            LazyVStack(spacing: 14) {
                ForEach(viewModel.visibleResults) { result in
                    ProviderCardView(result: result, isBusy: viewModel.isRefreshing) { connection in
                        Task { await viewModel.refresh(probing: connection.id) }
                    }
                        .transition(.opacity.combined(with: .scale(scale: 0.97)))
                }
            }
            .padding(.horizontal)
            .padding(.vertical, 8)
            .animation(.smooth, value: viewModel.visibleResults)
        }
        .overlay { emptyState }
    }

    @ViewBuilder
    private var emptyState: some View {
        if viewModel.visibleResults.isEmpty {
            if viewModel.settings.activeSources.isEmpty {
                ContentUnavailableView {
                    Label("Connect a Provider", systemImage: "person.crop.circle.badge.plus")
                } description: {
                    Text("Sign in once with Claude, ChatGPT, Gemini or Antigravity, or add an API key – the limits then update automatically.")
                } actions: {
                    Button("Open Settings") { isShowingSettings = true }
                        .buttonStyle(.borderedProminent)
                }
            } else if viewModel.filter == .critical {
                ContentUnavailableView(
                    "All Clear",
                    systemImage: "checkmark.circle",
                    description: Text("No provider is above 75 %.")
                )
            } else if viewModel.isRefreshing {
                ProgressView("Loading limits…")
            } else {
                ContentUnavailableView(
                    "No Data Yet",
                    systemImage: "gauge.with.dots.needle.0percent",
                    description: Text("Pull down or tap Refresh.")
                )
            }
        }
    }

    private func subtitle(at date: Date) -> String {
        guard viewModel.snapshot.hasData else {
            return String(localized: "Not updated yet")
        }
        let time = viewModel.snapshot.updatedTimeText
        if viewModel.snapshot.isDemo {
            return String(localized: "Demo · Last updated \(time)", comment: "Subtitle in demo mode, e.g. 'Demo · Last updated 14:32'")
        }
        return String(localized: "Last updated \(time)", comment: "Subtitle, e.g. 'Last updated 14:32'")
    }

    // MARK: Floating Liquid Glass controls

    /// Floating control layer – the only place that uses custom Liquid Glass.
    private var floatingControls: some View {
        // Container spacing below the HStack spacing keeps the pills separate at rest but lets them morph.
        GlassEffectContainer(spacing: 8) {
            HStack(spacing: 10) {
                ForEach(DashboardFilter.allCases) { filter in
                    filterPill(filter)
                }
                Spacer(minLength: 0)
                refreshButton
            }
        }
        .padding(.horizontal, 20)
        .padding(.bottom, 4)
    }

    private func filterPill(_ filter: DashboardFilter) -> some View {
        let isSelected = viewModel.filter == filter
        return Button {
            withAnimation(.smooth) { viewModel.filter = filter }
        } label: {
            HStack(spacing: 6) {
                Text(filter.title)
                if filter == .critical, viewModel.criticalCount > 0 {
                    Text(viewModel.criticalCount, format: .number)
                        .fontDesign(.rounded)
                        .monospacedDigit()
                        .padding(.horizontal, 6)
                        .background(isSelected ? AnyShapeStyle(.white.opacity(0.25)) : AnyShapeStyle(Color.orange.opacity(0.2)), in: .capsule)
                }
            }
            .font(.subheadline.weight(.semibold))
            .foregroundStyle(isSelected ? AnyShapeStyle(.white) : AnyShapeStyle(.primary))
            .padding(.horizontal, 16)
            .padding(.vertical, 11)
            .contentShape(.capsule)
        }
        .buttonStyle(.plain)
        .glassEffect(isSelected ? .regular.tint(.accentColor).interactive() : .regular.interactive(), in: .capsule)
        .glassEffectID(filter.id, in: glassNamespace)
        .accessibilityAddTraits(isSelected ? .isSelected : [])
    }

    private var refreshButton: some View {
        Button {
            refreshTapCount += 1
            Task { await viewModel.refresh() }
        } label: {
            Image(systemName: "arrow.clockwise")
                .font(.title3.weight(.semibold))
                .symbolEffect(.rotate, options: .repeat(.continuous), isActive: viewModel.isRefreshing)
                .foregroundStyle(.white)
                .frame(width: 52, height: 52)
                .contentShape(.circle)
        }
        .buttonStyle(.plain)
        .glassEffect(.regular.tint(.accentColor).interactive(), in: .circle)
        .glassEffectID("refresh", in: glassNamespace)
        .keyboardShortcut("r", modifiers: .command)
        .disabled(viewModel.isRefreshing)
        .accessibilityLabel("Refresh")
    }
}

/// Confirmation toast shown on the main screen after an automated sign-in succeeds.
private struct SignInSuccessToast: View {
    let provider: ProviderID

    private var message: String {
        String(
            localized: "\(provider.displayName) connected",
            comment: "Success banner on the main screen after signing in to a provider, e.g. 'Claude connected'"
        )
    }

    var body: some View {
        Label {
            Text(message)
        } icon: {
            Image(systemName: "checkmark.circle.fill")
                .foregroundStyle(.green)
        }
        .font(.subheadline.weight(.semibold))
        .padding(.horizontal, 16)
        .padding(.vertical, 10)
        .glassEffect(.regular, in: .capsule)
        .padding(.top, 8)
        .onAppear {
            // VoiceOver users don't see the popup, so announce it.
            AccessibilityNotification.Announcement(message).post()
        }
    }
}

#Preview("Dashboard – Demo") {
    DashboardView(viewModel: DashboardViewModel(snapshot: .preview, settings: AppSettings()))
}

#Preview("Dashboard – Angemeldet") {
    DashboardView(viewModel: DashboardViewModel(
        snapshot: .previewSignedIn,
        settings: AppSettings(isDemoMode: false, providers: ProviderID.allCases.map { ProviderConfiguration(provider: $0, isLoggedIn: true) })
    ))
}

#Preview("Dashboard – Dark Mode") {
    DashboardView(viewModel: DashboardViewModel(snapshot: .preview, settings: AppSettings()))
        .preferredColorScheme(.dark)
}

#Preview("Dashboard – Nicht angemeldet") {
    DashboardView(viewModel: DashboardViewModel(snapshot: .empty, settings: AppSettings(isDemoMode: false)))
}
