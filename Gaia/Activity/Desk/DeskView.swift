import GaiaSDK
import SwiftUI

struct DeskSelection: Identifiable {
    let id: String?
    init(id: String? = nil) { self.id = id }
}

struct DeskSheet: View {
    let service: IntegrationService
    let selection: DeskSelection
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        NavigationStack {
            DeskView(client: service.apiClient, initial: selection.id)
                .toolbar { ToolbarItem(placement: .cancellationAction) { Button("Close") { dismiss() } } }
        }
    }
}

struct DeskEditorRoute: Identifiable {
    let id = UUID()
    let input: DeskInput
}

struct DeskView: View {
    @StateObject private var model: DeskModel
    @Environment(\.scenePhase) private var phase
    @Environment(\.dismiss) private var dismiss
    @State private var editor: DeskEditorRoute?
    @Environment(\.dynamicTypeSize) private var typeSize
    @State private var choosing = false
    @State private var nextEditor: DeskEditorRoute?
    @State private var selected: String?
    @State private var initial: String?
    @State private var page: Page = .reviews
    @State private var query = ""

    private enum Page: String, CaseIterable {
        case reviews = "Reviews", people = "People", history = "History"
    }

    init(client: GaiaClient, initial: String? = nil) {
        _model = StateObject(wrappedValue: DeskModel(client: client))
        _initial = State(initialValue: initial)
    }

    var body: some View {
        content
            .navigationTitle("Desk")
            .navigationBarTitleDisplayMode(.inline)
            .privacySensitive()
            .opacity(phase == .active ? 1 : 0)
            .navigationDestination(isPresented: Binding(
                get: { selected != nil }, set: { if !$0 { selected = nil } }
            )) {
                if let selected {
                    DeskReview(model: model, itemID: selected) { replacement in
                        self.selected = replacement
                    }
                }
            }
            .sheet(isPresented: $choosing, onDismiss: {
                editor = nextEditor
                nextEditor = nil
            }) {
                NavigationStack {
                    List { creationActions }
                        .navigationTitle("New in Desk")
                        .navigationBarTitleDisplayMode(.inline)
                        .toolbar {
                            ToolbarItem(placement: .cancellationAction) {
                                Button("Cancel") { choosing = false }
                            }
                        }
                }
            }
            .sheet(item: $editor) { route in
                DeskEditor(model: model, input: route.input) { item in
                    editor = nil
                    selected = item.id
                    Task { await model.load() }
                }
            }
            .task(id: phase) {
                guard phase == .active else { return }
                if let initial {
                    selected = initial
                    self.initial = nil
                } else {
                    await model.load()
                }
            }
            .onReceive(NotificationCenter.default.publisher(for: .gaiaSessionEnding)) { _ in close() }
            .onReceive(NotificationCenter.default.publisher(for: .gaiaAuthorizationChanged)) { _ in
                if !model.current { close() }
            }
    }

    @ViewBuilder private var content: some View {
        if !model.current {
            Color.clear
        } else if let snapshot = model.snapshot {
            List {
                Section {
                    Picker("View", selection: $page) {
                        ForEach(Page.allCases, id: \.self) { Text($0.rawValue).tag($0) }
                    }
                    .pickerStyle(.segmented)
                    .listRowInsets(EdgeInsets())
                    .listRowBackground(Color.clear)
                }
                if page == .reviews && query.isEmpty {
                    Section {
                        NavigationLink {
                            DeskFollowUps(model: model)
                        } label: {
                            Label("Mail follow-ups", systemImage: "envelope.badge")
                        }
                        .accessibilityIdentifier("desk.followups")
                        NavigationLink {
                            DeskMailBriefings(model: model)
                        } label: {
                            Label("Inbox briefings", systemImage: "tray")
                        }
                        .accessibilityIdentifier("desk.briefings")
                    }
                }
                if model.loading {
                    ProgressView("Checking connected accounts…")
                } else if model.partial {
                    Label("Some account details are unavailable. Pull to refresh.", systemImage: "exclamationmark.circle")
                        .font(.footnote).foregroundStyle(.secondary)
                }
                if page == .people {
                    people(snapshot.contacts)
                } else {
                    reviews(snapshot.items)
                }
            }
            .searchable(text: $query, prompt: page == .people ? "Find saved people" : "Filter by title")
            .onChange(of: page) { query = "" }
            .toolbar { ToolbarItem(placement: .primaryAction) { createMenu } }
            .refreshable { await model.load() }
        } else if let error = model.error {
            ContentUnavailableView {
                Label("Desk unavailable", systemImage: "tray")
            } description: {
                Text(error)
            } actions: {
                Button("Try again") { Task { await model.load() } }
            }
        } else {
            ProgressView("Loading Desk…")
        }
    }

    @ViewBuilder private var createMenu: some View {
        if typeSize.isAccessibilitySize {
            Button("New in Desk", systemImage: "plus") { choosing = true }
                .accessibilityIdentifier("desk.new")
        } else {
            Menu {
                creationActions
            } label: {
                Label("New in Desk", systemImage: "plus")
            }
            .accessibilityIdentifier("desk.new")
        }
    }

    @ViewBuilder private var creationActions: some View {
        Section("People and mail") {
            action(.contact)
            action(.draft)
            action(.send)
            action(.summary)
            action(.organize)
        }
        Section("Files") {
            action(.document)
            action(.folder)
            action(.compare)
            action(.edit)
            action(.copy)
            action(.move)
            action(.rename)
        }
    }

    private func action(_ kind: DeskKind) -> some View {
        Button(kind.title, systemImage: kind.symbol) {
            let route = DeskEditorRoute(input: DeskInput(kind: kind, provider: .local, title: kind == .compare ? kind.title : ""))
            if choosing {
                nextEditor = route
                choosing = false
            } else {
                editor = route
            }
        }
    }

    private func reviews(_ all: [DeskItem]) -> some View {
        let rows = all.filter { row in
            let needsAttention = ["pending", "dispatching", "unknown"].contains(row.status)
            return needsAttention == (page == .reviews) && (query.isEmpty || row.input.title.localizedCaseInsensitiveContains(query))
        }
        return Section {
            if rows.isEmpty {
                VStack(spacing: 12) {
                    Image(systemName: query.isEmpty ? "tray" : "magnifyingglass")
                        .font(.largeTitle)
                        .foregroundStyle(.secondary)
                        .accessibilityHidden(true)
                    Text(query.isEmpty ? (page == .reviews ? "Nothing to review" : "No past actions") : "No matches")
                        .font(.headline)
                    if query.isEmpty {
                        Text("Use + for contacts, mail and documents. You can also ask GAIA to prepare a private draft in chat.")
                            .font(.subheadline)
                            .foregroundStyle(.secondary)
                        Button("New email draft", systemImage: "square.and.pencil") {
                            editor = DeskEditorRoute(input: DeskInput(kind: .draft, provider: .local, title: ""))
                        }
                        .labelStyle(.titleAndIcon)
                        .buttonStyle(.bordered)
                    } else {
                        Button("Clear filter") { query = "" }
                    }
                }
                .multilineTextAlignment(.center)
                .frame(maxWidth: .infinity)
                .padding(.vertical, 20)
            }
            ForEach(rows) { item in
                Button { selected = item.id } label: {
                    HStack(spacing: 12) {
                        Image(systemName: item.input.kind.symbol)
                            .frame(width: 26)
                            .foregroundStyle(Color.accentColor)
                            .accessibilityHidden(true)
                        VStack(alignment: .leading, spacing: 4) {
                            Text(verbatim: item.input.title).font(.headline).foregroundStyle(.primary)
                            Text("\(item.input.kind.title) · \(item.stateLabel)")
                                .font(.subheadline).foregroundStyle(.secondary)
                            Text(verbatim: item.savedDate).font(.caption).foregroundStyle(.secondary)
                            if let account = model.account(for: item.input) {
                                Text(verbatim: account.name).font(.caption).foregroundStyle(.secondary)
                            }
                        }
                        .frame(maxWidth: .infinity, alignment: .leading)
                        Image(systemName: "chevron.right")
                            .font(.footnote.weight(.semibold)).foregroundStyle(.tertiary)
                            .accessibilityHidden(true)
                    }
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityIdentifier("desk.open")
            }
        } footer: {
            Text("Private drafts stay in GAIA. Sending and saving to a connected account require separate reviews.")
        }
    }

    @ViewBuilder private func people(_ contacts: [DeskEntry]) -> some View {
        Section {
            Button("New contact", systemImage: "person.badge.plus") {
                editor = DeskEditorRoute(input: DeskInput(kind: .contact, provider: .local, title: ""))
            }
            NavigationLink {
                DeskLookup(model: model, source: .contacts, account: nil) { account, entry in
                    useContact(entry, from: account)
                }
            } label: {
                Label("Find someone to email", systemImage: "person.crop.circle.badge.magnifyingglass")
            }
            .accessibilityIdentifier("desk.findRecipient")
            if model.accounts.contains(where: { $0.canRead(.contacts) }) {
                NavigationLink {
                    DeskLookup(model: model, source: .contacts, account: nil, connectedOnly: true) { account, entry in
                        guard let account, let source = DeskRecipientSource(
                            contact: entry, provider: account.provider, accountID: account.accountId
                        ) else { return }
                        var input = DeskInput(kind: .contact, provider: .local, title: entry.title)
                        input.email = source.email
                        input.recipientSources = [source]
                        editor = DeskEditorRoute(input: input)
                    }
                } label: {
                    Label("Link a private nickname", systemImage: "person.crop.circle.badge.plus")
                }
                .accessibilityIdentifier("desk.linkContact")
            }
        }
        Section("Saved in GAIA") {
            let matches = contacts.filter { $0.matchesContact(query) }
            if matches.isEmpty {
                Text(query.isEmpty ? "No saved contacts yet." : "No matching contacts.")
                    .foregroundStyle(.secondary)
            }
            ForEach(matches) { entry in
                Menu {
                    if entry.addresses.count > 1, entry.version != nil {
                        Menu("Draft email", systemImage: "square.and.pencil") {
                            ForEach(entry.addresses, id: \.self) { address in
                                if let selected = entry.selectingAddress(address) {
                                    Button { useContact(selected) } label: { Text(verbatim: address) }
                                }
                            }
                        }
                    } else if entry.email != nil && entry.version != nil {
                        Button("Draft email", systemImage: "square.and.pencil") { useContact(entry) }
                    }
                    if let version = entry.version {
                        Button("Edit contact", systemImage: "pencil") { editContact(entry, version: version) }
                    }
                } label: {
                    HStack {
                        DeskEntryLabel(entry: entry)
                        Image(systemName: "ellipsis.circle").accessibilityHidden(true)
                    }
                }
                .accessibilityIdentifier("desk.person")
            }
        }
    }

    private func editContact(_ entry: DeskEntry, version: String) {
        let saved = model.snapshot?.items.first {
            $0.id == entry.id && $0.status == "completed" && $0.input.provider == .local && $0.input.kind == .contact
        }?.input
        var input = DeskInput(kind: .contact, provider: .local, title: entry.title)
        input.email = entry.email ?? saved?.email
        input.otherEmails = entry.otherEmails ?? saved?.otherEmails
        input.relationship = entry.relationship ?? saved?.relationship
        input.importantDate = entry.importantDate ?? saved?.importantDate
        input.recipientSources = saved?.recipientSources
        input.alias = entry.alias ?? saved?.alias
        input.phone = entry.phone ?? saved?.phone
        input.resourceId = entry.id
        input.version = version
        editor = DeskEditorRoute(input: input)
    }

    private func useContact(_ entry: DeskEntry, from account: DeskAccount? = nil) {
        var input = DeskInput(kind: .draft, provider: .local, title: "")
        guard input.addSelectedRecipient(entry, provider: account?.provider ?? .local, accountID: account?.accountId) else { return }
        editor = DeskEditorRoute(input: input)
    }

    private func close() {
        model.clear()
        selected = nil
        nextEditor = nil
        choosing = false
        editor = nil
        dismiss()
    }
}
