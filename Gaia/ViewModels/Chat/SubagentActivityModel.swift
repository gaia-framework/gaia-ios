import GaiaSDK
import Combine
import Foundation

struct SubagentDiscoveryScope: Equatable {
    let conversationId: String?
    let activeRunId: String?
    var includeTeamParent = false
    var refreshNanoseconds: UInt64 { activeRunId == nil ? 15_000_000_000 : 3_000_000_000 }
}

/// View lifetime owns polling, never the delegated work itself.
@MainActor final class SubagentActivityModel: ObservableObject {
    @Published private(set) var activities: [SubagentActivity] = []
    @Published private(set) var error: String?
    @Published private(set) var workerPages: [String: String] = [:]
    @Published private(set) var loadedConversationIDs: Set<String> = []
    @Published private var inspected: [String: Inspection] = [:]
    private struct Inspection {
        let worker: Subagent
        let recovery: RunRecoveryResponse
        let receipt: RunApprovalAcknowledgment?
    }
    private let service: SubagentServing
    private let injectedDecisions: VoiceApprovalDecisionStoring?
    private var sessionEnding: NSObjectProtocol?
    private var authorizationChanged: NSObjectProtocol?
    private var observedAuthorization: UUID?
    private var generation = UUID()
    private var refreshing = false
    private var refreshAgain = false
    private var observation: Task<Void, Never>?
    private var observationId = UUID()
    init(service: SubagentServing, decisions: VoiceApprovalDecisionStoring? = nil) {
        self.service = service
        injectedDecisions = decisions
        observedAuthorization = service.authorizationGeneration
        sessionEnding = NotificationCenter.default.addObserver(
            forName: .gaiaSessionEnding, object: nil, queue: .main
        ) { [weak self] _ in
            Task { @MainActor in self?.reset() }
        }
        authorizationChanged = NotificationCenter.default.addObserver(
            forName: .gaiaAuthorizationChanged, object: nil, queue: .main
        ) { [weak self] _ in
            Task { @MainActor in
                guard let self, self.observedAuthorization != self.service.authorizationGeneration else {
                    return
                }
                self.observedAuthorization = self.service.authorizationGeneration
                self.reset()
            }
        }
    }
    deinit {
        if let sessionEnding { NotificationCenter.default.removeObserver(sessionEnding) }
        if let authorizationChanged { NotificationCenter.default.removeObserver(authorizationChanged) }
    }
    var workers: [Subagent] { SubagentActivity.canonicalWorkers(in: activities) }
    var needsAttention: Bool {
        workers.contains { ["Needs approval", "Needs attention", "Paused for budget", "Paused for recovery"].contains(statusLabel(for: $0)) } || error != nil
    }
    func statusLabel(for worker: Subagent) -> String {
        guard let value = inspected[worker.id], value.worker.revision >= worker.revision,
            value.worker.currentRunId == worker.currentRunId, value.worker.latestRunId == worker.latestRunId,
            value.worker.currentRunStatus == worker.currentRunStatus,
            value.worker.latestRunStatus == worker.latestRunStatus,
            value.worker.currentRunStatusDetail == worker.currentRunStatusDetail,
            value.worker.latestRunStatusDetail == worker.latestRunStatusDetail,
            value.worker.lastActivityAt == worker.lastActivityAt
        else { return worker.statusLabel }
        return worker.inspectionStatus(recovery: value.recovery, acknowledgment: value.receipt)
    }
    func updateInspection(
        worker: Subagent, recovery: RunRecoveryResponse?, receipt: RunApprovalAcknowledgment?
    ) {
        guard let recovery, recovery.runId == (worker.currentRunId ?? worker.latestRunId),
            recovery.conversationId == worker.conversationId,
            workers.contains(where: {
                $0.id == worker.id && $0.parentRunId == worker.parentRunId
                    && $0.conversationId == worker.conversationId
            })
        else { return }
        if let previous = inspected[worker.id], previous.recovery.runId == recovery.runId,
            previous.recovery.latestSequence > recovery.latestSequence
        {
            return
        }
        inspected[worker.id] = Inspection(worker: worker, recovery: recovery, receipt: receipt)
    }
    func page(workerId: String) -> String { workerPages[workerId] ?? "Chat" }
    func selectPage(_ page: String, workerId: String) {
        guard ["Activity", "Chat", "Context", "Runs"].contains(page) else { return }
        workerPages[workerId] = page
    }

    func observe(
        scope: SubagentDiscoveryScope, parentRunId: String? = nil,
        sleep: @escaping (UInt64) async throws -> Void = { try await Task.sleep(nanoseconds: $0) }
    ) async {
        guard !Task.isCancelled, let conversationId = scope.conversationId else { return }
        observation?.cancel()
        let id = UUID()
        observationId = id
        let pending = Task {
            while !Task.isCancelled {
                let planned = scope.includeTeamParent ? scope.activeRunId : nil
                await refresh(conversationId: conversationId, includingParentRunId: parentRunId ?? planned)
                do { try await sleep(scope.refreshNanoseconds) } catch { return }
            }
        }
        observation = pending
        await withTaskCancellationHandler {
            await pending.value
        } onCancel: {
            pending.cancel()
        }
        if observationId == id { observation = nil }
    }

    func refresh(conversationId: String, parentRunIds: [String]? = nil, preservingOtherParents: Bool = false, includingParentRunId: String? = nil)
        async
    {
        if refreshing {
            refreshAgain = true
            return
        }
        refreshing = true
        let expected = generation
        let authorization = service.authorizationGeneration
        defer { refreshing = false }
        repeat {
            refreshAgain = false
            do {
                let next: [SubagentActivity]
                var failure: String?
                if let parentRunIds {
                    var values: [SubagentActivity] = []
                    for id in Set(parentRunIds).sorted() {
                        do {
                            values.append(
                                try await service.activity(conversationId: conversationId, parentRunId: id))
                        } catch is CancellationError { throw CancellationError() } catch {
                            // Keep another accepted parent's approval reachable if one read fails.
                            if let old = activities.first(where: { $0.id == id }) { values.append(old) }
                            failure = error.localizedDescription
                        }
                    }
                    next = values
                } else {
                    var discovered = try await service.listActivities(conversationId: conversationId)
                    if let focus = includingParentRunId, !discovered.contains(where: { $0.id == focus && $0.teamMode }) {
                        do {
                            let selected = try await service.activity(conversationId: conversationId, parentRunId: focus)
                            if let index = discovered.firstIndex(where: { $0.id == focus }) {
                                discovered[index] = SubagentActivity(parent: selected.parent,
                                    workers: SubagentActivity.canonicalWorkers(in: [discovered[index], selected]),
                                    team: selected.team, teamMode: selected.teamMode)
                            } else {
                                discovered.append(selected)
                            }
                        }
                        catch is CancellationError { throw CancellationError() }
                        catch {
                            if observedAuthorization == authorization,
                               let prior = activities.first(where: { $0.id == focus && $0.parent.conversationId == conversationId }),
                               !discovered.contains(where: { $0.id == focus }) {
                                discovered.append(prior)
                            }
                            failure = error.localizedDescription
                        }
                    }
                    next = discovered
                }
                guard expected == generation, !Task.isCancelled,
                    service.authorizationGeneration == authorization
                else { return }
                var knownNames: [String: Subagent] = [:]
                if observedAuthorization == authorization {
                    for activity in activities where activity.parent.conversationId == conversationId {
                        for worker in activity.workers where worker.name != nil {
                            knownNames[worker.id] = worker
                        }
                    }
                }
                let named = next.map { activity in
                    guard activity.parent.conversationId == conversationId else { return activity }
                    return SubagentActivity(parent: activity.parent, workers: activity.workers.map { worker in
                        guard worker.name == nil, let known = knownNames[worker.id],
                            known.parentRunId == worker.parentRunId,
                            known.conversationId == worker.conversationId
                        else { return worker }
                        var retained = worker
                        retained.name = known.name
                        return retained
                    }, team: activity.team, teamMode: activity.teamMode)
                }
                if preservingOtherParents, let parentRunIds {
                    activities = activities.filter { !parentRunIds.contains($0.id) } + named
                } else {
                    activities = named
                }
                loadedConversationIDs.insert(conversationId)
                let decisions: VoiceApprovalDecisionStoring?
                if let injectedDecisions {
                    decisions = injectedDecisions
                } else if let scope = try? await service.approvalDecisionScope() {
                    decisions = VoiceApprovalDecisionStore(scope: scope)
                } else {
                    decisions = nil
                }
                guard expected == generation, !Task.isCancelled,
                    service.authorizationGeneration == authorization
                else { return }
                if let decisions {
                    for worker in workers where worker.statusLabel == "Needs approval" {
                        guard let runId = worker.currentRunId ?? worker.latestRunId,
                            let receipt = try decisions.pending(runId: runId)?.acknowledgment
                        else { continue }
                        let recovery = try await service.approvalRecovery(runId: runId)
                        guard expected == generation, !Task.isCancelled,
                            service.authorizationGeneration == authorization
                        else { return }
                        updateInspection(worker: worker, recovery: recovery, receipt: receipt)
                    }
                }
                error = failure
            } catch is CancellationError { return } catch {
                if expected == generation, !Task.isCancelled { self.error = error.localizedDescription }
            }
        } while refreshAgain && expected == generation && !Task.isCancelled
    }
    func reset() {
        generation = UUID()
        activities = []
        loadedConversationIDs = []
        error = nil
        refreshAgain = false
        workerPages = [:]
        inspected = [:]
        observationId = UUID()
        observation?.cancel()
        observation = nil
    }
}

struct SubagentPendingOperation: Codable, Equatable {
    let key: String
    let text: String
    var parentRunId: String? = nil
}

/// A lost response keeps its operation key across reopening the inspector.
final class SubagentOperationStore {
    private let defaults: UserDefaults
    private let prefix = AppConfig.accountStoragePrefix
    init(defaults: UserDefaults = .standard) { self.defaults = defaults }
    func pending(workerId: String) -> SubagentPendingOperation? {
        guard let prefix else { return nil }
        return defaults.data(forKey: prefix + "subagent.followup." + workerId).flatMap {
            try? JSONDecoder().decode(SubagentPendingOperation.self, from: $0)
        }
    }
    func save(_ operation: SubagentPendingOperation, workerId: String) throws {
        guard let prefix else { throw NetworkError.invalidResponse }
        defaults.set(try JSONEncoder().encode(operation), forKey: prefix + "subagent.followup." + workerId)
    }
    func clear(workerId: String, matchingKey: String) {
        guard let prefix, pending(workerId: workerId)?.key == matchingKey else { return }
        defaults.removeObject(forKey: prefix + "subagent.followup." + workerId)
    }
}

@MainActor final class SubagentWorkerModel: ObservableObject {
    @Published private(set) var worker: Subagent
    @Published private(set) var runs: [RunDTO] = []
    enum ActivityLoadState { case loading, loaded, failed }
    @Published private(set) var activityLoadState: ActivityLoadState = .loading
    @Published private(set) var messages: [ChatMessage] = []
    @Published private(set) var error: String?
    @Published private(set) var busy = false
    @Published private(set) var needsRecovery = false
    @Published var draft = ""
    let approvals: VoiceTaskReview
    private let service: SubagentServing
    private let runService: RunsService
    private let operations: SubagentOperationStore
    private var recovery: RunRecoveryResponse?
    private var generation = UUID()
    private var reading = false
    private var readAgain = false
    private var stoppedRunId: String?
    private var acknowledgedRunId: String?
    private var watch: Task<Void, Never>?
    private var watchedRunId: String?
    private var watchGeneration = UUID()
    private var lastEventRefresh = Date.distantPast
    private let activeParentRunId: () -> String?
    private let inspectionUpdated: ((Subagent, RunRecoveryResponse?, RunApprovalAcknowledgment?) -> Void)?

    init(
        worker: Subagent, service: SubagentServing, runs: RunsService,
        operations: SubagentOperationStore = .init(),
        activeParentRunId: @escaping () -> String? = { nil },
        inspectionUpdated: ((Subagent, RunRecoveryResponse?, RunApprovalAcknowledgment?) -> Void)? = nil
    ) {
        self.worker = worker
        self.service = service
        runService = runs
        self.operations = operations
        self.inspectionUpdated = inspectionUpdated
        self.activeParentRunId = activeParentRunId
        approvals = VoiceTaskReview(runs: runs)
        draft = operations.pending(workerId: worker.id)?.text ?? ""
    }
    var canFollowUp: Bool {
        activeParentRunId() != nil && worker.state == "open" && !busy && !needsRecovery
            && pendingOperation == nil
    }
    var canRecoverFollowUp: Bool { pendingOperation != nil && !busy }
    var retentionNotice: String? {
        worker.state == "open" && activeParentRunId() == nil
            ? "Retained for the next task. Start a delegated parent task to send another instruction." : nil
    }
    var progressReports: [SubagentProgressReport] {
        var seen = Set<String>()
        return (worker.reports ?? []).filter { $0.subagentId == worker.id && seen.insert($0.id).inserted }
            .sorted {
                ($0.createdAt, $0.childRunId, $0.sequence, $0.id) < (
                    $1.createdAt, $1.childRunId, $1.sequence, $1.id
                )
            }
    }
    var canStop: Bool { worker.currentRunId != nil && !busy && !needsRecovery }
    var canClose: Bool { worker.state == "open" && !busy && !needsRecovery }
    var pendingOperation: SubagentPendingOperation? { operations.pending(workerId: worker.id) }
    private var approvalItem: VoiceTaskReviewItem? {
        approvals.items.first { $0.id == (worker.currentRunId ?? worker.latestRunId) }
    }
    private var inspectionRecovery: RunRecoveryResponse? {
        guard let observed = approvalItem?.recovery else { return recovery }
        if let recovery, recovery.runId == observed.runId, recovery.latestSequence > observed.latestSequence {
            return recovery
        }
        return observed
    }
    var statusLabel: String {
        worker.inspectionStatus(recovery: inspectionRecovery, acknowledgment: approvalItem?.acknowledgment)
    }
    var presentedMessages: [ChatMessage] { approvals.applyingAcknowledgments(to: messages) }
    var fullAssignment: String {
        if let assignment = worker.assignment,
            !assignment.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        {
            return assignment
        }
        // The DTO task is a bounded preview; the original canonical user message retains the assignment.
        let users = messages.enumerated().filter { $0.element.isUser }.sorted {
            let left = $0.element.sequence ?? Int.max
            let right = $1.element.sequence ?? Int.max
            return left == right ? $0.offset < $1.offset : left < right
        }
        for user in users {
            let text = user.element.content.filter { $0.type == "text" }.compactMap(\.text)
                .joined(separator: "\n\n").trimmingCharacters(in: .whitespacesAndNewlines)
            if !text.isEmpty { return text }
        }
        let task = worker.task?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        return task.isEmpty ? "Assignment unavailable" : task
    }

    func refresh() async {
        if reading {
            readAgain = true
            return
        }
        if activityLoadState != .loaded { activityLoadState = .loading }
        reading = true
        let expected = generation
        let authorization = service.authorizationGeneration
        defer { reading = false }
        repeat {
            readAgain = false
            do {
                let value = try await service.detail(id: worker.id)
                guard expected == generation, !Task.isCancelled,
                    service.authorizationGeneration == authorization
                else { return }
                guard value.worker.id == worker.id, value.worker.parentRunId == worker.parentRunId,
                    value.worker.conversationId == worker.conversationId
                else { throw VoiceProtocolError.incompatible }
                guard value.worker.revision >= worker.revision else {
                    readAgain = false
                    return
                }
                if let acknowledgedRunId, !value.runs.contains(where: { $0.id == acknowledgedRunId }) {
                    throw VoiceProtocolError.uncertainCommand
                }
                var nextWorker = value.worker
                if nextWorker.name == nil { nextWorker.name = worker.name }
                if nextWorker.assignment == nil { nextWorker.assignment = worker.assignment }
                worker = nextWorker
                runs = value.runs
                recovery = value.recovery
                messages = Self.project(value)
                activityLoadState = .loaded
                if let run = worker.currentRunId ?? worker.latestRunId {
                    await approvals.refresh(runIds: [run], conversationId: worker.conversationId)
                    guard expected == generation, !Task.isCancelled,
                        service.authorizationGeneration == authorization
                    else { return }
                }
                inspectionUpdated?(worker, inspectionRecovery, approvalItem?.acknowledgment)
                if let stoppedRunId, worker.currentRunId == stoppedRunId,
                    value.recovery?.status == .running || value.recovery?.status == .queued
                {
                    needsRecovery = true
                    error = "Stop was acknowledged. Waiting for current work to finish stopping."
                } else {
                    stoppedRunId = nil
                    acknowledgedRunId = nil
                    needsRecovery = false
                    error = nil
                }
                attachUpdates(expected: expected)
            } catch is CancellationError { return } catch {
                if expected == generation {
                    if activityLoadState != .loaded { activityLoadState = .failed }
                    self.error = error.localizedDescription
                }
            }
        } while readAgain && generation == expected && !Task.isCancelled
    }

    private func attachUpdates(expected: UUID) {
        guard let recovery = inspectionRecovery, worker.currentRunId == recovery.runId,
            recovery.pendingApproval?.status != .pending || approvalItem?.approvalAcknowledged == true,
            recovery.status == .queued || recovery.status == .running
        else {
            watch?.cancel()
            watch = nil
            watchedRunId = nil
            return
        }
        if watchedRunId == recovery.runId && watch != nil { return }
        watch?.cancel()
        watchedRunId = recovery.runId
        watchGeneration = UUID()
        let watchIdentity = watchGeneration
        watch = Task { [weak self] in
            guard let self else { return }
            var handlers = RunStreamHandlers()
            handlers.onIntermediateMessageDelta = { [weak self] _, _ in
                await self?.refreshFromEvent(expected: expected)
            }
            handlers.onToolInvocationUpdated = { [weak self] _ in
                await self?.refreshFromEvent(expected: expected)
            }
            handlers.onMessageCompleted = { [weak self] _, _ in
                await self?.refreshFromEvent(expected: expected, force: true)
            }
            do {
                _ = try await runService.continueRunFromRecovery(snapshot: recovery, handlers: handlers)
                if generation == expected, !Task.isCancelled { await refresh() }
            } catch is CancellationError { /* Cancellation needs no error message. */ } catch {
                if generation == expected, !Task.isCancelled {
                    self.error = "Activity updates disconnected. Refresh to reconnect."
                }
            }
            if watchGeneration == watchIdentity {
                watchedRunId = nil
                watch = nil
            }
        }
    }
    private func refreshFromEvent(expected: UUID, force: Bool = false) async {
        guard generation == expected, force || Date().timeIntervalSince(lastEventRefresh) > 0.75 else {
            return
        }
        lastEventRefresh = Date()
        await refresh()
    }

    func followUp() async {
        guard pendingOperation != nil ? canRecoverFollowUp : canFollowUp else { return }
        let text = pendingOperation?.text ?? draft.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty else { return }
        if let pendingOperation, pendingOperation.text != text {
            error = "Recover or retry the pending instruction before starting another one."
            return
        }
        let operation: SubagentPendingOperation
        if let pendingOperation {
            operation = pendingOperation
        } else {
            guard let parentRunId = activeParentRunId() else { return }
            operation = SubagentPendingOperation(key: UUID().uuidString, text: text, parentRunId: parentRunId)
        }
        let expected = generation
        busy = true
        defer { if generation == expected { busy = false } }
        do {
            try operations.save(operation, workerId: worker.id)
            let run: RunDTO
            if let parentRunId = operation.parentRunId {
                run = try await service.followUpForParent(
                    id: worker.id, text: text, operationKey: operation.key, parentRunId: parentRunId)
            } else {
                // Upgrade recovery must retain the original legacy body and operation identity.
                run = try await service.followUp(id: worker.id, text: text, operationKey: operation.key)
            }
            guard run.conversationId == worker.conversationId,
                run.subagentId == nil || run.subagentId == worker.id
            else {
                throw VoiceProtocolError.incompatible
            }
            operations.clear(workerId: worker.id, matchingKey: operation.key)
            guard generation == expected, !Task.isCancelled else { return }
            acknowledgedRunId = run.id
            if !self.runs.contains(where: { $0.id == run.id }) { self.runs.append(run) }
            needsRecovery = true
            if draft.trimmingCharacters(in: .whitespacesAndNewlines) == text { draft = "" }
            await refresh()
        } catch {
            if generation == expected {
                let code: Int?
                let rejection: String?
                switch error {
                case NetworkError.apiError(let status, _, let reason):
                    code = status
                    rejection = reason
                case NetworkError.httpError(let status, _):
                    code = status
                    rejection = nil
                default:
                    code = nil
                    rejection = nil
                }
                let parentClosed =
                    code == 409 && ["parent_run_closed", "subagent_parent_closed"].contains(rejection ?? "")
                if parentClosed
                    || (code.map { (400..<500).contains($0) && ![408, 409, 429].contains($0) } ?? false)
                {
                    operations.clear(workerId: worker.id, matchingKey: operation.key)
                    self.error = error.localizedDescription
                } else {
                    self.error =
                        "Instruction response was not confirmed. Retry the same instruction to reuse its operation key. "
                        + error.localizedDescription
                }
            }
        }
    }
    func stop() async {
        guard canStop, let selectedRun = worker.currentRunId else { return }
        let expected = generation
        busy = true
        defer { if generation == expected { busy = false } }
        do {
            let current = try await service.detail(id: worker.id)
            guard generation == expected, !Task.isCancelled else { return }
            guard current.worker.id == worker.id, current.worker.conversationId == worker.conversationId,
                current.worker.parentRunId == worker.parentRunId
            else { throw VoiceProtocolError.incompatible }
            guard current.worker.currentRunId == selectedRun else {
                await refresh()
                error = "Current work changed. Review it before stopping again."
                return
            }
            try await runService.cancelRun(selectedRun)
            guard generation == expected else { return }
            stoppedRunId = selectedRun
            needsRecovery = true
            await refresh()
        } catch {
            if generation == expected {
                needsRecovery = true
                self.error = "Stop was not confirmed. Refresh current work before another action."
            }
        }
    }
    func close() async {
        guard canClose else { return }
        let expected = generation
        busy = true
        defer { if generation == expected { busy = false } }
        do {
            let closed = try await service.close(id: worker.id)
            guard generation == expected else { return }
            guard closed.id == worker.id, closed.conversationId == worker.conversationId,
                closed.parentRunId == worker.parentRunId
            else { throw VoiceProtocolError.incompatible }
            var retained = closed
            if retained.name == nil { retained.name = worker.name }
            if retained.assignment == nil { retained.assignment = worker.assignment }
            worker = retained
            needsRecovery = true
            await refresh()
        } catch {
            if generation == expected {
                needsRecovery = true
                self.error = "Close was not confirmed. Refresh the worker before another action."
            }
        }
    }
    func stopObserving() {
        generation = UUID()
        watch?.cancel()
        watch = nil
        watchedRunId = nil
        if busy { needsRecovery = true }
        busy = false
        approvals.clear()
    }

    static func project(_ detail: SubagentDetail) -> [ChatMessage] {
        var values = detail.messages.map { message in
            let run = detail.runs.first {
                $0.resultMessageId == message.id && $0.conversationId == detail.worker.conversationId
            }
            return ChatMessage(
                id: message.id, message: "", isUser: message.role == "user", sequence: message.sequence,
                content: message.content, runId: message.runId ?? run?.id, backendMessageId: message.id,
                realtime: message.realtime, voice: message.voice, webSources: message.webSources)
        }
        if let recovery = detail.recovery, let partial = recovery.partialMessage {
            let id = partial.messageId ?? recovery.resultMessageId ?? "subagent-run-" + recovery.runId
            let content = partial.contentItems.map { MessageContentItem(runContentItem: $0) }
            if let index = values.firstIndex(where: { $0.id == id }) {
                var merged = values[index].content
                for item in content {
                    let match = merged.firstIndex { old in
                        if let tool = item.toolInvocationId { return old.toolInvocationId == tool }
                        if let id = item.contentItemId, old.contentItemId == id {
                            return old.type == item.type
                                && (old.mediaId == nil || item.mediaId == nil || old.mediaId == item.mediaId)
                        }
                        if let media = item.mediaId {
                            return old.type == item.type && old.mediaId == media
                                && (old.contentItemId == nil || item.contentItemId == nil
                                    || old.contentItemId == item.contentItemId)
                        }
                        return false
                    }
                    if let match {
                        merged[match] =
                            item.type == "tool_invocation" && merged[match].type == "tool_invocation"
                            ? ChatMessage.mergedToolInvocation(existing: merged[match], incoming: item) : item
                    } else if !merged.contains(item) {
                        merged.append(item)
                    }
                }
                values[index].content = merged
                values[index].runId = recovery.runId
                // Saved message metadata is canonical; recovery fills only an absent snapshot.
                if values[index].webSources == nil { values[index].webSources = partial.webSources }
            } else if !content.isEmpty || !(partial.webSources?.viewableEntries.isEmpty ?? true) {
                values.append(
                    ChatMessage(id: id, message: "", isUser: false, content: content, runId: recovery.runId,
                                backendMessageId: partial.messageId, webSources: partial.webSources))
            }
        }
        for index in values.indices {
            let runStatus =
                detail.recovery?.runId == values[index].runId
                ? detail.recovery?.status
                : detail.runs.first(where: { $0.id == values[index].runId })?.status
            if let runStatus, [.completed, .failed, .cancelled].contains(runStatus) {
                for item in values[index].content.indices
                where values[index].content[item].type == "tool_invocation" {
                    values[index].content[item].terminalRunStatus = runStatus
                }
            }
        }
        return values
    }
}
