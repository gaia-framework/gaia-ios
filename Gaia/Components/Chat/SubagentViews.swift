import GaiaSDK
import SwiftUI

/// Compact progress text uses native inline formatting without interactive nested links.
enum SubagentPreview {
    static func formatted(_ text: String) -> AttributedString {
        var value =
            (try? AttributedString(
                markdown: text,
                options: .init(interpretedSyntax: .inlineOnlyPreservingWhitespace)))
            ?? AttributedString(text)
        for run in Array(value.runs) where run.link != nil { value[run.range].link = nil }
        return value
    }
}

struct SubagentActivityLink: View {
    @ObservedObject var activity: SubagentActivityModel
    let parentRunId: String
    let open: () -> Void
    var isListRow = false

    private var workers: [Subagent] {
        guard let parent = activity.activities.first(where: { $0.id == parentRunId })?.parent else {
            return []
        }
        return SubagentInspectionSelection(conversationId: parent.conversationId, parentRunId: parentRunId)
            .workers(in: activity.activities)
    }

    private var status: String? {
        let statuses = workers.map { activity.statusLabel(for: $0) }
        return ["Needs approval", "Needs attention", "Paused for recovery", "Paused for budget", "Confirming decision", "Stopping", "Closing", "Working", "Queued", "Waiting"]
            .first { statuses.contains($0) }
    }

    var body: some View {
        let group = activity.activities.first { $0.id == parentRunId }
        let team = group?.team
        let teamMode = group?.teamMode == true
        let title = teamMode ? "Agent Team" : "Subagents"
        let state = status ?? team?.status.capitalized ?? (teamMode ? "Planning" : nil)
        if !workers.isEmpty || team != nil || (teamMode && group?.parent.status == .running) {
            Button(action: open) {
                HStack(spacing: 10) {
                    Image(systemName: "person.2")
                        .foregroundStyle(.secondary)
                    VStack(alignment: .leading, spacing: 4) {
                        HStack(spacing: 8) {
                            Text(title)
                                .fontWeight(.medium)
                            Text(workers.count, format: .number)
                                .font(.caption.weight(.medium))
                                .monospacedDigit()
                                .padding(.horizontal, 6)
                                .padding(.vertical, 2)
                                .background(.primary.opacity(0.06), in: RoundedRectangle(cornerRadius: 5))
                        }
                        if let objective = team?.objective {
                            Text(objective).font(.caption).lineLimit(2)
                        }
                        if let state {
                            Text(state)
                                .font(.caption)
                                .foregroundStyle(.secondary)
                        }
                    }
                    .fixedSize(horizontal: false, vertical: true)
                    if isListRow { Spacer(minLength: 12) }
                    Image(systemName: "chevron.right")
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(.secondary)
                }
                .font(.subheadline)
                .foregroundStyle(.primary)
                .padding(.horizontal, isListRow ? 0 : 12)
                .padding(.vertical, 10)
                .frame(maxWidth: isListRow ? .infinity : nil, minHeight: 44, alignment: .leading)
                .background(isListRow ? Color.clear : Color(uiColor: .secondarySystemBackground),
                            in: RoundedRectangle(cornerRadius: 12))
                .overlay {
                    RoundedRectangle(cornerRadius: 12)
                        .strokeBorder(.primary.opacity(isListRow ? 0 : 0.08), lineWidth: 0.5)
                }
                .contentShape(RoundedRectangle(cornerRadius: 12))
            }
            .buttonStyle(.plain)
            .accessibilityLabel([title, "\(workers.count) workers", team?.objective, state].compactMap { $0 }.joined(separator: ", "))
            .accessibilityHint(teamMode ? "View plan, agents and activity" : "View workers, activity and results for this task")
            .accessibilityIdentifier("subagents.open.\(parentRunId)")
        }
    }
}

struct SubagentOverviewView: View {
    @ObservedObject var activity: SubagentActivityModel
    let selection: SubagentInspectionSelection
    let services: ServiceBundle
    var audioPlaybackAllowed = true
    var ownsDiscovery = true
    var activeRunId: String? = nil
    var activeDelegatedParent: (() -> String?)? = nil
    var parentTaskTitle: (RunDTO) -> String? = { _ in nil }

    private var workers: [Subagent] {
        guard let selected else { return selection.overviewWorkers(in: activity.activities) }
        return SubagentInspectionSelection(conversationId: selection.conversationId, parentRunId: selected.id)
            .workers(in: activity.activities)
    }

    private var discoveryScope: SubagentDiscoveryScope {
        let active = activity.activities.first {
            $0.parent.conversationId == selection.conversationId
                && ([.queued, .running].contains($0.parent.status)
                    || SubagentActivitySummary(activities: [$0], status: activity.statusLabel).activeCount > 0)
        }
        return SubagentDiscoveryScope(
            conversationId: selection.conversationId, activeRunId: active?.id ?? activeRunId)
    }

    @State private var selectedTeam: String?
    @State private var teamTab = "Plan"
    @State private var teamAction: TeamAction?
    @StateObject private var plan = TeamPlanModel()
    private var eligible: [SubagentActivity] {
        activity.activities.filter { $0.parent.conversationId == selection.conversationId && $0.teamMode }
    }
    private var selected: SubagentActivity? {
        if let root = selectedTeam ?? selection.parentRunId { return eligible.first { $0.id == root } }
        return eligible.first
    }
    private var showWorkers: Bool { selected == nil || teamTab == "Agents" }
    @State private var isRetrying = false
    @State private var appliedFocus: String?
    @AccessibilityFocusState private var focusedWorkerId: String?

    var body: some View {
        ScrollViewReader { proxy in
            List {
                if !eligible.isEmpty {
                    Section {
                        if eligible.count > 1 || selected == nil || workers.count < selection.overviewWorkers(in: activity.activities).count {
                            Picker("Plan", selection: Binding(
                                get: { selected?.id ?? "" }, set: { selectedTeam = $0; teamTab = "Plan" })) {
                                Text("All conversation workers").tag("")
                                ForEach(eligible) { group in
                                    Text(group.team?.objective ?? group.heading(parentTitle: parentTaskTitle(group.parent))).tag(group.id)
                                }
                            }
                        }
                        if selected != nil { TeamViewPicker(selection: $teamTab) }
                    }
                }
                if let selected, !showWorkers {
                    TeamPlanSections(plan: plan, group: selected, tab: teamTab, owner: activity,
                                     services: services, audioPlaybackAllowed: audioPlaybackAllowed,
                                     showActivity: { teamTab = "Activity" }, action: $teamAction)
                        .id(selected.id)
                }
                if showWorkers, let selected, let board = plan.board, board.rootRunId == selected.id {
                    TeamRolesSection(board: board, workers: workers)
                }
                if showWorkers && workers.isEmpty {
                    if activity.error == nil {
                        if !activity.loadedConversationIDs.contains(selection.conversationId) {
                            ProgressView("Loading subagents…")
                                .frame(maxWidth: .infinity, minHeight: 120)
                                .listRowBackground(Color.clear)
                        } else {
                            ContentUnavailableView(
                                selected == nil ? "No subagents yet" : "No agents assigned", systemImage: "person.2",
                                description: Text(
                                    selected == nil ? "Workers delegated in this conversation appear here. Each worker keeps its assignment history."
                                        : "Assign a ready task from Plan to start a worker."))
                                .listRowBackground(Color.clear)
                        }
                    }
                }
                ForEach(showWorkers ? workers : []) { worker in
                    Section {
                        NavigationLink {
                            SubagentWorkerView(
                                worker: worker, activityOwner: activity, services: services,
                                audioPlaybackAllowed: audioPlaybackAllowed,
                                activeDelegatedParent: activeDelegatedParent,
                                parentTaskTitle: parentTaskTitle,
                                focusedParentRunId: selected?.id ?? selection.focusedParent(for: worker, in: activity.activities))
                        } label: {
                            SubagentSummaryRow(
                                worker: worker, status: activity.statusLabel(for: worker), showsAssignment: true,
                                showsRetention: selected == nil)
                        }.id(worker.id)
                            .accessibilityFocused($focusedWorkerId, equals: worker.id)
                            .accessibilityIdentifier("subagents.worker.\(worker.id)")
                    }
                }
                if let error = activity.error {
                    Section {
                        VStack(alignment: .leading, spacing: 12) {
                            Label("Couldn’t refresh subagents", systemImage: "exclamationmark.circle")
                                .font(.headline)
                            Text(error)
                                .font(.subheadline)
                                .foregroundStyle(.secondary)
                            Button("Try again") {
                                Task {
                                    isRetrying = true
                                    defer { isRetrying = false }
                                    await refresh()
                                }
                            }
                            .disabled(isRetrying)
                        }
                        .padding(.vertical, 6)
                    }
                }
            }
            // Present from the list so a task below the fold can outlive a recycled header row.
            .sheet(item: $teamAction) { action in
                if let root = selected?.id {
                    TeamActionSheet(action: action, clients: TeamClients(services: services)) { change in
                        Task {
                            if let snapshot = action.board {
                                await plan.submit(change, on: snapshot, service: services.subagentsService)
                            } else if case .plan(let draft) = change {
                                await plan.create(draft, root: root, service: services.subagentsService)
                            }
                        }
                    }
                }
            }
            .onChange(of: selected?.id, initial: true) { _, id in
                teamAction = nil
                // Keep the plan being read when another run is added to the conversation.
                if selectedTeam == nil, selection.parentRunId == nil { selectedTeam = id }
            }
            .onChange(of: plan.notice) { _, notice in
                if notice != nil && !showWorkers { proxy.scrollTo("team.notice", anchor: .top) }
            }
            .task(id: [selected?.id, selected?.team?.status]) {
                guard let selected else { return }
                await plan.observe(root: selected.id, service: services.subagentsService, hasPlan: selected.team != nil)
            }
            .gaiaReadableListContent()
            .listStyle(.insetGrouped)
            .listSectionSpacing(16)
            .refreshable { await refresh() }
            .onChange(of: [selection.parentRunId, selection.workers(in: activity.activities).first?.id], initial: true) { _, _ in
                guard showWorkers, let parent = selection.parentRunId, appliedFocus != parent,
                    let worker = selection.workers(in: activity.activities).first else { return }
                appliedFocus = parent
                proxy.scrollTo(worker.id, anchor: .top)
                focusedWorkerId = worker.id
            }
            .tint(selected == nil ? .primary : Color.accentColor)
            .navigationTitle(selected == nil ? "Subagents" : "Agent Team").navigationBarTitleDisplayMode(.inline)
            .task(id: discoveryScope) {
                if ownsDiscovery {
                    await activity.observe(scope: discoveryScope, parentRunId: selection.parentRunId)
                }
            }
        }
    }

    private func refresh() async {
        if selected?.team != nil { await plan.refresh(service: services.subagentsService) }
        await activity.refresh(
            conversationId: selection.conversationId,
            includingParentRunId: selection.parentRunId)
    }
}
