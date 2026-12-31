import GaiaSDK
import SwiftUI
import UniformTypeIdentifiers

/// The final confirmation belongs to the account and revision seen on the review screen.
struct DeskConfirmation {
    let item: DeskItem
    let account: DeskAccount?

    var title: String {
        switch item.input.kind {
        case .send: "Send this email now?"
        case .draft: "Save this draft?"
        case .edit: "Replace the document text?"
        default: item.button + "?"
        }
    }

    var message: String {
        let input = item.input
        var lines = [account?.name ?? input.provider.name, input.title, "Revision \(item.revision)"]
        switch input.kind {
        case .send:
            for (name, recipients) in [("To", input.to), ("Cc", input.cc), ("Bcc", input.bcc)] {
                guard let recipients, !recipients.isEmpty else { continue }
                let value = recipients.count <= 3 ? recipients.joined(separator: ", ") : "\(recipients.count) recipients"
                lines.append(name + " · " + value)
            }
            if input.attachmentId != nil { lines.append("Includes the reviewed attachment.") }
        case .draft: lines.append("No email will be sent.")
        case .edit: lines.append("The current text will be replaced. Formatting may change.")
        default: break
        }
        return lines.joined(separator: "\n")
    }
}

struct DeskReview: View {
    @ObservedObject var model: DeskModel
    let itemID: String
    let onReplacement: (String) -> Void
    @Environment(\.scenePhase) private var phase
    @State private var item: DeskItem?
    @State private var editor: DeskEditorRoute?
    @State private var confirming: DeskConfirmation?
    @State private var loading = false
    @State private var submission: Task<Void, Never>?
    @State private var expired = false
    @State private var request = UUID()
    @State private var problem: String?
    @State private var download: DeskExport?
    @State private var preparingCopy = false
    @State private var exporting = false
    @State private var downloadFailed = false

    private struct Refresh: Equatable {
        let phase: ScenePhase
        let id: String
    }

    private var reviewForm: some View {
        Form {
            if phase == .active && model.current {
                content
            }
        }
        .gaiaReadableListContent()
        .navigationTitle("Desk review")
        .navigationBarTitleDisplayMode(.inline)
        .privacySensitive()
        .refreshable {
            guard submission == nil else { return }
            async let accounts: Void = model.load()
            await refresh()
            await accounts
        }
    }

    private var activeReview: some View {
        reviewForm
            .task(id: phase) {
                // A direct voice or chat link can open before the Desk list has loaded.
                if phase == .active, model.snapshot == nil { await model.load() }
            }
            .task(id: Refresh(phase: phase, id: itemID)) {
                if phase == .active {
                    await refresh()
                } else {
                    interrupt()
                    item = nil
                    download = nil
                }
            }
            .onDisappear { interrupt() }
            .task(id: item?.expiration) { await monitorExpiration() }
    }

    private func monitorExpiration() async {
        expired = false
        guard let deadline = item?.expiration, item?.status == "pending" else { return }
        if deadline > Date() {
            do { try await Task.sleep(for: .seconds(deadline.timeIntervalSinceNow)) }
            catch { return }
        }
        guard !Task.isCancelled, item?.status == "pending", item?.expiration == deadline else { return }
        confirming = nil
        expired = true
    }

    private var reviewWithDecisions: some View {
        activeReview
            .sheet(item: $editor) { route in
                DeskEditor(model: model, input: route.input) { prepared in
                    editor = nil
                    if prepared.id != itemID { onReplacement(prepared.id) }
                    item = prepared
                    problem = nil
                    request = UUID()
                    loading = false
                    Task { await model.load() }
                }
            }
            .alert(confirming?.title ?? "Confirm this change?", isPresented: Binding<Bool>(
                get: { confirming != nil }, set: { if !$0 { confirming = nil } }
            ), presenting: confirming) { reviewed in
                Button(reviewed.item.button, role: reviewed.item.input.kind == .edit ? .destructive : nil) {
                    submit(.approve, reviewed: reviewed)
                }
                .accessibilityIdentifier("desk.confirm")
                Button(dismissing: "Go back", role: .cancel)
            } message: { reviewed in
                Text(verbatim: reviewed.message)
            }
    }

    var body: some View {
        reviewWithDecisions
            .fileExporter(isPresented: $exporting, document: download, contentType: download?.type ?? .data,
                          defaultFilename: download?.filename) { result in
                download = nil
                if case .failure(let error) = result, (error as? CocoaError)?.code != .userCancelled {
                    downloadFailed = true
                }
            }
            .alert("Couldn’t export this document", isPresented: $downloadFailed) {
                Button(dismissing: "OK")
            }
    }

    @ViewBuilder private var content: some View {
        if loading || submission != nil {
            ProgressView(submission != nil ? "Checking status…" : "Loading review…")
        } else if let problem {
            Section {
                Label(problem, systemImage: "exclamationmark.triangle")
                Button("Check status") { Task { await refresh() } }
            }
        } else if let item, item.id == itemID {
            Section {
                Label(reviewTitle(item), systemImage: item.input.kind.symbol).font(.headline)
                Text(verbatim: item.input.title).font(.title3.bold()).textSelection(.enabled)
                    .fixedSize(horizontal: false, vertical: true).accessibilityAddTraits(.isHeader)
                Text("\(item.stateLabel) · Revision \(item.revision)").foregroundStyle(.secondary)
                if let date = item.expiration, item.status == "pending" {
                    Text(expired || date <= Date() ? "Expired \(DeskItem.localTimestamp(date))" : "Expires \(DeskItem.localTimestamp(date))")
                        .font(.footnote)
                }
                if let result = item.result {
                    Text(verbatim: result).textSelection(.enabled).fixedSize(horizontal: false, vertical: true)
                }
            }
            DeskPreview(item: item, account: model.account(for: item.input), snapshot: model.snapshot)
            originalMessages(item)
            switch item.status {
            case "pending":
                reviewButtons(item)
            case "unknown", "dispatching":
                Section {
                    Text("Check the provider before starting another action. GAIA won’t repeat an uncertain change.")
                    Button("Check status") { Task { await refresh() } }
                }
            case "completed":
                completion(item)
            default:
                EmptyView()
            }
        }
    }

    private func reviewTitle(_ reviewed: DeskItem) -> String {
        guard reviewed.input.kind.isEmail, reviewed.reviewable(at: Date()) else { return reviewed.input.kind.title }
        return reviewed.input.kind == .send ? "Email ready for review" : "Draft ready for review"
    }

    @ViewBuilder private func originalMessages(_ reviewed: DeskItem) -> some View {
        let ids = reviewed.input.originalMessageIDs
        if !ids.isEmpty, let account = model.account(for: reviewed.input), account.canRead(.mail) {
            Section(ids.count == 1 ? "Original message" : "Original messages") {
                ForEach(ids.indices, id: \.self) { index in
                    DeskMessageLink(model: model, account: account, messageID: ids[index],
                                    position: ids.count > 1 ? index + 1 : nil)
                }
            }
        }
    }

    private func reviewButtons(_ reviewed: DeskItem) -> some View {
        let account = model.account(for: reviewed.input)
        let available = DeskAccount.permitsReview(reviewed.input, account: account, connected: model.accounts)
        let timedOut = expired || reviewed.expiration.map { $0 <= Date() } == true
        return Section {
            if timedOut {
                Label("Prepare a new request to make this change.", systemImage: "clock.badge.exclamationmark")
            } else if !reviewed.reviewable(at: Date()) {
                Text("This version can’t review all the details. Refresh or prepare a new request.")
            } else {
                if available {
                    Button(reviewed.button) { confirming = DeskConfirmation(item: reviewed, account: account) }
                        .accessibilityIdentifier("desk.approve")
                    Button(reviewed.input.kind.isEmail ? "Edit" : "Edit and review again", systemImage: "pencil") {
                        edit(reviewed)
                    }
                    .accessibilityIdentifier("desk.edit")
                } else if model.loading {
                    ProgressView("Checking connected accounts…")
                } else {
                    Text("Check access to the original account and any linked contacts in Settings → Integrations.")
                        .foregroundStyle(.secondary)
                    Button("Check access again", systemImage: "arrow.clockwise") {
                        Task { await model.load() }
                    }
                }
                if reviewed.input.kind.isEmail { mailConversion(reviewed, account: account) }
            }
            if !timedOut {
                Button(reviewed.input.kind.isEmail ? "Discard" : "Cancel request", role: .destructive) {
                    submit(.cancel, reviewed: DeskConfirmation(item: reviewed, account: account))
                }
                .accessibilityIdentifier("desk.discard")
            }
        } footer: {
            if reviewed.input.kind == .draft {
                Text("Saving a draft doesn’t send email. Sending requires a separate review.")
            } else {
                Text("Only this revision can be approved. Changes on another device require a new review.")
            }
        }
    }

    @ViewBuilder private func mailConversion(_ reviewed: DeskItem, account: DeskAccount?) -> some View {
        let save = reviewed.input.kind == .send
        let action: DeskKind = save ? .draft : .send
        if let replacement = reviewed.revisionInput(at: Date(), mailKind: action) {
            let available = replacement.provider == .local
                ? model.accounts.contains { $0.allows(.send) }
                : account?.permits(replacement) == true
            if available {
                Button(save ? "Save as draft instead" : "Prepare to send", systemImage: action.symbol) {
                    edit(reviewed, mailKind: action)
                }
                .accessibilityHint("Review the new version before confirming. Nothing is sent or saved yet.")
                .accessibilityIdentifier("desk.convertMail")
            }
        }
    }

    private func edit(_ reviewed: DeskItem, mailKind: DeskKind? = nil) {
        guard model.current, phase == .active, !loading, submission == nil, item == reviewed, itemID == reviewed.id,
              let input = reviewed.revisionInput(at: Date(), mailKind: mailKind) else { return }
        confirming = nil
        editor = DeskEditorRoute(input: input)
    }

    @ViewBuilder private func completion(_ item: DeskItem) -> some View {
        if item.downloadable {
            Section {
                Button("Save a copy to Files", systemImage: "square.and.arrow.down") {
                    Task { await export(item) }
                }
                .disabled(preparingCopy || exporting)
                if preparingCopy { ProgressView("Preparing copy…") }
                if let copy = item.documentCopy {
                    Button("Revise or save to a drive", systemImage: "doc.on.doc") {
                        editor = DeskEditorRoute(input: copy)
                    }
                    .accessibilityIdentifier("desk.documentCopy")
                }
                if let draft = item.attachedDraft {
                    Button("Draft email with attachment", systemImage: "paperclip") {
                        editor = DeskEditorRoute(input: draft)
                    }
                    .accessibilityIdentifier("desk.attachedDraft")
                }
            } footer: {
                Text("The original stays private. Saving a draft and sending email are separate decisions.")
            }
        }
        if item.input.kind == .draft {
            Section {
                if item.input.provider != .local {
                    if let account = model.account(for: item.input), account.canRead(.mail), account.permits(item.input) {
                        DeskMailboxCheck(model: model, item: item)
                            .id(item.id)
                    } else {
                        Text("Checking the saved draft requires mail read and draft access to the original account.")
                            .font(.footnote).foregroundStyle(.secondary)
                    }
                }
                if let copy = item.separateDraft,
                   copy.provider == .local || model.account(for: copy)?.permits(copy) == true {
                    Button("Edit as a new draft", systemImage: "square.and.pencil") {
                        editor = DeskEditorRoute(input: copy)
                    }
                    .accessibilityIdentifier("desk.draftCopy")
                }
                if let copy = item.emailCopy {
                    if copy.provider == .local || model.account(for: copy)?.permits(copy) == true {
                        Button("Prepare a separate email", systemImage: "paperplane") {
                            editor = DeskEditorRoute(input: copy)
                        }
                    } else {
                        Label("Reconnect the original mailbox and enable sending in Integrations. Replies also need mail read access.",
                              systemImage: "person.crop.circle.badge.exclamationmark")
                    }
                } else {
                    Text("This draft is missing details. Ask GAIA to prepare a new email.")
                }
            } footer: {
                Text("Start from the text you reviewed here. Any draft in a mailbox remains there. Later edits in your mail app aren’t included.")
            }
        }
    }

    private func refresh() async {
        guard submission == nil, model.current, phase == .active else { return }
        confirming = nil
        let token = UUID()
        request = token
        loading = true
        defer { if request == token { loading = false } }
        do {
            let fresh = try await model.api.item(itemID)
            guard token == request, model.current, !Task.isCancelled else { return }
            item = fresh
            problem = nil
        } catch {
            guard token == request, model.current, !Task.isCancelled else { return }
            item = nil
            problem = "Couldn’t load the latest review. It may no longer be available."
        }
    }

    private func interrupt() {
        request = UUID()
        confirming = nil
        submission?.cancel()
        submission = nil
    }

    private func submit(_ decision: DeskDecision, reviewed: DeskConfirmation) {
        guard model.current, phase == .active, submission == nil, !loading, problem == nil,
              itemID == reviewed.item.id, item == reviewed.item else { return }
        let token = UUID()
        request = token
        submission = Task {
            await decide(decision, reviewed: reviewed, token: token)
            guard token == request, model.current, !Task.isCancelled else { return }
            // A slow, unrelated provider must not hide the receipt.
            submission = nil
            await model.load()
        }
    }

    private func decide(_ decision: DeskDecision, reviewed: DeskConfirmation, token: UUID) async {
        guard token == request, model.current, !Task.isCancelled else { return }
        if decision == .approve {
            do {
                try await model.verifyAccess(reviewed.item.input, reviewedAccount: reviewed.account)
            } catch {
                guard token == request, model.current, !Task.isCancelled else { return }
                problem = "Couldn’t verify access to the original account. Nothing was submitted. Check Integrations and refresh."
                return
            }
        }
        guard token == request, model.current, !Task.isCancelled, item == reviewed.item else { return }
        do {
            let receipt = try await model.api.decide(decision, reviewed: reviewed.item)
            guard token == request, model.current, !Task.isCancelled else { return }
            item = receipt
        } catch {
            guard token == request, model.current, !Task.isCancelled else { return }
            switch error {
            case DeskError.staleReview, DeskError.unavailable,
                 NetworkError.apiError(409, _, _), NetworkError.apiError(412, _, _),
                 NetworkError.httpError(409, _), NetworkError.httpError(412, _):
                problem = "This review changed or is no longer available. Check its status before continuing."
            default:
                problem = "The outcome couldn’t be confirmed. Check its status before trying again."
            }
            item = nil
        }
    }

    private func export(_ item: DeskItem) async {
        guard !preparingCopy, !exporting, self.item == item, model.current, phase == .active else { return }
        preparingCopy = true
        defer { preparingCopy = false }
        let token = request
        do {
            let data = try await model.api.download(item)
            guard model.current, phase == .active, request == token, self.item == item else { return }
            download = DeskExport(input: item.input, data: data)
            exporting = true
        } catch {
            guard model.current, request == token else { return }
            downloadFailed = true
        }
    }
}

/// Resolve only after a tap. Switching rows or leaving the screen cancels the opening request.
struct DeskMessageLink: View {
    @ObservedObject var model: DeskModel
    let account: DeskAccount
    let messageID: String
    var position: Int?
    @Environment(\.openURL) private var openURL
    @Environment(\.scenePhase) private var phase
    @Environment(\.isEnabled) private var enabled
    @State private var request: UUID?
    @State private var failed = false

    private var mailbox: String { account.provider == .google ? "Gmail" : "Outlook" }
    private var title: String {
        if request != nil { return "Opening \(mailbox)…" }
        if let position { return "Open message \(position) in \(mailbox)" }
        return "Open in \(mailbox)"
    }

    var body: some View {
        if account.canRead(.mail), !messageID.isEmpty {
            Button {
                failed = false
                request = UUID()
            } label: {
                Label(title, systemImage: "arrow.up.right.square")
                    .frame(minHeight: 44).contentShape(Rectangle())
            }
            .buttonStyle(.borderless)
            .disabled(request != nil || phase != .active || !model.current)
            .accessibilityIdentifier("desk.originalMessage")
            .task(id: request) {
                guard let token = request else { return }
                await open(token)
            }
            .onChange(of: account) { _, _ in reset() }
            .onChange(of: messageID) { _, _ in reset() }
            .onChange(of: phase) { _, next in if next != .active { reset() } }
            .onChange(of: enabled) { _, next in if !next { reset() } }
            .onDisappear { reset() }
            if failed {
                Label("Couldn’t open this message. Check your \(mailbox) access or open it in your mail app.",
                      systemImage: "exclamationmark.triangle")
                    .font(.footnote).foregroundStyle(.secondary)
            }
        }
    }

    private func reset() {
        request = nil
        failed = false
    }

    private func open(_ token: UUID) async {
        do {
            let url = try await model.messageLink(account: account, messageID: messageID)
            guard token == request, !Task.isCancelled, model.current, phase == .active, enabled else { return }
            openURL(url) { accepted in
                guard token == request else { return }
                request = nil
                failed = !accepted
            }
        } catch {
            guard token == request, !Task.isCancelled else { return }
            request = nil
            failed = true
        }
    }
}

private struct DeskMailboxCheck: View {
    @ObservedObject var model: DeskModel
    let item: DeskItem
    @State private var request: UUID?
    @State private var status: DeskDraftStatus?

    var body: some View {
        Button("Check mailbox for changes", systemImage: "arrow.clockwise") { request = UUID() }
            .disabled(request != nil)
            .task(id: request) {
                guard let token = request else { return }
                status = nil
                let response = try? await model.api.checkDraft(item)
                guard !Task.isCancelled, model.current, token == request else { return }
                status = response ?? .unavailable
                request = nil
            }
        if request != nil {
            ProgressView("Checking saved version…")
        } else if let status {
            switch status {
            case .unchanged:
                Label("The mailbox draft matched at the last check.", systemImage: "checkmark.circle")
            case .changed:
                Label("The mailbox draft changed. Check your mail app before using this earlier copy.",
                      systemImage: "exclamationmark.triangle")
            case .unavailable:
                Label("Couldn’t verify the mailbox draft. Check your mail app.", systemImage: "info.circle")
            }
        }
    }
}

private struct DeskPreview: View {
    let item: DeskItem
    let account: DeskAccount?
    let snapshot: DeskSnapshot?
    private var input: DeskInput { item.input }

    /// Use only same-owner, immutable private documents to explain references. Keep the exact ID visible.
    private func document(_ id: String?) -> String? {
        guard let id, let record = snapshot?.items.first(where: { $0.id == id && $0.downloadable }) else { return id }
        return record.input.title + "\n" + id
    }

    var body: some View {
        Section(input.kind.isEmail ? "Email" : "Account and content") {
            if input.kind.isEmail {
                field(input.kind == .send ? "From" : "Save to", account?.name ?? input.provider.name)
            } else {
                field("Provider", input.provider.name)
                field("Account", account?.label)
            }
            field("Email", input.email)
            field("Other addresses", input.otherEmails?.joined(separator: "\n"))
            field("Relationship", input.relationship)
            field("Important date", input.importantDate)
            field("Phone", input.phone)
            field("Nickname", input.alias)
            field("To", input.to?.joined(separator: "\n"))
            field("Cc", input.cc?.joined(separator: "\n"))
            field("Bcc · Hidden recipients", input.bcc?.joined(separator: "\n"))
            field("Format", input.format?.name)
            field("Action", input.action?.title)
            field(input.kind.isEmail ? "Message" : "Content", input.body)
            if let attachment = input.attachmentId {
                field("Attachment", document(attachment))
            }
            field("Suggested email subject", input.replySubject)
            field("Suggested message · not sent", input.replyBody)
        }
        Section("Review details") {
            field("Destination", input.destinationId)
            if input.kind == .compare, input.provider == .local, let ids = input.ids, ids.count == 2 {
                field("Original document", document(ids[0]))
                field("Revised document", document(ids[1]))
            } else {
                field("Selected items", input.ids?.joined(separator: "\n"))
            }
            field("Private original", document(input.sourceDocumentId))
            ForEach(item.details.indices, id: \.self) { index in
                Text(verbatim: item.details[index]).textSelection(.enabled)
                    .fixedSize(horizontal: false, vertical: true)
            }
            if input.kind.isEmail, input.providerAccountId != nil || input.recipientSources != nil {
                DisclosureGroup("Verification details") { references }
            } else {
                references
            }
        }
    }

    @ViewBuilder private var references: some View {
        field("Account ID", input.providerAccountId)
        if let recipients = input.recipientSources {
            ForEach(recipients.indices, id: \.self) { index in
                let entry = recipients[index]
                let label = input.kind.isEmail ? input.recipientLabel(for: entry) + " · Contact source" : "Contact source"
                field(label, [entry.email, entry.provider.name, entry.providerAccountId, entry.id,
                              entry.version].compactMap { $0 }.joined(separator: "\n"))
            }
        }
        field("Original", input.resourceId)
        field("Version", input.version)
    }

    @ViewBuilder private func field(_ name: String, _ value: String?) -> some View {
        if let value, !value.isEmpty {
            VStack(alignment: .leading, spacing: 5) {
                Text(name).font(.subheadline.weight(.medium)).foregroundStyle(.secondary)
                Text(verbatim: value).textSelection(.enabled)
            }
            .lineLimit(nil)
            .fixedSize(horizontal: false, vertical: true)
            .accessibilityElement(children: .contain)
        }
    }
}

private struct DeskExport: FileDocument {
    let data: Data
    let filename: String
    let type: UTType
    static var readableContentTypes: [UTType] { [.data] }

    init(input: DeskInput, data: Data) {
        self.data = data
        let suffix = if input.format == .docx {
            "docx"
        } else if input.format == .markdown { "md" } else { "txt" }
        type = UTType(filenameExtension: suffix) ?? .data
        let name = GoogleDownloadLink.safeFileName(input.title)
        filename = name.lowercased().hasSuffix("." + suffix) ? name : name + "." + suffix
    }

    init(configuration _: ReadConfiguration) throws { throw CocoaError(.fileReadUnsupportedScheme) }

    func fileWrapper(configuration _: WriteConfiguration) throws -> FileWrapper {
        FileWrapper(regularFileWithContents: data)
    }
}
