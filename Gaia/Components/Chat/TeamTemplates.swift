import GaiaSDK
import SwiftUI

struct TeamStrategyPicker: View {
    @Binding var strategy: String
    static let choices = ["lead", "hybrid", "automatic", "supervised"]

    static func title(_ key: String) -> String {
        switch key {
        case "lead": "Lead managed"
        case "supervised": "Human supervised"
        default: key.capitalized
        }
    }

    static func explanation(_ key: String) -> String {
        switch key {
        case "lead": "The lead assigns tasks and reviews results."
        case "hybrid": "GAIA assigns ready tasks. The lead reviews the results."
        case "automatic": "GAIA schedules eligible work and checks supported requirements. Tool approvals still apply."
        case "supervised": "You assign each task and review its result. Open the team plan in chat to continue."
        default: "Choose a strategy supported by this app."
        }
    }

    var body: some View {
        Picker("Execution", selection: $strategy) {
            ForEach(Self.choices, id: \.self) { key in
                Text(Self.title(key)).tag(key)
            }
            if !Self.choices.contains(strategy) { Text(strategy).tag(strategy) }
        }
        Text(Self.explanation(strategy)).font(.footnote).foregroundStyle(.secondary)
    }
}

protocol TeamReviewTask {
    var key: String { get }
    var role: String { get }
    var independentReview: Bool? { get }
    var dependsOn: [String] { get }
}

extension AgentTeamTaskSpec: TeamReviewTask {}
extension AgentTeamTask: TeamReviewTask {}

struct TeamOutputField: Identifiable {
    let id = UUID()
    var key = ""
    var type = "string"
    var required = true

    static let types = ["string", "number", "integer", "boolean"]
    var valid: Bool {
        TeamRequirements.validKey(key) && key != "constructor" && key != "prototype" && Self.types.contains(type)
    }
}

struct TeamRequirements {
    var expectedResult = ""
    var findings = ""
    var artifacts = ""
    var resources = ""
    var readResources = ""
    var independent = false
    var attempts = 0
    var requests = ""
    var fields: [TeamOutputField]

    init(expected: String? = nil, findings: [String]? = nil, artifacts: [String]? = nil, resources: [String]? = nil,
         readResources: [String]? = nil, independent: Bool? = nil, attempts: Int? = nil, requests: Int? = nil, schema: AgentTeamResultSchema? = nil) {
        self.requests = requests.map(String.init) ?? ""
        fields = schema?.properties.sorted { $0.key < $1.key }.map { key, field in
            TeamOutputField(key: key, type: field.type, required: schema?.required.contains(key) == true)
        } ?? []
        self.expectedResult = expected ?? ""
        self.findings = (findings ?? []).joined(separator: ", ")
        self.artifacts = (artifacts ?? []).joined(separator: ", ")
        self.resources = (resources ?? []).joined(separator: ", ")
        self.readResources = (readResources ?? []).joined(separator: ", ")
        self.independent = independent == true
        self.attempts = attempts ?? 0
    }

    static func validKey(_ key: String) -> Bool {
        key.range(of: #"^[A-Za-z][A-Za-z0-9_-]{0,47}\z"#, options: .regularExpression) != nil
    }

    static func keys(_ raw: String) -> [String] {
        raw.split(separator: ",").map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }.filter { !$0.isEmpty }
    }

    func reviewIssue(key: String, role: String, dependencies: Set<String>, tasks: [some TeamReviewTask]) -> String? {
        if independent && dependencies.isEmpty { return "Select at least one prerequisite for an independent review." }
        for task in tasks where task.key != key && task.role == role {
            if independent && dependencies.contains(task.key) {
                return "Choose a different role from prerequisite \(task.key) for this review."
            }
            if task.independentReview == true && task.dependsOn.contains(key) {
                return "Choose a different role from independent reviewer \(task.key)."
            }
        }
        return nil
    }

    var contractIssue: String? {
        if !Set(Self.keys(resources)).isDisjoint(with: Self.keys(readResources)) {
            return "Use each resource as either shared or exclusive."
        }
        if !requests.isEmpty && !(1...1000).contains(Int(requests) ?? 0) {
            return "Enter a model call limit from 1 to 1,000 or leave it blank."
        }
        if !fields.isEmpty && !expectedResult.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            return "Use an exact result or structured fields. Remove one before saving."
        }
        if fields.count > 12 || !fields.allSatisfy(\.valid) || Set(fields.map(\.key)).count != fields.count {
            return "Use distinct field names starting with a letter. Avoid constructor and prototype."
        }
        return nil
    }

    var schema: AgentTeamResultSchema? {
        guard !fields.isEmpty, contractIssue == nil else { return nil }
        let values = fields.map { ($0.key, AgentTeamResultSchema.Field(type: $0.type)) }
        return AgentTeamResultSchema(properties: Dictionary(uniqueKeysWithValues: values),
                                     required: fields.filter(\.required).map(\.key))
    }

    func valid(maxAttempts: Int) -> Bool {
        guard contractIssue == nil, expectedResult.utf16.count <= 2_000, attempts >= 0, attempts <= maxAttempts else { return false }
        return [(findings, 4), (artifacts, 4), (resources, 8), (readResources, 8)].allSatisfy { raw, limit in
            let items = Self.keys(raw)
            return items.count <= limit && Set(items).count == items.count && items.allSatisfy(Self.validKey)
        }
    }

    func spec(key: String, role: String, instructions: String, acceptance: String,
              dependencies: [String], allowMessages: Bool) -> AgentTeamTaskSpec {
        func optionalKeys(_ value: String) -> [String]? {
            let keys = Self.keys(value)
            return keys.isEmpty ? nil : keys
        }
        let expected = expectedResult.trimmingCharacters(in: .whitespacesAndNewlines)
        return AgentTeamTaskSpec(key: key, role: role, instructions: instructions, acceptance: acceptance,
                                 dependsOn: dependencies, allowMessages: allowMessages,
                                 expectedResult: expected.isEmpty ? nil : expected,
                                 requiredFindings: optionalKeys(findings), requiredArtifacts: optionalKeys(artifacts),
                                 resources: optionalKeys(resources), readResources: optionalKeys(readResources),
                                 independentReview: independent ? true : nil,
                                 maxAttempts: attempts > 0 ? attempts : nil, maxRequests: Int(requests), resultSchema: schema)
    }
}

struct TeamRequirementsSection: View {
    @Binding var requirements: TeamRequirements
    let maxAttempts: Int
    var supportsSharedResources = false
    var lockedLimit = false
    var reviewIssue: String?

    var body: some View {
        Section {
            if requirements.fields.isEmpty || !requirements.expectedResult.isEmpty {
                field("Exact result", hint: "Optional expected text", value: $requirements.expectedResult)
            }
            if requirements.expectedResult.isEmpty || !requirements.fields.isEmpty {
                NavigationLink {
                    TeamOutputEditor(requirements: $requirements)
                } label: {
                    LabeledContent("Structured result", value: requirements.fields.isEmpty ? "Off" : "\(requirements.fields.count) fields")
                }
            }
            Text("Required evidence always needs review. A format check cannot judge the quality of the result.")
                .font(.footnote).foregroundStyle(.secondary)
            field("Model call limit", hint: "Team default", value: $requirements.requests)
                .keyboardType(.numberPad)
            field("Required findings", hint: "summary, checks", value: $requirements.findings)
            field("Required artifacts", hint: "report", value: $requirements.artifacts)
            field("Exclusive resources", hint: "spreadsheet, browser", value: $requirements.resources)
            if supportsSharedResources {
                field("Shared resources (read only)", hint: "catalog, reference", value: $requirements.readResources)
                Text("Readers can share a resource. Exclusive access waits for other readers and writers, including those in other runs.")
                    .font(.footnote).foregroundStyle(.secondary)
            }
            Toggle("Independent reviewer", isOn: $requirements.independent)
            Picker("Attempt limit", selection: $requirements.attempts) {
                Text("Team default").tag(0)
                ForEach(1...max(1, maxAttempts), id: \.self) { Text("\($0)").tag($0) }
            }
            .disabled(lockedLimit)
            if let reviewIssue {
                Label(reviewIssue, systemImage: "exclamationmark.triangle").font(.footnote)
            }
            if let issue = requirements.contractIssue {
                Label(issue, systemImage: "exclamationmark.triangle").font(.footnote)
            } else if !requirements.valid(maxAttempts: maxAttempts) {
                Label("Limit expected text to 2,000 characters. Use distinct keys of 1–48 characters. Start with a letter and use letters, digits, hyphens or underscores.",
                      systemImage: "exclamationmark.triangle").font(.footnote)
            }
        } header: {
            Text("Requirements")
        } footer: {
            Text("Separate keys with commas. Up to four findings, four artifacts and eight keys per resource field. Independent reviewers must be different workers from their prerequisites.")
        }
    }

    private func field(_ label: String, hint: String, value: Binding<String>) -> some View {
        VStack(alignment: .leading) {
            Text(label).font(.caption.weight(.medium)).foregroundStyle(.secondary)
            TextField(hint, text: value, axis: .vertical)
                .accessibilityLabel(label)
                .autocorrectionDisabled().textInputAutocapitalization(.never)
        }
    }
}

private struct TeamOutputEditor: View {
    @Binding var requirements: TeamRequirements

    var body: some View {
        Form {
            Section {
                Text("Choose up to 12 fields for the worker’s JSON result. Remove all fields to allow free text.")
                if let issue = requirements.contractIssue {
                    Label(issue, systemImage: "exclamationmark.triangle").font(.footnote)
                }
            } footer: {
                Text("Use 1–48 characters. Start with a letter and use letters, digits, underscores or hyphens.")
            }
            ForEach($requirements.fields) { $field in
                Section {
                    TextField("Field name", text: $field.key)
                        .autocorrectionDisabled().textInputAutocapitalization(.never)
                    Picker("Type", selection: $field.type) {
                        ForEach(TeamOutputField.types, id: \.self) { type in Text(type.capitalized).tag(type) }
                        if !TeamOutputField.types.contains(field.type) { Text(field.type).tag(field.type) }
                    }
                    Toggle("Required", isOn: $field.required)
                    Button("Remove field", role: .destructive) {
                        let id = field.id
                        requirements.fields.removeAll { $0.id == id }
                    }
                }
            }
            Button("Add field", systemImage: "plus.circle") {
                requirements.fields.append(TeamOutputField())
            }.disabled(requirements.fields.count >= 12)
        }
        .gaiaReadableListContent()
        .navigationTitle("Structured result")
        .navigationBarTitleDisplayMode(.inline)
    }
}

struct TemplateTaskDraft: Identifiable {
    let id = UUID()
    let originalKey: String?
    var key: String
    var role: String
    var instructions: String
    var acceptance: String
    var dependencies: Set<String>
    var messages: Bool
    var requirements: TeamRequirements

    init(task: AgentTeamTaskSpec? = nil, firstRole: String = "") {
        originalKey = task?.key
        key = task?.key ?? ""
        role = task?.role ?? firstRole
        instructions = task?.instructions ?? ""
        acceptance = task?.acceptance ?? ""
        dependencies = Set(task?.dependsOn ?? [])
        messages = task?.allowMessages == true
        requirements = .init(expected: task?.expectedResult, findings: task?.requiredFindings, artifacts: task?.requiredArtifacts,
                             resources: task?.resources, readResources: task?.readResources,
                             independent: task?.independentReview, attempts: task?.maxAttempts,
                             requests: task?.maxRequests, schema: task?.resultSchema)
    }

    init(newTaskIn team: TeamDraft) {
        let named = team.roles.first { Subagent.validatedName($0.name) != nil }
        self.init(firstRole: named?.id ?? "")
        let used = Set(team.tasks.map(\.key))
        var number = team.tasks.count + 1
        while used.contains("Task\(number)") { number += 1 }
        key = "Task\(number)"
    }

    func choices(in tasks: [AgentTeamTaskSpec]) -> [AgentTeamTaskSpec] {
        var excluded: Set<String> = [key]
        var previous: Int
        repeat {
            previous = excluded.count
            for task in tasks where !excluded.isDisjoint(with: task.dependsOn) { excluded.insert(task.key) }
        } while previous < excluded.count
        return tasks.filter { !excluded.contains($0.key) }
    }

    func reviewIssue(in team: TeamDraft) -> String? {
        requirements.reviewIssue(key: key, role: role, dependencies: dependencies, tasks: team.tasks)
    }

    func dependencyBudget(in team: TeamDraft) -> Int {
        let used = team.tasks.filter { $0.key != originalKey }.reduce(0) { $0 + $1.dependsOn.count }
        return max(0, team.dependencyLimit - used)
    }

    func validated(in team: TeamDraft) -> AgentTeamTaskSpec? {
        let text = instructions.trimmingCharacters(in: .whitespacesAndNewlines)
        let criteria = acceptance.trimmingCharacters(in: .whitespacesAndNewlines)
        let available = choices(in: team.tasks).map(\.key)
        let selected = available.filter(dependencies.contains)
        guard !text.isEmpty, text.utf16.count <= 12_000, !criteria.isEmpty, criteria.utf16.count <= 2_000,
              TeamRequirements.validKey(key), team.roles.contains(where: { $0.id == role }),
              originalKey == key || !team.tasks.contains(where: { $0.key == key }),
              requirements.valid(maxAttempts: team.maxAttempts), selected.count == dependencies.count,
              reviewIssue(in: team) == nil, dependencies.count <= dependencyBudget(in: team) else { return nil }
        return requirements.spec(key: key, role: role, instructions: text, acceptance: criteria,
                                 dependencies: selected, allowMessages: messages)
    }
}


struct TeamTemplateSections: View {
    @Binding var draft: TeamDraft
    let projects: ProjectsClient?
    @State private var available: [GaiaProject] = []
    @State private var failed = false
    @State private var editing: TemplateTaskDraft?

    var body: some View {
        Section("Coordination") {
            TeamStrategyPicker(strategy: $draft.strategy)
            Toggle("Use only the listed roles", isOn: $draft.strictRoles)
            if projects != nil {
                Picker("Project", selection: $draft.projectId) {
                    Text("No project").tag("")
                    ForEach(available) { Text($0.name).tag($0.id) }
                    if !draft.projectId.isEmpty && !available.contains(where: { $0.id == draft.projectId }) {
                        Text("Saved project").tag(draft.projectId)
                    }
                }
                if failed { Button("Retry loading projects") { Task { await load() } } }
            } else if !draft.projectId.isEmpty {
                Label("This team is available in this project only.", systemImage: "folder")
            }
            if draft.supportsV2 {
                if !draft.projectId.isEmpty {
                    Toggle("Reuse project knowledge", isOn: $draft.shareKnowledge)
                    Text("Future runs of this team in this project can reuse accepted findings and linked artifact text from successful runs.")
                        .font(.footnote).foregroundStyle(.secondary)
                } else if projects != nil {
                    Text("Select a project to enable reuse of findings across runs.")
                        .font(.footnote).foregroundStyle(.secondary)
                }
            }
        }
        .task { if available.isEmpty && !failed { await load() } }
        Section {
            TextField("Team objective (optional)", text: $draft.objective, axis: .vertical)
            ForEach(draft.tasks, id: \.key) { task in
                Button {
                    editing = TemplateTaskDraft(task: task)
                } label: {
                    VStack(alignment: .leading, spacing: 4) {
                        let role = draft.roles.first(where: { $0.id == task.role })?.name ?? task.role
                        Text("\(task.key) · \(role)").font(.headline)
                        Text(task.instructions).font(.subheadline).foregroundStyle(.secondary).lineLimit(2)
                        if !task.dependsOn.isEmpty {
                            Label(task.dependsOn.joined(separator: ", "), systemImage: "arrow.turn.down.right")
                                .font(.caption).foregroundStyle(.secondary).accessibilityLabel("Depends on \(task.dependsOn.joined(separator: ", "))")
                        }
                    }
                }
            }
            Button("Add task", systemImage: "plus.circle") {
                editing = TemplateTaskDraft(newTaskIn: draft)
            }
            .disabled(draft.tasks.count >= draft.limit || !draft.roles.contains { Subagent.validatedName($0.name) != nil })
        } header: {
            Text("Reusable plan · \(draft.tasks.count) of \(draft.limit)")
        } footer: {
            Text("Name the roles above before adding tasks. Roles used by a task must be reassigned before removal. Leave the plan empty to let the lead plan each request.")
        }
        .sheet(item: $editing) { task in TemplateTaskSheet(team: $draft, task: task) }
    }

    private func load() async {
        guard let projects else { return }
        do {
            available = try await projects.list()
            failed = false
        } catch { if !Task.isCancelled { failed = true } }
    }
}

struct TemplateTaskSheet: View {
    @Binding var team: TeamDraft
    @State var task: TemplateTaskDraft
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        NavigationStack {
            Form {
                Section("Assignment") {
                    if let key = task.originalKey {
                        LabeledContent("Task key", value: key)
                    } else {
                        LabeledContent("Task key") {
                            TextField("Task key", text: $task.key)
                                .autocorrectionDisabled().textInputAutocapitalization(.never).multilineTextAlignment(.trailing)
                        }
                        if !TeamRequirements.validKey(task.key) || team.tasks.contains(where: { $0.key == task.key }) {
                            Text("Choose a unique key beginning with a letter, such as Review. Use letters, digits, underscores or hyphens, up to 48 characters.")
                                .font(.footnote).foregroundStyle(.secondary)
                        }
                    }
                    Picker("Role", selection: $task.role) {
                        ForEach(team.roles) { Text($0.name.isEmpty ? "Unnamed role" : $0.name).tag($0.id) }
                    }
                    VStack(alignment: .leading, spacing: 4) {
                        Text("Instructions").font(.caption.weight(.medium)).foregroundStyle(.secondary)
                        TextField("What should this worker do?", text: $task.instructions, axis: .vertical)
                            .accessibilityLabel("Worker instructions")
                    }
                    VStack(alignment: .leading, spacing: 4) {
                        Text("Acceptance criteria").font(.caption.weight(.medium)).foregroundStyle(.secondary)
                        TextField("How will you verify the result?", text: $task.acceptance, axis: .vertical)
                            .accessibilityLabel("Acceptance criteria")
                    }
                    if task.instructions.utf16.count > 12_000 || task.acceptance.utf16.count > 2_000 {
                        Text("Use up to 12,000 characters for instructions and 2,000 for acceptance criteria.")
                            .font(.footnote).foregroundStyle(.secondary)
                    }
                    if team.messaging {
                        Toggle("Allow peer messages", isOn: $task.messages)
                        Text("Both workers must be active and allow messages. Use separate tasks with no dependency between them for live discussion.")
                            .font(.footnote).foregroundStyle(.secondary)
                    }
                }
                let choices = task.choices(in: team.tasks)
                if !choices.isEmpty {
                    let budget = task.dependencyBudget(in: team)
                    Section {
                        ForEach(choices, id: \.key) { other in
                            let role = team.roles.first { $0.id == other.role }?.name ?? other.role
                            Toggle("\(other.key) · \(role)", isOn: Binding(get: { task.dependencies.contains(other.key) }, set: { on in
                                if on { task.dependencies.insert(other.key) } else { task.dependencies.remove(other.key) }
                            }))
                            .disabled(!task.dependencies.contains(other.key) && task.dependencies.count >= budget)
                        }
                    } header: {
                        Text("Depends on · \(task.dependencies.count) selected")
                    } footer: {
                        if task.dependencies.count >= budget {
                            Text("The plan has reached its dependency limit. Remove a dependency before adding another.")
                        } else {
                            Text("Work can start once every selected result is accepted. Tasks that depend on this one are excluded.")
                        }
                    }
                }
                TeamRequirementsSection(requirements: $task.requirements, maxAttempts: team.maxAttempts,
                                        supportsSharedResources: team.supportsV2, reviewIssue: task.reviewIssue(in: team))
                if let key = task.originalKey {
                    if team.tasks.contains(where: { $0.dependsOn.contains(key) }) {
                        Text("Remove this task from its dependents before deleting it.")
                    } else {
                        Button("Remove task", role: .destructive) {
                            team.tasks.removeAll { $0.key == key }
                            dismiss()
                        }
                    }
                }
            }
            .gaiaReadableListContent()
            .navigationTitle(task.originalKey == nil ? "Add task" : "Edit task")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Cancel") { dismiss() } }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Done") {
                        guard let spec = task.validated(in: team) else { return }
                        if let index = team.tasks.firstIndex(where: { $0.key == task.originalKey }) {
                            team.tasks[index] = spec
                        } else { team.tasks.append(spec) }
                        dismiss()
                    }.disabled(task.validated(in: team) == nil)
                }
            }
        }
    }
}

/// Manage templates without changing the active conversation's delegation.
struct TeamLibrary: View {
    let clients: TeamClients
    @State private var catalog: AgentTeamCatalog?
    @State private var editing: TeamDraft?
    @State private var deleting: AgentTeamPreset?
    @State private var failure: String?
    @State private var query = ""
    @State private var projects: [GaiaProject] = []
    @State private var pending: (String, Int, String)?
    @State private var removing = false

    var body: some View {
        List {
            if let failure {
                Label(failure, systemImage: "exclamationmark.circle")
                Button("Reload teams") { Task { await refresh() } }
            }
            if let catalog {
                if catalog.enabled {
                    library(catalog)
                } else {
                    ContentUnavailableView("Agent Teams disabled", systemImage: "person.3",
                        description: Text("Ask the server administrator to enable Agent Teams."))
                }
            } else if failure == nil { ProgressView("Loading teams…") }
        }
        .gaiaReadableListContent()
        .navigationTitle("Agent Teams")
        .searchable(text: $query, prompt: "Find a team")
        .toolbar {
            if let catalog, catalog.enabled {
                Button("Create team", systemImage: "plus") { editing = TeamDraft(catalog: catalog) }
            }
        }
        .disabled(removing)
        .confirmationDialog("Delete this team?", isPresented: Binding(
            get: { deleting != nil }, set: { if !$0 { deleting = nil } }
        ), titleVisibility: .visible, presenting: deleting) { team in
            Button("Delete \(team.name)", role: .destructive) { Task { await remove(team) } }
        } message: { _ in Text("Existing runs are preserved. Chats using this team may need a new selection.") }
        .sheet(item: $editing) { draft in
            TeamPresetEditor(clients: clients, draft: draft, useOnSave: false) { _ in await refresh() }
        }
        .task { await refresh() }
        .refreshable { await refresh() }
    }

    @ViewBuilder private func library(_ catalog: AgentTeamCatalog) -> some View {
        let matches = catalog.presets.filter { team in
            let names = [team.name, team.objective ?? "", projectName(team) ?? ""] + team.roles.map(\.name)
            return query.isEmpty || names.contains { $0.localizedCaseInsensitiveContains(query) }
        }
        if matches.isEmpty {
            if query.isEmpty {
                ContentUnavailableView {
                    Label("Create your first team", systemImage: "person.3")
                } description: {
                    Text("Save specialist roles, then choose your team under Agent delegation in chat or Assistant settings.")
                } actions: {
                    Button("Create team") { editing = TeamDraft(catalog: catalog) }.buttonStyle(.borderedProminent)
                }
            } else { ContentUnavailableView.search(text: query) }
        } else {
            Section {
                ForEach(matches) { team in
                    HStack {
                        Button { editing = TeamDraft(preset: team, catalog: catalog) } label: {
                            VStack(alignment: .leading, spacing: 5) {
                                Text(team.name).font(.headline).foregroundStyle(.primary)
                                Text(team.roles.map(\.name).joined(separator: ", ")).font(.subheadline).foregroundStyle(.secondary)
                                if let scope = projectName(team) {
                                    Label(scope, systemImage: "folder").font(.caption).foregroundStyle(.secondary)
                                }
                                if team.shareKnowledge == true && team.projectId != nil {
                                    Label("Reuses project knowledge", systemImage: "books.vertical")
                                        .font(.caption).foregroundStyle(.secondary)
                                }
                                let count = team.tasks?.count ?? 0
                                let plan = if count == 0 {
                                    "Flexible plan"
                                } else if count == 1 {
                                    "1 task"
                                } else {
                                    "\(count) tasks"
                                }
                                Text("\(TeamStrategyPicker.title(team.strategy ?? "lead")) · \(plan) · v\(team.revision)")
                                    .font(.caption).foregroundStyle(.secondary)
                            }
                            .frame(maxWidth: .infinity, minHeight: 44, alignment: .leading)
                            .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                        .accessibilityHint("Edit team")
                        Menu {
                            Button("Edit", systemImage: "pencil") { editing = TeamDraft(preset: team, catalog: catalog) }
                            Button("Delete", systemImage: "trash", role: .destructive) { deleting = team }
                        } label: {
                            Image(systemName: "ellipsis.circle").frame(minWidth: 44, minHeight: 44)
                        }.accessibilityLabel("Actions for \(team.name)")
                    }
                }
            } footer: {
                Text("Choose a saved team under Agent delegation in chat or Assistant settings. Changes apply to future runs.")
            }
        }
    }

    private func projectName(_ team: AgentTeamPreset) -> String? {
        guard let id = team.projectId else { return nil }
        return projects.first { $0.id == id }?.name ?? "Project team"
    }

    private func refresh() async {
        do {
            let result = try await clients.teams.catalog()
            guard !Task.isCancelled else { return }
            catalog = result
            failure = nil
            if result.enabled, result.presets.contains(where: { $0.projectId != nil }), let service = clients.projects {
                let names = try? await service.list()
                if !Task.isCancelled { projects = names ?? [] }
            }
        } catch { if !Task.isCancelled { failure = "Couldn’t load saved teams." } }
    }

    private func remove(_ team: AgentTeamPreset) async {
        guard !removing else { return }
        removing = true
        defer { removing = false }
        let key = pending.flatMap { $0.0 == team.id && $0.1 == team.revision ? $0.2 : nil } ?? UUID().uuidString
        pending = (team.id, team.revision, key)
        do {
            try await clients.teams.deletePreset(id: team.id, expectedRevision: team.revision, operationKey: key)
            pending = nil
            await refresh()
        } catch {
            await refresh()
            failure = "Deletion unconfirmed. Check the list before retrying."
        }
    }
}
