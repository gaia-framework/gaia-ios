import Foundation

public extension CodeSession {
    /// Opaque IDs distinguish two failures on the same worktree revision.
    struct Failure: Decodable, Sendable {
        public let id: String
        public let phase: String
        public let outcome: String
        public let retryCheck: Bool
        public let revision: String?
    }

    var currentFailure: Failure? {
        guard state == "failed" || state == "review", let failure, !failure.id.isEmpty else { return nil }
        return failure
    }

    func acknowledged(in assignment: CodeProjects.Assignment?) -> Bool {
        guard let assignment, assignment.sessionId.utf8.elementsEqual(id.utf8),
              let stored = assignment.acknowledgedFailureId, let currentFailure else { return false }
        return stored.utf8.elementsEqual(currentFailure.id.utf8)
    }

    /// Summary rows can carry the failure signal without the full review checks.
    var hasFailedChecks: Bool {
        guard state == "review" else { return false }
        return attentionReason == "failure" || review?.checkStatus == .failed
            || (currentFailure?.phase == "verification" && currentFailure?.outcome == "failed")
    }

    func needsAttention(in assignment: CodeProjects.Assignment?) -> Bool {
        guard !["stopped", "stopping", "cancelled", "canceled"].contains(state) else { return false }
        if state == "blocked" || ["question", "approval", "blocked"].contains(attentionReason ?? "") { return true }
        if state == "running", question != nil || approval != nil { return true }
        if state == "review", question != nil { return true }
        if attentionReason == "none" { return false }
        let alert = attentionReason == "failure" || state == "failed" || currentFailure != nil
            || hasFailedChecks
        return alert && !acknowledged(in: assignment)
    }

    var hasSavedChanges: Bool {
        guard let review, !review.revision.isEmpty else { return false }
        return !review.diff.isEmpty || review.files?.isEmpty == false
    }

    var hasRetryEvidence: Bool {
        guard state == "failed", let currentFailure, currentFailure.retryCheck,
              currentFailure.phase == "verification", currentFailure.outcome == "incomplete",
              let revision = currentFailure.revision, !revision.isEmpty, let review,
              revision.utf8.elementsEqual(review.revision.utf8), queuedPrompt?.isEmpty != false,
              question == nil, approval == nil, attentionReason == "failure" else { return false }
        return true
    }
}
