import Foundation

public struct CodeCapabilities: Decodable, Sendable {
    public struct Target: Decodable, Identifiable, Sendable {
        public let id: String
        public let name: String
        public let branch: String
        public let host: String
        public let shell: Bool?
        public let agentDebug: Bool?
        public let autoApproveTools: [String]?
        public let interactive: Bool?
        public let local: Bool?
        public let accessModes: [String]?
        public let baseBranches: [String]?
        public let relatedTargetIds: [String]?
        public let githubRepository: String?
        public let githubAccount: Bool?
        public let githubAccess: String?
    }

    public let enabled: Bool
    public let version: Int
    public let canCreate: Bool
    public let chatDelegation: Bool?
    public let chatTasks: Bool?
    public let chatTaskPolicy: String?
    /// Unknown or missing consent policies cannot authorize task management.
    public var canManageChatTasks: Bool {
        available && canCreate && chatTasks == true && (chatTaskPolicy == "confirm" || chatTaskPolicy == "automatic")
    }
    public let repositoryOptional: Bool?
    public let managedRepositories: Bool?
    public let webOrigin: String?
    public var allowsChat: Bool { available && canCreate && repositoryOptional == true }
    public var canManageRepositories: Bool { available && canCreate && managedRepositories == true }
    public var canStartSession: Bool { canCreate && (allowsChat || !targets.isEmpty || canManageRepositories) }
    public let canReview: Bool
    public let targets: [Target]
    public let canPair: Bool?
    /// Opaque comparison value for paired clients. Never use this as a credential.
    public let draftScope: String?
    public let interactive: Bool?
    public let actions: [String]?
    public let customBranches: Bool?
    public let reviewScopes: Bool?
    public let projects: Bool?
    public let failureRecovery: Bool?
    public let renameSessions: Bool?
    public let questions: Bool?
    public let groupedQuestions: Bool?
    public let toolApprovals: Bool?
    public let sessionPermissions: Bool?
    public let linkedChecks: Bool?
    public let checkBatches: Bool?
    public let ranges: Bool?
    public let mergePreview: Bool?
    public let rebase: Bool?
    public let extensions: [CodeExtension]?
    public let archive: Bool?
    public let sideChat: Bool?
    public let model: String?
    public let models: [String]?
    public let mediaInputs: [String: [String]]?
    public let delegationModes: [String]?
    public let agentEdits: Bool?
    public let localAgentEdits: Bool?
    public let sharedAgentEdits: Bool?
    public let browserSessions: Bool?
    public let reasoningEfforts: [String: [String]]?
    public let turnModels: Bool?
    public let steering: Bool?
    public let worktreeStatus: Bool?
    public let ci: Bool?
    public let routines: Bool?
    public let workflows: Bool?

    public var supportsWorkflows: Bool { supportsRoutines && workflows == true }

    public var supportsRoutines: Bool { available && canCreate && routines == true }

    /// Target IDs are opaque. Swift String equality considers distinct Unicode
    /// encodings equivalent, while the host matches the original bytes.
    public func target(id: String?) -> Target? {
        guard let id, !id.isEmpty else { return nil }
        var match: Target?
        for candidate in targets where candidate.id.utf8.elementsEqual(id.utf8) {
            guard match == nil else { return nil }
            match = candidate
        }
        return match
    }

    public func supportsHostedChecks(_ task: CodeSession) -> Bool {
        available && canReview && ci == true && task.github == true && task.pushed?.isEmpty == false
    }

    public func verifiesWorktree(_ session: CodeSession) -> Bool {
        worktreeStatus == true && session.state == "review" && canReview && session.review != nil
            && target(id: session.targetId)?.local == true
    }

    public var selectableTurnModels: [String] {
        guard available, canCreate, turnModels == true else { return [] }
        let choices = selectableModels
        return choices.count > 1 ? choices : []
    }

    public var selectableModels: [String] {
        var seen = Set<String>()
        return (models ?? []).filter {
            !$0.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty && seen.insert($0).inserted
        }
    }

    public var available: Bool { enabled && version == 1 && (canCreate || canReview) }

    public func allows(_ action: CodeAction, for session: CodeSession) -> Bool {
        if session.accessMode == "read" && action != .comment { return false }
        guard available, canReview, session.version > 0, actions?.contains(action.rawValue) == true else {
            return false
        }
        if action.requiresPairing {
            guard interactive == true, session.state == "blocked" else { return false }
            if action == .snapshot { return session.review == nil && session.interruptedBase?.isEmpty == false }
            return session.review?.revision.isEmpty == false
        }
        if action == .rerun, session.checkConfigured == false { return false }
        if action == .rerun, session.state == "failed" {
            return failureRecovery == true && session.hasRetryEvidence && target(id: session.targetId) != nil
        }
        guard session.state == "review", session.review?.revision.isEmpty == false else { return false }
        switch action {
        case .push, .draft, .ready, .merge, .commit:
            guard let review = session.review, review.hasVerifiedChanges,
                  session.mergedSha == nil, session.queuedPrompt?.isEmpty != false else { return false }
            if action == .commit {
                return !review.diff.isEmpty && review.files?.isEmpty != true && session.commitRevision != review.revision
            }
            return permitsPublication(action, for: session, revision: review.revision)
        case .rerun, .comment: return true
        case .snapshot, .recover: return false
        }
    }

    private func permitsPublication(_ action: CodeAction, for session: CodeSession, revision: String) -> Bool {
        guard let sha = session.commitSha, !sha.isEmpty,
              session.destination?.isEmpty == false, session.commitRevision == revision else { return false }
        if session.github != true {
            return action == .push && session.pushed != sha
        }
        // A mixed account catalog alone never grants a paired client GitHub access.
        if let allowed = session.githubActions {
            guard allowed.contains(action.rawValue), !session.branch.isEmpty else { return false }
        } else if interactive == true || action == .ready || action == .merge {
            return false
        }
        if action == .push { return session.pushed != sha }
        guard session.pushed == sha else { return false }
        if action == .draft { return session.pullRequest == nil }
        guard session.githubPullRequestURL != nil else { return false }
        return action == .ready ? session.pullRequestReady != true : session.pullRequestReady == true
    }

    /// A follow-up uses the task grant, independently of interactive shell access.
    public func allowsQueue(_ session: CodeSession) -> Bool {
        session.canQueue && allowsTaskWrite(session)
    }

    public func allowsSteer(_ session: CodeSession) -> Bool {
        steering == true && session.canSteer && allowsTaskWrite(session)
    }

    private func allowsTaskWrite(_ session: CodeSession) -> Bool {
        guard available, canCreate else { return false }
        guard let id = session.targetId else { return targets.isEmpty }
        return target(id: id) != nil
    }

    public func allowsEditing(_ session: CodeSession) -> Bool {
        guard session.accessMode != "read" else { return false }
        guard available, interactive == true, session.version > 0, session.state == "review" else { return false }
        // Legacy single-workspace catalogs did not return target IDs.
        guard let id = session.targetId else { return targets.isEmpty }
        guard let grant = target(id: id) else { return false }
        return grant.interactive != false
    }

    /// Device-backed checkouts only accept the approved test command via rerun.
    /// Unknown targets must never fall back to the single-command endpoint.
    public func allowsCommand(_ session: CodeSession) -> Bool {
        guard allowsEditing(session), let grant = target(id: session.targetId) else { return false }
        return grant.local != true
    }

    public func allowsAgentDebug(targetId: String?, task: CodeSession? = nil) -> Bool {
        guard task?.accessMode != "read" else { return false }
        guard available, canCreate, let targetId, target(id: targetId)?.agentDebug == true
        else { return false }
        guard let task else { return true }
        return task.targetId?.utf8.elementsEqual(targetId.utf8) == true
            && task.canContinue && task.queuedPrompt?.isEmpty != false
    }

    public func approvalTools(for targetId: String?) -> [String] {
        guard available, canCreate, sessionPermissions == true,
              let names = target(id: targetId)?.autoApproveTools else { return [] }
        var seen = Set<String>()
        return names.filter { !$0.isEmpty && $0.allSatisfy { !$0.isWhitespace } && seen.insert($0).inserted }
    }

    public func allowsShell(_ session: CodeSession) -> Bool {
        // Local agents can supply a copy to an approved sandbox. The grant
        // never enables arbitrary commands on the originating machine.
        guard allowsEditing(session), let grant = target(id: session.targetId) else { return false }
        return grant.shell == true && (grant.local != true || grant.interactive == true)
    }
}
