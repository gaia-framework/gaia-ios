import GaiaSDK
import GaiaCodeReview
import SwiftUI

/// A manager for remote sessions. The assistant never opens a terminal or a local checkout.
struct CodeSessionsView: View {
    let api: CodeSessionsClient
    let authority: UUID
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
                    Text(failure)
                    Button("Try again") { Task { await refresh() } }
                }
            }
            if let catalog, catalog.canCreate, !catalog.targets.isEmpty {
                Button { creating = true } label: {
                    Label("New session", systemImage: "plus.circle.fill")
                }
                .accessibilityIdentifier("code.create")
            }
            if let catalog {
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
            if !visible.isEmpty || catalog?.projects == true {
                SessionOrganizer(api: api, items: visible, projects: catalog?.projects == true, archive: catalog?.archive == true,
                                 refreshID: generation) { selected = $0.id }
                if visible.isEmpty && !search.isEmpty { ContentUnavailableView.search(text: search) }
            } else if catalog != nil {
                if search.isEmpty {
                    ContentUnavailableView("No sessions yet", systemImage: "chevron.left.forwardslash.chevron.right",
                        description: Text("Coding tasks you can access will appear here."))
                } else { ContentUnavailableView.search(text: search) }
            } else if failure == nil {
                ProgressView("Loading sessions…")
            }
            OlderSessions(api: api, items: $sessions, cursor: $nextPage).id(generation)
        }
        .navigationTitle("Code preview")
        .toolbar {
            if catalog?.canPair == true {
                Button("Pair GAIA Code", systemImage: "link.badge.plus") { pairing = true }
            }
        }
        .sheet(isPresented: $pairing) { PairCodeDevice(api: api, authority: authority) }
        .searchable(text: $search, prompt: "Task, repository or branch")
        .gaiaReadableListContent()
        .refreshable { await refresh() }
        .task(id: phase) { if phase == .active { await refresh() } }
        .sheet(isPresented: $creating) {
            if let catalog {
                CodePrompt(api: api, targets: catalog.targets, item: nil, model: catalog.model,
                           models: catalog.selectableModels,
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
                CodeReviewView(api: api, id: id, catalog: catalog, isCurrent: { authority == OAuthCredentialState.shared.currentAuthority }) { update in
                    guard let update, authority == OAuthCredentialState.shared.currentAuthority else { return }
                    if let index = sessions.firstIndex(where: { $0.id == update.id }) {
                        if update.supersedes(sessions[index]) { sessions[index] = update }
                    } else { sessions.insert(update, at: 0) }
                }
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

private struct PairCodeDevice: View {
    let api: CodeSessionsClient
    let authority: UUID
    @Environment(\.dismiss) private var dismiss
    @Environment(\.scenePhase) private var phase
    @State private var result: CodePairing?
    @State private var busy = false
    @State private var failure = false

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    Text("Use this code only in a trusted GAIA Code app connected to the same server. Pairing grants access to your coding sessions and permitted repository actions.")
                    if let result, let expiration = result.expiration, phase == .active,
                       authority == OAuthCredentialState.shared.currentAuthority {
                        Text(verbatim: result.code).font(.title.monospaced()).textSelection(.enabled).privacySensitive()
                        Text("Expires \(expiration, style: .relative) from now").font(.footnote).foregroundStyle(.secondary)
                            .task(id: result.expiresAt) {
                                try? await Task.sleep(for: .seconds(max(0, expiration.timeIntervalSinceNow)))
                                guard !Task.isCancelled, self.result?.code == result.code else { return }
                                self.result = nil
                            }
                    } else if busy { ProgressView("Creating a code…") }
                    else {
                        if failure { Text("Couldn’t create a code. Check your connection and access.") }
                        Button("Create pairing code") {
                            Task {
                                guard !busy, authority == OAuthCredentialState.shared.currentAuthority else { return }
                                busy = true
                                defer { busy = false }
                                let issued = try? await api.issuePairing()
                                guard phase == .active, authority == OAuthCredentialState.shared.currentAuthority else { return }
                                if let issued, let expiration = issued.expiration, expiration > Date() {
                                    result = issued
                                    failure = false
                                } else { failure = true }
                            }
                        }
                    }
                }
            }
            .navigationTitle("Pair GAIA Code")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar { Button("Done") { dismiss() } }
            .onChange(of: phase) { if phase != .active { result = nil } }
        }
        .presentationDetents([.medium, .large])
    }
}
