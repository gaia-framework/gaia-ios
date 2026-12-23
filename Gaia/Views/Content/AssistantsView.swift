import GaiaSDK
import SwiftUI

struct AssistantsView: View {
    private struct AssistantDetailDestination: Hashable, Identifiable {
        let id: String
        let assistant: Assistant

        static func == (lhs: AssistantDetailDestination, rhs: AssistantDetailDestination) -> Bool {
            lhs.id == rhs.id
        }

        func hash(into hasher: inout Hasher) {
            hasher.combine(id)
        }
    }

    private struct AssistantChatLaunch: Identifiable, Hashable {
        let id: UUID
        let assistantId: String
    }
    @State private var assistantChatLaunch: AssistantChatLaunch?

    let services: ServiceBundle
    
    @StateObject private var viewModel: AssistantViewModel
    @State private var isShowingNewAssistant = false
    @State private var isEditing = false
    @State private var selectedAssistants = Set<String>()
    @State private var hasFetchedAssistants = false
    @State private var isShowingDeleteConfirmation = false
    @State private var selectedAssistantForDetail: AssistantDetailDestination?
    @State private var draftAssistant = AssistantDraft()
    @State private var availableModels: [IdentifiableModel] = []
    @State private var isLoadingAssistantComposer = false
    @EnvironmentObject private var appSession: AppSessionStore

    init(services: ServiceBundle) {
        self.services = services
        _viewModel = StateObject(wrappedValue: AssistantViewModel(services: services))
    }

    var body: some View {
        ZStack {
            List {
                if viewModel.assistants.isEmpty && !viewModel.isLoading {
                    ContentUnavailableView(
                        "No Assistants Yet",
                        systemImage: "person.crop.circle.badge.plus",
                        description: Text("Create a specialist with its own model, instructions, and tools, then start a chat from it.")
                    )
                    .listRowBackground(Color.clear)
                } else {
                    ForEach(viewModel.assistants) { assistant in
                        if isEditing {
                            AssistantItem(
                                assistant: assistant,
                                isEditing: true,
                                isSelected: selectedAssistants.contains(assistant.id),
                                toggleSelection: { toggleSelection(for: assistant.id) },
                                isActive: false
                            )
                        } else {
                            Button(action: {
                                selectedAssistantForDetail = AssistantDetailDestination(id: assistant.id, assistant: assistant)
                            }) {
                                AssistantItem(
                                    assistant: assistant,
                                    isEditing: false,
                                    isSelected: false,
                                    toggleSelection: {},
                                    isActive: false
                                )
                            }
                            .buttonStyle(.plain)
                            .swipeActions(edge: .trailing, allowsFullSwipe: false) {
                                if assistant.createdBy == currentUserId {
                                    Button("Delete", role: .destructive) {
                                        selectedAssistants = [assistant.id]
                                        isShowingDeleteConfirmation = true
                                    }
                                }
                            }
                        }
                    }
                }
            }
            .gaiaReadableListContent()
            .background(Color(uiColor: .systemGroupedBackground))
            .navigationTitle("Assistants")
            .gaiaLibraryTitleDisplayMode()
            .refreshable {
                await viewModel.fetchAssistants()
                await refreshAssistantComposerDependenciesIfNeeded(force: true)
            }
            .onAppear {
                if !hasFetchedAssistants {
                    Task {
                        await viewModel.fetchAssistants()
                        await refreshAssistantComposerDependenciesIfNeeded(force: true)
                    }
                    hasFetchedAssistants = true
                }
            }
            .toolbar {
                ToolbarItem(placement: .navigationBarTrailing) {
                    if isEditing {
                        Button(action: {
                            isEditing.toggle()
                            selectedAssistants.removeAll()
                        }) {
                            Text("Done")
                        }
                    } else {
                        Menu {
                            Button(action: {
                                isEditing.toggle()
                            }) {
                                Label("Select Assistants", systemImage: "checkmark.circle")
                            }
                        } label: {
                            Text("Edit")
                        }
                    }
                }
                ToolbarItem(placement: .navigationBarTrailing) {
                    Button(action: {
                        draftAssistant = AssistantDraft(defaultModel: resolvedDefaultAssistantModel)
                        viewModel.errorMessage = nil
                        isShowingNewAssistant = true
                    }) {
                        Image(systemName: "plus")
                    }
                    .accessibilityLabel("Create assistant")
                }
            }
            if viewModel.isLoading {
                ProgressView("Loading assistants…")
                    .padding(24)
                    .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 20))
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                    .background(Color.black.opacity(0.12))
            }

        }
        .safeAreaInset(edge: .bottom, spacing: 0) {
            if isEditing {
                ViewThatFits(in: .horizontal) {
                    HStack {
                        selectionButtons
                    }
                    VStack(spacing: 8) {
                        selectionButtons
                    }
                }
                .buttonStyle(.bordered)
                .controlSize(.large)
                .padding(.horizontal, 20)
                .padding(.vertical, 12)
                .gaiaReadableContent()
                .background(.bar)
            }
        }
        .sheet(isPresented: $isShowingNewAssistant) {
            NavigationStack {
                assistantComposer
            }
        }
        .navigationDestination(item: $selectedAssistantForDetail) { destination in
            assistantDetailView(for: destination.assistant)
        }
        .navigationDestination(item: $assistantChatLaunch) { launch in
            if let assistant = viewModel.assistants.first(where: { $0.id == launch.assistantId }) {
                ChatView(viewModel: ChatViewModel(services: services, id: nil), services: services, draftAssistant: assistant).id(launch.id)
            }
        }
        .alert(isPresented: $isShowingDeleteConfirmation) {
            Alert(
                title: Text("Delete Assistants"),
                message: Text("Are you sure you want to delete the selected assistants?"),
                primaryButton: .destructive(Text("Delete")) {
                    Task {
                        await viewModel.deleteAssistants(assistantIDs: Array(selectedAssistants))
                        selectedAssistants.removeAll()
                        isEditing.toggle()
                    }
                },
                secondaryButton: .cancel()
            )
        }
    }

    private var currentUserId: String? {
        guard let token = KeychainHelper.getFromKeychain(key: "BEARER_TOKEN"),
                            let payload = JWTUtility.decodePayload(token),
              let subject = payload["sub"] as? String else {
            return nil
        }

        return subject
    }

    private var resolvedDefaultAssistantModel: String {
        if availableModels.contains(where: { $0.model.id == SettingsManager.preferredDefaultModel }) {
            return SettingsManager.preferredDefaultModel
        }

        return availableModels.first?.model.id ?? SettingsManager.preferredDefaultModel
    }

    private var assistantComposer: some View {
        Form {
            if let error = viewModel.errorMessage {
                Section { Text(error).foregroundStyle(.red) }
            }
            Section("Identity") {
                TextField("Name", text: $draftAssistant.name)
                TextField("Description", text: $draftAssistant.description, axis: .vertical)
                    .lineLimit(2...4)

                Picker("Model", selection: $draftAssistant.model) {
                    ForEach(availableModels) { model in
                        Text(model.model.name).tag(model.model.id)
                    }
                }

            }

            Section {
                TextField("What should this assistant optimize for?", text: $draftAssistant.instructions, axis: .vertical)
                    .lineLimit(6...12)
            } header: {
                Text("Instructions")
            } footer: {
                Text("Required. Describe how this assistant should respond.")
            }

            Section("Delegation") {
                AgentTeamSettings(services: services, value: $draftAssistant.delegation)
                    .accessibilityIdentifier("assistant.delegation")
            }

            Section("Tools") {
                if appSession.availableTools.isEmpty {
                    ContentUnavailableView(
                        "No Tools Loaded",
                        systemImage: "hammer.circle",
                        description: Text("Tools will appear here after the app refreshes available functions from the backend.")
                    )
                } else {
                    ForEach(appSession.availableTools) { tool in
                        VStack(alignment: .leading, spacing: 8) {
                            Text(tool.id)
                                .font(.headline)
                            Text(tool.description)
                                .font(.caption)
                                .foregroundStyle(.secondary)

                            ForEach(tool.functions, id: \.name) { function in
                                Toggle(isOn: Binding(
                                        get: { draftAssistant.selectedToolNames.contains(function.name) },
                                        set: { isEnabled in
                                            draftAssistant.setToolSelected(function.name, isSelected: isEnabled)
                                        }
                                    )
                                ) {
                                    Text(function.name)
                                        .fixedSize(horizontal: false, vertical: true)
                                }
                                .padding(.vertical, 3)
                            }
                        }
                        .padding(.vertical, 4)
                    }
                }
            }
        }
        .gaiaReadableListContent()
        .background(Color(uiColor: .systemGroupedBackground))
        .navigationTitle("Create Assistant")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItem(placement: .cancellationAction) {
                Button("Cancel") {
                    isShowingNewAssistant = false
                }
            }

            ToolbarItem(placement: .confirmationAction) {
                Button(isLoadingAssistantComposer ? "Creating..." : "Create") {
                    Task {
                        await createAssistantFromDraft()
                    }
                }
                .disabled(!draftAssistant.isValid || isLoadingAssistantComposer)
            }
        }
        .task {
            await refreshAssistantComposerDependenciesIfNeeded(force: false)
        }
    }

    private func refreshAssistantComposerDependenciesIfNeeded(force: Bool) async {
        if force || appSession.availableTools.isEmpty {
            await appSession.refreshTools()
        }

        if force || availableModels.isEmpty {
            do {
                availableModels = try await services.modelService.fetchModels()
            } catch {
                viewModel.errorMessage = error.localizedDescription
            }
        }

        if draftAssistant.model.isEmpty {
            draftAssistant.model = resolvedDefaultAssistantModel
        }
    }

    private func createAssistantFromDraft() async {
        isLoadingAssistantComposer = true
        defer { isLoadingAssistantComposer = false }

        await viewModel.createAssistant(
            name: draftAssistant.trimmedName,
            model: draftAssistant.model,
            description: draftAssistant.trimmedDescription,
            instructions: draftAssistant.trimmedInstructions,
            tools: draftAssistant.selectedToolNames.filter(SettingsManager.ordinaryTool).map { AssistantToolReference(name: $0) },
            delegation: draftAssistant.delegation
        )

        guard viewModel.errorMessage == nil else {
            return
        }

        isShowingNewAssistant = false
        draftAssistant = AssistantDraft(defaultModel: resolvedDefaultAssistantModel)
    }

    @ViewBuilder
    private var selectionButtons: some View {
        Button("Select All") {
            selectedAssistants = Set(viewModel.assistants.map { $0.id })
        }
        .frame(maxWidth: .infinity)
        Button("Delete", role: .destructive) {
            isShowingDeleteConfirmation = true
        }
        .frame(maxWidth: .infinity)
    }

    private func toggleSelection(for assistantID: String) {
        if selectedAssistants.contains(assistantID) {
            selectedAssistants.remove(assistantID)
        } else {
            selectedAssistants.insert(assistantID)
        }
    }

    private func assistantDetailView(for assistant: Assistant) -> some View {
        List {
            Section {
                VStack(alignment: .leading, spacing: 8) {
                    Text(assistant.name)
                        .font(.title3.weight(.semibold))

                    if !assistant.description.isEmpty {
                        Text(assistant.description)
                            .font(.body)
                            .foregroundStyle(.secondary)
                    }
                }
                .padding(.vertical, 4)
            }

            Section {
                NavigationLink("View identity") {
                    AdaptiveIdentityView(owner: .assistant(assistant.id), name: assistant.name, services: services)
                }
                NavigationLink("Insights") {
                    InsightsView(services: services, scope: InsightScope(assistantId: assistant.id))
                }
            }
            Section("Configuration") {
                AgentTeamSettings(services: services, value: Binding(
                    get: { (viewModel.assistants.first { $0.id == assistant.id } ?? assistant).delegation
                        ?? DelegationSettings(enabled: false) },
                    set: { value in Task { await viewModel.setDelegation(id: assistant.id, value: value) } }))
                    .accessibilityIdentifier("assistant.delegation")
                    .disabled(viewModel.savingDelegation.contains(assistant.id))
                if let error = viewModel.errorMessage { Text(error).foregroundStyle(.red) }
                detailRow(label: "Model", value: assistant.model)
                detailRow(label: "Tools", value: "\(assistant.tools?.count ?? 0)")
            }

            if !assistant.instructions.isEmpty {
                Section("Instructions") {
                    Text(assistant.instructions)
                        .padding(.vertical, 2)
                }
            }

            if let tools = assistant.tools, !tools.isEmpty {
                Section("Tools") {
                    ForEach(tools, id: \.name) { tool in
                        Text(tool.name)
                    }
                }
            }
        }
        .gaiaReadableListContent()
        .background(Color(uiColor: .systemGroupedBackground))
        .navigationTitle("Assistant")
        .navigationBarTitleDisplayMode(.inline)
        .safeAreaInset(edge: .bottom) {
            Button {
                assistantChatLaunch = AssistantChatLaunch(id: UUID(), assistantId: assistant.id)
            } label: {
                Text("Start Chat")
                    .font(.headline.weight(.semibold))
                    .foregroundStyle(.primary)
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 14)
                    .background(
                        Capsule(style: .continuous)
                            .fill(Color(uiColor: .secondarySystemFill))
                    )
            }
            .buttonStyle(.plain)
            .disabled(viewModel.savingDelegation.contains(assistant.id))
            .padding(.horizontal, 16)
            .padding(.top, 10)
            .padding(.bottom, 12)
            .background(.bar)
        }
    }

    private func detailRow(label: String, value: String) -> some View {
        GaiaDetailLabel(title: label, value: value)
    }
}

private struct AssistantDraft {
    var name: String = ""
    var description: String = ""
    var model: String = ""
    var instructions: String = ""
    var selectedToolNames: Set<String> = []
    var delegation = DelegationSettings(enabled: false)

    init(defaultModel: String = "") {
        self.model = defaultModel
    }

    var trimmedName: String {
        name.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    var trimmedDescription: String {
        description.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    var trimmedInstructions: String {
        instructions.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    var isValid: Bool {
        !trimmedName.isEmpty && !model.isEmpty && !trimmedInstructions.isEmpty
    }

    mutating func setToolSelected(_ name: String, isSelected: Bool) {
        if isSelected {
            selectedToolNames.insert(name)
        } else {
            selectedToolNames.remove(name)
        }
    }
}
