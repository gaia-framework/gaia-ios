import GaiaSDK
import Foundation

protocol SubagentServing {
    var authorizationGeneration: UUID? { get }
    func approvalDecisionScope() async throws -> VoiceApprovalDecisionScope
    func approvalRecovery(runId: String) async throws -> RunRecoveryResponse
    func listActivities(conversationId: String) async throws -> [SubagentActivity]
    func activity(conversationId: String, parentRunId: String) async throws -> SubagentActivity
    func detail(id: String) async throws -> SubagentDetail
    func followUp(id: String, text: String, operationKey: String) async throws -> RunDTO
    func followUpForParent(id: String, text: String, operationKey: String, parentRunId: String) async throws
        -> RunDTO
    func close(id: String) async throws -> Subagent
}

extension SubagentServing {
    func followUpForParent(id: String, text: String, operationKey: String, parentRunId _: String) async throws
        -> RunDTO
    {
        try await followUp(id: id, text: text, operationKey: operationKey)
    }
    var authorizationGeneration: UUID? { nil }
    func approvalDecisionScope() async throws -> VoiceApprovalDecisionScope {
        throw VoiceProtocolError.incompatible
    }
    func approvalRecovery(runId _: String) async throws -> RunRecoveryResponse {
        throw VoiceProtocolError.incompatible
    }
}

final class SubagentsService: SubagentsClient, SubagentServing, @unchecked Sendable {
    let teams: AgentTeamsClient
    private let runs: RunsService
    private let cacheLock = NSLock()
    private var settled: [String: SubagentActivity] = [:]
    init(apiClient: APIClient, runs: RunsService) {
        self.teams = apiClient.agentTeams
        self.runs = runs
        super.init(apiClient: apiClient)
    }
    var authorizationGeneration: UUID? { runs.authorizationGeneration }
    func approvalDecisionScope() async throws -> VoiceApprovalDecisionScope {
        try await runs.approvalDecisionScope()
    }
    func approvalRecovery(runId: String) async throws -> RunRecoveryResponse {
        try await runs.getRunRecovery(runId)
    }

    func activity(conversationId: String, parentRunId: String) async throws -> SubagentActivity {
        let parent = try await runs.getRun(parentRunId)
        guard parent.id == parentRunId, parent.conversationId == conversationId, parent.subagentId == nil
        else {
            throw VoiceProtocolError.incompatible
        }
        return try await readActivity(parent: parent)
    }
    private func readActivity(parent: RunDTO) async throws -> SubagentActivity {
        if [.completed, .failed, .cancelled].contains(parent.status),
            let cached = cacheLock.withLock({ settled[parent.id] })
        {
            return SubagentActivity(parent: parent, workers: cached.workers, team: cached.team, teamMode: cached.teamMode)
        }
        var team: AgentTeamSummary?
        var teamMode = false
        var workers: [Subagent] = []
        var cursor: String?
        var seen = Set<String>()
        repeat {
            let response = try await list(parentRunId: parent.id, cursor: cursor)
            guard
                response.subagents.allSatisfy({
                    $0.parentConversationId.map { $0 == parent.conversationId }
                        ?? ($0.parentRunId == parent.id)
                })
            else { throw VoiceProtocolError.incompatible }
            if cursor == nil {
                team = response.team
                teamMode = response.teamMode == true || team != nil
            }
            workers.append(contentsOf: response.subagents)
            cursor = response.nextCursor.flatMap { $0.isEmpty ? nil : $0 }
            if let cursor, !seen.insert(cursor).inserted { throw VoiceProtocolError.incompatible }
        } while cursor != nil
        let value = SubagentActivity(parent: parent, workers: workers, team: team, teamMode: teamMode)
        if [.completed, .failed, .cancelled].contains(parent.status),
            workers.allSatisfy({ $0.state == "closed" })
        {
            cacheLock.withLock {
                if settled.count >= 512 { settled.removeAll() }
                settled[parent.id] = value
            }
        }
        return value
    }
    func listActivities(conversationId: String) async throws -> [SubagentActivity] {
        // Filter delegated parents on the server before the existing 200-Run boundary.
        let parents = try await runs.listRuns(conversationId: conversationId, hasSubagents: true)
        var activities: [SubagentActivity] = []
        for parent in parents where parent.conversationId == conversationId && parent.subagentId == nil {
            try Task.checkCancellation()
            let value = try await readActivity(parent: parent)
            if value.teamMode || !value.workers.isEmpty { activities.append(value) }
        }
        return activities
    }
    func detail(id: String) async throws -> SubagentDetail {
        let worker = try await get(id: id)
        guard worker.id == id else { throw VoiceProtocolError.incompatible }
        var history: [RunDTO] = []
        var cursor: String?
        var seen = Set<String>()
        repeat {
            let response = try await self.history(id: id, cursor: cursor)
            guard
                response.runs.allSatisfy({
                    $0.conversationId == worker.conversationId
                        && ($0.subagentId == nil || $0.subagentId == id)
                })
            else {
                throw VoiceProtocolError.incompatible
            }
            history.append(contentsOf: response.runs)
            cursor = response.nextCursor.flatMap { $0.isEmpty ? nil : $0 }
            if let cursor, !seen.insert(cursor).inserted { throw VoiceProtocolError.incompatible }
        } while cursor != nil
        let messages = try await messages(conversationId: worker.conversationId)
        let runId = worker.currentRunId ?? worker.latestRunId
        let recovery: RunRecoveryResponse?
        if let runId { recovery = try await runs.getRunRecovery(runId) } else { recovery = nil }
        if let recovery {
            guard recovery.runId == runId, recovery.conversationId == worker.conversationId else {
                throw VoiceProtocolError.incompatible
            }
        }
        return SubagentDetail(worker: worker, runs: history, messages: messages, recovery: recovery)
    }
}
