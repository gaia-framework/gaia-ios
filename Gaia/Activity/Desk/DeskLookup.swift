import ContactsUI
import GaiaSDK
import SwiftUI

extension DeskEntry {
    func matchesContact(_ query: String) -> Bool {
        query.isEmpty || [title, detail, email, alias, phone].contains { $0?.localizedCaseInsensitiveContains(query) == true }
    }
}

struct DeskEntryLabel: View {
    let entry: DeskEntry

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(verbatim: entry.title).foregroundStyle(.primary)
            if let email = entry.email, !entry.detail.contains(email) {
                Text(verbatim: email).font(.subheadline)
            }
            Text(verbatim: entry.detail)
                .font(.footnote)
                .foregroundStyle(.secondary)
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
    let pick: (DeskAccount?, DeskEntry) -> Void

    @Environment(\.dismiss) private var dismiss
    @Environment(\.scenePhase) private var phase
    @State private var selectedAccount = ""
    @State private var query = ""
    @State private var response: DeskSearchResult?
    @State private var failed = false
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
                        Text("Saved in GAIA").tag("")
                        ForEach(choices) { row in
                            Text(verbatim: row.name).tag(row.id)
                        }
                    }
                    .accessibilityIdentifier("desk.addressBook")
                    Button("Choose an email from Contacts", systemImage: "person.crop.circle") {
                        devicePicker = true
                    }
                } footer: {
                    Text("Choose an address for your draft. Only the email you select from Contacts leaves your device.")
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
                    }
                    Button(sentOnly ? "Show recent sent messages" : query.isEmpty ? "Browse" : "Search") { request = UUID() }
                        .disabled(searching)
                }
                if searching {
                    ProgressView("Searching…")
                } else if failed {
                    Label("Couldn’t search this account. Check access and try again.", systemImage: "exclamationmark.triangle")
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
            } else if account == nil, selectedAccount.isEmpty {
                rows(local)
            }
        }
        .navigationTitle(source == .destinations ? "Mail destination" : source == .mail ? "Messages" : source == .files ? "Files" : "People")
        .navigationBarTitleDisplayMode(.inline)
        .searchable(text: $query, prompt: sentOnly ? "Filter sent messages" : "Search this account")
        .onSubmit(of: .search) { request = UUID() }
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
                Button {
                    guard model.current else { return }
                    dismiss()
                    pick(current, entry)
                } label: {
                    VStack(alignment: .leading, spacing: 4) {
                        DeskEntryLabel(entry: entry)
                        if sentOnly, let to = entry.followUpEmail { Text(verbatim: to).font(.subheadline) }
                    }
                }
                .disabled(account == nil && DeskRecipientSource(contact: entry, provider: current?.provider ?? .local, accountID: current?.accountId) == nil)
                .accessibilityIdentifier("desk.lookup.result")
            }
        }
    }

    private func invalidate() {
        request = nil
        response = nil
        failed = false
        searching = false
    }

    private func search(_ selected: DeskAccount, token: UUID) async {
        searching = true
        response = nil
        failed = false
        defer { if request == token { searching = false } }
        do {
            let result = try await model.api.search(source, provider: selected.provider, account: selected.accountId, query: sentOnly ? "in:sent" : query)
            guard request == token, current == selected, !Task.isCancelled, model.current else { return }
            response = result
        } catch {
            guard request == token, !Task.isCancelled else { return }
            failed = true
        }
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
