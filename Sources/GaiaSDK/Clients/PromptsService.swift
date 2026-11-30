import Foundation

public final class PromptsService: Sendable {
    private let apiClient: GaiaClient

    public init(apiClient: GaiaClient) {
        self.apiClient = apiClient
    }

    public func listPrompts() async throws -> [Prompt] {
        let response: PromptListResponse = try await apiClient.requestJSON("/prompts")
        return response.prompts
    }

    public func getPrompt(id: String) async throws -> Prompt {
        let response: PromptResponse = try await apiClient.requestJSON("/prompts/\(id)")
        return response.prompt
    }

    public func createPrompt(
        name: String,
        description: String,
        content: [PromptContentPiece]
    ) async throws -> Prompt {
        let response: PromptResponse = try await apiClient.requestJSON(
            "/prompts",
            method: .POST,
            payload: PromptMutationRequest(
                name: name,
                description: description.nilIfBlank,
                content: content
            )
        )

        return response.prompt
    }

    public func updatePrompt(
        id: String,
        name: String,
        description: String,
        content: [PromptContentPiece]
    ) async throws -> Prompt {
        let response: PromptResponse = try await apiClient.requestJSON(
            "/prompts/\(id)",
            method: .PUT,
            payload: PromptMutationRequest(
                name: name,
                description: description.nilIfBlank,
                content: content
            )
        )

        return response.prompt
    }

    public func deletePrompt(id: String) async throws {
        _ = try await apiClient.request("/prompts/\(id)", method: .DELETE)
    }
}

private struct PromptMutationRequest: Codable {
    let name: String
    let description: String?
    let content: [PromptContentPiece]
}

extension String {
    fileprivate var nilIfBlank: String? {
        let trimmed = trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed.isEmpty ? nil : trimmed
    }
}
