import GaiaSDK
import SwiftUI

struct DeskEditor: View {
    @ObservedObject var model: DeskModel
    @State private var draft: DeskInput
    @State private var labels: [String: String] = [:]
    @State private var selectedMail: [String: DeskEntry] = [:]
    @State private var error: String?
    @State private var submitting = false
    @State private var discarding = false
    @State private var prepared: DeskItem?
    @State private var recoveredAttachment: DeskItem?
    @State private var resolvingAttachment = false
    @Environment(\.dismiss) private var dismiss
    @Environment(\.scenePhase) private var phase

    private let initial: DeskInput
    private let onReady: (DeskItem) -> Void

    init(model: DeskModel, input: DeskInput, onReady: @escaping (DeskItem) -> Void) {
        self.model = model
        var baseline = input
        if baseline.kind == .document, baseline.format == nil { baseline.format = .text }
        initial = baseline
        _draft = State(initialValue: baseline)
        self.onReady = onReady
    }

    private var account: DeskAccount? { model.account(for: draft) }
    private var eligible: [DeskAccount] { model.accounts.filter { $0.allows(draft.kind) } }
    private var accountLocked: Bool {
        initial.id != nil || (initial.provider == .local && initial.resourceId != nil)
            || (initial.kind == .contact && initial.recipientSources != nil)
            || initial.replySubject != nil
            || (initial.kind == .send && initial.provider != .local)
    }
    private var localAllowed: Bool { [.contact, .draft, .document, .compare].contains(draft.kind) }

    private var attachments: [DeskItem] {
        var saved = model.snapshot?.items.filter(\.downloadable) ?? []
        if let recoveredAttachment, recoveredAttachment.id == draft.attachmentId,
           !saved.contains(where: { $0.id == recoveredAttachment.id }) {
            saved.append(recoveredAttachment)
        }
        return saved
    }

    private var attachmentAvailable: Bool {
        draft.attachmentId == nil || attachments.contains { $0.id == draft.attachmentId }
    }

    private var ready: Bool {
        draft.canPrepare && attachmentAvailable && selectionValid && (draft.provider == .local || account?.permits(draft) == true)
            && model.current && !submitting && phase == .active
    }

    private var selectionValid: Bool {
        guard draft.kind == .organize, let action = draft.action else { return true }
        return (draft.ids ?? []).allSatisfy { selectedMail[$0]?.allowsOrganization(action) != false }
    }

    private var cloudCopy: Bool { draft.sourceDocumentId != nil && draft.provider != .local }

    private var revised: Bool {
        draft.sourceDocumentId != nil && (draft.title != initial.title || draft.body != initial.body || draft.format != initial.format)
    }

    var body: some View {
        NavigationStack {
            Form {
                destination
                if (draft.provider == .local && localAllowed) || account?.allows(draft.kind) == true {
                    fields
                    if !draft.canPrepare {
                        Text(hint).font(.footnote).foregroundStyle(.secondary)
                    }
                } else {
                    Text("Choose a connected account with the required access. You can manage permissions in Settings → Integrations.")
                        .foregroundStyle(.secondary)
                }
            }
            .scrollDismissesKeyboard(.immediately)
            .disabled(submitting)
            .navigationTitle(draft.kind.title)
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Cancel") {
                        if draft != initial { discarding = true } else { dismiss() }
                    }
                    .disabled(submitting)
                }
                ToolbarItem(placement: .confirmationAction) {
                    if submitting {
                        ProgressView().accessibilityLabel("Preparing review")
                    } else {
                        Button("Review") { Task { await prepare() } }
                            .disabled(!ready)
                            .accessibilityIdentifier("desk.prepare")
                    }
                }
            }
            .confirmationDialog("Discard your edits?", isPresented: $discarding, titleVisibility: .visible) {
                Button("Discard edits", role: .destructive) { dismiss() }
                Button("Keep editing", role: .cancel) {}
            }
            .alert("Couldn’t prepare review", isPresented: Binding(
                get: { error != nil }, set: { if !$0 { error = nil } }
            )) {
                Button("OK") { error = nil }
            } message: { Text(error ?? "") }
        }
        .interactiveDismissDisabled(draft != initial || submitting)
        .task(id: draft.attachmentId) {
            guard let id = draft.attachmentId, !attachmentAvailable else { return }
            resolvingAttachment = true
            defer { resolvingAttachment = false }
            guard let document = try? await model.api.item(id), !Task.isCancelled, model.current,
                  document.downloadable, id == draft.attachmentId else { return }
            recoveredAttachment = document
        }
        .privacySensitive()
        .opacity(phase == .active && model.current ? 1 : 0)
        .onChange(of: phase) { _, state in
            if state == .active, let prepared, model.current { onReady(prepared) }
        }
    }

    private var destination: some View {
        Section {
            if accountLocked || revised || (eligible.isEmpty && localAllowed) {
                LabeledContent("Account") {
                    Text(verbatim: account?.name ?? draft.provider.name)
                }
            } else {
                Picker("Account", selection: Binding(get: { account?.id ?? "" }, set: selectAccount)) {
                    Text(localAllowed ? "Private in GAIA" : "Choose account").tag("")
                    ForEach(eligible) { option in Text(verbatim: option.name).tag(option.id) }
                }
                .accessibilityIdentifier("desk.account")
            }
            if draft.provider != .local {
                if let id = draft.providerAccountId {
                    LabeledContent("Account ID") { Text(verbatim: id).font(.footnote) }
                }
                if account?.permits(draft) != true {
                    Label("The selected account or required permission is unavailable.", systemImage: "person.crop.circle.badge.exclamationmark")
                }
            }
        } footer: {
            if cloudCopy {
                Text("This saves an unchanged copy. To edit it, first save a new private version.")
            } else if revised {
                Text("Save this as a private revision first. You can then save that version to a connected drive.")
            } else if draft.sourceDocumentId != nil {
                Text("Edit a new private revision or choose a drive to save an unchanged copy. The original is preserved.")
            } else if accountLocked && draft.kind == .contact && draft.resourceId != nil {
                Text("Review the changes to this contact before saving.")
            } else if draft.kind == .compare {
                Text("Compare text only. Both originals stay unchanged.")
            } else if draft.kind == .send {
                Text("Review the full message and all recipients before sending.")
            } else if draft.kind == .draft {
                Text("Saving a draft never sends the message.")
            } else {
                Text("You’ll review the exact changes before anything is saved.")
            }
        }
    }

    @ViewBuilder private var fields: some View {
        switch draft.kind {
        case .contact:
            if let account, account.provider == .google, account.canRead(.contacts) {
                Section("Google contact") {
                    sourcePicker(account, source: .contacts, prompt: "Choose an existing contact")
                }
            }
            Section("Details") {
                title("Full name")
                if let source = draft.recipientSources?.first {
                    LabeledContent("Linked address") { Text(verbatim: source.email) }
                } else {
                    TextField("Email", text: field(\.email)).deskEmail().accessibilityIdentifier("desk.email")
                    DeskAdditionalAddresses(input: $draft)
                }
                TextField("Phone", text: field(\.phone)).keyboardType(.phonePad)
                if draft.provider == .local {
                    TextField("Nickname", text: field(\.alias)).accessibilityIdentifier("desk.alias")
                    TextField("Relationship", text: field(\.relationship))
                        .accessibilityIdentifier("desk.relationship")
                    DeskContactDate(value: $draft.importantDate)
                }
            }
        case .draft, .send:
            if let account, account.canRead(.mail) {
                Section("Reply in a thread") {
                    sourcePicker(account, source: .mail, prompt: "Choose a message")
                    if draft.resourceId != nil {
                        Text(account.provider == .microsoft
                             ? "Keep the original subject and sender. For other recipients, compose a separate message."
                             : "Keep the subject and confirm the exact recipient before replying.")
                            .font(.footnote)
                            .foregroundStyle(.secondary)
                    }
                }
            }
            DeskMailFields(model: model, input: $draft, attachments: attachments, resolving: resolvingAttachment)
        case .organize, .summary, .compare:
            if draft.provider == .local && draft.kind == .compare {
                localComparison
            } else if let account {
                if draft.kind == .organize {
                    Section("Change") {
                        Picker("Action", selection: Binding(
                            get: { draft.action ?? .archive }, set: { draft.action = $0; draft.destinationId = nil }
                        )) {
                            ForEach(DeskAction.allCases.filter {
                                $0.available(for: account.provider)
                            }, id: \.self) { Text($0.title).tag($0) }
                        }
                        if draft.action?.needsDestination == true {
                            if let id = draft.destinationId { Text(verbatim: labels[id] ?? id) }
                            NavigationLink(draft.action == .move ? "Choose mail folder" : "Choose label") {
                                DeskLookup(model: model, source: .destinations, account: account) { _, entry in
                                    draft.destinationId = entry.id
                                    labels[entry.id] = entry.title
                                }
                            }
                        }
                    }
                }
                selection(account)
            }
        default: files
        }
    }

    private var localComparison: some View {
        let documents = model.snapshot?.items.filter(\.downloadable) ?? []
        let ids = draft.ids ?? []
        return Section {
            if documents.count < 2 {
                Text("Save at least two private documents in Desk to compare them here.")
                    .foregroundStyle(.secondary)
            }
            ForEach(documents) { document in
                let index = ids.firstIndex(of: document.id)
                Button {
                    draft.ids = index == nil ? ids + [document.id] : ids.filter { $0 != document.id }
                } label: {
                    HStack {
                        VStack(alignment: .leading) {
                            Text(verbatim: document.input.title)
                            Text(verbatim: document.savedDate).font(.caption).foregroundStyle(.secondary)
                        }
                        Spacer()
                        if let index {
                            Text(index == 0 ? "Original" : "Revised").font(.caption)
                            Image(systemName: "checkmark").accessibilityHidden(true)
                        }
                    }
                }
                .disabled(index == nil && ids.count >= 2)
            }
        } header: {
            Text("Private documents · \(ids.count) of 2")
        } footer: {
            if documents.count >= 2 { Text("Choose the original first, then the revision.") }
        }
    }

    private func selection(_ account: DeskAccount) -> some View {
        let files = draft.kind == .compare
        let limit = files ? 2 : 10
        let ids = draft.ids ?? []
        return Section {
            ForEach(ids, id: \.self) { id in
                HStack {
                    VStack(alignment: .leading) {
                        Text(verbatim: labels[id] ?? id)
                        if let action = draft.action, selectedMail[id]?.allowsOrganization(action) == false {
                            Label("Already in this state. Remove this selection.", systemImage: "info.circle")
                                .font(.caption)
                        }
                    }
                    Spacer()
                    Button("Remove", systemImage: "minus.circle", role: .destructive) {
                        draft.ids = ids.filter { $0 != id }
                    }
                    .labelStyle(.iconOnly)
                }
            }
            NavigationLink {
                DeskLookup(model: model, source: files ? .files : .mail, account: account, kind: files ? "googleDoc" : nil,
                           operation: draft.kind, action: draft.action, excluded: ids) { _, entry in
                    guard !ids.contains(entry.id), ids.count < limit else { return }
                    draft.ids = ids + [entry.id]
                    if !files { selectedMail[entry.id] = entry }
                    labels[entry.id] = entry.title
                }
            } label: {
                Label(files ? "Add file" : "Add message", systemImage: "plus")
            }.disabled(ids.count >= limit)
        } header: {
            Text("\(files ? "Files" : "Messages") · \(ids.count) of \(limit)")
        }
    }

    @ViewBuilder private var files: some View {
        if let account, [.edit, .rename, .copy, .move].contains(draft.kind) {
            Section("Original") {
                sourcePicker(account, source: .files, prompt: "Choose a file", kind: draft.kind == .edit ? "googleDoc" : nil)
                if draft.kind == .edit {
                    Text("Enter the final text for a single-tab Google Doc. Check the original and the changed range before saving.")
                        .font(.footnote).foregroundStyle(.secondary)
                }
            }
        }
        Section("Details") {
            title(draft.kind == .folder ? "Folder name" : "Document name")
                .disabled(draft.kind == .edit || draft.kind == .move || cloudCopy)
            if draft.kind == .document {
                Picker("Format", selection: Binding(
                    get: { draft.format ?? .text }, set: { draft.format = $0 }
                )) {
                    ForEach(DeskFormat.allCases.filter {
                        $0 != .googleDoc || (draft.provider == .google && draft.sourceDocumentId == nil)
                    }, id: \.self) {
                        Text($0.name).tag($0)
                    }
                }
                .disabled(cloudCopy)
            }
        }
        if let account, [.document, .folder, .copy, .move].contains(draft.kind) {
            Section("Destination") {
                if let parent = draft.destinationId {
                    Text(verbatim: labels[parent] ?? parent)
                    Button("Clear destination") { draft.destinationId = nil }
                } else if draft.kind == .document || draft.kind == .folder {
                    Text(account.provider == .google ? "My Drive" : "GAIA app folder in OneDrive")
                        .foregroundStyle(.secondary)
                }
                if account.allowsCustomFolder || draft.kind == .move || draft.kind == .copy {
                    NavigationLink("Choose folder") {
                        DeskLookup(model: model, source: .files, account: account, kind: "folder") { _, entry in
                            draft.destinationId = entry.id
                            labels[entry.id] = entry.title
                        }
                    }
                } else {
                    Text("Enable file read and write access in Integrations to choose another folder.")
                        .font(.footnote).foregroundStyle(.secondary)
                }
            }
        }
        if [.document, .edit].contains(draft.kind) {
            Section("Contents") {
                TextField("Document text", text: field(\.body), axis: .vertical)
                    .lineLimit(3...12)
                    .accessibilityIdentifier("desk.document")
                    .disabled(cloudCopy)
            }
        }
        if draft.replySubject != nil || draft.replyBody != nil {
            Section("Suggested email") {
                TextField("Subject", text: field(\.replySubject))
                TextField("Message", text: field(\.replyBody), axis: .vertical).lineLimit(3...12)
                Text("This text stays private. After saving the document, prepare a separate email draft to use it.")
                    .font(.footnote).foregroundStyle(.secondary)
            }
        }
    }

    @ViewBuilder private func sourcePicker(_ account: DeskAccount, source: DeskSource, prompt: String, kind: String? = nil) -> some View {
        if let id = draft.resourceId {
            Text(verbatim: labels[id] ?? id)
            Button("Remove selection") {
                if source == .mail { draft.setReplyRecipient(nil) }
                draft.resourceId = nil
                draft.version = nil
            }
        } else {
            NavigationLink(prompt) {
                DeskLookup(model: model, source: source, account: account, kind: kind, operation: draft.kind) { _, entry in
                    guard let version = entry.version, !version.isEmpty else {
                        error = "No current version was returned. Select a different item."
                        return
                    }
                    draft.resourceId = entry.id
                    draft.version = version
                    labels[entry.id] = entry.title
                    draft.title = entry.title
                    if source == .contacts {
                        draft.email = entry.email
                        draft.otherEmails = entry.otherEmails
                        draft.phone = entry.phone
                    }
                    if source == .mail { draft.setReplyRecipient(entry.email) }
                }
            }
        }
    }

    private func title(_ prompt: String) -> some View {
        TextField(prompt, text: $draft.title).accessibilityIdentifier("desk.title")
    }

    private func field(_ key: WritableKeyPath<DeskInput, String?>) -> Binding<String> {
        Binding(get: { draft[keyPath: key] ?? "" }, set: { draft[keyPath: key] = $0.isEmpty ? nil : $0 })
    }

    private var hint: String {
        switch draft.kind {
        case .contact: contactHint
        case .draft, .send: "Enter a subject and check each address. Use each recipient only once across To, Cc and Bcc."
        case .summary, .organize: "Choose the messages to include."
        case .compare: "Choose two different files."
        case .document: "Enter text and a valid document name without path separators or reserved characters."
        case .folder: "Enter a valid folder name without path separators or reserved characters."
        default: "Select the original and fill out the details."
        }
    }

    private var contactHint: String {
        if draft.recipientSources != nil { return "Add a private nickname for this address." }
        if draft.provider == .microsoft, (draft.otherEmails?.count ?? 0) > 2 {
            return "Outlook supports up to three addresses. Remove extra addresses or use a different account."
        }
        return "Include a name and email or phone. Enter each address once, with a primary email first."
    }

    private func selectAccount(_ selection: String) {
        guard !accountLocked else { return }
        let next = eligible.first { $0.id.utf8.elementsEqual(selection.utf8) }
        guard next != nil || selection.isEmpty else { return }
        if draft.provider != .local { draft.clearProviderRecipients() }
        draft.provider = next?.provider ?? .local
        draft.providerAccountId = next?.accountId
        draft.resourceId = nil
        draft.version = nil
        draft.ids = nil
        draft.destinationId = nil
        draft.alias = nil
        draft.relationship = nil
        draft.importantDate = nil
        if draft.kind == .organize { draft.action = .archive }
        if [.compare, .organize, .summary].contains(draft.kind) { draft.title = draft.kind.title }
        if draft.format == .googleDoc && next?.provider != .google { draft.format = .text }
        labels.removeAll()
        selectedMail.removeAll()
    }

    private func prepare() async {
        guard ready else { return }
        submitting = true
        defer { submitting = false }
        do {
            try await model.verifyMailbox(draft)
            guard model.current, phase == .active else { return }
            let item = try await model.api.prepare(draft)
            guard model.current else { return }
            if phase == .active { onReady(item) } else { prepared = item }
        } catch DeskError.unavailable {
            error = "Check the original mailbox and its permissions in Integrations. Your edits are still here."
        } catch NetworkError.apiError(429, _, _), NetworkError.httpError(429, _) {
            error = "Too many requests. Your edits are still here. Wait a few minutes before trying again."
        } catch NetworkError.apiError(422, _, _), NetworkError.httpError(422, _) {
            error = "This selection can’t be changed safely. Check the format, permissions and destination or make a private copy."
        } catch let NetworkError.apiError(statusCode, _, _) where statusCode == 409 || statusCode == 412 {
            error = "Something changed on another device or at the provider. Your edits are still here. Check the current version before trying again."
        } catch {
            self.error = deskProviderHint(error)
                ?? "Check your access, required fields and selections. If the connection was interrupted, check Desk for a pending review before retrying."
        }
    }
}
