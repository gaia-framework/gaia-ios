import GaiaSDK
import SwiftUI

/// One entry for the call's conversation, work and recordings. The call remains owned by its session.
struct LiveCallDetailsEntry: View {
    @ObservedObject var tasks: VoiceTaskReview
    let open: () -> Void
    @Environment(\.dynamicTypeSize) private var typeSize

    private var badge: String? {
        if tasks.activityItems.contains(where: { $0.approvalForReview != nil }) { return "Needs approval" }
        if tasks.needsAttention { return "Needs input" }
        if !tasks.items.isEmpty { return "\(tasks.items.count) \(tasks.items.count == 1 ? "task" : "tasks")" }
        return nil
    }

    var body: some View {
        Button(action: open) {
            HStack(spacing: 12) {
                Image(systemName: "text.bubble").font(.system(size: 18)).foregroundStyle(Color.accentColor).accessibilityHidden(true)
                Group {
                    if typeSize.isAccessibilitySize {
                        VStack(alignment: .leading, spacing: 8) { title; taskBadge }
                    } else {
                        ViewThatFits(in: .horizontal) {
                            HStack(spacing: 12) { title; Spacer(minLength: 8); taskBadge }
                            VStack(alignment: .leading, spacing: 8) { title; taskBadge }
                        }
                    }
                }.frame(maxWidth: .infinity, alignment: .leading)
                Image(systemName: "chevron.right").font(.system(size: 14, weight: .semibold))
                    .foregroundStyle(VoiceDetailStyle.secondaryText).accessibilityHidden(true)
            }.padding(16).frame(minHeight: 52)
                .background(Color(uiColor: .secondarySystemGroupedBackground), in: RoundedRectangle(cornerRadius: 20))
                .contentShape(RoundedRectangle(cornerRadius: 20))
        }.buttonStyle(.plain)
            .accessibilityLabel("Call details" + (badge.map { ", " + $0 } ?? ""))
            .accessibilityHint("Open conversation, activity and recordings")
            .accessibilityIdentifier("voice.call.details")
    }

    private var title: some View {
        Text("Call details").font(.subheadline.weight(.semibold)).foregroundStyle(.primary)
            .fixedSize(horizontal: false, vertical: true)
    }
    @ViewBuilder private var taskBadge: some View {
        if let badge {
            Text(badge).font(.caption.weight(.medium))
                .foregroundStyle(tasks.needsAttention ? VoiceDetailStyle.attention : VoiceDetailStyle.secondaryText)
                .fixedSize(horizontal: false, vertical: true)
                .padding(.horizontal, 10).padding(.vertical, 6)
                .background(tasks.needsAttention ? Color.orange.opacity(0.12) : VoiceDetailStyle.secondaryText.opacity(0.1), in: RoundedRectangle(cornerRadius: typeSize.isAccessibilitySize ? 10 : 16))
        }
    }
}

struct VoiceActivityView: View {
    @ObservedObject var session: LiveVoiceSession
    @ObservedObject private var tasks: VoiceTaskReview
    @ObservedObject private var subagents: SubagentActivityModel
    let services: ServiceBundle
    let openSubagents: (String) -> Void
    init(session: LiveVoiceSession, services: ServiceBundle, openSubagents: @escaping (String) -> Void) {
        self.session = session; self.services = services
        self.openSubagents = openSubagents
        _tasks = ObservedObject(wrappedValue: session.tasks)
        _subagents = ObservedObject(wrappedValue: session.subagents)
    }
    var body: some View {
        List {
            let attention = tasks.activityItems.filter(\.needsAttention)
            let working = tasks.activityItems.filter { !$0.needsAttention }
            let completed = tasks.items.filter(\.terminal)
            if !attention.isEmpty { Section("Needs attention") { rows(attention) } }
            if !working.isEmpty { Section("In progress") { rows(working) } }
            if !completed.isEmpty { Section("History") { rows(completed) } }
            let hasTeams = subagents.activities.contains { $0.team != nil || ($0.teamMode && $0.parent.status == .running) }
            if !subagents.workers.isEmpty || hasTeams {
                Section(hasTeams ? "Agent Teams and subagents" : "Subagents") {
                    ForEach(subagents.activities) { activity in
                        SubagentActivityLink(activity: subagents, parentRunId: activity.id,
                            open: { openSubagents(activity.id) }, isListRow: true)
                    }
                }
            }
            if let error = subagents.error { Text(error).foregroundStyle(.red) }
            if tasks.items.isEmpty && subagents.workers.isEmpty && !hasTeams {
                VoiceDetailEmptyState(title: "No tasks yet", systemImage: "list.bullet",
                    message: "Tasks GAIA runs during this call appear here.")
            }
            if let error = tasks.error { Text(error).foregroundStyle(.red) }
        }.listStyle(.insetGrouped)
    }
    private func rows(_ items: [VoiceTaskReviewItem]) -> some View {
        ForEach(items) { item in
            NavigationLink {
                VoiceActivityDetail(session: session, tasks: tasks, runId: item.id, services: services)
            } label: {
                VStack(alignment: .leading, spacing: 6) {
                    Text(item.title).font(.headline).fixedSize(horizontal: false, vertical: true)
                    let statusSymbol: String = if item.needsAttention {
                        "exclamationmark.circle"
                    } else if item.recovery.status == .completed {
                        "checkmark.circle"
                    } else if item.terminal { "xmark.circle" } else { "clock" }
                    Label(item.displayStatus, systemImage: statusSymbol)
                        .font(.subheadline).foregroundStyle(item.needsAttention ? VoiceDetailStyle.attention : VoiceDetailStyle.secondaryText)
                }.padding(.vertical, 4)
            }.accessibilityIdentifier("voice.activity.task.\(item.id)")
        }
    }
}

private struct VoiceActivityDetail: View {
    @ObservedObject var session: LiveVoiceSession
    @ObservedObject var tasks: VoiceTaskReview
    let runId: String
    let services: ServiceBundle
    @Environment(\.dynamicTypeSize) private var dynamicType
    @State private var deskSelection: DeskSelection?
    @State private var verifiedSchedules = Set<VerifiedMailSchedule>()
    private var item: VoiceTaskReviewItem? { tasks.items.first { $0.id == runId } }
    private var audioOpen: Bool { [.connecting, .active, .recovering, .closing].contains(session.state.connection) }

    var body: some View {
        Group {
            if let item {
                ScrollView {
                    VStack(alignment: .leading, spacing: 20) {
                        // The existing tool/approval card already supplies its full title and status.
                        if item.terminal {
                            Text(item.displayStatus).foregroundStyle(VoiceDetailStyle.secondaryText)
                                .accessibilityIdentifier("voice.activity.status")
                        } else if item.approvalAcknowledged || (item.approvalForReview == nil &&
                           item.recovery.partialMessage?.contentItems.contains(where: { $0.functionName == item.title }) != true) {
                            VStack(alignment: .leading, spacing: 6) {
                                Text(item.title).font(.title3.weight(.semibold)).accessibilityAddTraits(.isHeader)
                                Text(item.displayStatus).foregroundStyle(VoiceDetailStyle.secondaryText)
                            }
                        }
                        if !item.terminal {
                            Button("Cancel task", role: .destructive) { Task { await tasks.cancel(runId: runId) } }
                                .buttonStyle(.bordered).accessibilityIdentifier("voice.activity.cancel")
                        }
                        if let approval = item.approvalForReview {
                            // Existing exact-argument renderer; the dialog owns only its fixed action placement.
                            ToolApprovalCard(approval: approval, decisionInFlight: item.decision, onApprove: nil, onReject: nil)
                        }
                        if item.needsClarification, let context = item.recovery.voiceContext {
                            VStack(alignment: .leading, spacing: 12) {
                                Text(context.question).font(.headline)
                                TextField("Your answer", text: Binding(
                                    get: { self.item?.answerDraft ?? "" },
                                    set: { tasks.setAnswerDraft(runId: runId, text: $0) }), axis: .vertical)
                                    .textFieldStyle(.roundedBorder).lineLimit(2...6)
                                    .accessibilityIdentifier("voice.activity.answer")
                                Button("Send answer") { Task { await tasks.answer(runId: runId) } }
                                    .buttonStyle(.borderedProminent)
                                    .disabled(item.answering || item.submittedHold != nil ||
                                        item.answerDraft.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                                    .accessibilityIdentifier("voice.activity.sendAnswer")
                            }
                        }
                        ChatRow(message: message(item), voiceName: "", platform: "", readAloudAction: { _, _, _ in /* Audio playback is disabled in this row. */ },
                            approvalDecisionInFlight: nil, approveAction: nil, rejectAction: nil,
                            realtimeToolApprovalDecisionAction: nil, imageService: services.mediaLibraryService,
                            audioPlaybackAllowed: !audioOpen, collapseVoiceTaskResult: false)
                        if let references = message(item).conversationSources, !references.isEmpty,
                           let answerID = item.result?.message?.id ?? item.recovery.partialMessage?.messageId {
                            ConversationReferences(references: references, conversationID: item.recovery.conversationId,
                                                   answerID: answerID, services: services)
                        }
                        if let error = item.error ?? item.result?.errorMessage ?? tasks.error {
                            Text(error).foregroundStyle(.red).accessibilityIdentifier("voice.activity.error")
                        }
                    }.padding().frame(maxWidth: .infinity, alignment: .leading)
                }
                .safeAreaInset(edge: .bottom, spacing: 0) {
                    if let approval = item.approvalForReview {
                        Group {
                            if dynamicType.isAccessibilitySize { VStack(spacing: 12) { decisions(item, approval) } }
                            else { HStack(spacing: 12) { decisions(item, approval) } }
                        }
                        .id(approval.approvalRequestId)
                        .padding().background(.regularMaterial)
                    }
                }
            } else { ContentUnavailableView("Task unavailable", systemImage: "list.bullet") }
        }
        .environment(\.openDeskReview, { id in deskSelection = DeskSelection(id: id) })
        .environment(\.mailTrackingService, services.integrationService)
        .onPreferenceChange(VerifiedMailSchedules.self) { verifiedSchedules = $0 }
        .sheet(item: $deskSelection) { selection in
            DeskSheet(service: services.integrationService, selection: selection)
                .modifier(LiveCallControlsInset(session: session))
        }
        .navigationTitle("Task details")
        .navigationBarTitleDisplayMode(.inline)
        .modifier(LiveCallControlsInset(session: session))
        .toolbarBackground(Color(uiColor: .systemGroupedBackground), for: .bottomBar)
        .toolbarBackground(.visible, for: .bottomBar)
    }
    @ViewBuilder private func decisions(_ item: VoiceTaskReviewItem, _ approval: PendingRunApproval) -> some View {
        Button(item.decision == .rejecting ? "Rejecting…" : "Reject") {
            Task { await tasks.decide(runId: runId, approvalId: approval.approvalRequestId, decision: .rejecting) }
        }
        .buttonStyle(.bordered).frame(maxWidth: .infinity).disabled(item.decision != nil)
        .accessibilityIdentifier("voice.activity.reject")
        Button(item.decision == .approving ? "Approving…" : (approval.mailTrackingButtonTitle ?? "Approve")) {
            guard self.item?.approvalForReview == approval,
                  approval.canApprove(verified: verifiedSchedules, service: services.integrationService) else { return }
            Task { await tasks.decide(runId: runId, approvalId: approval.approvalRequestId, decision: .approving) }
        }
        .buttonStyle(.borderedProminent).frame(maxWidth: .infinity)
        .disabled(item.decision != nil || !approval.canApprove(verified: verifiedSchedules, service: services.integrationService))
        .accessibilityIdentifier("voice.activity.approve")
    }
    private func message(_ item: VoiceTaskReviewItem) -> ChatMessage {
        let content = item.result?.message?.content
            ?? item.recovery.partialMessage?.contentItems.map { MessageContentItem(runContentItem: $0) } ?? []
        let sources = MessageWebSources.matchingSnapshot(
            incoming: item.result?.message?.webSources, incomingMessageId: item.result?.message?.id,
            retained: item.recovery.partialMessage?.webSources, retainedMessageId: item.recovery.partialMessage?.messageId)
        let references = ConversationSource.matchingSnapshot(
            incoming: item.result?.message?.conversationSources,
            incomingMessageId: item.result?.message?.id ?? item.recovery.partialMessage?.messageId,
            retained: item.recovery.partialMessage?.conversationSources, retainedMessageId: item.recovery.partialMessage?.messageId)
        let message = ChatMessage(id: item.result?.message?.id ?? item.recovery.partialMessage?.messageId ?? item.id,
            message: "", isUser: false, content: content, runId: item.id,
            voice: MessageVoiceMetadata(sessionId: session.state.sessionId ?? "", kind: "task_result", taskId: nil, runId: item.id), webSources: sources, conversationSources: references)
        return tasks.applyingAcknowledgments(to: [message])[0]
    }
}
