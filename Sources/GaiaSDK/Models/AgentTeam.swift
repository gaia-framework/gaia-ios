import Foundation

/// An immutable version published by one assignment. Resolve media through the authorized library.
public struct AgentTeamArtifact: Codable, Equatable, Sendable {
    public let key: String
    public let version: Int
    public let title: String
    public let text: String
    public let mediaIds: [String]?
    public let taskKey: String
    public let childRunId: String
    public let createdAt: String
}

/// Reusable policy and task graph. Omit when saving roles to legacy deployments.
public struct AgentTeamTemplate: Equatable, Sendable {
    public let strategy: String?
    public let strictRoles: Bool?
    public let tasks: [AgentTeamTaskSpec]?
    public let objective: String?
    public let projectId: String?
    public let shareKnowledge: Bool?

    public init(strategy: String? = nil, strictRoles: Bool? = nil, tasks: [AgentTeamTaskSpec]? = nil,
                objective: String? = nil, projectId: String? = nil, shareKnowledge: Bool? = nil) {
        self.strategy = strategy
        self.strictRoles = strictRoles
        self.tasks = tasks
        self.objective = objective
        self.projectId = projectId
        self.shareKnowledge = projectId?.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty == false ? shareKnowledge : nil
    }
}

/// A saved preset contains reusable roles and optionally a template. Worker identity belongs to an individual conversation.
public struct AgentTeamPreset: Codable, Equatable, Sendable, Identifiable {
    public let strategy: String?
    public let strictRoles: Bool?
    public let tasks: [AgentTeamTaskSpec]?
    public let objective: String?
    public let projectId: String?
    public let shareKnowledge: Bool?
    public let id: String
    public let name: String
    public let revision: Int
    public let roles: [AgentTeamRole]
}

public struct AgentTeamCatalog: Codable, Equatable, Sendable {
    public let coordinationVersion: Int?
    public let enabled: Bool
    public let messaging: Bool
    public let presets: [AgentTeamPreset]
    public let limits: AgentTeamLimits?

    /// A project team cannot be selected in another project or a global conversation.
    public func availablePresets(projectId: String?) -> [AgentTeamPreset] {
        guard enabled else { return [] }
        return presets.filter { $0.projectId == nil || $0.projectId == projectId }
    }
}

public struct AgentTeamSummary: Codable, Equatable, Sendable {
    public let objective: String
    public let status: String
    public let revision: Int
}

/// Read-only evidence from successful runs of the same saved team in this project.
public struct AgentTeamKnowledge: Codable, Equatable, Sendable {
    public struct Artifact: Codable, Equatable, Sendable {
        public let key: String
        public let version: Int
        public let title: String
        public let text: String
    }

    public let rootRunId: String
    public let taskKey: String
    public let key: String
    public let text: String
    public let artifacts: [Artifact]
}

public struct AgentTeam: Codable, Equatable, Sendable {
    public let coordinationVersion: Int?
    public let knowledge: [AgentTeamKnowledge]?
    public let strategy: String?
    public let artifacts: [AgentTeamArtifact]?
    public let strictRoles: Bool?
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

/// Flat object contract for a task result. The server validates required fields and scalar types.
public struct AgentTeamResultSchema: Codable, Equatable, Sendable {
    public struct Field: Codable, Equatable, Sendable {
        public let type: String
        public init(type: String) { self.type = type }
    }

    public let type: String
    public let properties: [String: Field]
    public let required: [String]

    public init(properties: [String: Field], required: [String]) {
        self.type = "object"
        self.properties = properties
        self.required = required
    }
}

public struct AgentTeamTask: Codable, Equatable, Sendable {
    public let expectedResult: String?
    public let maxRequests: Int?
    public let resultSchema: AgentTeamResultSchema?
    public let requiredFindings: [String]?
    public let requiredArtifacts: [String]?
    public let resources: [String]?
    public let readResources: [String]?
    public let independentReview: Bool?
    public let maxAttempts: Int?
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

public struct AgentTeamRequirements: Codable, Equatable, Sendable {
    public let expectedResult: String?
    public let maxRequests: Int?
    public let resultSchema: AgentTeamResultSchema?
    public let requiredFindings: [String]?
    public let requiredArtifacts: [String]?
    public let resources: [String]?
    public let readResources: [String]?
    public let independentReview: Bool?
    public let maxAttempts: Int?
}

public struct AgentTeamAttempt: Codable, Equatable, Sendable {
    public struct Prerequisite: Codable, Equatable, Sendable {
        public let key: String
        public let revision: Int
    }

    public let revision: Int?
    public let model: String?
    public let fallbackReason: String?
    public let prerequisites: [Prerequisite]?
    public let role: String?
    public let acceptance: String?
    public let requirements: AgentTeamRequirements?
    public let resultRef: String?
    public let resultTruncated: Bool?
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
    public enum Kind: String, CaseIterable, Sendable {
        case info, question, answer, blocker, handoff, review, broadcast, assistance
    }

    /// Preserve unknown kinds so newer providers never make a board undecodable.
    public var category: Kind? { kind.flatMap(Kind.init(rawValue:)) }

    public let kind: String?
    public let replyTo: String?
    public let acknowledgedAt: String?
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
    public let fallbackModels: [String]?

    // Failover is configured on a saved team. A run may only refer to that policy.
    fileprivate var runRole: Self {
        .init(key: key, name: name, assistantId: assistantId, subagentId: subagentId, bindingRevision: bindingRevision)
    }

    public static func validFallbackID(_ id: String) -> Bool {
        !id.isEmpty && id.utf16.count <= 255 && !id.contains(where: \.isWhitespace)
    }

    public init(
        key: String,
        name: String,
        assistantId: String? = nil,
        subagentId: String? = nil,
        bindingRevision: Int? = nil,
        fallbackModels: [String]? = nil
    ) {
        self.key = key
        self.name = name
        self.assistantId = assistantId
        self.subagentId = subagentId
        self.bindingRevision = bindingRevision
        self.fallbackModels = fallbackModels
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
    public struct ArtifactVersion: Codable, Equatable, Sendable {
        public let key: String
        public let version: Int
    }

    public let artifactVersions: [ArtifactVersion]?
    public let artifactKeys: [String]?
    public let key: String
    public let text: String
    public let mediaIds: [String]?

    public init(
        key: String,
        text: String,
        mediaIds: [String]? = nil,
        artifactKeys: [String]? = nil
    ) {
        self.key = key
        self.text = text
        self.mediaIds = mediaIds
        self.artifactVersions = nil
        self.artifactKeys = artifactKeys
    }
}

public struct AgentTeamTaskSpec: Codable, Equatable, Sendable {
    public let expectedResult: String?
    public let maxRequests: Int?
    public let resultSchema: AgentTeamResultSchema?
    public let requiredFindings: [String]?
    public let requiredArtifacts: [String]?
    public let resources: [String]?
    public let readResources: [String]?
    public let independentReview: Bool?
    public let maxAttempts: Int?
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
        allowMessages: Bool? = nil,
        expectedResult: String? = nil,
        requiredFindings: [String]? = nil,
        requiredArtifacts: [String]? = nil,
        resources: [String]? = nil,
        readResources: [String]? = nil,
        independentReview: Bool? = nil,
        maxAttempts: Int? = nil,
        maxRequests: Int? = nil,
        resultSchema: AgentTeamResultSchema? = nil
    ) {
        self.key = key
        self.role = role
        self.instructions = instructions
        self.acceptance = acceptance
        self.dependsOn = dependsOn
        self.allowMessages = allowMessages
        self.expectedResult = expectedResult
        self.requiredFindings = requiredFindings
        self.requiredArtifacts = requiredArtifacts
        self.resources = resources
        self.readResources = readResources
        self.independentReview = independentReview
        self.maxAttempts = maxAttempts
        self.maxRequests = maxRequests
        self.resultSchema = resultSchema
    }
}

public struct AgentTeamPlan: Codable, Equatable, Sendable {
    public let strategy: String?
    public let objective: String
    public let roles: [AgentTeamRole]
    public let tasks: [AgentTeamTaskSpec]

    public init(
        objective: String,
        roles: [AgentTeamRole],
        tasks: [AgentTeamTaskSpec],
        strategy: String? = nil
    ) {
        self.objective = objective
        self.roles = roles.map(\.runRole)
        self.tasks = tasks
        self.strategy = strategy
    }
}

public struct AgentTeamEdit: Codable, Equatable, Sendable {
    public let strategy: String?
    public let expectedRevision: Int
    public let roles: [AgentTeamRole]?
    public let tasks: [AgentTeamTaskSpec]?

    public init(
        expectedRevision: Int,
        roles: [AgentTeamRole]? = nil,
        tasks: [AgentTeamTaskSpec]? = nil,
        strategy: String? = nil
    ) {
        self.expectedRevision = expectedRevision
        self.roles = roles?.map(\.runRole)
        self.tasks = tasks
        self.strategy = strategy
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
