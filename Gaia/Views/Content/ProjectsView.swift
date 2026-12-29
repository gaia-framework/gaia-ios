import GaiaSDK
import SwiftUI
import UniformTypeIdentifiers

struct ProjectsView: View {
    let services: ServiceBundle
    let projectID: String?
    let openCreated: (GaiaTabShellView.MoreRoute) -> Void

    @Environment(\.dismiss) private var dismiss
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize
    @Environment(\.scenePhase) private var scenePhase
    @State private var loaded = false
    @State private var entryRequestID: UUID?
    @State private var entriesLoaded = false
    @State private var loadError: String?
    @State private var projects = [GaiaProject]()
    @State private var selected: GaiaProject?
    @State private var chats = [ProjectChat]()
    @State private var entries = [ProjectEntry]()
    @State private var assistants = [Assistant]()
    @State private var models = [IdentifiableModel]()
    @State private var section = "Chats"
    @State private var sheet: Sheet?
    @State private var managed: ProjectEntry?
    @State private var destination: String?
    @State private var removing = false
    @State private var moving = false
    @State private var export: ProjectOriginal?
    @State private var exporting = false
    @State private var importing = false
    @State private var deleting = false
    @State private var detach: ProjectChat?
    @State private var busy = false
    @State private var error: String?
    @State private var authority = OAuthCredentialState.shared.snapshot().authority

    private enum Sheet: String, Identifiable {
        case editor, chat, move, memory
        var id: String { rawValue }
    }

    private var api: ProjectsService { services.projectsService }

    @ToolbarContentBuilder
    private var projectToolbar: some ToolbarContent {
        ToolbarItem(placement: .primaryAction) {
            if projectID == nil {
                Button("New project", systemImage: "folder.badge.plus") { present(.editor) }
                    .disabled(busy)
            } else if let project = selected {
                Menu {
                    NavigationLink {
                        InsightsView(services: services, scope: InsightScope(projectId: project.id))
                    } label: { Label("Insights", systemImage: "lightbulb") }
                    Button("Settings", systemImage: "gear") { present(.editor) }
                    Button(project.pinned ? "Unpin" : "Pin", systemImage: "pin") {
                        run { try await api.pin(project); try await select(project.id) }
                    }
                    Button("Delete project", systemImage: "trash", role: .destructive) { deleting = true }
                } label: { Label("Project actions", systemImage: "ellipsis.circle") }.disabled(busy)
            }
        }
    }

    var body: some View {
        List {
            if let loadError {
                VStack(alignment: .leading, spacing: 8) {
                    Text(loadError)
                    Button("Try again") { Task { await refresh() } }
                }
            }
            if let project = selected {
                projectSections(project)
                if section == "Chats" { chatRows(project) } else { contextRows(project) }
            } else if projectID == nil {
                projectList
            }
        }
        .gaiaReadableListContent()
        .disabled(busy)
        .navigationTitle(selected?.name ?? (projectID == nil ? "Projects" : "Project"))
        .toolbar { projectToolbar }
        .overlay { if busy { ProgressView().accessibilityLabel("Loading projects") } }
        .task { await refresh() }
        .refreshable { await refresh() }
        .task(id: section) {
            guard selected != nil else { return }
            loadError = nil
            guard section != "Chats" else { return }
            entries = []
            entriesLoaded = false
            do { try await loadEntries() }
            catch is CancellationError { /* Cancellation needs no error message. */ }
            catch { if !Task.isCancelled { loadError = error.localizedDescription } }
        }
        .task(id: hasPendingReferences) {
            guard hasPendingReferences else { return }
            do {
                while hasPendingReferences {
                    try await Task.sleep(for: .seconds(3))
                    if !busy { try await loadEntries() }
                }
            } catch {
                if !Task.isCancelled { loadError = error.localizedDescription }
            }
        }
        .alert("Projects", isPresented: Binding(get: { error != nil }, set: { if !$0 { error = nil } })) {
            Button("OK") { error = nil }
        } message: { Text(error ?? "") }
        .confirmationDialog("Delete project?", isPresented: $deleting) {
            if let project = selected { Button("Delete project", role: .destructive) {
                run { try await api.delete(project); try checkAccount(); dismiss() }
            } }
        } message: { Text("Default-project chats are kept. Move project memories, references and any Project-only chats first.") }
        .confirmationDialog("Move chat out of this project?", isPresented: Binding(get: { detach != nil }, set: { if !$0 { detach = nil } })) {
            if let chat = detach { Button("Move to personal chats") {
                run { try await api.move(chat, to: nil); try await select(selected?.id) }
            } }
        } message: { Text("Future messages use ordinary chat context. Existing messages stay in the chat.") }
        .fileExporter(isPresented: $exporting, document: export, contentType: .data, defaultFilename: managed?.title) { result in
            export = nil
            if case .failure(let failure) = result, (failure as NSError).code != NSUserCancelledError { error = failure.localizedDescription }
        }
        .fileImporter(isPresented: $importing, allowedContentTypes: [.pdf, .plainText, UTType(filenameExtension: "md") ?? .text]) { result in
            guard let project = selected else { return }
            switch result {
            case .success(let url):
                run { try await api.upload(url, project: project); try await loadEntries() }
            case .failure(let failure):
                let error = failure as NSError
                if !(error.domain == NSCocoaErrorDomain && error.code == NSUserCancelledError) {
                    self.error = failure.localizedDescription
                }
            }
        }
        .sheet(item: $sheet) { kind in
            ProjectForm(title: formTitle(kind), kind: kind.rawValue, project: selected, assistants: assistants, models: models,
                        chats: chats.filter { $0.projectId != selected?.id }) { values in
                guard OAuthCredentialState.shared.snapshot().authority == authority else { throw CancellationError() }
                switch kind {
                case .editor:
                    let saved = try await api.save(selected, name: values.name, instructions: values.instructions, mode: values.mode, assistant: values.assistant.isEmpty ? nil : values.assistant)
                    try checkAccount()
                    if projectID == nil {
                        openCreated(.projectFolder(saved.id))
                    } else {
                        selected = saved
                    }
                case .chat:
                    guard let selected else { return }
                    let choice: JSONValue? = if values.assistant == "inherit" {
                        nil
                    } else if values.assistant.isEmpty {
                        .null
                    } else {
                        .string(values.assistant)
                    }
                    let chat = try await api.createChat(selected, model: values.model, assistant: choice)
                    try checkAccount()
                    sheet = nil
                    openCreated(.projectChat(chat.id, authority: authority))
                case .move:
                    guard let chat = chats.first(where: { $0.id == values.chat }), let selected else { return }
                    try await api.move(chat, to: selected)
                    await execute { try await select(selected.id) }
                case .memory:
                    guard let selected else { return }
                    try await api.addMemory(values.name, project: selected)
                    await execute { try await loadEntries() }
                }
            }
        }
    }

    @ViewBuilder
    private func projectSections(_ project: GaiaProject) -> some View {
        Section {
            LabeledContent("Memory scope", value: project.memoryMode == "project-only" ? "Project only" : "Default")
            if let instructions = project.instructions, !instructions.isEmpty {
                DisclosureGroup("Project instructions") { Text(instructions) }
            }
            if dynamicTypeSize.isAccessibilitySize {
                sectionPicker.pickerStyle(.menu)
            } else {
                sectionPicker.pickerStyle(.segmented)
            }
        }
    }

    private var hasPendingReferences: Bool {
        scenePhase == .active && section == "Knowledge" && loadError == nil && entries.contains(where: \.isProcessing)
    }

    private var sectionPicker: some View {
        Picker("Project section", selection: $section) {
            ForEach(["Chats", "Knowledge", "Memories"], id: \.self) { Text($0) }
        }
    }

    @ViewBuilder
    private func chatRows(_ project: GaiaProject) -> some View {
        Section {
            Button("New chat", systemImage: "square.and.pencil") { present(.chat) }
                .accessibilityIdentifier("project.createChat")
            Button("Move a chat here", systemImage: "folder") { sheet = .move }
        }

        Section("Chats") {
            let members = chats.filter { $0.projectId == project.id }
            if members.isEmpty {
                Text("No chats in this project.")
                    .foregroundStyle(.secondary)
            }
            ForEach(members) { chat in
                NavigationLink(value: GaiaTabShellView.MoreRoute.projectChat(chat.id, authority: authority)) {
                    Text(chat.title)
                        .foregroundStyle(.primary)
                }
                .accessibilityIdentifier("project.chat." + chat.id)
                .accessibilityHint("Opens the conversation")
                .swipeActions { Button("Move out") { detach = chat } }
                .contextMenu { Button("Move out of project") { detach = chat } }
            }
        }
    }

    @ViewBuilder
    private func contextRows(_ project: GaiaProject) -> some View {
        if section == "Knowledge" {
            Section {
                Button("Upload reference", systemImage: "doc.badge.plus") { importing = true }
            } footer: {
                Text("PDF, Markdown or plain text, up to 20 MB.")
            }
        } else {
            Button("Add memory", systemImage: "plus") { sheet = .memory }
        }
        if entries.isEmpty {
            if entriesLoaded {
                Text(section == "Knowledge" ? "No references in this project." : "No memories in this project.")
                    .foregroundStyle(.secondary)
            } else if loadError == nil {
                ProgressView().accessibilityLabel("Loading " + section.lowercased())
            }
        }
        ForEach(entries) { entry in
            Menu {
                Menu("Move to") {
                    Button("Personal") { managed = entry; destination = nil; moving = true }
                    ForEach(projects.filter { $0.id != project.id }) { target in
                        Button(target.name) { managed = entry; destination = target.id; moving = true }
                    }
                }
                .disabled(entry.isProcessing)
                if entry.originalAvailable && entry.status != "uploading" && entry.status != "deleting" {
                    Button("Save original") { run {
                        let data = try await api.download(entry)
                        try checkAccount()
                        managed = entry; export = ProjectOriginal(data: data); exporting = true
                    } }
                }
                if entry.canRetry { Button("Retry processing") { run { try await api.retry(entry); try await loadEntries() } } }
                Button("Delete", role: .destructive) { managed = entry; removing = true }
                    .disabled(entry.status == "deleting")
            } label: {
                HStack {
                    VStack(alignment: .leading, spacing: 4) {
                        Text(entry.title).foregroundStyle(.primary)
                        if let status = entry.status {
                            Text(entry.failureGuidance ?? status.capitalized).font(.caption).foregroundStyle(.secondary)
                        }
                    }
                    Spacer()
                    Image(systemName: "ellipsis.circle").foregroundStyle(.secondary).accessibilityHidden(true)
                }
            }
            .confirmationDialog("Delete this item?", isPresented: Binding(
                get: { removing && managed?.id == entry.id },
                set: { if !$0 { removing = false } }
            )) {
                Button("Delete", role: .destructive) { run {
                    try await api.delete(entry, document: section == "Knowledge")
                    try await loadEntries()
                } }
            } message: { Text(entry.title) }
            .confirmationDialog("Move this item?", isPresented: Binding(
                get: { moving && managed?.id == entry.id },
                set: { if !$0 { moving = false } }
            )) {
                Button("Move to " + (projects.first { $0.id == destination }?.name ?? "Personal")) { run {
                    try await api.move(entry, document: section == "Knowledge", to: destination)
                    try await loadEntries()
                } }
            } message: { Text("Moving changes where GAIA can retrieve this item.") }
        }
    }

    @ViewBuilder
    private var projectList: some View {
        if projects.isEmpty && loaded {
            ContentUnavailableView("No projects yet", systemImage: "folder", description: Text("Create a project to keep related chats, references and memories together."))
        }
        ForEach(projects) { project in
            NavigationLink(value: GaiaTabShellView.MoreRoute.projectFolder(project.id)) {
                HStack {
                    Label {
                        Text(project.name)
                            .foregroundStyle(.primary)
                    } icon: {
                        Image(systemName: "folder")
                            .foregroundStyle(.secondary)
                    }
                    if project.pinned {
                        Spacer()
                        Image(systemName: "pin.fill")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                            .accessibilityLabel("Pinned")
                    }
                }
            }
        }
    }

    private func formTitle(_ kind: Sheet) -> String {
        switch kind {
        case .editor: selected == nil ? "New project" : "Project settings"
        case .chat: "New project chat"
        case .move: "Move a chat here"
        case .memory: "Add project memory"
        }
    }

    private func present(_ kind: Sheet) {
        run {
            let available = try await services.assistantService.getAssistants()
            try checkAccount()
            if kind == .chat {
                let catalog = try await services.modelService.fetchModels()
                try checkAccount()
                models = catalog
            }
            assistants = available
            sheet = kind
        }
    }

    private func refresh() async {
        guard !busy else { return }
        busy = true
        defer { busy = false }
        do {
            try checkAccount()
            try await select(projectID)
            loadError = nil
        } catch is CancellationError {
            // Cancellation needs no error message.
        } catch {
            if !Task.isCancelled { loadError = error.localizedDescription }
        }
    }

    private func select(_ id: String?) async throws {
        let updated = try await api.list()
        let members = id == nil ? [] : try await api.chats()
        try checkAccount()
        loaded = true
        projects = updated
        if id != selected?.id { section = "Chats"; entries = [] }
        selected = updated.first { $0.id == id }
        if id != nil && selected == nil { dismiss(); return }
        chats = members
        try await loadEntries()
    }

    private func loadEntries() async throws {
        guard let selected, section != "Chats" else { return }
        let requestID = UUID()
        entryRequestID = requestID
        let requestedSection = section
        let items = requestedSection == "Knowledge" ? try await api.documents(selected) : try await api.memories(selected)
        try checkAccount()
        guard entryRequestID == requestID, requestedSection == section, selected.id == self.selected?.id else { return }
        entries = items
        entriesLoaded = true
    }

    private func checkAccount() throws {
        try Task.checkCancellation()
        guard OAuthCredentialState.shared.snapshot().authority == authority else { throw CancellationError() }
    }

    private func run(_ action: @escaping @MainActor () async throws -> Void) {
        Task { await execute(action) }
    }

    private func execute(_ action: @MainActor () async throws -> Void) async {
        guard !busy else { return }
        busy = true
        defer { busy = false }
        do { try checkAccount(); try await action() }
        catch is CancellationError { /* Cancellation needs no error message. */ }
        catch { self.error = error.localizedDescription }
    }
}

struct ProjectChatDestination: View {
    let services: ServiceBundle
    let chatID: String
    let authority: UUID
    var sourceMessageID: String? = nil
    var pendingRunID: String? = nil

    @EnvironmentObject private var appSession: AppSessionStore
    @State private var viewModel: ChatViewModel?
    @State private var conversation: Chat?
    @State private var error: String?

    var body: some View {
        Group {
            if let viewModel {
                ChatView(viewModel: viewModel, services: services, initialConversation: conversation,
                         sourceMessageID: sourceMessageID)
            } else if let error {
                ContentUnavailableView {
                    Label("Couldn’t open conversation", systemImage: "bubble.left")
                } description: {
                    Text(error)
                } actions: {
                    Button("Try again") { Task { await load() } }
                }
            } else {
                ProgressView("Loading conversation")
            }
        }
        .task { if viewModel == nil { await load() } }
    }

    private func load() async {
        error = nil
        do {
            let context = try appSession.beginConversationLoad(chatID, authority: authority)
            let chat = try await appSession.hydrateConversation(chatID, using: services.conversationService, authority: authority)
            let model = ChatViewModel(services: services, id: chatID, pendingRunId: pendingRunID)
            model.observeConversationModel(.init(chat))
            await model.syncAssistantContext(conversationAssistantId: chat.assistantId)
            try appSession.validateConversationLoad(context)
            if let assistantID = chat.assistantId, !assistantID.isEmpty, model.activeAssistant?.id != assistantID {
                error = model.errorMessage ?? "The conversation’s Assistant could not be loaded. Please try again."
                return
            }
            conversation = chat
            viewModel = model
        } catch is CancellationError {
            if !Task.isCancelled {
                error = "This conversation is no longer available in the current session. Return to Projects and refresh."
            }
        } catch {
            self.error = error.localizedDescription
        }
    }
}

private struct ProjectChatPicker: View {
    let chats: [ProjectChat]
    @Binding var selection: String
    @Environment(\.dismiss) private var dismiss
    @State private var search = ""

    var body: some View {
        let matches = chats.filter { search.isEmpty || $0.title.localizedCaseInsensitiveContains(search) }
        List(matches) { chat in
            Button {
                selection = chat.id
                dismiss()
            } label: {
                HStack {
                    Text(chat.title)
                    Spacer()
                    if chat.id == selection { Image(systemName: "checkmark") }
                }
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityAddTraits(chat.id == selection ? .isSelected : [])
            .accessibilityIdentifier("project.move.chat." + chat.id)
        }
        .overlay {
            if matches.isEmpty { ContentUnavailableView.search(text: search) }
        }
        .navigationTitle("Conversation")
        .searchable(text: $search, prompt: "Search conversations")
    }
}

private struct ProjectOriginal: FileDocument {
    static var readableContentTypes: [UTType] { [.data] }
    let data: Data
    init(data: Data) { self.data = data }
    init(configuration: ReadConfiguration) throws {
        guard let bytes = configuration.file.regularFileContents else { throw CocoaError(.fileReadCorruptFile) }
        data = bytes
    }
    func fileWrapper(configuration _: WriteConfiguration) throws -> FileWrapper { FileWrapper(regularFileWithContents: data) }
}

private struct ProjectFormValues {
    var name = ""
    var instructions = ""
    var mode = "default"
    var assistant = ""
    var model = ""
    var chat = ""
}

private struct ProjectForm: View {
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize
    let title: String
    let kind: String
    let project: GaiaProject?
    let assistants: [Assistant]
    let models: [IdentifiableModel]
    let chats: [ProjectChat]
    let submit: (ProjectFormValues) async throws -> Void
    @Environment(\.dismiss) private var dismiss
    @State private var values = ProjectFormValues()
    @State private var error: String?
    @State private var saving = false
    @State private var initialized = false
    @State private var confirmProjectOnly = false

    var body: some View {
        NavigationStack {
            Form {
                if kind == "editor" {
                    Section("Project name") {
                        TextField("Project name", text: $values.name)
                    }
                    Section {
                        TextField("Instructions", text: $values.instructions, axis: .vertical)
                            .lineLimit(3...8)
                    } header: {
                        Text("Instructions")
                    } footer: {
                        Text("Optional guidance for chats in this project.")
                    }
                    if project == nil {
                        Section {
                            choice("Memory scope", value: values.mode == "project-only" ? "Project-only" : "Default", selection: $values.mode) {
                                Text("Default").tag("default")
                                Text("Project-only").tag("project-only")
                            }
                        } footer: {
                            Text(memoryScopeDescription + " Once saved as project-only, the project cannot return to Default.")
                        }
                    } else {
                        Section {
                            LabeledContent("Memory scope", value: values.mode == "project-only" ? "Project only" : "Default")
                            if project?.memoryMode == "default" {
                                if values.mode == "default" {
                                    Button("Change to project-only…") { confirmProjectOnly = true }
                                } else {
                                    Button("Undo scope change") { values.mode = "default" }
                                }
                            }
                        } footer: {
                            Text(memoryScopeDescription + (values.mode == "project-only" ? " A saved project-only scope cannot be widened." : ""))
                        }
                    }
                }
                if kind == "editor" || kind == "chat" {
                    Section {
                        choice(kind == "editor" ? "Default Assistant" : "Assistant", value: assistantName, selection: $values.assistant) {
                            if kind == "chat" {
                                Text("Project default").tag("inherit")
                            }
                            Text("No Assistant").tag("")
                            if let missingAssistantID {
                                Text("Unavailable Assistant").tag(missingAssistantID)
                            }
                            ForEach(assistants) { Text($0.name).tag($0.id) }
                        }
                    } footer: {
                        Text(assistantDescription)
                    }
                }
                if kind == "chat", let chosenModel {
                    LabeledContent("Model", value: models.first { $0.id == chosenModel }?.model.name ?? chosenModel)
                }
                if kind == "chat" && chosenModel == nil {
                    if models.isEmpty {
                        Text("No models available for a new chat.").foregroundStyle(.secondary)
                    } else {
                        choice("Model", value: models.first { $0.id == values.model }?.model.name ?? "Choose a model", selection: $values.model) {
                            ForEach(models) { Text($0.model.name).tag($0.id) }
                        }
                    }
                }
                if kind == "move" {
                    Section {
                        if chats.isEmpty {
                            ContentUnavailableView("No chats to move", systemImage: "bubble.left")
                        } else {
                            NavigationLink {
                                ProjectChatPicker(chats: chats, selection: $values.chat)
                            } label: {
                                LabeledContent("Conversation", value: chats.first { $0.id == values.chat }?.title ?? "Choose a chat")
                            }
                        }
                    } footer: {
                        Text("Messages stay in the chat. Future messages use this project's context.")
                    }
                }
                if kind == "memory" {
                    Section {
                        TextField("Memory", text: $values.name, axis: .vertical)
                            .lineLimit(3...10)
                    } footer: {
                        Text("Save information GAIA can use in this project’s chats.")
                    }
                }
                if let error { Text(error).foregroundStyle(.red).accessibilityIdentifier("project.form.error") }
                if saving { ProgressView("Saving…") }
            }
            .disabled(saving)
            .navigationTitle(title)
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Cancel") { dismiss() }.disabled(saving) }
                ToolbarItem(placement: .confirmationAction) {
                    Button(submitTitle) {
                        guard !saving else { return }
                        saving = true
                        Task {
                            defer { saving = false }
                            var draft = values
                            draft.model = chosenModel ?? draft.model
                            do {
                                try await submit(draft)
                                dismiss()
                            } catch NetworkError.apiError(statusCode: 409, message: _, code: _) where kind == "editor",
                                    NetworkError.httpError(statusCode: 409, message: _) where kind == "editor" {
                                error = "This project changed on another device. Cancel, refresh the project, then reopen settings to apply your changes."
                            } catch {
                                self.error = error.localizedDescription
                            }
                        }
                    }
                    .disabled(!valid || saving)
                    .accessibilityIdentifier("project.form.submit")
                }
            }
            .interactiveDismissDisabled(saving)
            .confirmationDialog("Change to project-only memory?", isPresented: $confirmProjectOnly, titleVisibility: .visible) {
                Button("Use project-only memory") { values.mode = "project-only" }
                Button(dismissing: "Cancel", role: .cancel)
            } message: {
                Text("After saving, this project’s memories and identity experiences stay within this project. You cannot switch it back to Default.")
            }
            .onAppear {
                guard !initialized else { return }
                initialized = true
                values.name = kind == "editor" ? project?.name ?? "" : ""
                values.instructions = project?.instructions ?? ""
                values.mode = project?.memoryMode ?? "default"
                values.assistant = kind == "chat" ? "inherit" : project?.defaultAssistantId ?? ""
                values.model = models.first { $0.id == SettingsManager.preferredDefaultModel }?.id ?? models.first?.id ?? ""
            }
        }
    }

    private var assistantName: String {
        if values.assistant == "inherit" { return "Project default" }
        if values.assistant.isEmpty { return "No Assistant" }
        return assistants.first { $0.id == values.assistant }?.name ?? "Unavailable Assistant"
    }

    private var memoryScopeDescription: String {
        values.mode == "project-only" ? "Only uses context from this project." : "Can use personal context and other Default projects."
    }

    private var effectiveAssistantID: String? {
        let id = values.assistant == "inherit" ? project?.defaultAssistantId : values.assistant
        return id?.isEmpty == false ? id : nil
    }

    private var missingAssistantID: String? {
        guard let id = effectiveAssistantID, !assistants.contains(where: { $0.id == id }) else { return nil }
        return id
    }

    private var assistantDescription: String {
        if kind == "editor" { return "Applies to new chats. Existing chats keep their Assistant." }
        if missingAssistantID != nil { return "This Assistant is unavailable. Choose another Assistant or No Assistant to start a chat." }
        if values.assistant == "inherit" {
            let name = assistants.first { $0.id == effectiveAssistantID }?.name ?? "No Assistant"
            return "Project default: " + name + "."
        }
        return values.assistant.isEmpty ? "Start without an Assistant’s instructions." : "Uses this Assistant’s instructions and model."
    }

    @ViewBuilder
    private func choice<Options: View>(
        _ title: String, value: String, selection: Binding<String>, @ViewBuilder options: @escaping () -> Options
    ) -> some View {
        if dynamicTypeSize.isAccessibilitySize {
            NavigationLink {
                List {
                    Picker(title, selection: selection, content: options)
                        .pickerStyle(.inline)
                        .labelsHidden()
                }
                .navigationTitle(title)
            } label: {
                VStack(alignment: .leading, spacing: 4) {
                    Text(title)
                    Text(value).foregroundStyle(.secondary)
                }
                .fixedSize(horizontal: false, vertical: true)
            }
        } else {
            Picker(title, selection: selection, content: options)
        }
    }

    private var submitTitle: String {
        switch kind {
        case "chat": "Start chat"
        case "move": "Move chat"
        case "editor" where project == nil: "Create"
        default: "Save"
        }
    }

    private var chosenModel: String? {
        assistants.first { $0.id == effectiveAssistantID }?.model
    }

    private var valid: Bool {
        if kind == "move" { return !values.chat.isEmpty }
        if kind == "chat" { return missingAssistantID == nil && !(chosenModel ?? values.model).isEmpty }
        return !values.name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }
}
