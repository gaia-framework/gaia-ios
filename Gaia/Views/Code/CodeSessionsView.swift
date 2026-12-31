import GaiaSDK
import GaiaCodeReview
import SwiftUI

/// A manager for remote sessions. The assistant never opens a terminal or a local checkout.
struct CodeSessionsView: View {
    private let api: CodeSessionsClient
    private let authority: UUID
    private let pairingAddress: String?

    init(client: GaiaClient, authority: UUID) {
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
    @State private var failure: String?
    @State private var search = ""
    @State private var filter = CodeSessionFilter.all
    @State private var generation = UUID()

    private var searching: Bool {
        !search.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }

    private var canStart: Bool {
        catalog?.canStartSession == true
    }

    var body: some View {
        List {
            if let failure {
                Section {
                    Label(failure, systemImage: "exclamationmark.triangle")
                    Button("Try again") { Task { await refresh() } }
                }
            }
            if let catalog {
                let matches = filter.apply(to: sessions, search: search)
                let showProjects = !searching && filter == .all
                if !searching { actions(catalog) }
                if filter != .all { activeFilter(count: matches.count) }
                if !matches.isEmpty || (catalog.projects == true && showProjects) {
                    SessionOrganizer(
                        api: api, items: matches, projects: catalog.projects == true,
                        archive: catalog.archive == true, refreshID: generation,
                        showProjectSection: showProjects, catalog: catalog, renamed: { update in
                            guard authority == OAuthCredentialState.shared.currentAuthority,
                                  let index = sessions.firstIndex(where: { $0.id == update.id }),
                                  update.supersedes(sessions[index]) else { return }
                            sessions[index] = update
                        }
                    ) { selected = $0.id }
                }
                if matches.isEmpty {
                    Section {
                        if showProjects {
                            GaiaListEmptyState(title: "No sessions yet", icon: "chevron.left.forwardslash.chevron.right",
                                               description: "Coding tasks you can access will appear here.")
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
        .gaiaReadableListContent()
        .navigationTitle("Code")
        .gaiaLibraryTitleDisplayMode()
        .toolbar {
            if catalog != nil, !sessions.isEmpty || filter != .all {
                filterMenu
            }
            if catalog?.canPair == true {
                Button("Pair app") { pairing = true }
                    .accessibilityLabel("Pair GAIA Code")
                    .accessibilityHint("Shows the API address and lets you create a one-time code")
                    .accessibilityIdentifier("code.pair")
            }
        }
        .sheet(isPresented: $pairing) {
            PairCodeDevice(api: api, address: pairingAddress, authority: authority)
        }
        .onChange(of: catalog?.canPair) { if catalog?.canPair != true { pairing = false } }
        .onChange(of: canStart) { if !canStart { creating = false } }
        .searchable(text: $search, placement: .gaiaLibrary(horizontalSizeClass: width), prompt: "Search sessions")
        .refreshable { await refresh() }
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

    private func actions(_ catalog: CodeCapabilities) -> some View {
        Section {
            if canStart {
                Button { creating = true } label: {
                    Label {
                        VStack(alignment: .leading, spacing: 3) {
                            Text("New task").font(.headline).foregroundStyle(Color.primary)
                            Text(catalog.allowsChat ? "Start a chat or choose a repository." : "Choose a repository and describe the task.")
                                .font(.subheadline)
                                .foregroundStyle(Color.primary.opacity(0.72))
                                .fixedSize(horizontal: false, vertical: true)
                        }
                        .padding(.vertical, 4)
                    } icon: {
                        Image(systemName: "plus.circle.fill").font(.title2)
                    }
                }
                .accessibilityIdentifier("code.create")
            }
            CodeRoutinesButton(api: api, catalog: catalog, onRun: showNewSession)
            CodeRepositoryButton(api: api, catalog: catalog)
            OpenSharedSession(api: api) { item in
                guard authority == OAuthCredentialState.shared.currentAuthority else { return }
                selected = item.id
            }
        }
    }

    private func showNewSession(_ result: CodeSession) {
        guard authority == OAuthCredentialState.shared.currentAuthority else { return }
        sessions.removeAll { $0.id == result.id }
        sessions.insert(result, at: 0)
        filter = .all
        selected = result.id
    }

    private var filterMenu: some View {
        Menu {
            Picker("Filter sessions", selection: $filter) {
                ForEach(CodeSessionFilter.allCases, id: \.self) { option in
                    Text(option.rawValue).tag(option)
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

    private func activeFilter(count: Int) -> some View {
        Section {
            Button { filter = .all } label: {
                HStack {
                    Text("\(filter.rawValue) (\(count))")
                        .font(.subheadline.weight(.medium))
                        .foregroundStyle(Color.primary)
                    Spacer()
                    Image(systemName: "xmark.circle.fill")
                }
                .contentShape(Rectangle())
            }
            .accessibilityLabel("Remove filter, \(filter.rawValue)")
            .accessibilityValue("\(count) matching sessions")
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
    }
}

private let codeUnavailable = "Code is unavailable or you no longer have access."
