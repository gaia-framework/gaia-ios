import Foundation

open class AssistantsClient: @unchecked Sendable {
    private let apiClient: GaiaClient

    public init(apiClient: GaiaClient) {
        self.apiClient = apiClient
    }

    /// Fetch all assistants
    public func getAssistants() async throws -> [Assistant] {
        let response: GetAssistantsResponse = try await apiClient.requestJSON("/assistants")
        return response.assistants
    }

    public func getAssistant(id: String) async throws -> Assistant {
        let response: GetAssistantResponse = try await apiClient.requestJSON("/assistants/\(id)")
        return response.assistant
    }

    /// Create a new assistant
    public func createAssistant(params: CreateAssistantParams) async throws -> Assistant {
        try await apiClient.requestJSON(
            "/assistants",
            method: .POST,
            payload: params
        )
    }

    public func updateDelegation(id: String, enabled: Bool) async throws -> Assistant {
        try await updateDelegation(id: id, value: DelegationSettings(enabled: enabled))
    }

    public func updateDelegation(id: String, value: DelegationSettings) async throws -> Assistant {
        try await apiClient.requestJSON(
            "/assistants/\(id)", method: .PATCH,
            payload: ["delegation": value])
    }

    public func updateInstructions(id: String, instructions: String) async throws -> Assistant {
        try await apiClient.requestJSON("/assistants/\(try GaiaOperation.segment(id))", method: .PATCH,
                                        payload: ["instructions": instructions])
    }

    /// Send a message to an assistant
    public func sendAssistantMessage(params: SendAssistantMessageParams) async throws -> String {
        let response: AssistantChatResponse = try await apiClient.requestJSON(
            "/assistants/\(params.assistantId)/chat",
            method: .POST,
            payload: params
        )
        return response.message
    }

    /// Delete an assistant
    public func deleteAssistant(id: String) async throws {
        _ = try await apiClient.request("/assistants/\(id)", method: .DELETE)
    }

}
private struct AssistantChatResponse: Decodable {
    let message: String
}

private struct GetAssistantResponse: Decodable {
    let assistant: Assistant
}
