import GaiaSDK
import SwiftUI

struct TeamViewPicker: View {
    @Binding var selection: String
    @Environment(\.dynamicTypeSize) private var typeSize

    private var picker: some View {
        Picker("Team view", selection: $selection) {
            ForEach(["Plan", "Agents", "Activity"], id: \.self) { Text($0) }
        }
    }

    var body: some View {
        if typeSize.isAccessibilitySize { picker.pickerStyle(.menu) }
        else { picker.pickerStyle(.segmented) }
    }
}

struct TeamPlanSections: View {
    @ObservedObject var plan: TeamPlanModel
    let group: SubagentActivity
    let tab: String
    @ObservedObject var owner: SubagentActivityModel
    let services: ServiceBundle
    let audioPlaybackAllowed: Bool
    var showActivity: (() -> Void)? = nil
    @Binding var action: TeamAction?

    private var board: AgentTeam? { plan.board?.rootRunId == group.id ? plan.board : nil }

    var body: some View {
        if let error = plan.error {
            Section {
                Label(error, systemImage: "exclamationmark.circle")
                Button("Refresh plan") { Task { await plan.refresh(service: services.subagentsService) } }
            }
        }
        if let notice = plan.notice {
            Section {
                Text(notice).id("team.notice")
                if plan.canRetry {
                    Button("Retry original change") { Task { await plan.retry(service: services.subagentsService) } }
                }
            }
        }
        if plan.writing { ProgressView("Saving change…") }
        if let board {
            if tab == "Activity" {
                TeamActivitySections(board: board, events: plan.events, context: self)
            } else {
                Section { overview(board) }
                ForEach(board.tasks, id: \.key) { task in
                    taskSection(task, on: board)
                }
            }
        } else if group.team == nil {
            Section {
                if [.queued, .running].contains(group.parent.status) {
                    Text("The lead can plan the work or answer directly. Start a plan to define the first task yourself.")
                    Button("Start plan", systemImage: "list.bullet.clipboard") {
                        action = TeamAction(board: nil, kind: .task(nil))
                    }.disabled(!plan.canStart)
                } else {
                    Text("The lead finished without creating a shared plan.").foregroundStyle(.secondary)
                }
            }
        } else if plan.error == nil {
            ProgressView("Loading team plan…")
        }
    }

    @ViewBuilder private func overview(_ board: AgentTeam) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            Text(board.objective).font(.headline).textSelection(.enabled)
            let count = board.tasks.filter { $0.state == "accepted" }.count
            Text("\(board.status.teamLabel) · \(count) of \(board.tasks.count) accepted")
                .font(.subheadline).foregroundStyle(.secondary)
            if !board.tasks.isEmpty {
                ProgressView(value: Double(count), total: Double(board.tasks.count))
                    .accessibilityLabel("Accepted tasks")
            }
            let needsReview = board.tasks.filter { $0.state == "review" }.count
            if needsReview > 0 {
                Label("\(needsReview) awaiting review", systemImage: "checklist")
                    .font(.subheadline.weight(.medium))
            }
        }.padding(.vertical, 4)
        if let showActivity, board.limits?.messaging == true || !board.notes.isEmpty {
            Button(action: showActivity) {
                Label("Peer messages · \(board.notes.count)", systemImage: "bubble.left.and.bubble.right")
            }.accessibilityHint("See participants and inbox retrieval in Activity")
        }
        if plan.canEdit && board.tasks.count < min(64, board.limits?.maxTasks ?? 64) {
            Button("Add task", systemImage: "plus") {
                action = TeamAction(board: board, kind: .task(nil))
            }.accessibilityIdentifier("teams.task.add")
        }
    }

    @ViewBuilder private func taskSection(_ task: AgentTeamTask, on board: AgentTeam) -> some View {
        Section {
            VStack(alignment: .leading, spacing: 8) {
                TeamStatusRow(task: task, board: board)
                Text(task.instructions).textSelection(.enabled)
                if task.allowMessages == true && board.limits?.messaging == true {
                    Label("Peer messages enabled", systemImage: "bubble.left.and.bubble.right")
                        .font(.footnote).foregroundStyle(.secondary)
                }
            }.padding(.vertical, 4)
            if !task.dependsOn.isEmpty {
                VStack(alignment: .leading, spacing: 6) {
                    Text("Depends on").font(.caption.weight(.medium)).foregroundStyle(.secondary)
                    ForEach(task.dependsOn, id: \.self) { id in
                        let state = board.tasks.first { $0.key == id }?.state
                        Label("\(board.taskLabel(id)) · \(state?.teamLabel ?? "Unavailable")",
                              systemImage: state == "accepted" ? "checkmark.circle" : "clock")
                            .font(.subheadline)
                    }
                }.accessibilityElement(children: .combine)
            }
            TeamDetail(label: "Acceptance criteria", value: task.acceptance)
            if let reason = task.reason, task.attempts.last?.reason != reason {
                TeamDetail(label: "Reason", value: reason)
            }
            ForEach(task.attempts, id: \.childRunId) { attempt in
                attemptRow(attempt, task: task, board: board)
            }
            ForEach(task.findings ?? [], id: \.key) { finding in
                TeamDetail(label: "Finding · \(finding.key)", value: finding.text)
                ForEach(Array(Set(finding.mediaIds ?? [])).sorted(), id: \.self) { id in
                    NavigationLink {
                        MediaLibraryView(services: services, initialMediaId: id)
                    } label: {
                        Label("View evidence · \(id.prefix(8))", systemImage: "paperclip")
                    }.disabled(!audioPlaybackAllowed)
                        .accessibilityHint(audioPlaybackAllowed ? "Open in Media Library" : "Available after the call ends")
                }
            }
            if plan.canEdit { controls(task, board: board) }
        }
    }

    @ViewBuilder private func attemptRow(_ attempt: AgentTeamAttempt, task: AgentTeamTask, board: AgentTeam) -> some View {
        if let instructions = attempt.instructions, instructions != task.instructions {
            TeamDetail(label: "Attempt \(attempt.attempt) · Original instructions", value: instructions)
        }
        ForEach(Array(attempt.inputs.enumerated()), id: \.offset) { _, item in
            let source = board.tasks.first { $0.key == item.taskKey && $0.revision == item.revision }
            let finding = source?.findings?.first { $0.key == item.findingKey }
            TeamDetail(label: "Source · \(board.taskLabel(item.taskKey)) · \(item.findingKey) · v\(item.revision)",
                       value: finding?.text ?? "Source revision unavailable.")
        }
        if let result = attempt.result, !result.isEmpty { TeamDetail(label: "Result", value: result) }
        if let decision = attempt.decision {
            TeamDetail(label: "Decision · \(decision.teamLabel)", value: attempt.reason ?? "No reason provided.")
        }
        attemptLink(attempt, board: board)
    }

    @ViewBuilder fileprivate func attemptLink(_ attempt: AgentTeamAttempt, board: AgentTeam) -> some View {
        if let worker = group.workers.first(where: { $0.id == attempt.subagentId }) {
            NavigationLink {
                SubagentWorkerView(
                    worker: worker, activityOwner: owner, services: services,
                    audioPlaybackAllowed: audioPlaybackAllowed, activeDelegatedParent: { nil },
                    focusedParentRunId: board.rootRunId, focusedChildRunId: attempt.childRunId)
            } label: {
                Label("Attempt \(attempt.attempt) · \(attempt.status.teamLabel)", systemImage: "text.bubble")
            }.accessibilityHint("Inspect this attempt, tool approvals and run details")
        } else {
            Text("Attempt \(attempt.attempt) · \(attempt.status.teamLabel) · Worker unavailable")
                .foregroundStyle(.secondary)
        }
    }

    @ViewBuilder private func controls(_ task: AgentTeamTask, board: AgentTeam) -> some View {
        if ["ready", "review", "blocked", "waiting"].contains(task.state) {
            let remaining = task.attempts.count < (board.limits?.maxAttempts ?? Int.max)
            if !remaining && task.state != "review" { Text("Attempt limit reached.").font(.footnote) }
            Menu {
                if task.state == "ready", remaining {
                    Button("Assign", systemImage: "person.crop.circle.badge.plus") {
                        action = TeamAction(board: board, kind: .assign(task))
                    }
                }
                if task.state == "review", task.attempts.last?.status == "completed" {
                    Button("Accept result", systemImage: "checkmark") {
                        action = TeamAction(board: board, kind: .review(task, .accept))
                    }
                }
                if ["review", "blocked"].contains(task.state), remaining, !task.attempts.isEmpty {
                    Button("Request changes", systemImage: "arrow.uturn.backward") {
                        action = TeamAction(board: board, kind: .review(task, .revise))
                    }
                }
                if task.state != "review" && remaining {
                    Button("Edit task and dependencies", systemImage: "pencil") {
                        action = TeamAction(board: board, kind: .task(task))
                    }
                }
                if task.state != "blocked" {
                    Button("Mark blocked", systemImage: "pause.circle") {
                        action = TeamAction(board: board, kind: .review(task, .block))
                    }
                }
                Button("Abandon task", systemImage: "trash", role: .destructive) {
                    action = TeamAction(board: board, kind: .review(task, .abandon))
                }
            } label: {
                Label(task.state == "review" ? "Review result" : "Task actions", systemImage: "ellipsis.circle")
            }.accessibilityIdentifier("teams.actions.\(task.key)")
        }
    }
}

private extension String {
    var teamLabel: String {
        switch self {
        case "review": "Awaiting review"
        case "revise": "Changes requested"
        case "accept": "Accepted"
        case "block": "Blocked"
        case "abandon": "Abandoned"
        case "send": "Note sent"
        case "inbox": "Inbox checked"
        default: replacingOccurrences(of: "_", with: " ").replacingOccurrences(of: ".", with: " ").capitalized
        }
    }
}

private struct TeamStatusRow: View {
    let task: AgentTeamTask
    let board: AgentTeam

    private var status: some View {
        HStack(spacing: 4) {
            if task.state == "accepted" { Image(systemName: "checkmark").accessibilityHidden(true) }
            Text(task.state.teamLabel)
        }
        .font(.caption.weight(.medium))
        .padding(.horizontal, 8).padding(.vertical, 4)
        .background(.primary.opacity(0.06), in: RoundedRectangle(cornerRadius: 7))
    }

    var body: some View {
        let title = Text(board.taskLabel(task.key)).font(.headline)
        ViewThatFits(in: .horizontal) {
            HStack { title.fixedSize(); Spacer(); status.fixedSize() }
            VStack(alignment: .leading, spacing: 6) { title; status }
        }
    }
}

private struct TeamDetail: View {
    let label: String
    let value: String

    var body: some View {
        VStack(alignment: .leading, spacing: 5) {
            Text(label).font(.caption.weight(.medium)).foregroundStyle(.secondary)
            Text(value).textSelection(.enabled)
        }
        .accessibilityElement(children: .combine)
    }
}

private struct TeamActivitySections: View {
    let board: AgentTeam
    let events: [AgentTeamEvent]
    let context: TeamPlanSections

    var body: some View {
        Section {
            if board.notes.isEmpty {
                Text(board.limits?.messaging == true ? "No peer messages yet." : "Peer messages are off for this plan.")
            }
            ForEach(board.notes) { note in
                VStack(alignment: .leading, spacing: 6) {
                    Text("\(board.taskLabel(note.from)) → \(board.taskLabel(note.to))")
                        .font(.subheadline.weight(.semibold))
                    Text(note.text).textSelection(.enabled)
                    let status = board.deliveryStatus(note)
                    let time = SubagentActivity.timestamp(note.createdAt) ?? note.createdAt
                    let icon = deliveryIcon(note)
                    Label("\(status) · Sent \(time)", systemImage: icon)
                        .font(.caption).foregroundStyle(.secondary)
                    if let delivered = note.deliveredAt {
                        Text("Retrieved \(SubagentActivity.timestamp(delivered) ?? delivered)")
                            .font(.caption).foregroundStyle(.secondary)
                    }
                }.padding(.vertical, 4)
            }
        } header: {
            Text("Peer messages")
        } footer: {
            if !board.notes.isEmpty {
                Text("Retrieved means the worker fetched the message from its inbox. It may not have acted on it.")
            }
            if let limits = board.limits, limits.messaging {
                Text("\(board.notes.count) of \(limits.maxNotes) messages used. Only active tasks that both allow messages can exchange notes. Notes can’t grant approvals.")
            }
        }
        Section("Plan history") {
            if events.isEmpty { Text("No activity yet.") }
            ForEach(events, id: \.sequence) { event in
                let heading = [event.taskKey.map(board.taskLabel), event.kind.teamLabel, event.actor.capitalized]
                    .compactMap { $0 }.joined(separator: " · ")
                let time = SubagentActivity.timestamp(event.createdAt) ?? event.createdAt
                TeamDetail(label: heading, value: [time, event.reason].compactMap { $0 }.joined(separator: "\n"))
                if let attempt = board.attempt(for: event) { context.attemptLink(attempt, board: board) }
            }
        }
    }

    private func deliveryIcon(_ note: AgentTeamNote) -> String {
        if note.deliveredAt != nil { return "checkmark.circle" }
        return board.deliveryStatus(note) == "Pending" ? "clock" : "exclamationmark.circle"
    }
}

struct TeamAction: Identifiable {
    enum Kind {
        case task(AgentTeamTask?)
        case review(AgentTeamTask, AgentTeamDecision)
        case assign(AgentTeamTask)
    }
    let id = UUID()
    let board: AgentTeam?
    let kind: Kind

    var confirmation: String {
        switch kind {
        case .task(let task): board == nil ? "Start" : task == nil ? "Add" : "Save"
        case .assign: "Assign"
        case .review(_, .accept): "Accept"
        case .review(_, .revise): "Request"
        case .review(_, .block): "Block"
        case .review(_, .abandon): "Abandon"
        }
    }

    var confirmationRole: ButtonRole? {
        if case .review(_, .abandon) = kind { return .destructive }
        return nil
    }

    var title: String {
        switch kind {
        case .task(let task): board == nil ? "Start plan" : task == nil ? "Add task" : "Edit task"
        case .assign: "Assign task"
        case .review(_, .accept): "Accept result"
        case .review(_, .revise): "Request changes"
        case .review(_, .block): "Mark blocked"
        case .review(_, .abandon): "Abandon task"
        }
    }
}

struct TeamActionSheet: View {
    let action: TeamAction
    let clients: TeamClients
    let submit: (TeamPlanModel.Command) -> Void
    @Environment(\.dismiss) private var dismiss
    @State private var reason = ""
    @State private var findings = [TeamFindingDraft()]
    @State private var instructions = ""
    @State private var inputs: [AgentTeamInput] = []
    @State private var draft: TeamTaskDraft
    @State private var assistants: [Assistant] = []
    @State private var loading = false
    @State private var failed = false
    @State private var catalog: AgentTeamCatalog?

    init(action: TeamAction, clients: TeamClients, submit: @escaping (TeamPlanModel.Command) -> Void) {
        self.action = action
        self.clients = clients
        self.submit = submit
        if case .task(let task) = action.kind {
            _draft = State(initialValue: TeamTaskDraft(board: action.board, task: task))
        } else {
            _draft = State(initialValue: TeamTaskDraft(board: action.board))
        }
        if case .review(let task, .revise) = action.kind { _instructions = State(initialValue: task.instructions) }
    }

    private var messaging: Bool { action.board?.limits?.messaging ?? catalog?.messaging ?? false }

    var body: some View {
        NavigationStack {
            Form {
                switch action.kind {
                case .task:
                    taskFields
                case .review(let task, let decision):
                    reviewFields(task, decision: decision)
                case .assign(let task):
                    if let board = action.board { assignmentFields(task, board: board) }
                }
            }
            .gaiaReadableListContent()
            .navigationTitle(action.title).navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Cancel") { dismiss() } }
                ToolbarItem(placement: .confirmationAction) {
                    Button(action.confirmation, role: action.confirmationRole) {
                        if let change { submit(change); dismiss() }
                    }.disabled(change == nil)
                }
            }
            .task {
                guard case .task = action.kind else { return }
                if action.board == nil { catalog = try? await clients.teams.catalog() }
                if draft.canAddRole { await loadAssistants() }
            }
        }
    }

    private func loadAssistants() async {
        loading = true
        defer { loading = false }
        do {
            assistants = try await clients.assistants.getAssistants()
            failed = false
        } catch { failed = true }
    }

    @ViewBuilder private var taskFields: some View {
        if action.board == nil {
            Section("Plan") {
                TextField("Objective", text: $draft.objective, axis: .vertical)
            }
        }
        Section("Task") {
            if draft.original == nil {
                LabeledContent("Task key") {
                    TextField("Task key", text: $draft.key)
                        .autocorrectionDisabled().textInputAutocapitalization(.never).multilineTextAlignment(.trailing)
                }
                if !draft.taskKeyValid {
                    Text("Choose a unique key starting with a letter. Use up to 48 letters, numbers, hyphens or underscores.")
                        .font(.footnote)
                }
            } else {
                LabeledContent("Task key", value: draft.key)
            }
            VStack(alignment: .leading, spacing: 4) {
                Text("Instructions").font(.caption.weight(.medium)).foregroundStyle(.secondary)
                TextField("What should this worker do?", text: $draft.instructions, axis: .vertical)
            }
            VStack(alignment: .leading, spacing: 4) {
                Text("Acceptance criteria").font(.caption.weight(.medium)).foregroundStyle(.secondary)
                TextField("How will you verify the result?", text: $draft.acceptance, axis: .vertical)
            }
            if draft.instructions.utf16.count > 12_000 || draft.acceptance.utf16.count > 2_000 || draft.objective.utf16.count > 2_000 {
                Text("Use up to 12,000 characters for instructions and 2,000 each for criteria and objective.")
                    .font(.footnote)
            }
        }
        Section {
            if let board = action.board {
                Picker("Role", selection: $draft.role) {
                    Text(draft.canAddRole ? "New role" : "Choose a role").tag("")
                    ForEach(board.roles, id: \.key) { Text($0.name).tag($0.key) }
                }.pickerStyle(.menu)
            }
            if draft.role.isEmpty && draft.canAddRole {
                TextField("Role name", text: $draft.specialist.name)
                TeamAssistantPicker(selection: $draft.specialist.assistantId, assistants: assistants)
                if loading { ProgressView("Loading assistants…") }
                if failed { Button("Retry loading assistants") { Task { await loadAssistants() } } }
            }
        } header: {
            Text("Specialist")
        } footer: {
            if draft.role.isEmpty && draft.canAddRole {
                Text("A new role starts with a fresh worker. Use one for an independent review.")
            } else if action.board?.roles.first(where: { $0.key == draft.role })?.subagentId != nil {
                Text("This role reuses its existing worker and conversation.")
            }
        }
        if !draft.choices.isEmpty {
            Section {
                ForEach(draft.choices, id: \.key) { source in
                    let selected = draft.dependencies.contains(source.key)
                    Toggle(isOn: Binding(get: { draft.dependencies.contains(source.key) }, set: { enabled in
                        if enabled { draft.dependencies.insert(source.key) } else { draft.dependencies.remove(source.key) }
                    })) {
                        VStack(alignment: .leading, spacing: 4) {
                            Text("\(action.board?.taskLabel(source.key) ?? source.key) · \(source.state.teamLabel)")
                                .font(.subheadline.weight(.medium))
                            Text(source.instructions).font(.footnote).foregroundStyle(.secondary).lineLimit(2)
                        }
                    }.disabled(!selected && (draft.dependencies.count >= draft.dependencyLimit
                                             || ["abandoned", "cancelled"].contains(source.state)))
                        .accessibilityIdentifier("teams.dependency.\(source.key)")
                }
            } header: {
                Text("Depends on · \(draft.dependencies.count) selected")
            } footer: {
                if draft.dependencies.count >= draft.dependencyLimit {
                    Text("Dependency limit reached. Remove a dependency to add another.")
                } else {
                    Text("Ready after every selected result is accepted. Tasks that depend on this one are excluded.")
                }
            }
        }
        if messaging {
            Section {
                Toggle("Allow peer messages", isOn: $draft.messages)
            } footer: {
                Text("Both tasks must allow messages and be active at the same time. Check delivery in Activity.")
            }
        }
    }

    @ViewBuilder private func reviewFields(_ task: AgentTeamTask, decision: AgentTeamDecision) -> some View {
        Section(action.board?.taskLabel(task.key) ?? task.key) {
            TeamDetail(label: "Acceptance criteria", value: task.acceptance)
            if let result = task.attempts.last?.result, !result.isEmpty {
                TeamDetail(label: "Result", value: result)
            }
        }
        Section {
            VStack(alignment: .leading, spacing: 4) {
                Text(decision == .revise ? "Requested changes (required)" : "Reason (required)")
                    .font(.caption.weight(.medium)).foregroundStyle(.secondary)
                TextField(decision == .revise ? "What needs to change?" : "Explain this decision", text: $reason, axis: .vertical)
            }
            if decision == .revise {
                TeamDetail(label: "Next assignment", value: "The requested changes are appended to these instructions. Assign the task again when ready.")
                TextField("Instructions", text: $instructions, axis: .vertical)
            }
            if reason.utf16.count > 2_000 || revisedInstructions.utf16.count > 12_000 {
                Text("Use up to 2,000 characters for the reason and 12,000 for the complete assignment.").font(.footnote)
            }
        } footer: {
            if decision == .accept {
                Text("Acceptance can unlock dependent tasks. Tool approvals are separate.")
            } else if decision == .abandon {
                Text("Abandoning this task can block dependent work.")
            }
        }
        if decision == .accept {
            Section {
                ForEach($findings) { $entry in
                    TextField("Shared finding (optional)", text: $entry.text, axis: .vertical)
                    if !entry.valid {
                        Text("Include a summary up to 2,000 characters for each finding with evidence.")
                            .font(.footnote)
                    }
                    if !entry.summary.isEmpty || !entry.files.isEmpty {
                        NavigationLink {
                            TeamEvidencePicker(service: clients.media, selection: $entry.files)
                        } label: {
                            Label(entry.files.isEmpty ? "Attach evidence" : entry.files.map(\.teamFileLabel).joined(separator: ", "),
                                  systemImage: "paperclip")
                        }
                    }
                    if findings.count > 1 {
                        Button("Remove finding", role: .destructive) {
                            let id = entry.id
                            findings.removeAll { $0.id == id }
                        }
                    }
                }
                if findings.count < 4 && findings.allSatisfy({ !$0.summary.isEmpty }) {
                    Button("Add finding", systemImage: "plus") { findings.append(.init()) }
                }
            } header: {
                Text("Findings")
            } footer: {
                Text("Share up to four findings with dependent tasks. Attach up to four media files to each.")
            }
        }
    }

    private var revisedInstructions: String {
        let next = instructions.trimmingCharacters(in: .whitespacesAndNewlines)
        let changes = reason.trimmingCharacters(in: .whitespacesAndNewlines)
        return [next, changes].filter { !$0.isEmpty }.joined(separator: "\n\n")
    }

    @ViewBuilder private func assignmentFields(_ task: AgentTeamTask, board: AgentTeam) -> some View {
        Section(board.taskLabel(task.key)) {
            Text(task.instructions)
            TeamDetail(label: "Acceptance criteria", value: task.acceptance)
            if board.roles.first(where: { $0.key == task.role })?.subagentId != nil {
                Label("Reuses this role’s worker", systemImage: "person.crop.circle")
            } else {
                Label("Starts a fresh worker", systemImage: "person.crop.circle.badge.plus")
            }
        }
        let sources = board.tasks.filter { task.dependsOn.contains($0.key) && $0.state == "accepted" && $0.findings?.isEmpty == false }
        if !sources.isEmpty {
            Section {
                ForEach(sources, id: \.key) { source in
                    ForEach(source.findings ?? [], id: \.key) { finding in
                        let ref = AgentTeamInput(taskKey: source.key, revision: source.revision, findingKey: finding.key)
                        Toggle(isOn: Binding(get: {
                            inputs.contains(ref)
                        }, set: { enabled in
                            if enabled { inputs.append(ref) } else { inputs.removeAll { $0 == ref } }
                        })) {
                            TeamDetail(label: "\(board.taskLabel(source.key)) · \(finding.key)", value: finding.text)
                        }.disabled(!inputs.contains(ref) && inputs.count >= 8)
                    }
                }
            } header: {
                Text("Share findings · \(inputs.count) of 8")
            } footer: {
                Text("Only the selected findings and their evidence go to this worker.")
            }
        }
    }

    private var change: TeamPlanModel.Command? {
        switch action.kind {
        case .task:
            return draft.command(messaging: messaging)
        case .review(let task, let decision):
            let text = reason.trimmingCharacters(in: .whitespacesAndNewlines)
            let next = revisedInstructions
            guard !text.isEmpty, text.utf16.count <= 2_000, findings.allSatisfy(\.valid),
                  decision != .revise || next.utf16.count <= 12_000 else { return nil }
            let evidence = findings.filter { !$0.summary.isEmpty }.enumerated().map { index, entry in
                AgentTeamFinding(key: "finding\(index + 1)", text: entry.summary,
                                 mediaIds: entry.files.isEmpty ? nil : entry.files.map(\.id))
            }
            let last = task.attempts.last
            return .decide(task.key, AgentTeamReview(
                expectedTaskRevision: task.revision, attempt: last?.attempt, childRunId: last?.childRunId,
                decision: decision, reason: text,
                findings: evidence.isEmpty ? nil : evidence,
                instructions: decision == .revise ? next : nil))
        case .assign(let task):
            guard let role = action.board?.roles.first(where: { $0.key == task.role }) else { return nil }
            return .assign(task.key, AgentTeamAssignment(
                expectedTaskRevision: task.revision, expectedBindingRevision: role.bindingRevision ?? 1, inputs: inputs))
        }
    }
}

private extension MediaItem {
    var teamFileLabel: String { fileName ?? "\(type.rawValue.capitalized) · \(id.prefix(8))" }
}

private struct TeamFindingDraft: Identifiable {
    let id = UUID()
    var text = ""
    var files: [MediaItem] = []
    var summary: String { text.trimmingCharacters(in: .whitespacesAndNewlines) }
    var valid: Bool { summary.utf16.count <= 2_000 && (files.isEmpty || !summary.isEmpty) && files.count <= 4 }
}

private struct TeamEvidencePicker: View {
    @StateObject private var model: MediaLibraryViewModel
    @Binding private var selection: [MediaItem]
    @State private var search = ""

    init(service: MediaLibraryService, selection: Binding<[MediaItem]>) {
        _model = StateObject(wrappedValue: MediaLibraryViewModel(service: service))
        _selection = selection
    }

    var body: some View {
        List {
            Section("Selected · \(selection.count) of 4") {
                ForEach(selection) { file in
                    Button("Remove \(file.teamFileLabel)", systemImage: "minus.circle", role: .destructive) {
                        selection.removeAll { $0.id == file.id }
                    }
                }
            }
            Section("Media library") {
                ForEach(model.items) { file in
                    let selected = selection.contains { $0.id == file.id }
                    Button {
                        guard !selected, selection.count < 4 else { return }
                        selection.append(file)
                    } label: {
                        Label(file.teamFileLabel, systemImage: selected ? "checkmark.circle.fill" : "plus.circle")
                    }.disabled(selected || selection.count >= 4)
                }
                if model.isLoading { ProgressView("Loading media…") }
                else if model.errorMessage != nil {
                    Button("Try again") { Task { await model.fetchMedia(.init(search: search)) } }
                } else if model.nextCursor != nil {
                    Button("Load more") { Task { await model.loadMore() } }
                } else if model.items.isEmpty { Text("No media found.") }
            }
        }
        .gaiaReadableListContent()
        .navigationTitle("Attach evidence")
        .searchable(text: $search)
        .task(id: search) { await model.fetchMedia(.init(search: search), debounceSearch: true) }
    }
}

struct TeamRolesSection: View {
    let board: AgentTeam
    let workers: [Subagent]

    var body: some View {
        Section("Team roles") {
            ForEach(board.roles, id: \.key) { role in
                VStack(alignment: .leading, spacing: 3) {
                    Text(role.name).font(.headline)
                    let assigned = board.tasks.filter { $0.role == role.key }.map { "\($0.key) · \($0.state.teamLabel)" }
                    Text(assigned.isEmpty ? "No tasks yet" : assigned.joined(separator: "\n"))
                        .font(.subheadline).foregroundStyle(.secondary)
                    if let worker = workers.first(where: { $0.id == role.subagentId }) {
                        let name = worker.displayName == role.name ? nil : worker.displayName
                        let detail = [name, worker.model].compactMap { $0 }.joined(separator: " · ")
                        if !detail.isEmpty { Text(detail).font(.footnote).foregroundStyle(.secondary) }
                    } else if role.subagentId == nil {
                        Text("Fresh worker on assignment").font(.footnote).foregroundStyle(.secondary)
                    }
                }
            }
        }
    }
}
