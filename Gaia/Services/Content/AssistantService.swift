import GaiaSDK
import Foundation

protocol AssistantPolicyServing {
    func getAssistant(id: String) async throws -> Assistant
}

final class AssistantService: AssistantsClient, AssistantPolicyServing, @unchecked Sendable {
    init(baseURL: String, apiVersion: String, apiKey: String, bearerToken _: String?) {
        super.init(apiClient: APIClient(
            configuration: APIClientConfiguration(
                baseURL: baseURL,
                apiVersion: apiVersion,
                apiKey: apiKey
            )
        ))
    }

    init(apiClient: APIClient) {
        super.init(apiClient: apiClient)
    }
}
