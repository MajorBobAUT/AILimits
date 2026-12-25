import SwiftUI

/// Settings sheet: sign in to subscriptions, add API keys, and demo mode.
struct SettingsView: View {
    @Bindable var viewModel: DashboardViewModel
    /// Called after a non-discovery sign-in finishes and the login sheet has dismissed, so the
    /// dashboard can close Settings and show its confirmation message.
    var onSignedIn: ((ProviderID) -> Void)? = nil

    @Environment(\.dismiss) private var dismiss
    @State private var initialSettings: AppSettings?
    @State private var signingIn: ProviderID?
    @State private var isAddingAPI = false
    @State private var editedConnection: APIConnection?
    /// Debug "Open" button: the browser stays open to log the site's requests.
    @State private var isDiscovering = false
    @State private var completedSignInProvider: ProviderID?

    private static let privacyPolicyURL = URL(string: "https://majorbobaut.github.io/AILimits/privacy.html")!
    private static let supportURL = URL(string: "https://majorbobaut.github.io/AILimits/")!
    private static let bugReportURL = URL(string: "https://github.com/MajorBobAUT/AILimits/issues")!

    private static var allowsUnsupportedSignIn: Bool {
        #if DEBUG
        true
        #else
        false
        #endif
    }

    private var appVersionText: String {
        let version = Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String ?? "—"
        if let build = Bundle.main.infoDictionary?["CFBundleVersion"] as? String, !build.isEmpty {
            return "\(version) (\(build))"
        }
        return version
    }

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
                    Text("Sign in once in the app. The session is stored only in the Apple Keychain and used to read your usage. For ChatGPT, these are the Codex limits, not the chat message limits.")
                }

                Section {
                    ForEach(viewModel.settings.connections) { connection in
                        Button { editedConnection = connection } label: { connectionRow(connection) }
                            .buttonStyle(.plain)
                    }
                    Button { isAddingAPI = true } label: {
                        Label("Add API", systemImage: "plus.circle.fill")
                    }
                } header: {
                    Text("API Keys")
                } footer: {
                    Text("Shows spend, balance or limits of paid API access. Keys are stored only in the Keychain on this device.")
                }

                Section {
                    Toggle(isOn: $viewModel.settings.isDemoMode) {
                        Label("Demo Mode", systemImage: "wand.and.stars")
                    }
                } footer: {
                    Text("Shows realistic sample data. Turns off automatically when you sign in or add an API key.")
                }

                Section {
                    Link(destination: Self.privacyPolicyURL) {
                        Label("Privacy Policy", systemImage: "hand.raised")
                    }
                    Link(destination: Self.supportURL) {
                        Label("Beta Support & Feedback", systemImage: "questionmark.circle")
                    }
                    Link(destination: Self.bugReportURL) {
                        Label("Report a Bug", systemImage: "ladybug")
                    }
                    LabeledContent("Version", value: appVersionText)
                } header: {
                    Text("About")
                } footer: {
                    Text("AI Limits is an independent app and is not affiliated with, endorsed by or sponsored by any of the providers shown. All names and logos belong to their respective owners and only identify the service.")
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
            .sheet(isPresented: $isAddingAPI) { AddAPIView(viewModel: viewModel) }
            .sheet(item: $editedConnection) { connection in
                NavigationStack {
                    APIConnectionForm(viewModel: viewModel, provider: connection.provider, existing: connection) {
                        editedConnection = nil
                    }
                    .toolbar {
                        ToolbarItem(placement: .cancellationAction) {
                            Button("Cancel", systemImage: "xmark") { editedConnection = nil }
                        }
                    }
                }
                #if os(macOS)
                .frame(width: 380, height: 560)
                #endif
            }
            #if os(iOS)
            .fullScreenCover(item: $signingIn, onDismiss: handleLoginDismiss) { provider in
                loginView(for: provider)
            }
            #else
            .sheet(item: $signingIn, onDismiss: handleLoginDismiss) { provider in
                loginView(for: provider)
                    .frame(width: 420, height: 640)
            }
            #endif
        }
        #if os(macOS)
        .frame(width: 360, height: 540)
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
        ProviderLoginView(provider: provider, discoversRequests: isDiscovering) { limits in
            viewModel.didSignIn(to: provider, limits: limits)
            if !isDiscovering {
                completedSignInProvider = provider
            }
        }
    }

    private func handleLoginDismiss() {
        guard let provider = completedSignInProvider else { return }
        completedSignInProvider = nil
        onSignedIn?(provider)
    }

    private func connectionRow(_ connection: APIConnection) -> some View {
        HStack(spacing: 12) {
            ProviderIcon(logo: connection.provider.logo, size: 28)
            VStack(alignment: .leading, spacing: 2) {
                Text(connection.displayName)
                Text(connection.name == nil ? String(localized: connection.provider.summary) : connection.provider.displayName)
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
            Spacer()
            Image(systemName: "chevron.forward")
                .font(.footnote.weight(.semibold))
                .foregroundStyle(.tertiary)
                .accessibilityHidden(true)
        }
        .contentShape(.rect)
    }

    private func accountRow(for provider: ProviderID) -> some View {
        let isLoggedIn = viewModel.settings.configuration(for: provider).isLoggedIn
        let showsComingSoon = !provider.isUsageSupported && !isLoggedIn && !Self.allowsUnsupportedSignIn
        return HStack(spacing: 12) {
            ProviderIcon(logo: provider.logo, size: 28)
            VStack(alignment: .leading, spacing: 2) {
                Text(provider.displayName)
                if !showsComingSoon {
                    Text(isLoggedIn ? "Signed In" : "Not Signed In")
                        .font(.caption)
                        .foregroundStyle(isLoggedIn ? .green : .secondary)
                }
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
            } else if showsComingSoon {
                Text("Coming Soon")
                    .font(.caption)
                    .foregroundStyle(.secondary)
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

#Preview("Einstellungen") {
    SettingsView(viewModel: DashboardViewModel(snapshot: .preview, settings: AppSettings()))
}
