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
    @State private var generation = UUID()

    private var visible: [CodeSession] {
        guard !search.isEmpty else { return sessions }
        return sessions.filter { item in
            [item.title, item.repository, item.branch, item.host, item.model].contains { $0.localizedStandardContains(search) }
        }
    }

    var body: some View {
        List {
            if let failure {
                Section {
                    Label(failure, systemImage: "exclamationmark.triangle")
                    Button("Try again") { Task { await refresh() } }
                }
            }
            if let catalog, search.isEmpty {
                if catalog.canCreate, !catalog.targets.isEmpty {
                    Button { creating = true } label: {
                        Label("New session", systemImage: "square.and.pencil")
                    }
                    .accessibilityIdentifier("code.create")
                }
                CodeRoutinesButton(api: api, catalog: catalog) { result in
                    guard authority == OAuthCredentialState.shared.currentAuthority else { return }
                    sessions.removeAll { $0.id == result.id }
                    sessions.insert(result, at: 0)
                    selected = result.id
                }
                OpenSharedSession(api: api) { item in
                    guard authority == OAuthCredentialState.shared.currentAuthority else { return }
                    selected = item.id
                }
            }
            let matches = visible
            if let catalog {
                if !matches.isEmpty || (catalog.projects == true && search.isEmpty) {
                    SessionOrganizer(
                        api: api, items: matches, projects: catalog.projects == true,
                        archive: catalog.archive == true, refreshID: generation,
                        showProjectSection: search.isEmpty, catalog: catalog, renamed: { update in
                            guard authority == OAuthCredentialState.shared.currentAuthority,
                                  let index = sessions.firstIndex(where: { $0.id == update.id }),
                                  update.supersedes(sessions[index]) else { return }
                            sessions[index] = update
                        }
                    ) { selected = $0.id }
                }
                if matches.isEmpty {
                    Section {
                        if search.isEmpty {
                            GaiaListEmptyState(title: "No sessions yet", icon: "chevron.left.forwardslash.chevron.right",
                                               description: "Coding tasks you can access will appear here.")
                        } else {
                            GaiaListEmptyState(title: "No matching sessions", icon: "magnifyingglass",
                                               description: "Try another task, repository or branch.")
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
        .listStyle(.insetGrouped)
        .scrollDismissesKeyboard(.interactively)
        .gaiaReadableListContent()
        .navigationTitle("Code")
        .gaiaLibraryTitleDisplayMode()
        .toolbar {
            if catalog?.canPair == true {
                Button("Pair app") { pairing = true }
                    .accessibilityLabel("Pair GAIA Code")
                    .accessibilityHint("Shows the API address and lets you create a one-time code")
            }
        }
        .sheet(isPresented: $pairing) {
            PairCodeDevice(api: api, address: pairingAddress, authority: authority)
        }
        .onChange(of: catalog?.canPair) { if catalog?.canPair != true { pairing = false } }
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
                        sessions.removeAll { $0.id == result.id }
                        sessions.insert(result, at: 0)
                        selected = result.id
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
