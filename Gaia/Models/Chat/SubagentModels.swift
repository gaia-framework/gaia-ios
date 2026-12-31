import GaiaSDK
import Foundation

struct SubagentActivity: Identifiable, Sendable {
    let parent: RunDTO
    let workers: [Subagent]
    var team: AgentTeamSummary? = nil
    var teamMode = false
    var id: String { parent.id }
    func heading(parentTitle: String?) -> String {
        if let title = parentTitle?.trimmingCharacters(in: .whitespacesAndNewlines), !title.isEmpty {
            return title
        }
        if let created = parent.createdAt, let date = Self.timestamp(created) { return "Task · " + date }
        return "Task"
    }

    static func timestamp(_ instant: String) -> String? {
        let formatter = ISO8601DateFormatter()
        formatter.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        let date = formatter.date(from: instant) ?? ISO8601DateFormatter().date(from: instant)
        return date?.formatted(date: .abbreviated, time: .shortened)
    }
}

/// Both conversation and Run entry points address the same inspector and activity owner.
struct SubagentInspectionSelection: Identifiable, Hashable {
    let conversationId: String
    var parentRunId: String? = nil
    var id: Self { self }

    func groups(in activities: [SubagentActivity]) -> [SubagentActivity] {
        activities.filter {
            $0.parent.conversationId == conversationId && (parentRunId == nil || $0.id == parentRunId)
                && ($0.teamMode || !$0.workers.isEmpty)
        }
    }

    /// Every inspector entry lists the same canonical conversation workers.
    func overviewWorkers(in activities: [SubagentActivity]) -> [Subagent] {
        SubagentActivity.canonicalWorkers(in: activities.filter { $0.parent.conversationId == conversationId })
    }

    func focusedParent(for worker: Subagent, in activities: [SubagentActivity]) -> String? {
        workers(in: activities).contains { $0.id == worker.id } ? parentRunId : nil
    }

    /// Membership is task-scoped; the displayed worker state is canonical across loaded parents.
    func workers(in activities: [SubagentActivity]) -> [Subagent] {
        let members = Set(groups(in: activities).flatMap(\.workers).map(\.id))
        return SubagentActivity.canonicalWorkers(in: activities.filter {
            $0.parent.conversationId == conversationId
        }).filter { members.contains($0.id) }
    }
}

extension SubagentActivity {
    /// A retained worker can occur in several parent snapshots. Its revision, not the
    /// parent ordering, determines its latest name/task/status; retain stable list order.
    static func canonicalWorkers(in activities: [SubagentActivity]) -> [Subagent] {
        var order: [String] = []
        var workers: [String: Subagent] = [:]
        for activity in activities {
            for worker in activity.workers {
                guard worker.parentConversationId == nil
                    || worker.parentConversationId == activity.parent.conversationId else { continue }
                if let previous = workers[worker.id] {
                    guard previous.parentRunId == worker.parentRunId,
                        previous.rootRunId == worker.rootRunId,
                        previous.conversationId == worker.conversationId else { continue }
                    let newerActivity = (RunStatusPresentation.timestamp(worker.lastActivityAt) ?? .distantPast)
                        >= (RunStatusPresentation.timestamp(previous.lastActivityAt) ?? .distantPast)
                    if worker.revision > previous.revision
                        || (worker.revision == previous.revision && newerActivity) {
                        // Equal versions can carry fresher joined Run status. Refreshes append
                        // newly read parents; keep that later snapshot and any known legacy name.
                        var canonical = worker
                        canonical.name = worker.name ?? previous.name
                        workers[worker.id] = canonical
                    } else if previous.name == nil, let name = worker.name {
                        var canonical = previous
                        canonical.name = name
                        workers[worker.id] = canonical
                    }
                } else {
                    order.append(worker.id)
                    workers[worker.id] = worker
                }
            }
        }
        return order.compactMap { workers[$0] }
    }
}

/// Only exact canonical message identities can supply an assignment's text/artifacts.
/// Missing history is never filled from the worker's current task or latest update.
struct SubagentAssignment: Identifiable {
    let run: RunDTO
    let instruction: [MessageContentItem]?
    let result: [MessageContentItem]?
    var id: String { run.id }

    /// The index summarizes the answer, while reasoning and tool details stay in activity.
    static func previewText(_ content: [MessageContentItem]?) -> String {
        (content ?? []).filter { $0.type == "text" }.compactMap(\.text)
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { !$0.isEmpty }.joined(separator: " ")
    }

    static func history(worker: Subagent, runs: [RunDTO], messages: [ChatMessage]) -> [Self] {
        var seen = Set<String>()
        return runs.filter {
            $0.conversationId == worker.conversationId
                && ($0.subagentId == nil || $0.subagentId == worker.id)
                && seen.insert($0.id).inserted
        }.map { run in
            func content(id: String?, isUser: Bool) -> [MessageContentItem]? {
                guard let id, let message = messages.first(where: {
                    ($0.backendMessageId ?? $0.id) == id && $0.isUser == isUser
                        && ($0.runId == nil || $0.runId == run.id)
                }) else { return nil }
                return message.content
            }
            return Self(run: run, instruction: content(id: run.triggerMessageId, isUser: true),
                result: content(id: run.resultMessageId, isUser: false))
        }
    }
}

struct SubagentActivitySummary: Equatable {
    let activeCount: Int
    let approvalCount: Int

    init(activities: [SubagentActivity], status: (Subagent) -> String = { $0.statusLabel }) {
        let workers = SubagentActivity.canonicalWorkers(in: activities)
        activeCount =
            workers.filter {
                [
                    "Working", "Queued", "Needs approval", "Confirming decision", "Waiting", "Stopping",
                    "Closing", "Paused for budget", "Paused for recovery",
                ].contains(status($0))
            }.count
        approvalCount = workers.filter { status($0) == "Needs approval" }.count
    }
}

struct SubagentDetail {
    let worker: Subagent
    let runs: [RunDTO]
    let messages: [Message]
    let recovery: RunRecoveryResponse?
}

/// A pending policy mutation must be reconciled by an authoritative read before Send.
enum DelegationWriteState {
    static func mark(chatId: String) {
        guard let prefix = AppConfig.accountStoragePrefix else { return }
        UserDefaults.standard.set(true, forKey: prefix + "delegation.pending." + chatId)
    }
    static func isPending(chatId: String) -> Bool {
        guard let prefix = AppConfig.accountStoragePrefix else { return false }
        return UserDefaults.standard.bool(forKey: prefix + "delegation.pending." + chatId)
    }
    static func clear(chatId: String) {
        guard let prefix = AppConfig.accountStoragePrefix else { return }
        UserDefaults.standard.removeObject(forKey: prefix + "delegation.pending." + chatId)
    }
}

/// Inspecting a child is navigation within the same chat, not leaving the call owner.
enum ChatInspectionNavigation {
    static func preservesCall(liveDetails: Bool, subagentParent: String?) -> Bool {
        liveDetails || subagentParent != nil
    }
}


/// Display-only ownership projection; canonical message and content order never change.
enum SubagentChatHistory {
    static func messages(for run: RunDTO, worker: Subagent, messages: [ChatMessage]) -> [ChatMessage] {
        guard run.conversationId == worker.conversationId,
              run.subagentId == nil || run.subagentId == worker.id else { return [] }
        return messages.filter { message in
            if let owned = message.runId { return owned == run.id }
            let id = message.backendMessageId ?? message.id
            return (message.isUser && id == run.triggerMessageId)
                || (!message.isUser && id == run.resultMessageId)
        }
    }

    static func presenting(_ messages: [ChatMessage], worker: Subagent, runs: [RunDTO]) -> [ChatMessage] {
        var seen = Set<String>()
        let reports = (worker.reports ?? []).filter { report in
            report.subagentId == worker.id && runs.contains {
                $0.id == report.childRunId && $0.parentRunId == report.parentRunId
                    && $0.conversationId == worker.conversationId
            }
        }
        let contentIds = Set(messages.flatMap { $0.content.compactMap(\.contentItemId) })
        func expand(_ item: MessageContentItem, in message: ChatMessage) -> [MessageContentItem] {
            guard item.type == "tool_invocation", item.functionName == "subagent_report",
                  item.status == "completed", item.pendingApproval == nil,
                  let value = item.displayResult?.objectValue?["value"]?.objectValue,
                  let report = reports.first(where: {
                      value["id"]?.stringValue == $0.id && value["childRunId"]?.stringValue == $0.childRunId
                          && value["parentRunId"]?.stringValue == $0.parentRunId
                          && value["subagentId"]?.stringValue == $0.subagentId
                          && (message.runId == nil || message.runId == $0.childRunId)
                  }), seen.insert(report.id).inserted else { return [item] }
            let marker = "subagent-progress-" + report.id
            if contentIds.contains(marker) { return [item] }
            return [item, MessageContentItem(type: "text", text: report.message, url: nil, contentItemId: marker)]
        }
        return messages.map { message in
            guard !message.isUser else { return message }
            var result = message
            result.content = message.content.flatMap { expand($0, in: message) }
            return result
        }
    }
}

/// Assignment index only; normal chat status presentation remains unchanged.
enum SubagentAssignmentStatus {
    static func outcome(_ run: RunDTO) -> String {
        if let error = run.errorMessage, !error.isEmpty { return error }
        switch run.status {
        case .completed: return "Result content unavailable."
        case .failed: return "No final result was saved."
        case .cancelled: return "Stopped before a final result was saved."
        case .queued: return "Waiting to start."
        case .running: return "Result will appear when the work finishes."
        }
    }
    static func tone(_ run: RunDTO) -> String {
        switch run.status {
        case .completed: return "success"
        case .failed: return "danger"
        case .cancelled: return "neutral"
        case .queued, .running: break
        }
        switch run.statusDetail {
        case "waiting_for_approval", "waiting_for_voice_context", "waiting_for_recovery", "waiting_for_budget", "cancelling": return "warning"
        case "waiting_for_workspace", "waiting_for_subagents": return "info"
        case nil, "": return run.status == .running ? "info" : "neutral"
        default: return "neutral"
        }
    }
    static func label(_ run: RunDTO) -> String {
        if run.status == .completed || run.status == .failed || run.status == .cancelled {
            return RunStatusPresentation.label(for: run)
        }
        switch run.statusDetail {
        case "queued_subagent", "queued_backpressure": return "Queued"
        case "waiting_for_subagents": return "Waiting for subagents"
        default: return RunStatusPresentation.label(for: run)
        }
    }
}

extension Subagent {
    var statusLabel: String {
        if state != "open" { return state.capitalized }
        let status = currentRunId == nil ? latestRunStatus : currentRunStatus
        let detail = currentRunId == nil ? latestRunStatusDetail : currentRunStatusDetail
        if status == "failed" { return "Needs attention" }
        if status == "completed" { return "Completed" }
        if status == "cancelled" { return "Stopped" }
        if currentRunId == nil {
            return latestRunId != nil && (status == "queued" || detail == "queued_subagent")
                ? "Queued" : "Ready"
        }
        if detail == "waiting_for_approval" { return "Needs approval" }
        if status == "queued" || detail == "queued_subagent" { return "Queued" }
        if detail == "waiting_for_subagents" { return "Waiting" }
        if detail == "waiting_for_budget" { return "Paused for budget" }
        if detail == "waiting_for_recovery" { return "Paused for recovery" }
        return "Working"
    }
    var needsAttention: Bool { ["Needs approval", "Needs attention", "Paused for budget", "Paused for recovery"].contains(statusLabel) }
    func retentionNotice(status: String, compact: Bool = false) -> String? {
        guard state == "open" else { return nil }
        let available = ["Completed", "Ready", "Stopped", "Needs attention"].contains(status)
        if compact {
            return available ? "Available for follow-up" : "Available for follow-up after this assignment"
        }
        return available
            ? "Retained in this conversation and available for another assignment."
            : "Reusable in this conversation after the current assignment."
    }
    func inspectionStatus(recovery: RunRecoveryResponse?, acknowledgment: RunApprovalAcknowledgment?)
        -> String
    {
        guard let recovery, recovery.runId == (currentRunId ?? latestRunId) else { return statusLabel }
        if state == "open", currentRunId == recovery.runId, recovery.status == .running,
            let pending = recovery.pendingApproval, pending.status == .pending,
            acknowledgment?.runId == recovery.runId,
            acknowledgment?.approvalRequestId == pending.approvalRequestId
        {
            return "Confirming decision"
        }
        var observed = self
        let detail =
            recovery.statusDetail == "waiting_for_approval" && recovery.pendingApproval?.status != .pending
            ? nil : recovery.statusDetail
        if currentRunId != nil {
            observed.currentRunStatus = recovery.status.rawValue
            observed.currentRunStatusDetail = detail
        } else {
            observed.latestRunStatus = recovery.status.rawValue
            observed.latestRunStatusDetail = detail
        }
        return observed.statusLabel
    }
    var title: String {
        name?.trimmingCharacters(in: .whitespacesAndNewlines).nilIfEmpty
            ?? task?.trimmingCharacters(in: .whitespacesAndNewlines).nilIfEmpty
            ?? "Subagent"
    }

    /// Old workers remain identifiable without treating their assignment as a name.
    var displayName: String {
        name.flatMap(Self.validatedName) ?? "Worker \(id.prefix(6).uppercased())"
    }

    var taskSummary: String? {
        guard let task = task?.trimmingCharacters(in: .whitespacesAndNewlines).nilIfEmpty,
            task != title
        else { return nil }
        return task
    }

}

private extension String {
    var nilIfEmpty: String? { isEmpty ? nil : self }
}
