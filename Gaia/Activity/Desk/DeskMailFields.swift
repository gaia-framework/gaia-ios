import GaiaSDK
import SwiftUI

extension View {
    func deskEmail() -> some View {
        keyboardType(.emailAddress)
            .textInputAutocapitalization(.never)
            .autocorrectionDisabled()
    }
}

struct DeskMailFields: View {
    @ObservedObject var model: DeskModel
    @Binding var input: DeskInput

    let attachments: [DeskItem]
    let resolving: Bool

    var body: some View {
        Section {
            TextField("To", text: addresses(\.to), axis: .vertical)
                .deskEmail()
                .accessibilityIdentifier("desk.to")
            NavigationLink {
                DeskLookup(model: model, source: .contacts, account: nil) { account, entry in
                    if let source = DeskRecipientSource(contact: entry, provider: account?.provider ?? .local, accountID: account?.accountId) {
                        input.addRecipient(source)
                    } else if entry.kind == "device", account == nil, let email = entry.email, input.to?.contains(email) != true {
                        input.to = (input.to ?? []) + [email]
                    }
                }
            } label: {
                Label("Add recipient", systemImage: "person.crop.circle.badge.plus")
            }
            .accessibilityIdentifier("desk.addRecipient")
            TextField("Cc", text: addresses(\.cc), axis: .vertical).deskEmail()
            TextField("Bcc", text: addresses(\.bcc), axis: .vertical).deskEmail()
        } header: {
            Text("Recipients")
        } footer: {
            Text("Separate email addresses with commas. Check every recipient, including hidden copies.")
        }

        Section {
            TextField("Subject", text: $input.title)
                .submitLabel(.done)
                .accessibilityIdentifier("desk.title")
            TextField("Write your message", text: Binding(
                get: { input.body ?? "" }, set: { input.body = $0 }
            ), axis: .vertical)
                .lineLimit(3...12)
                .accessibilityIdentifier("desk.body")
        }

        if !attachments.isEmpty || input.attachmentId != nil {
            Section {
                Picker("Attach a copy", selection: Binding(
                    get: { input.attachmentId ?? "" }, set: { input.attachmentId = $0.isEmpty ? nil : $0 }
                )) {
                    Text("None").tag("")
                    ForEach(attachments) { item in
                        Text(verbatim: item.input.title + " · " + item.createdAt).tag(item.id)
                    }
                    if let id = input.attachmentId, !attachments.contains(where: { $0.id == id }) {
                        Text(resolving ? "Checking attachment…" : "Attachment unavailable").tag(id)
                    }
                }
            } footer: {
                if let id = input.attachmentId, !resolving, !attachments.contains(where: { $0.id == id }) {
                    Label("The original attachment is unavailable. Choose a saved document or select None to remove it.",
                          systemImage: "exclamationmark.triangle")
                } else {
                    Text("Only documents you’ve already saved privately in GAIA are available here.")
                }
            }
        }
    }

    private func addresses(_ key: WritableKeyPath<DeskInput, [String]?>) -> Binding<String> {
        Binding(
            get: { input[keyPath: key]?.joined(separator: ",") ?? "" },
            set: { text in
                input[keyPath: key] = text.isEmpty ? nil :
                    text.components(separatedBy: ",").map { $0.trimmingCharacters(in: .whitespaces) }
                if key == \.to { input.retainSelectedSources() }
            }
        )
    }
}
