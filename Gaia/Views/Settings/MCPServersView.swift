import AuthenticationServices
import GaiaSDK
import SwiftUI

@MainActor
final class MCPServersModel: ObservableObject {
    struct Snapshot {
        let accounts: [MCPAccount]
        let endpoints: MCPEndpointCatalog
    }

    @Published private(set) var snapshot: Snapshot?
    @Published private(set) var isWriting = false
    @Published private(set) var readFailed = false
    private let client: MCPClient
    private let sessionIsCurrent: () -> Bool
    private var revision = 0
    private var ended = false

    convenience init(api: APIClient) {
        let profile = ServerProfile.current
        let authority = api.authorizationGeneration
        self.init(client: api.mcp) { profile == ServerProfile.current && authority == api.authorizationGeneration }
    }

    init(client: MCPClient, sessionIsCurrent: @escaping () -> Bool) {
        self.client = client
        self.sessionIsCurrent = sessionIsCurrent
    }

    var current: Bool { !ended && sessionIsCurrent() }

    func invalidate() {
        ended = true
        revision += 1
        snapshot = nil
    }

    func refresh() async {
        guard current, !isWriting else { return }
        await reload()
    }

    private func reload() async {
        revision += 1
        let requested = revision
        readFailed = false
        do {
            async let accounts = client.accounts()
            async let catalog = client.endpoints()
            let result = try await Snapshot(accounts: accounts, endpoints: catalog)
            guard current, requested == revision else { return }
            snapshot = result
        } catch {
            guard current, requested == revision else { return }
            snapshot = nil
            readFailed = true
        }
    }

    func change(_ operation: (MCPClient) async throws -> Void) async throws {
        guard current, snapshot != nil, !isWriting else { throw CancellationError() }
        revision += 1
        isWriting = true
        defer { isWriting = false }
        do { try await operation(client) }
        catch {
            // A lost response can follow a successful write. Read before allowing a retry.
            if current { await reload() }
            throw error
        }
        guard current else { throw CancellationError() }
        await reload()
    }
}

struct MCPServersView: View {
    private struct Editor: Identifiable {
        let id = UUID()
        let endpoint: MCPEndpoint?
        let catalog: MCPEndpointCatalog
    }

    private enum Removal {
        case endpoint(MCPEndpoint)
        case account(MCPAccount)

        var title: String {
            switch self {
            case .endpoint(let endpoint): "Remove “\(endpoint.label)”?"
            case .account(let account): "Disconnect \(account.id)?"
            }
        }

        var explanation: String {
            switch self {
            case .endpoint: "GAIA will remove this server and its saved token from your account on all devices."
            case .account: "GAIA will lose access to this account’s tools on all your devices. You can reconnect later."
            }
        }

        var action: String {
            switch self { case .endpoint: "Remove"; case .account: "Disconnect" }
        }
    }

    let services: ServiceBundle
    @StateObject private var model: MCPServersModel
    @State private var editor: Editor?
    @State private var removal: Removal?
    @State private var showRemoval = false
    @State private var message: String?
    @State private var anchor: ASPresentationAnchor?
    @State private var connection: Task<Void, Never>?
    @Environment(\.dismiss) private var dismiss

    init(services: ServiceBundle) {
        self.services = services
        _model = StateObject(wrappedValue: MCPServersModel(api: services.integrationService.apiClient))
    }

    var body: some View {
        List {
            if let data = model.snapshot {
                Section {
                    if data.accounts.isEmpty { Text("No accounts are available from this GAIA server.").foregroundStyle(.secondary) }
                    ForEach(data.accounts) { account in
                        ViewThatFits(in: .horizontal) {
                            HStack { accountLabel(account); Spacer(); accountButton(account) }
                            VStack(alignment: .leading, spacing: 8) { accountLabel(account); accountButton(account) }
                        }
                    }
                } header: { Text("Available accounts") } footer: {
                    if !data.accounts.isEmpty { Text("Connect an account to use its tools in GAIA.") }
                }
                Section {
                    ForEach(data.endpoints.servers) { endpoint in
                        endpointRow(endpoint, catalog: data.endpoints)
                    }
                    if data.endpoints.servers.isEmpty { Text("No saved servers.").foregroundStyle(.secondary) }
                    if data.endpoints.canAdd {
                        Button { editor = Editor(endpoint: nil, catalog: data.endpoints) } label: {
                            Label("Add remote server", systemImage: "plus")
                        }
                    }
                } header: { Text("Your remote servers") } footer: {
                    if !data.endpoints.canAdd { Text("Your GAIA server currently doesn’t allow adding remote servers.") }
                }
            } else if model.readFailed {
                ContentUnavailableView {
                    Label("Couldn’t load MCP servers", systemImage: "exclamationmark.circle")
                } actions: { Button("Try again") { Task { await model.refresh() } } }
            } else {
                HStack { ProgressView(); Text("Loading servers…").foregroundStyle(.secondary) }
            }
        }
        .disabled(model.isWriting)
        .toolbar {
            if model.isWriting {
                ToolbarItem(placement: .topBarTrailing) {
                    ProgressView().accessibilityLabel("Updating servers")
                }
            }
        }
        .gaiaReadableListContent()
        .navigationTitle("MCP servers")
        .gaiaLibraryTitleDisplayMode()
        .background(PresentationAnchorReader { anchor = $0 }.frame(width: 0, height: 0))
        .refreshable { await model.refresh() }
        .task { await model.refresh() }
        .onReceive(NotificationCenter.default.publisher(for: .gaiaSessionEnding)) { _ in endSession() }
        .onReceive(NotificationCenter.default.publisher(for: .gaiaAuthorizationChanged)) { _ in
            if !model.current { endSession() }
        }
        .onDisappear { connection?.cancel() }
        .sheet(item: $editor) { selection in
            MCPEndpointEditor(existing: selection.endpoint, catalog: selection.catalog) { input in
                if model.snapshot == nil { await model.refresh() }
                guard let latest = model.snapshot?.endpoints,
                      MCPEndpointDraft.allowed(input.url, catalog: latest),
                      selection.endpoint.map({ item in latest.servers.contains { $0.id == item.id } }) ?? true else {
                    throw NetworkError.invalidResponse
                }
                try await model.change { _ = try await $0.save(input) }
            }
        }
        .alert(removal?.title ?? "Confirm change", isPresented: $showRemoval, presenting: removal) { item in
            Button(item.action, role: .destructive) { remove(item) }
            Button(dismissing: "Cancel", role: .cancel)
        } message: { item in Text(item.explanation) }
        .alert("Connection update", isPresented: Binding(get: { message != nil }, set: { if !$0 { message = nil } })) {
            Button("OK") { message = nil }
        } message: { Text(message ?? "") }
    }

    private func accountLabel(_ account: MCPAccount) -> some View {
        VStack(alignment: .leading) {
            Text(account.id).font(.headline)
            Text(account.connected ? "Connected" : "Not connected").font(.subheadline).foregroundStyle(.secondary)
        }.accessibilityElement(children: .combine)
    }

    @ViewBuilder private func accountButton(_ account: MCPAccount) -> some View {
        if account.connected {
            Button("Disconnect", role: .destructive) { confirm(.account(account)) }
                .buttonStyle(.borderless).accessibilityLabel("Disconnect \(account.id)")
        } else {
            Button("Connect") { connect(account) }
                .buttonStyle(.bordered).disabled(anchor == nil)
                .accessibilityLabel("Connect \(account.id)")
        }
    }

    private func endpointRow(_ endpoint: MCPEndpoint, catalog: MCPEndpointCatalog) -> some View {
        HStack(alignment: .top) {
            VStack(alignment: .leading, spacing: 4) {
                VStack(alignment: .leading, spacing: 4) {
                    Text(verbatim: endpoint.label).font(.headline)
                    Text(verbatim: endpoint.url).font(.subheadline).foregroundStyle(.secondary)
                }
                .accessibilityElement(children: .combine)
                if endpoint.tools.count > 1 {
                    DisclosureGroup("\(endpoint.tools.count) enabled tools") {
                        VStack(alignment: .leading, spacing: 6) {
                            ForEach(Array(endpoint.tools.enumerated()), id: \.offset) { _, name in
                                Text(verbatim: name)
                            }
                        }
                        .frame(maxWidth: .infinity, alignment: .leading)
                    }
                    .font(.subheadline)
                } else if let tool = endpoint.tools.first {
                    Text("Tool: \(tool)").font(.footnote).foregroundStyle(.secondary)
                }
            }
            Spacer()
            Menu {
                if MCPEndpointDraft.allowed(endpoint.url, catalog: catalog) {
                    Button("Edit", systemImage: "pencil") { editor = Editor(endpoint: endpoint, catalog: catalog) }
                }
                Button("Remove", systemImage: "trash", role: .destructive) { confirm(.endpoint(endpoint)) }
            } label: { Image(systemName: "ellipsis.circle").frame(minWidth: 44, minHeight: 44) }
            .accessibilityLabel("Options for \(endpoint.label)")
        }
    }

    private func confirm(_ item: Removal) {
        removal = item
        showRemoval = true
    }

    private func remove(_ item: Removal) {
        Task {
            do {
                try await model.change { client in
                    switch item {
                    case .account(let account): try await client.disconnect(id: account.id)
                    case .endpoint(let endpoint): try await client.remove(id: endpoint.id)
                    }
                }
            } catch {
                if model.current { message = "Couldn’t confirm the change. Check the current connection status and try again." }
            }
        }
    }

    private func connect(_ account: MCPAccount) {
        guard let anchor, connection == nil else { return }
        connection = Task {
            defer { connection = nil }
            do {
                try await model.change { _ in try await services.authService.connectMCP(id: account.id, presentationAnchor: anchor) }
            } catch ASWebAuthenticationSessionError.canceledLogin { /* Keep the account disconnected. */ }
            catch {
                if model.current && !Task.isCancelled {
                    message = (error as? MCPConsentError)?.localizedDescription ?? "Couldn’t connect this account. Try again."
                }
            }
        }
    }

    private func endSession() {
        model.invalidate()
        connection?.cancel()
        editor = nil
        showRemoval = false
        message = nil
        dismiss()
    }
}
