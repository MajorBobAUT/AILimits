import SwiftUI

/// Settings sheet: sign in to subscriptions and demo mode – nothing else to configure.
struct SettingsView: View {
    @Bindable var viewModel: DashboardViewModel

    @Environment(\.dismiss) private var dismiss
    @State private var initialSettings: AppSettings?
    @State private var signingIn: ProviderID?
    /// Debug "Open" button: the browser stays open to log the site's requests.
    @State private var isDiscovering = false
    @State private var showsSuccess = false

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    ForEach(ProviderID.allCases) { provider in
                        accountRow(for: provider)
                    }
                } header: {
                    Text("Subscriptions")
                } footer: {
                    Text("Sign in once in the app. The session is stored only in the iOS Keychain and used to read your usage.")
                }

                Section {
                    Toggle(isOn: $viewModel.settings.isDemoMode) {
                        Label("Demo Mode", systemImage: "wand.and.stars")
                    }
                } footer: {
                    Text("Shows realistic sample data. Turns off automatically when you sign in.")
                }
            }
            .navigationTitle("Settings")
            #if os(iOS)
            .navigationBarTitleDisplayMode(.inline)
            #else
            .formStyle(.grouped)
            #endif
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button("Done", systemImage: "checkmark") { dismiss() }
                }
            }
            #if os(iOS)
            .fullScreenCover(item: $signingIn) { provider in
                loginView(for: provider)
            }
            #else
            .sheet(item: $signingIn) { provider in
                loginView(for: provider)
                    .frame(width: 420, height: 640)
            }
            #endif
        }
        .overlay(alignment: .top) {
            if showsSuccess {
                SuccessToast()
                    .transition(.move(edge: .top).combined(with: .opacity))
            }
        }
        .animation(.spring(duration: 0.4), value: showsSuccess)
        .task(id: showsSuccess) {
            guard showsSuccess else { return }
            try? await Task.sleep(for: .seconds(2.5))
            showsSuccess = false
        }
        #if os(macOS)
        .frame(width: 360, height: 420)
        #endif
        .onAppear { initialSettings = viewModel.settings }
        .onDisappear {
            // Refresh once when the sheet closes and something changed.
            if initialSettings != viewModel.settings {
                Task { await viewModel.refresh() }
            }
        }
    }

    private func loginView(for provider: ProviderID) -> some View {
        ProviderLoginView(provider: provider, discoversRequests: isDiscovering) {
            viewModel.didSignIn(to: provider)
            if !isDiscovering { showsSuccess = true }
        }
    }

    private func accountRow(for provider: ProviderID) -> some View {
        let isLoggedIn = viewModel.settings.configuration(for: provider).isLoggedIn
        return HStack(spacing: 12) {
            ProviderIcon(provider: provider, size: 28)
            VStack(alignment: .leading, spacing: 2) {
                Text(provider.displayName)
                Text(isLoggedIn ? "Signed In" : "Not Signed In")
                    .font(.caption)
                    .foregroundStyle(isLoggedIn ? .green : .secondary)
            }
            Spacer()
            if isLoggedIn {
                #if DEBUG
                // Debug-only: reopen the provider's site to capture its usage requests.
                Button("Open") {
                    isDiscovering = true
                    signingIn = provider
                }
                .buttonStyle(.bordered)
                #endif
                Button("Sign Out", role: .destructive) {
                    Task { await viewModel.signOut(of: provider) }
                }
                .buttonStyle(.borderless)
            } else {
                Button("Sign In") {
                    isDiscovering = false
                    signingIn = provider
                }
                .buttonStyle(.bordered)
            }
        }
    }
}

/// Small confirmation popup shown after the browser closed with a working session.
private struct SuccessToast: View {
    var body: some View {
        Label {
            Text("Successful", comment: "Popup after signing in, once the limits can be read")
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
            AccessibilityNotification.Announcement(String(localized: "Successful", comment: "Popup after signing in, once the limits can be read")).post()
        }
    }
}

#Preview("Einstellungen") {
    SettingsView(viewModel: DashboardViewModel(snapshot: .preview, settings: AppSettings()))
}
