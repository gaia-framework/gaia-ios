import ContactsUI
import GaiaSDK
import SwiftUI

extension DeskEntry {
    func matchesContact(_ query: String) -> Bool {
        query.isEmpty || [title, detail, alias, phone, relationship, importantDate].contains {
            $0?.localizedCaseInsensitiveContains(query) == true
        } || addresses.contains { $0.localizedCaseInsensitiveContains(query) }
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
            Text(verbatim: entry.title).foregroundStyle(.primary)
            let caption = entry.deskCaption
            let addresses = entry.addresses.filter { $0 != entry.title && (entry.kind == "contact" || !caption.contains($0)) }
            if !addresses.isEmpty {
                Text(verbatim: addresses.joined(separator: "\n")).font(.subheadline)
            }
            if !caption.isEmpty {
                Text(verbatim: caption).font(.footnote).foregroundStyle(.secondary)
            }
            if let date = entry.importantDate {
                Label(date, systemImage: "calendar").font(.footnote)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .fixedSize(horizontal: false, vertical: true)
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
    @State private var request: UUID?
    @State private var devicePicker = false
    @State private var deviceEmail: DeskEntry?

    private var choices: [DeskAccount] {
        model.accounts.filter { $0.canRead(source) }
    }

    private var current: DeskAccount? {
        account ?? choices.first { $0.id == selectedAccount }
    }

    private var local: [DeskEntry] {
        (model.snapshot?.contacts ?? []).filter { $0.matchesContact(query) }
    }

    var body: some View {
        List {
            if account == nil {
                Section {
                    Picker("Address book", selection: $selectedAccount) {
                        if !connectedOnly { Text("Saved in GAIA").tag("") }
                        ForEach(choices) { row in
                            Text(verbatim: row.name).tag(row.id)
                        }
                    }
                    .accessibilityIdentifier("desk.addressBook")
                    if !connectedOnly {
                        Button("Choose an email from Contacts", systemImage: "person.crop.circle") {
                            devicePicker = true
                        }
                    }
                } footer: {
                    Text(connectedOnly
                         ? "Link one address to a private nickname. The connected contact stays unchanged."
                         : "Choose an address for your draft. Only the email you select from Contacts leaves your device.")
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
                    Button(sentOnly ? "Show recent sent messages" : query.isEmpty ? "Browse" : "Search") { request = UUID() }
                        .disabled(searching)
                }
                if searching {
                    ProgressView("Searching…")
                } else if let failure {
                    Label(failure, systemImage: "exclamationmark.triangle")
                } else if let response {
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
            } else if connectedOnly {
                Text("Connect an address book with Contacts read access in Integrations.")
                    .foregroundStyle(.secondary)
            } else if account == nil, selectedAccount.isEmpty {
                rows(local)
            }
        }
        .navigationTitle(source == .destinations ? "Mail destination" : source == .mail ? "Messages" : source == .files ? "Files" : "People")
        .navigationBarTitleDisplayMode(.inline)
        .searchable(text: $query, prompt: sentOnly ? "Filter sent messages" : "Search this account")
        .onSubmit(of: .search) { request = UUID() }
        .onAppear {
            if connectedOnly && selectedAccount.isEmpty { selectedAccount = choices.first?.id ?? "" }
        }
        .onChange(of: selectedAccount) {
            query = ""
            invalidate()
        }
        .onChange(of: query) { if !sentOnly { invalidate() } }
        .onChange(of: phase) { if phase != .active { invalidate() } }
        .task(id: request) {
            guard let current, let request else { return }
            await search(current, token: request)
        }
        .sheet(isPresented: $devicePicker, onDismiss: finishPickingEmail) {
            // Contacts dismisses itself. Dismissing a second time can close the draft underneath it.
            DeskEmailPicker { deviceEmail = $0 }
        }
    }

    private func finishPickingEmail() {
        defer { deviceEmail = nil }
        guard let deviceEmail, model.current else { return }
        dismiss()
        pick(nil, deviceEmail)
    }

    @ViewBuilder private func rows(_ entries: [DeskEntry]) -> some View {
        if entries.isEmpty {
            Text("No matches here.").foregroundStyle(.secondary)
        } else {
            ForEach(entries) { entry in
                if account == nil, entry.addresses.count > 1 {
                    Section {
                        ForEach(entry.addresses, id: \.self) { address in
                            if let selection = entry.selectingAddress(address) {
                                result(selection) {
                                    Text(verbatim: address)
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
        return Button {
            guard model.current, reason == nil else { return }
            dismiss()
            pick(current, entry)
        } label: {
            VStack(alignment: .leading, spacing: 4) {
                label()
                if let reason { Label(reason, systemImage: "info.circle").font(.footnote) }
            }
        }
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

    private func search(_ selected: DeskAccount, token: UUID) async {
        searching = true
        response = nil
        failure = nil
        defer { if request == token { searching = false } }
        do {
            let result = try await model.api.search(source, provider: selected.provider, account: selected.accountId, query: sentOnly ? "in:sent" : query)
            guard request == token, current == selected, !Task.isCancelled, model.current else { return }
            response = result
        } catch {
            guard request == token, !Task.isCancelled else { return }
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

    func updateUIViewController(_ controller: CNContactPickerViewController, context: Context) {}

    final class Coordinator: NSObject, CNContactPickerDelegate {
        let pick: (DeskEntry?) -> Void

        init(_ pick: @escaping (DeskEntry?) -> Void) { self.pick = pick }

        func contactPickerDidCancel(_ picker: CNContactPickerViewController) { pick(nil) }

        func contactPicker(_ picker: CNContactPickerViewController, didSelect property: CNContactProperty) {
            guard property.key == CNContactEmailAddressesKey,
                  let email = property.value as? String else { pick(nil); return }
            pick(DeskEntry(id: UUID().uuidString, title: email, detail: "", email: email, kind: "device"))
        }
    }
}
