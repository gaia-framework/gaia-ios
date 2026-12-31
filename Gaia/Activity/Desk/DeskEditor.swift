import GaiaSDK
import SwiftUI

extension DeskInput {
    /// The server retains linked contacts on revisions, even after removing a thread and
    /// re-entering an address. Send the same proofs so the returned preview matches exactly.
    func restoringRevisionContacts(from original: DeskInput) -> DeskInput {
        guard kind.isEmail, original.kind.isEmail, id != nil, id == original.id,
              revision != nil, revision == original.revision, let sources = original.recipientSources,
              original.provider == .local || matchesAccount(provider: original.provider, id: original.providerAccountId ?? "")
        else { return self }
        var updated = self
        updated.retainSelectedSources(restoring: sources)
        return updated
    }

    /// Removing an original also removes fields copied from it. A reply subject or
    /// another account's contact must never silently become a new, unlinked item.
    mutating func removeDeskSource() {
        guard resourceId != nil else { return }
        resourceId = nil
        version = nil
        title = ""
        switch kind {
        case .draft, .send:
            setReplyRecipient(nil)
        case .contact:
            email = nil
            otherEmails = nil
            phone = nil
        default: break
        }
    }

    mutating func changeDeskAccount(to account: DeskAccount?) {
        if let account {
            guard !matchesAccount(provider: account.provider, id: account.accountId) else { return }
        } else if provider == .local { return }
        if provider != .local { clearProviderRecipients() }
        removeDeskSource()
        provider = account?.provider ?? .local
        providerAccountId = account?.accountId
        ids = nil
        destinationId = nil
        alias = nil
        relationship = nil
        importantDate = nil
        if kind == .organize { action = .archive }
        if [.compare, .organize, .summary].contains(kind) { title = kind.title }
        if format == .googleDoc && provider != .google { format = .text }
    }
}

struct DeskEditor: View {
    @ObservedObject var model: DeskModel
    @State private var draft: DeskInput
    @State private var labels: [String: String] = [:]
    @State private var selectedMail: [String: DeskEntry] = [:]
    @State private var error: String?
    @State private var submitting = false
    @State private var pendingAccount: String?
    @State private var discarding = false
    @State private var prepared: DeskItem?
    @State private var recoveredAttachment: DeskItem?
    @State private var resolvingAttachment = false
    @Environment(\.dismiss) private var dismiss
    @Environment(\.scenePhase) private var phase
    @Environment(\.dynamicTypeSize) private var typeSize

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
    private var mailInput: Binding<DeskInput> {
        Binding(get: { draft }, set: { draft = $0.restoringRevisionContacts(from: initial) })
    }
    private var eligible: [DeskAccount] { model.accounts.filter { $0.allows(draft.kind) } }
    private var accountSelection: String {
        guard let id = draft.providerAccountId else { return "" }
        return draft.provider.rawValue + ":" + id
    }
    private var accountLocked: Bool {
        // A private draft has no sender. Choose one before preparing a new send review.
        let choosingSender = initial.kind == .send && initial.provider == .local
        return (initial.id != nil && !choosingSender)
            || (initial.provider == .local && initial.resourceId != nil)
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
            && model.current && !submitting && prepared == nil && phase == .active
    }

    private var selectionValid: Bool {
        if draft.kind == .compare, draft.provider == .local {
            return (draft.ids ?? []).allSatisfy { id in
                model.snapshot?.items.contains(where: { $0.id == id && $0.downloadable }) == true
            }
        }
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
                        Text(hint).font(.footnote).foregroundStyle(Color.primary.opacity(0.72))
                    }
                } else if draft.provider == .local && !accountLocked {
                    if model.loading && eligible.isEmpty {
                        ProgressView("Loading accounts…")
                    } else if eligible.isEmpty {
                        Text(model.partial || model.error != nil
                             ? "Accounts couldn’t be loaded. Return to Desk and try again."
                             : "No connected account has the required access. Manage permissions in Settings → Integrations.")
                    } else {
                        Text("Choose an account to continue.")
                    }
                }
            }
            .gaiaReadableListContent()
            .scrollDismissesKeyboard(.immediately)
            .disabled(submitting)
            .navigationTitle(typeSize.isAccessibilitySize ? "" : draft.kind.title)
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItemGroup(placement: .keyboard) {
                    Spacer()
                    Button("Done") {
                        UIApplication.shared.sendAction(#selector(UIResponder.resignFirstResponder), to: nil, from: nil, for: nil)
                    }
                    .accessibilityIdentifier("desk.dismissKeyboard")
                }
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
            .alert("Discard your edits?", isPresented: $discarding) {
                Button("Discard edits", role: .destructive) { dismiss() }
                Button(dismissing: "Keep editing", role: .cancel)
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
            if accountLocked || revised || (eligible.isEmpty && localAllowed && draft.provider == .local) {
                LabeledContent("Account") {
                    Text(verbatim: account?.name ?? draft.provider.name).fixedSize(horizontal: false, vertical: true)
                }
            } else {
                DeskAccountPicker(
                    title: "Account", accounts: eligible, empty: localAllowed ? "Private in GAIA" : "Choose account",
                    selection: Binding(get: { accountSelection }, set: requestAccount)
                )
                .accessibilityIdentifier("desk.account")
                .disabled(eligible.isEmpty && draft.provider == .local)
                .alert("Switch accounts?", isPresented: Binding(
                    get: { pendingAccount != nil }, set: { if !$0 { pendingAccount = nil } }
                ), presenting: pendingAccount) { selection in
                    Button("Switch accounts", role: .destructive) { selectAccount(selection) }
                    Button(dismissing: "Keep editing", role: .cancel)
                } message: { _ in
                    Text("This clears account-specific selections and private contact details from this form. Saved items stay unchanged.")
                }
            }
            if draft.provider != .local {
                if let id = draft.providerAccountId {
                    LabeledContent("Account ID") { Text(verbatim: id).font(.footnote) }
                }
                if account?.permits(draft) != true {
                    Label("The selected account or required permission is unavailable.", systemImage: "person.crop.circle.badge.exclamationmark")
                }
            }
        } header: {
            if typeSize.isAccessibilitySize {
                Text(draft.kind.title)
                    .font(.title2.bold())
                    .foregroundStyle(Color.primary)
                    .textCase(nil)
                    .fixedSize(horizontal: false, vertical: true)
                    .accessibilityAddTraits(.isHeader)
            }
        } footer: {
            destinationHint.foregroundStyle(Color.primary.opacity(0.72))
        }
    }

    @ViewBuilder private var destinationHint: some View {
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

    @ViewBuilder private var fields: some View {
        switch draft.kind {
        case .contact:
            if let account, account.provider == .google, account.canRead(.contacts) {
                Section("Google contact") {
                    sourcePicker(account, source: .contacts, prompt: "Choose an existing contact")
                    if draft.resourceId != nil {
                        Text("Removing the selection clears this form. The contact in Google stays unchanged.")
                            .font(.footnote).foregroundStyle(.secondary)
                    }
                }
            } else if let account, account.provider == .google {
                Text("To edit an existing Google contact, enable Contacts read access in Integrations.")
                    .font(.footnote).foregroundStyle(.secondary)
            }
            Section("Details") {
                title("Full name")
                if let source = draft.recipientSources?.first {
                    LabeledContent("Linked address") { Text(verbatim: source.email) }
                } else {
                    TextField("Email", text: field(\.email))
                        .deskEmail().accessibilityIdentifier("desk.email")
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
                             : "The original sender stays first. Remove the thread to change the sender or subject.")
                            .font(.footnote)
                            .foregroundStyle(.secondary)
                    }
                }
            }
            DeskMailFields(model: model, input: mailInput, attachments: attachments, resolving: resolvingAttachment)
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
            ForEach(ids.filter { id in !documents.contains(where: { $0.id == id }) }, id: \.self) { id in
                Button(ids.first == id ? "Remove unavailable original" : "Remove unavailable revision") {
                    draft.ids = ids.filter { $0 != id }
                }
            }
            if documents.count < 2 {
                Text("Save at least two private documents in Desk to compare them here.")
                    .foregroundStyle(.secondary)
            }
            ForEach(documents) { document in
                let index = ids.firstIndex(of: document.id)
                Button {
                    draft.ids = index == nil ? ids + [document.id] : ids.filter { $0 != document.id }
                } label: {
                    HStack(spacing: 12) {
                        Image(systemName: index == nil ? "circle" : "checkmark.circle.fill")
                            .foregroundStyle(index == nil ? Color.secondary : Color.accentColor)
                            .accessibilityHidden(true)
                        VStack(alignment: .leading, spacing: 4) {
                            if let index {
                                Text(index == 0 ? "Original" : "Revised").font(.caption.bold()).foregroundStyle(Color.accentColor)
                            }
                            Text(verbatim: document.input.title)
                            Text("\((document.input.format ?? .text).name) · \(document.savedDate)")
                                .font(.caption).foregroundStyle(Color.primary.opacity(0.72))
                        }
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .fixedSize(horizontal: false, vertical: true)
                    }.contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityAddTraits(index == nil ? [] : .isSelected)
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
                    VStack(alignment: .leading, spacing: 4) {
                        if files {
                            Text(ids.first == id ? "Original" : "Revised").font(.caption.bold())
                        }
                        Text(verbatim: labels[id] ?? id)
                        if let message = selectedMail[id], !message.detail.isEmpty {
                            Text(verbatim: message.detail).font(.footnote).foregroundStyle(.secondary)
                        }
                        if let action = draft.action, selectedMail[id]?.allowsOrganization(action) == false {
                            Label("Already in this state. Remove this selection.", systemImage: "info.circle")
                                .font(.caption)
                        }
                    }.fixedSize(horizontal: false, vertical: true)
                    Spacer()
                    Button("Remove", systemImage: "minus.circle", role: .destructive) {
                        draft.ids = ids.filter { $0 != id }
                        selectedMail[id] = nil
                    }
                    .buttonStyle(.borderless).labelStyle(.iconOnly)
                    .accessibilityLabel(Text(verbatim: "Remove " + (labels[id] ?? id)))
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
        } footer: {
            if files { Text("Choose the original first, then the revision.") }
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
            Text(verbatim: labels[id] ?? id).fixedSize(horizontal: false, vertical: true)
            Button("Remove selection") {
                draft.removeDeskSource()
                labels[id] = nil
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
                    if source == .mail { mailInput.wrappedValue.setReplyRecipient(entry.email) }
                }
            }
        }
    }

    private func title(_ prompt: String) -> some View {
        TextField(prompt, text: $draft.title)
            .submitLabel(.done)
            .accessibilityIdentifier("desk.title")
    }

    private func field(_ key: WritableKeyPath<DeskInput, String?>) -> Binding<String> {
        Binding(get: { draft[keyPath: key] ?? "" }, set: { draft[keyPath: key] = $0.isEmpty ? nil : $0 })
    }

    private var hint: String {
        switch draft.kind {
        case .contact: contactHint
        case .draft, .send: mailHint
        case .summary, .organize: "Choose the messages to include."
        case .compare: "Choose two different files."
        case .document: "Enter text and a valid document name without path separators or reserved characters."
        case .folder: "Enter a valid folder name without path separators or reserved characters."
        default: "Select the original and fill out the details."
        }
    }

    private var mailHint: String {
        if draft.title.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty { return "Enter a subject." }
        if (draft.recipientSources?.count ?? 0) > 25 { return "Use up to 25 linked contacts across To, Cc and Bcc." }
        if draft.kind == .send {
            if draft.to?.isEmpty != false { return "Add a recipient in To." }
            if draft.body?.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty != false {
                return "Write a message before reviewing it for sending."
            }
        }
        return "Check the subject and each address. Use each recipient only once across To, Cc and Bcc."
    }

    private var contactHint: String {
        if draft.recipientSources != nil { return "Add a private nickname for this address." }
        if draft.provider == .microsoft, (draft.otherEmails?.count ?? 0) > 2 {
            return "Outlook supports up to three addresses. Remove extra addresses or use a different account."
        }
        return "Include a name and email or phone. Enter each address once, with a primary email first."
    }

    private func requestAccount(_ selection: String) {
        guard !selection.utf8.elementsEqual(accountSelection.utf8) else { return }
        if draft.resourceId != nil || draft.destinationId != nil || draft.ids?.isEmpty == false
            || draft.alias != nil || draft.relationship != nil || draft.importantDate != nil
            || (draft.provider != .local && draft.recipientSources?.contains(where: { $0.provider != .local }) == true) {
            pendingAccount = selection
        } else {
            selectAccount(selection)
        }
    }

    private func selectAccount(_ selection: String) {
        guard !accountLocked, !revised, !submitting else { return }
        let next = eligible.first { $0.id.utf8.elementsEqual(selection.utf8) }
        guard next != nil || selection.isEmpty else { return }
        draft.changeDeskAccount(to: next)
        labels.removeAll()
        selectedMail.removeAll()
    }

    private func prepare() async {
        guard ready else { return }
        submitting = true
        defer { submitting = false }
        do {
            let request = draft
            try await model.verifyMailbox(request)
            guard model.current, phase == .active, draft == request, attachmentAvailable, selectionValid,
                  request.provider == .local || account?.permits(request) == true else { return }
            let item = try await model.api.prepare(request)
            guard model.current else { return }
            if phase == .active { onReady(item) } else { prepared = item }
        } catch DeskError.unavailable {
            error = "Check the original mailbox and its permissions in Integrations. Your edits are still here."
        } catch NetworkError.apiError(429, _, _), NetworkError.httpError(429, _) {
            error = "Too many requests. Your edits are still here. Wait a few minutes before trying again."
        } catch NetworkError.apiError(422, _, _), NetworkError.httpError(422, _) {
            error = "This selection can’t be changed safely. Check the format, permissions and destination or make a private copy."
        } catch NetworkError.apiError(409, _, _), NetworkError.apiError(412, _, _),
                NetworkError.httpError(409, _), NetworkError.httpError(412, _) {
            error = "Something changed on another device or at the provider. Your edits are still here. Check the current version before trying again."
        } catch {
            self.error = deskProviderHint(error)
                ?? "Check your access, required fields and selections. If the connection was interrupted, check Desk for a pending review before retrying."
        }
    }
}
