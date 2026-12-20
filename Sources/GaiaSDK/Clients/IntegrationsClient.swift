import Foundation

open class IntegrationsClient: @unchecked Sendable {
    private let apiClient: GaiaClient

    public init(apiClient: GaiaClient) { self.apiClient = apiClient }

    public func listAvailableIntegrations() async throws -> [AvailableIntegration] {
        let response: AvailableIntegrationsResponse = try await apiClient.requestJSON("/integrations")
        return response.integrations
    }

    public func listConnectedIntegrations() async throws -> [ConnectedIntegration] {
        let response: ConnectedIntegrationsResponse = try await apiClient.requestJSON("/integrations/connected")
        return response.integrations
    }

    public func beginOAuthConnection(provider: String, redirectURI: String, challenge: String) async throws -> URL {
        let start: TempTransactionResponse = try await apiClient.requestJSON(
            "/integrations/oauth/start",
            method: .POST,
            payload: StartFlowRequest(challenge: challenge, redirectUri: redirectURI)
        )

        let urlResponse: OAuthURLResponse = try await apiClient.requestJSON(
            "/integrations/\(provider)/oauth/url",
            queryItems: [URLQueryItem(name: "txnId", value: start.txnId)]
        )

        guard let url = URL(string: urlResponse.oauthUrl) else {
            throw NetworkError.invalidURL
        }

        return url
    }

    public func beginGithubAppInstall(redirectURI: String, challenge: String) async throws -> URL {
        let start: TempTransactionResponse = try await apiClient.requestJSON(
            "/integrations/github/app/start",
            method: .POST,
            payload: StartFlowRequest(challenge: challenge, redirectUri: redirectURI)
        )

        let urlResponse: InstallURLResponse = try await apiClient.requestJSON(
            "/integrations/github/app/url",
            queryItems: [URLQueryItem(name: "txnId", value: start.txnId)]
        )

        guard let url = URL(string: urlResponse.installUrl) else {
            throw NetworkError.invalidURL
        }

        return url
    }

    public func beginGithubAppDiscovery(redirectURI: String, challenge: String) async throws -> URL {
        let start: TempTransactionResponse = try await apiClient.requestJSON(
            "/integrations/github/app/oauth/start",
            method: .POST,
            payload: StartFlowRequest(challenge: challenge, redirectUri: redirectURI)
        )

        let urlResponse: OAuthURLResponse = try await apiClient.requestJSON(
            "/integrations/github/app/oauth/url",
            queryItems: [URLQueryItem(name: "txnId", value: start.txnId)]
        )

        guard let url = URL(string: urlResponse.oauthUrl) else {
            throw NetworkError.invalidURL
        }

        return url
    }

    public func listGithubAppInstallations(linkedOnly: Bool = false) async throws -> [GithubAppInstallation] {
        let response: GithubInstallationsResponse = try await apiClient.requestJSON(
            GaiaOperation.integrationsListGithubAppInstallations.path,
            queryItems: linkedOnly ? [URLQueryItem(name: "scope", value: "linked")] : [])
        return response.installations
    }

    public func listGithubAppRepositories(installationId: String) async throws -> [GithubInstallationRepository] {
        struct Response: Decodable { let repositories: [GithubInstallationRepository] }
        let operation = try GaiaOperation.integrationsListGithubAppRepositories(installationId: installationId)
        let response: Response = try await apiClient.requestJSON(operation.path)
        return response.repositories
    }

    public func linkGithubAppInstallation(installationId: String, accountLogin: String, accountType: String?)
        async throws
    {
        let _: SuccessResponse = try await apiClient.requestJSON(
            "/integrations/github/app/link-installation",
            method: .POST,
            payload: LinkGithubInstallationRequest(
                installationId: installationId,
                accountLogin: accountLogin,
                accountType: accountType
            )
        )
    }

    public func disconnectIntegration(provider: String, providerAccountUsername: String?, authType: String?)
        async throws
    {
        var queryItems: [URLQueryItem] = []
        if let providerAccountUsername, !providerAccountUsername.isEmpty {
            queryItems.append(URLQueryItem(name: "providerAccountUsername", value: providerAccountUsername))
        }
        if let authType, !authType.isEmpty {
            queryItems.append(URLQueryItem(name: "authType", value: authType))
        }

        _ = try await apiClient.request(
            "/integrations/\(provider)",
            method: .DELETE,
            queryItems: queryItems
        )
    }

    public func setPrimaryIntegration(provider: String, providerAccountId: String) async throws {
        let _: PrimaryIntegrationResponse = try await apiClient.requestJSON(
            "/integrations/\(provider)/\(providerAccountId)/primary",
            method: .PATCH,
            body: nil
        )
    }

    public func startGoogle(capabilities: [String], providerAccountId: String?, redirectURI: String) async throws
        -> GoogleIntegrationStart
    {
        struct Payload: Encodable {
            let capabilities: [String]
            let providerAccountId: String?
            let redirectUri: String
        }
        return try await apiClient.requestJSON(
            "/integrations/google/oauth/start", method: .POST,
            payload: Payload(capabilities: capabilities, providerAccountId: providerAccountId, redirectUri: redirectURI)
        )
    }

    public func googleTransaction(_ id: String) async throws -> GoogleIntegrationTransaction {
        try await apiClient.requestJSON("/integrations/google/oauth/transactions/\(try workspacePathSegment(id))")
    }

    public func googleAccounts() async throws -> GoogleIntegrationAccountsResponse {
        try await apiClient.requestJSON("/integrations/google/accounts")
    }

    public func updateGoogleAccount(_ id: String, enabledCapabilities: [String], capabilityVersion: Int? = nil) async throws {
        struct Payload: Encodable {
            let enabledCapabilities: [String]
            let capabilityVersion: Int?
        }
        try await apiClient.requestVoid(
            "/integrations/google/accounts/\(try workspacePathSegment(id))", method: .PATCH,
            payload: Payload(enabledCapabilities: enabledCapabilities, capabilityVersion: capabilityVersion))
    }

    public func setGoogleDefault(service: String, accountId: String) async throws {
        guard service == "gmail" || service == "drive" || service == "calendar" || service == "contacts" else { throw NetworkError.invalidURL }
        struct Payload: Encodable { let providerAccountId: String }
        try await apiClient.requestVoid(
            "/integrations/google/defaults/\(service)", method: .PUT, payload: Payload(providerAccountId: accountId))
    }

    public func disconnectGoogleAccount(_ id: String) async throws {
        _ = try await apiClient.request(
            "/integrations/google/accounts/\(try workspacePathSegment(id))", method: .DELETE)
    }

    private func workspacePathSegment(_ value: String) throws -> String {
        guard !value.isEmpty, value != ".", value != "..",
            let escaped = value.addingPercentEncoding(
                withAllowedCharacters: CharacterSet.alphanumerics.union(CharacterSet(charactersIn: "-._~")))
        else {
            throw NetworkError.invalidURL
        }
        return escaped
    }

    public func startMicrosoft(capabilities: [String], providerAccountId: String?, redirectURI: String) async throws
        -> MicrosoftIntegrationStart
    {
        struct Payload: Encodable {
            let capabilities: [String]
            let providerAccountId: String?
            let redirectUri: String
        }
        return try await apiClient.requestJSON(
            "/integrations/microsoft/oauth/start", method: .POST,
            payload: Payload(capabilities: capabilities, providerAccountId: providerAccountId, redirectUri: redirectURI)
        )
    }

    public func microsoftTransaction(_ id: String) async throws -> MicrosoftIntegrationTransaction {
        try await apiClient.requestJSON("/integrations/microsoft/oauth/transactions/\(try workspacePathSegment(id))")
    }

    public func microsoftAccounts() async throws -> MicrosoftIntegrationAccountsResponse {
        try await apiClient.requestJSON("/integrations/microsoft/accounts")
    }

    public func updateMicrosoftAccount(_ id: String, enabledCapabilities: [String], capabilityVersion: Int? = nil) async throws {
        struct Payload: Encodable {
            let enabledCapabilities: [String]
            let capabilityVersion: Int?
        }
        try await apiClient.requestVoid(
            "/integrations/microsoft/accounts/\(try workspacePathSegment(id))", method: .PATCH,
            payload: Payload(enabledCapabilities: enabledCapabilities, capabilityVersion: capabilityVersion))
    }

    public func setMicrosoftDefault(service: String, accountId: String) async throws {
        guard service == "outlook" || service == "onedrive" || service == "calendar" || service == "contacts" else {
            throw NetworkError.invalidURL
        }
        struct Payload: Encodable { let providerAccountId: String }
        try await apiClient.requestVoid(
            "/integrations/microsoft/defaults/\(service)", method: .PUT, payload: Payload(providerAccountId: accountId))
    }

    public func disconnectMicrosoftAccount(_ id: String) async throws {
        _ = try await apiClient.request(
            "/integrations/microsoft/accounts/\(try workspacePathSegment(id))", method: .DELETE)
    }

    public func calendars(provider: String, accountId: String) async throws -> [IntegrationCalendar] {
        guard ["google", "microsoft"].contains(provider) else { throw NetworkError.invalidURL }
        let id = try workspacePathSegment(accountId)
        let verify = apiClient.cancellationCheck()
        var calendars: [IntegrationCalendar] = []
        var token: String?
        var seen = Set<String>()
        repeat {
            try Task.checkCancellation()
            try verify()
            let query = token.map { [URLQueryItem(name: "pageToken", value: $0)] } ?? []
            let page: IntegrationCalendarsResponse = try await apiClient.requestJSON(
                "/integrations/\(provider)/accounts/\(id)/calendars", queryItems: query)
            try Task.checkCancellation()
            try verify()
            calendars += page.calendars
            token = page.nextPageToken.flatMap { $0.isEmpty ? nil : $0 }
            if let token, !seen.insert(token).inserted { throw NetworkError.invalidResponse }
        } while token != nil
        var ids = Set<String>()
        return calendars.filter { ids.insert($0.id).inserted }
    }

    public func setDefaultCalendar(provider: String, accountId: String, calendarId: String) async throws {
        guard ["google", "microsoft"].contains(provider) else { throw NetworkError.invalidURL }
        let id = try workspacePathSegment(accountId)
        struct Payload: Encodable { let calendarId: String }
        try await apiClient.requestVoid(
            "/integrations/\(provider)/accounts/\(id)/default-calendar", method: .PUT,
            payload: Payload(calendarId: calendarId))
    }
}
private struct AvailableIntegrationsResponse: Codable {
    let integrations: [AvailableIntegration]
}

private struct ConnectedIntegrationsResponse: Codable {
    let integrations: [ConnectedIntegration]
}

private struct GithubInstallationsResponse: Codable {
    let installations: [GithubAppInstallation]
}

private struct TempTransactionResponse: Codable {
    let txnId: String
}

private struct OAuthURLResponse: Codable {
    let oauthUrl: String
}

private struct InstallURLResponse: Codable {
    let installUrl: String
}

private struct SuccessResponse: Codable {
    let success: Bool?
}

private struct PrimaryIntegrationResponse: Codable {
    let message: String?
}

private struct StartFlowRequest: Codable {
    let challenge: String
    let redirectUri: String
}

private struct LinkGithubInstallationRequest: Codable {
    let installationId: String
    let accountLogin: String
    let accountType: String?
}
