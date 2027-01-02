import GaiaSDK
import GaiaCodeReview
import SwiftUI

/// A manager for remote sessions. The assistant never opens a terminal or a local checkout.
struct CodeSessionsView: View {
    private let api: CodeSessionsClient
    private let authority: UUID
    private let pairingAddress: String?

    private let services: ServiceBundle?

    init(client: GaiaClient, authority: UUID, services: ServiceBundle? = nil) {
        self.services = services
        self.api = client.codeSessions
        self.authority = authority
        self.pairingAddress = URL(string: client.apiRoot)
            .flatMap { try? CodeWorkspaceClient.checkedEndpoint($0) }?.absoluteString
    }

    @Environment(\.horizontalSizeClass) private var width
    @Environment(\.scenePhase) private var phase
    @State private var catalog: CodeCapabilities?
    @State private var sessions: [CodeSession] = []
    @State private var nextPage: String?
    @State private var selected: String?
    @State private var creating = false
    @State private var pairing = false
    @State private var managingDevices = false
    @State private var failure: String?
    @State private var search = ""
    @State private var filter = CodeSessionFilter.all
    @StateObject private var organization = CodeOrganizationViewModel()
    @State private var generation = UUID()

    private var searching: Bool {
        !search.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }

    private var canStart: Bool {
        catalog?.canStartSession == true
    }

    var body: some View {
        let usesArchive = catalog?.projects == true && catalog?.archive == true
        let needsOrganization = usesArchive || (catalog?.projects == true && catalog?.failureRecovery == true)
        let archiveReady = !needsOrganization || organization.state != nil
        let results = CodeSessionResults(sessions: sessions, search: search,
                                         archive: usesArchive ? organization.state : nil, organization: organization.state)
        List {
            if let failure {
                Section {
                    Label(failure, systemImage: "exclamationmark.triangle")
                    Button("Try again") { Task { await refresh() } }
                }
            }
            if let catalog {
                let matches = archiveReady ? results.rows(for: filter) : []
                let showProjects = !searching && filter == .all
                if showProjects {
                    actions(catalog, waiting: archiveReady ? results.count(.attention) : 0)
                } else if filter != .all {
                    activeFilter(count: archiveReady ? matches.count : nil)
                }
                // The organizer also owns the project loading and retry rows.
                if !matches.isEmpty || catalog.projects == true {
                    SessionOrganizer(
                        api: api, items: matches, projects: catalog.projects == true,
                        archive: catalog.archive == true, refreshID: generation,
                        showProjectSection: showProjects, catalog: catalog, organization: organization,
                        renamed: { update in
                            guard authority == OAuthCredentialState.shared.currentAuthority,
                                  let index = sessions.firstIndex(where: { $0.id == update.id }),
                                  update.supersedes(sessions[index]) else { return }
                            sessions[index] = update
                        }
                    ) { selected = $0.id }
                }
                if archiveReady && matches.isEmpty {
                    Section {
                        if showProjects {
                            GaiaListEmptyState(title: "No sessions yet", icon: "chevron.left.forwardslash.chevron.right",
                                               description: canStart
                                                ? "Start a task or open a shared session to see it here."
                                                : "Sessions shared with you will appear here.")
                        } else {
                            GaiaListEmptyState(title: "No matching sessions", icon: "magnifyingglass",
                                               description: emptyHint)
                        }
                    }
                }
            } else if failure == nil {
                ProgressView("Loading sessions…")
                    .frame(maxWidth: .infinity, minHeight: 120)
                    .listRowBackground(Color.clear)
            }
            OlderSessions(api: api, items: $sessions, cursor: $nextPage).id(generation)
        }
        .codeSessionNameDialogs()
        .listStyle(.insetGrouped)
        .scrollDismissesKeyboard(.interactively)
        .gaiaReadableListContent(maxWidth: 720)
        .navigationTitle("Code")
        .gaiaLibraryTitleDisplayMode()
        .toolbar {
            if catalog != nil, archiveReady, !sessions.isEmpty || filter != .all {
                filterMenu(results)
            }
        }
        .sheet(isPresented: $managingDevices) {
            PairedCodeDevices(api: api, address: pairingAddress, services: services, authority: authority)
        }
        .sheet(isPresented: $pairing) {
            PairCodeDevice(api: api, address: pairingAddress, authority: authority)
        }
        .onChange(of: catalog?.canPair) { if catalog?.canPair != true { pairing = false } }
        .onChange(of: canStart) { if !canStart { creating = false } }
        .searchable(text: $search, placement: .gaiaLibrary(horizontalSizeClass: width), prompt: "Search sessions")
        .refreshable { await refresh() }
        .onChange(of: organization.refreshNeeded) { Task { await refresh() } }
        .task(id: phase) { if phase == .active { await refresh() } }
        .sheet(isPresented: $creating) {
            if let catalog {
                CodePrompt(api: api, targets: catalog.targets, item: nil, model: catalog.model,
                           models: catalog.selectableModels, catalog: catalog,
                           isCurrent: { authority == OAuthCredentialState.shared.currentAuthority }) { result in
                    creating = false
                    if let result {
                        showNewSession(result)
                    }
                    else { Task { await refresh() } }
                }
            }
        }
        .navigationDestination(item: $selected) { id in
            if let catalog {
                CodeReviewView(
                    api: api, id: id, catalog: catalog,
                    isCurrent: { authority == OAuthCredentialState.shared.currentAuthority },
                    organization: organization,
                    sessionChanged: { update in
                        guard let update, authority == OAuthCredentialState.shared.currentAuthority else { return }
                        if let index = sessions.firstIndex(where: { $0.id == update.id }) {
                            if update.supersedes(sessions[index]) { sessions[index] = update }
                        } else { sessions.insert(update, at: 0) }
                    }
                )
                .id(id)
            }
        }
        .onCodeRepositoriesChanged { updated in
            guard authority == OAuthCredentialState.shared.currentAuthority else { return }
            catalog = updated
            Task { await refresh() }
        }
    }

    @ViewBuilder
    private func actions(_ catalog: CodeCapabilities, waiting: Int) -> some View {
        Section {
            if canStart {
                HubRow(title: "New task",
                       subtitle: catalog.allowsChat ? "Chat or work in a repository" : "Choose a repository",
                       systemImage: "plus", tint: .gaiaAccentBlue) { creating = true }
                .accessibilityIdentifier("code.create")
            } else if catalog.canCreate {
                Label("Ask your administrator to connect a repository or Local Agent to start a task.",
                      systemImage: "info.circle")
                    .font(.subheadline)
            }
            OpenSharedSession(api: api) { item in
                guard authority == OAuthCredentialState.shared.currentAuthority else { return }
                selected = item.id
            }
            .buttonStyle(CodeActionButton())
        }
        .listRowInsets(EdgeInsets(top: 5, leading: 20, bottom: 5, trailing: 20))
        if catalog.available {
            Section {
                CodeRoutinesButton(api: api, catalog: catalog, onRun: showNewSession)
                CodeRepositoryButton(api: api, catalog: catalog)
                Button("Paired devices", systemImage: "checkmark.shield") { managingDevices = true }
                    .accessibilityIdentifier("code.pairedDevices")
                if catalog.canPair == true {
                    Button("Pair GAIA Code", systemImage: "desktopcomputer") { pairing = true }
                        .accessibilityHint("Shows the API address and lets you create a one-time code")
                        .accessibilityIdentifier("code.pair")
                }
            } header: {
                Text("Workspace").font(.headline).foregroundStyle(Color.primary)
            }
            .listRowInsets(EdgeInsets(top: 4, leading: 20, bottom: 4, trailing: 20))
            .buttonStyle(CodeActionButton())
            .listSectionSpacing(.compact)
        }
        if waiting > 0 {
            Section {
                GaiaDisclosureButton("Needs attention", icon: "exclamationmark.circle",
                                     count: waiting) { filter = .attention }
                    .tint(Color.gaiaAccentAmber)
                    .accessibilityHint("Filters the loaded sessions to show requests and problems")
                    .accessibilityIdentifier("code.attention")
            }
            .listSectionSpacing(.compact)
        }
    }

    private func showNewSession(_ result: CodeSession) {
        guard authority == OAuthCredentialState.shared.currentAuthority else { return }
        sessions.removeAll { $0.id == result.id }
        sessions.insert(result, at: 0)
        filter = .all
        selected = result.id
    }

    private func filterMenu(_ results: CodeSessionResults) -> some View {
        Menu {
            Picker("Filter sessions", selection: $filter) {
                ForEach(CodeSessionFilter.allCases, id: \.self) { option in
                    let count = results.count(option)
                    Text("\(option.rawValue) (\(count))").tag(option)
                }
            }
        } label: {
            Image(systemName: filter == .all
                  ? "line.3.horizontal.decrease.circle" : "line.3.horizontal.decrease.circle.fill")
        }
        .accessibilityLabel("Filter sessions")
        .accessibilityValue(filter.rawValue)
        .accessibilityIdentifier("code.filter")
    }

    private func activeFilter(count: Int?) -> some View {
        Section {
            Button { filter = .all } label: {
                HStack {
                    Text(count.map { "\(filter.rawValue) (\($0))" } ?? filter.rawValue)
                        .font(.subheadline.weight(.medium))
                        .foregroundStyle(Color.primary)
                    Spacer()
                    Image(systemName: "xmark.circle.fill").accessibilityHidden(true)
                }
                .frame(minHeight: 44)
                .contentShape(Rectangle())
            }
            .accessibilityLabel("Remove filter, \(filter.rawValue)")
            .accessibilityValue(count.map { "\($0) matching sessions" } ?? "")
            .accessibilityIdentifier("code.clearFilter")
        }
        .listSectionSpacing(.compact)
    }

    private var emptyHint: String {
        if nextPage != nil { return "Load older sessions to search further back." }
        if filter != .all { return "Remove the filter to see more sessions." }
        return "Try another task, repository or branch."
    }

    private func refresh() async {
        let token = UUID()
        generation = token
        guard authority == OAuthCredentialState.shared.currentAuthority else {
            sessions = []; nextPage = nil; catalog = nil; failure = codeUnavailable
            return
        }
        do {
            let context = try await api.capabilities()
            guard context.available else { throw NetworkError.httpError(statusCode: 403, message: nil) }
            guard !Task.isCancelled, token == generation, authority == OAuthCredentialState.shared.currentAuthority else { return }
            // Apply revoked permissions even if the following session refresh fails.
            if catalog != nil { catalog = context }
            let page = try await api.page()
            guard !Task.isCancelled, token == generation, authority == OAuthCredentialState.shared.currentAuthority else { return }
            catalog = context
            sessions = page.appending(to: [])
            nextPage = page.next
            failure = nil
        } catch {
            guard !Task.isCancelled, token == generation else { return }
            if ActivityProblem.denied(error) || error is CancellationError || authority != OAuthCredentialState.shared.currentAuthority {
                sessions = []
                nextPage = nil
                catalog = nil
                failure = codeUnavailable
            } else {
                failure = catalog == nil ? "Couldn’t load sessions. Check your connection." : "Couldn’t refresh. Showing the previous list."
            }
        }
        // Refresh the archive for cached pages and empty filters as well.
        if catalog?.projects == true { await organization.load(api: api) }
    }
}

private let codeUnavailable = "Code is unavailable or you no longer have access."

/// The shared Code controls open sheets. Give them the same affordance as
/// Assistant's other navigation rows without changing their sheet ownership.
struct CodeActionButton: ButtonStyle {
    var iconWidth: CGFloat = 38

    func makeBody(configuration: Configuration) -> some View {
        configuration.label.labelStyle(CodeActionLabel(iconWidth: iconWidth))
            .opacity(configuration.isPressed ? 0.6 : 1)
    }
}

private struct CodeActionLabel: LabelStyle {
    let iconWidth: CGFloat
    @Environment(\.dynamicTypeSize) private var typeSize

    func makeBody(configuration: Configuration) -> some View {
        HStack(spacing: 14) {
            if !typeSize.isAccessibilitySize {
                configuration.icon.foregroundStyle(Color.gaiaAccentBlue)
                    .frame(width: iconWidth).accessibilityHidden(true)
            }
            configuration.title.foregroundStyle(Color.primary)
                .multilineTextAlignment(.leading).fixedSize(horizontal: false, vertical: true)
            Spacer(minLength: 0)
            Image(systemName: "chevron.forward").font(.footnote.weight(.semibold))
                .foregroundStyle(.tertiary).accessibilityHidden(true)
        }
        .frame(minHeight: 44)
        .contentShape(Rectangle())
    }
}
