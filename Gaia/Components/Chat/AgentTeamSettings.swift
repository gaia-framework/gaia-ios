import GaiaSDK
import SwiftUI

struct TeamClients {
    let teams: AgentTeamsClient
    let assistants: AssistantsClient

    let media: MediaLibraryService
    let projects: ProjectsClient?
    let runs: RunsService?

    init(teams: AgentTeamsClient, assistants: AssistantsClient, media: MediaLibraryService, projects: ProjectsClient? = nil, runs: RunsService? = nil) {
        self.teams = teams
        self.assistants = assistants
        self.media = media
        self.projects = projects
        self.runs = runs
    }

    init(services: ServiceBundle) {
        self.init(teams: services.subagentsService.teams, assistants: services.assistantService,
                  media: services.mediaLibraryService, projects: services.projectsService, runs: services.runsService)
    }
}

/// The old boolean remains the wire format for both Off and ordinary Subagents.
struct AgentTeamSettings: View {
    let clients: TeamClients
    let controlID: String
    let projectId: String?
    @Binding var value: DelegationSettings

    init(services: ServiceBundle, value: Binding<DelegationSettings>, controlID: String = "chat.delegation", projectId: String? = nil) {
        self.init(clients: TeamClients(services: services), value: value, controlID: controlID, projectId: projectId)
    }

    init(clients: TeamClients, value: Binding<DelegationSettings>, controlID: String = "chat.delegation", projectId: String? = nil) {
        self.projectId = projectId
        self.clients = clients
        self.controlID = controlID
        _value = value
    }
    @State private var catalog: AgentTeamCatalog?
    @State private var edit: TeamDraft?
    @State private var deletion: AgentTeamPreset?
    @State private var deleteOperation: (String, Int, String)?
    @State private var saving = false
    @State private var loading = true
    @State private var loadFailed = false
    @State private var error: String?

    private var mode: Binding<String> {
        Binding(get: {
            if value.usesTeam {
                "team"
            } else if value.enabled { "standard" } else { "off" }
        }, set: { mode in
            if mode == "team", value.usesTeam { return }
            value = DelegationSettings(enabled: mode != "off", mode: mode == "team" ? "team" : nil)
        })
    }

    private var current: AgentTeamPreset? { catalog?.availablePresets(projectId: projectId).first { $0.id == value.teamId } }

    var body: some View {
        modePicker
            .disabled(saving)
            .task { if loading { await refresh() } }
        if value.usesTeam {
            if let catalog, catalog.enabled {
                teamSelection(catalog).disabled(saving)
            } else if !loading && !loadFailed {
                Text("Agent Teams is unavailable on this server. Choose another mode for new requests.").font(.footnote)
            }
        } else if catalog?.enabled == true {
            Text(value.enabled ? "Subagents work independently. Choose Agent Teams to share a plan and review results."
                 : "Work directly with your assistant. Choose Agent Teams to set up a shared plan.")
                .font(.footnote).foregroundStyle(.secondary)
        }
        if loadFailed {
            Button("Retry loading teams", systemImage: "arrow.clockwise") { Task { await refresh() } }
                .disabled(loading)
        }
        if let error { Text(error).font(.footnote).foregroundStyle(.red) }
    }

    @ViewBuilder private var modePicker: some View {
        if loading && catalog == nil {
            ProgressView("Checking delegation…")
        } else if catalog?.enabled == true || value.usesTeam {
            let modeDescription: LocalizedStringKey = if value.usesTeam {
                "Agent Teams"
            } else if value.enabled { "Subagents" } else { "Off" }
            Picker("Agent delegation", selection: mode) {
                Text("Off").tag("off")
                Text("Subagents").tag("standard")
                Text("Agent Teams").tag("team").disabled(catalog?.enabled != true)
            }
            .pickerStyle(.menu)
            .accessibilityIdentifier(controlID)
            .accessibilityValue(modeDescription)
        } else {
            Toggle("Allow subagents", isOn: Binding(
                get: { value.enabled }, set: { value = DelegationSettings(enabled: $0) }))
                .accessibilityIdentifier(controlID)
        }
    }

    @ViewBuilder private func teamSelection(_ catalog: AgentTeamCatalog) -> some View {
        Picker("Team", selection: Binding(get: { value.teamId ?? "" }, set: {
            value = DelegationSettings(enabled: true, mode: "team", teamId: $0.isEmpty ? nil : $0)
        })) {
            Text("Let the lead choose").tag("")
            ForEach(catalog.availablePresets(projectId: projectId)) { preset in
                Text(preset.projectId == nil ? preset.name : "\(preset.name) · Project").tag(preset.id)
            }
            if let id = value.teamId, current == nil { Text("Unavailable team").tag(id) }
        }
        .pickerStyle(.menu)
        if let current {
            Text(current.roles.map(\.name).joined(separator: " · ")).font(.subheadline)
            if current.shareKnowledge == true && current.projectId != nil {
                Label("Reuses project knowledge", systemImage: "books.vertical").font(.footnote).foregroundStyle(.secondary)
            }
            HStack {
                Button {
                    edit = TeamDraft(preset: current, catalog: catalog)
                } label: {
                    Label("Edit team", systemImage: "pencil")
                        .frame(maxWidth: .infinity, minHeight: 44, alignment: .leading)
                        .contentShape(Rectangle())
                }
                .accessibilityLabel("Edit \(current.name)")
                .accessibilityHint("Change roles and assistants")
                Button(role: .destructive) { deletion = current } label: {
                    Image(systemName: "trash")
                        .frame(minWidth: 44, minHeight: 44)
                        .contentShape(Rectangle())
                }
                .accessibilityLabel("Delete team")
                .confirmationDialog("Delete this saved team?", isPresented: Binding(
                    get: { deletion != nil }, set: { if !$0 { deletion = nil } }
                ), titleVisibility: .visible, presenting: deletion) { preset in
                    Button("Delete \(preset.name)", role: .destructive) { Task { await remove(preset) } }
                    Button(dismissing: "Cancel", role: .cancel)
                } message: { _ in
                    Text("Chats using this team may need a new selection. Existing plans remain available.")
                }
            }
            .buttonStyle(.borderless)
        } else if value.teamId != nil {
            Label("Choose another team before starting new work.", systemImage: "exclamationmark.triangle")
                .font(.footnote)
        }
        Button("Create team", systemImage: "person.2.badge.plus") {
            var draft = TeamDraft(catalog: catalog)
            draft.projectId = projectId ?? ""
            edit = draft
        }
            .accessibilityIdentifier("teams.create")
            .sheet(item: $edit) { draft in
                TeamPresetEditor(clients: clients, draft: draft) { preset in
                    await refresh()
                    if let preset, value.teamId != preset.id {
                        value = DelegationSettings(enabled: true, mode: "team", teamId: preset.id)
                    }
                }
            }
        Text(TeamStrategyPicker.explanation(current?.strategy ?? "lead") + " Extra model calls may increase usage.")
            .font(.footnote).foregroundStyle(.secondary)
        if catalog.messaging {
            Label("Enable peer messages on each task. Delivery appears in Activity.", systemImage: "bubble.left.and.bubble.right")
                .font(.footnote).foregroundStyle(.secondary)
        }
    }

    private func refresh() async {
        loading = true
        defer { loading = false }
        do {
            catalog = try await clients.teams.catalog()
            loadFailed = false
        } catch NetworkError.apiError(404, _, _), NetworkError.httpError(404, _) {
            catalog = nil
            loadFailed = false
        } catch {
            if !Task.isCancelled { loadFailed = true }
        }
    }

    private func remove(_ preset: AgentTeamPreset) async {
        guard !saving else { return }
        saving = true
        defer { saving = false }
        let key = deleteOperation.flatMap { $0.0 == preset.id && $0.1 == preset.revision ? $0.2 : nil } ?? UUID().uuidString
        deleteOperation = (preset.id, preset.revision, key)
        do {
            try await clients.teams.deletePreset(
                id: preset.id, expectedRevision: preset.revision, operationKey: key)
            deleteOperation = nil
            error = nil
            await refresh()
            if value.teamId == preset.id { value = DelegationSettings(enabled: true, mode: "team") }
        } catch {
            self.error = "Deletion unconfirmed. Review the saved teams before retrying."
            await refresh()
        }
    }
}

struct TeamDraft: Identifiable {
    let id = UUID()
    let preset: AgentTeamPreset?
    let limit: Int
    let dependencyLimit: Int
    let maxAttempts: Int
    let supportsTemplates: Bool
    let supportsV2: Bool
    let messaging: Bool
    var strategy: String
    var tasks: [AgentTeamTaskSpec]
    var strictRoles: Bool
    var objective: String
    var projectId: String {
        didSet { if projectId != oldValue { shareKnowledge = false } }
    }
    var shareKnowledge: Bool
    var name: String
    var roles: [Role]

    init(preset: AgentTeamPreset? = nil, catalog: AgentTeamCatalog) {
        self.init(preset: preset, limits: catalog.limits, supportsTemplates: (catalog.coordinationVersion ?? 0) >= 1,
                  messaging: catalog.messaging, supportsV2: (catalog.coordinationVersion ?? 0) >= 2)
    }

    init(preset: AgentTeamPreset? = nil, limits: AgentTeamLimits? = nil,
         supportsTemplates: Bool = false, messaging: Bool = false, supportsV2: Bool = false) {
        self.supportsV2 = supportsV2
        self.supportsTemplates = supportsTemplates
        self.messaging = messaging
        maxAttempts = limits?.maxAttempts ?? 3
        dependencyLimit = limits?.maxDependencies ?? 96
        strategy = preset?.strategy ?? "lead"
        tasks = preset?.tasks ?? []
        strictRoles = preset?.strictRoles ?? false
        objective = preset?.objective ?? ""
        projectId = preset?.projectId ?? ""
        shareKnowledge = supportsV2 && preset?.projectId != nil && preset?.shareKnowledge == true

        self.preset = preset
        limit = min(64, limits?.maxTasks ?? 64)
        name = preset?.name ?? ""
        roles = preset?.roles.map {
            Role(id: $0.key, name: $0.name, assistantId: $0.assistantId ?? "", fallbackModels: $0.fallbackModels ?? [])
        } ?? [Role()]
    }

    var template: AgentTeamTemplate? {
        guard supportsTemplates else { return nil }
        let goal = objective.trimmingCharacters(in: .whitespacesAndNewlines)
        return AgentTeamTemplate(strategy: strategy, strictRoles: strictRoles, tasks: tasks.isEmpty ? nil : tasks,
                                 objective: goal.isEmpty ? nil : goal, projectId: projectId.isEmpty ? nil : projectId,
                                 shareKnowledge: supportsV2 && !projectId.isEmpty ? shareKnowledge : nil)
    }

    var isValid: Bool {
        tasks.count <= limit && objective.utf16.count <= 2_000
            && tasks.allSatisfy { task in roles.contains(where: { $0.id == task.role }) }
            && !roles.isEmpty && roles.count <= limit && roles.allSatisfy(\.validFallbacks)
            && ([name] + roles.map(\.name)).allSatisfy { Subagent.validatedName($0) != nil }
    }

    struct Role: Identifiable {
        var id = "role_" + UUID().uuidString.prefix(8)
        var name = ""
        var assistantId = ""
        var fallbackModels: [String] = []

        var validFallbacks: Bool {
            fallbackModels.count <= 3 && Set(fallbackModels).count == fallbackModels.count
                && fallbackModels.allSatisfy(AgentTeamRole.validFallbackID)
        }

        func savedRole(supportsV2: Bool) -> AgentTeamRole {
            AgentTeamRole(key: id, name: Subagent.validatedName(name) ?? name,
                          assistantId: assistantId.isEmpty ? nil : assistantId,
                          fallbackModels: supportsV2 && !fallbackModels.isEmpty ? fallbackModels : nil)
        }
    }
}

/// Load only on explicit navigation. Existing selections remain editable even if the catalog is unavailable.
struct TeamFallbackEditor: View {
    @Binding var selection: [String]
    let teams: AgentTeamsClient
    @State private var choices: [Model]?
    @State private var failed = false
    @State private var query = ""

    private var available: [Model] {
        (choices ?? []).filter { item in
            !selection.contains(item.id) && (query.isEmpty || [item.name, item.provider, item.id]
                .contains { $0.localizedCaseInsensitiveContains(query) })
        }
    }

    var body: some View {
        List {
            Section {
                if selection.isEmpty {
                    Text("Only the primary model will run.").foregroundStyle(.secondary)
                }
                ForEach(Array(selection.enumerated()), id: \.element) { index, id in
                    HStack {
                        VStack(alignment: .leading) {
                            Text("\(index + 1). \(choices?.first { $0.id == id }?.name ?? id)").font(.headline)
                            if let choices {
                                Text(choices.contains { $0.id == id } ? id : "Unavailable in this catalog")
                                    .font(.caption).foregroundStyle(.secondary)
                            }
                        }
                        Spacer()
                        Menu {
                            Button("Move up", systemImage: "arrow.up") { move(id, by: -1) }.disabled(index == 0)
                            Button("Move down", systemImage: "arrow.down") { move(id, by: 1) }.disabled(index == selection.count - 1)
                            Button("Remove", systemImage: "trash", role: .destructive) { selection.removeAll { $0 == id } }
                        } label: {
                            Image(systemName: "ellipsis.circle").frame(minWidth: 44, minHeight: 44)
                        }.accessibilityLabel("Options for \(id)")
                    }
                }
            } header: {
                Text("Fallback order · \(selection.count) of 3")
            } footer: {
                Text("Hybrid and Automatic teams try these models in order after a temporary provider failure, before the worker takes action. A fallback may send task data to another provider and change costs.")
            }
            if selection.count < 3 {
                Section("Models with tool support") {
                    if failed {
                        Button("Retry loading models", systemImage: "arrow.clockwise") { Task { await load() } }
                    } else if choices == nil {
                        ProgressView("Loading models…")
                    } else if available.isEmpty {
                        Text(query.isEmpty ? "No other eligible models." : "No matching models.").foregroundStyle(.secondary)
                    } else {
                        ForEach(available, id: \.id) { choice in
                            Button {
                                guard selection.count < 3, !selection.contains(choice.id) else { return }
                                selection.append(choice.id)
                                query = ""
                            } label: {
                                HStack {
                                    VStack(alignment: .leading) {
                                        Text(choice.name).foregroundStyle(Color.primary)
                                        Text(choice.id).font(.caption).foregroundStyle(Color.secondary)
                                    }
                                    Spacer()
                                    Image(systemName: "plus.circle").foregroundStyle(Color.accentColor)
                                }
                                .frame(minHeight: 44)
                                .contentShape(Rectangle())
                            }.buttonStyle(.plain)
                            .accessibilityLabel("Add \(choice.name), \(choice.id)")
                        }
                    }
                }
            }
        }
        .gaiaReadableListContent()
        .navigationTitle("Fallback models")
        .navigationBarTitleDisplayMode(.inline)
        .searchable(text: $query, prompt: "Find a model or provider")
        .task { await load() }
    }

    private func move(_ id: String, by distance: Int) {
        guard let index = selection.firstIndex(of: id), selection.indices.contains(index + distance) else { return }
        selection.swapAt(index, index + distance)
    }

    private func load() async {
        failed = false
        do {
            choices = try await teams.availableFallbackModels()
        } catch { if !Task.isCancelled { failed = true } }
    }
}

struct TeamAssistantPicker: View {
    @Binding var selection: String
    let assistants: [Assistant]

    var body: some View {
        Picker("Assistant", selection: $selection) {
            Text("Default assistant").tag("")
            ForEach(assistants) { assistant in Text(assistant.name).tag(assistant.id) }
            if !selection.isEmpty && !assistants.contains(where: { $0.id == selection }) {
                Text("Unavailable assistant").tag(selection)
            }
        }.pickerStyle(.menu)
        if let assistant = assistants.first(where: { $0.id == selection }) {
            Label(assistant.model, systemImage: "cpu").font(.footnote).foregroundStyle(.secondary)
        }
    }
}

struct TeamPresetEditor: View {
    let clients: TeamClients
    @State var draft: TeamDraft
    var useOnSave = true
    let saved: (AgentTeamPreset?) async -> Void
    @Environment(\.dismiss) private var dismiss
    @State private var assistants: [Assistant] = []
    @State private var loading = true
    @State private var loadFailed = false
    @State private var saving = false
    @State private var pending: (String, [AgentTeamRole], AgentTeamTemplate?, String)?
    @State private var issue: String?
    @State private var outdated = false

    private var unavailable: Bool {
        draft.roles.contains { role in
            !role.assistantId.isEmpty && !assistants.contains { $0.id == role.assistantId }
        }
    }

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    TextField("Team name", text: $draft.name)
                        .accessibilityIdentifier("teams.name")
                } footer: {
                    Text("Save up to \(draft.limit) roles with their assistants. Each conversation starts with fresh workers.")
                }
                if loading { ProgressView("Loading assistants…") }
                if loadFailed {
                    Button("Retry loading assistants") { Task { await loadAssistants() } }
                } else if !loading && unavailable {
                    Label("Replace unavailable assistants to save this team.", systemImage: "exclamationmark.triangle")
                }
                ForEach($draft.roles) { $role in
                    Section {
                        TextField("Role name", text: $role.name)
                        TeamAssistantPicker(selection: $role.assistantId, assistants: assistants)
                        if draft.supportsV2 {
                            NavigationLink {
                                TeamFallbackEditor(selection: $role.fallbackModels, teams: clients.teams)
                            } label: {
                                LabeledContent("Fallback models", value: role.fallbackModels.isEmpty ? "Off" : "\(role.fallbackModels.count) of 3")
                            }
                        }
                        if !role.fallbackModels.isEmpty && !["hybrid", "automatic"].contains(draft.strategy) {
                            Text("Fallbacks are inactive. Choose Hybrid or Automatic under Execution to use them.")
                                .font(.footnote).foregroundStyle(.secondary)
                        }
                        if draft.roles.count > 1 {
                            Button("Remove role", systemImage: "minus.circle", role: .destructive) {
                                let id = role.id
                                draft.roles.removeAll { $0.id == id }
                            }
                            .disabled(draft.tasks.contains { $0.role == role.id })
                            .accessibilityLabel(role.name.isEmpty ? "Remove unnamed role" : "Remove \(role.name)")
                        }
                    } header: {
                        Text("Role \((draft.roles.firstIndex { $0.id == role.id } ?? 0) + 1)")
                    }
                }
                Button("Add role", systemImage: "plus") { draft.roles.append(.init()) }
                    .disabled(draft.roles.count >= draft.limit)
                if draft.supportsTemplates {
                    TeamTemplateSections(draft: $draft, projects: useOnSave ? nil : clients.projects)
                }
                if draft.roles.count > draft.limit {
                    Text("This server supports up to \(draft.limit) roles. Remove extra roles to continue.")
                } else if draft.objective.utf16.count > 2_000 {
                    Text("Use up to 2,000 characters for the objective.")
                } else if !draft.isValid {
                    Text("Enter a team name and a name for each role, up to 80 characters each.")
                        .font(.footnote).foregroundStyle(.secondary)
                }
            }
            .gaiaReadableListContent()
            .safeAreaInset(edge: .top) {
                if let issue {
                    Label(issue, systemImage: "exclamationmark.triangle")
                        .font(.subheadline)
                        .padding()
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .background(.bar)
                }
            }
            .navigationTitle(draft.preset == nil ? "Create team" : "Edit team")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Cancel") { dismiss() }.disabled(saving) }
                ToolbarItem(placement: .confirmationAction) {
                    if saving {
                        ProgressView().accessibilityLabel("Saving team")
                    } else {
                        Button(draft.preset == nil && useOnSave ? "Save and use" : "Save") { Task { await save() } }
                            .disabled(!draft.isValid || unavailable || outdated)
                    }
                }
            }
            .disabled(saving)
            .interactiveDismissDisabled(saving)
            .task { await loadAssistants() }
        }
    }

    private func loadAssistants() async {
        loading = true
        defer { loading = false }
        do {
            assistants = try await clients.assistants.getAssistants()
            loadFailed = false
        } catch { loadFailed = true }
    }

    private func save() async {
        guard !saving, !outdated, draft.isValid, !unavailable, let name = Subagent.validatedName(draft.name) else { return }
        saving = true
        issue = nil
        defer { saving = false }
        let roles = draft.roles.map { $0.savedRole(supportsV2: draft.supportsV2) }
        let template = draft.template
        let key = pending.flatMap { $0.0 == name && $0.1 == roles && $0.2 == template ? $0.3 : nil } ?? UUID().uuidString
        pending = (name, roles, template, key)
        let teams = clients.teams
        do {
            let stored: AgentTeamPreset
            if let preset = draft.preset {
                stored = try await teams.updatePreset(id: preset.id, name: name, roles: roles, template: template,
                    expectedRevision: preset.revision, operationKey: key)
            } else {
                stored = try await teams.createPreset(name: name, roles: roles, template: template, operationKey: key)
            }
            await saved(stored)
            dismiss()
        } catch NetworkError.apiError(409, _, _), NetworkError.httpError(409, _) {
            outdated = draft.preset != nil
            issue = outdated ? "This team changed elsewhere. Close the editor and reopen the latest version."
                : "The team could not be saved. Review the team name and roles."
            await saved(nil)
        } catch {
            issue = "Couldn’t confirm this version. Check the saved roles and retry."
            await saved(nil)
        }
    }
}
