import GaiaSDK
import SwiftUI

enum DeskMailTool: String {
    case accounts = "list_integrations"
    case search = "find_desk_items"
    case prepare = "prepare_desk_mail"
    case action = "prepare_desk_action"
    case track = "track_mail_reply"
    case schedule = "schedule_mail_briefing"
    case list = "list_mail_tracking"
    case stop = "cancel_mail_tracking"

    var title: String {
        switch self {
        case .accounts: "List connected accounts"
        case .search: "Find mail, people and files"
        case .prepare: "Prepare and revise email for review"
        case .action: "Summarize mail and prepare changes to mail, contacts or files"
        case .track: "Propose a reply follow-up"
        case .schedule: "Propose an inbox briefing"
        case .list: "List follow-ups and briefings"
        case .stop: "Propose stopping a mail check"
        }
    }

    static func available(in tools: [ToolInfo]) -> Set<Self> {
        let groups = tools.filter { $0.provider == "gaia-framework" && ["integrations", "insights"].contains($0.id) }
        return Set(groups.flatMap(\.functions).compactMap { Self(rawValue: $0.name) })
    }

    static func supported(by model: Model?) -> Bool? {
        // Chat's native image path omits selected functions, even for a mixed-capability catalog entry.
        if model?.supportsConversationalImageEditing == true { return false }
        return model?.supportsTools
    }

    static func needsSelection(defaultID: String, catalog: [Model]?) -> Bool {
        guard let catalog else { return false }
        guard let current = catalog.first(where: { $0.id == defaultID }) else { return true }
        return supported(by: current) == false
    }
}

enum DeskMailStarter: String, CaseIterable {
    case draft, summarize, organize, track, schedule, manage

    var title: String {
        switch self {
        case .draft: "Draft an email"
        case .summarize: "Summarize unread mail"
        case .organize: "Organize mail"
        case .track: "Track a reply"
        case .schedule: "Schedule a briefing"
        case .manage: "Manage mail checks"
        }
    }

    var prompt: String {
        switch self {
        case .draft: "Help me draft an email to "
        case .summarize: "Summarize my unread email and flag anything that needs a reply."
        case .organize: "Help me organize my inbox. Suggest changes for review."
        case .track: "Remind me if I haven’t received a reply from "
        case .schedule: "Set up an inbox briefing every weekday at "
        case .manage: "Show my reply follow-ups and inbox briefings. Ask me which to stop before proposing a change."
        }
    }

    var tools: [DeskMailTool] {
        switch self {
        case .draft: [.accounts, .search, .prepare]
        case .summarize, .organize: [.accounts, .search, .action]
        case .track: [.accounts, .search, .track]
        case .schedule: [.accounts, .schedule]
        case .manage: [.list, .stop]
        }
    }
}

struct DeskMailChat {
    let chat: Chat
    let prompt: String

    @MainActor
    func makeViewModel(services: ServiceBundle) -> ChatViewModel {
        let model = ChatViewModel(services: services, id: chat.id)
        model.composerText = prompt
        return model
    }

    // The starter stays in this new chat's local composer. Creation requests never submit a turn.
    @MainActor
    static func prepare(
        _ starter: DeskMailStarter, model: String, api: GaiaClient, session: AppSessionStore,
        service: any ConversationPolicyServing, authority: UUID, isCurrent: () -> Bool
    ) async throws -> Self {
        try Task.checkCancellation()
        guard !model.isEmpty, isCurrent() else { throw CancellationError() }
        let account = try await api.users.currentAccountID()
        try Task.checkCancellation()
        guard !account.isEmpty, isCurrent() else { throw CancellationError() }
        let previousIDs = Set(session.conversations.map(\.id))
        let created = try await api.conversations.createConversation(title: "Mail assistance", model: model, fresh: false)
        try Task.checkCancellation()
        guard isCurrent(), !previousIDs.contains(created.id), !created.id.isEmpty,
              created.id.allSatisfy({ $0.isLetter || $0.isNumber || $0 == "-" || $0 == "_" }) else {
            throw NetworkError.invalidResponse
        }

        func validate(_ chat: Chat) throws {
            guard isCurrent(), chat.id == created.id, chat.model == model, chat.userId == account,
                  chat.fresh == false, chat.projectId == nil, chat.assistantId == nil,
                  (chat.latestMessageSequence ?? 0) == 0 else { throw NetworkError.invalidResponse }
        }

        try validate(created)
        let chat = try await session.hydrateConversation(created.id, using: service, authority: authority, validate: validate)
        return Self(chat: chat, prompt: starter.prompt)
    }
}

struct AskDesk: View {
    @EnvironmentObject private var settings: SettingsManager
    @EnvironmentObject private var session: AppSessionStore
    @Environment(\.scenePhase) private var phase
    @State private var starter = DeskMailStarter.draft
    @State private var authority = OAuthCredentialState.shared.currentAuthority
    @State private var catalog: [Model]?
    @State private var tools: Set<DeskMailTool>?
    @State private var alternateModel = ""
    @State private var checking = true
    @State private var opening: Task<Void, Never>?
    @State private var destination: DeskMailChat?
    @State private var failed = false

    private var availableModels: [Model] { catalog?.filter { DeskMailTool.supported(by: $0) == true } ?? [] }
    private var chosenDefault: Model? { catalog?.first { $0.id == settings.selectedModel } }
    private var needsModel: Bool {
        DeskMailTool.needsSelection(defaultID: settings.selectedModel, catalog: catalog)
    }

    private var model: String {
        if !needsModel { return settings.selectedModel }
        return availableModels.contains { $0.id == alternateModel } ? alternateModel : ""
    }

    var body: some View {
        Form {
            Section("Choose a starting point") {
                ForEach(DeskMailStarter.allCases, id: \.self) { request in
                    Button {
                        starter = request
                    } label: {
                        HStack {
                            Text(request.title).foregroundStyle(.primary)
                            Spacer()
                            if request == starter {
                                Image(systemName: "checkmark").accessibilityHidden(true)
                            }
                        }
                        .contentShape(Rectangle())
                    }
                    .accessibilityAddTraits(request == starter ? .isSelected : [])
                    .accessibilityIdentifier("desk.ask." + request.rawValue)
                }
            }
            Section {
                Text(verbatim: starter.prompt + (starter.prompt.hasSuffix(" ") ? "…" : ""))
                    .accessibilityIdentifier("desk.ask.preview")
            } header: {
                Text("Your request")
            } footer: {
                Text("Edit this in chat or start a voice call. Nothing is sent automatically.")
            }
            if checking {
                ProgressView("Checking chat models and tools…")
            } else if session.services == nil {
                Text("Sign in to open a new chat.").foregroundStyle(.secondary)
            } else {
                modelOptions
                toolSettings
            }
            openAction
        }
        .gaiaReadableListContent()
        .privacySensitive()
        .navigationTitle("Ask GAIA about mail")
        .navigationBarTitleDisplayMode(.inline)
        .disabled(opening != nil)
        .task(id: phase) {
            if phase == .active { await loadOptions() }
        }
        .onDisappear { opening?.cancel() }
        .navigationDestination(isPresented: Binding(
            get: { destination != nil }, set: { if !$0 { destination = nil } }
        )) {
            if let destination, let services = session.services, authority == services.integrationService.apiClient.authorizationGeneration {
                ChatView(
                    viewModel: destination.makeViewModel(services: services),
                    services: services,
                    initialConversation: destination.chat
                )
                .id(destination.chat.id)
            }
        }
    }

    @ViewBuilder private var modelOptions: some View {
        if needsModel {
            Section("Chat model") {
                if availableModels.isEmpty {
                    Text("No models with tool support are available. Check your chat settings.")
                } else {
                    Text("Choose an available model that supports mail tools for this chat.")
                    Picker("Model", selection: $alternateModel) {
                        Text("Choose model").tag("")
                        ForEach(availableModels, id: \.id) { row in
                            Text(verbatim: row.id).tag(row.id)
                        }
                    }
                }
            }
        } else if DeskMailTool.supported(by: chosenDefault) == nil {
            Text("Couldn’t confirm tool support for your chat model.").foregroundStyle(.secondary)
        }
    }

    private var toolSettings: some View {
        Section {
            if let tools {
                if starter.tools.contains(where: { tools.contains($0) && settings.enabledTools[$0.rawValue] != true }) {
                    Text("Some tools are off. Enable the ones GAIA can use for this request.")
                        .font(.subheadline).foregroundStyle(.secondary)
                }
                ForEach(starter.tools, id: \.self) { tool in
                    let available = tools.contains(tool)
                    Toggle(isOn: Binding(
                        get: { available && settings.enabledTools[tool.rawValue] == true },
                        set: { settings.setToolEnabled(tool.rawValue, isEnabled: $0) }
                    )) {
                        Text(tool.title).fixedSize(horizontal: false, vertical: true)
                        if !available {
                            Text("Unavailable on this server").foregroundStyle(.secondary)
                        }
                    }
                    .disabled(!available)
                    .accessibilityIdentifier("desk.ask.tool." + tool.rawValue)
                }
                Toggle("Use enabled chat tools in realtime calls", isOn: $settings.realtimeUseSelectedTools)
            } else {
                Text("Couldn’t check mail tools. You can still ask GAIA for help.")
            }
            if tools == nil || catalog == nil || (needsModel && availableModels.isEmpty) {
                Button("Check again") { Task { await loadOptions() } }
            }
        } header: {
            Text("Mail tools on this device")
        } footer: {
            VStack(alignment: .leading, spacing: 6) {
                Text("Changes apply to all chats on this device. Your account permissions stay the same.")
                if starter == .track || starter == .schedule {
                    Text("Background checks also need follow-ups and mailbox access in Insights settings.")
                }
            }
        }
    }

    private var openAction: some View {
        Section {
            Text("Opens a regular chat that can use memory, even if you usually start Fresh.")
                .font(.footnote).foregroundStyle(.secondary)
            if failed {
                Label("Couldn’t verify the new chat. Nothing was sent. Check Chats before trying again.",
                      systemImage: "exclamationmark.triangle")
            } else {
                Button {
                    guard opening == nil, let services = session.services else { return }
                    opening = Task { await openChat(services) }
                } label: {
                    if opening != nil {
                        ProgressView("Opening…")
                    } else {
                        Label("Open new chat", systemImage: "bubble.left.and.bubble.right")
                    }
                }
                .disabled(checking || session.services == nil || model.isEmpty)
                .accessibilityIdentifier("desk.ask.open")
            }
        }
    }

    private func current(_ services: ServiceBundle) -> Bool {
        phase == .active && session.services?.integrationService === services.integrationService &&
            authority == services.integrationService.apiClient.authorizationGeneration
    }

    private func loadOptions() async {
        guard let services = session.services else { checking = false; return }
        guard current(services) else { return }
        checking = true
        async let models = try? services.integrationService.apiClient.models.list()
        async let groups = try? services.toolService.listTools()
        let (choices, available) = await (models, groups)
        guard !Task.isCancelled, current(services) else { return }
        catalog = choices
        tools = available.map { DeskMailTool.available(in: $0) }
        checking = false
    }

    private func openChat(_ services: ServiceBundle) async {
        defer { opening = nil }
        do {
            let prepared = try await DeskMailChat.prepare(
                starter, model: model, api: services.integrationService.apiClient, session: session,
                service: services.conversationService, authority: authority, isCurrent: { current(services) }
            )
            guard !Task.isCancelled, current(services) else { return }
            destination = prepared
        } catch {
            if !Task.isCancelled { failed = true }
        }
    }
}
