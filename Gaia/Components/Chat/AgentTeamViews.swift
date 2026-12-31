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

    @State private var strategyChange: String?
    @State private var taskFilter = ""
    @State private var expandedTasks = Set<String>()
    @State private var inspectionScope: RunAccountScope?
    @State private var inspection: InspectRunSelection?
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
                TeamActivitySections(board: board, events: plan.events, context: self).id(board.rootRunId)
            } else {
                Section { overview(board) }
                    .task(id: board.rootRunId) {
                        let scope = RunAccountScope()
                        let enabled = await services.runsService.experienceReporter.discover()
                        guard !Task.isCancelled, scope.current else { return }
                        inspectionScope = enabled ? scope : nil
                    }
                    .sheet(item: $inspection) { selected in
                        RunInspector(selection: selected, client: services.runsService).presentationSizing(.page)
                    }
                if board.tasks.count > 1 || !taskFilter.isEmpty {
                    let grouped = Dictionary(grouping: board.tasks, by: \.state)
                    Picker("Tasks", selection: $taskFilter) {
                        Text("All · \(board.tasks.count)").tag("")
                        ForEach(grouped.keys.sorted(), id: \.self) { state in
                            Text("\(state.teamLabel) · \(grouped[state]?.count ?? 0)").tag(state)
                        }
                        if !taskFilter.isEmpty && grouped[taskFilter] == nil {
                            Text("\(taskFilter.teamLabel) · 0").tag(taskFilter)
                        }
                    }
                }
                let visible = board.tasks.filter { taskFilter.isEmpty || $0.state == taskFilter }
                if visible.isEmpty && !taskFilter.isEmpty {
                    ContentUnavailableView("No matching tasks", systemImage: "checkmark.circle")
                    Button("Show all tasks") { taskFilter = "" }
                }
                ForEach(visible, id: \.key) { task in
                    taskSection(task, on: board, compact: visible.count > 1)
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
        }.padding(.vertical, 4)
        if board.tasks.count > 1 {
            ForEach(["review", "blocked"], id: \.self) { state in
                let count = board.tasks.filter { $0.state == state }.count
                if count > 0 {
                    Button {
                        taskFilter = taskFilter == state ? "" : state
                    } label: {
                        HStack {
                            Label("\(count) \(state.teamLabel.lowercased())",
                                  systemImage: state == "review" ? "checklist" : "exclamationmark.triangle")
                            Spacer()
                            if taskFilter == state { Image(systemName: "checkmark") }
                        }
                    }
                    .accessibilityHint(taskFilter == state ? "Show all tasks" : "Filter the plan to this status")
                    .accessibilityAddTraits(taskFilter == state ? .isSelected : [])
                }
            }
        }
        if inspectionScope?.current == true {
            Button("Inspect run", systemImage: "chart.bar.xaxis") {
                guard inspectionScope?.current == true else { return }
                inspection = InspectRunSelection(id: board.rootRunId)
            }.accessibilityHint("Review team timing, worker usage and events")
        }
        if let strategy = board.strategy {
            strategyControls(board, strategy)
        }
        if board.tasks.count > 1 {
            NavigationLink {
                TeamDependencyMap(board: board, context: self)
            } label: {
                Label("Dependencies", systemImage: "point.3.connected.trianglepath.dotted")
            }
        }
        if board.strategy != nil || board.artifacts != nil || board.knowledge != nil {
            NavigationLink {
                TeamWorkspace(board: board, services: services, audioPlaybackAllowed: audioPlaybackAllowed)
            } label: {
                let count = Set((board.artifacts ?? []).map(\.key)).count
                let reused = board.knowledge?.count ?? 0
                VStack(alignment: .leading, spacing: 4) {
                    Label("Workspace · \(count + reused)", systemImage: "folder")
                    if reused > 0 {
                        Text("Includes \(reused) from project knowledge").font(.caption).foregroundStyle(.secondary)
                    }
                }
            }
        }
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

    @ViewBuilder private func strategyControls(_ board: AgentTeam, _ strategy: String) -> some View {
        if plan.canEdit {
            Menu {
                ForEach(TeamStrategyPicker.choices, id: \.self) { key in
                    Button(TeamStrategyPicker.title(key)) { strategyChange = key }.disabled(key == strategy)
                }
            } label: {
                LabeledContent("Execution", value: TeamStrategyPicker.title(strategy))
            }
            .confirmationDialog("Change execution strategy?", isPresented: Binding(
                get: { strategyChange != nil }, set: { if !$0 { strategyChange = nil } }
            ), titleVisibility: .visible, presenting: strategyChange) { next in
                Button("Use \(TeamStrategyPicker.title(next))") {
                    let edit = AgentTeamEdit(expectedRevision: board.revision, strategy: next)
                    Task { await plan.submit(.edit(edit), on: board, service: services.subagentsService) }
                }
            } message: { next in
                Text(TeamStrategyPicker.explanation(next) + " Ready tasks may start immediately and incur usage.")
            }
            Text(TeamStrategyPicker.explanation(strategy)).font(.footnote).foregroundStyle(.secondary)
        } else {
            LabeledContent("Execution", value: TeamStrategyPicker.title(strategy))
        }
    }

    @ViewBuilder func taskSection(_ task: AgentTeamTask, on board: AgentTeam,
                                  readOnly: Bool = false, compact: Bool = false) -> some View {
        let expanded = !compact || expandedTasks.contains(task.key)
        Section {
            if compact {
                Button {
                    if expanded { expandedTasks.remove(task.key) } else { expandedTasks.insert(task.key) }
                } label: {
                    VStack(alignment: .leading, spacing: 6) {
                        TeamStatusRow(task: task, board: board)
                        if !expanded {
                            Text(task.instructions).font(.subheadline).lineLimit(2).foregroundStyle(.secondary)
                            if !task.dependsOn.isEmpty {
                                Label(task.dependsOn.joined(separator: ", "), systemImage: "arrow.turn.down.right")
                                    .font(.caption).foregroundStyle(.secondary)
                                    .accessibilityLabel("Depends on \(task.dependsOn.joined(separator: ", "))")
                            }
                            if task.state == "ready", let blocker = board.assignmentBlocker(task) {
                                Label(blocker, systemImage: "clock").font(.caption)
                            }
                        }
                        Label(expanded ? "Hide details" : collapsedTitle(for: task),
                              systemImage: expanded ? "chevron.up" : "chevron.down")
                            .font(.subheadline).foregroundStyle(Color.accentColor)
                    }
                    .frame(maxWidth: .infinity, minHeight: 44, alignment: .leading)
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityValue(expanded ? "Expanded" : "Collapsed")
                .accessibilityIdentifier("teams.expand.\(task.key)")
            }
            if expanded { taskDetails(task, on: board, readOnly: readOnly, showTitle: !compact) }
        }
    }

    private func collapsedTitle(for task: AgentTeamTask) -> String {
        guard plan.canEdit else { return "View details" }
        if task.state == "review" { return "View result and review" }
        return ["ready", "waiting", "blocked"].contains(task.state) ? "View details and actions" : "View details"
    }

    @ViewBuilder private func taskDetails(_ task: AgentTeamTask, on board: AgentTeam,
                                          readOnly: Bool, showTitle: Bool) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            if showTitle { TeamStatusRow(task: task, board: board) }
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
        TeamRequirementsDetails(task: task)
        if let reason = task.reason, task.attempts.last?.reason != reason {
            TeamDetail(label: "Reason", value: reason)
        }
        ForEach(task.attempts, id: \.childRunId) { attempt in
            attemptRow(attempt, task: task, board: board)
        }
        ForEach(task.findings ?? [], id: \.key) { finding in
            TeamDetail(label: "Finding · \(finding.key)", value: finding.text)
            ForEach(finding.artifactVersions ?? [], id: \.key) { source in
                if let artifact = board.artifacts?.first(where: { $0.key == source.key && $0.version == source.version }) {
                    NavigationLink {
                        TeamArtifactDetails(artifact: artifact, board: board, services: services,
                                            audioPlaybackAllowed: audioPlaybackAllowed)
                    } label: {
                        Label("\(artifact.title) · v\(source.version)", systemImage: "doc.text")
                    }
                }
            }
            ForEach(Array(Set(finding.mediaIds ?? [])).sorted(), id: \.self) { id in
                NavigationLink {
                    MediaLibraryView(services: services, initialMediaId: id)
                } label: {
                    Label("View evidence · \(id.prefix(8))", systemImage: "paperclip")
                }.disabled(!audioPlaybackAllowed)
                    .accessibilityHint(audioPlaybackAllowed ? "Open in Media Library" : "Available after the call ends")
            }
        }
        if !readOnly && plan.canEdit { controls(task, board: board) }
    }

    @ViewBuilder private func attemptRow(_ attempt: AgentTeamAttempt, task: AgentTeamTask, board: AgentTeam) -> some View {
        if let model = attempt.model {
            TeamDetail(label: "Attempt \(attempt.attempt) · Model", value: model)
        }
        if let reason = attempt.fallbackReason {
            TeamDetail(label: "Attempt \(attempt.attempt) · Fallback reason", value: reason.teamLabel)
        }
        if let prerequisites = attempt.prerequisites, !prerequisites.isEmpty {
            let labels = prerequisites.map { "\($0.key) · v\($0.revision)" }
            TeamDetail(label: "Attempt \(attempt.attempt) · Approved prerequisites", value: labels.joined(separator: ", "))
        }
        if let role = attempt.role, role != task.role {
            TeamDetail(label: "Attempt \(attempt.attempt) · Original role", value: role)
        }
        if let acceptance = attempt.acceptance, acceptance != task.acceptance {
            TeamDetail(label: "Attempt \(attempt.attempt) · Original criteria", value: acceptance)
        }
        if let contract = attempt.requirements, !contract.matches(task) {
            DisclosureGroup("Attempt \(attempt.attempt) · Original requirements") {
                TeamRequirementsDetails(contract: contract)
            }
        }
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
        if attempt.resultTruncated == true {
            NavigationLink("Read full result") {
                TeamFullResult(childRunId: attempt.childRunId, runs: services.runsService)
            }
        }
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
            let remaining = board.hasAttemptsLeft(task)
            let missing = task.state == "review" ? board.unpublishedRequirements(for: task) : []
            if !remaining { Text("Attempt limit reached.").font(.footnote) }
            if !missing.isEmpty {
                let next = remaining ? "Request changes before accepting." : "Block or abandon this task."
                Label("This attempt didn’t publish \(missing.joined(separator: ", ")). \(next)",
                      systemImage: "exclamationmark.triangle").font(.footnote)
            }
            let blocker = task.state == "ready" ? board.assignmentBlocker(task) : nil
            if let blocker {
                Label(blocker, systemImage: "clock").font(.footnote).foregroundStyle(.secondary)
            }
            Menu {
                if task.state == "ready", remaining, blocker == nil {
                    Button("Assign", systemImage: "person.crop.circle.badge.plus") {
                        action = TeamAction(board: board, kind: .assign(task))
                    }
                }
                if task.state == "review", task.attempts.last?.status == "completed", missing.isEmpty {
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
        case "ack": "Message acknowledged"
        case "publish": "Artifact published"
        case "provider_timeout": "Provider timed out"
        case "provider_rate_limited": "Provider rate limit reached"
        case "provider_unavailable": "Provider unavailable"
        case "provider_model_unavailable": "Model unavailable"
        default: replacingOccurrences(of: "_", with: " ").replacingOccurrences(of: ".", with: " ").capitalized
        }
    }
}

struct TeamStatusRow: View {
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

struct TeamDetail: View {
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

private extension AgentTeamNote.Kind {
    var label: String {
        switch self {
        case .info: "Information"
        case .review: "Review request"
        case .assistance: "Assistance request"
        default: rawValue.capitalized
        }
    }

    var symbol: String {
        switch self {
        case .info: "info.circle"
        case .question: "questionmark.bubble"
        case .answer: "text.bubble"
        case .blocker: "exclamationmark.triangle"
        case .handoff: "arrow.right.circle"
        case .review: "checklist"
        case .broadcast: "megaphone"
        case .assistance: "person.2"
        }
    }
}

private struct TeamActivitySections: View {
    let board: AgentTeam
    let events: [AgentTeamEvent]
    let context: TeamPlanSections
    @State private var focus = "all"
    @State private var category: AgentTeamNote.Kind?
    @State private var search = ""

    private var visibleThreads: [[AgentTeamNote]] {
        let query = search.trimmingCharacters(in: .whitespacesAndNewlines)
        return board.noteThreads.filter { thread in
            thread.contains { note in
                if let category, note.category != category { return false }
                if !board.matchesMessage(note, query: query) { return false }
                switch focus {
                case "attention":
                    guard let type = note.category else { return false }
                    return [.assistance, .blocker, .question, .review].contains(type)
                case "pending": return note.acknowledgedAt == nil
                default: return true
                }
            }
        }
    }

    var body: some View {
        Section {
            if board.notes.isEmpty {
                Text(board.limits?.messaging == true ? "No peer messages yet." : "Peer messages are off for this plan.")
            }
            if !board.notes.isEmpty {
                HStack {
                    Image(systemName: "magnifyingglass").foregroundStyle(.secondary).accessibilityHidden(true)
                    TextField("Search messages or workers", text: $search)
                        .autocorrectionDisabled()
                        .textInputAutocapitalization(.never)
                    if !search.isEmpty {
                        Button("Clear search", systemImage: "xmark.circle.fill") { search = "" }
                            .labelStyle(.iconOnly).buttonStyle(.borderless).frame(minWidth: 44, minHeight: 44)
                    }
                }
                Picker("Threads", selection: $focus) {
                    Text("All").tag("all")
                    Text("Requests and blockers").tag("attention")
                    Text("Not acknowledged").tag("pending")
                }
                Picker("Message type", selection: $category) {
                    Text("All types").tag(AgentTeamNote.Kind?.none)
                    ForEach(AgentTeamNote.Kind.allCases, id: \.self) { kind in
                        Label(kind.label, systemImage: kind.symbol).tag(Optional(kind))
                    }
                }
                if visibleThreads.isEmpty {
                    Button("No matches. Show all threads") { focus = "all"; category = nil; search = "" }
                }
            }
            if focus != "all" || category != nil || !search.isEmpty {
                Text("Matching threads include related replies.").font(.footnote).foregroundStyle(.secondary)
            }
            ForEach(visibleThreads, id: \.first?.id) { thread in
                ForEach(thread) { note in
                    TeamMessageRow(board: board, note: note)
                        .padding(.leading, note.replyTo != nil ? 16 : 0)
                }
            }
        } header: {
            Text("Peer messages")
        } footer: {
            if !board.notes.isEmpty {
                Text("Retrieved means the worker fetched the note. Acknowledgment confirms receipt, not completion.")
            }
            if let limits = board.limits, limits.messaging {
                Text("\(board.notes.count) of \(limits.maxNotes) deliveries used. Broadcasts count once per recipient. Both tasks must be active and allow messages. Notes can’t grant approvals.")
            }
        }
        activity
    }

    private var activity: some View {
        Section("Plan history") {
            if events.isEmpty { Text("No activity yet.") }
            ForEach(events, id: \.sequence) { event in
                let source = event.taskKey.map { board.assignmentLabel(taskKey: $0, childRunId: event.childRunId) }
                let heading = [source, event.kind.teamLabel, event.actor.capitalized]
                    .compactMap { $0 }.joined(separator: " · ")
                let time = SubagentActivity.timestamp(event.createdAt) ?? event.createdAt
                TeamDetail(label: heading, value: [time, event.reason].compactMap { $0 }.joined(separator: "\n"))
                if let attempt = board.attempt(for: event) { context.attemptLink(attempt, board: board) }
            }
        }
    }
}

private struct TeamMessageRow: View {
    let board: AgentTeam
    let note: AgentTeamNote
    @State private var expanded = false

    private var deliveryIcon: String {
        if note.acknowledgedAt != nil { return "checkmark.circle.fill" }
        if note.deliveredAt != nil { return "checkmark.circle" }
        return board.deliveryStatus(note) == "Pending" ? "clock" : "exclamationmark.circle"
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack {
                if note.replyTo != nil { Image(systemName: "arrowshape.turn.up.left").accessibilityLabel("Reply") }
                Label(note.category?.label ?? note.kind ?? "Message",
                      systemImage: note.category?.symbol ?? "bubble.left")
            }.font(.caption.weight(.medium)).foregroundStyle(.secondary)
            Text("From \(board.assignmentLabel(taskKey: note.from, childRunId: note.senderRunId))")
                .font(.subheadline.weight(.semibold))
            Text("To \(board.assignmentLabel(taskKey: note.to, childRunId: note.recipientRunId))")
                .font(.subheadline)
            let long = note.text.count > 320
            Text(note.text).lineLimit(long && !expanded ? 5 : nil).textSelection(.enabled)
            if long {
                Button(expanded ? "Show less" : "Read full message") { expanded.toggle() }
                    .buttonStyle(.borderless).font(.subheadline)
            }
            let time = SubagentActivity.timestamp(note.createdAt) ?? note.createdAt
            Label("\(board.deliveryStatus(note)) · Sent \(time)", systemImage: deliveryIcon)
                .font(.caption).foregroundStyle(.secondary)
            if let delivered = note.deliveredAt {
                Text("Retrieved \(SubagentActivity.timestamp(delivered) ?? delivered)")
                    .font(.caption).foregroundStyle(.secondary)
            }
            if let confirmed = note.acknowledgedAt {
                Text("Acknowledged \(SubagentActivity.timestamp(confirmed) ?? confirmed)")
                    .font(.caption).foregroundStyle(.secondary)
            }
        }.padding(.vertical, 4)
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
        case .task(let task):
            if board == nil {
                "Start"
            } else if task == nil { "Add" } else { "Save" }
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
        case .task(let task):
            if board == nil {
                "Start plan"
            } else if task == nil { "Add task" } else { "Edit task" }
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
        if case .review(let task, .accept) = action.kind, let required = task.requiredFindings, !required.isEmpty {
            _findings = State(initialValue: required.map { TeamFindingDraft(requiredKey: $0) })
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
                if action.board == nil {
                    catalog = try? await clients.teams.catalog()
                    if (catalog?.coordinationVersion ?? 0) >= 1 { draft.strategy = "lead" }
                }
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
                if draft.strategy != nil {
                    TeamStrategyPicker(strategy: Binding(get: { draft.strategy ?? "lead" }, set: { draft.strategy = $0 }))
                }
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
        if draft.strategy != nil || action.board?.strategy != nil {
            TeamRequirementsSection(requirements: $draft.requirements,
                                    maxAttempts: action.board?.limits?.maxAttempts ?? catalog?.limits?.maxAttempts ?? 3,
                                    supportsSharedResources: (action.board?.coordinationVersion ?? catalog?.coordinationVersion ?? 0) >= 2,
                                    lockedLimit: draft.original?.attempts.isEmpty == false, reviewIssue: draft.reviewIssue)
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
            TeamRequirementsDetails(task: task)
            if let result = task.attempts.last?.result, !result.isEmpty {
                TeamDetail(label: "Result", value: result)
            }
            if let last = task.attempts.last, last.resultTruncated == true, let runs = clients.runs {
                NavigationLink("Read full result") { TeamFullResult(childRunId: last.childRunId, runs: runs) }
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
                    if let key = entry.requiredKey {
                        Text(key).font(.subheadline.weight(.medium))
                    }
                    TextField(entry.requiredKey == nil ? "Shared finding (optional)" : "Required finding",
                              text: $entry.text, axis: .vertical)
                    if let board = action.board {
                        TeamArtifactSelection(board: board, task: task, selection: $entry.artifacts)
                    }
                    NavigationLink {
                        TeamEvidencePicker(service: clients.media, selection: $entry.files)
                    } label: {
                        Label(entry.files.isEmpty ? "Attach media" : entry.files.map(\.teamFileLabel).joined(separator: ", "),
                              systemImage: "paperclip")
                    }
                    if !entry.valid {
                        Text(entry.summary.isEmpty ? "Add a summary for this finding." : "Use up to 2,000 characters for this finding.")
                            .font(.footnote).foregroundStyle(.secondary)
                    }
                    if findings.count > 1 && entry.requiredKey == nil {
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
                if !missingArtifacts(task).isEmpty {
                    Text("Attach \(missingArtifacts(task).joined(separator: ", ")) to a finding before accepting.")
                }
                Text("Share up to four findings. Each may include four media files and four published artifacts.")
            }
        }
    }

    private func missingArtifacts(_ task: AgentTeamTask) -> [String] {
        let attached = Set(findings.flatMap(\.artifacts))
        return (task.requiredArtifacts ?? []).filter { !attached.contains($0) }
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
            TeamRequirementsDetails(task: task)
            let role = board.roles.first(where: { $0.key == task.role })
            if let role, let policy = board.fallbackSummary(role) {
                TeamDetail(label: "Role policy", value: policy)
            }
            if let previous = board.knowledge, !previous.isEmpty {
                Label("This team reuses project knowledge. Check earlier findings in Workspace.", systemImage: "books.vertical")
                    .font(.footnote).foregroundStyle(.secondary)
            }
            if role?.subagentId != nil {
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
                Text("Select which findings and linked evidence to share from these prerequisites.")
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
            if decision == .accept, !missingArtifacts(task).isEmpty { return nil }
            let evidence = findings.filter { !$0.summary.isEmpty }.map { entry in
                AgentTeamFinding(key: entry.requiredKey ?? entry.generatedKey, text: entry.summary,
                                 mediaIds: entry.files.isEmpty ? nil : entry.files.map(\.id),
                                 artifactKeys: entry.artifacts.isEmpty ? nil : entry.artifacts.sorted())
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
    var requiredKey: String?
    var generatedKey: String { "finding_" + id.uuidString }
    var artifacts: Set<String> = []
    var text = ""
    var files: [MediaItem] = []
    var summary: String { text.trimmingCharacters(in: .whitespacesAndNewlines) }
    var valid: Bool {
        summary.utf16.count <= 2_000 && files.count <= 4 && artifacts.count <= 4
            && (!summary.isEmpty || (files.isEmpty && artifacts.isEmpty && requiredKey == nil))
    }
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
                    if let policy = board.fallbackSummary(role) {
                        Text(policy)
                            .font(.footnote).foregroundStyle(.secondary)
                    }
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
