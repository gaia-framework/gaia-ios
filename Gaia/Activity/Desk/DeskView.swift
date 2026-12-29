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
    @State private var selected: String?
    @State private var initial: String?
    @State private var page: DeskPage = .mail
    @State private var query = ""
    private var filter: String { query.trimmingCharacters(in: .whitespacesAndNewlines) }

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
            .sheet(item: $editor) { route in
                DeskEditor(model: model, input: route.input) { item in
                    editor = nil
                    page = DeskPage(kind: item.input.kind)
                    selected = item.id
                    Task { await model.load() }
                }
            }
            .task(id: phase) {
                guard phase == .active else { return }
                if let initial {
                    selected = initial
                    self.initial = nil
                } else if selected == nil {
                    // A direct review owns its load until the user returns to this list.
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
            let searchPrompt: LocalizedStringKey = if page == .mail {
                "Search mail in Desk"
            } else if page == .people {
                "Find saved people"
            } else {
                "Search files in Desk"
            }
            List {
                Section {
                    if typeSize.isAccessibilitySize {
                        pagePicker.pickerStyle(.menu)
                    } else {
                        pagePicker.pickerStyle(.segmented)
                            .listRowInsets(EdgeInsets())
                            .listRowBackground(Color.clear)
                    }
                }
                if filter.isEmpty {
                    switch page {
                    case .mail: mailActions
                    case .files: fileActions
                    case .people: contactActions
                    }
                }
                if model.loading {
                    ProgressView("Checking connected accounts…")
                } else if model.partial {
                    VStack(alignment: .leading, spacing: 8) {
                        Label("Some accounts couldn’t be checked.", systemImage: "exclamationmark.circle")
                            .foregroundStyle(.secondary)
                        Button("Try again") { Task { await model.load() } }
                            .buttonStyle(.bordered)
                    }
                }
                sections(snapshot)
            }
            .listSectionSpacing(.compact)
            .gaiaReadableListContent()
            .scrollDismissesKeyboard(.immediately)
            .searchable(text: $query, prompt: searchPrompt)
            .onChange(of: page) { query = "" }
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

    private var pagePicker: some View {
        Picker("Desk section", selection: $page) {
            ForEach(DeskPage.allCases, id: \.self) { Text($0.rawValue).tag($0) }
        }
    }

    private var mailActions: some View {
        Section {
            NavigationLink {
                AskDesk()
            } label: {
                Label {
                    VStack(alignment: .leading, spacing: 3) {
                        Text("Ask GAIA").font(.headline)
                        Text("Draft a reply, summarize email or organize your inbox.")
                            .font(.subheadline).foregroundStyle(.secondary)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                    .padding(.vertical, 4)
                } icon: {
                    Image(systemName: "bubble.left.and.text.bubble.right")
                }
            }
            .accessibilityIdentifier("desk.ask")
            NavigationLink {
                DeskFollowUps(model: model)
            } label: {
                Label("Waiting for replies", systemImage: "envelope.badge")
            }
            .accessibilityIdentifier("desk.followups")
            NavigationLink {
                DeskMailBriefings(model: model)
            } label: {
                Label("Scheduled briefings", systemImage: "calendar.badge.clock")
            }
            .accessibilityIdentifier("desk.briefings")
        } footer: {
            Text("You review each email before it’s sent. Private drafts stay in GAIA.")
        }
    }

    private var fileActions: some View {
        Section {
            fileAction(.document)
            Menu {
                fileAction(.compare)
                ForEach([DeskKind.folder, .edit, .copy, .move, .rename], id: \.self) { kind in
                    if model.accounts.contains(where: { $0.allows(kind) }) {
                        fileAction(kind)
                    }
                }
            } label: {
                Label("More file actions", systemImage: "ellipsis.circle")
                    .frame(maxWidth: .infinity, alignment: .leading)
            }
        }
    }

    private func fileAction(_ kind: DeskKind) -> some View {
        Button(kind.title, systemImage: kind.symbol) {
            let input = DeskInput(kind: kind, provider: .local, title: kind == .compare ? kind.title : "")
            editor = DeskEditorRoute(input: input)
        }
        .accessibilityIdentifier("desk.file.\(kind.rawValue)")
    }

    @ViewBuilder private func sections(_ snapshot: DeskSnapshot) -> some View {
        let groups = DeskSections(snapshot.items, page: page, filter: filter)
        reviews(groups.pending, title: "Awaiting your review")
        reviews(groups.unresolved, title: "Check status")
        if page == .people {
            people(snapshot.contacts)
        } else if groups.isEmpty {
            Section {
                if filter.isEmpty {
                    Label(page == .mail ? "No email to review" : "No documents yet",
                          systemImage: page == .mail ? "tray" : "doc")
                        .foregroundStyle(.secondary)
                } else {
                    ContentUnavailableView.search(text: filter)
                }
            }
        }
        reviews(groups.saved, title: page == .mail ? "Saved drafts" : "Saved documents")
        reviews(groups.recent, title: "Recent activity")
    }

    @ViewBuilder private func reviews(_ rows: [DeskItem], title: String) -> some View {
        if !rows.isEmpty {
            Section {
                ForEach(rows) { item in
                    Button { selected = item.id } label: {
                        HStack(alignment: .firstTextBaseline, spacing: 12) {
                            if !typeSize.isAccessibilitySize {
                                Image(systemName: item.input.kind.symbol)
                                    .frame(width: 26)
                                    .foregroundStyle(Color.accentColor)
                                    .accessibilityHidden(true)
                            }
                            VStack(alignment: .leading, spacing: 4) {
                                Text(verbatim: item.input.title).font(.headline)
                                Text("\(item.input.kind.title) · \(item.stateLabel)")
                                    .font(.subheadline)
                                if let recipients = item.input.to, !recipients.isEmpty {
                                    Text("To \(recipients.joined(separator: ", "))")
                                        .font(.subheadline).lineLimit(2)
                                }
                                Text(verbatim: model.account(for: item.input)?.name ?? item.input.provider.name)
                                    .font(.footnote).foregroundStyle(Color.primary.opacity(0.72))
                                Text(verbatim: item.savedDate).font(.caption).foregroundStyle(Color.primary.opacity(0.72))
                            }
                            .fixedSize(horizontal: false, vertical: true)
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
            } header: {
                Text("\(title) (\(rows.count))").foregroundStyle(Color.primary.opacity(0.72))
            }
        }
    }

    private var contactActions: some View {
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
    }

    private func people(_ contacts: [DeskEntry]) -> some View {
        Section {
            let matches = contacts.filter { $0.matchesContact(filter) }
            if matches.isEmpty {
                Text(filter.isEmpty ? "No saved contacts yet." : "No matching contacts.")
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
                        Image(systemName: "ellipsis.circle").foregroundStyle(Color.accentColor).accessibilityHidden(true)
                    }
                }
                .tint(.primary)
                .accessibilityLabel(Text(verbatim: entry.deskAccessibilityLabel))
                .accessibilityHint("Show contact actions")
                .accessibilityIdentifier("desk.person")
            }
        } header: {
            Text("Saved in GAIA").foregroundStyle(Color.primary.opacity(0.72))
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
        editor = nil
        dismiss()
    }
}
