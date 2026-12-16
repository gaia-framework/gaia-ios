import Foundation

/// Owner-scoped snapshots. Receipt counts do not establish delivery to a physical device.
public struct DelegationMetrics: Decodable, Sendable {
    public let pendingNotifications: Int
    public let oldestPendingSeconds: Int
    public let retries: Int
    public let duplicateChangesBlocked: Int
    public let completed: Int
    public let failed: Int
    public let uncertain: Int
}

public struct DelegationCapabilities: Decodable, Sendable {
    public let enabled: Bool
    public let mode: String
    public let context: Bool
    public let maxSteps: Int
    public let frozen: Bool?
    public let policyRevision: Int?
    public let reminders: Bool?
    public let selectedReminders: Bool?
    public let drafts: Bool?
    public let workflows: Bool?
    public let releases: Bool?
    public let releaseActions: [String]?
    public let resolverAvailable: Bool?
    public let contextAvailable: Bool?
    public let contextAllowed: Bool?
    public let dailyChangeLimit: Int?
    public let dailyChangesUsed: Int?
    public let ownerDailyLimit: Int?
    public let metrics: DelegationMetrics?

    public var effectiveDailyLimit: Int? {
        guard let ceiling = dailyChangeLimit else { return nil }
        return min(ceiling, ownerDailyLimit ?? ceiling)
    }

    public var canManagePolicy: Bool {
        enabled && mode == "execute" && frozen != nil && (policyRevision ?? -1) >= 0
    }

    public func permitsApproval(_ kind: String) -> Bool {
        guard canManagePolicy, frozen == false else { return false }
        switch kind {
        case "workflow": return workflows == true
        case "remind": return reminders == true
        case "draft-pr": return drafts == true
        default: return Delegation.releaseOperations.contains(kind) && releaseActions?.contains(kind) == true
        }
    }

    public func permitsRelease(_ proposal: Delegation) -> Bool {
        guard permissions.contains(.release), proposal.canAuthorizeRelease, proposal.steps.count <= maxSteps else {
            return false
        }
        return proposal.steps.filter(\.changesRepository).allSatisfy { permitsApproval($0.kind) }
    }

    /// An unrecognized rollout mode must never imply a grant.
    public var permissions: [DelegationPermission] {
        guard enabled, maxSteps > 0 else { return [] }
        switch mode {
        case "observe": return [.track]
        case "prepare": return [.track, .prepare]
        case "execute":
            var levels: [DelegationPermission] = [.track, .prepare, .review]
            if selectedReminders == true && permitsApproval("remind") { levels.append(.selected) }
            if releases == true && Delegation.repositoryOperations.contains(where: permitsApproval) {
                levels.append(.release)
            }
            return levels
        default: return []
        }
    }
}

public enum ActivitySection: String, CaseIterable, Sendable { case now, monitoring, history }

public struct ActivitySummary: Decodable, Sendable {
    public let needsYou: Int
    public let active: Int
    public let partial: [String]
    public let asOf: String
}

public struct DelegationAppointments: Decodable, Sendable {
    public struct Item: Decodable, Identifiable, Sendable {
        public let label: String
        public let title: String
        public let startsAt: String
        public var id: String { label }

        /// Only a matching calendar reference can cross from this picker into a plan.
        public var validReference: Bool {
            let parts = label.components(separatedBy: " ")
            guard parts.count == 4, parts[0] == "appointment", parts[3] == startsAt,
                  !label.contains(where: { $0.isNewline }), label.utf16.count <= 240,
                  let revision = Int(parts[2]), revision > 0, String(revision) == parts[2],
                  parts[2].count <= 15 else { return false }
            let key = parts[1]
            return UUID(uuidString: key) != nil ||
                (key.utf8.count == 43 && key.allSatisfy { $0.isASCII && ($0.isLetter || $0.isNumber || $0 == "-" || $0 == "_") })
        }
    }

    public let items: [Item]
    public let incomplete: Bool
}

public struct ActivityPage: Decodable, Sendable {
    public let items: [ActivityItem]
    public let nextCursor: String?
    public let asOf: String
    public let needsYou: Int
    public let active: Int
    public let partial: [String]
}

public struct ActivityItem: Decodable, Identifiable, Hashable, Sendable {
    public let id: String
    public let source: String
    public let sourceId: String
    public let title: String
    public let status: String
    public let detail: String
    public let updatedAt: String
    public let revision: Int
    public let actions: [String]
    public let needsYou: Bool
    public let conversationId: String?
    public let projectId: String?
    public let assistantId: String?
    public let nextCheckAt: String?
    public let done: Int?
    public let total: Int?
    public let changeLimit: Int?
    public let changesUsed: Int?

    public var scope: InsightScope { .init(projectId: projectId, assistantId: assistantId) }
}

public enum DelegationPermission: String, Codable, Sendable { case track, prepare, review, selected, release }
public enum DelegationCommand: String, Codable, Sendable {
    case start, authorize, pause, resume, stop, check, confirm, approve, reject
    case audit, acknowledge
    case wrongResult = "wrong_result"
    case alreadyResolved = "already_resolved"
    case badTiming = "bad_timing"
    case wrongContext = "wrong_context"

    public var isFeedback: Bool {
        switch self {
        case .wrongResult, .alreadyResolved, .badTiming, .wrongContext: return true
        default: return false
        }
    }
}

public struct DelegationRevision: Codable, Equatable, Sendable {
    public let id: String
    public let revision: Int

    public init(_ assignment: Delegation) {
        id = assignment.id
        revision = assignment.item.revision
    }
}

public struct DelegationDraft: Encodable, Sendable {
    public var replaces: DelegationRevision?
    public var changeLimit: Int?
    public var objective: String
    public var permission: DelegationPermission
    public var steps: [String]
    public var expiresAt: String?
    public var goalId: String?
    public var projectId: String?
    public var assistantId: String?

    public init(objective: String, permission: DelegationPermission = .track, steps: [String] = [],
                expiresAt: String? = nil, goalId: String? = nil, scope: InsightScope = .personal, changeLimit: Int? = nil) {
        self.changeLimit = changeLimit
        self.objective = objective
        self.permission = permission
        self.steps = steps
        self.expiresAt = expiresAt
        self.goalId = goalId
        self.projectId = scope.projectId
        self.assistantId = scope.assistantId
    }
}

public struct Delegation: Decodable, Identifiable, Sendable {
    public struct Step: Decodable, Sendable {
        public let label: String
        public let kind: String
        public let status: String
        public let detail: String
        public let verifiedAt: String?
        public let version: Int?
        public let executionId: String?
        public let authorizedAt: String?
        public let dependsOn: [Int]?
        public let patch: String?

        private var boundedPatch: String? {
            guard let patch, patch.utf8.count <= 128 * 1024,
                  !patch.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return nil }
            return patch
        }

        public var verifiedPatch: String? {
            kind == "patch" && status == "verified" ? boundedPatch : nil
        }

        /// Render for the exact proposed write even when the source preparation is already verified.
        public var proposedPatch: String? { kind == "apply-patch" ? boundedPatch : nil }

        public var changesRepository: Bool { Delegation.repositoryOperations.contains(kind) }

        private var matchesCommand: Bool {
            guard !label.contains(where: \.isNewline), label.utf16.count <= 512 else { return false }
            var command = label[...]
            if command.hasPrefix("after "), let separator = command.range(of: ": ") {
                command = command[separator.upperBound...]
            }
            return command.hasPrefix(kind + " ")
        }

        fileprivate var canReviewOperation: Bool {
            guard changesRepository, status == "pending", executionId == nil, authorizedAt == nil,
                  matchesCommand, !detail.isEmpty else { return false }
            return kind != "apply-patch" || proposedPatch != nil
        }
    }

    public static let releaseOperations = ["branch", "apply-patch", "merge", "tag", "draft-release", "publish", "dispatch", "rerun"]
    public static let repositoryOperations = releaseOperations + ["draft-pr"]
    public static let releaseChecks = ["wait", "workspace", "pr", "npm", "release", "consumer", "checks",
                                       "asset", "lock", "artifact", "ready", "merged", "sync", "published",
                                       "build", "dependency", "patch", "provenance"]

    public var canAuthorizeRelease: Bool {
        guard permission == "release", item.status == "proposed", replaces == nil,
              steps.contains(where: \.changesRepository) else { return false }
        return steps.allSatisfy { step in
            if step.changesRepository { return step.canReviewOperation }
            return Self.releaseChecks.contains(step.kind) && step.status == "pending"
                && step.authorizedAt == nil && step.executionId == nil
        }
    }

    public struct Event: Decodable, Sendable {
        public let at: String
        public let message: String
    }

    public let item: ActivityItem
    public let objective: String
    public let permission: String
    public let expiresAt: String
    public let steps: [Step]
    public let events: [Event]
    public let result: String?
    public let goalId: String?
    public let replaces: DelegationRevision?
    public var changeLimit: Int? { item.changeLimit }
    public var changesUsed: Int? { item.changesUsed }
    public var changeLimitReached: Bool {
        guard let changeLimit else { return false }
        return (changesUsed ?? 0) >= changeLimit
    }
    public var canReplan: Bool {
        item.status == "paused" && steps.allSatisfy { $0.authorizedAt == nil && $0.executionId == nil }
    }
    public var id: String { item.sourceId }

    public var selectedReminder: Step? {
        guard permission == "selected", item.scope == .personal, replaces == nil, let reminder = steps.last,
              reminder.kind == "remind", reminder.label.hasPrefix("remind "), !reminder.detail.isEmpty,
              reminder.authorizedAt == nil, reminder.executionId == nil else { return nil }
        let gates = ["manual", "wait", "appointment", "workspace", "pr", "npm", "release",
                     "consumer", "checks", "asset", "lock", "artifact", "ready", "merged",
                     "sync", "published", "build", "dependency", "patch", "provenance"]
        return steps.dropLast().allSatisfy { gates.contains($0.kind) } ? reminder : nil
    }

    public var commands: [DelegationCommand] {
        guard item.source == "delegation",
              DelegationPermission(rawValue: permission) != nil else { return [] }
        var seen = Set<DelegationCommand>()
        let known = ["proposed", "monitoring", "waiting", "review", "paused", "running",
                     "completed", "failed", "stopped", "expired", "uncertain"]
        guard known.contains(item.status) else { return [] }
        return item.actions.compactMap(DelegationCommand.init(rawValue:)).filter {
            guard seen.insert($0).inserted else { return false }
            if $0.isFeedback { return ["completed", "failed", "uncertain"].contains(item.status) }
            if $0 == .audit { return item.status == "completed" }
            if $0 == .acknowledge {
                return item.status == "completed" && steps.contains { $0.kind == "remind" && $0.status == "verified" }
            }
            if $0 == .start { return item.status == "proposed" && !["selected", "release"].contains(permission) }
            if $0 == .authorize { return item.status == "proposed" && (selectedReminder != nil || canAuthorizeRelease) }
            if item.status == "proposed" { return $0 == .stop }
            if $0 == .approve {
                let next = steps.first { !["confirmed", "verified"].contains($0.status) }
                guard !changeLimitReached, item.status == "review", let next,
                      next.authorizedAt == nil, next.executionId == nil else { return false }
                if permission == "selected" { return next.kind == "remind" && selectedReminder != nil }
                if next.changesRepository {
                    return ["release", "review"].contains(permission) && next.canReviewOperation
                }
                guard permission == "review" else { return false }
                switch next.kind {
                case "workflow": return (next.version ?? 0) > 0
                case "remind": return item.scope == .personal
                default: return false
                }
            }
            return true
        }
    }

    private enum CodingKeys: CodingKey { case objective, permission, expiresAt, steps, events, result, goalId, replaces }

    public init(from decoder: Decoder) throws {
        item = try .init(from: decoder)
        let values = try decoder.container(keyedBy: CodingKeys.self)
        objective = try values.decode(String.self, forKey: .objective)
        permission = try values.decode(String.self, forKey: .permission)
        expiresAt = try values.decode(String.self, forKey: .expiresAt)
        steps = try values.decode([Step].self, forKey: .steps)
        events = try values.decode([Event].self, forKey: .events)
        replaces = try values.decodeIfPresent(DelegationRevision.self, forKey: .replaces)
        goalId = try values.decodeIfPresent(String.self, forKey: .goalId)
        result = try values.decodeIfPresent(String.self, forKey: .result)
        guard item.source == "delegation", !item.sourceId.isEmpty, !item.id.isEmpty, item.revision >= 0 else {
            throw NetworkError.invalidResponse
        }
    }
}

public struct ActivityHandoff: Decodable, Sendable {
    public let code: String
    public let expiresAt: String
}
