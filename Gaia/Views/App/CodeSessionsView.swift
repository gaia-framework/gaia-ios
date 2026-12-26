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

/// A response from a dismissed or backgrounded request must never reveal a code.
struct AssistantPairingState {
    enum Notice { case expired, hidden, failed }
    private(set) var request: UUID?
    private(set) var result: CodePairing?
    private(set) var notice: Notice?

    mutating func begin() {
        guard request == nil, result == nil else { return }
        notice = nil
        request = UUID()
    }

    mutating func finish(_ issued: CodePairing?, for id: UUID, now: Date = .now) {
        guard request == id else { return }
        request = nil
        guard let issued, let expiration = issued.expiration, expiration > now,
              !issued.code.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            notice = .failed
            return
        }
        result = issued
    }

    mutating func hide() {
        guard request != nil || result != nil else { return }
        request = nil
        result = nil
        notice = .hidden
    }

    mutating func expire(at expiration: Date) {
        guard result?.expiration == expiration else { return }
        result = nil
        notice = .expired
    }
}

private struct PairCodeDevice: View {
    let api: CodeSessionsClient
    let address: String?
    let authority: UUID
    @Environment(\.dismiss) private var dismiss
    @Environment(\.scenePhase) private var phase
    @Environment(\.dynamicTypeSize) private var typeSize
    @State private var pairing = AssistantPairingState()
    @State private var copied: CopyTarget?

    private enum CopyTarget { case address, code }

    private var isCurrent: Bool {
        phase == .active && authority == OAuthCredentialState.shared.currentAuthority
    }

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    VStack(spacing: 12) {
                        if !typeSize.isAccessibilitySize {
                            Image(systemName: "laptopcomputer.and.iphone")
                                .font(.largeTitle)
                                .foregroundStyle(.tint)
                                .accessibilityHidden(true)
                        }
                        Text("In GAIA Code, choose **Pair with GAIA** and enter both values below.")
                            .multilineTextAlignment(.center)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                    .frame(maxWidth: .infinity)
                    .listRowBackground(Color.clear)
                    .listRowInsets(EdgeInsets(top: 4, leading: 8, bottom: 0, trailing: 8))
                }
                if let address {
                    Section("API address") {
                        HStack(spacing: 12) {
                            // Allow character wrapping without adding visible hyphens to a hostname.
                            Text(verbatim: address.map(String.init).joined(separator: "\u{200B}"))
                                .accessibilityLabel(Text(verbatim: address))
                                .environment(\.layoutDirection, .leftToRight)
                                .font(.callout.monospaced())
                                .fixedSize(horizontal: false, vertical: true)
                                .privacySensitive()
                            Spacer(minLength: 0)
                            Button {
                                copy(address, target: .address, until: .now.addingTimeInterval(300))
                            } label: {
                                Image(systemName: copied == .address ? "checkmark" : "doc.on.doc")
                                    .frame(minWidth: 44, minHeight: 44)
                                    .contentShape(Rectangle())
                            }
                            .buttonStyle(.borderless)
                            .accessibilityLabel(copied == .address ? "Address copied" : "Copy API address")
                        }
                    }
                    Section {
                        if isCurrent, let result = pairing.result, let expires = result.expiration, expires > .now {
                            issued(result, expires: expires)
                        } else if pairing.request != nil {
                            ProgressView("Creating a code…")
                                .frame(maxWidth: .infinity, minHeight: 52)
                        } else {
                            issueControls
                        }
                    } header: {
                        Text("One-time code")
                    } footer: {
                        Text("Only pair a device you trust. It will have access to your coding sessions and permitted repository actions.")
                    }
                } else {
                    Section {
                        Label("This server needs an HTTPS API address ending in /api/v1 to pair with GAIA Code.",
                              systemImage: "exclamationmark.triangle")
                    }
                }
            }
            .navigationTitle("Pair GAIA Code")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) { Button("Done") { dismiss() } }
            }
        }
        .presentationSizing(.form)
        .onChange(of: phase) {
            if phase != .active {
                pairing.hide()
                copied = nil
            }
        }
        .task(id: pairing.request) {
            guard let id = pairing.request, isCurrent else { return }
            let issued = try? await api.issuePairing()
            guard !Task.isCancelled, isCurrent else { return }
            pairing.finish(issued, for: id)
        }
        .task(id: pairing.result?.expiresAt) {
            guard let expiration = pairing.result?.expiration else { return }
            do { try await Task.sleep(for: .seconds(max(0, expiration.timeIntervalSinceNow))) }
            catch { return }
            pairing.expire(at: expiration)
            copied = nil
        }
        .task(id: copied) {
            guard copied != nil else { return }
            do { try await Task.sleep(for: .seconds(2)) } catch { return }
            copied = nil
        }
    }

    private var issueControls: some View {
        VStack(spacing: 12) {
            switch pairing.notice {
            case .failed:
                Label("Couldn’t create a code. Check your connection and pairing access, then try again.",
                      systemImage: "exclamationmark.triangle")
            case .expired:
                Label("This code expired. Create a new one to pair.", systemImage: "clock.badge.exclamationmark")
            case .hidden:
                Label("Code hidden for privacy. Create a new one to continue.", systemImage: "lock")
            case nil: EmptyView()
            }
            Button {
                guard isCurrent else { return }
                pairing.begin()
            } label: {
                Text(pairing.notice == .failed ? "Try again" : "Create pairing code")
                    .fontWeight(.semibold)
                    .multilineTextAlignment(.center)
                    .frame(maxWidth: .infinity)
            }
            .buttonStyle(.borderedProminent)
            .controlSize(.large)
            .disabled(!isCurrent)
        }
        .fixedSize(horizontal: false, vertical: true)
        .padding(.vertical, 4)
    }

    private func issued(_ pairing: CodePairing, expires: Date) -> some View {
        VStack(spacing: 14) {
            Text(verbatim: pairing.code)
                .environment(\.layoutDirection, .leftToRight)
                .font(.title.monospaced().weight(.semibold))
                .multilineTextAlignment(.center)
                .fixedSize(horizontal: false, vertical: true)
                .privacySensitive()
            HStack(spacing: 5) {
                Image(systemName: "timer").accessibilityHidden(true)
                Text("Expires in \(expires, style: .timer)").monospacedDigit()
            }
            .font(.subheadline)
            .foregroundStyle(.secondary)
            Button {
                copy(pairing.code, target: .code, until: expires)
            } label: {
                Label(copied == .code ? "Copied" : "Copy code",
                      systemImage: copied == .code ? "checkmark" : "doc.on.doc")
                    .frame(maxWidth: .infinity)
            }
            .buttonStyle(.bordered)
            .controlSize(.large)
        }
        .padding(.vertical, 8)
        .frame(maxWidth: .infinity)
    }

    private func copy(_ value: String, target: CopyTarget, until expiration: Date) {
        guard isCurrent, expiration > .now else { return }
        UIPasteboard.general.setItems([[UIPasteboard.typeAutomatic: value]],
                                     options: [.localOnly: true, .expirationDate: expiration])
        copied = target
    }
}
