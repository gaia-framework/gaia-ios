import Foundation

public struct MCPAccount: Decodable, Identifiable, Sendable {
    public let id: String
    public let connected: Bool
}

public struct MCPEndpoint: Decodable, Identifiable, Sendable {
    public let id: String
    public let label: String
    public let url: String
    public let tools: [String]
}

public struct MCPEndpointCatalog: Decodable, Sendable {
    public let mode: String
    public let origins: [String]
    public let servers: [MCPEndpoint]

    public var canAdd: Bool {
        mode == "any-public-https" || (mode == "approved-origins" && !origins.isEmpty)
    }
}

public struct MCPEndpointInput: Encodable, Sendable {
    public let label: String
    public let url: String
    public let tools: [String]
    public let token: String?

    public init(label: String, url: String, tools: [String], token: String? = nil) {
        self.label = label
        self.url = url
        self.tools = tools
        self.token = token
    }
}

public enum MCPConsentOutcome: String, Decodable, Sendable {
    case connected, denied
}

public struct MCPAuthorization: Decodable, Sendable {
    public let authorizationUrl: URL
    public let state: String
}

public extension GaiaClient {
    var mcp: MCPClient { MCPClient(api: self) }
}

/// Personal MCP operations require the signed-in user's bearer session.
public struct MCPClient: Sendable {
    let api: GaiaClient
    private struct Accounts: Decodable { let servers: [MCPAccount] }
    private struct Saved: Decodable { let id: String }
    private struct Status: Decodable { let connected: Bool }
    private struct Completion: Encodable {
        let state: String
        let code: String
        let issuer: String
    }

    private func read<T: Decodable>(_ operation: GaiaOperation, body: Data? = nil) async throws -> T {
        let (data, _) = try await api.perform(operation, body: body)
        return try JSONDecoder().decode(T.self, from: data)
    }

    public func accounts() async throws -> [MCPAccount] {
        let response: Accounts = try await read(.integrationsListPersonalMcp)
        return response.servers
    }

    public func endpoints() async throws -> MCPEndpointCatalog {
        try await read(.integrationsListMcpEndpoints)
    }

    @discardableResult public func save(_ endpoint: MCPEndpointInput) async throws -> String {
        let response: Saved = try await read(.integrationsSaveMcpEndpoint, body: JSONEncoder().encode(endpoint))
        return response.id
    }

    public func remove(id: String) async throws {
        _ = try await api.perform(.integrationsDeleteMcpEndpoint(serverId: id))
    }

    public func start(id: String) async throws -> MCPAuthorization {
        try await read(.integrationsStartPersonalMcp(serverId: id))
    }

    public func complete(id: String, state: String, code: String, issuer: String) async throws {
        let status: Status = try await read(.integrationsCompletePersonalMcp(serverId: id),
            body: JSONEncoder().encode(Completion(state: state, code: code, issuer: issuer)))
        guard status.connected else { throw NetworkError.invalidResponse }
    }

    /// Finishes provider consent in the Apple session that started the connection.
    public func redeemApple(id: String, state: String, receipt: String) async throws -> MCPConsentOutcome {
        struct Input: Encodable {
            let state: String
            let receipt: String
        }
        struct Result: Decodable { let outcome: MCPConsentOutcome }
        let response: Result = try await read(.integrationsRedeemAppleMcp(serverId: id),
            body: JSONEncoder().encode(Input(state: state, receipt: receipt)))
        return response.outcome
    }

    public func disconnect(id: String) async throws {
        let status: Status = try await read(.integrationsDisconnectPersonalMcp(serverId: id))
        guard !status.connected else { throw NetworkError.invalidResponse }
    }
}
