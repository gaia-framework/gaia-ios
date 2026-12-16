import Foundation

/// A read never advances the owner's checkpoint. Always keep the returned scope and revision together.
public struct ActivityContinuity: Sendable {
    public let scope: InsightScope
    public let briefing: ActivityBriefing
}

public enum AssignmentAlerts: String, Codable, CaseIterable, Sendable {
    case inbox, important, all
}

public struct ActivityBriefing: Decodable, Sendable {
    public struct Item: Decodable, Identifiable, Sendable {
        public let id: String
        public let source: String
        public let sourceId: String
        public let title: String
        public let detail: String
        public let status: String
        public let updatedAt: String
        public let reason: String
        public let needsYou: Bool
        public let conversationId: String?
    }

    public struct Goal: Decodable, Identifiable, Sendable {
        public let id: String
        public let title: String
        public let milestones: [String]
        public let completed: Int
        public let targetAt: String?
        public let status: String
        public let assignmentIds: [String]
        public let next: String?
    }

    public struct Routine: Decodable, Identifiable, Sendable {
        public let id: String
        public let title: String
        public let steps: [String]
        public let uses: Int
    }

    public struct Lesson: Decodable, Identifiable, Sendable {
        public let id: String
        public let title: String
        public let detail: String
        public let assignmentId: String
        public let createdAt: String
    }

    public struct Suggestion: Decodable, Sendable {
        public let title: String
        public let detail: String
        public let assignmentId: String
    }

    /// The plan is editable. It carries no grant to run steps or make changes.
    public struct Plan: Decodable, Identifiable, Sendable {
        public let id: String
        public let title: String
        public let steps: [String]
        public let explanation: [String]
        public let preserved: [String]
        public let removed: [String]
        public let permission: DelegationPermission
        public let goalId: String?
        public let sourceId: String?
        public let revision: Int?
        public let changeLimit: Int?
    }

    public let revision: Int
    public let asOf: String
    public let since: String?
    public let partial: [String]
    public let total: Int
    public let items: [Item]
    public let alerts: AssignmentAlerts
    public let learning: Bool
    public let goals: [Goal]
    public let routines: [Routine]
    public let lessons: [Lesson]
    public let suggestions: [Suggestion]
    public let plan: Plan?
    public let proposalId: String?
}

public enum ActivityPlanSource: Sendable {
    case objective(String, milestones: [String] = [])
    case goal(id: String)
    case routine(id: String)
    case replan(Delegation)
}

public enum ActivityGoalChange: String, Sendable {
    case pause, resume, finish, advance
    case delete = "deleteGoal"
}

public enum ActivityContinuityAction: Sendable {
    case seen
    case settings(alerts: AssignmentAlerts, learning: Bool)
    case objective(title: String, milestones: [String], targetAt: Date? = nil)
    case goal(ActivityGoalChange, id: String)
    case saveRoutine(from: Delegation, title: String)
    case deleteRoutine(id: String)
    case forget(lessonId: String)
    case plan(ActivityPlanSource)
    case propose(planId: String, title: String, steps: [String])
    case discard(planId: String)
}

public extension Delegation {
    /// The server rechecks evidence and rejects changes when reconciliation is required.
    var canPlanNextSteps: Bool {
        ["paused", "completed", "stopped", "failed", "expired"].contains(item.status) &&
            !steps.contains { step in
                step.status == "uncertain" ||
                    (step.authorizedAt != nil && !["verified", "confirmed"].contains(step.status))
            }
    }

    var canSaveRoutine: Bool {
        item.status == "completed" && !item.needsYou && !steps.isEmpty &&
            steps.allSatisfy { ["verified", "confirmed"].contains($0.status) }
    }
}
