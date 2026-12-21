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
    @State private var selectedSources: [DeskRecipientSource] = []

    let attachments: [DeskItem]
    let resolving: Bool

    var body: some View {
        Section {
            if input.resourceId != nil {
                LabeledContent("Reply to") {
                    Text(verbatim: input.to?.first ?? "Sender unavailable")
                        .fixedSize(horizontal: false, vertical: true)
                        .textSelection(.enabled)
                }
            }
            if !input.isOutlookReply {
                if input.resourceId == nil {
                    addressField("To", \.to, prompt: "Email address", identifier: "desk.to")
                } else {
                    addressField("Also to", \.additionalRecipients, prompt: "Optional", identifier: "desk.to")
                }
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
                if let sources = input.recipientSources, !sources.isEmpty {
                    DisclosureGroup("Linked contacts") {
                        ForEach(sources, id: \.email) { source in
                            LabeledContent(input.recipientLabel(for: source)) {
                                Text(verbatim: source.email)
                                    .fixedSize(horizontal: false, vertical: true)
                            }
                        }
                    }
                }
            }
        } header: {
            Text("Recipients")
        } footer: {
            if !input.isOutlookReply {
                Text("Separate email addresses with commas. Check every recipient, including hidden copies.")
            }
        }
        .onChange(of: [input.provider.rawValue, input.providerAccountId, input.resourceId, input.version]) { _, _ in
            selectedSources = []
        }

        Section("Message") {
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
                NavigationLink {
                    DeskAttachmentPicker(documents: attachments, selection: $input.attachmentId)
                } label: {
                    HStack {
                        Image(systemName: "paperclip").foregroundStyle(Color.accentColor).accessibilityHidden(true)
                        if let selected = attachments.first(where: { $0.id == input.attachmentId }) {
                            DeskDocumentLabel(document: selected)
                        } else if input.attachmentId != nil {
                            Text(resolving ? "Checking attachment…" : "Attachment unavailable")
                        } else {
                            Text("Attach a copy")
                        }
                    }
                }
                .accessibilityIdentifier("desk.attachment")
                if input.attachmentId != nil {
                    Button("Remove attachment", systemImage: "minus.circle") {
                        input.attachmentId = nil
                    }
                    .accessibilityIdentifier("desk.removeAttachment")
                }
            } header: {
                Text("Attachment")
            } footer: {
                if let id = input.attachmentId, !resolving, !attachments.contains(where: { $0.id == id }) {
                    Label("The original attachment is unavailable. Choose another saved document or remove the attachment.",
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
                // Multiline fields cache the old line height when text size changes in an open sheet.
                .id(typeSize)
        }
    }

    private func addresses(_ key: WritableKeyPath<DeskInput, [String]?>) -> Binding<String> {
        Binding(
            get: { input[keyPath: key]?.joined(separator: ",") ?? "" },
            set: { text in
                var updated = input
                updated[keyPath: key] = text.isEmpty ? nil :
                    text.components(separatedBy: ",").map { $0.trimmingCharacters(in: .whitespaces) }
                selectedSources = updated.retainSelectedSources(restoring: selectedSources)
                input = updated
            }
        )
    }
}

extension DeskInput {
    func recipientLabel(for source: DeskRecipientSource) -> String {
        if bcc?.contains(source.email) == true { return "Bcc" }
        if cc?.contains(source.email) == true { return "Cc" }
        if to?.contains(source.email) == true { return "To" }
        return "Contact"
    }

    /// A Gmail reply may add recipients, but the original sender must remain first.
    var additionalRecipients: [String]? {
        get { to.map { Array($0.dropFirst()) } }
        set {
            guard let sender = to?.first else { return }
            to = [sender] + (newValue ?? [])
        }
    }
}

private struct DeskDocumentLabel: View {
    let document: DeskItem

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(verbatim: document.input.title).foregroundStyle(Color.primary)
            Text("\((document.input.format ?? .text).name) · \(document.savedDate)")
                .font(.subheadline).foregroundStyle(Color.primary.opacity(0.72))
        }
        .lineLimit(nil)
        .fixedSize(horizontal: false, vertical: true)
    }
}

/// A menu truncates similarly named files before the user can tell them apart.
private struct DeskAttachmentPicker: View {
    let documents: [DeskItem]
    @Binding var selection: String?
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        List {
            choice(nil) { Text("No attachment") }
            Section {
                ForEach(documents) { document in
                    choice(document.id) { DeskDocumentLabel(document: document) }
                }
            } header: {
                Text("Saved in GAIA").foregroundStyle(Color.primary.opacity(0.72))
            }
        }
        .gaiaReadableListContent()
        .navigationTitle("Attach a copy")
        .navigationBarTitleDisplayMode(.inline)
    }

    private func choice<Content: View>(_ id: String?, @ViewBuilder label: () -> Content) -> some View {
        Button {
            selection = id
            dismiss()
        } label: {
            HStack {
                label().frame(maxWidth: .infinity, alignment: .leading)
                if selection == id {
                    Image(systemName: "checkmark").foregroundStyle(Color.accentColor).accessibilityHidden(true)
                }
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityAddTraits(selection == id ? .isSelected : [])
    }
}
