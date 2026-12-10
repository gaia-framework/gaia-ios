import Foundation

public final class MemoryService: Sendable {
    private let apiClient: GaiaClient

    public init(apiClient: GaiaClient) {
        self.apiClient = apiClient
    }

    /// Prioritize eligible pending work in exactly one scope.
    public func organize(projectId: String?) async throws -> Int {
        struct Receipt: Decodable { let queued: Int }
        let result: Receipt = try await apiClient.requestJSON("/memories/organize", method: .POST,
            payload: ["projectId": projectId] as [String: String?])
        return result.queued
    }

    public func chatDefault() async throws -> FreshChatDefault {
        try await apiClient.requestJSON("/memories/chat-default")
    }
    public func setChatDefault(_ fresh: Bool) async throws -> FreshChatDefault {
        try await apiClient.requestJSON("/memories/chat-default", method: .PUT, payload: ["fresh": fresh])
    }
    public func learningPreference() async throws -> MemoryLearningPreference {
        try await apiClient.requestJSON("/memories/learning")
    }

    public func setLearning(_ enabled: Bool) async throws -> MemoryLearningPreference {
        try await apiClient.requestJSON("/memories/learning", method: .PUT, payload: ["enabled": enabled])
    }

    public func learnedMemories(cursor: String? = nil) async throws -> LearnedMemoryPage {
        try await apiClient.requestJSON("/memories/learned", queryItems: cursor.map { [URLQueryItem(name: "cursor", value: $0)] } ?? [])
    }

    @discardableResult
    public func changeLearnedMemory(_ id: String, content: String? = nil, pinned: Bool? = nil, state: String? = nil) async throws -> String {
        let result: LearnedMemoryChangeReceipt = try await apiClient.requestJSON("/memories/learned/\(id.memoryURLPathEncoded)",
            method: .PATCH, payload: LearnedMemoryChange(content: content, pinned: pinned, state: state))
        return result.id
    }

    public func forgetLearnedMemory(_ id: String) async throws {
        _ = try await apiClient.request("/memories/learned/\(id.memoryURLPathEncoded)", method: .DELETE)
    }

    public func listMemories(query: String? = nil, limit: Int = 50, cursor: String? = nil) async throws -> MemoryPage {
        var queryItems = [URLQueryItem(name: "limit", value: String(limit))]

        if let query, !query.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            queryItems.append(URLQueryItem(name: "query", value: query))
        }

        if let cursor, !cursor.isEmpty {
            queryItems.append(URLQueryItem(name: "cursor", value: cursor))
        }

        return try await apiClient.requestJSON("/memories", queryItems: queryItems)
    }

    public func updateMemory(memoryId: String, memory: String) async throws -> Memory {
        let response: UpdateMemoryResponse = try await apiClient.requestJSON(
            "/memories/\(memoryId.memoryURLPathEncoded)",
            method: .PATCH,
            payload: UpdateMemoryRequest(memory: memory)
        )
        return response.memory
    }

    public func deleteMemory(memoryId: String) async throws {
        _ = try await apiClient.request("/memories/\(memoryId.memoryURLPathEncoded)", method: .DELETE)
    }

    public func clearMemories() async throws -> ClearMemoriesResult {
        try await apiClient.requestJSON("/memories", method: .DELETE)
    }
}

extension String {
    fileprivate var memoryURLPathEncoded: String {
        var allowedCharacters = CharacterSet.urlPathAllowed
        allowedCharacters.remove(charactersIn: "/?#[]@!$&'()*+,;=")
        return addingPercentEncoding(withAllowedCharacters: allowedCharacters) ?? self
    }
}
