import GaiaSDK
import SwiftUI

/// Account mutations outlive a Settings view. Exclude overlapping writes across its replacements.
@MainActor
final class IntegrationAccountOperations: ObservableObject {
    struct Key: Hashable {
        let server: String
        let authorization: UUID
        let provider: String
        let accountId: String?
    }
    static let shared = IntegrationAccountOperations()
    @Published private(set) var active: Set<Key> = []
    @Published private(set) var revisions: [Key: Int] = [:]

    func begin(_ key: Key) -> Bool { active.insert(key).inserted }

    func end(_ key: Key) {
        guard active.remove(key) != nil else { return }
        if key.accountId != nil { revisions[key, default: 0] += 1 }
    }

    func contains(_ key: Key) -> Bool { active.contains(key) }

    func revision(for key: Key) -> Int { revisions[key, default: 0] }
}

/// Retain provider form edits while navigating between the overview and detail screens.
@MainActor
final class IntegrationAccountForm: ObservableObject {
    private var savedCapabilities: Set<String> = []
    private var savedCalendarId: String?
    @Published private var selectedCapabilities: Set<String> = []
    @Published var calendars: [IntegrationCalendar] = []
    @Published var selectedCalendar = ""

    func selection(for saved: [String]) -> Set<String> {
        let baseline = Set(saved)
        return savedCapabilities == baseline ? selectedCapabilities : baseline
    }

    func select(_ capabilities: Set<String>, saved: [String]) {
        savedCapabilities = Set(saved)
        selectedCapabilities = capabilities
    }

    func synchronize(saved: [String]) {
        let baseline = Set(saved)
        if baseline != savedCapabilities { select(baseline, saved: saved) }
    }

    func updateCalendars(_ options: [IntegrationCalendar]) {
        calendars = options
        if selectedCalendar != savedCalendarId, !options.contains(where: { $0.id == selectedCalendar }) {
            selectedCalendar = savedCalendarId ?? ""
        }
    }

    func synchronizeCalendar(saved: String?) {
        guard saved != savedCalendarId else { return }
        savedCalendarId = saved
        selectedCalendar = saved ?? ""
    }
}

enum WorkspaceLoadState { case loading, loaded, unavailable }

@MainActor
final class IntegrationsViewModel: ObservableObject {
    private struct AccountFormKey: Hashable {
        let provider: String
        let accountId: String
    }
    private var accountForms: [AccountFormKey: IntegrationAccountForm] = [:]
    private var observedAccountRevisions: [IntegrationAccountOperations.Key: Int] = [:]

    func accountForm(provider: String, accountId: String) -> IntegrationAccountForm {
        let key = AccountFormKey(provider: provider, accountId: accountId)
        if let existing = accountForms[key] { return existing }

        let form = IntegrationAccountForm()
        let savedCalendarId =
            provider == "google"
            ? googleAccounts.accounts.first { $0.id == accountId }?.preferredCalendarId
            : microsoftAccounts.accounts.first { $0.id == accountId }?.preferredCalendarId
        form.synchronizeCalendar(saved: savedCalendarId)
        accountForms[key] = form
        return form
    }

    @Published var availableIntegrations: [AvailableIntegration] = []
    @Published var connectedIntegrations: [ConnectedIntegration] = []
    @Published var googleAccounts = GoogleIntegrationAccountsResponse(accounts: [], defaults: [:])
    @Published var selectedGoogleCapabilities: Set<String> = []
    @Published var googleMessage: String?
    @Published private(set) var unresolvedGoogleDisconnects: Set<String> = []
    private let googleFlow: GoogleIntegrationFlow
    @Published var microsoftAccounts = MicrosoftIntegrationAccountsResponse(accounts: [], defaults: [:])
    @Published var selectedMicrosoftCapabilities: Set<String> = []
    @Published var microsoftMessage: String?
    @Published private(set) var unresolvedMicrosoftDisconnects: Set<String> = []
    private let microsoftFlow: MicrosoftIntegrationFlow
    @Published private(set) var catalogState: WorkspaceLoadState = .loading
    @Published private(set) var accountStates: [String: WorkspaceLoadState] = [:]
    private var refreshGeneration = 0
    @Published var githubInstallations: [GithubAppInstallation] = []
    @Published var isLoading = false
    @Published var isLoadingGithubInstallations = false
    @Published var actionKey: String?
    @Published var errorMessage: String?

    private let integrationService: IntegrationService
    let accountOperations = IntegrationAccountOperations.shared
    private(set) var awaitingExternalReturn = false
    private let mobileRedirectURI = "gaiaai://integrations"

    convenience init(services: ServiceBundle) {
        self.init(integrationService: services.integrationService)
    }

    init(integrationService: IntegrationService) {
        self.integrationService = integrationService
        self.googleFlow = GoogleIntegrationFlow(service: integrationService)
        self.microsoftFlow = MicrosoftIntegrationFlow(service: integrationService)
    }

    func accountOperationKey(provider: String, accountId: String?) -> IntegrationAccountOperations.Key {
        .init(
            server: integrationService.apiClient.apiRoot,
            authorization: integrationService.apiClient.authorizationGeneration, provider: provider,
            accountId: accountId)
    }

    private func beginAccountOperation(provider: String, accountId: String?) -> IntegrationAccountOperations.Key? {
        let key = accountOperationKey(provider: provider, accountId: accountId)
        guard observedAccountRevisions[key, default: 0] == accountOperations.revision(for: key) else {
            errorMessage = "Account status changed. Refresh it before retrying your changes."
            return nil
        }
        guard accountOperations.begin(key) else {
            errorMessage = "An account change is still in progress. Wait for it to finish, then retry your changes."
            return nil
        }
        return key
    }

    func accountStatusRequiresRefresh(provider: String, accountId: String) -> Bool {
        let key = accountOperationKey(provider: provider, accountId: accountId)
        return observedAccountRevisions[key, default: 0] != accountOperations.revision(for: key)
    }

    func refreshAccountIfNeeded(provider: String, accountId: String) async {
        guard accountStatusRequiresRefresh(provider: provider, accountId: accountId) else { return }
        await refresh()
    }

    func refresh() async {
        refreshGeneration += 1
        let generation = refreshGeneration
        if providerOrder.isEmpty { catalogState = .loading }
        isLoading = true
        defer { if refreshGeneration == generation { isLoading = false } }

        do {
            async let available = integrationService.listAvailableIntegrations()
            async let connected = integrationService.listConnectedIntegrations()

            let currentAvailable = try await available
            let currentConnected = try await connected
            guard refreshGeneration == generation else { return }
            catalogState = .loaded
            availableIntegrations = currentAvailable
            connectedIntegrations = currentConnected
            let hasGoogle =
                currentAvailable.contains { $0.provider == "google" && $0.enabled != false }
                || currentConnected.contains { $0.provider == "google" }
                || !googleAccounts.accounts.isEmpty || !unresolvedGoogleDisconnects.isEmpty
            let hasMicrosoft =
                currentAvailable.contains { $0.provider == "microsoft" && $0.enabled != false }
                || currentConnected.contains { $0.provider == "microsoft" }
                || !microsoftAccounts.accounts.isEmpty || !unresolvedMicrosoftDisconnects.isEmpty
            if hasGoogle, accountStates["google"] != .loaded { accountStates["google"] = .loading }
            if hasMicrosoft, accountStates["microsoft"] != .loaded { accountStates["microsoft"] = .loading }
            // Each provider publishes its own account state as soon as its request completes.
            async let google: Void = refreshGoogleAccounts(available: hasGoogle, generation: generation)
            async let microsoft: Void = refreshMicrosoftAccounts(available: hasMicrosoft, generation: generation)
            _ = await (google, microsoft)
            guard refreshGeneration == generation else { return }
            awaitingExternalReturn = false
        } catch {
            guard refreshGeneration == generation else { return }
            catalogState = .unavailable
            if !providerOrder.isEmpty { errorMessage = error.localizedDescription }
        }
    }

    private func refreshGoogleAccounts(available: Bool, generation: Int) async {
        guard generation == refreshGeneration else { return }
        guard available else {
            accountStates["google"] = nil
            return
        }
        do {
            let revisions = accountOperations.revisions
            let canonicalGoogle = try await integrationService.googleAccounts()
            guard refreshGeneration == generation else { return }
            for account in canonicalGoogle.accounts {
                let key = accountOperationKey(provider: "google", accountId: account.id)
                observedAccountRevisions[key] = revisions[key, default: 0]
                accountForms[AccountFormKey(provider: "google", accountId: account.id)]?.synchronize(
                    saved: account.enabledCapabilities)
                accountForms[AccountFormKey(provider: "google", accountId: account.id)]?.synchronizeCalendar(
                    saved: account.preferredCalendarId)
            }
            let retainedAccountIds = Set(canonicalGoogle.accounts.map(\.id))
            accountForms = accountForms.filter {
                $0.key.provider != "google" || retainedAccountIds.contains($0.key.accountId)
            }
            googleAccounts = canonicalGoogle
            accountStates["google"] = .loaded
            unresolvedGoogleDisconnects.removeAll()
        } catch {
            guard refreshGeneration == generation else { return }
            accountStates["google"] = .unavailable
        }
    }

    private func refreshMicrosoftAccounts(available: Bool, generation: Int) async {
        guard generation == refreshGeneration else { return }
        guard available else {
            accountStates["microsoft"] = nil
            return
        }
        do {
            let revisions = accountOperations.revisions
            let canonicalMicrosoft = try await integrationService.microsoftAccounts()
            guard refreshGeneration == generation else { return }
            for account in canonicalMicrosoft.accounts {
                let key = accountOperationKey(provider: "microsoft", accountId: account.id)
                observedAccountRevisions[key] = revisions[key, default: 0]
                accountForms[AccountFormKey(provider: "microsoft", accountId: account.id)]?.synchronize(
                    saved: account.enabledCapabilities)
                accountForms[AccountFormKey(provider: "microsoft", accountId: account.id)]?.synchronizeCalendar(
                    saved: account.preferredCalendarId)
            }
            let retainedAccountIds = Set(canonicalMicrosoft.accounts.map(\.id))
            accountForms = accountForms.filter {
                $0.key.provider != "microsoft" || retainedAccountIds.contains($0.key.accountId)
            }
            microsoftAccounts = canonicalMicrosoft
            accountStates["microsoft"] = .loaded
            unresolvedMicrosoftDisconnects.removeAll()
        } catch {
            guard refreshGeneration == generation else { return }
            accountStates["microsoft"] = .unavailable
        }
    }

    func refreshAfterExternalReturnIfNeeded() async {
        guard awaitingExternalReturn else {
            return
        }

        await refresh()
    }

    func beginProviderOAuth(provider: String) async -> URL? {
        let key = "connect-\(provider)"
        actionKey = key
        defer { actionKey = nil }

        do {
            let url = try await integrationService.beginOAuthConnection(
                provider: provider,
                redirectURI: mobileRedirectURI,
                challenge: UUID().uuidString
            )
            awaitingExternalReturn = true
            return url
        } catch {
            errorMessage = error.localizedDescription
            return nil
        }
    }

    func beginGithubAppInstall() async -> URL? {
        actionKey = "github-app-install"
        defer { actionKey = nil }

        do {
            let url = try await integrationService.beginGithubAppInstall(
                redirectURI: mobileRedirectURI,
                challenge: UUID().uuidString
            )
            awaitingExternalReturn = true
            return url
        } catch {
            errorMessage = error.localizedDescription
            return nil
        }
    }

    func beginGithubAppDiscovery() async -> URL? {
        actionKey = "github-app-discovery"
        defer { actionKey = nil }

        do {
            let url = try await integrationService.beginGithubAppDiscovery(
                redirectURI: mobileRedirectURI,
                challenge: UUID().uuidString
            )
            awaitingExternalReturn = true
            return url
        } catch {
            errorMessage = error.localizedDescription
            return nil
        }
    }

    func loadGithubInstallations() async -> Bool {
        isLoadingGithubInstallations = true
        defer { isLoadingGithubInstallations = false }

        do {
            githubInstallations = try await integrationService.listGithubAppInstallations()
            return true
        } catch {
            errorMessage = error.localizedDescription
            return false
        }
    }

    func linkGithubInstallation(_ installation: GithubAppInstallation) async {
        actionKey = "link-installation-\(installation.id)"
        defer { actionKey = nil }

        do {
            try await integrationService.linkGithubAppInstallation(
                installationId: installation.id,
                accountLogin: installation.accountLogin ?? installation.id,
                accountType: installation.accountType
            )
            await refresh()
            githubInstallations = githubInstallations.filter { $0.id != installation.id }
        } catch {
            errorMessage = error.localizedDescription
        }
    }

    func disconnect(_ integration: ConnectedIntegration) async {
        actionKey = disconnectActionKey(for: integration)
        defer { actionKey = nil }

        do {
            try await integrationService.disconnectIntegration(
                provider: integration.provider,
                providerAccountUsername: integration.providerAccountUsername,
                authType: integration.authType
            )
            await refresh()
        } catch {
            errorMessage = error.localizedDescription
        }
    }

    func setPrimary(_ integration: ConnectedIntegration) async {
        guard let providerAccountId = integration.providerAccountId else {
            errorMessage = "Missing provider account id."
            return
        }

        actionKey = primaryActionKey(for: integration)
        defer { actionKey = nil }

        do {
            try await integrationService.setPrimaryIntegration(
                provider: integration.provider,
                providerAccountId: providerAccountId
            )
            await refresh()
        } catch {
            errorMessage = error.localizedDescription
        }
    }

    func primaryActionKey(for integration: ConnectedIntegration) -> String {
        "primary-\(integration.id)"
    }

    func disconnectActionKey(for integration: ConnectedIntegration) -> String {
        "disconnect-\(integration.id)"
    }

    private func permissionVersion(for provider: String, selected: Set<String>, existing: [String]?) -> Int? {
        let offered = availableIntegrations.first { $0.provider == provider }?.capabilities?.map(\.id) ?? []
        let legacy: Set<String> = ["gmail.read", "gmail.send", "drive.read", "outlook.read", "outlook.send",
                                   "onedrive.read", "calendar.read", "calendar.write"]
        return selected.union(existing ?? []).union(offered).isSubset(of: legacy) ? nil : 2
    }

    func beginGoogle(capabilities: Set<String>, accountId: String? = nil) async -> URL? {
        guard googleAuthorizationEnabled else {
            errorMessage = "Google connections are unavailable. Existing accounts can still be disconnected."
            return nil
        }
        guard capabilities.isSubset(of: GoogleIntegrationCapability.allowed) else {
            errorMessage = "Update GAIA before changing access for this account."
            return nil
        }
        guard !capabilities.isEmpty else {
            errorMessage = "Choose at least one Google access permission before connecting."
            return nil
        }
        if let accountId,
            unresolvedGoogleDisconnects.contains(accountId)
                || googleAccounts.accounts.first(where: { $0.id == accountId })?.revocationPending == true
        {
            errorMessage = "Retry Disconnect before reconnecting this Google account."
            return nil
        }
        guard let operation = beginAccountOperation(provider: "google", accountId: accountId) else { return nil }
        actionKey = "google-connect"
        defer {
            actionKey = nil
            accountOperations.end(operation)
        }
        do {
            let selected = capabilities.sorted()
            let authorization = integrationService.googleAuthorizationGeneration
            if let accountId {
                // Incremental consent adds grants; persist disabled access before requesting more.
                let existing = googleAccounts.accounts.first { $0.id == accountId }?.enabledCapabilities
                try await integrationService.updateGoogleAccount(
                    accountId, enabledCapabilities: selected,
                    capabilityVersion: permissionVersion(for: "google", selected: capabilities, existing: existing)
                )
                guard !Task.isCancelled, integrationService.googleAuthorizationGeneration == authorization else {
                    return nil
                }
            }
            let url = try await googleFlow.start(capabilities: selected, providerAccountId: accountId)
            awaitingExternalReturn = true
            googleMessage = "Complete Google consent in your browser."
            return url
        } catch {
            if accountId != nil { await refresh() }
            errorMessage = "Could not start Google authorization. Please try again."
            return nil
        }
    }

    func completeGoogleCallback(_ url: URL) async {
        do {
            guard let transaction = try await googleFlow.complete(callback: url) else { return }
            switch transaction.status {
            case "connected": googleMessage = "Google account connected. Review enabled access and service defaults."
            case "failed": googleMessage = "Google authorization was not completed. You can connect again."
            default: googleMessage = "Google authorization is still pending. Complete consent in your browser."
            }
            await refresh()
        } catch {
            errorMessage = "Google authorization could not be verified. Refresh and try again."
        }
    }

    func updateGoogle(_ account: GoogleIntegrationAccount, capabilities: Set<String>) async {
        guard googleAuthorizationEnabled, !isGoogleRevocationPending(account) else { return }
        await googleAction(accountId: account.id) {
            try await self.integrationService.updateGoogleAccount(
                account.id, enabledCapabilities: capabilities.sorted(),
                capabilityVersion: self.permissionVersion(for: "google", selected: capabilities, existing: account.enabledCapabilities)
            )
        }
    }

    func setGoogleDefault(_ service: String, account: GoogleIntegrationAccount) async {
        guard googleAuthorizationEnabled, !isGoogleRevocationPending(account), account.canDefault(for: service) else {
            return
        }
        await googleAction(accountId: account.id) {
            try await self.integrationService.setGoogleDefault(service: service, accountId: account.id)
        }
    }

    func disconnectGoogle(_ account: GoogleIntegrationAccount) async {
        guard let operation = beginAccountOperation(provider: "google", accountId: account.id) else { return }
        actionKey = "google-disconnect"
        defer {
            actionKey = nil
            accountOperations.end(operation)
        }
        unresolvedGoogleDisconnects.insert(account.id)
        do {
            try await integrationService.disconnectGoogleAccount(account.id)
            unresolvedGoogleDisconnects.insert(account.id)
            await refresh()
        } catch {
            unresolvedGoogleDisconnects.insert(account.id)
            await refresh()
            errorMessage = "Google disconnect could not be confirmed. Retry Disconnect or refresh its status."
        }
    }

    func isGoogleRevocationPending(_ account: GoogleIntegrationAccount) -> Bool {
        account.revocationPending == true || unresolvedGoogleDisconnects.contains(account.id)
    }

    private var googleAuthorizationEnabled: Bool {
        availableIntegrations.contains { $0.provider == "google" && $0.enabled != false }
    }

    func beginMicrosoft(capabilities: Set<String>, accountId: String? = nil) async -> URL? {
        guard microsoftAuthorizationEnabled else {
            errorMessage = "Microsoft connections are unavailable. Existing accounts can still be disconnected."
            return nil
        }
        guard capabilities.isSubset(of: MicrosoftIntegrationCapability.allowed) else {
            errorMessage = "Update GAIA before changing access for this account."
            return nil
        }
        guard !capabilities.isEmpty else {
            errorMessage = "Choose at least one Microsoft access permission before connecting."
            return nil
        }
        if let accountId,
            unresolvedMicrosoftDisconnects.contains(accountId)
                || microsoftAccounts.accounts.first(where: { $0.id == accountId })?.revocationPending == true
        {
            errorMessage = "Retry Disconnect before reconnecting this Microsoft account."
            return nil
        }
        guard let operation = beginAccountOperation(provider: "microsoft", accountId: accountId) else { return nil }
        actionKey = "microsoft-connect"
        defer {
            actionKey = nil
            accountOperations.end(operation)
        }
        do {
            let selected = capabilities.sorted()
            let authorization = integrationService.microsoftAuthorizationGeneration
            if let accountId {
                // Incremental consent adds grants; persist disabled access before requesting more.
                let existing = microsoftAccounts.accounts.first { $0.id == accountId }?.enabledCapabilities
                try await integrationService.updateMicrosoftAccount(
                    accountId, enabledCapabilities: selected,
                    capabilityVersion: permissionVersion(for: "microsoft", selected: capabilities, existing: existing)
                )
                guard !Task.isCancelled, integrationService.microsoftAuthorizationGeneration == authorization else {
                    return nil
                }
            }
            let url = try await microsoftFlow.start(capabilities: selected, providerAccountId: accountId)
            awaitingExternalReturn = true
            microsoftMessage = "Complete Microsoft consent in your browser."
            return url
        } catch {
            if accountId != nil { await refresh() }
            errorMessage = "Could not start Microsoft authorization. Please try again."
            return nil
        }
    }

    func completeMicrosoftCallback(_ url: URL) async {
        do {
            guard let transaction = try await microsoftFlow.complete(callback: url) else { return }
            switch transaction.status {
            case "connected":
                microsoftMessage = "Microsoft account connected. Review enabled access and service defaults."
            case "failed": microsoftMessage = "Microsoft authorization was not completed. You can connect again."
            default: microsoftMessage = "Microsoft authorization is still pending. Complete consent in your browser."
            }
            await refresh()
        } catch {
            errorMessage = "Microsoft authorization could not be verified. Refresh and try again."
        }
    }

    func updateMicrosoft(_ account: MicrosoftIntegrationAccount, capabilities: Set<String>) async {
        guard microsoftAuthorizationEnabled, !isMicrosoftRevocationPending(account) else { return }
        await microsoftAction(accountId: account.id) {
            try await self.integrationService.updateMicrosoftAccount(
                account.id, enabledCapabilities: capabilities.sorted(),
                capabilityVersion: self.permissionVersion(for: "microsoft", selected: capabilities, existing: account.enabledCapabilities)
            )
        }
    }

    func setMicrosoftDefault(_ service: String, account: MicrosoftIntegrationAccount) async {
        guard microsoftAuthorizationEnabled, !isMicrosoftRevocationPending(account), account.canDefault(for: service)
        else { return }
        await microsoftAction(accountId: account.id) {
            try await self.integrationService.setMicrosoftDefault(service: service, accountId: account.id)
        }
    }

    func disconnectMicrosoft(_ account: MicrosoftIntegrationAccount) async {
        guard let operation = beginAccountOperation(provider: "microsoft", accountId: account.id) else { return }
        actionKey = "microsoft-disconnect"
        defer {
            actionKey = nil
            accountOperations.end(operation)
        }
        unresolvedMicrosoftDisconnects.insert(account.id)
        do {
            try await integrationService.disconnectMicrosoftAccount(account.id)
            unresolvedMicrosoftDisconnects.insert(account.id)
            await refresh()
        } catch {
            unresolvedMicrosoftDisconnects.insert(account.id)
            await refresh()
            errorMessage = "Microsoft disconnect could not be confirmed. Retry Disconnect or refresh its status."
        }
    }

    func isMicrosoftRevocationPending(_ account: MicrosoftIntegrationAccount) -> Bool {
        account.revocationPending == true || unresolvedMicrosoftDisconnects.contains(account.id)
    }

    private var microsoftAuthorizationEnabled: Bool {
        availableIntegrations.contains { $0.provider == "microsoft" && $0.enabled != false }
    }

    var providerOrder: [String] {
        var providers = availableIntegrations.map { $0.provider } + connectedIntegrations.map { $0.provider }
        if !googleAccounts.accounts.isEmpty || !unresolvedGoogleDisconnects.isEmpty {
            providers.append("google")
        }
        if !microsoftAccounts.accounts.isEmpty || !unresolvedMicrosoftDisconnects.isEmpty {
            providers.append("microsoft")
        }
        var seen = Set<String>()
        return providers.filter { seen.insert($0).inserted }
    }

    private func googleAction(accountId: String, _ action: () async throws -> Void) async {
        guard let operation = beginAccountOperation(provider: "google", accountId: accountId) else { return }
        actionKey = "google-update"
        defer {
            actionKey = nil
            accountOperations.end(operation)
        }
        do {
            try await action()
            await refresh()
        } catch {
            // A failed provider revoke may already have disabled access on the backend.
            await refresh()
            errorMessage = "Google integration could not be updated. Refresh and try again."
        }
    }

    private func microsoftAction(accountId: String, _ action: () async throws -> Void) async {
        guard let operation = beginAccountOperation(provider: "microsoft", accountId: accountId) else { return }
        actionKey = "microsoft-update"
        defer {
            actionKey = nil
            accountOperations.end(operation)
        }
        do {
            try await action()
            await refresh()
        } catch {
            // A failed provider revoke may already have disabled access on the backend.
            await refresh()
            errorMessage = "Microsoft integration could not be updated. Refresh and try again."
        }
    }

    func loadCalendars(provider: String, accountId: String) async throws -> [IntegrationCalendar] {
        try await integrationService.calendars(provider: provider, accountId: accountId)
    }

    func setDefaultCalendar(provider: String, accountId: String, calendarId: String) async {
        guard availableIntegrations.contains(where: { $0.provider == provider && $0.enabled != false }) else { return }
        let action = {
            try await self.integrationService.setDefaultCalendar(
                provider: provider, accountId: accountId, calendarId: calendarId)
        }
        if provider == "google" {
            await googleAction(accountId: accountId, action)
        } else if provider == "microsoft" {
            await microsoftAction(accountId: accountId, action)
        }
    }

    func clearError() {
        errorMessage = nil
    }
}

struct IntegrationsView: View {
    private struct ScopeViewer: Identifiable {
        let id: String
        let accountName: String
        let scopes: [String]
    }

    private struct ProviderInfo {
        let label: String
        let icon: String
    }

    let services: ServiceBundle

    @StateObject private var viewModel: IntegrationsViewModel
    @State private var pendingDisconnect: ConnectedIntegration?
    @State private var isShowingGithubInstallations = false
    @State private var presentedScopeViewer: ScopeViewer?

    @Environment(\.openURL) private var openURL
    @Environment(\.scenePhase) private var scenePhase
    @EnvironmentObject private var appRouter: AppRouter

    private let githubOnly: Bool

    init(services: ServiceBundle, githubOnly: Bool = false) {
        self.services = services
        self.githubOnly = githubOnly
        _viewModel = StateObject(wrappedValue: IntegrationsViewModel(services: services))
    }

    private var providerOrder: [String] {
        githubOnly ? viewModel.providerOrder.filter { $0 == "github" } : viewModel.providerOrder
    }

    var body: some View {
        List {
            if viewModel.catalogState == .loading && providerOrder.isEmpty {
                Section {
                    HStack(spacing: 12) {
                        ProgressView()
                        Text("Loading integrations…")
                            .foregroundStyle(.secondary)
                    }
                    .frame(maxWidth: .infinity, alignment: .center)
                }
            } else if viewModel.catalogState == .unavailable && providerOrder.isEmpty {
                ContentUnavailableView {
                    Label("Couldn’t load integrations", systemImage: "exclamationmark.circle")
                } actions: {
                    Button("Try again") { Task { await viewModel.refresh() } }
                }
            } else if providerOrder.isEmpty {
                Section {
                    ContentUnavailableView(
                        githubOnly ? "GitHub unavailable" : "No Integrations Available",
                        systemImage: "link.slash",
                        description: Text(githubOnly
                            ? "Ask your administrator to enable the GitHub integration for this account."
                            : "The backend did not return any enabled integrations for this account.")
                    )
                }
            } else {
                let workspaceProviders = ["google", "microsoft"].filter(providerOrder.contains)
                if !workspaceProviders.isEmpty {
                    Section("Mail, files and calendars") {
                        ForEach(workspaceProviders, id: \.self) { provider in
                            managedProviderSummary(provider)
                        }
                    }
                }
                ForEach(providerOrder.filter { !workspaceProviders.contains($0) }, id: \.self) { provider in
                    providerSection(for: provider)
                }
            }
            if !githubOnly {
                Section("Tools") {
                    NavigationLink {
                        DeskView(client: services.integrationService.apiClient)
                    } label: {
                        WorkspaceSettingsLabel(title: "Desk", detail: "People, mail and documents", systemImage: "tray.full")
                    }
                    .accessibilityIdentifier("desk.integrations")
                    NavigationLink {
                        MCPServersView(services: services)
                    } label: {
                        Label("MCP servers", systemImage: "server.rack")
                    }
                }
            }
        }
        .listStyle(.insetGrouped)
        .scrollContentBackground(.automatic)
        .gaiaReadableListContent()
        .background(Color(uiColor: .systemGroupedBackground))
        .navigationTitle(githubOnly ? "GitHub" : "Integrations")
        .navigationBarTitleDisplayMode(.inline)
        .task {
            await viewModel.refresh()
            await completeIntegrationReturn(refreshIfAbsent: false)
        }
        .refreshable {
            await viewModel.refresh()
        }
        .onChange(of: scenePhase) { _, phase in
            guard phase == .active else {
                return
            }

            Task { await completeIntegrationReturn() }
        }
        .onChange(of: appRouter.integrationRefreshToken) { _, _ in
            Task { await completeIntegrationReturn() }
        }
        .sheet(isPresented: $isShowingGithubInstallations) {
            NavigationStack {
                githubInstallationsSheet
            }
            .presentationDetents([.medium, .large])
        }
        .sheet(item: $presentedScopeViewer) { viewer in
            NavigationStack {
                scopesSheet(viewer)
            }
            .presentationDetents([.medium, .large])
        }
        .alert("Disconnect account?", isPresented: pendingDisconnectBinding, presenting: pendingDisconnect) { integration in
            Button("Disconnect", role: .destructive) {
                Task {
                    await viewModel.disconnect(integration)
                }
            }
            Button("Cancel", role: .cancel) {
                pendingDisconnect = nil
            }
        } message: { integration in
            Text("Disconnect \(integration.displayName) from \(providerInfo(for: integration.provider).label)? This account will no longer be available to Gaia until you reconnect it.")
        }
        .alert("Integration Error", isPresented: errorBinding) {
            Button("OK", role: .cancel) {
                viewModel.clearError()
            }
        } message: {
            Text(viewModel.errorMessage ?? "An unknown integrations error occurred.")
        }
    }

    @MainActor
    private func completeIntegrationReturn(refreshIfAbsent: Bool = true) async {
        let microsoftCallback = appRouter.microsoftIntegrationCallback
        let googleCallback = appRouter.googleIntegrationCallback
        appRouter.microsoftIntegrationCallback = nil
        appRouter.googleIntegrationCallback = nil

        if let microsoftCallback { await viewModel.completeMicrosoftCallback(microsoftCallback) }
        if let googleCallback { await viewModel.completeGoogleCallback(googleCallback) }
        if microsoftCallback == nil && googleCallback == nil && refreshIfAbsent {
            await viewModel.refreshAfterExternalReturnIfNeeded()
        }
    }

    private func managedProviderSummary(_ provider: String) -> some View {
        let isGoogle = provider == "google"
        let label = isGoogle ? "Google" : "Microsoft"
        let services = isGoogle ? "Gmail, Drive and Calendar" : "Outlook, OneDrive and Calendar"
        let count = isGoogle ? viewModel.googleAccounts.accounts.count : viewModel.microsoftAccounts.accounts.count
        let message = isGoogle ? viewModel.googleMessage : viewModel.microsoftMessage
        let needsAttention = isGoogle
            ? viewModel.googleAccounts.accounts.contains { $0.reconnectRequired || $0.revocationPending == true || !$0.missingCapabilities.isEmpty }
            : viewModel.microsoftAccounts.accounts.contains { $0.reconnectRequired || $0.revocationPending == true || !$0.missingCapabilities.isEmpty }
        let enabled = viewModel.availableIntegrations.contains { $0.provider == provider && $0.enabled != false }

        return Group {
            NavigationLink {
                managedProviderDetails(provider)
            } label: {
                HStack(alignment: .top, spacing: 12) {
                    Image(systemName: isGoogle ? "g.circle.fill" : "square.grid.2x2.fill")
                        .font(.title2)
                        .foregroundStyle(.tint)
                        .accessibilityHidden(true)
                    VStack(alignment: .leading, spacing: 6) {
                        FlowStack(horizontalSpacing: 8, verticalSpacing: 6) {
                            Text(label).font(.headline)
                            switch viewModel.accountStates[provider] {
                            case .loaded:
                                detailChip("\(count) \(count == 1 ? "account" : "accounts")")
                            case .unavailable:
                                detailChip("Status unavailable")
                            case .loading, nil:
                                EmptyView()
                            }
                        }
                        Text(services)
                            .font(.subheadline)
                            .foregroundStyle(.secondary)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                }
                .padding(.vertical, 4)
            }
            .accessibilityHint("Manage accounts, permissions and service defaults")
            .accessibilityIdentifier("integrations.\(provider).manage")

            if needsAttention {
                Label("An account needs attention", systemImage: "exclamationmark.circle")
                    .font(.subheadline)
                    .foregroundStyle(.orange)
            }
            if !enabled {
                Text("New authorization is unavailable. Existing accounts can still be managed.")
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
            }
            if let message {
                Text(message)
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
    }

    private func managedProviderDetails(_ provider: String) -> some View {
        List {
            if let error = viewModel.errorMessage {
                Section {
                    Label(error, systemImage: "exclamationmark.circle")
                        .font(.subheadline)
                        .fixedSize(horizontal: false, vertical: true)
                    Button("Dismiss") { viewModel.clearError() }
                }
            }
            if provider == "google" {
                GoogleIntegrationSection(viewModel: viewModel,
                    available: viewModel.availableIntegrations.first { $0.provider == "google" })
            } else {
                MicrosoftIntegrationSection(viewModel: viewModel,
                    available: viewModel.availableIntegrations.first { $0.provider == "microsoft" })
            }
        }
        .listStyle(.insetGrouped)
        .gaiaReadableListContent()
        .background(Color(uiColor: .systemGroupedBackground))
        .navigationTitle(provider == "google" ? "Google" : "Microsoft")
        .navigationBarTitleDisplayMode(.inline)
        .refreshable { await viewModel.refresh() }
        .task { await completeIntegrationReturn(refreshIfAbsent: false) }
        .onChange(of: appRouter.integrationRefreshToken) { _, _ in
            Task { await completeIntegrationReturn() }
        }
        .onChange(of: scenePhase) { _, phase in
            if phase == .active { Task { await completeIntegrationReturn() } }
        }
    }

    @ViewBuilder
    private func providerSection(for provider: String) -> some View {
        let available = viewModel.availableIntegrations.first(where: { $0.provider == provider })
        let accounts = sortedAccounts(viewModel.connectedIntegrations.filter {
            $0.provider == provider && $0.authType != "app_oauth"
        })
        let discoveryAccounts = sortedAccounts(viewModel.connectedIntegrations.filter {
            $0.provider == provider && $0.authType == "app_oauth"
        })
        let info = providerInfo(for: provider)

        Section {
            providerCard(info: info, available: available, linkedCount: accounts.count + discoveryAccounts.count)

            providerActionRow(
                title: provider == "github" ? "Connect GitHub Account" : "Connect Account",
                subtitle: provider == "github" ? "Link a standard OAuth account." : "Authorize this provider in the system browser.",
                systemImage: "arrow.up.right.square"
            ) {
                Task {
                    if let url = await viewModel.beginProviderOAuth(provider: provider) {
                        openURL(url)
                    }
                }
            }
            .disabled(viewModel.actionKey == "connect-\(provider)")

            if provider == "github" && available?.supportsAppInstallFlow == true {
                providerActionRow(
                    title: "Install GitHub App",
                    subtitle: "Install the app onto a personal account or organization.",
                    systemImage: "shippingbox"
                ) {
                    Task {
                        if let url = await viewModel.beginGithubAppInstall() {
                            openURL(url)
                        }
                    }
                }
                .disabled(viewModel.actionKey == "github-app-install")

                providerActionRow(
                    title: discoveryAccounts.isEmpty ? "Enable GitHub App Discovery" : "Reconnect GitHub App Discovery",
                    subtitle: "List installations you can link to Gaia.",
                    systemImage: "point.3.connected.trianglepath.dotted"
                ) {
                    Task {
                        if let url = await viewModel.beginGithubAppDiscovery() {
                            openURL(url)
                        }
                    }
                }
                .disabled(viewModel.actionKey == "github-app-discovery")
            }

            if !accounts.isEmpty {
                labelRow("Connected Accounts")
                ForEach(accounts) { account in
                    accountCard(account)
                }
            }

            if provider == "github", !discoveryAccounts.isEmpty {
                labelRow("GitHub App Discovery")
                ForEach(discoveryAccounts) { account in
                    accountCard(account)
                }

                providerActionRow(
                    title: "Available Installations",
                    subtitle: "Link GitHub App installations to Gaia.",
                    systemImage: "chevron.right",
                    showsExternalIcon: false
                ) {
                    Task {
                        let loaded = await viewModel.loadGithubInstallations()
                        if loaded {
                            isShowingGithubInstallations = true
                        }
                    }
                }
                .disabled(viewModel.isLoadingGithubInstallations)
            }
        } header: {
            EmptyView()
        }
    }

    private func providerCard(info: ProviderInfo, available: AvailableIntegration?, linkedCount: Int) -> some View {
        HStack(alignment: .top, spacing: 12) {
            Image(systemName: info.icon)
                .font(.system(size: 18, weight: .semibold))
                .foregroundStyle(.primary)
                .frame(width: 42, height: 42)
                .background(Color(uiColor: .tertiarySystemFill), in: RoundedRectangle(cornerRadius: 14, style: .continuous))

            VStack(alignment: .leading, spacing: 4) {
                Text(info.label)
                    .font(.headline)

                if available?.enabled == false {
                    Text("Disabled")
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                } else if linkedCount > 0 {
                    Text("\(linkedCount) linked")
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                } else {
                    Text("No connected accounts yet")
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                }

                if let description = available?.description, !description.isEmpty {
                    Text(description)
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                        .padding(.top, 2)
                }
            }

            Spacer(minLength: 0)
        }
        .padding(.vertical, 4)
    }

    private func providerActionRow(
        title: String,
        subtitle: String,
        systemImage: String,
        showsExternalIcon: Bool = true,
        action: @escaping () -> Void
    ) -> some View {
        Button(action: action) {
            HStack(spacing: 12) {
                Image(systemName: systemImage)
                    .font(.subheadline.weight(.semibold))
                    .foregroundStyle(.secondary)
                    .frame(width: 34, height: 34)
                    .background(Color(uiColor: .tertiarySystemFill), in: RoundedRectangle(cornerRadius: 12, style: .continuous))

                VStack(alignment: .leading, spacing: 3) {
                    Text(title)
                        .font(.subheadline.weight(.semibold))
                        .foregroundStyle(.primary)
                        .multilineTextAlignment(.leading)

                    Text(subtitle)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .multilineTextAlignment(.leading)
                }

                Spacer(minLength: 0)

                if showsExternalIcon {
                    Image(systemName: "arrow.up.right")
                        .font(.footnote.weight(.bold))
                        .foregroundStyle(.tertiary)
                } else {
                    Image(systemName: "chevron.right")
                        .font(.footnote.weight(.semibold))
                        .foregroundStyle(.tertiary)
                }
            }
            .padding(.vertical, 4)
        }
        .buttonStyle(.plain)
    }

    private func accountCard(_ account: ConnectedIntegration) -> some View {
        let allScopes = account.scopes ?? []
        return VStack(alignment: .leading, spacing: 12) {
            HStack(alignment: .top, spacing: 12) {
                avatar(for: account.displayName)

                VStack(alignment: .leading, spacing: 4) {
                    Text(account.displayName)
                        .font(.headline)
                        .lineLimit(2)

                    if let connectedAt = connectedAtLabel(for: account.createdAt) {
                        Text(connectedAt)
                            .font(.subheadline)
                            .foregroundStyle(.secondary)
                    }
                }

                Spacer(minLength: 0)

                if account.isPrimary == true {
                    badge("Primary", tint: .blue)
                }
            }

            let metadata = metadataChips(for: account)
            let visibleScopes = visibleScopeChips(for: account)

            if !metadata.isEmpty || !visibleScopes.isEmpty {
                FlowStack(horizontalSpacing: 8, verticalSpacing: 8) {
                    ForEach(metadata, id: \.self) { chip in
                        detailChip(chip)
                    }

                    ForEach(visibleScopes, id: \.self) { chip in
                        detailChip(chip)
                    }

                    if allScopes.count > 3 {
                        Button {
                            presentedScopeViewer = ScopeViewer(
                                id: account.id,
                                accountName: account.displayName,
                                scopes: allScopes
                            )
                        } label: {
                            overflowChip("+\(allScopes.count - 3) more")
                        }
                        .buttonStyle(.plain)
                    }
                }
            }

            HStack(spacing: 10) {
                if account.isPrimary != true,
                   account.authType != "app_oauth",
                   account.providerAccountId != nil {
                    Button {
                        Task {
                            await viewModel.setPrimary(account)
                        }
                    } label: {
                        actionChip(
                            title: "Set Primary",
                            systemImage: "star.fill",
                            tint: .blue,
                            isLoading: viewModel.actionKey == viewModel.primaryActionKey(for: account)
                        )
                    }
                    .buttonStyle(.plain)
                }

                Button {
                    pendingDisconnect = account
                } label: {
                    actionChip(
                        title: "Disconnect",
                        systemImage: "minus.circle.fill",
                        tint: .red,
                        isLoading: viewModel.actionKey == viewModel.disconnectActionKey(for: account)
                    )
                }
                .buttonStyle(.plain)
            }
        }
        .padding(.vertical, 8)
    }

    private var githubInstallationsSheet: some View {
        List {
            if viewModel.githubInstallations.isEmpty {
                ContentUnavailableView(
                    "No GitHub App Installations",
                    systemImage: "shippingbox",
                    description: Text("Install the GitHub App or enable discovery access, then return here to link installations.")
                )
            } else {
                ForEach(viewModel.githubInstallations) { installation in
                    let alreadyLinked = viewModel.connectedIntegrations.contains {
                        $0.provider == "github"
                            && $0.authType == "app_installation"
                            && $0.providerAccountId == installation.id
                    }

                    VStack(alignment: .leading, spacing: 12) {
                        HStack(alignment: .top, spacing: 12) {
                            avatar(for: installation.accountLogin ?? installation.id)

                            VStack(alignment: .leading, spacing: 4) {
                                Text(installation.accountLogin ?? installation.id)
                                    .font(.headline)

                                FlowStack(horizontalSpacing: 8, verticalSpacing: 8) {
                                    if let accountType = installation.accountType {
                                        detailChip(accountType == "Organization" ? "Org" : "Personal")
                                    }
                                    detailChip("App Installation")
                                }
                            }

                            Spacer(minLength: 0)
                        }

                        if alreadyLinked {
                            badge("Linked", tint: .green)
                        } else {
                            Button {
                                Task {
                                    await viewModel.linkGithubInstallation(installation)
                                }
                            } label: {
                                actionChip(
                                    title: "Link Installation",
                                    systemImage: "link.badge.plus",
                                    tint: .blue,
                                    isLoading: viewModel.actionKey == "link-installation-\(installation.id)"
                                )
                            }
                            .buttonStyle(.plain)
                        }
                    }
                    .padding(.vertical, 8)
                }
            }
        }
        .listStyle(.insetGrouped)
        .navigationTitle("GitHub Installations")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItem(placement: .cancellationAction) {
                Button("Close") {
                    isShowingGithubInstallations = false
                }
            }
        }
    }

    private func scopesSheet(_ viewer: ScopeViewer) -> some View {
        List {
            Section {
                VStack(alignment: .leading, spacing: 6) {
                    Text(viewer.accountName)
                        .font(.headline)
                    Text("All granted scopes for this connected account.")
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                }
                .padding(.vertical, 4)
            }

            Section("Scopes") {
                ForEach(viewer.scopes, id: \.self) { scope in
                    Text(scope)
                        .textSelection(.enabled)
                }
            }
        }
        .listStyle(.insetGrouped)
        .navigationTitle("Account Scopes")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItem(placement: .cancellationAction) {
                Button("Close") {
                    presentedScopeViewer = nil
                }
            }
        }
    }

    private func labelRow(_ title: String) -> some View {
        Text(title.uppercased())
            .font(.caption.weight(.semibold))
            .foregroundStyle(.secondary)
            .padding(.top, 4)
    }

    private func detailChip(_ title: String) -> some View {
        Text(title)
            .font(.caption.weight(.medium))
            .foregroundStyle(.secondary)
            .padding(.horizontal, 10)
            .padding(.vertical, 6)
            .background(Color(uiColor: .tertiarySystemFill), in: Capsule(style: .continuous))
    }

    private func overflowChip(_ title: String) -> some View {
        HStack(spacing: 6) {
            Text(title)
            Image(systemName: "chevron.right")
                .font(.caption2.weight(.bold))
        }
        .font(.caption.weight(.semibold))
        .foregroundStyle(.primary)
        .padding(.horizontal, 10)
        .padding(.vertical, 6)
        .background(Color(uiColor: .secondarySystemFill), in: Capsule(style: .continuous))
    }

    private func badge(_ title: String, tint: Color) -> some View {
        Text(title)
            .font(.caption.weight(.semibold))
            .foregroundStyle(tint)
            .padding(.horizontal, 10)
            .padding(.vertical, 6)
            .background(tint.opacity(0.15), in: Capsule(style: .continuous))
    }

    private func actionChip(title: String, systemImage: String, tint: Color, isLoading: Bool) -> some View {
        HStack(spacing: 8) {
            if isLoading {
                ProgressView()
                    .controlSize(.small)
            } else {
                Image(systemName: systemImage)
                    .font(.caption.weight(.semibold))
            }

            Text(title)
                .font(.caption.weight(.semibold))
        }
        .foregroundStyle(tint)
        .padding(.horizontal, 12)
        .padding(.vertical, 9)
        .background(tint.opacity(0.14), in: Capsule(style: .continuous))
    }

    private func avatar(for name: String) -> some View {
        Text(initials(for: name))
            .font(.subheadline.weight(.bold))
            .foregroundStyle(.secondary)
            .frame(width: 40, height: 40)
            .background(Color(uiColor: .tertiarySystemFill), in: Circle())
    }

    private func metadataChips(for account: ConnectedIntegration) -> [String] {
        var labels: [String] = []

        if let accountType = account.accountType {
            labels.append(accountType == "Organization" ? "Org" : "Personal")
        }

        labels.append(authTypeLabel(for: account.authType))

        if account.reconnectRequired {
            labels.append("Reconnect required")
        }

        return labels
    }

    private func visibleScopeChips(for account: ConnectedIntegration) -> [String] {
        guard let scopes = account.scopes, !scopes.isEmpty else {
            return []
        }

        return Array(scopes.prefix(3))
    }

    private func providerInfo(for provider: String) -> ProviderInfo {
        switch provider {
        case "github":
            return ProviderInfo(label: "GitHub", icon: "chevron.left.forwardslash.chevron.right")
        case "x":
            return ProviderInfo(label: "X", icon: "at")
        case "spotify":
            return ProviderInfo(label: "Spotify", icon: "music.note")
        default:
            return ProviderInfo(label: provider.capitalized, icon: "link")
        }
    }

    private func authTypeLabel(for authType: String?) -> String {
        switch authType {
        case "app_installation":
            return "App Installation"
        case "app_oauth":
            return "App OAuth"
        case "oauth", nil:
            return "OAuth"
        default:
            return authType ?? "OAuth"
        }
    }

    private func connectedAtLabel(for createdAt: String?) -> String? {
        guard let createdAt,
              let date = Self.iso8601Formatter.date(from: createdAt) else {
            return nil
        }

        return "Connected \(Self.connectedDateFormatter.string(from: date))"
    }

    private func initials(for name: String) -> String {
        let parts = name
            .split(whereSeparator: { $0.isWhitespace || $0 == "-" || $0 == "_" })
            .prefix(2)

        let letters = parts.compactMap { $0.first }.map { String($0).uppercased() }
        return letters.isEmpty ? String(name.prefix(2)).uppercased() : letters.joined()
    }

    private func sortedAccounts(_ accounts: [ConnectedIntegration]) -> [ConnectedIntegration] {
        accounts.sorted { lhs, rhs in
            let lhsPrimary = lhs.isPrimary == true ? 1 : 0
            let rhsPrimary = rhs.isPrimary == true ? 1 : 0

            if lhsPrimary != rhsPrimary {
                return lhsPrimary > rhsPrimary
            }

            return lhs.displayName.localizedCaseInsensitiveCompare(rhs.displayName) == .orderedAscending
        }
    }

    private var pendingDisconnectBinding: Binding<Bool> {
        Binding(
            get: { pendingDisconnect != nil },
            set: { shouldShow in
                if !shouldShow {
                    pendingDisconnect = nil
                }
            }
        )
    }

    private var errorBinding: Binding<Bool> {
        Binding(
            get: { viewModel.errorMessage?.isEmpty == false },
            set: { shouldShow in
                if !shouldShow {
                    viewModel.clearError()
                }
            }
        )
    }

    private static let iso8601Formatter: ISO8601DateFormatter = {
        let formatter = ISO8601DateFormatter()
        formatter.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        return formatter
    }()

    private static let connectedDateFormatter: DateFormatter = {
        let formatter = DateFormatter()
        formatter.dateStyle = .medium
        formatter.timeStyle = .none
        return formatter
    }()
}

private struct FlowStack: Layout {
    var horizontalSpacing: CGFloat = 8
    var verticalSpacing: CGFloat = 8

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache _: inout ()) -> CGSize {
        let maxWidth = proposal.width ?? .infinity
        var currentX: CGFloat = 0
        var currentRowHeight: CGFloat = 0
        var totalHeight: CGFloat = 0
        var maxRowWidth: CGFloat = 0

        for subview in subviews {
            let size = subview.sizeThatFits(.unspecified)
            if currentX > 0 && currentX + size.width > maxWidth {
                totalHeight += currentRowHeight + verticalSpacing
                maxRowWidth = max(maxRowWidth, currentX - horizontalSpacing)
                currentX = 0
                currentRowHeight = 0
            }

            currentX += size.width + horizontalSpacing
            currentRowHeight = max(currentRowHeight, size.height)
        }

        if !subviews.isEmpty {
            totalHeight += currentRowHeight
            maxRowWidth = max(maxRowWidth, max(0, currentX - horizontalSpacing))
        }

        return CGSize(width: proposal.width ?? maxRowWidth, height: totalHeight)
    }

    func placeSubviews(in bounds: CGRect, proposal _: ProposedViewSize, subviews: Subviews, cache _: inout ()) {
        var point = CGPoint(x: bounds.minX, y: bounds.minY)
        var rowHeight: CGFloat = 0

        for subview in subviews {
            let size = subview.sizeThatFits(.unspecified)
            if point.x > bounds.minX && point.x + size.width > bounds.maxX {
                point.x = bounds.minX
                point.y += rowHeight + verticalSpacing
                rowHeight = 0
            }

            subview.place(at: point, proposal: ProposedViewSize(width: size.width, height: size.height))
            point.x += size.width + horizontalSpacing
            rowHeight = max(rowHeight, size.height)
        }
    }
}
