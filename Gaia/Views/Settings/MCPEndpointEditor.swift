import GaiaSDK
import SwiftUI

struct MCPEndpointDraft {
    let existing: MCPEndpoint?
    var label: String
    var origin: String
    var path = "/"
    var address: String
    var names: String
    var token = ""

    init(existing: MCPEndpoint?, catalog: MCPEndpointCatalog) {
        self.existing = existing
        label = existing?.label ?? ""
        address = existing?.url ?? ""
        names = existing?.tools.joined(separator: ", ") ?? ""
        origin = catalog.origins.first ?? ""
    }

    static func allowed(_ address: String, catalog: MCPEndpointCatalog) -> Bool {
        guard let parts = MCPAddress.https(address), parts.query == nil, let url = parts.url else { return false }
        if catalog.mode == "any-public-https" { return true }
        guard catalog.mode == "approved-origins" else { return false }
        return catalog.origins.contains { origin in
            guard let approved = MCPAddress.https(origin), approved.query == nil,
                  ["", "/"].contains(approved.path), let approvedURL = approved.url else { return false }
            return GaiaServer.sharesHTTPSOrigin(approvedURL, url)
        }
    }

    func input(_ catalog: MCPEndpointCatalog) throws -> MCPEndpointInput {
        let name = label.trimmingCharacters(in: .whitespacesAndNewlines)
        guard (1...60).contains(name.utf16.count) else { throw DeviceFormError("Enter a connection name of 1–60 characters.") }
        let url: String
        if let existing { url = existing.url }
        else if catalog.mode == "approved-origins" {
            guard catalog.origins.contains(origin), path.hasPrefix("/"), !path.hasPrefix("//"),
                  !path.contains("\\"), !path.contains("?"), !path.contains("#") else {
                throw DeviceFormError("Choose an approved origin and enter a path starting with a single slash.")
            }
            url = (origin.hasSuffix("/") ? String(origin.dropLast()) : origin) + path
        } else { url = address.trimmingCharacters(in: .whitespacesAndNewlines) }
        guard Self.allowed(url, catalog: catalog), let encoded = MCPAddress.https(url)?.url?.absoluteString, encoded.utf8.count <= 2048 else {
            throw DeviceFormError("Enter an allowed HTTPS address of up to 2,048 characters without credentials, a query, or a fragment.")
        }
        let tools = names.components(separatedBy: ",").map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
        let ascii = Set("abcdefghijklmnopqrstuvwxyzABCDEFGHIJKLMNOPQRSTUVWXYZ0123456789_.-".utf8)
        guard (1...32).contains(tools.count), tools.allSatisfy({ (1...128).contains($0.utf8.count) && $0.utf8.allSatisfy(ascii.contains) }) else {
            throw DeviceFormError("Enter 1–32 comma-separated tool names. Use letters, numbers, dots, hyphens, or underscores, up to 128 characters per name.")
        }
        guard token.utf8.count <= 8192, token.utf8.allSatisfy({ (33...126).contains($0) }) else {
            throw DeviceFormError("Use a token of up to 8,192 printable ASCII characters without spaces.")
        }
        return MCPEndpointInput(label: name, url: existing?.url ?? encoded, tools: tools, token: token.isEmpty ? nil : token)
    }
}

struct MCPEndpointEditor: View {
    let catalog: MCPEndpointCatalog
    let save: (MCPEndpointInput) async throws -> Void
    @State private var draft: MCPEndpointDraft
    @State private var saving = false
    @State private var error: String?
    @State private var confirmDiscard = false
    @State private var tokenRemoval: MCPEndpointInput?
    @Environment(\.dismiss) private var dismiss

    private var hasChanges: Bool {
        let initial = MCPEndpointDraft(existing: draft.existing, catalog: catalog)
        return draft.label != initial.label || draft.origin != initial.origin || draft.path != initial.path
            || draft.address != initial.address || draft.names != initial.names || !draft.token.isEmpty
    }

    init(existing: MCPEndpoint?, catalog: MCPEndpointCatalog, save: @escaping (MCPEndpointInput) async throws -> Void) {
        self.catalog = catalog
        self.save = save
        _draft = State(initialValue: .init(existing: existing, catalog: catalog))
    }

    var body: some View {
        NavigationStack {
            Form {
                Section("Connection name") {
                    TextField("Name", text: $draft.label).accessibilityLabel("Connection name")
                }
                Section {
                    if let existing = draft.existing {
                        Text(existing.url).textSelection(.enabled)
                    } else if catalog.mode == "approved-origins" {
                        if catalog.origins.count == 1 {
                            LabeledContent("Approved site") { Text(verbatim: draft.origin).textSelection(.enabled) }
                        } else {
                            Picker("Approved site", selection: $draft.origin) {
                                ForEach(catalog.origins, id: \.self) { Text(verbatim: $0).tag($0) }
                            }
                        }
                        TextField("Path, e.g. /api/mcp", text: $draft.path).accessibilityLabel("Endpoint path")
                    } else {
                        TextField("https://example.com/mcp", text: $draft.address).accessibilityLabel("HTTPS endpoint")
                    }
                } header: { Text("Server address") } footer: {
                    if draft.existing != nil { Text("To use another address, add a new server.") }
                    else if catalog.mode == "approved-origins" { Text("Enter the endpoint path on the approved site.") }
                    else if catalog.mode == "any-public-https" { Text("Choose a public HTTPS server you trust with your token and tool arguments.") }
                }
                .keyboardType(.URL).textInputAutocapitalization(.never).autocorrectionDisabled()
                Section {
                    TextField("Tool names", text: $draft.names, axis: .vertical)
                        .accessibilityLabel("Tool names").accessibilityIdentifier("mcp.editor.tools")
                        .lineLimit(2...6).autocorrectionDisabled().textInputAutocapitalization(.never)
                } header: { Text("Enabled tools") } footer: { Text("Enter exact tool names from the server, separated by commas.") }
                Section {
                    SecureField("Bearer token (optional)", text: $draft.token)
                        .autocorrectionDisabled().textInputAutocapitalization(.never)
                } header: { Text("Authentication") } footer: {
                    Text(draft.existing == nil ? "Enter a token if this server requires one." : "Saving replaces the previous token. Leave this blank to remove it.")
                }
            }
            .scrollDismissesKeyboard(.interactively)
            .disabled(saving)
            .navigationTitle(draft.existing == nil ? "Add remote server" : "Edit remote server")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Cancel") {
                        if hasChanges { confirmDiscard = true } else { dismiss() }
                    }
                    .keyboardShortcut(.cancelAction)
                    .disabled(saving)
                    .confirmationDialog("Discard your changes?", isPresented: $confirmDiscard, titleVisibility: .visible) {
                        Button("Discard changes", role: .destructive) { dismiss() }
                        Button(dismissing: "Keep editing", role: .cancel)
                    }
                }
                ToolbarItem(placement: .confirmationAction) {
                    if saving { ProgressView().accessibilityLabel("Saving server") }
                    else {
                        Button("Save") { submit() }
                            .keyboardShortcut("s", modifiers: .command)
                            .disabled(draft.label.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                    }
                }
            }
        }
        .interactiveDismissDisabled(saving || hasChanges)
        .alert("Save without a token?", isPresented: Binding(
            get: { tokenRemoval != nil }, set: { if !$0 { tokenRemoval = nil } }
        ), presenting: tokenRemoval) { input in
            Button("Save without token", role: .destructive) { persist(input) }
            Button(dismissing: "Keep editing", role: .cancel)
        } message: { _ in
            Text("This removes any saved token for this server. If it requires authentication, enter a token before saving.")
        }
        .alert("Couldn’t save remote server", isPresented: Binding(get: { error != nil }, set: { if !$0 { error = nil } })) {
            Button("OK") { error = nil }
        } message: { Text(error ?? "") }
    }

    private func submit() {
        guard !saving else { return }
        do {
            let input = try draft.input(catalog)
            if draft.existing != nil && input.token == nil {
                tokenRemoval = input
            } else {
                persist(input)
            }
        } catch { self.error = error.localizedDescription }
    }

    private func persist(_ input: MCPEndpointInput) {
        guard !saving else { return }
        saving = true
        error = nil
        Task { @MainActor in
            defer { saving = false }
            do { try await save(input); draft.token = ""; dismiss() }
            catch { self.error = "Your changes are still here. Check the server’s settings and try again." }
        }
    }
}
