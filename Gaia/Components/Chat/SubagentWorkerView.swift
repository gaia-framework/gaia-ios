import GaiaSDK
import SwiftUI

struct SubagentWorkerView: View {
    @StateObject private var model: SubagentWorkerModel
    @ObservedObject private var activityOwner: SubagentActivityModel
    let services: ServiceBundle
    let audioPlaybackAllowed: Bool
    let parentTaskTitle: (RunDTO) -> String?
    let focusedParentRunId: String?
    let focusedChildRunId: String?

    init(
        worker: Subagent, activityOwner: SubagentActivityModel, services: ServiceBundle,
        audioPlaybackAllowed: Bool = true, activeDelegatedParent: (() -> String?)? = nil,
        parentTaskTitle: @escaping (RunDTO) -> String? = { _ in nil }, focusedParentRunId: String? = nil,
        focusedChildRunId: String? = nil
    ) {
        _model = StateObject(
            wrappedValue: SubagentWorkerModel(
                worker: worker, service: services.subagentsService, runs: services.runsService,
                activeParentRunId: { [weak activityOwner] in
                    if let activeDelegatedParent {
                        let id = activeDelegatedParent()
                        if activityOwner?.activities.contains(where: { $0.id == id && $0.teamMode }) == true { return nil }
                        return id
                    }
                    return activityOwner?.activities.first {
                        (worker.parentConversationId == nil
                            || $0.parent.conversationId == worker.parentConversationId)
                            && !$0.teamMode && $0.parent.subagentId == nil && [.queued, .running].contains($0.parent.status)
                    }?.id
                },
                inspectionUpdated: { [weak activityOwner] worker, recovery, receipt in
                    activityOwner?.updateInspection(worker: worker, recovery: recovery, receipt: receipt)
                }))
        _activityOwner = ObservedObject(wrappedValue: activityOwner)
        self.services = services
        self.audioPlaybackAllowed = audioPlaybackAllowed
        self.parentTaskTitle = parentTaskTitle
        self.focusedParentRunId = focusedParentRunId
        self.focusedChildRunId = focusedChildRunId
    }

    var body: some View {
        SubagentWorkerContent(
            model: model, activityOwner: activityOwner, services: services,
            audioPlaybackAllowed: audioPlaybackAllowed, parentTaskTitle: parentTaskTitle, focusedParentRunId: focusedParentRunId,
            focusedChildRunId: focusedChildRunId)
    }
}

/// Observe approvals from the retained StateObject, including after the parent refreshes.
/// Constructing a second observer alongside StateObject's initial value can bind it to a
/// discarded model when SwiftUI recreates the navigation destination.
private struct SubagentWorkerContent: View {
    @ObservedObject var model: SubagentWorkerModel
    @ObservedObject var activityOwner: SubagentActivityModel
    @ObservedObject private var approvals: VoiceTaskReview
    @StateObject private var reader: ChatViewModel
    @EnvironmentObject private var settings: SettingsManager
    @Environment(\.dynamicTypeSize) private var typeSize
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var showVoiceSelection = false
    @State private var inspectionScope: RunAccountScope?
    @State private var inspection: InspectRunSelection?
    @State private var showCloseConfirmation = false
    @State private var showFollowUp = false
    @State private var selectedAssignmentId: String?
    @State private var entryFocusHandled = false
    @State private var focusMessageId: String?
    @State private var focusRequestID = UUID()
    @State private var highlightedInstructionId: String?
    let services: ServiceBundle
    let audioPlaybackAllowed: Bool
    let parentTaskTitle: (RunDTO) -> String?
    let focusedParentRunId: String?
    let focusedChildRunId: String?

    private var page: String { activityOwner.page(workerId: model.worker.id) }

    init(
        model: SubagentWorkerModel, activityOwner: SubagentActivityModel,
        services: ServiceBundle, audioPlaybackAllowed: Bool,
        parentTaskTitle: @escaping (RunDTO) -> String?, focusedParentRunId: String?, focusedChildRunId: String?
    ) {
        self.model = model
        self.activityOwner = activityOwner
        _approvals = ObservedObject(wrappedValue: model.approvals)
        _reader = StateObject(
            wrappedValue: ChatViewModel(services: services, id: model.worker.conversationId))
        self.services = services
        self.audioPlaybackAllowed = audioPlaybackAllowed
        self.parentTaskTitle = parentTaskTitle
        self.focusedParentRunId = focusedParentRunId
        self.focusedChildRunId = focusedChildRunId
        _selectedAssignmentId = State(initialValue: focusedChildRunId)
    }

    private var showingCurrent: Bool {
        selectedAssignmentId == nil || selectedAssignmentId == model.worker.currentRunId
    }

    private var approvalItem: VoiceTaskReviewItem? {
        approvals.items.first { $0.id == model.worker.currentRunId && !$0.terminal }
    }

    var body: some View {
        ScrollViewReader { scroll in
            List {
                switch page {
                case "Chat":
                    if showingCurrent { activity }
                    transcript
                case "Context": context
                case "Runs": history
                default: transcript
                }
                if let error = model.error ?? approvals.error {
                    Section {
                        Label("Couldn’t update subagent", systemImage: "exclamationmark.circle")
                            .font(.headline)
                        Text(error).font(.subheadline).foregroundStyle(.secondary)
                        Button("Refresh current state") { Task { await model.refresh() } }.disabled(model.busy)
                    }
                }
            }
            .id(page)
            .listStyle(.insetGrouped)
            .listSectionSpacing(16)
            .scrollContentBackground(page == "Chat" ? .hidden : .visible)
            .background(Color(uiColor: page == "Chat" ? .systemBackground : .systemGroupedBackground))
            .scrollDismissesKeyboard(.interactively)
            .task(id: focusRequestID) {
                guard page == "Chat", let id = focusMessageId else { return }
                await Task.yield()
                guard !Task.isCancelled else { return }
                scroll.scrollTo(id, anchor: .top)
                if highlightedInstructionId == id {
                    do { try await Task.sleep(for: .seconds(2)) } catch { return }
                    guard !Task.isCancelled else { return }
                    withAnimation(reduceMotion ? nil : .easeOut(duration: 0.45)) {
                        highlightedInstructionId = nil
                    }
                }
                focusMessageId = nil
            }
            .safeAreaInset(edge: .bottom, spacing: 0) {
                if model.worker.state == "open" && page == "Chat" && showingCurrent { actionBar }
            }
            .safeAreaInset(edge: .top, spacing: 0) {
                VStack(spacing: 10) {
                    if typeSize.isAccessibilitySize {
                        pagePicker.pickerStyle(.menu)
                    } else {
                        pagePicker.pickerStyle(.segmented)
                    }
                    if page == "Chat" && selectedAssignmentId != nil {
                        Button("← Back to all activity") { returnToAllActivity() }
                            .frame(minHeight: 44)
                    }
                    HStack {
                        Button {
                            activityOwner.selectPage("Context", workerId: model.worker.id)
                        } label: {
                            SubagentStatusLabel(status: page == "Chat" ? activityStatusLabel : model.statusLabel)
                                .frame(minHeight: 44)
                        }
                        .accessibilityHint("View worker details")
                        .accessibilityIdentifier("subagents.worker.status")
                        .accessibilityLabel(page == "Chat" && selectedAssignmentId != nil ? "Assignment status" : "Worker status")
                        .accessibilityValue(page == "Chat" ? activityStatusLabel : model.statusLabel)
                        Spacer()
                        if page == "Chat" {
                            Button {
                                if let id = visibleMessages.last?.id {
                                    withAnimation(reduceMotion ? nil : .default) {
                                        scroll.scrollTo(id, anchor: .bottom)
                                    }
                                }
                            } label: {
                                if typeSize.isAccessibilitySize {
                                    Image(systemName: "arrow.down")
                                        .frame(minWidth: 44, minHeight: 44)
                                } else {
                                    Label("Latest message", systemImage: "arrow.down")
                                }
                            }
                            .accessibilityLabel("Latest message")
                            .font(.subheadline)
                            .frame(minHeight: 44)
                            .disabled(visibleMessages.isEmpty)
                        }
                    }
                }
                .padding(.horizontal, 20)
                .padding(.vertical, 12)
                .frame(maxWidth: .infinity)
                .background(Color(uiColor: page == "Chat" ? .systemBackground : .systemGroupedBackground))
            }
        }
        .tint(.primary)
        .alert("Close this subagent?", isPresented: $showCloseConfirmation) {
            Button("Close subagent", role: .destructive) { Task { await model.close() } }
            Button(dismissing: "Cancel", role: .cancel)
        } message: {
            Text("This subagent will no longer accept new work. Its history will remain available.")
        }
        .navigationTitle(model.worker.displayName)
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            if let id = selectedAssignmentId, page == "Chat", inspectionScope?.current == true,
               model.runs.contains(where: { $0.id == id }) {
                ToolbarItem(placement: .topBarTrailing) {
                    Button("Inspect run", systemImage: "chart.bar.xaxis") {
                        guard inspectionScope?.current == true else { return }
                        inspection = InspectRunSelection(id: id)
                    }
                }
            }
            ToolbarItem(placement: .topBarTrailing) {
                Button("Refresh", systemImage: "arrow.clockwise") { Task { await model.refresh() } }
            }
        }
        .sheet(item: $inspection) { selected in
            RunInspector(selection: selected, client: services.runsService).presentationSizing(.page)
        }
        .task(id: selectedAssignmentId) {
            guard selectedAssignmentId != nil else { return }
            let scope = RunAccountScope()
            let enabled = await services.runsService.experienceReporter.discover()
            guard !Task.isCancelled, scope.current else { return }
            inspectionScope = enabled ? scope : nil
        }
        .task {
            if focusedChildRunId != nil && !entryFocusHandled { activityOwner.selectPage("Chat", workerId: model.worker.id) }
            while !Task.isCancelled {
                await model.refresh()
                if !entryFocusHandled {
                    if let parent = focusedParentRunId {
                        if let run = model.runs.first(where: {
                            $0.parentRunId == parent && (focusedChildRunId == nil || $0.id == focusedChildRunId)
                        }) {
                            entryFocusHandled = true
                            activityOwner.selectPage("Chat", workerId: model.worker.id)
                            focusInstruction(instructionMessage(for: run)?.id)
                        }
                    } else { entryFocusHandled = true }
                }
                do { try await Task.sleep(nanoseconds: 3_000_000_000) } catch { return }
            }
        }
        .onDisappear {
            model.stopObserving()
            reader.stopReadAloud()
        }
        .sheet(isPresented: $showFollowUp) {
            SubagentFollowUpSheet(model: model) {
                activityOwner.selectPage("Chat", workerId: model.worker.id)
            }
        }
        .sheet(isPresented: $showVoiceSelection) {
            NavigationStack {
                VoiceSelectionView(showingVoiceSelection: $showVoiceSelection, services: services)
            }
        }
    }

    private var actionBar: some View {
        HStack(spacing: 12) {
            if model.pendingOperation == nil && (focusedChildRunId != nil || activityOwner.activities.contains {
                $0.id == focusedParentRunId && $0.teamMode
            }) {
                Text("Use Add task in Plan for follow-up work.")
                    .font(.footnote).foregroundStyle(.secondary)
                    .frame(maxWidth: .infinity, alignment: .leading)
            } else {
                followUpButton
            }
            workerMenu
        }
        .padding(.horizontal, 20)
        .padding(.vertical, 8)
        .background(.bar)
    }

    private var followUpButton: some View {
        Button {
            showFollowUp = true
        } label: {
            Group {
                if typeSize.isAccessibilitySize {
                    Text(model.pendingOperation == nil ? "Follow up" : "Recover instruction")
                } else {
                    Label(model.pendingOperation == nil ? "Follow up" : "Recover instruction", systemImage: "square.and.pencil")
                }
            }
            .frame(maxWidth: .infinity, minHeight: 44)
        }
        .buttonStyle(.bordered)
        .accessibilityIdentifier("subagents.followup.open")
    }

    private var workerMenu: some View {
        Menu {
            Button("Stop current work", systemImage: "stop", role: .destructive) {
                Task { await model.stop() }
            }
            .disabled(!model.canStop)
            .accessibilityIdentifier("subagents.stop")
            Button("Close subagent", systemImage: "xmark.circle", role: .destructive) {
                showCloseConfirmation = true
            }
            .disabled(!model.canClose)
            .accessibilityIdentifier("subagents.close")
        } label: {
            Image(systemName: "ellipsis")
                .frame(minWidth: 44, minHeight: 44)
        }
        .buttonStyle(.bordered)
        .accessibilityLabel("Worker actions")
    }

    private var pagePicker: some View {
        Picker(
            "Details",
            selection: Binding(
                get: { page }, set: { value in
                    if value == "Chat" { returnToAllActivity() }
                    else { activityOwner.selectPage(value, workerId: model.worker.id) }
                })
        ) {
            Text("All activity").tag("Chat")
            Text("Details").tag("Context")
            Text("Assignments").tag("Runs")
        }
        .accessibilityIdentifier("subagents.pages")
    }

    private var artifacts: [MessageContentItem] {
        var seen = Set<String>()
        return model.messages.flatMap(\.content).filter { item in
            guard let id = item.mediaId,
                ["image", "audio", "video", "document", "file"].contains(item.type)
            else { return false }
            return seen.insert(id).inserted
        }
    }

    @ViewBuilder private var activity: some View {
        if let item = approvalItem, let approval = item.approvalForReview {
            Section("Child approval") {
                ToolApprovalCard(
                    approval: approval, decisionInFlight: item.decision,
                    onApprove: {
                        Task {
                            await approvals.decide(
                                runId: item.id, approvalId: approval.approvalRequestId, decision: .approving)
                            await model.refresh()
                        }
                    },
                    onReject: {
                        Task {
                            await approvals.decide(
                                runId: item.id, approvalId: approval.approvalRequestId, decision: .rejecting)
                            await model.refresh()
                        }
                    })
                if let error = item.error { Text(error).foregroundStyle(.red) }
            }
        }
    }

    private var transcript: some View {
        let messages = visibleMessages
        let anchors = RunStatusAnchors(messages: messages, runs: visibleRuns) { message in
            ChatContentVisibility.isVisible(message, intermediate: settings.showIntermediateMessages,
                reasoning: settings.showReasoningText, tools: settings.showToolInvocations)
        }
        return Section(selectedAssignmentId == nil ? "Activity" : "Assignment activity") {
            if messages.isEmpty {
                switch model.activityLoadState {
                case .loading:
                    ProgressView("Loading activity…")
                        .frame(maxWidth: .infinity, minHeight: 80)
                        .accessibilityIdentifier("subagents.activity.loading")
                case .loaded:
                    Text(selectedAssignmentId == nil
                         ? "Messages will appear here when the subagent starts working."
                         : "No messages are available for this assignment.")
                        .foregroundStyle(.secondary)
                        .accessibilityIdentifier("subagents.activity.empty")
                case .failed:
                    // The existing error section provides the failure and retry action.
                    EmptyView()
                }
            }
            ForEach(messages) { message in
                // Keep the status and message in one self-sizing row with a single scroll anchor.
                VStack(alignment: .leading, spacing: 8) {
                    if settings.showRunStatusAndDuration, let run = anchors.rows[message.id] {
                        RunStatusRow(run: run)
                    }
                    ChatRow(
                        message: message, voiceName: settings.selectedVoice,
                        platform: settings.selectedVoicePlatform,
                        readAloudAction: { text, voice, provider in
                            if voice == "Voice 1" || provider == "All" {
                                showVoiceSelection = true
                            } else {
                                reader.fetchSpeech(
                                    for: text, voiceName: voice, platform: provider, messageId: message.id)
                            }
                        }, approvalDecisionInFlight: nil, approveAction: nil, rejectAction: nil,
                        realtimeToolApprovalDecisionAction: nil, imageService: services.mediaLibraryService,
                        audioPlaybackAllowed: audioPlaybackAllowed,
                        readAloudIsPlaying: reader.readAloudMessageId == message.id && reader.isPlayingAudio,
                        readAloudIsPreparing: reader.readAloudMessageId == message.id
                            && reader.isPreparingReadAloud,
                        stopReadAloud: reader.stopReadAloud, chooseReadAloudVoice: { showVoiceSelection = true },
                        collapseVoiceTaskResult: false, highlightInstruction: highlightedInstructionId == message.id
                    )
                }
                .id(message.id)
                .accessibilityIdentifier("subagents.message.\(message.backendMessageId ?? message.id)")
                .accessibilityValue(highlightedInstructionId == message.id ? "Highlighted assignment" : "")
                .listRowSeparator(.hidden)
                .listRowBackground(Color.clear)
                .padding(.vertical, 8)
            }
            ForEach(unlinkedProgress) { report in
                SubagentProgressReportRow(report: report)
                    .accessibilityIdentifier("subagents.report.\(report.id)")
                    .listRowSeparator(.hidden)
                    .listRowBackground(Color.clear)
            }
        }
    }

    private var unlinkedProgress: [SubagentProgressReport] {
        let presentedIds = Set(visibleMessages.flatMap(\.content).compactMap(\.contentItemId))
        return model.progressReports.filter { report in
            !presentedIds.contains("subagent-progress-" + report.id)
                && (selectedAssignmentId == nil || visibleRuns.contains { $0.id == report.childRunId && $0.parentRunId == report.parentRunId })
        }
    }

    private var activityStatusLabel: String {
        guard let id = selectedAssignmentId else { return model.statusLabel }
        guard let run = model.runs.first(where: { $0.id == id }) else { return "Status unavailable" }
        return RunStatusPresentation.label(for: run)
    }

    private var visibleRuns: [RunDTO] {
        model.runs.filter { selectedAssignmentId == nil || $0.id == selectedAssignmentId }
    }

    private var visibleMessages: [ChatMessage] {
        let messages = model.presentedMessages
        let scoped: [ChatMessage]
        if let id = selectedAssignmentId, let run = model.runs.first(where: { $0.id == id }) {
            scoped = SubagentChatHistory.messages(for: run, worker: model.worker, messages: messages)
        } else if selectedAssignmentId != nil { scoped = [] }
        else { scoped = messages }
        return SubagentChatHistory.presenting(scoped, worker: model.worker, runs: visibleRuns)
    }

    private func instructionMessage(for run: RunDTO) -> ChatMessage? {
        model.presentedMessages.first { $0.isUser && ($0.backendMessageId ?? $0.id) == run.triggerMessageId
            && ($0.runId == nil || $0.runId == run.id) }
    }

    private func focusInstruction(_ messageID: String?, highlight: Bool = true) {
        focusMessageId = messageID
        highlightedInstructionId = highlight ? messageID : nil
        // A new request also restarts the cue when the same assignment is selected again.
        focusRequestID = UUID()
    }

    private func returnToAllActivity() {
        let run = model.runs.first { $0.id == selectedAssignmentId }
        selectedAssignmentId = nil
        focusInstruction(run.flatMap { instructionMessage(for: $0)?.id }, highlight: false)
        activityOwner.selectPage("Chat", workerId: model.worker.id)
    }

    @ViewBuilder private var context: some View {
        if !artifacts.isEmpty {
            Section("Artifacts") {
                ForEach(artifacts, id: \.mediaId) { item in
                    if let id = item.mediaId {
                        NavigationLink(item.fileName ?? "Saved artifact") {
                            MediaLibraryView(services: services, initialMediaId: id)
                        }.disabled(!audioPlaybackAllowed && (item.type == "audio" || item.type == "video"))
                    }
                }
            }
        }
        Section("Worker") {
            if let name = model.worker.model, !name.isEmpty {
                GaiaDetailLabel(title: "Model", value: name)
            }
            if let date = SubagentDateLabel.date(model.worker.createdAt) {
                GaiaDetailLabel(title: "Created", value: date.formatted(date: .abbreviated, time: .shortened))
            }
            if let date = SubagentDateLabel.date(model.worker.lastActivityAt) {
                GaiaDetailLabel(title: "Last active", value: date.formatted(date: .abbreviated, time: .shortened))
            }
        }
        Section("Original assignment") {
            DisclosureGroup("Full assignment") {
                Text(model.fullAssignment)
                    .font(.subheadline)
                    .textSelection(.enabled)
                    .padding(.vertical, 6)
            }
        }
        Section("Shared context") {
            Text("The worker receives its assignment, its own message history, and its configured instructions. The main conversation is not automatically shared.")
                .font(.subheadline)
        }
        if let instructions = model.worker.instructions,
           !instructions.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            Section {
                DisclosureGroup("Worker instructions") {
                    Text(instructions)
                        .font(.subheadline)
                        .textSelection(.enabled)
                        .padding(.vertical, 6)
                }
            }
        }
        Section {
            DisclosureGroup("Technical details") {
                SubagentIdentityRow(title: "Subagent ID", value: model.worker.id)
                SubagentIdentityRow(title: "Conversation ID", value: model.worker.conversationId)
                SubagentIdentityRow(title: "Original parent task ID", value: model.worker.parentRunId)
            }
        }
    }

    private var chronologicalRuns: [RunDTO] {
        model.runs.enumerated().sorted { left, right in
            let leftDate = SubagentDateLabel.date(left.element.createdAt) ?? .distantPast
            let rightDate = SubagentDateLabel.date(right.element.createdAt) ?? .distantPast
            return leftDate == rightDate ? left.offset < right.offset : leftDate < rightDate
        }.map(\.element)
    }

    private var orderedAssignments: [SubagentAssignment] {
        SubagentAssignment.history(worker: model.worker, runs: Array(chronologicalRuns.reversed()), messages: model.messages)
    }

    @ViewBuilder private var history: some View {
        if orderedAssignments.isEmpty {
            Section("Assignments") {
                switch model.activityLoadState {
                case .loading:
                    ProgressView("Loading assignments…")
                        .frame(maxWidth: .infinity, minHeight: 80)
                case .loaded:
                    Text("No assignments yet.").foregroundStyle(.secondary)
                case .failed:
                    EmptyView()
                }
            }
        } else {
            ForEach(Array(orderedAssignments.enumerated()), id: \.element.id) { index, assignment in
                Section {
                    Button {
                        selectedAssignmentId = assignment.id
                        activityOwner.selectPage("Chat", workerId: model.worker.id)
                        focusInstruction(instructionMessage(for: assignment.run)?.id)
                    } label: {
                        SubagentAssignmentCard(assignment: assignment)
                    }
                    .buttonStyle(.plain)
                    .accessibilityIdentifier("subagents.assignment.\(assignment.id)")
                } header: {
                    if index == 0 {
                        let layout = typeSize.isAccessibilitySize
                            ? AnyLayout(VStackLayout(alignment: .leading, spacing: 4))
                            : AnyLayout(HStackLayout())
                        layout {
                            Text("\(orderedAssignments.count) assignment\(orderedAssignments.count == 1 ? "" : "s")")
                                .accessibilityIdentifier("subagents.assignments.count")
                            if !typeSize.isAccessibilitySize { Spacer() }
                            Text("Newest first")
                        }
                        .textCase(nil)
                    }
                }
            }
        }
    }
}
