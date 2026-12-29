import ContactsUI
import GaiaSDK
import SwiftUI

/// Let a full mailbox name wrap below the label in compact windows and at larger text sizes.
struct DeskAccountPicker: View {
    let title: String
    let accounts: [DeskAccount]
    var empty: String? = "Choose account"
    @Binding var selection: String

    private var value: String {
        if selection.isEmpty { return empty ?? "Choose address book" }
        return accounts.first { $0.id.utf8.elementsEqual(selection.utf8) }?.name ?? "Account unavailable"
    }

    var body: some View {
        Menu {
            Picker(title, selection: $selection) {
                if let empty { Text(empty).tag("") }
                if (selection.isEmpty && empty == nil) ||
                    (!selection.isEmpty && !accounts.contains(where: { $0.id.utf8.elementsEqual(selection.utf8) })) {
                    Text(value).tag(selection).disabled(true)
                }
                ForEach(accounts) { account in Text(verbatim: account.name).tag(account.id) }
            }
        } label: {
            HStack {
                ViewThatFits(in: .horizontal) {
                    HStack {
                        Text(title).foregroundStyle(Color.primary)
                        Spacer(minLength: 12)
                        Text(verbatim: value)
                    }.lineLimit(1)
                    VStack(alignment: .leading, spacing: 4) {
                        Text(title).font(.subheadline).foregroundStyle(Color.primary.opacity(0.72))
                        Text(verbatim: value).lineLimit(nil).fixedSize(horizontal: false, vertical: true)
                            .multilineTextAlignment(.leading)
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                Image(systemName: "chevron.up.chevron.down").font(.footnote).accessibilityHidden(true)
            }
            .contentShape(Rectangle())
        }
        .accessibilityLabel(Text(title))
        .accessibilityValue(Text(verbatim: value))
    }
}

extension DeskEntry {
    func matchesContact(_ query: String) -> Bool {
        query.isEmpty || [title, detail, alias, phone, relationship, importantDate].contains {
            $0?.localizedCaseInsensitiveContains(query) == true
        } || addresses.contains { $0.localizedCaseInsensitiveContains(query) }
    }

    var deskAccessibilityLabel: String {
        ([title] + addresses + [deskCaption, importantDate ?? ""])
            .filter { !$0.isEmpty }.joined(separator: ", ")
    }

    // A saved contact's detail already contains its addresses and date. Render those fields once.
    var deskCaption: String {
        guard kind == "contact" else { return detail }
        let fields = [alias, relationship, phone].compactMap { $0 }
        if fields.isEmpty, addresses.isEmpty, importantDate == nil { return detail }
        return fields.filter { $0 != title }.joined(separator: " · ")
    }
}

struct DeskEntryLabel: View {
    let entry: DeskEntry

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(verbatim: entry.title).font(.body.weight(.medium)).foregroundStyle(.primary)
            let caption = entry.deskCaption
            let addresses = entry.addresses.filter { $0 != entry.title && (entry.kind == "contact" || !caption.contains($0)) }
            if !addresses.isEmpty {
                Text(verbatim: addresses.joined(separator: "\n")).font(.subheadline).foregroundStyle(.primary)
            }
            if !caption.isEmpty {
                Text(verbatim: caption).font(.footnote).foregroundStyle(Color.primary.opacity(0.72))
            }
            if let date = entry.importantDate {
                Label(date, systemImage: "calendar").font(.footnote).foregroundStyle(Color.primary.opacity(0.72))
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .lineLimit(nil)
        .fixedSize(horizontal: false, vertical: true)
    }
}

/// Tie results to the query and the actual read grant, even when the same
/// search is repeated while the previous provider request is still in flight.
struct DeskLookupRequest: Equatable {
    let id = UUID()
    let source: DeskSource
    let account: DeskAccount
    let query: String

    func matches(source: DeskSource, account: DeskAccount?, query: String) -> Bool {
        guard let account else { return false }
        return self.source == source && self.account == account && account.canRead(source)
            && self.account.accountId.utf8.elementsEqual(account.accountId.utf8) && self.query == query
    }
}

struct DeskLookup: View {
    @ObservedObject var model: DeskModel
    let source: DeskSource
    let account: DeskAccount?
    var kind: String?
    var sentOnly = false
    var connectedOnly = false
    var operation: DeskKind?
    var action: DeskAction?
    var excluded: [String] = []
    let pick: (DeskAccount?, DeskEntry) -> Void

    @Environment(\.dismiss) private var dismiss
    @Environment(\.scenePhase) private var phase
    @State private var selectedAccount = ""
    @State private var query = ""
    @State private var response: DeskSearchResult?
    @State private var failure: String?
    @State private var searching = false
    @State private var request: DeskLookupRequest?
    @State private var devicePicker = false
    @State private var deviceEmail: DeskEntry?
    @State private var invalidDeviceEmail = false

    private var choices: [DeskAccount] {
        model.accounts.filter { $0.canRead(source) }
    }

    private var current: DeskAccount? {
        let identifier = account?.id ?? selectedAccount
        return choices.first { $0.id.utf8.elementsEqual(identifier.utf8) }
    }

    private var searchTerm: String { sentOnly ? "in:sent" : query }

    private var local: [DeskEntry] {
        (model.snapshot?.contacts ?? []).filter { $0.matchesContact(query) }
    }

    var body: some View {
        let lookupPrompt: LocalizedStringKey = if sentOnly {
            "Filter sent messages"
        } else if source == .contacts && current == nil {
            "Find saved people"
        } else {
            "Search this account"
        }
        let lookupTitle: LocalizedStringKey = if source == .destinations {
            "Mail destination"
        } else if source == .mail {
            "Messages"
        } else if source == .files { "Files" } else { "People" }
        List {
            if account == nil {
                Section {
                    if !choices.isEmpty || !selectedAccount.isEmpty {
                        DeskAccountPicker(
                            title: "Address book", accounts: choices, empty: connectedOnly ? nil : "Saved in GAIA",
                            selection: $selectedAccount
                        )
                        .accessibilityIdentifier("desk.addressBook")
                    } else if !connectedOnly {
                        Text("Saved in GAIA").font(.headline)
                    }
                    if !connectedOnly {
                        Button("Choose an email from Contacts", systemImage: "person.crop.circle") {
                            devicePicker = true
                        }
                    }
                } footer: {
                    if connectedOnly {
                        Text("Link one address to a private nickname. The connected contact stays unchanged.")
                    } else {
                        Text("Only the email you select from Contacts leaves your device.")
                        if choices.isEmpty && !model.loading {
                            Text("To browse a connected address book, enable Contacts read access in Integrations.")
                        }
                    }
                }
            }
            if let current {
                Section {
                    Text(verbatim: current.name).font(.footnote).foregroundStyle(.secondary)
                    if sentOnly {
                        Text("Only messages in Sent with a single confirmed recipient are available.")
                            .font(.footnote).foregroundStyle(.secondary)
                    } else if source == .mail {
                        Button("Find unread mail") { query = "is:unread" }
                    } else if source == .files, current.provider == .microsoft {
                        Text("Browse your OneDrive root or enter an exact path, such as /Reports/Plan.docx.")
                            .font(.footnote).foregroundStyle(.secondary)
                    }
                    let searchButtonTitle: LocalizedStringKey = if sentOnly {
                        "Show recent sent messages"
                    } else if query.isEmpty { "Browse" } else { "Search" }
                    Button(searchButtonTitle) { beginSearch() }
                        .disabled(searching)
                }
                if searching {
                    ProgressView("Searching…")
                } else if let failure {
                    Label(failure, systemImage: "exclamationmark.triangle")
                    Button("Try again") { beginSearch() }
                } else if let response, request?.matches(source: source, account: current, query: searchTerm) == true {
                    if response.partial {
                        Text(sentOnly ? "Only the latest sent messages are shown." : "Only the first results are shown. Try a more specific search.")
                            .foregroundStyle(.secondary)
                    }
                    rows(response.entries.filter {
                        if sentOnly {
                            return $0.canTrackReply && (query.isEmpty || ($0.title + " " + ($0.followUpEmail ?? "")).localizedCaseInsensitiveContains(query))
                        }
                        return kind == nil || $0.kind == kind
                    })
                }
            } else if account != nil || !selectedAccount.isEmpty {
                Label("This account no longer has access. Check permissions in Integrations.", systemImage: "lock")
                    .foregroundStyle(.secondary)
            } else if connectedOnly {
                Text("Connect an address book with Contacts read access in Integrations.")
                    .foregroundStyle(.secondary)
            } else if account == nil, selectedAccount.isEmpty {
                rows(local)
            }
        }
        .gaiaReadableListContent()
        .navigationTitle(lookupTitle)
        .navigationBarTitleDisplayMode(.inline)
        .scrollDismissesKeyboard(.immediately)
        .searchable(text: $query, prompt: lookupPrompt)
        .onSubmit(of: .search) { beginSearch() }
        .onAppear {
            if connectedOnly && selectedAccount.isEmpty { selectedAccount = choices.first?.id ?? "" }
        }
        .onChange(of: selectedAccount) {
            query = ""
            invalidate()
        }
        .onChange(of: current) { invalidate() }
        .onChange(of: query) { if !sentOnly && request?.query != query { invalidate() } }
        .onChange(of: phase) { if phase != .active { invalidate() } }
        .task(id: request) {
            guard let request else { return }
            await search(request)
        }
        .sheet(isPresented: $devicePicker, onDismiss: finishPickingEmail) {
            // Contacts dismisses itself. Dismissing a second time can close the draft underneath it.
            DeskEmailPicker { deviceEmail = $0 }
        }
        .alert("This email address isn’t supported", isPresented: $invalidDeviceEmail) {
            Button(dismissing: "OK", role: .cancel)
        } message: {
            Text("Choose another address or update it in Contacts.")
        }
    }

    private func finishPickingEmail() {
        defer { deviceEmail = nil }
        guard let deviceEmail, model.current else { return }
        guard let email = deviceEmail.email, let selection = deviceEmail.selectingAddress(email) else {
            invalidDeviceEmail = true
            return
        }
        dismiss()
        pick(nil, selection)
    }

    @ViewBuilder private func rows(_ entries: [DeskEntry]) -> some View {
        if entries.isEmpty {
            if source == .files, kind == "googleDoc" {
                Text("No matching Google Docs. Choose a Google Doc to continue.").foregroundStyle(.secondary)
            } else if source == .contacts, current == nil && query.isEmpty {
                Text("No saved contacts yet.").foregroundStyle(.secondary)
            } else {
                Text("No matches here.").foregroundStyle(.secondary)
            }
        } else {
            ForEach(entries) { entry in
                if account == nil, entry.addresses.count > 1 {
                    Section {
                        ForEach(entry.addresses, id: \.self) { address in
                            if let selection = entry.selectingAddress(address) {
                                result(selection) {
                                    Text(verbatim: address)
                                        .fixedSize(horizontal: false, vertical: true)
                                        .accessibilityLabel(Text(verbatim: entry.title + ", " + address))
                                }
                            }
                        }
                    } header: {
                        Text(verbatim: entry.title)
                    }
                } else {
                    result(entry) {
                        DeskEntryLabel(entry: entry)
                        if sentOnly, let to = entry.followUpEmail { Text(verbatim: to).font(.subheadline) }
                    }
                }
            }
        }
    }

    private func result<Content: View>(_ entry: DeskEntry, @ViewBuilder label: () -> Content) -> some View {
        let reason = unavailableReason(entry)
        let owner = current
        let token = request
        return Button {
            guard model.current, phase == .active, reason == nil, owner == current else { return }
            if owner != nil {
                guard let token, accepts(token) else { return }
            } else {
                guard account == nil, selectedAccount.isEmpty, !connectedOnly else { return }
            }
            dismiss()
            pick(owner, entry)
        } label: {
            HStack {
                VStack(alignment: .leading, spacing: 4) {
                    label()
                    if let reason { Label(reason, systemImage: "info.circle").font(.footnote) }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                if reason == nil {
                    Image(systemName: "plus.circle").foregroundStyle(Color.accentColor).accessibilityHidden(true)
                }
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .disabled(reason != nil)
        .accessibilityIdentifier("desk.lookup.result")
    }

    private func unavailableReason(_ entry: DeskEntry) -> String? {
        if excluded.contains(entry.id) { return "Already selected" }
        if account == nil, DeskRecipientSource(contact: entry, provider: current?.provider ?? .local,
                                               accountID: current?.accountId) == nil {
            return "No verified email address"
        }
        if operation == .contact, entry.addresses.count > 1 {
            return "Edit this contact in Google to preserve all addresses."
        }
        if source == .mail, operation == .draft || operation == .send, !entry.canStartReply {
            return "Can’t verify a reply in this thread. Start a separate message."
        }
        if operation == .organize, let action, !entry.allowsOrganization(action) {
            return entry.mailState == .draft ? "Drafts can’t be organized" : "Already in this state"
        }
        if source == .files, kind == nil, entry.kind == "folder" { return "Choose a file" }
        return nil
    }

    private func invalidate() {
        request = nil
        response = nil
        failure = nil
        searching = false
    }

    private func beginSearch() {
        guard let current, model.current, phase == .active else { return }
        searching = true
        response = nil
        failure = nil
        request = DeskLookupRequest(source: source, account: current, query: searchTerm)
    }

    private func accepts(_ token: DeskLookupRequest) -> Bool {
        request == token && model.current && phase == .active
            && token.matches(source: source, account: current, query: searchTerm)
    }

    private func search(_ token: DeskLookupRequest) async {
        defer { if request == token { searching = false } }
        guard accepts(token), !Task.isCancelled else { return }
        do {
            let result = try await model.api.search(token.source, provider: token.account.provider,
                                                    account: token.account.accountId, query: token.query)
            guard accepts(token), !Task.isCancelled else { return }
            response = result
        } catch {
            guard accepts(token), !Task.isCancelled else { return }
            failure = deskProviderHint(error) ?? "Couldn’t search this account. Check access and try again."
        }
    }
}

func deskProviderHint(_ error: Error) -> String? {
    guard case NetworkError.apiError(_, _, let code) = error else { return nil }
    switch code {
    case "desk_google_people_disabled": return "Ask your GAIA administrator to enable Google’s People API for Contacts."
    case "desk_google_docs_disabled": return "Ask your GAIA administrator to enable the Google Docs API."
    case "desk_onedrive_license_required": return "OneDrive isn’t available for this account. Choose another account or check your license."
    default: return nil
    }
}

private struct DeskEmailPicker: UIViewControllerRepresentable {
    let pick: (DeskEntry?) -> Void

    func makeCoordinator() -> Coordinator { Coordinator(pick) }

    func makeUIViewController(context: Context) -> CNContactPickerViewController {
        let picker = CNContactPickerViewController()
        picker.displayedPropertyKeys = [CNContactEmailAddressesKey]
        picker.predicateForEnablingContact = NSPredicate(format: "emailAddresses.@count > 0")
        picker.predicateForSelectionOfContact = NSPredicate(value: false)
        picker.predicateForSelectionOfProperty = NSPredicate(format: "key == %@", CNContactEmailAddressesKey)
        picker.delegate = context.coordinator
        return picker
    }

    func updateUIViewController(_: CNContactPickerViewController, context _: Context) { /* Configuration is fixed for this presentation. */ }

    final class Coordinator: NSObject, CNContactPickerDelegate {
        let pick: (DeskEntry?) -> Void

        init(_ pick: @escaping (DeskEntry?) -> Void) { self.pick = pick }

        func contactPickerDidCancel(_: CNContactPickerViewController) { pick(nil) }

        func contactPicker(_: CNContactPickerViewController, didSelect property: CNContactProperty) {
            guard property.key == CNContactEmailAddressesKey,
                  let email = property.value as? String else { pick(nil); return }
            pick(DeskEntry(id: UUID().uuidString, title: email, detail: "", email: email, kind: "device"))
        }
    }
}
