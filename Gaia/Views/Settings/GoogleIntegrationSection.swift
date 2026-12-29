import GaiaSDK
import SwiftUI

struct GoogleIntegrationSection: View {
    @ObservedObject var viewModel: IntegrationsViewModel
    let available: AvailableIntegration?
    @Environment(\.openURL) private var openURL

    private var capabilities: [GoogleIntegrationCapability] {
        let baseline = GoogleIntegrationPresentation.capabilities
        let known = Set(baseline.map(\.id))
        return baseline.map { fallback in
            available?.capabilities?.first { $0.id == fallback.id } ?? fallback
        } + newAccountCapabilities.filter { !known.contains($0.id) }
    }

    private var authorizationEnabled: Bool {
        available != nil && available?.enabled != false
    }

    private var newAccountCapabilities: [GoogleIntegrationCapability] {
        (available?.capabilities ?? []).filter { GoogleIntegrationCapability.allowed.contains($0.id) }
    }

    var body: some View {
        WorkspacePrivacySection(provider: .google)

        if !authorizationEnabled || viewModel.googleMessage != nil || viewModel.actionKey?.hasPrefix("google-") == true || viewModel.googleAccounts.accounts.isEmpty || viewModel.accountStates["google"] == .unavailable {
            Section {
                if !authorizationEnabled {
                    Label(
                        "Google connections are unavailable. You can still disconnect existing accounts.",
                        systemImage: "exclamationmark.circle"
                    )
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
                }
                if let message = viewModel.googleMessage {
                    Text(message)
                        .font(.subheadline)
                        .fixedSize(horizontal: false, vertical: true)
                        .accessibilityAddTraits(.updatesFrequently)
                }
                if viewModel.actionKey?.hasPrefix("google-") == true {
                    ProgressView("Updating Google…")
                }
                WorkspaceAccountStatus(
                    provider: .google, state: viewModel.accountStates["google"],
                    hasAccounts: !viewModel.googleAccounts.accounts.isEmpty,
                    retry: { await viewModel.refresh() }
                )
            }
        }

        ForEach(viewModel.googleAccounts.accounts) { account in
            GoogleIntegrationAccountRow(
                account: account,
                capabilities: capabilities,
                editableCapabilityIDs: Set(newAccountCapabilities.map(\.id)),
                defaults: viewModel.googleAccounts.defaults,
                authorizationEnabled: authorizationEnabled,
                viewModel: viewModel
            )
            .disabled(viewModel.actionKey != nil)
        }

        if viewModel.accountStates["google"] == .loaded {
            WorkspaceAddAccountSection(
                provider: .google,
                hasAccounts: !viewModel.googleAccounts.accounts.isEmpty,
                capabilities: newAccountCapabilities,
                selected: $viewModel.selectedGoogleCapabilities
            ) {
                Task {
                    if let url = await viewModel.beginGoogle(capabilities: viewModel.selectedGoogleCapabilities) {
                        openURL(url)
                    }
                }
            }
            .disabled(!authorizationEnabled || viewModel.actionKey != nil)
        }
    }
}

private struct GoogleIntegrationAccountRow: View {
    let account: GoogleIntegrationAccount
    let capabilities: [GoogleIntegrationCapability]
    let editableCapabilityIDs: Set<String>
    let defaults: [String: String]
    let authorizationEnabled: Bool
    @ObservedObject var viewModel: IntegrationsViewModel
    @ObservedObject private var accountOperations: IntegrationAccountOperations
    @Environment(\.openURL) private var openURL
    @ObservedObject private var form: IntegrationAccountForm
    @State private var confirmingDisconnect = false

    private var selected: Set<String> {
        get { form.selection(for: account.enabledCapabilities) }
        nonmutating set { form.select(newValue, saved: account.enabledCapabilities) }
    }

    init(
        account: GoogleIntegrationAccount,
        capabilities: [GoogleIntegrationCapability],
        editableCapabilityIDs: Set<String>,
        defaults: [String: String],
        authorizationEnabled: Bool,
        viewModel: IntegrationsViewModel
    ) {
        self.account = account
        self.capabilities = capabilities
        self.editableCapabilityIDs = editableCapabilityIDs
        self.defaults = defaults
        self.authorizationEnabled = authorizationEnabled
        self.viewModel = viewModel
        self.accountOperations = viewModel.accountOperations
        form = viewModel.accountForm(provider: "google", accountId: account.id)
    }

    private var accountBusy: Bool {
        accountOperations.contains(viewModel.accountOperationKey(provider: "google", accountId: account.id))
    }

    private var requiresRefresh: Bool {
        viewModel.accountStatusRequiresRefresh(provider: "google", accountId: account.id)
    }

    var body: some View {
        Section {
            if accountBusy { ProgressView("Updating account...") }
            if requiresRefresh {
                Text("Account status changed. Refresh before changing access or defaults.")
                    .foregroundStyle(.secondary)
                Button("Refresh account status") { Task { await viewModel.refresh() } }
            }
            Group {
                accountIdentity

                DisclosureGroup {
                    permissionControls
                } label: {
                    WorkspaceSettingsLabel(
                        title: "Permissions",
                        detail: hasChanges ? "Unsaved changes" : "\(account.enabledCapabilities.count) enabled",
                        systemImage: "lock.shield"
                    )
                }

                DisclosureGroup {
                    serviceDefaults
                    calendarSelection
                } label: {
                    WorkspaceSettingsLabel(
                        title: "Defaults",
                        detail: WorkspaceProvider.google.defaultSummary(defaults, accountID: account.id),
                        systemImage: "checkmark.circle"
                    )
                }

                Button(revocationPending ? "Retry Disconnect" : "Disconnect account", role: .destructive) {
                    confirmingDisconnect = true
                }
            }
            .disabled(requiresRefresh)
        } header: {
            Text("Connected Google account")
        }
        .font(.subheadline)
        .buttonStyle(.borderless)
        .disabled(accountBusy)
        .task(
            id: accountOperations.revision(
                for: viewModel.accountOperationKey(provider: "google", accountId: account.id))
        ) {
            await viewModel.refreshAccountIfNeeded(provider: "google", accountId: account.id)
        }
        .confirmationDialog(
            "Disconnect \(account.label)?",
            isPresented: $confirmingDisconnect,
            titleVisibility: .visible
        ) {
            Button("Disconnect", role: .destructive) {
                Task { await viewModel.disconnectGoogle(account) }
            }
            Button(dismissing: "Cancel", role: .cancel)
        } message: {
            Text(
                "GAIA will no longer be able to use this Google account until you reconnect it. Google revocation may also revoke other grants or clients for this account within the same GAIA Google project; those connections may need to reconnect. Previous conversation history and saved memories will remain."
            )
        }
    }

    private var accountIdentity: some View {
        Group {
            VStack(alignment: .leading, spacing: 8) {
                if let name = account.displayName, !name.isEmpty, name != account.label {
                    Text(name)
                        .font(.headline)
                }
                Text(account.label)
                    .font(.headline)
                    .textSelection(.enabled)
                if revocationPending {
                    Label("Disconnect pending", systemImage: "exclamationmark.circle")
                        .foregroundStyle(.orange)
                    Text("Retry Disconnect before reconnecting or changing access.")
                        .foregroundStyle(.secondary)
                } else if account.reconnectRequired {
                    Label("Reconnect required", systemImage: "exclamationmark.circle")
                        .foregroundStyle(.orange)
                    Text("Google authorization expired or was revoked. Reconnect to use this account.")
                        .foregroundStyle(.secondary)
                } else if !account.missingCapabilities.isEmpty {
                    Label("Additional consent needed", systemImage: "exclamationmark.circle")
                        .foregroundStyle(.orange)
                    Text("Some saved permissions need Google consent before they can be used.")
                        .foregroundStyle(.secondary)
                } else {
                    Label("Connected", systemImage: "checkmark.circle")
                        .foregroundStyle(.secondary)
                }
            }
            .fixedSize(horizontal: false, vertical: true)
            .padding(.vertical, 4)
        }
    }

    private var permissionControls: some View {
        Group {
            Text("Choose what GAIA can use, then save your changes.")
                .foregroundStyle(.secondary)
            ForEach(capabilities) { capability in
                Toggle(isOn: selection(capability.id)) {
                    VStack(alignment: .leading, spacing: 6) {
                        WorkspaceCapabilityLabel(capability: capability)
                        Text(consentStatus(capability.id))
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                }
                .disabled(revocationPending || !authorizationEnabled || !editableCapabilityIDs.contains(capability.id))
            }
            if hasChanges {
                Label("Unsaved permission changes", systemImage: "pencil.circle")
                    .foregroundStyle(.secondary)
                Button("Cancel changes") {
                    selected = Set(account.enabledCapabilities)
                }
            }
            Button("Save permissions") {
                Task { await viewModel.updateGoogle(account, capabilities: selected) }
            }
            .disabled(!hasChanges || revocationPending || !authorizationEnabled)
            Button(account.reconnectRequired ? "Reconnect Google account" : "Review access with Google") {
                Task {
                    if let url = await viewModel.beginGoogle(capabilities: selected, accountId: account.id) {
                        openURL(url)
                    }
                }
            }
            .disabled(selected.isEmpty || revocationPending || !authorizationEnabled)
            Text(
                "Save changes to update GAIA. To allow new access, confirm your choices with Google."
            )
            .font(.caption)
            .foregroundStyle(.secondary)
        }
    }

    private var serviceDefaults: some View {
        Group {
            Text("Each service can use a different account. Save permission changes before changing a default.")
                .foregroundStyle(.secondary)
            ForEach(["gmail", "drive", "calendar", "contacts"], id: \.self) { service in
                if service != "contacts" || capabilities.contains(where: { $0.id == "contacts.read" }) {
                    defaultRow(service)
                }
            }
        }
    }

    @ViewBuilder private var calendarSelection: some View {
        if account.canDefault(for: "calendar") {
            WorkspaceCalendarPicker(
                form: form,
                savedID: account.preferredCalendarId,
                canEdit: !hasChanges && authorizationEnabled && !revocationPending,
                load: { try await viewModel.loadCalendars(provider: "google", accountId: account.id) },
                save: { await viewModel.setDefaultCalendar(provider: "google", accountId: account.id, calendarId: $0) }
            )
        }
    }

    private func selection(_ id: String) -> Binding<Bool> {
        Binding(
            get: { selected.contains(id) },
            set: { enabled in
                if enabled {
                    selected.insert(id)
                } else {
                    selected.remove(id)
                }
            }
        )
    }

    private func consentStatus(_ id: String) -> String {
        let granted = account.grantedCapabilities.contains(id)
        let saved = account.enabledCapabilities.contains(id)
        switch (granted, saved) {
        case (true, true): return "Allowed by Google · Saved on"
        case (true, false): return "Allowed by Google · Saved off"
        case (false, true): return "Saved on · Needs Google consent"
        case (false, false): return "Saved off · Access not granted"
        }
    }

    private func defaultRow(_ service: String) -> some View {
        let name = ["gmail": "Gmail", "calendar": "Calendar", "contacts": "Contacts"][service] ?? "Drive"
        return WorkspaceDefaultRow(
            service: name,
            isDefault: defaults[service] == account.id,
            hasDefault: defaults[service] != nil,
            eligible: account.canDefault(for: service),
            canChange: !hasChanges && !revocationPending && authorizationEnabled
        ) {
            Task { await viewModel.setGoogleDefault(service, account: account) }
        }
    }

    private var hasChanges: Bool {
        selected != Set(account.enabledCapabilities)
    }

    private var revocationPending: Bool {
        viewModel.isGoogleRevocationPending(account)
    }
}

private enum GoogleIntegrationPresentation {
    // Keep existing account permissions readable when the provider catalog is unavailable.
    static let capabilities = [
        GoogleIntegrationCapability(
            id: "gmail.read", name: "Read Gmail", description: "Read and search email in this account."),
        GoogleIntegrationCapability(
            id: "gmail.send", name: "Send Gmail", description: "Send email only after your approval."),
        GoogleIntegrationCapability(
            id: "drive.read", name: "Read Drive", description: "Read and download files from this account."),
        GoogleIntegrationCapability(
            id: "calendar.read", name: "Read calendars", description: "Read events and availability."),
        GoogleIntegrationCapability(
            id: "calendar.write", name: "Change calendar events",
            description: "Create, update, cancel or respond only after approval."),
    ]
}

struct MicrosoftIntegrationSection: View {
    @ObservedObject var viewModel: IntegrationsViewModel
    let available: AvailableIntegration?
    @Environment(\.openURL) private var openURL

    private var capabilities: [GoogleIntegrationCapability] {
        let baseline = MicrosoftIntegrationPresentation.capabilities
        let known = Set(baseline.map(\.id))
        return baseline.map { fallback in
            available?.capabilities?.first { $0.id == fallback.id } ?? fallback
        } + newAccountCapabilities.filter { !known.contains($0.id) }
    }

    private var authorizationEnabled: Bool {
        available != nil && available?.enabled != false
    }

    private var newAccountCapabilities: [GoogleIntegrationCapability] {
        (available?.capabilities ?? []).filter { MicrosoftIntegrationCapability.allowed.contains($0.id) }
    }

    var body: some View {
        WorkspacePrivacySection(provider: .microsoft)

        if !authorizationEnabled || viewModel.microsoftMessage != nil || viewModel.actionKey?.hasPrefix("microsoft-") == true || viewModel.microsoftAccounts.accounts.isEmpty || viewModel.accountStates["microsoft"] == .unavailable {
            Section {
                if !authorizationEnabled {
                    Label(
                        "Microsoft connections are unavailable. You can still disconnect existing accounts.",
                        systemImage: "exclamationmark.circle"
                    )
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
                }
                if let message = viewModel.microsoftMessage {
                    Text(message)
                        .font(.subheadline)
                        .fixedSize(horizontal: false, vertical: true)
                        .accessibilityAddTraits(.updatesFrequently)
                }
                if viewModel.actionKey?.hasPrefix("microsoft-") == true {
                    ProgressView("Updating Microsoft…")
                }
                WorkspaceAccountStatus(
                    provider: .microsoft, state: viewModel.accountStates["microsoft"],
                    hasAccounts: !viewModel.microsoftAccounts.accounts.isEmpty,
                    retry: { await viewModel.refresh() }
                )
            }
        }

        ForEach(viewModel.microsoftAccounts.accounts) { account in
            MicrosoftIntegrationAccountRow(
                account: account,
                capabilities: capabilities,
                editableCapabilityIDs: Set(newAccountCapabilities.map(\.id)),
                defaults: viewModel.microsoftAccounts.defaults,
                authorizationEnabled: authorizationEnabled,
                viewModel: viewModel
            )
            .disabled(viewModel.actionKey != nil)
        }

        if viewModel.accountStates["microsoft"] == .loaded {
            WorkspaceAddAccountSection(
                provider: .microsoft,
                hasAccounts: !viewModel.microsoftAccounts.accounts.isEmpty,
                capabilities: newAccountCapabilities,
                selected: $viewModel.selectedMicrosoftCapabilities
            ) {
                Task {
                    if let url = await viewModel.beginMicrosoft(capabilities: viewModel.selectedMicrosoftCapabilities) {
                        openURL(url)
                    }
                }
            }
            .disabled(!authorizationEnabled || viewModel.actionKey != nil)
        }
    }
}

private struct MicrosoftIntegrationAccountRow: View {
    let account: MicrosoftIntegrationAccount
    let capabilities: [GoogleIntegrationCapability]
    let editableCapabilityIDs: Set<String>
    let defaults: [String: String]
    let authorizationEnabled: Bool
    @ObservedObject var viewModel: IntegrationsViewModel
    @ObservedObject private var accountOperations: IntegrationAccountOperations
    @Environment(\.openURL) private var openURL
    @ObservedObject private var form: IntegrationAccountForm
    @State private var confirmingDisconnect = false

    private var selected: Set<String> {
        get { form.selection(for: account.enabledCapabilities) }
        nonmutating set { form.select(newValue, saved: account.enabledCapabilities) }
    }

    init(
        account: MicrosoftIntegrationAccount,
        capabilities: [GoogleIntegrationCapability],
        editableCapabilityIDs: Set<String>,
        defaults: [String: String],
        authorizationEnabled: Bool,
        viewModel: IntegrationsViewModel
    ) {
        self.account = account
        self.capabilities = capabilities
        self.editableCapabilityIDs = editableCapabilityIDs
        self.defaults = defaults
        self.authorizationEnabled = authorizationEnabled
        self.viewModel = viewModel
        self.accountOperations = viewModel.accountOperations
        form = viewModel.accountForm(provider: "microsoft", accountId: account.id)
    }

    private var accountBusy: Bool {
        accountOperations.contains(viewModel.accountOperationKey(provider: "microsoft", accountId: account.id))
    }

    private var requiresRefresh: Bool {
        viewModel.accountStatusRequiresRefresh(provider: "microsoft", accountId: account.id)
    }

    var body: some View {
        Section {
            if accountBusy { ProgressView("Updating account...") }
            if requiresRefresh {
                Text("Account status changed. Refresh before changing access or defaults.")
                    .foregroundStyle(.secondary)
                Button("Refresh account status") { Task { await viewModel.refresh() } }
            }
            Group {
                accountIdentity

                DisclosureGroup {
                    permissionControls
                } label: {
                    WorkspaceSettingsLabel(
                        title: "Permissions",
                        detail: hasChanges ? "Unsaved changes" : "\(account.enabledCapabilities.count) enabled",
                        systemImage: "lock.shield"
                    )
                }

                DisclosureGroup {
                    serviceDefaults
                    calendarSelection
                } label: {
                    WorkspaceSettingsLabel(
                        title: "Defaults",
                        detail: WorkspaceProvider.microsoft.defaultSummary(defaults, accountID: account.id),
                        systemImage: "checkmark.circle"
                    )
                }

                Button(revocationPending ? "Retry Disconnect" : "Disconnect account", role: .destructive) {
                    confirmingDisconnect = true
                }
            }
            .disabled(requiresRefresh)
        } header: {
            Text("Connected Microsoft account")
        }
        .font(.subheadline)
        .buttonStyle(.borderless)
        .disabled(accountBusy)
        .task(
            id: accountOperations.revision(
                for: viewModel.accountOperationKey(provider: "microsoft", accountId: account.id))
        ) {
            await viewModel.refreshAccountIfNeeded(provider: "microsoft", accountId: account.id)
        }
        .confirmationDialog(
            "Disconnect \(account.label)?",
            isPresented: $confirmingDisconnect,
            titleVisibility: .visible
        ) {
            Button("Disconnect", role: .destructive) {
                Task { await viewModel.disconnectMicrosoft(account) }
            }
            Button(dismissing: "Cancel", role: .cancel)
        } message: {
            Text(
                "GAIA will no longer be able to use this Microsoft account until you reconnect it.  Previous conversation history and saved memories will remain."
            )
        }
    }

    private var accountIdentity: some View {
        Group {
            VStack(alignment: .leading, spacing: 8) {
                if let name = account.displayName, !name.isEmpty, name != account.label {
                    Text(name)
                        .font(.headline)
                }
                Text(account.label)
                    .font(.headline)
                    .textSelection(.enabled)
                if let kind = account.accountKind {
                    Text(kind == "organization" ? "Work or school account" : "Personal Microsoft account")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
                if revocationPending {
                    Label("Disconnect pending", systemImage: "exclamationmark.circle")
                        .foregroundStyle(.orange)
                    Text("Retry Disconnect before reconnecting or changing access.")
                        .foregroundStyle(.secondary)
                } else if account.reconnectRequired {
                    Label("Reconnect required", systemImage: "exclamationmark.circle")
                        .foregroundStyle(.orange)
                    Text("Microsoft authorization expired or was revoked. Reconnect to use this account.")
                        .foregroundStyle(.secondary)
                } else if !account.missingCapabilities.isEmpty {
                    Label("Additional consent needed", systemImage: "exclamationmark.circle")
                        .foregroundStyle(.orange)
                    Text("Some saved permissions need Microsoft consent before they can be used.")
                        .foregroundStyle(.secondary)
                } else {
                    Label("Connected", systemImage: "checkmark.circle")
                        .foregroundStyle(.secondary)
                }
            }
            .fixedSize(horizontal: false, vertical: true)
            .padding(.vertical, 4)
        }
    }

    private var permissionControls: some View {
        Group {
            Text("Choose what GAIA can use, then save your changes.")
                .foregroundStyle(.secondary)
            ForEach(capabilities) { capability in
                Toggle(isOn: selection(capability.id)) {
                    VStack(alignment: .leading, spacing: 6) {
                        WorkspaceCapabilityLabel(capability: capability)
                        Text(consentStatus(capability.id))
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                }
                .disabled(revocationPending || !authorizationEnabled || !editableCapabilityIDs.contains(capability.id))
            }
            if hasChanges {
                Label("Unsaved permission changes", systemImage: "pencil.circle")
                    .foregroundStyle(.secondary)
                Button("Cancel changes") {
                    selected = Set(account.enabledCapabilities)
                }
            }
            Button("Save permissions") {
                Task { await viewModel.updateMicrosoft(account, capabilities: selected) }
            }
            .disabled(!hasChanges || revocationPending || !authorizationEnabled)
            Button(account.reconnectRequired ? "Reconnect Microsoft account" : "Review access with Microsoft") {
                Task {
                    if let url = await viewModel.beginMicrosoft(capabilities: selected, accountId: account.id) {
                        openURL(url)
                    }
                }
            }
            .disabled(selected.isEmpty || revocationPending || !authorizationEnabled)
            Text(
                "Save changes to update GAIA. To allow new access, confirm your choices with Microsoft."
            )
            .font(.caption)
            .foregroundStyle(.secondary)
        }
    }

    private var serviceDefaults: some View {
        Group {
            Text("Each service can use a different account. Save permission changes before changing a default.")
                .foregroundStyle(.secondary)
            ForEach(["outlook", "onedrive", "calendar", "contacts"], id: \.self) { service in
                if service != "contacts" || capabilities.contains(where: { $0.id == "contacts.read" }) {
                    defaultRow(service)
                }
            }
        }
    }

    @ViewBuilder private var calendarSelection: some View {
        if account.canDefault(for: "calendar") {
            WorkspaceCalendarPicker(
                form: form,
                savedID: account.preferredCalendarId,
                canEdit: !hasChanges && authorizationEnabled && !revocationPending,
                load: { try await viewModel.loadCalendars(provider: "microsoft", accountId: account.id) },
                save: { await viewModel.setDefaultCalendar(provider: "microsoft", accountId: account.id, calendarId: $0) }
            )
        }
    }

    private func selection(_ id: String) -> Binding<Bool> {
        Binding(
            get: { selected.contains(id) },
            set: { enabled in
                if enabled {
                    selected.insert(id)
                } else {
                    selected.remove(id)
                }
            }
        )
    }

    private func consentStatus(_ id: String) -> String {
        let granted = account.grantedCapabilities.contains(id)
        let saved = account.enabledCapabilities.contains(id)
        switch (granted, saved) {
        case (true, true): return "Allowed by Microsoft · Saved on"
        case (true, false): return "Allowed by Microsoft · Saved off"
        case (false, true): return "Saved on · Needs Microsoft consent"
        case (false, false): return "Saved off · Access not granted"
        }
    }

    private func defaultRow(_ service: String) -> some View {
        let name = ["outlook": "Outlook", "calendar": "Calendar", "contacts": "Contacts"][service] ?? "OneDrive"
        return WorkspaceDefaultRow(
            service: name,
            isDefault: defaults[service] == account.id,
            hasDefault: defaults[service] != nil,
            eligible: account.canDefault(for: service),
            canChange: !hasChanges && !revocationPending && authorizationEnabled
        ) {
            Task { await viewModel.setMicrosoftDefault(service, account: account) }
        }
    }

    private var hasChanges: Bool {
        selected != Set(account.enabledCapabilities)
    }

    private var revocationPending: Bool {
        viewModel.isMicrosoftRevocationPending(account)
    }
}

private enum MicrosoftIntegrationPresentation {
    // Keep existing account permissions readable when the provider catalog is unavailable.
    static let capabilities = [
        GoogleIntegrationCapability(
            id: "outlook.read", name: "Read Outlook", description: "Read and search email in this account."),
        GoogleIntegrationCapability(
            id: "outlook.send", name: "Send Outlook", description: "Send email only after your approval."),
        GoogleIntegrationCapability(
            id: "onedrive.read", name: "Read OneDrive", description: "Read and download files from this account."),
        GoogleIntegrationCapability(
            id: "calendar.read", name: "Read calendars", description: "Read events and availability."),
        GoogleIntegrationCapability(
            id: "calendar.write", name: "Change calendar events",
            description: "Create, update, cancel or respond only after approval."),
    ]
}
