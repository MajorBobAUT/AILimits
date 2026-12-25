import SwiftUI

/// "Add API": pick a provider, then fill in its form.
struct AddAPIView: View {
    let viewModel: DashboardViewModel

    @Environment(\.dismiss) private var dismiss
    @State private var searchText = ""

    private var providers: [APIProvider] {
        searchText.isEmpty
            ? APIProvider.allCases
            : APIProvider.allCases.filter { $0.displayName.localizedCaseInsensitiveContains(searchText) }
    }

    var body: some View {
        NavigationStack {
            List {
                Section {
                    ForEach(providers) { provider in
                        NavigationLink(value: provider) {
                            HStack(spacing: 12) {
                                ProviderIcon(logo: provider.logo, size: 34)
                                VStack(alignment: .leading, spacing: 2) {
                                    Text(provider.displayName)
                                    Text(provider.summary)
                                        .font(.caption)
                                        .foregroundStyle(.secondary)
                                }
                            }
                        }
                    }
                } footer: {
                    if !providers.isEmpty {
                        Text("Only providers whose API reports usage, balance or limits are listed.")
                    }
                }
            }
            .overlay {
                if providers.isEmpty { ContentUnavailableView.search(text: searchText) }
            }
            .searchable(text: $searchText, prompt: Text("Search Providers"))
            .navigationTitle("Add API")
            #if os(iOS)
            .navigationBarTitleDisplayMode(.inline)
            #endif
            .navigationDestination(for: APIProvider.self) { provider in
                APIConnectionForm(viewModel: viewModel, provider: provider) { dismiss() }
            }
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Cancel", systemImage: "xmark") { dismiss() }
                }
            }
        }
        #if os(macOS)
        .frame(width: 380, height: 560)
        #endif
    }
}

/// Adds a connection or edits an existing one. The key is checked with a real request before anything is saved.
struct APIConnectionForm: View {
    let viewModel: DashboardViewModel
    let provider: APIProvider
    /// The connection being edited, `nil` for a new one.
    let existing: APIConnection?
    let onFinished: () -> Void

    @State private var key = ""
    @State private var name: String
    @State private var teamID: String
    @State private var region: APIRegion
    @State private var budget: Double?
    @State private var error: ProviderError?
    @State private var saveTask: Task<Void, Never>?
    @State private var isConfirmingRemoval = false

    init(viewModel: DashboardViewModel, provider: APIProvider, existing: APIConnection? = nil, onFinished: @escaping () -> Void) {
        self.viewModel = viewModel
        self.provider = provider
        self.existing = existing
        self.onFinished = onFinished
        _name = State(initialValue: existing?.name ?? "")
        _teamID = State(initialValue: existing?.accountID ?? "")
        _region = State(initialValue: existing?.region ?? .international)
        _budget = State(initialValue: existing?.monthlyBudget)
    }

    private var isSaving: Bool { saveTask != nil }
    private var trimmedKey: String { key.trimmingCharacters(in: .whitespacesAndNewlines) }

    private var keyKind: APIKeyKind {
        trimmedKey.isEmpty ? (existing?.keyKind ?? .admin) : APIKeyKind(key: trimmedKey, provider: provider)
    }

    /// The connection as entered.
    private var draft: APIConnection {
        var connection = existing ?? APIConnection(provider: provider)
        let trimmedName = name.trimmingCharacters(in: .whitespacesAndNewlines)
        let trimmedTeamID = teamID.trimmingCharacters(in: .whitespacesAndNewlines)
        connection.name = trimmedName.isEmpty ? nil : trimmedName
        connection.accountID = provider.needsTeamID && !trimmedTeamID.isEmpty ? trimmedTeamID : nil
        connection.region = region
        connection.keyKind = keyKind
        connection.monthlyBudget = provider.acceptsBudget(keyKind: keyKind) ? budget.flatMap { $0 > 0 ? $0 : nil } : nil
        return connection
    }

    private var canSave: Bool {
        !isSaving && (existing != nil || !trimmedKey.isEmpty) && (!provider.needsTeamID || draft.accountID != nil)
    }

    var body: some View {
        Form {
            Section {
                HStack(spacing: 12) {
                    ProviderIcon(logo: provider.logo, size: 44)
                    VStack(alignment: .leading, spacing: 2) {
                        Text(provider.displayName).font(.headline)
                        Text(provider.summary)
                            .font(.subheadline)
                            .foregroundStyle(.secondary)
                    }
                }
            }

            Section {
                HStack {
                    SecureField("API Key", text: $key, prompt: existing == nil ? Text("API Key") : Text("Unchanged"))
                        .autocorrectionDisabled()
                        #if os(iOS)
                        .textInputAutocapitalization(.never)
                        .keyboardType(.asciiCapable)
                        #endif
                        .privacySensitive()
                    PasteButton(payloadType: String.self) { strings in
                        guard let string = strings.first else { return }
                        Task { @MainActor in key = string.trimmingCharacters(in: .whitespacesAndNewlines) }
                    }
                    .labelStyle(.iconOnly)
                    .buttonBorderShape(.capsule)
                    .controlSize(.small)
                }
                if provider.needsTeamID {
                    TextField("Team ID", text: $teamID)
                        .autocorrectionDisabled()
                        #if os(iOS)
                        .textInputAutocapitalization(.never)
                        #endif
                }
                if provider.hasRegions {
                    Picker("Platform", selection: $region) {
                        Text("International").tag(APIRegion.international)
                        Text("China").tag(APIRegion.china)
                    }
                }
                Link(destination: provider.keyPageURL) {
                    Label("Create a Key at \(provider.displayName)", systemImage: "arrow.up.right.square")
                }
            } header: {
                Text("Access")
            } footer: {
                VStack(alignment: .leading, spacing: 8) {
                    Text(provider.keyHint)
                    if draft.requiresPaidProbe {
                        Label("Reading rate limits sends a tiny model request that costs a few tokens. This happens now and whenever you tap “Check Now”, never automatically.", systemImage: "exclamationmark.circle")
                            .foregroundStyle(.orange)
                    }
                }
            }

            Section {
                TextField("Name (optional)", text: $name)
                if provider.acceptsBudget(keyKind: keyKind) {
                    LabeledContent {
                        TextField("None", value: $budget, format: .number)
                            .multilineTextAlignment(.trailing)
                            #if os(iOS)
                            .keyboardType(.decimalPad)
                            #endif
                    } label: {
                        Group {
                            if provider.budgetIsCredits {
                                Text("Monthly Credits")
                            } else {
                                Text("Monthly Budget (USD)")
                            }
                        }
                        .fixedSize()
                    }
                }
            } footer: {
                if provider.acceptsBudget(keyKind: keyKind) {
                    Text("The provider reports no limit of its own. With your own value, the app can show how much is left.")
                }
            }

            if let error {
                Section {
                    Label(error.localizedDescription, systemImage: error.symbolName)
                        .foregroundStyle(.red)
                }
            }

            Section {
                Button(action: save) {
                    HStack {
                        Spacer()
                        if isSaving {
                            ProgressView()
                        } else if existing == nil {
                            Text("Check and Add")
                        } else {
                            Text("Check and Save")
                        }
                        Spacer()
                    }
                    .fontWeight(.semibold)
                }
                .disabled(!canSave)
            } footer: {
                Text("The key is stored only in the Keychain on this device and sent only to \(provider.displayName).")
            }

            if existing != nil {
                Section {
                    Button("Remove API", role: .destructive) { isConfirmingRemoval = true }
                        .disabled(isSaving)
                }
            }
        }
        .disabled(isSaving)
        .navigationTitle(existing?.displayName ?? provider.displayName)
        #if os(iOS)
        .navigationBarTitleDisplayMode(.inline)
        .scrollDismissesKeyboard(.immediately)
        #else
        .formStyle(.grouped)
        #endif
        .confirmationDialog("Remove this API?", isPresented: $isConfirmingRemoval, titleVisibility: .visible) {
            Button("Remove API", role: .destructive) {
                if let existing { viewModel.remove(existing) }
                onFinished()
            }
        } message: {
            Text("The key is deleted from this device. It stays valid at the provider until you revoke it there.")
        }
        .onChange(of: key) { error = nil }
        .onDisappear { saveTask?.cancel() }
    }

    private func save() {
        error = nil
        let connection = draft
        let newKey = trimmedKey.isEmpty ? nil : trimmedKey
        saveTask = Task {
            defer { saveTask = nil }
            do {
                try await viewModel.save(connection, key: newKey)
                key = ""
                onFinished()
            } catch is CancellationError {
                // The form was closed.
            } catch {
                self.error = ProviderError(error)
            }
        }
    }
}

#Preview("Add API") {
    AddAPIView(viewModel: DashboardViewModel(snapshot: .preview, settings: AppSettings()))
}
