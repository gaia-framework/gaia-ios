import GaiaSDK
import SwiftUI
import UniformTypeIdentifiers

struct DeskReview: View {
    @ObservedObject var model: DeskModel
    let itemID: String
    let onReplacement: (String) -> Void
    @Environment(\.scenePhase) private var phase
    @State private var item: DeskItem?
    @State private var editor: DeskEditorRoute?
    @State private var confirming: DeskItem?
    @State private var loading = false
    @State private var submitting = false
    @State private var request = UUID()
    @State private var problem: String?
    @State private var download: DeskExport?
    @State private var exporting = false
    @State private var downloadFailed = false

    private struct Refresh: Equatable {
        let phase: ScenePhase
        let id: String
    }

    var body: some View {
        Form {
            if phase == .active && model.current {
                content
            }
        }
        .navigationTitle("Desk review")
        .navigationBarTitleDisplayMode(.inline)
        .privacySensitive()
        .refreshable { await refresh() }
        .task(id: phase) {
            // A direct voice or chat link can open before the Desk list has loaded.
            if phase == .active, model.snapshot == nil { await model.load() }
        }
        .task(id: Refresh(phase: phase, id: itemID)) {
            if phase == .active {
                await refresh()
            } else {
                confirming = nil
                download = nil
                item = nil
            }
        }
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
        .confirmationDialog("Confirm this change?", isPresented: Binding(
            get: { confirming != nil }, set: { if !$0 { confirming = nil } }
        ), titleVisibility: .visible, presenting: confirming) { reviewed in
            Button(reviewed.button) { Task { await decide(.approve, reviewed: reviewed) } }
                .accessibilityIdentifier("desk.confirm")
            Button("Go back", role: .cancel) {}
        } message: { reviewed in
            Text(verbatim: reviewed.input.title + "\n" + (model.account(for: reviewed.input)?.name ?? reviewed.input.provider.name))
        }
        .fileExporter(isPresented: $exporting, document: download, contentType: download?.type ?? .data,
                      defaultFilename: download?.filename) { result in
            download = nil
            if case .failure = result { downloadFailed = true }
        }
        .alert("Couldn’t export this document", isPresented: $downloadFailed) {
            Button("OK") {}
        }
    }

    @ViewBuilder private var content: some View {
        if loading || submitting {
            ProgressView(submitting ? "Checking status…" : "Loading review…")
        } else if let problem {
            Section {
                Label(problem, systemImage: "exclamationmark.triangle")
                Button("Check status") { Task { await refresh() } }
            }
        } else if let item {
            Section {
                Label(item.input.kind.title, systemImage: item.input.kind.symbol).font(.headline)
                Text(verbatim: item.input.title).font(.title3.bold()).textSelection(.enabled)
                Text("\(item.stateLabel) · Revision \(item.revision)").foregroundStyle(.secondary)
                if let date = item.expiration, item.status == "pending" {
                    Text("Expires \(date.formatted(date: .abbreviated, time: .shortened))")
                        .font(.footnote)
                }
                if let result = item.result {
                    Text(verbatim: result).textSelection(.enabled)
                }
            }
            DeskPreview(item: item, account: model.account(for: item.input))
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

    private func reviewButtons(_ reviewed: DeskItem) -> some View {
        let account = model.account(for: reviewed.input)
        let available = reviewed.input.provider == .local || account?.permits(reviewed.input) == true
        return Section {
            if available && reviewed.reviewable(at: Date()) {
                Button(reviewed.button) { confirming = reviewed }
                    .accessibilityIdentifier("desk.approve")
                Button("Edit and review again") {
                    var input = reviewed.input
                    input.id = reviewed.id
                    input.revision = reviewed.revision
                    editor = DeskEditorRoute(input: input)
                }
            } else if !available && model.loading {
                ProgressView("Checking connected accounts…")
            } else {
                Text("The review is incomplete, expired or missing access. Refresh or prepare a new request.")
                    .foregroundStyle(.secondary)
            }
            Button("Cancel request", role: .destructive) {
                Task { await decide(.cancel, reviewed: reviewed) }
            }
        } footer: {
            Text("Only this revision can be approved. Changes on another device require a new review.")
        }
    }

    @ViewBuilder private func completion(_ item: DeskItem) -> some View {
        if item.downloadable {
            Section {
                Button("Save a copy to Files", systemImage: "square.and.arrow.down") {
                    Task { await export(item) }
                }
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
                    Text("This draft is missing details needed to create a new email. Start a new message from Desk.")
                }
            } footer: {
                Text("Start from the text you reviewed here. Any draft in a mailbox remains there. Later edits in your mail app aren’t included.")
            }
        }
    }

    private func refresh() async {
        guard !submitting, phase == .active else { return }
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
            guard token == request else { return }
            item = nil
            problem = "Couldn’t load the latest review. It may no longer be available."
        }
    }

    private func decide(_ decision: DeskDecision, reviewed: DeskItem) async {
        guard model.current, phase == .active, !submitting, !loading, problem == nil, item == reviewed else { return }
        submitting = true
        defer { submitting = false }
        do {
            if decision == .approve {
                do {
                    try await model.verifyMailbox(reviewed.input)
                } catch {
                    problem = "Couldn’t verify the original mailbox or its permissions. Nothing was submitted. Check Integrations and refresh."
                    await model.load()
                    return
                }
                guard phase == .active, model.current, item == reviewed else {
                    problem = "Review interrupted. Nothing was submitted. Check the current status before continuing."
                    return
                }
            }
            let receipt = try await model.api.decide(decision, reviewed: reviewed)
            guard model.current else { return }
            item = receipt
        } catch DeskError.staleReview {
            problem = "The review changed. Nothing was submitted from this device. Reload before making a decision."
            item = nil
        } catch {
            problem = "The outcome couldn’t be confirmed. Check its status before trying again."
            item = nil
        }
        await model.load()
    }

    private func export(_ item: DeskItem) async {
        do {
            let data = try await model.api.download(item)
            guard model.current, phase == .active else { return }
            download = DeskExport(input: item.input, data: data)
            exporting = true
        } catch {
            downloadFailed = true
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
    private var input: DeskInput { item.input }

    var body: some View {
        Section("Account and content") {
            field("Provider", input.provider.name)
            field("Account", account?.label)
            field("Account ID", input.providerAccountId)
            field("Email", input.email)
            field("Other addresses", input.otherEmails?.joined(separator: "\n"))
            field("Relationship", input.relationship)
            field("Important date", input.importantDate)
            field("Phone", input.phone)
            field("Nickname", input.alias)
            field("To", input.to?.joined(separator: "\n"))
            if let recipients = input.recipientSources {
                ForEach(recipients.indices, id: \.self) { index in
                    let entry = recipients[index]
                    field("Contact source", [entry.email, entry.provider.name, entry.providerAccountId, entry.id,
                                             entry.version].compactMap { $0 }.joined(separator: "\n"))
                }
            }
            field("Cc", input.cc?.joined(separator: "\n"))
            field("Bcc · Hidden recipients", input.bcc?.joined(separator: "\n"))
            field("Format", input.format?.name)
            field("Action", input.action?.title)
            field("Content", input.body)
            field("Suggested email subject", input.replySubject)
            field("Suggested message · not sent", input.replyBody)
        }
        Section("Source and destination") {
            field("Original", input.resourceId)
            field("Version", input.version)
            field("Destination", input.destinationId)
            field("Selected items", input.ids?.joined(separator: "\n"))
            field("Attachment", input.attachmentId)
            field("Private original", input.sourceDocumentId)
            ForEach(item.details.indices, id: \.self) { index in
                Text(verbatim: item.details[index]).textSelection(.enabled)
            }
        }
    }

    @ViewBuilder private func field(_ name: String, _ value: String?) -> some View {
        if let value, !value.isEmpty {
            VStack(alignment: .leading, spacing: 5) {
                Text(name).font(.caption).foregroundStyle(.secondary)
                Text(verbatim: value).textSelection(.enabled)
            }
            .fixedSize(horizontal: false, vertical: true)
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
        let suffix = input.format == .docx ? "docx" : input.format == .markdown ? "md" : "txt"
        type = UTType(filenameExtension: suffix) ?? .data
        let name = GoogleDownloadLink.safeFileName(input.title)
        filename = name.lowercased().hasSuffix("." + suffix) ? name : name + "." + suffix
    }

    init(configuration: ReadConfiguration) throws { throw CocoaError(.fileReadUnsupportedScheme) }

    func fileWrapper(configuration: WriteConfiguration) throws -> FileWrapper {
        FileWrapper(regularFileWithContents: data)
    }
}
