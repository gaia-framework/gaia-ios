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
    }

    public let enabled: Bool
    public let version: Int
    public let canCreate: Bool
    public let canReview: Bool
    public let targets: [Target]
    public let canPair: Bool?
    /// Opaque comparison value for paired clients. Never use this as a credential.
    public let draftScope: String?
    public let interactive: Bool?
    public let actions: [String]?
    public let reviewScopes: Bool?
    public let projects: Bool?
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

    public func supportsHostedChecks(_ task: CodeSession) -> Bool {
        available && canReview && ci == true && task.github == true && task.pushed?.isEmpty == false
    }

    public func verifiesWorktree(_ session: CodeSession) -> Bool {
        worktreeStatus == true && session.state == "review" && canReview && session.review != nil
            && targets.contains { $0.id == session.targetId && $0.local == true }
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
        guard available, canReview, session.version > 0, actions?.contains(action.rawValue) == true else {
            return false
        }
        if action.requiresPairing {
            guard interactive == true, session.state == "blocked" else { return false }
            if action == .snapshot { return session.review == nil && session.interruptedBase?.isEmpty == false }
            return session.review?.revision.isEmpty == false
        }
        guard session.state == "review", session.review?.revision.isEmpty == false else { return false }
        switch action {
        case .push, .draft, .commit:
            guard let review = session.review, review.hasVerifiedChanges,
                  session.queuedPrompt?.isEmpty != false else { return false }
            if action == .commit {
                return !review.diff.isEmpty && review.files?.isEmpty != true && session.commitRevision != review.revision
            }
            guard let sha = session.commitSha, !sha.isEmpty,
                  session.destination?.isEmpty == false, session.commitRevision == review.revision else { return false }
            // The action catalog spans all granted targets. A local publish
            // grant must never imply GitHub publication for another target.
            if session.github == true && interactive == true { return false }
            if action == .push { return session.pushed != sha }
            return session.github == true && session.pushed == sha && session.pullRequest == nil
        case .rerun, .comment: return true
        case .snapshot, .recover: return false
        }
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
        guard let target = session.targetId else { return targets.isEmpty }
        return !target.isEmpty && targets.contains { $0.id.utf8.elementsEqual(target.utf8) }
    }

    public func allowsEditing(_ session: CodeSession) -> Bool {
        guard available, interactive == true, session.version > 0, session.state == "review" else { return false }
        // Legacy single-workspace catalogs did not return target IDs.
        guard let id = session.targetId else { return targets.isEmpty }
        let matches = targets.filter { $0.id == id }
        return !id.isEmpty && matches.count == 1 && matches[0].interactive != false
    }

    /// Device-backed checkouts only accept the approved test command via rerun.
    /// Unknown targets must never fall back to the single-command endpoint.
    public func allowsCommand(_ session: CodeSession) -> Bool {
        guard allowsEditing(session), let target = targets.first(where: { $0.id == session.targetId })
        else { return false }
        return target.local != true
    }

    public func allowsAgentDebug(targetId: String?, task: CodeSession? = nil) -> Bool {
        guard available, canCreate, let targetId, !targetId.isEmpty,
            targets.contains(where: { $0.id == targetId && $0.agentDebug == true })
        else { return false }
        guard let task else { return true }
        return task.targetId == targetId && task.canContinue && task.queuedPrompt?.isEmpty != false
    }

    public func approvalTools(for targetId: String?) -> [String] {
        guard available, canCreate, sessionPermissions == true, let targetId, !targetId.isEmpty else { return [] }
        let matches = targets.filter { $0.id.utf8.elementsEqual(targetId.utf8) }
        guard matches.count == 1, let names = matches[0].autoApproveTools else { return [] }
        var seen = Set<String>()
        return names.filter { !$0.isEmpty && $0.allSatisfy { !$0.isWhitespace } && seen.insert($0).inserted }
    }

    public func allowsShell(_ session: CodeSession) -> Bool {
        // Local agents can supply a copy to an approved sandbox. The grant
        // never enables arbitrary commands on the originating machine.
        allowsEditing(session) && targets.contains { target in
            target.id == session.targetId && target.shell == true
                && (target.local != true || target.interactive == true)
        }
    }
}
