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
    @Environment(\.dynamicTypeSize) private var typeSize

    let attachments: [DeskItem]
    let resolving: Bool

    var body: some View {
        Section {
            if input.isOutlookReply {
                LabeledContent("To") {
                    Text(verbatim: input.to?.joined(separator: ", ") ?? "Sender unavailable")
                        .textSelection(.enabled)
                }
            } else {
                addressField("To", \.to, prompt: "Email address", identifier: "desk.to")
                NavigationLink {
                    DeskLookup(model: model, source: .contacts, account: nil) { account, entry in
                        input.addSelectedRecipient(entry, provider: account?.provider ?? .local, accountID: account?.accountId)
                    }
                } label: {
                    Label("Add recipient", systemImage: "person.crop.circle.badge.plus")
                }
                .accessibilityIdentifier("desk.addRecipient")
                addressField("Cc", \.cc, prompt: "Optional", identifier: "desk.cc")
                addressField("Bcc", \.bcc, prompt: "Hidden copy", identifier: "desk.bcc")
            }
        } header: {
            Text("Recipients")
        } footer: {
            if !input.isOutlookReply {
                Text("Separate email addresses with commas. Check every recipient, including hidden copies.")
            }
        }

        Section {
            TextField("Subject", text: $input.title)
                .submitLabel(.done)
                .disabled(input.resourceId != nil)
                .accessibilityIdentifier("desk.title")
            TextField("Write your message", text: Binding(
                get: { input.body ?? "" }, set: { input.body = $0 }
            ), axis: .vertical)
                .lineLimit(3...12)
                .accessibilityIdentifier("desk.body")
        }

        if !attachments.isEmpty || input.attachmentId != nil {
            Section {
                Menu {
                    Picker("Attach a copy", selection: Binding(
                        get: { input.attachmentId ?? "" }, set: { input.attachmentId = $0.isEmpty ? nil : $0 }
                    )) {
                        Text("None").tag("")
                        ForEach(attachments) { item in
                            Text(verbatim: item.input.title + " · " + item.savedDate).tag(item.id)
                        }
                        if let id = input.attachmentId, !attachments.contains(where: { $0.id == id }) {
                            Text(resolving ? "Checking attachment…" : "Attachment unavailable").tag(id)
                                .disabled(true)
                        }
                    }
                } label: {
                    HStack {
                        Image(systemName: "paperclip").foregroundStyle(Color.accentColor).accessibilityHidden(true)
                        if let selected = attachments.first(where: { $0.id == input.attachmentId }) {
                            VStack(alignment: .leading, spacing: 4) {
                                Text(verbatim: selected.input.title).foregroundStyle(Color.primary)
                                Text("\((selected.input.format ?? .text).name) · \(selected.savedDate)")
                                    .font(.subheadline).foregroundStyle(Color.secondary)
                            }.fixedSize(horizontal: false, vertical: true)
                        } else if input.attachmentId != nil {
                            Text(resolving ? "Checking attachment…" : "Attachment unavailable")
                        } else {
                            Text("Attach a copy")
                        }
                        Spacer()
                        Image(systemName: "chevron.up.chevron.down").foregroundStyle(Color.accentColor)
                            .accessibilityHidden(true)
                    }
                }
                .tint(.primary)
                .accessibilityIdentifier("desk.attachment")
            } header: {
                Text("Attachment")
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

    private func addressField(
        _ name: String,
        _ key: WritableKeyPath<DeskInput, [String]?>,
        prompt: String,
        identifier: String
    ) -> some View {
        let layout = typeSize.isAccessibilitySize
            ? AnyLayout(VStackLayout(alignment: .leading, spacing: 5))
            : AnyLayout(HStackLayout(alignment: .center, spacing: 12))
        return layout {
            Text(verbatim: name)
                .foregroundStyle(.secondary)
                .fixedSize()
                .accessibilityHidden(true)
            TextField(name, text: addresses(key), prompt: Text(verbatim: prompt), axis: .vertical)
                .deskEmail()
                .accessibilityLabel(Text(verbatim: name))
                .accessibilityIdentifier(identifier)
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
