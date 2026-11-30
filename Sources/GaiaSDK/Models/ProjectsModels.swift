import Foundation

public struct GaiaProject: Decodable, Identifiable, Sendable {
    public let id: String
    public let name: String
    public let instructions: String?
    public let revision: Int
    public let pinned: Bool
    public let memoryMode: String
    public let defaultAssistantId: String?

    public init(
        id: String,
        name: String,
        instructions: String?,
        revision: Int,
        pinned: Bool,
        memoryMode: String,
        defaultAssistantId: String?
    ) {
        self.id = id
        self.name = name
        self.instructions = instructions
        self.revision = revision
        self.pinned = pinned
        self.memoryMode = memoryMode
        self.defaultAssistantId = defaultAssistantId
    }
}

public struct ProjectChat: Decodable, Identifiable, Sendable {
    public let id: String
    public let title: String
    public let projectId: String?

    public init(id: String, title: String, projectId: String?) {
        self.id = id
        self.title = title
        self.projectId = projectId
    }
}

public struct ProjectEntry: Identifiable, Sendable {
    public let id: String
    public let title: String
    public let status: String?
    public var originalAvailable = false
    public var errorCode: String?

    public init(id: String, title: String, status: String?, originalAvailable: Bool = false, errorCode: String? = nil) {
        self.id = id
        self.title = title
        self.status = status
        self.originalAvailable = originalAvailable
        self.errorCode = errorCode
    }
}
