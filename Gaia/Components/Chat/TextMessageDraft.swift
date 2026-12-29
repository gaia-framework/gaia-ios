import GaiaSDK
import ContactsUI
import MessageUI
import SwiftUI

struct TextMessageDraft: Identifiable {
    let id = UUID()
    let body: String

    static func isAddress(_ text: String) -> Bool {
        if text.wholeMatch(of: #/[^\s@,;<>]+@[^\s@,;<>]+\.[^\s@,;<>]+/#) != nil { return true }
        return text.wholeMatch(of: #/\+?[\d(][\d\p{Zs}()\-.]*/#) != nil && text.filter(\.isNumber).count >= 3
    }
}

struct TextMessageDraftSheet: View {
    let onSent: () -> Void
    @Environment(\.dismiss) private var dismiss
    @State private var address = ""
    @State private var bodyText: String
    @State private var pickedContact: (name: String?, address: String)?
    @State private var pickingContact = false
    @State private var reviewing = false
    @State private var sendResult: MessageComposeResult?
    @State private var failed = false

    init(draft: TextMessageDraft, onSent: @escaping () -> Void = { /* No observer is required. */ }) {
        self.onSent = onSent
        _bodyText = State(initialValue: draft.body)
    }

    private var recipient: String { address.trimmingCharacters(in: .whitespacesAndNewlines) }
    private var hasMessageBody: Bool { !bodyText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }
    private var hasRecipient: Bool {
        !recipient.isEmpty && (address == pickedContact?.address || TextMessageDraft.isAddress(recipient))
    }

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    TextField("Phone number or email", text: $address)
                        .keyboardType(.emailAddress)
                        .textInputAutocapitalization(.never)
                        .autocorrectionDisabled()
                        .accessibilityLabel("Recipient phone number or email")
                    Button {
                        pickingContact = true
                    } label: {
                        Label("Choose from Contacts", systemImage: "person.crop.circle.badge.plus")
                    }
                } header: {
                    Text("To")
                } footer: {
                    if let pickedContact, pickedContact.address == address, let name = pickedContact.name { Text(name) }
                }
                Section("Message") {
                    TextField("Write a message", text: $bodyText, axis: .vertical)
                        .lineLimit(3...10)
                        .accessibilityLabel("Message body")
                }
                if !MFMessageComposeViewController.canSendText() {
                    Section {
                        Button("Copy draft", systemImage: "doc.on.doc") {
                            UIPasteboard.general.string = bodyText
                            dismiss()
                        }
                        .disabled(!hasMessageBody)
                    } footer: {
                        Text("Messaging is unavailable on this device. You can copy the draft.")
                    }
                }
            }
            .navigationTitle("Draft text message")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Cancel") { dismiss() } }
                if MFMessageComposeViewController.canSendText() {
                    ToolbarItem(placement: .confirmationAction) {
                        Button("Review") { reviewing = true }
                            .disabled(!hasRecipient || !hasMessageBody)
                    }
                }
            }
        }
        .sheet(isPresented: $pickingContact) {
            TextRecipientPicker { name, value in
                if let value {
                    pickedContact = (name, value)
                    address = value
                }
                pickingContact = false
            }
            .ignoresSafeArea()
        }
        .sheet(isPresented: $reviewing, onDismiss: {
            switch sendResult {
            case .sent:
                onSent()
                dismiss()
            case .failed: failed = true
            default: break
            }
            sendResult = nil
        }) {
            SystemTextComposer(recipient: recipient, bodyText: bodyText) { result in
                sendResult = result
                reviewing = false
            }
            .ignoresSafeArea()
        }
        .alert("Message couldn’t be sent", isPresented: $failed) { Button(dismissing: "OK") }
    }
}

private struct TextRecipientPicker: UIViewControllerRepresentable {
    let completion: (String?, String?) -> Void

    func makeCoordinator() -> Coordinator { Coordinator(completion) }

    func makeUIViewController(context: Context) -> CNContactPickerViewController {
        let picker = CNContactPickerViewController()
        picker.displayedPropertyKeys = [CNContactPhoneNumbersKey, CNContactEmailAddressesKey]
        picker.predicateForEnablingContact = NSPredicate(format: "phoneNumbers.@count > 0 OR emailAddresses.@count > 0")
        picker.predicateForSelectionOfContact = NSPredicate(value: false)
        picker.predicateForSelectionOfProperty = NSPredicate(format: "key == %@ OR key == %@", CNContactPhoneNumbersKey, CNContactEmailAddressesKey)
        picker.delegate = context.coordinator
        return picker
    }

    func updateUIViewController(_: CNContactPickerViewController, context _: Context) { /* Configuration is fixed for this presentation. */ }

    final class Coordinator: NSObject, CNContactPickerDelegate {
        let completion: (String?, String?) -> Void
        init(_ completion: @escaping (String?, String?) -> Void) { self.completion = completion }
        func contactPickerDidCancel(_: CNContactPickerViewController) { completion(nil, nil) }
        func contactPicker(_: CNContactPickerViewController, didSelect property: CNContactProperty) {
            let value = (property.value as? CNPhoneNumber)?.stringValue ?? property.value as? String
            completion(CNContactFormatter.string(from: property.contact, style: .fullName), value)
        }
    }
}

private struct SystemTextComposer: UIViewControllerRepresentable {
    let recipient: String
    let bodyText: String
    let completion: (MessageComposeResult) -> Void

    func makeCoordinator() -> Coordinator { Coordinator(completion) }
    func makeUIViewController(context: Context) -> MFMessageComposeViewController {
        let composer = MFMessageComposeViewController()
        composer.recipients = [recipient]
        composer.body = bodyText
        composer.messageComposeDelegate = context.coordinator
        return composer
    }
    func updateUIViewController(_: MFMessageComposeViewController, context _: Context) { /* Configuration is fixed for this presentation. */ }

    final class Coordinator: NSObject, MFMessageComposeViewControllerDelegate {
        let completion: (MessageComposeResult) -> Void
        init(_ completion: @escaping (MessageComposeResult) -> Void) { self.completion = completion }
        func messageComposeViewController(_: MFMessageComposeViewController, didFinishWith result: MessageComposeResult) {
            completion(result)
        }
    }
}
