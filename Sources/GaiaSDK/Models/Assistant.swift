import Foundation

public struct Assistant: Codable, Identifiable, Sendable {
    public let id: String
    public let name: String
    public let description: String
    public let model: String
    public let instructions: String
    public let instructionsId: String?
    public let createdAt: String
    public let externalId: String?
    public let createdBy: String
    public let tools: [AssistantToolReference]?
    public var delegation: DelegationSettings? = nil

    public init(
        id: String,
        name: String,
        description: String,
        model: String,
        instructions: String,
        instructionsId: String?,
        createdAt: String,
        externalId: String?,
        createdBy: String,
        tools: [AssistantToolReference]?,
        delegation: DelegationSettings? = nil
    ) {
        self.id = id
        self.name = name
        self.description = description
        self.model = model
        self.instructions = instructions
        self.instructionsId = instructionsId
        self.createdAt = createdAt
        self.externalId = externalId
        self.createdBy = createdBy
        self.tools = tools
        self.delegation = delegation
    }
}

public struct AssistantToolReference: Codable, Sendable {
    public let name: String

    public init(name: String) {
        self.name = name
    }
}

public struct GetAssistantsResponse: Codable, Sendable {
    public let assistants: [Assistant]

    public init(assistants: [Assistant]) {
        self.assistants = assistants
    }
}

public struct CreateAssistantParams: Codable, Sendable {
    public let name: String
    public let description: String
    public let model: String
    public let instructions: String
    public let tools: [AssistantToolReference]?
    public var delegation: DelegationSettings? = nil

    public init(
        name: String,
        description: String,
        model: String,
        instructions: String,
        tools: [AssistantToolReference]?,
        delegation: DelegationSettings? = nil
    ) {
        self.name = name
        self.description = description
        self.model = model
        self.instructions = instructions
        self.tools = tools
        self.delegation = delegation
    }
}

public struct SendAssistantMessageParams: Codable, Sendable {
    public let message: String
    public let assistantId: String
    public let conversationId: String
    public let source: String

    public init(message: String, assistantId: String, conversationId: String, source: String) {
        self.message = message
        self.assistantId = assistantId
        self.conversationId = conversationId
        self.source = source
    }
}
