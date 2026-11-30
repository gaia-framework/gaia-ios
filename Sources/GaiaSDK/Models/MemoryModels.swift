import Foundation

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
