import GaiaSDK
import Combine
import Foundation

protocol VoiceRunReviewServing {
    @MainActor var authorizationGeneration: UUID? { get }
    func approvalDecisionScope() async throws -> VoiceApprovalDecisionScope
    func getRunRecovery(_ runId: String) async throws -> RunRecoveryResponse
    func getRunResult(_ runId: String) async throws -> RunResultResponse
    func approveRunApproval(_ runId: String, approvalRequestId: String) async throws
    func rejectRunApproval(_ runId: String, approvalRequestId: String) async throws
    func cancelRun(_ runId: String) async throws
    func answerVoiceClarification(_ context: VoiceClarificationContext, text: String, commandId: String) async throws
}

extension VoiceRunReviewServing {
    @MainActor var authorizationGeneration: UUID? { nil }
    func approvalDecisionScope() async throws -> VoiceApprovalDecisionScope { throw VoiceProtocolError.incompatible }
    func answerVoiceClarification(_: VoiceClarificationContext, text _: String, commandId _: String) async throws {
        throw VoiceProtocolError.incompatible
    }
}

extension RunsService: VoiceRunReviewServing {}

struct VoiceTaskReviewItem: Identifiable {
    let id: String
    var recovery: RunRecoveryResponse
    var result: RunResultResponse?
    var decision: RunApprovalDecisionInFlight?
    var submittedApproval: String?
    var error: String?
    var answerDraft = ""
    var answering = false
    var submittedHold: String?
    var acknowledgment: RunApprovalAcknowledgment?
    var approvalAcknowledged: Bool {
        acknowledgment?.runId == id && acknowledgment?.approvalRequestId == recovery.pendingApproval?.approvalRequestId
    }
    var approvalForReview: PendingRunApproval? {
        !terminal && !approvalAcknowledged && recovery.pendingApproval?.status == .pending ? recovery.pendingApproval : nil
    }
    var needsClarification: Bool {
        !terminal && recovery.statusDetail == "waiting_for_voice_context" && recovery.voiceContext?.isValid == true
    }
    var title: String {
        recovery.pendingApproval?.summary ?? recovery.partialMessage?.contentItems.compactMap { $0.functionName }.first ?? "Task"
    }
    var needsAttention: Bool { !terminal && (approvalForReview != nil || ["waiting_for_voice_context", "waiting_for_budget", "waiting_for_recovery"].contains(recovery.statusDetail ?? "")) }
    var displayStatus: String {
        if terminal { return recovery.status.rawValue.capitalized }
        if approvalAcknowledged && recovery.pendingApproval?.status == .pending { return "Confirming decision" }
        if recovery.pendingApproval?.status == .pending { return "Needs approval" }
        if recovery.statusDetail == "waiting_for_voice_context" { return "Needs clarification" }
        if recovery.statusDetail == "waiting_for_budget" { return "Paused for budget" }
        if recovery.statusDetail == "waiting_for_recovery" { return "Paused for recovery" }
        return "Working"
    }
    var terminal: Bool { [.completed, .failed, .cancelled].contains(recovery.status) }
}

/// Reviews canonical Runs independently of microphone lifetime. Closing a view never cancels work.
@MainActor final class VoiceTaskReview: ObservableObject {
    @Published private(set) var items: [VoiceTaskReviewItem] = []
    @Published private(set) var error: String?
    @Published private(set) var subagentAttention = false
    func setSubagentAttention(_ value: Bool) { subagentAttention = value }
    var activityItems: [VoiceTaskReviewItem] { items.filter { !$0.terminal } }
    var needsAttention: Bool { subagentAttention || activityItems.contains(where: \.needsAttention) }
    var cameraAttentionLabel: String? {
        guard needsAttention else { return nil }
        return activityItems.contains { $0.approvalForReview != nil } ? "Approval needed" : "Task needs attention"
    }

    var activityLabel: String { "Activity (\(activityItems.count))" + (needsAttention ? " · Needs attention" : "") }
    private let runs: VoiceRunReviewServing
    private let injectedDecisions: VoiceApprovalDecisionStoring?
    private let scopedDecisions: @MainActor (VoiceApprovalDecisionScope) -> VoiceApprovalDecisionStoring
    private var sessionEnding: NSObjectProtocol?
    private var authorizationChanged: NSObjectProtocol?
    private var observedAuthorization: UUID?
    private var generation = UUID()
    init(runs: VoiceRunReviewServing, decisions: VoiceApprovalDecisionStoring? = nil,
         scopedDecisions: @escaping @MainActor (VoiceApprovalDecisionScope) -> VoiceApprovalDecisionStoring = { VoiceApprovalDecisionStore(scope: $0) }) {
        self.runs = runs
        injectedDecisions = decisions
        self.scopedDecisions = scopedDecisions
        observedAuthorization = runs.authorizationGeneration
        sessionEnding = NotificationCenter.default.addObserver(forName: .gaiaSessionEnding, object: nil, queue: .main) { [weak self] _ in
            Task { @MainActor in self?.clear() }
        }
        authorizationChanged = NotificationCenter.default.addObserver(forName: .gaiaAuthorizationChanged, object: nil, queue: .main) { [weak self] _ in
            Task { @MainActor in
                guard let self, self.observedAuthorization != self.runs.authorizationGeneration else { return }
                self.observedAuthorization = self.runs.authorizationGeneration; self.clear()
            }
        }
    }

    deinit {
        if let sessionEnding { NotificationCenter.default.removeObserver(sessionEnding) }
        if let authorizationChanged { NotificationCenter.default.removeObserver(authorizationChanged) }
    }

    private func decisionStore() async throws -> VoiceApprovalDecisionStoring {
        if let injectedDecisions { return injectedDecisions }
        return scopedDecisions(try await runs.approvalDecisionScope())
    }

    func refresh(runIds: [String], conversationId: String) async {
        let expected = generation
        let authorization = runs.authorizationGeneration
        for id in Array(Set(runIds)).sorted() {
            if let old = items.first(where: { $0.id == id }), old.terminal, old.result != nil { continue }
            do {
                let decisions = try await decisionStore()
                let value = try await runs.getRunRecovery(id)
                guard !Task.isCancelled, generation == expected, runs.authorizationGeneration == authorization else { return }
                guard value.runId == id, value.conversationId == conversationId else { throw VoiceProtocolError.incompatible }
                let marker = try decisions.pending(runId: id)
                if let index = items.firstIndex(where: { $0.id == id }) {
                    // Older snapshots may not revive an old approval or overwrite newer task state.
                    guard value.latestSequence >= items[index].recovery.latestSequence else { continue }
                    items[index].recovery = value
                    if let submitted = items[index].submittedApproval,
                       items[index].terminal || value.pendingApproval?.approvalRequestId != submitted || value.pendingApproval?.status != .pending {
                        items[index].decision = nil
                        items[index].submittedApproval = nil
                        items[index].error = nil
                    }
                } else { items.append(VoiceTaskReviewItem(id: id, recovery: value)) }
                if let marker, let index = items.firstIndex(where: { $0.id == id }) {
                    if let receipt = marker.acknowledgment { items[index].acknowledgment = receipt }
                    if !items[index].terminal, value.pendingApproval?.approvalRequestId == marker.approvalId, value.pendingApproval?.status == .pending {
                        items[index].decision = items[index].approvalAcknowledged ? nil : RunApprovalDecisionInFlight(rawValue: marker.decision)
                        items[index].submittedApproval = marker.approvalId
                        items[index].error = items[index].approvalAcknowledged ? nil : "The decision is awaiting confirmation. Refresh its status before trying again."
                    } else {
                        try decisions.remove(runId: id, approvalId: marker.approvalId)
                    }
                }
                if let index = items.firstIndex(where: { $0.id == id }) {
                    let key = "clarification:" + id
                    if let pending = try decisions.pending(runId: key) {
                        if items[index].needsClarification, value.voiceContext?.identity == pending.approvalId {
                            items[index].submittedHold = pending.approvalId
                            items[index].error = "Waiting for GAIA to confirm your answer. It will not be sent again."
                        } else {
                            try decisions.remove(runId: key, approvalId: pending.approvalId)
                            items[index].submittedHold = nil
                            items[index].error = nil
                        }
                    }
                }
                if [.completed, .failed, .cancelled].contains(value.status) {
                    let result = try await runs.getRunResult(id)
                    guard generation == expected, !Task.isCancelled, runs.authorizationGeneration == authorization, result.runId == id else { return }
                    if let index = items.firstIndex(where: { $0.id == id }) { items[index].result = result }
                }
                error = nil
            } catch {
                if generation == expected, !Task.isCancelled, runs.authorizationGeneration == authorization { self.error = "Task status could not be refreshed. Existing work remains available." }
            }
        }
    }

    func decide(runId: String, approvalId: String, decision: RunApprovalDecisionInFlight) async {
        guard let index = items.firstIndex(where: { $0.id == runId }), !items[index].terminal, items[index].decision == nil,
              !items[index].approvalAcknowledged,
              items[index].recovery.pendingApproval?.approvalRequestId == approvalId else { return }
        if decision == .approving, items[index].recovery.pendingApproval?.approvalPreviewError != nil { return }
        let expected = generation
        let authorization = runs.authorizationGeneration
        let original = items[index].recovery.pendingApproval
        let conversation = items[index].recovery.conversationId
        items[index].decision = decision
        items[index].submittedApproval = approvalId
        var submitted = false
        do {
            let decisions = try await decisionStore()
            let current = try await runs.getRunRecovery(runId)
            guard generation == expected, !Task.isCancelled, runs.authorizationGeneration == authorization else { return }
            guard current.runId == runId, current.conversationId == conversation,
                  current.latestSequence >= items[index].recovery.latestSequence,
                  ![.completed, .failed, .cancelled].contains(current.status),
                  current.pendingApproval == original, current.pendingApproval?.status == .pending else {
                throw VoiceProtocolError.uncertainCommand
            }
            let tools = (current.partialMessage?.contentItems ?? []).filter {
                $0.type == "tool_invocation" && $0.status == "requires_approval"
                    && ($0.toolInvocationId != nil || $0.contentItemId != nil)
                    && ($0.pendingApproval == nil || $0.pendingApproval?.approvalRequestId == approvalId)
            }.map { RunApprovalToolIdentity(toolInvocationId: $0.toolInvocationId, contentItemId: $0.contentItemId) }
            try decisions.put(runId: runId, marker: VoiceApprovalDecisionMarker(approvalId: approvalId, decision: decision.rawValue))
            submitted = true
            if decision == .approving { try await runs.approveRunApproval(runId, approvalRequestId: approvalId) }
            else { try await runs.rejectRunApproval(runId, approvalRequestId: approvalId) }
            if generation == expected, !Task.isCancelled, runs.authorizationGeneration == authorization, let index = items.firstIndex(where: { $0.id == runId }) {
                items[index].acknowledgment = RunApprovalAcknowledgment(runId: runId, approvalRequestId: approvalId,
                    toolStatus: decision == .approving ? "approved" : "rejected", tools: tools)
                items[index].decision = nil
                items[index].error = nil
            }
            // The exact Run/request receipt survives view departure while the response is in flight.
            try decisions.acknowledge(runId: runId, approvalId: approvalId, tools: tools)
            guard generation == expected, !Task.isCancelled, runs.authorizationGeneration == authorization else { return }
            await refresh(runIds: [runId], conversationId: conversation)
        } catch {
            guard generation == expected, runs.authorizationGeneration == authorization, let index = items.firstIndex(where: { $0.id == runId }) else { return }
            items[index].error = if items[index].approvalAcknowledged {
                "Decision recorded. Status recovery is unavailable."
            } else if submitted {
                "The decision is awaiting confirmation. Refresh its status before trying again."
            } else {
                "The approval changed or could not be verified. Refresh its current details."
            }
            // An uncertain write is never retried automatically or offered for duplicate submission.
            if !submitted { items[index].decision = nil; items[index].submittedApproval = nil }
        }
    }

    func applyingAcknowledgments(to messages: [ChatMessage]) -> [ChatMessage] {
        let receipts = items.compactMap(\.acknowledgment)
        return messages.map { message in
            guard !message.isUser && !message.isRealtime else { return message }
            var projected = message
            let matching = receipts.filter { $0.runId == message.runId }
            func apply(_ item: MessageContentItem) -> MessageContentItem {
                matching.reduce(item) { $1.applying(to: $0, messageRunId: message.runId) }
            }
            projected.content = message.content.map(apply)
            return projected
        }
    }

    func setAnswerDraft(runId: String, text: String) {
        guard let index = items.firstIndex(where: { $0.id == runId }) else { return }
        items[index].answerDraft = String(text.prefix(8000))
    }

    func answer(runId: String) async {
        guard let item = items.first(where: { $0.id == runId }), item.needsClarification,
              !item.answering, item.submittedHold == nil, let context = item.recovery.voiceContext else { return }
        let text = item.answerDraft.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty, let index = items.firstIndex(where: { $0.id == runId }) else { return }
        let expected = generation
        let authorization = runs.authorizationGeneration
        items[index].answering = true
        var submitted = false
        defer {
            if expected == generation, let index = items.firstIndex(where: { $0.id == runId }) {
                items[index].answering = false
            }
        }
        do {
            let decisions = try await decisionStore()
            let current = try await runs.getRunRecovery(runId)
            guard expected == generation, !Task.isCancelled, runs.authorizationGeneration == authorization else { return }
            guard current.runId == runId, current.conversationId == item.recovery.conversationId,
                  current.latestSequence >= item.recovery.latestSequence, current.voiceContext == context,
                  current.statusDetail == "waiting_for_voice_context",
                  ![.completed, .failed, .cancelled].contains(current.status) else {
                throw VoiceProtocolError.uncertainCommand
            }
            let key = "clarification:" + runId
            guard try decisions.pending(runId: key) == nil else { throw VoiceProtocolError.uncertainCommand }
            try decisions.put(runId: key, marker: VoiceApprovalDecisionMarker(approvalId: context.identity, decision: "answer"))
            submitted = true
            if let index = items.firstIndex(where: { $0.id == runId }) { items[index].submittedHold = context.identity }
            try await runs.answerVoiceClarification(context, text: text, commandId: UUID().uuidString)
            guard expected == generation, !Task.isCancelled, runs.authorizationGeneration == authorization else { return }
            if let index = items.firstIndex(where: { $0.id == runId }),
               items[index].answerDraft.trimmingCharacters(in: .whitespacesAndNewlines) == text {
                items[index].answerDraft = ""
            }
            await refresh(runIds: [runId], conversationId: item.recovery.conversationId)
        } catch {
            guard expected == generation, runs.authorizationGeneration == authorization, let index = items.firstIndex(where: { $0.id == runId }) else { return }
            items[index].error = submitted ? "Your answer is awaiting confirmation. It will not be sent again."
                : "The question changed or could not be verified. Refresh its current details."
        }
    }

    func cancel(runId: String) async {
        guard let item = items.first(where: { $0.id == runId }), !item.terminal else { return }
        let expected = generation
        do {
            try await runs.cancelRun(runId)
            if expected == generation { await refresh(runIds: [runId], conversationId: item.recovery.conversationId) }
        } catch { if expected == generation { self.error = "Cancellation was not confirmed. Refresh the task status." } }
    }

    func clear() { generation = UUID(); items = []; error = nil; subagentAttention = false }
}
