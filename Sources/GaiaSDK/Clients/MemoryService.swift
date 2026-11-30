import Foundation

public final class MemoryService: Sendable {
    private let apiClient: GaiaClient

    public init(apiClient: GaiaClient) {
        self.apiClient = apiClient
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
