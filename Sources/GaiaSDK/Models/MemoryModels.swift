import Foundation

public struct FreshChatDefault: Codable, Sendable {
    public let fresh: Bool
    public let workUpdatesSupported: Bool?
}

public struct Memory: Codable, Identifiable, Equatable, Sendable {
    public let id: String
    public let content: String
    public let userId: String
    public let createdAt: String?
    public let updatedAt: String?

    public var createdAtDate: Date? {
        Memory.iso8601WithFractionalSeconds.date(from: createdAt ?? "")
            ?? Memory.iso8601.date(from: createdAt ?? "")
    }

    public var updatedAtDate: Date? {
        Memory.iso8601WithFractionalSeconds.date(from: updatedAt ?? "")
            ?? Memory.iso8601.date(from: updatedAt ?? "")
    }

    private static let iso8601WithFractionalSeconds: ISO8601DateFormatter = {
        let formatter = ISO8601DateFormatter()
        formatter.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        return formatter
    }()

    private static let iso8601: ISO8601DateFormatter = {
        let formatter = ISO8601DateFormatter()
        formatter.formatOptions = [.withInternetDateTime]
        return formatter
    }()

    public init(id: String, content: String, userId: String, createdAt: String?, updatedAt: String?) {
        self.id = id
        self.content = content
        self.userId = userId
        self.createdAt = createdAt
        self.updatedAt = updatedAt
    }
}

public struct MemoryPage: Codable, Equatable, Sendable {
    public let memories: [Memory]
    public let total: Int
    public let nextCursor: String?

    public init(memories: [Memory], total: Int, nextCursor: String?) {
        self.memories = memories
        self.total = total
        self.nextCursor = nextCursor
    }
}

public struct UpdateMemoryRequest: Codable, Equatable, Sendable {
    public let memory: String

    public init(memory: String) {
        self.memory = memory
    }
}

public struct UpdateMemoryResponse: Codable, Equatable, Sendable {
    public let memory: Memory

    public init(memory: Memory) {
        self.memory = memory
    }
}

public struct ClearMemoriesResult: Codable, Equatable, Sendable {
    public let deletedCount: Int

    public init(deletedCount: Int) {
        self.deletedCount = deletedCount
    }
}

public struct MemoryLearningPreference: Codable, Equatable, Sendable {
    public let enabled: Bool
    public let available: Bool
}

public struct LearnedMemory: Codable, Equatable, Identifiable, Sendable {
    public let id: String
    public let kind: String
    public let state: String
    public let quote: String
    public let verification: String
    public let conversationId: String
    public let messageId: String
    public let projectId: String?
    public let pinned: Bool
    public let basis: String
    public let previousId: String?
    public let supersededAt: Int64?
    public let support: [MemorySupport]?
    public let actions: [MemoryActionLink]
    public let observedAt: Int64
}

public struct LearnedMemoryPage: Codable, Sendable {
    public let memories: [LearnedMemory]
    public let nextCursor: String?
}

public struct MemoryActionLink: Codable, Equatable, Sendable {
    public let kind: String
    public let resourceId: String
    public let status: String
    public let deliveryStatus: String?
    public let executionReceipt: MemoryExecutionReceipt?
    public let deliveryReceipt: MemoryExecutionReceipt?
}
struct LearnedMemoryChange: Encodable { let content: String?; let pinned: Bool?; let state: String? }
struct LearnedMemoryChangeReceipt: Decodable { let id: String }

public struct MemorySupport: Codable, Equatable, Sendable {
    public let observedAt: Int64?
    public let messageId: String
    public let conversationId: String
    public let quote: String
    public let role: String
}
public struct MemoryExecutionReceipt: Codable, Equatable, Sendable {
    public let id: String
    public let status: String
    public let at: String
}
