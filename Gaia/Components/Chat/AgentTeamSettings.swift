import GaiaSDK
import SwiftUI

struct TeamClients {
    let teams: AgentTeamsClient
    let assistants: AssistantsClient

    let media: MediaLibraryService

    init(teams: AgentTeamsClient, assistants: AssistantsClient, media: MediaLibraryService) {
        self.teams = teams
        self.assistants = assistants
        self.media = media
    }

    init(services: ServiceBundle) {
        self.init(teams: services.subagentsService.teams, assistants: services.assistantService,
                  media: services.mediaLibraryService)
    }
}

/// The old boolean remains the wire format for both Off and ordinary Subagents.
struct AgentTeamSettings: View {
    let clients: TeamClients
    let controlID: String
    @Binding var value: DelegationSettings

    init(services: ServiceBundle, value: Binding<DelegationSettings>, controlID: String = "chat.delegation") {
        self.init(clients: TeamClients(services: services), value: value, controlID: controlID)
    }

    init(clients: TeamClients, value: Binding<DelegationSettings>, controlID: String = "chat.delegation") {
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
        Binding(get: { value.usesTeam ? "team" : value.enabled ? "standard" : "off" }, set: { mode in
            if mode == "team", value.usesTeam { return }
            value = DelegationSettings(enabled: mode != "off", mode: mode == "team" ? "team" : nil)
        })
    }

    private var current: AgentTeamPreset? { catalog?.presets.first { $0.id == value.teamId } }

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
            Picker("Agent delegation", selection: mode) {
                Text("Off").tag("off")
                Text("Subagents").tag("standard")
                Text("Agent Teams").tag("team").disabled(catalog?.enabled != true)
            }
            .pickerStyle(.menu)
            .accessibilityIdentifier(controlID)
            .accessibilityValue(value.usesTeam ? "Agent Teams" : value.enabled ? "Subagents" : "Off")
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
            ForEach(catalog.presets) { preset in Text(preset.name).tag(preset.id) }
            if let id = value.teamId, current == nil { Text("Unavailable team").tag(id) }
        }
        .pickerStyle(.menu)
        if let current {
            Text(current.roles.map(\.name).joined(separator: " · ")).font(.subheadline)
            HStack {
                Button {
                    edit = TeamDraft(preset: current, limits: catalog.limits)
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
                    Button("Cancel", role: .cancel) {}
                } message: { _ in
                    Text("Chats using this team may need a new selection. Existing plans remain available.")
                }
            }
            .buttonStyle(.borderless)
        } else if value.teamId != nil {
            Label("Choose another team before starting new work.", systemImage: "exclamationmark.triangle")
                .font(.footnote)
        }
        Button("Create team", systemImage: "person.2.badge.plus") { edit = TeamDraft(limits: catalog.limits) }
            .accessibilityIdentifier("teams.create")
            .sheet(item: $edit) { draft in
                TeamPresetEditor(clients: clients, draft: draft) { preset in
                    await refresh()
                    if let preset, value.teamId != preset.id {
                        value = DelegationSettings(enabled: true, mode: "team", teamId: preset.id)
                    }
                }
            }
        Text("The lead plans tasks and reviews results. Open the team in chat to adjust dependencies. Extra model calls may increase usage.")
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
    var name: String
    var roles: [Role]

    init(preset: AgentTeamPreset? = nil, limits: AgentTeamLimits? = nil) {
        self.preset = preset
        limit = min(64, limits?.maxTasks ?? 64)
        name = preset?.name ?? ""
        roles = preset?.roles.map { Role(id: $0.key, name: $0.name, assistantId: $0.assistantId ?? "") } ?? [Role()]
    }

    var isValid: Bool {
        !roles.isEmpty && roles.count <= limit
            && ([name] + roles.map(\.name)).allSatisfy { Subagent.validatedName($0) != nil }
    }

    struct Role: Identifiable {
        var id = "role_" + UUID().uuidString.prefix(8)
        var name = ""
        var assistantId = ""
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
    let saved: (AgentTeamPreset?) async -> Void
    @Environment(\.dismiss) private var dismiss
    @State private var assistants: [Assistant] = []
    @State private var loading = true
    @State private var loadFailed = false
    @State private var saving = false
    @State private var pending: (String, [AgentTeamRole], String)?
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
                        if draft.roles.count > 1 {
                            Button("Remove role", systemImage: "minus.circle", role: .destructive) {
                                let id = role.id
                                draft.roles.removeAll { $0.id == id }
                            }
                            .accessibilityLabel(role.name.isEmpty ? "Remove unnamed role" : "Remove \(role.name)")
                        }
                    } header: {
                        Text("Role \((draft.roles.firstIndex { $0.id == role.id } ?? 0) + 1)")
                    }
                }
                Button("Add role", systemImage: "plus") { draft.roles.append(.init()) }
                    .disabled(draft.roles.count >= draft.limit)
                if draft.roles.count > draft.limit {
                    Text("This server supports up to \(draft.limit) roles. Remove extra roles to continue.")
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
                        Button(draft.preset == nil ? "Save and use" : "Save") { Task { await save() } }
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
        let roles = draft.roles.map {
            AgentTeamRole(key: $0.id, name: Subagent.validatedName($0.name) ?? $0.name,
                          assistantId: $0.assistantId.isEmpty ? nil : $0.assistantId)
        }
        let key = pending.flatMap { $0.0 == name && $0.1 == roles ? $0.2 : nil } ?? UUID().uuidString
        pending = (name, roles, key)
        let teams = clients.teams
        do {
            let stored: AgentTeamPreset
            if let preset = draft.preset {
                stored = try await teams.updatePreset(id: preset.id, name: name, roles: roles,
                    expectedRevision: preset.revision, operationKey: key)
            } else {
                stored = try await teams.createPreset(name: name, roles: roles, operationKey: key)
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
