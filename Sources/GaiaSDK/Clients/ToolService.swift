import Foundation

public final class ToolService: Sendable {
    private let apiClient: GaiaClient

    public init(apiClient: GaiaClient) {
        self.apiClient = apiClient
    }

    public func listTools() async throws -> [ToolInfo] {
        let response: ToolsResponse = try await apiClient.requestJSON("/tools")
        return response.tools
    }
}
