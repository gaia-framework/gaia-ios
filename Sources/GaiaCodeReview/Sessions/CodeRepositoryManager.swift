import GaiaSDK
import SwiftUI

extension EnvironmentValues {
    @Entry var codeRepositoryUpdates: (@MainActor (CodeCapabilities) -> Void)?
    @Entry var githubIntegration: (@MainActor () -> AnyView)?
}

extension View {
    /// Assistant hosts can use their existing signed-in integration instead of a web link.
    public func codeGitHubSettings<Settings: View>(@ViewBuilder _ content: @escaping @MainActor () -> Settings) -> some View {
        environment(\.githubIntegration, { AnyView(content()) })
    }

    /// Refresh the host's repository picker and invalidate removed grants, including in open sheets.
    public func onCodeRepositoriesChanged(_ update: @escaping @MainActor (CodeCapabilities) -> Void) -> some View {
        environment(\.codeRepositoryUpdates, update)
    }
}

struct CodeGitHubConnection: View {
    let url: URL
    var connected = true
    var onReturn: (() -> Void)?
    @Environment(\.githubIntegration) private var integration
    @State private var showing = false

    var body: some View {
        let title = connected ? "Manage GitHub connection" : "Connect GitHub"
        if let integration {
            Button(title, systemImage: "link") { showing = true }
                .sheet(isPresented: $showing, onDismiss: onReturn) { integration() }
        } else {
            Link(destination: url) { Label(title, systemImage: "arrow.up.right.square") }
        }
    }
}

public struct CodeRepositoryButton: View {
    let api: CodeSessionsClient
    let catalog: CodeCapabilities
    let choose: ((String) -> Void)?
    @State private var presented = false

    public init(api: CodeSessionsClient, catalog: CodeCapabilities, choose: ((String) -> Void)? = nil) {
        self.api = api
        self.catalog = catalog
        self.choose = choose
    }

    public var body: some View {
        if catalog.canManageRepositories {
            Button {
                presented = true
            } label: {
                Label(choose == nil ? "GitHub repositories" : "Add or manage GitHub repositories",
                      systemImage: choose == nil ? "shippingbox" : "plus.circle")
            }
            .accessibilityIdentifier("code.repositories")
            .sheet(isPresented: $presented) {
                CodeRepositoryManager(api: api, catalog: catalog, choose: choose)
            }
        }
    }
}

private struct CodeRepositoryManager: View {
    typealias Repository = CodeGitHubRepositories.Repository
    let api: CodeSessionsClient
    let catalog: CodeCapabilities
    let choose: ((String) -> Void)?

    private struct Search: Equatable {
        var term = ""
        var page = 1
        var refresh = UUID()
    }

    @Environment(\.dismiss) private var dismiss
    @Environment(\.codeRepositoryUpdates) private var update
    @Environment(\.scenePhase) private var phase
    @Environment(\.dynamicTypeSize) private var typeSize
    @State private var query = Search()
    @State private var source: CodeGitHubRepositories?
    @State private var loading = true
    @State private var pending: RepositoryChange?
    @State private var writing = false
    @State private var issue: String?
    @State private var notice: String?
    @State private var requiresCatalogRefresh = false

    var body: some View {
        NavigationStack {
            List {
                if let issue {
                    Section {
                        Label(issue, systemImage: "exclamationmark.triangle")
                        Button("Reload repositories") { reload() }
                    }
                }
                if let source {
                    importedRepositories(source)
                    if source.connected { availableRepositories(source) }
                }
                if loading { ProgressView("Loading repositories…") }
                Section {
                    #if os(macOS)
                    if issue == nil {
                        reloadButton.keyboardShortcut("r", modifiers: .command)
                    }
                    #endif
                    if let url = api.githubSettingsURL {
                        CodeGitHubConnection(url: url, connected: source?.connected != false, onReturn: reload)
                        .accessibilityIdentifier("code.repositories.connection")
                    }
                }
            }
            .disabled(writing)
            .privacySensitive()
            .navigationTitle("GitHub repositories")
            #if os(iOS)
                .navigationBarTitleDisplayMode(.inline)
            #else
                .listStyle(.inset)
                .frame(minWidth: 490, idealWidth: 560, minHeight: 430, idealHeight: 560)
            #endif
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button("Done") { dismiss() }.disabled(writing)
                        .accessibilityIdentifier("code.repositories.done")
                }
                #if os(iOS)
                ToolbarItem(placement: .navigation) {
                    reloadButton.labelStyle(.iconOnly)
                }
                #endif
            }
            .overlay {
                if writing {
                    ProgressView("Updating repositories…").padding()
                        .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 12))
                }
            }
            .interactiveDismissDisabled(writing)
            .task(id: query) { await load(query) }
            .onChange(of: phase) {
                if phase == .active && !writing && pending == nil { reload() }
            }
            .alert(item: $pending) { change in
                let confirm = Text(change.label)
                let apply: () -> Void = { Task { await perform(change) } }
                let action: Alert.Button = change.action == .remove
                    ? .destructive(confirm, action: apply)
                    : .default(confirm, action: apply)
                return Alert(title: Text(change.title), message: Text(change.message),
                             primaryButton: action, secondaryButton: .cancel())
            }
        }
    }

    private var reloadButton: some View {
        Button("Reload repositories", systemImage: "arrow.clockwise") { reload() }
            .disabled(loading || writing)
            .accessibilityIdentifier("code.repositories.reload")
    }

    private func importedRepositories(_ source: CodeGitHubRepositories) -> some View {
        Section {
            if let notice { Label(notice, systemImage: "checkmark.circle").font(.callout) }
            if !source.connected {
                Text("Connect GitHub in GAIA Assistant to import or refresh a repository.")
                    .foregroundStyle(.secondary)
            }
            ForEach(source.imported) { entry in
                repositoryRow(entry) {
                    if let choose, let id = entry.targetId, catalog.target(id: id) != nil {
                        Button("Choose") {
                            choose(id)
                            dismiss()
                        }
                        .accessibilityLabel("Choose \(entry.repository)")
                        .accessibilityIdentifier("code.repositories.choose.\(entry.id)")
                        .foregroundStyle(.tint)
                    }
                    Menu("Repository actions", systemImage: "ellipsis.circle") {
                        if source.connected {
                            Button("Refresh", systemImage: "arrow.clockwise") {
                                pending = .init(.refresh, entry)
                            }
                        }
                        Button("Remove", systemImage: "trash", role: .destructive) {
                            pending = .init(.remove, entry)
                        }
                    }
                    .menuIndicator(.hidden).labelStyle(.iconOnly)
                    .accessibilityLabel("Actions for \(entry.repository)")
                    .accessibilityIdentifier("code.repositories.actions.\(entry.id)")
                }
            }
        } header: {
            Text("Managed Docker · \(source.imported.count) of \(source.limit)")
        } footer: {
            if source.connected {
                Text(source.imported.isEmpty
                     ? "Importing copies the repository and its Git branch history to the GAIA server."
                     : "Refresh a repository to update its source for new tasks.")
            }
        }
    }

    private func availableRepositories(_ source: CodeGitHubRepositories) -> some View {
        Section("Available on GitHub") {
            TextField("Search owner or repository", text: $query.term)
                .autocorrectionDisabled()
                #if os(iOS)
                .textInputAutocapitalization(.never)
                #endif
                .accessibilityIdentifier("code.repositories.search")
                .onChange(of: query.term) { query.page = 1 }
            if source.imported.count >= source.limit {
                Text("Import limit reached. Remove a repository to make room.").foregroundStyle(.secondary)
            }
            if !loading && issue == nil {
                if source.available.isEmpty {
                    Text("No matching repositories. Check your GitHub connection for access.")
                        .font(.callout).foregroundStyle(.secondary)
                }
                ForEach(source.available) { entry in
                    repositoryRow(entry) {
                        Button("Import") { pending = .init(.add, entry) }
                            .accessibilityLabel("Import \(entry.repository)")
                            .accessibilityIdentifier("code.repositories.add.\(entry.id)")
                            .foregroundStyle(.tint)
                            .disabled(!source.permits(.add, repository: entry))
                    }
                }
                if source.page > 1 || source.hasMore {
                    HStack {
                        Button("Previous") { query.page -= 1 }.disabled(source.page <= 1)
                        Spacer()
                        Text("Page \(source.page)").foregroundStyle(.secondary)
                        Spacer()
                        Button("Next") { query.page += 1 }
                            .disabled(!source.hasMore || source.page >= CodeGitHubRepositories.maxPage)
                    }
                    .buttonStyle(.borderless)
                }
            }
        }
    }

    private func repositoryRow<Actions: View>(_ entry: Repository, @ViewBuilder actions: () -> Actions) -> some View {
        let info = VStack(alignment: .leading, spacing: 4) {
            Text(verbatim: entry.repository).fontWeight(.medium)
            Label(entry.isPrivate ? "Private · \(entry.branch)" : "Public · \(entry.branch)",
                  systemImage: entry.isPrivate ? "lock" : "globe")
                .font(.caption).foregroundStyle(.secondary)
            if let revision = entry.revision {
                Text(verbatim: String(revision.prefix(10))).font(.caption.monospaced()).foregroundStyle(.secondary)
            }
        }
        return Group {
            if typeSize.isAccessibilitySize {
                VStack(alignment: .leading, spacing: 8) {
                    info
                    HStack(spacing: 16) { actions() }
                }
            } else {
                HStack(spacing: 12) {
                    info.fixedSize(horizontal: false, vertical: true)
                    Spacer(minLength: 0)
                    actions().fixedSize()
                }
            }
        }
        .buttonStyle(.borderless)
        .padding(.vertical, 4)
        .disabled(loading || issue != nil)
    }

    private func reload() {
        guard !writing else { return }
        requiresCatalogRefresh = true
        notice = nil
        query.refresh = UUID()
    }

    private func load(_ request: Search) async {
        guard !writing else { return }
        loading = true
        defer { if request == query { loading = false } }
        guard request.term.utf16.count <= CodeGitHubRepositories.maxSearchLength else {
            issue = "Search with 100 characters or fewer."
            return
        }
        do {
            if !request.term.isEmpty { try await Task.sleep(for: .milliseconds(300)) }
            let active = try await refreshedCatalog()
            let next = try await api.githubRepositories(capabilities: active, search: request.term, page: request.page)
            guard query == request, !Task.isCancelled else { return }
            source = next
            issue = nil
        } catch {
            guard query == request, !Task.isCancelled else { return }
            if request.term.isEmpty { source = nil }
            issue = repositoryProblem(error)
        }
    }

    private func refreshedCatalog() async throws -> CodeCapabilities {
        guard requiresCatalogRefresh else { return catalog }
        let active = try await api.capabilities()
        try Task.checkCancellation()
        guard active.draftScope == catalog.draftScope else { throw NetworkError.invalidResponse }
        update?(active)
        requiresCatalogRefresh = false
        guard active.canManageRepositories else { throw NetworkError.invalidResponse }
        return active
    }

    private func perform(_ change: RepositoryChange) async {
        guard !loading, !writing, let source else { return }
        writing = true
        notice = nil
        issue = nil
        var confirmed = false
        do {
            try await api.manageGitHubRepository(change.action, repository: change.entry, in: source, capabilities: catalog)
            confirmed = true
            requiresCatalogRefresh = true
            let active = try await refreshedCatalog()
            self.source = try await api.githubRepositories(capabilities: active, search: query.term, page: query.page)
            notice = change.success
        } catch {
            self.source = nil
            requiresCatalogRefresh = true
            issue = confirmed ? "The change succeeded. Reload repositories to see the latest list." : repositoryProblem(error)
        }
        writing = false
    }
}
