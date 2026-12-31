import Foundation

/// An authenticated client for one GAIA API endpoint. Create a new client when switching deployments.
/// The transport is immutable. Subclasses must isolate any additional mutable state.
open class GaiaClient: @unchecked Sendable {
    private let session: URLSession
    private let encoder: JSONEncoder
    private let decoder: JSONDecoder
    private let apiKey: String
    private let bearerToken: (@Sendable (URL) -> String?)?
    private let allowsRequest: @Sendable (URL) -> Bool
    let captureSession: @Sendable () -> (@Sendable () throws -> Void)?
    public let apiRoot: String

    public var accountAccess: AccountAccessClient { AccountAccessClient(apiClient: self) }
    public var users: UsersClient { UsersClient(apiClient: self) }
    public var assistants: AssistantsClient { AssistantsClient(apiClient: self) }
    public var agentTeams: AgentTeamsClient { AgentTeamsClient(api: self) }
    public var codeSessions: CodeSessionsClient { CodeSessionsClient(api: self) }
    public var subagents: SubagentsClient { SubagentsClient(apiClient: self) }
    public var integrations: IntegrationsClient { IntegrationsClient(apiClient: self) }
    public var models: ModelsClient { ModelsClient(api: self) }
    public var chat: ChatClient { ChatClient(api: self) }
    public var media: MediaClient { MediaClient(apiClient: self) }
    public var speech: SpeechClient { SpeechClient(apiClient: self) }
    public var voice: VoiceClient { VoiceClient(apiClient: self) }
    public var notifications: NotificationService { NotificationService(apiClient: self) }
    public var watchers: WatchersService { WatchersService(apiClient: self) }
    public var workflows: WorkflowsService { WorkflowsService(api: self) }
    public var tasks: ScheduledTasksService { ScheduledTasksService(apiClient: self) }
    public var memories: MemoryService { MemoryService(apiClient: self) }
    public var adaptiveIdentity: AdaptiveIdentityClient { AdaptiveIdentityClient(api: self) }
    public var activity: ActivityClient { ActivityClient(api: self) }
    public var insights: InsightsClient { InsightsClient(api: self) }
    public var connectedDevices: ConnectedDeviceService { ConnectedDeviceService(apiClient: self) }
    public var realtimeMedia: RealtimeMediaService { RealtimeMediaService(apiClient: self) }
    public var prompts: PromptsService { PromptsService(apiClient: self) }
    public var tools: ToolService { ToolService(apiClient: self) }
    public var projects: ProjectsClient { ProjectsClient(api: self) }
    public var runs: RunsClient { RunsClient(apiClient: self) }
    public var conversations: ConversationsClient { ConversationsClient(apiClient: self) }
    public var embeddings: EmbeddingsClient { EmbeddingsClient(api: self) }
    public var computers: ComputersClient { ComputersClient(client: self, verify: captureSession() ?? { /* Stateless clients have no session to verify. */ }) }

    /// Use a deployment-issued API key independently of a signed-in user.
    public convenience init(endpoint: URL, apiKey: String, session: URLSession? = nil) {
        self.init(endpoint: endpoint, apiKey: apiKey, session: session, bearerToken: nil)
    }

    public init(
        endpoint: URL, apiKey: String = "", session: URLSession? = nil,
        encoder: JSONEncoder = JSONEncoder(), decoder: JSONDecoder = JSONDecoder(),
        allowsRequest: @escaping @Sendable (URL) -> Bool = { _ in true },
        captureSession: @escaping @Sendable () -> (@Sendable () throws -> Void)? = { nil },
        bearerToken: (@Sendable (URL) -> String?)?
    ) {
        let root = endpoint.absoluteString.trimmingCharacters(in: CharacterSet(charactersIn: "/"))
        self.apiRoot = root
        self.apiKey = apiKey
        self.encoder = encoder
        self.decoder = decoder
        self.bearerToken = bearerToken
        self.captureSession = captureSession
        self.allowsRequest = { url in
            guard ["https", "http"].contains(url.scheme?.lowercased() ?? ""), endpoint.host != nil,
                endpoint.query == nil, endpoint.fragment == nil,
                url.scheme == endpoint.scheme, url.host == endpoint.host, url.port == endpoint.port,
                url.user == nil, url.password == nil
            else { return false }
            return allowsRequest(url)
        }
        if let session {
            self.session = session
        } else {
            let config = URLSessionConfiguration.ephemeral
            config.httpShouldSetCookies = false
            config.httpCookieStorage = nil
            config.urlCredentialStorage = nil
            config.urlCache = nil
            self.session = URLSession(configuration: config, delegate: RejectRedirects(), delegateQueue: nil)
        }
    }

    public func request(
        _ path: String,
        method: HTTPMethod = .GET,
        queryItems: [URLQueryItem] = [],
        body: Data? = nil,
        headers: [String: String] = [:],
        requiresAuth: Bool = true
    ) async throws -> (Data, HTTPURLResponse) {
        let (data, response) = try await rawResponse(
            path, method: method, queryItems: queryItems,
            body: body, headers: headers, requiresAuth: requiresAuth)
        return (data, try validate(response: response, data: data))
    }

    // Multi-step mutations and paginated calendars treat a session change as cancellation.
    func cancellationCheck() -> @Sendable () throws -> Void {
        let verify = captureSession()
        return {
            do { try verify?() } catch { throw CancellationError() }
        }
    }

    func rawResponse(
        _ path: String,
        method: HTTPMethod = .GET,
        queryItems: [URLQueryItem] = [],
        body: Data? = nil,
        headers: [String: String] = [:],
        requiresAuth: Bool = true
    ) async throws -> (Data, URLResponse) {
        let verify = requiresAuth ? captureSession() : nil
        let request = try buildRequest(
            path,
            method: method,
            queryItems: queryItems,
            body: body,
            headers: headers,
            requiresAuth: requiresAuth
        )
        return try await loadData(request, verify: verify)
    }

    /// URLSession reads the multipart body from disk. The caller retains the file until this returns.
    func upload(_ path: String, file: URL, contentType: String) async throws -> Data {
        let verify = cancellationCheck()
        var request = try buildRequest(path, method: .POST, queryItems: [], body: nil,
                                       headers: ["Content-Type": contentType], requiresAuth: true)
        request.timeoutInterval = 300
        try Task.checkCancellation()
        try verify()
        let (data, response) = try await session.upload(for: request, fromFile: file)
        try verify()
        _ = try validate(response: response, data: data)
        return data
    }

    func loadData(_ request: URLRequest, verify: (@Sendable () throws -> Void)?) async throws -> (Data, URLResponse) {
        let (data, response) = try await session.data(for: request)
        try verify?()
        return (data, response)
    }

    public func requestJSON<Response: Decodable>(
        _ path: String,
        method: HTTPMethod = .GET,
        queryItems: [URLQueryItem] = [],
        body: Data? = nil,
        headers: [String: String] = [:],
        requiresAuth: Bool = true,
        responseType: Response.Type = Response.self
    ) async throws -> Response {
        let (data, _) = try await request(
            path,
            method: method,
            queryItems: queryItems,
            body: body,
            headers: headers,
            requiresAuth: requiresAuth
        )

        guard !data.isEmpty else {
            throw NetworkError.noData
        }

        do {
            return try decoder.decode(responseType, from: data)
        } catch {
            logDecodingFailure(path: path, error: error, data: data)
            throw NetworkError.decodingFailed(error)
        }
    }

    public func requestJSON<Request: Encodable, Response: Decodable>(
        _ path: String,
        method: HTTPMethod,
        payload: Request,
        headers: [String: String] = [:],
        requiresAuth: Bool = true,
        responseType: Response.Type = Response.self
    ) async throws -> Response {
        let body: Data
        do {
            body = try encoder.encode(payload)
        } catch {
            throw NetworkError.encodingFailed(error)
        }

        return try await requestJSON(
            path,
            method: method,
            body: body,
            headers: headers,
            requiresAuth: requiresAuth,
            responseType: responseType
        )
    }

    public func requestVoid<Request: Encodable>(
        _ path: String,
        method: HTTPMethod,
        payload: Request,
        headers: [String: String] = [:],
        requiresAuth: Bool = true
    ) async throws {
        let body: Data
        do {
            body = try encoder.encode(payload)
        } catch {
            throw NetworkError.encodingFailed(error)
        }

        _ = try await request(
            path,
            method: method,
            body: body,
            headers: headers,
            requiresAuth: requiresAuth
        )
    }

    public func openStream(
        _ path: String,
        queryItems: [URLQueryItem] = [],
        headers: [String: String] = [:],
        requiresAuth: Bool = true,
        method: HTTPMethod = .GET,
        body: Data? = nil,
        timeoutInterval: TimeInterval? = nil
    ) async throws -> (URLSession.AsyncBytes, HTTPURLResponse) {
        let verify = requiresAuth ? captureSession() : nil
        var request = try buildRequest(
            path,
            method: method,
            queryItems: queryItems,
            body: body,
            headers: headers,
            requiresAuth: requiresAuth
        )
        if let timeoutInterval { request.timeoutInterval = timeoutInterval }
        return try await loadStream(request, verify: verify)
    }

    func loadStream(_ request: URLRequest, verify: (@Sendable () throws -> Void)?) async throws -> (URLSession.AsyncBytes, HTTPURLResponse) {
        let (bytes, response) = try await session.bytes(for: request)
        do {
            try verify?()
            return (bytes, try validate(response: response, data: nil))
        } catch {
            bytes.task.cancel()
            throw error
        }
    }

    public func encode<Request: Encodable>(_ payload: Request) throws -> Data {
        do {
            return try encoder.encode(payload)
        } catch {
            throw NetworkError.encodingFailed(error)
        }
    }

    public func decode<Response: Decodable>(_ type: Response.Type, from data: Data) throws -> Response {
        do {
            return try decoder.decode(type, from: data)
        } catch {
            logDecodingFailure(path: "<manual>", error: error, data: data)
            throw NetworkError.decodingFailed(error)
        }
    }

    public func logDecodingFailure(path: String, error: Error, data _: Data) {
        print("[APIClient] Decoding failed for \(path): \(type(of: error))")
    }

    public func buildRequest(
        _ path: String,
        method: HTTPMethod,
        queryItems: [URLQueryItem],
        body: Data?,
        headers: [String: String],
        requiresAuth: Bool
    ) throws -> URLRequest {
        var request = try baseRequest(path, method: method, queryItems: queryItems, body: body)
        if !apiKey.isEmpty { request.setValue(apiKey, forHTTPHeaderField: "x-api-key") }
        if requiresAuth {
            if let url = request.url, let token = bearerToken?(url), !token.isEmpty {
                request.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization")
            } else if bearerToken != nil || apiKey.isEmpty {
                throw NetworkError.missingBearerToken
            }
        }
        for (header, value) in headers { request.setValue(value, forHTTPHeaderField: header) }
        return request
    }

    func operationRequest(_ operation: GaiaOperation, query: [URLQueryItem],
                          headers: [String: String], body: Data?) throws -> URLRequest {
        var request = try baseRequest(operation.path, method: operation.method, queryItems: query, body: body)
        for (header, value) in headers { request.setValue(value, forHTTPHeaderField: header) }
        guard operation.access != .anonymous else { return request }
        if let url = request.url, let token = bearerToken?(url), !token.isEmpty {
            request.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization")
        } else if bearerToken == nil && operation.access.acceptsAPIKey && !apiKey.isEmpty {
            request.setValue(apiKey, forHTTPHeaderField: "x-api-key")
        } else if operation.requiresAuth {
            throw NetworkError.missingBearerToken
        }
        return request
    }

    private func baseRequest(_ path: String, method: HTTPMethod, queryItems: [URLQueryItem], body: Data?) throws -> URLRequest {
        guard path.hasPrefix("/"), !path.hasPrefix("//"), var components = URLComponents(string: apiRoot + path) else {
            throw NetworkError.invalidURL
        }

        // Resource IDs and paths cannot navigate out of the selected deployment's API mount.
        guard components.fragment == nil, let decoded = components.percentEncodedPath.removingPercentEncoding,
            !decoded.contains("\\"), !decoded.split(separator: "/").contains(where: { $0 == "." || $0 == ".." })
        else { throw NetworkError.invalidURL }

        if !queryItems.isEmpty {
            components.queryItems = queryItems
            // Foundation leaves '+' literal while form-style routers interpret
            // it as a space. Preserve opaque cursors and C++ paths byte-for-byte.
            if path.hasPrefix(CodeRoute.prefix) {
                components.percentEncodedQuery = components.percentEncodedQuery?.replacingOccurrences(of: "+", with: "%2B")
            }
        }

        guard let url = components.url else {
            throw NetworkError.invalidURL
        }

        if !allowsRequest(url) {
            throw NetworkError.invalidURL
        }
        var request = URLRequest(url: url)
        request.httpMethod = method.rawValue
        request.httpBody = body
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.setValue("application/json", forHTTPHeaderField: "Accept")

        return request
    }

    public func validate(response: URLResponse, data: Data?) throws -> HTTPURLResponse {
        guard let httpResponse = response as? HTTPURLResponse else {
            throw NetworkError.invalidResponse
        }

        guard (200...299).contains(httpResponse.statusCode) else {
            let errorPayload = data.flatMap(Self.extractErrorPayload(from:)).map {
                (message: NetworkError.readableServerMessage($0.message), code: $0.code)
            }
            if let errorPayload, errorPayload.message != nil || errorPayload.code != nil {
                throw NetworkError.apiError(
                    statusCode: httpResponse.statusCode,
                    message: errorPayload.message,
                    code: errorPayload.code
                )
            }

            throw NetworkError.httpError(statusCode: httpResponse.statusCode, message: nil)
        }

        return httpResponse
    }

    private static func extractErrorPayload(from data: Data) -> (message: String?, code: String?) {
        guard !data.isEmpty else {
            return (nil, nil)
        }

        if let errorResponse = try? JSONDecoder().decode(APIErrorResponse.self, from: data) {
            return (errorResponse.error ?? errorResponse.message, errorResponse.code)
        }

        if let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any] {
            return (
                object["error"] as? String ?? object["message"] as? String,
                object["code"] as? String
            )
        }

        return (String(data: data, encoding: .utf8), nil)
    }
}

private struct APIErrorResponse: Decodable {
    let error: String?
    let message: String?
    let code: String?
}

final class RejectRedirects: NSObject, URLSessionTaskDelegate, @unchecked Sendable {
    func urlSession(
        _: URLSession, task _: URLSessionTask, willPerformHTTPRedirection _: HTTPURLResponse,
        newRequest _: URLRequest, completionHandler: @escaping (URLRequest?) -> Void
    ) {
        completionHandler(nil)
    }
}
