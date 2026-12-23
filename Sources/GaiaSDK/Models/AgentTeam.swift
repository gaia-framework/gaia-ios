import Foundation

/// A saved preset contains reusable roles. Worker identity belongs to an individual conversation.
public struct AgentTeamPreset: Codable, Equatable, Sendable, Identifiable {
    public let id: String
    public let name: String
    public let revision: Int
    public let roles: [AgentTeamRole]
}

public struct AgentTeamCatalog: Codable, Equatable, Sendable {
    public let enabled: Bool
    public let messaging: Bool
    public let presets: [AgentTeamPreset]
    public let limits: AgentTeamLimits?
}

public struct AgentTeamSummary: Codable, Equatable, Sendable {
    public let objective: String
    public let status: String
    public let revision: Int
}

public struct AgentTeam: Codable, Equatable, Sendable {
    public let rootRunId: String
    public let objective: String
    public let status: String
    public let revision: Int
    public let sequence: Int
    public let roles: [AgentTeamRole]
    public let tasks: [AgentTeamTask]
    public let notes: [AgentTeamNote]
    public let limits: AgentTeamLimits?
}

public struct AgentTeamLimits: Codable, Equatable, Sendable {
    public let maxTasks: Int
    public let maxDependencies: Int
    public let maxAttempts: Int
    public let messaging: Bool
    public let maxNotes: Int
}

public struct AgentTeamTask: Codable, Equatable, Sendable {
    public let key: String
    public let role: String
    public let instructions: String
    public let acceptance: String
    public let dependsOn: [String]
    public let allowMessages: Bool?
    public let revision: Int
    public let state: String
    public let reason: String?
    public let attempts: [AgentTeamAttempt]
    public let findings: [AgentTeamFinding]?
}

public struct AgentTeamAttempt: Codable, Equatable, Sendable {
    public let attempt: Int
    public let subagentId: String
    public let childRunId: String
    public let status: String
    public let result: String?
    public let instructions: String?
    public let decision: String?
    public let reason: String?
    public let inputs: [AgentTeamInput]
}

public struct AgentTeamReceipt: Codable, Equatable, Sendable {
    public let key: String
    public let revision: Int
    public let attempt: Int
    public let subagentId: String
    public let childRunId: String
}

public struct AgentTeamNote: Codable, Equatable, Sendable, Identifiable {
    public let id: String
    public let from: String
    public let to: String
    public let text: String
    public let createdAt: String
    public let deliveredAt: String?
    public let senderRunId: String?
    public let recipientRunId: String?
}

public struct AgentTeamEvent: Codable, Equatable, Sendable {
    public let sequence: Int
    public let revision: Int
    public let kind: String
    public let actor: String
    public let taskKey: String?
    public let childRunId: String?
    public let attempt: Int?
    public let createdAt: String
    public let reason: String?
}

public struct AgentTeamEvents: Codable, Equatable, Sendable {
    public let items: [AgentTeamEvent]
    public let nextCursor: Int?
}

public struct AgentTeamRole: Codable, Equatable, Sendable {
    public let key: String
    public let name: String
    public let assistantId: String?
    public let subagentId: String?
    public let bindingRevision: Int?

    public init(
        key: String,
        name: String,
        assistantId: String? = nil,
        subagentId: String? = nil,
        bindingRevision: Int? = nil
    ) {
        self.key = key
        self.name = name
        self.assistantId = assistantId
        self.subagentId = subagentId
        self.bindingRevision = bindingRevision
    }
}

public struct AgentTeamInput: Codable, Hashable, Sendable {
    public let taskKey: String
    public let revision: Int
    public let findingKey: String

    public init(
        taskKey: String,
        revision: Int,
        findingKey: String
    ) {
        self.taskKey = taskKey
        self.revision = revision
        self.findingKey = findingKey
    }
}

public struct AgentTeamFinding: Codable, Equatable, Sendable {
    public let key: String
    public let text: String
    public let mediaIds: [String]?

    public init(
        key: String,
        text: String,
        mediaIds: [String]? = nil
    ) {
        self.key = key
        self.text = text
        self.mediaIds = mediaIds
    }
}

public struct AgentTeamTaskSpec: Codable, Equatable, Sendable {
    public let key: String
    public let role: String
    public let instructions: String
    public let acceptance: String
    public let dependsOn: [String]
    public let allowMessages: Bool?

    public init(
        key: String,
        role: String,
        instructions: String,
        acceptance: String,
        dependsOn: [String],
        allowMessages: Bool? = nil
    ) {
        self.key = key
        self.role = role
        self.instructions = instructions
        self.acceptance = acceptance
        self.dependsOn = dependsOn
        self.allowMessages = allowMessages
    }
}

public struct AgentTeamPlan: Codable, Equatable, Sendable {
    public let objective: String
    public let roles: [AgentTeamRole]
    public let tasks: [AgentTeamTaskSpec]

    public init(
        objective: String,
        roles: [AgentTeamRole],
        tasks: [AgentTeamTaskSpec]
    ) {
        self.objective = objective
        self.roles = roles
        self.tasks = tasks
    }
}

public struct AgentTeamEdit: Codable, Equatable, Sendable {
    public let expectedRevision: Int
    public let roles: [AgentTeamRole]?
    public let tasks: [AgentTeamTaskSpec]?

    public init(
        expectedRevision: Int,
        roles: [AgentTeamRole]? = nil,
        tasks: [AgentTeamTaskSpec]? = nil
    ) {
        self.expectedRevision = expectedRevision
        self.roles = roles
        self.tasks = tasks
    }
}

public struct AgentTeamAssignment: Codable, Equatable, Sendable {
    public let expectedTaskRevision: Int
    public let expectedBindingRevision: Int
    public let inputs: [AgentTeamInput]

    public init(
        expectedTaskRevision: Int,
        expectedBindingRevision: Int,
        inputs: [AgentTeamInput]
    ) {
        self.expectedTaskRevision = expectedTaskRevision
        self.expectedBindingRevision = expectedBindingRevision
        self.inputs = inputs
    }
}

public enum AgentTeamDecision: String, Codable, Sendable {
    case accept, revise, block, abandon
}

public struct AgentTeamReview: Codable, Equatable, Sendable {
    public let expectedTaskRevision: Int
    public let attempt: Int?
    public let childRunId: String?
    public let decision: AgentTeamDecision
    public let reason: String
    public let findings: [AgentTeamFinding]?
    public let instructions: String?

    public init(
        expectedTaskRevision: Int,
        attempt: Int? = nil,
        childRunId: String? = nil,
        decision: AgentTeamDecision,
        reason: String,
        findings: [AgentTeamFinding]? = nil,
        instructions: String? = nil
    ) {
        self.expectedTaskRevision = expectedTaskRevision
        self.attempt = attempt
        self.childRunId = childRunId
        self.decision = decision
        self.reason = reason
        self.findings = findings
        self.instructions = instructions
    }
}
