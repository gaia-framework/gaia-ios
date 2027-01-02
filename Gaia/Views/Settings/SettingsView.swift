import GaiaSDK
import SwiftUI

extension EnvironmentValues {
    @Entry var changeGaiaServer: (() -> Void)?
}

struct SignOutToChangeServerButton: View {
    let action: () -> Void
    @State private var confirming = false

    var body: some View {
        Button("Change server") { confirming = true }
            .confirmationDialog("Sign out to change servers?", isPresented: $confirming, titleVisibility: .visible) {
                Button("Sign out and change server", role: .destructive, action: action)
                Button(dismissing: "Cancel", role: .cancel)
            }
    }
}

struct SettingsView: View {
    @Environment(\.changeGaiaServer) private var changeServer
    @Environment(\.presentationMode) var presentationMode
    @State private var showingModelSelection = false
    @State private var showingVoiceSelection = false
    @State private var showingInstructionsEditor = false
    @State private var showingToolSettings = false
    @State private var showingRealtimeSettings = false
    @State private var showingNotificationPreferences = false
    @State private var showingSystemStatus = false

    @EnvironmentObject var settingsManager: SettingsManager
    @EnvironmentObject var appSession: AppSessionStore
    let services: ServiceBundle
    
    var body: some View {
        Group {
            Form {
                if let profile = ServerProfile.current, let changeServer {
                    Section("GAIA server") {
                        VStack(alignment: .leading, spacing: 4) {
                            Text("Website")
                            Text(profile.frontend.absoluteString)
                                .font(.subheadline)
                                .foregroundStyle(.secondary)
                                .fixedSize(horizontal: false, vertical: true)
                                .textSelection(.enabled)
                        }
                        .accessibilityElement(children: .combine)
                        .accessibilityLabel("Website")
                        .accessibilityValue(profile.frontend.absoluteString)
                        .accessibilityIdentifier("server.website")
                        SignOutToChangeServerButton(action: changeServer)
                    }
                }

                Section("Defaults") {
                    defaultPicker("Model", value: settingsManager.selectedModel, id: "settings.default.model") {
                        showingModelSelection = true
                    }
                    defaultPicker("Voice", value: settingsManager.selectedVoice, id: "settings.default.voice") {
                        showingVoiceSelection = true
                    }
                }

                Section("Personalization") {
                    NavigationLink {
                        CompanionSettings(center: services.voiceService.companion)
                    } label: {
                        Label("AI Companion", systemImage: "sparkles")
                    }
                    SettingsItemView(
                        title: "INSTRUCTIONS",
                        selectedValue: "Edit Instructions",
                        action: { showingInstructionsEditor = true }
                    )
                    NavigationLink {
                        MemoryManagementView(services: services)
                    } label: {
                        GaiaDetailLabel(title: "Memory", value: "Saved and learned")
                    }
                    NavigationLink("GAIA Identity") { AdaptiveIdentityView(services: services) }
                    NavigationLink("Proactive Intelligence") { InsightPreferencesView(services: services) }
                }

                Section("Chat") {
                    Toggle("Show run status and duration", isOn: $settingsManager.showRunStatusAndDuration)
                    Toggle("Provider Streaming", isOn: $settingsManager.providerStreamingEnabled)
                    Toggle("Show Intermediate Messages", isOn: $settingsManager.showIntermediateMessages)
                    Toggle("Show Reasoning Summaries", isOn: $settingsManager.showReasoningText)
                    Toggle("Show Tool Activity", isOn: $settingsManager.showToolInvocations)

                    Button(action: {
                        showingToolSettings = true
                    }) {
                        HStack {
                            Text("Enabled Tools")
                            Spacer()
                            Text("\(settingsManager.selectedToolNames.count)")
                                .foregroundStyle(.secondary)
                            Image(systemName: "chevron.right")
                                .font(.footnote)
                                .foregroundStyle(.tertiary)
                        }
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                }

                Section("Realtime") {
                    Button(action: {
                        showingRealtimeSettings = true
                    }) {
                        HStack {
                            GaiaDetailLabel(title: "Realtime Voice", value: realtimeSummary)
                            Image(systemName: "chevron.right")
                                .font(.footnote)
                                .foregroundStyle(.tertiary)
                        }
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                }

                Section("Notifications") {
                    Button(action: {
                        showingNotificationPreferences = true
                    }) {
                        HStack {
                            Text("Push Notifications")
                            Spacer()
                            Image(systemName: "chevron.right")
                                .font(.footnote)
                                .foregroundStyle(.tertiary)
                        }
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                }

                Section("Connected services") {
                    NavigationLink {
                        AccountAccessView(services: services)
                    } label: {
                        GaiaDetailLabel(title: "Account Access", value: "Passkeys, sign-ins")
                    }

                    NavigationLink {
                        AuthorizationSessionsView(authService: services.authService)
                    } label: {
                        GaiaDetailLabel(title: "Signed-in Devices", value: "Sessions")
                    }

                    NavigationLink {
                        IntegrationsView(services: services)
                    } label: {
                        GaiaDetailLabel(title: "Integrations", value: "GitHub, X, Spotify")
                    }

                    NavigationLink {
                        ConnectedDevicesView(services: services)
                    } label: {
                        GaiaDetailLabel(title: "Connected Devices", value: "Local agents")
                    }
                }

                Section("System") {
                    Button(action: {
                        showingSystemStatus = true
                    }) {
                        HStack {
                            Text("System Status")
                            Spacer()
                            Text(appSession.isSessionConnected ? "Online" : "Reconnecting")
                                .foregroundStyle(appSession.isSessionConnected ? .green : .orange)
                            Image(systemName: "chevron.right")
                                .font(.footnote)
                                .foregroundStyle(.tertiary)
                        }
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                }
            }
            .gaiaReadableListContent()
            .background(Color(uiColor: .systemGroupedBackground))
            .navigationBarTitle("Settings", displayMode: .inline)
            .task {
                settingsManager.seedAvailableTools(appSession.availableTools)
                if appSession.availableTools.isEmpty {
                    await appSession.refreshTools()
                    settingsManager.seedAvailableTools(appSession.availableTools)
                }
                if appSession.notificationPreferences == nil {
                    await appSession.refreshNotificationPreferences()
                }
            }
            .sheet(isPresented: $showingModelSelection) {
                NavigationStack {
                    ModelSelectionView(showingModelSelection: $showingModelSelection, services: services)
                        .environmentObject(settingsManager)
                }
            }
            .sheet(isPresented: $showingVoiceSelection) {
                NavigationStack {
                    VoiceSelectionView(showingVoiceSelection: $showingVoiceSelection, services: services)
                        .environmentObject(settingsManager)
                }
            }
            .sheet(isPresented: $showingInstructionsEditor) {
                NavigationStack {
                    InstructionsEditorView(
                        showingInstructionsEditor: $showingInstructionsEditor,
                        initialInstructions: settingsManager.instructions
                    )
                    .environmentObject(settingsManager)
                }
            }
            .sheet(isPresented: $showingToolSettings) {
                NavigationStack {
                    ToolSettingsView()
                        .toolbar { ToolbarItem(placement: .confirmationAction) { Button("Done") { showingToolSettings = false } } }
                        .environmentObject(settingsManager)
                        .environmentObject(appSession)
                }
            }
            .sheet(isPresented: $showingRealtimeSettings) {
                NavigationStack {
                    RealtimeSettingsView(services: services)
                        .environmentObject(settingsManager)
                }
            }
            .sheet(isPresented: $showingNotificationPreferences) {
                NavigationStack {
                    NotificationPreferencesView()
                        .toolbar { ToolbarItem(placement: .confirmationAction) { Button("Done") { showingNotificationPreferences = false } } }
                        .environmentObject(appSession)
                }
            }
            .sheet(isPresented: $showingSystemStatus) {
                NavigationStack {
                    SystemStatusView()
                        .toolbar { ToolbarItem(placement: .confirmationAction) { Button("Done") { showingSystemStatus = false } } }
                        .environmentObject(appSession)
                }
            }
        }

    }

    private func defaultPicker(_ title: String, value: String, id: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            HStack {
                GaiaDetailLabel(title: title, value: value.isEmpty ? "Choose" : value)
                Image(systemName: "chevron.right")
                    .font(.footnote.weight(.semibold))
                    .foregroundStyle(.tertiary)
            }
            .frame(minHeight: 32)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityIdentifier(id)
        .accessibilityHint("Choose the default \(title.lowercased())")
    }

    private var realtimeSummary: String {
        if !settingsManager.preferredLiveModel.isEmpty {
            let model = settingsManager.preferredLiveModel.split(separator: ":").last
                .map { $0.replacingOccurrences(of: "-", with: " ").capitalized } ?? "Live"
            return [model, settingsManager.preferredLiveVoice].filter { !$0.isEmpty }.joined(separator: " · ")
        }
        let provider = settingsManager.realtimeProvider.trimmingCharacters(in: .whitespacesAndNewlines)
        let voice = settingsManager.realtimeVoice.trimmingCharacters(in: .whitespacesAndNewlines)

        if provider.isEmpty && voice.isEmpty {
            return "Configure"
        }

        if voice.isEmpty {
            return provider
        }

        if provider.isEmpty {
            return voice
        }

        return "\(provider) · \(voice)"
    }
}

private struct AuthorizationSessionsView: View {
    let authService: AuthService

    @State private var sessions: [AuthorizationSessionSummary] = []
    @State private var isLoading = true
    @State private var errorMessage: String?
    @State private var showRevokeAllConfirmation = false

    var body: some View {
        List {
            if isLoading {
                HStack {
                    Spacer()
                    ProgressView()
                    Spacer()
                }
            } else if sessions.isEmpty {
                ContentUnavailableView(
                    "No Active Sessions",
                    systemImage: "person.crop.circle.badge.checkmark",
                    description: Text("No signed-in devices are available.")
                )
            } else {
                Section("SIGNED-IN DEVICES") {
                    ForEach(sessions) { session in
                        VStack(alignment: .leading, spacing: 6) {
                            HStack {
                                Text(session.clientLabel)
                                    .font(.headline)
                                if session.current {
                                    Text("This device")
                                        .font(.caption)
                                        .foregroundStyle(.secondary)
                                }
                                Spacer()
                            }
                            Text("Last active \(formatted(session.lastUsedAt))")
                                .font(.subheadline)
                                .foregroundStyle(.secondary)
                            Text("Authenticated with \(session.authenticationLabel)")
                                .font(.caption)
                                .foregroundStyle(.secondary)
                            Text("Expires \(formatted(session.expiresAt))")
                                .font(.caption)
                                .foregroundStyle(.tertiary)
                        }
                        .swipeActions(edge: .trailing, allowsFullSwipe: false) {
                            if !session.current {
                                Button("Revoke", role: .destructive) {
                                    Task { await revoke(session) }
                                }
                            }
                        }
                    }
                }

                Section {
                    Button("Sign Out Other Devices", role: .destructive) {
                        Task { await revokeOthers() }
                    }
                    Button("Sign Out Everywhere", role: .destructive) {
                        showRevokeAllConfirmation = true
                    }
                } footer: {
                    Text("Signing out ends access for linked GAIA Code devices. Signing out everywhere requires an elevated sign-in and includes this device.")
                }
            }
        }
        .gaiaReadableListContent()
        .background(Color(uiColor: .systemGroupedBackground))
        .navigationTitle("Signed-in Devices")
        .refreshable { await load() }
        .task { await load() }
        .alert("Unable to Update Sessions", isPresented: errorBinding) {
            Button("OK", role: .cancel) { errorMessage = nil }
        } message: {
            Text(errorMessage ?? "Please try again.")
        }
        .confirmationDialog(
            "Sign out everywhere?",
            isPresented: $showRevokeAllConfirmation,
            titleVisibility: .visible
        ) {
            Button("Sign Out Everywhere", role: .destructive) {
                Task { await revokeAll() }
            }
            Button(dismissing: "Cancel", role: .cancel)
        } message: {
            Text("Every active GAIA session and paired GAIA Code device will be signed out, including this device.")
        }
    }

    private var errorBinding: Binding<Bool> {
        Binding(
            get: { errorMessage != nil },
            set: { if !$0 { errorMessage = nil } }
        )
    }

    private func load() async {
        isLoading = sessions.isEmpty
        defer { isLoading = false }
        do {
            sessions = try await authService.accountAccess.listAuthorizationSessions()
        } catch {
            errorMessage = "Signed-in devices could not be loaded."
        }
    }

    private func revoke(_ session: AuthorizationSessionSummary) async {
        do {
            try await authService.accountAccess.revokeAuthorizationSession(session.id)
            sessions.removeAll { $0.id == session.id }
        } catch {
            errorMessage = "That session could not be revoked."
        }
    }

    private func revokeOthers() async {
        do {
            _ = try await authService.accountAccess.revokeOtherAuthorizationSessions()
            await load()
        } catch {
            errorMessage = "Other sessions could not be revoked."
        }
    }

    private func revokeAll() async {
        do {
            _ = try await authService.revokeAllAuthorizationSessions()
            sessions = []
        } catch {
            errorMessage = "All sessions could not be revoked. A stronger sign-in may be required."
        }
    }

    private func formatted(_ value: String) -> String {
        guard let date = ISO8601DateFormatter().date(from: value) else {
            return value
        }
        return date.formatted(date: .abbreviated, time: .shortened)
    }
}

private struct RealtimeSettingsView: View {
    let services: ServiceBundle

    @EnvironmentObject private var settingsManager: SettingsManager
    @Environment(\.dismiss) private var dismiss
    @State private var providers: [RealtimeProviderInfo] = []
    @State private var catalog: [VoiceModel] = []
    @State private var isLoading = false
    @State private var errorMessage: String?
    @State private var showingVoiceInstructionsEditor = false

    private var liveModels: [VoiceModel] {
        catalog.filter { $0.isLive && $0.canStartCall }
    }

    private var liveDefault: VoiceModel? {
        let model = VoiceModel.selectedForCall(
            in: catalog, retaining: "", provider: settingsManager.realtimeProvider, legacyModel: nil,
            preferredLive: settingsManager.callModelPreference
        )
        return model?.isLive == true ? model : nil
    }

    private func voiceSelection(for model: VoiceModel) -> Binding<String> {
        Binding(
            get: { model.callVoice(preferred: settingsManager.preferredLiveVoice) },
            set: { voice in
                settingsManager.preferredLiveModel = model.id
                settingsManager.preferredLiveVoice = voice
            }
        )
    }

    @ViewBuilder private var defaultChoice: some View {
        if !liveModels.isEmpty || !settingsManager.preferredLiveModel.isEmpty {
            Picker("Call model", selection: Binding(
                get: { liveDefault?.id ?? settingsManager.preferredLiveModel },
                set: { id in
                    settingsManager.preferredLiveModel = id
                    settingsManager.preferredLiveVoice = liveModels.first { $0.id == id }?.callVoice(preferred: "") ?? ""
                    if id.isEmpty { settingsManager.reconcileRealtimeSelection(with: enabledProviders) }
                }
            )) {
                Text("Realtime provider default").tag("")
                if !settingsManager.preferredLiveModel.isEmpty && liveDefault == nil {
                    Text("Unavailable").tag(settingsManager.preferredLiveModel).disabled(true)
                }
                ForEach(liveModels) { model in
                    Text(model.callLabel).tag(model.id)
                }
            }.accessibilityIdentifier("voice.settings.callModel")
        }
    }

    private var enabledProviders: [RealtimeProviderInfo] {
        let filtered = providers.filter(\.enabled)
        return filtered.isEmpty ? providers : filtered
    }

    private var selectedProvider: RealtimeProviderInfo? {
        if settingsManager.realtimeProvider.isEmpty { return enabledProviders.first }
        return enabledProviders.first { $0.name == settingsManager.realtimeProvider }
    }

    private var realtimeVoice: String {
        guard let provider = selectedProvider else { return "" }
        if provider.voices.contains(where: { $0.id == settingsManager.realtimeVoice }) {
            return settingsManager.realtimeVoice
        }
        return provider.voices.first { $0.id == provider.defaultVoice }?.id ?? provider.voices.first?.id ?? ""
    }

    var body: some View {
        Form {
            Section {
                defaultChoice
                if let model = liveDefault {
                    if model.needsVoiceSearch {
                        SearchableCallVoicePicker(model: model, selection: voiceSelection(for: model))
                    } else {
                        Picker("Voice", selection: voiceSelection(for: model)) {
                            ForEach(model.voices) { voice in Text(voiceLabel(for: voice)).tag(voice.id) }
                        }
                    }
                    if model.supportsCamera || !model.capabilities.textContext { LiveCameraInfo(model: model) }
                } else if !settingsManager.preferredLiveModel.isEmpty && !isLoading {
                    Text("The saved model is unavailable. Choose a different call model or retry.")
                    Button("Retry") { Task { await loadProviders(forceRefresh: true) } }
                } else if enabledProviders.isEmpty {
                    if isLoading {
                        HStack(spacing: 12) {
                            ProgressView()
                            Text("Loading realtime providers...")
                                .foregroundStyle(.secondary)
                        }
                    } else {
                        VStack(alignment: .leading, spacing: 10) {
                            Text(errorMessage ?? "Realtime providers are unavailable right now.")
                                .foregroundStyle(.secondary)
                            Button("Retry") {
                                Task { await loadProviders(forceRefresh: true) }
                            }
                        }
                    }
                } else {
                    Picker("Provider", selection: Binding(
                        get: { selectedProvider?.name ?? settingsManager.realtimeProvider },
                        set: { settingsManager.selectRealtimeProvider($0, from: enabledProviders) }
                    )) {
                        if selectedProvider == nil {
                            Text("Unavailable").tag(settingsManager.realtimeProvider).disabled(true)
                        }
                        ForEach(enabledProviders, id: \.name) { provider in
                            Text(provider.name.uppercased()).tag(provider.name)
                        }
                    }

                    LabeledContent("Model") {
                        Text(selectedProvider?.defaultModel ?? "Unavailable")
                            .foregroundStyle(.secondary)
                            .multilineTextAlignment(.trailing)
                    }

                    Picker("Voice", selection: Binding(
                        get: { realtimeVoice },
                        set: { voice in
                            settingsManager.realtimeProvider = selectedProvider?.name ?? ""
                            settingsManager.realtimeVoice = voice
                        }
                    )) {
                        ForEach(selectedProvider?.voices ?? []) { voice in
                            Text(voiceLabel(for: voice)).tag(voice.id)
                        }
                    }
                }
            } header: {
                Text("VOICE CALL")
            } footer: {
                Text("Applies to new voice calls. You can choose another model or voice before starting a call.")
            }

            Section {
                Toggle(
                    "Apply main custom instructions to realtime voice sessions",
                    isOn: $settingsManager.realtimeUseCustomInstructions
                )

                Button {
                    showingVoiceInstructionsEditor = true
                } label: {
                    HStack {
                        GaiaDetailLabel(title: "Voice Style Override", value: voiceInstructionsSummary)
                        Image(systemName: "chevron.right")
                            .font(.footnote)
                            .foregroundStyle(.tertiary)
                    }
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
            } header: {
                Text("INSTRUCTIONS")
            } footer: {
                Text("Voice style instructions are added only during realtime calls, so you can guide spoken tone and pacing without changing normal chat behavior.")
            }

            Section {
                Toggle(
                    "Use enabled tools in realtime voice sessions",
                    isOn: $settingsManager.realtimeUseSelectedTools
                )

                LabeledContent("Enabled Tools") {
                    Text("\(settingsManager.selectedToolNames.count)")
                        .foregroundStyle(.secondary)
                }
            } header: {
                Text("TOOLS")
            } footer: {
                Text("Manage the actual enabled tool list in Chat settings. This switch only decides whether realtime calls reuse that global tool selection.")
            }
        }
        .gaiaReadableListContent()
        .background(Color(uiColor: .systemGroupedBackground))
        .navigationTitle("Realtime Settings")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItem(placement: .topBarTrailing) {
                Button("Done") {
                    dismiss()
                }
            }
        }
        .task {
            await loadProviders(forceRefresh: false)
        }
        .sheet(isPresented: $showingVoiceInstructionsEditor) {
            NavigationStack {
                RealtimeVoiceInstructionsEditorView(
                    initialInstructions: settingsManager.realtimeVoiceInstructions
                ) { nextValue in
                    settingsManager.realtimeVoiceInstructions = nextValue
                    showingVoiceInstructionsEditor = false
                } onCancel: {
                    showingVoiceInstructionsEditor = false
                }
            }
        }
    }

    private var voiceInstructionsSummary: String {
        let trimmed = settingsManager.realtimeVoiceInstructions.trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed.isEmpty ? "Optional" : "Configured"
    }

    private func voiceLabel(for voice: RealtimeVoiceInfo) -> String {
        if let tone = voice.tone, !tone.isEmpty {
            return "\(voice.displayName) - \(tone)"
        }

        return voice.displayName
    }

    private func loadProviders(forceRefresh: Bool) async {
        if !forceRefresh && !providers.isEmpty { return }

        isLoading = true
        errorMessage = nil

        defer {
            isLoading = false
        }

        do {
            catalog = try await services.voiceService.models()
        } catch {
            errorMessage = error.localizedDescription
        }

        do {
            let response = try await services.realtimeService.listProviders()
            providers = response.providers
        } catch {
            errorMessage = error.localizedDescription
        }
    }
}

private struct RealtimeVoiceInstructionsEditorView: View {
    @State private var instructions: String
    let onSave: (String) -> Void
    let onCancel: () -> Void

    init(initialInstructions: String, onSave: @escaping (String) -> Void, onCancel: @escaping () -> Void) {
        self._instructions = State(initialValue: initialInstructions)
        self.onSave = onSave
        self.onCancel = onCancel
    }

    var body: some View {
        VStack {
            TextEditor(text: $instructions)
                .padding()
            Spacer()
        }
        .gaiaReadableContent()
        .background(Color(uiColor: .systemGroupedBackground))
        .navigationTitle("Voice Instructions")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItem(placement: .topBarLeading) {
                Button("Cancel") {
                    onCancel()
                }
            }

            ToolbarItem(placement: .topBarTrailing) {
                Button("Save") {
                    onSave(instructions)
                }
            }
        }
    }
}
//
//#Preview {
//    SettingsView()
//        .environmentObject(SettingsManager())
//}
