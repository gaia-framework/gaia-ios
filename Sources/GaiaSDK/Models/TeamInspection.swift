import Foundation

/// A conversation turn only carries counts. Open the run for the retained team history.
public struct TeamTurnSummary: Decodable, Sendable {
    public let status: String
    public let tasks, accepted, attempts: Int
}

/// The owner's inspection snapshot. Never encode this as an evaluation sample.
/// Timestamps are ISO 8601. Absent durations and usage records are unknown.
public struct TeamInspection: Decodable, Sendable {
    public let status: String
    public let tasks, accepted, attempts: Int
    public let partial: Bool
    public let startedAt, finishedAt: String?
    public let peakConcurrentAttempts: Int?
    public let allowances: [Allowance]
    public let assignments: [Assignment]
    public let messages: [Message]

    /// Configured reservation limits. These do not measure settled provider charges.
    public struct Allowance: Decodable, Sendable {
        public let resource: String
        public let limit, used, remaining: Int
    }

    public struct Assignment: Decodable, Sendable {
        public let key, role, state: String
        public let dependsOn: [String]
        public let dependencyWaitMs: Int?
        public let attempts: [Attempt]
        /// A decision can precede assignment, or several decisions can refer to the same attempt.
        public let reviews: [Review]?
    }

    public struct Review: Decodable, Sendable {
        public let decision, decidedAt, actor: String
        public let attempt: Int?
    }

    public struct Attempt: Decodable, Sendable {
        public let attempt: Int
        /// Match this exact run in the execution tree for model and direct usage.
        public let childRunId, status: String
        /// Plan-local worker ordinal and role at admission. The task's current role may have changed.
        public let worker: Int?
        public let role: String?
        public let admittedAt, completedAt, decision, decidedAt: String?
        public let reviewWaitMs, approvalWaitMs: Int?
        public let pendingApproval: Bool?
        /// This attempt was started in response to a revision request.
        public let revisionRequested: Bool
    }

    /// Inbox retrieval is observable. Whether a worker acted on a message is unknown.
    public struct Message: Decodable, Sendable {
        public let senderRunId, recipientRunId, queuedAt: String
        public let retrievedAt: String?
        public let status: String
    }
}
