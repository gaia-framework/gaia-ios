import GaiaSDK
import Foundation

enum GaiaNetworkSession {
    static var isolatedConfiguration: URLSessionConfiguration {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.httpCookieStorage = nil
        configuration.httpShouldSetCookies = false
        configuration.urlCredentialStorage = nil
        configuration.urlCache = nil
        configuration.requestCachePolicy = .reloadIgnoringLocalCacheData
        return configuration
    }

    static let isolated = URLSession(configuration: isolatedConfiguration, delegate: RefuseRedirects(), delegateQueue: nil)
    static var current: URLSession { ServerProfile.isSelectable ? isolated : .shared }
}

struct APIClientConfiguration {
    let baseURL: String
    let apiVersion: String
    let apiKey: String

    static func apiRoot(baseURL: String, apiVersion: String) -> String {
        let base = baseURL.trimmingCharacters(in: CharacterSet(charactersIn: "/"))
        let version = apiVersion.trimmingCharacters(in: CharacterSet(charactersIn: "/"))
        return version.isEmpty ? base : base + "/" + version
    }
}

final class APIClient: GaiaClient, @unchecked Sendable {
    private let session: URLSession
    private let configuration: APIClientConfiguration
    private let encoder: JSONEncoder
    private let decoder: JSONDecoder
    @MainActor private var approvalScopeCache: (authority: UUID, scope: VoiceApprovalDecisionScope)?

    init(
        session: URLSession = .shared,
        configuration: APIClientConfiguration,
        encoder: JSONEncoder = JSONEncoder(),
        decoder: JSONDecoder = JSONDecoder()
    ) {
        self.session = ServerProfile.isSelectable && session === URLSession.shared ? GaiaNetworkSession.isolated : session
        self.configuration = configuration
        self.encoder = encoder
        self.decoder = decoder
        super.init(endpoint: URL(string: APIClientConfiguration.apiRoot(baseURL: configuration.baseURL, apiVersion: configuration.apiVersion)) ?? URL(fileURLWithPath: "/"),
                   apiKey: configuration.apiKey, session: self.session, encoder: encoder, decoder: decoder,
                   allowsRequest: { !ServerProfile.isSelectable || ServerProfile.current?.ownsRequest($0) == true },
                   captureSession: {
                       guard ServerProfile.isSelectable else { return nil }
                       let snapshot = OAuthCredentialState.shared.snapshot()
                       return {
                           guard OAuthCredentialState.shared.isCurrent(snapshot) else { throw OAuthCredentialState.Failure.obsolete }
                       }
                   }, bearerToken: { KeychainHelper.bearerToken(for: $0) })
    }

    #if DEBUG && targetEnvironment(simulator)
    /// Isolated simulator transport. Never load credentials, follow redirects or use the configured server.
    init(continuityFixturePort port: UInt16) {
        let base = "http://127.0.0.1:\(port)"
        session = GaiaNetworkSession.isolated
        configuration = .init(baseURL: base, apiVersion: "api/v1", apiKey: "")
        encoder = JSONEncoder()
        decoder = JSONDecoder()
        super.init(endpoint: URL(string: base + "/api/v1")!, session: session,
                   allowsRequest: { $0.scheme == "http" && $0.host == "127.0.0.1" && $0.port == Int(port) },
                   bearerToken: { _ in "simulator-fixture" })
    }
    #endif

    var baseURL: String {
        configuration.baseURL
    }

    var authorizationGeneration: UUID { OAuthCredentialState.shared.currentAuthority }

    @MainActor func approvalDecisionScope() async throws -> VoiceApprovalDecisionScope {
        let authorization = OAuthCredentialState.shared.snapshot()
        guard authorization.accessToken != nil else { throw OAuthCredentialState.Failure.missingCredential }
        if let cached = approvalScopeCache, cached.authority == authorization.authority { return cached.scope }
        let accountID = try await users.currentAccountID()
        guard OAuthCredentialState.shared.isCurrent(authorization) else { throw OAuthCredentialState.Failure.obsolete }
        let scope = try VoiceApprovalDecisionScope(server: apiRoot, accountId: accountID)
        approvalScopeCache = (authorization.authority, scope)
        return scope
    }

    func renewWebSocketAuthorization(challenge: String, bearerToken: String) async throws -> WebSocketRenewalClient.Grant {
        struct Payload: Encodable { let challenge: String }
        var request = try buildRequest("/auth/websocket/renewal", method: .POST, queryItems: [],
            body: encoder.encode(Payload(challenge: challenge)), headers: ["Authorization": "Bearer \(bearerToken)"], requiresAuth: false)
        request.timeoutInterval = 10
        let (data, response) = try await session.data(for: request)
        _ = try validate(response: response, data: data)
        return try decoder.decode(WebSocketRenewalClient.Grant.self, from: data)
    }

    func makeWebSocketRequest(
        route: String,
        queryItems: [URLQueryItem] = [],
        headers: [String: String] = [:],
        requiresAuth: Bool = true
    ) throws -> URLRequest {
        guard var components = URLComponents(string: normalizedBaseURL()) else {
            throw NetworkError.invalidURL
        }

        let normalizedRoute = route.trimmingCharacters(in: CharacterSet(charactersIn: "/"))
        guard !normalizedRoute.isEmpty else {
            throw NetworkError.invalidURL
        }

        components.scheme = components.scheme == "https" ? "wss" : "ws"

        // A discovered REST prefix applies only to HTTP. GAIA serves sockets at the issuer root.
        var basePath = ServerProfile.isSelectable ? "" : components.path
        if basePath.hasSuffix("/api") {
            basePath.removeLast(4)
        }
        if basePath.hasSuffix("/") {
            basePath.removeLast()
        }

        components.path = basePath + "/" + normalizedRoute
        components.queryItems = queryItems.isEmpty ? nil : queryItems

        guard let url = components.url else {
            throw NetworkError.invalidURL
        }

        if ServerProfile.isSelectable, ServerProfile.current?.ownsRequest(url) != true {
            throw NetworkError.invalidURL
        }
        var request = URLRequest(url: url)
        if !configuration.apiKey.isEmpty {
            request.setValue(configuration.apiKey, forHTTPHeaderField: "x-api-key")
        }

        if requiresAuth {
            guard let token = KeychainHelper.bearerToken(for: url), !token.isEmpty else {
                throw NetworkError.missingBearerToken
            }

            request.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization")
        }

        for (header, value) in headers {
            request.setValue(value, forHTTPHeaderField: header)
        }

        return request
    }

    /// URLSession writes to disk as bytes arrive; callers own and promptly remove the returned file.
    func downloadGoogleFile(_ id: String, provider: String = "google") async throws -> GoogleDownloadExport {
        guard ["google", "microsoft"].contains(provider) else { throw NetworkError.invalidURL }
        let path = "/integrations/\(provider)/downloads/\(id)"
        guard GoogleDownloadLink.id(path) == id else { throw NetworkError.invalidURL }
        let authority = authorizationGeneration
        var request = try buildRequest(path, method: .GET, queryItems: [], body: nil, headers: [:], requiresAuth: true)
        request.cachePolicy = .reloadIgnoringLocalCacheData
        request.timeoutInterval = 120
        let (bytes, response) = try await session.bytes(for: request, delegate: GoogleDownloadNoRedirect())
        guard let http = response as? HTTPURLResponse, (200..<300).contains(http.statusCode),
              response.expectedContentLength <= GoogleDownloadLink.maximumBytes else { throw NetworkError.invalidResponse }
        let root = GoogleDownloadExport.directory
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        GoogleDownloadExport.cleanupExpired()
        let directory = root.appendingPathComponent(UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: false)
        let name = GoogleDownloadLink.fileName(contentDisposition: http.value(forHTTPHeaderField: "Content-Disposition"),
            suggested: response.suggestedFilename)
        let file = directory.appendingPathComponent(name)
        var complete = false
        defer { if !complete { try? FileManager.default.removeItem(at: directory) } }
        guard FileManager.default.createFile(atPath: file.path, contents: nil) else { throw NetworkError.invalidResponse }
        let output = try FileHandle(forWritingTo: file)
        defer { try? output.close() }
        var buffer = Data()
        var count = 0
        for try await byte in bytes {
            guard count < GoogleDownloadLink.maximumBytes else { throw NetworkError.invalidResponse }
            buffer.append(byte)
            count += 1
            if buffer.count >= 32 * 1024 {
                try Task.checkCancellation()
                guard authorizationGeneration == authority else { throw NetworkError.invalidResponse }
                try output.write(contentsOf: buffer)
                buffer.removeAll(keepingCapacity: true)
            }
        }
        try Task.checkCancellation()
        guard authorizationGeneration == authority else { throw NetworkError.invalidResponse }
        try output.write(contentsOf: buffer)
        complete = true
        return GoogleDownloadExport(url: file)
    }

    /// URLSession writes to disk as bytes arrive; callers own and promptly remove the returned file.
    func downloadFile(_ path: String, queryItems: [URLQueryItem] = []) async throws -> URL {
        let authority = authorizationGeneration
        var request = try buildRequest(path, method: .GET, queryItems: queryItems, body: nil, headers: [:], requiresAuth: true)
        request.cachePolicy = .reloadIgnoringLocalCacheData
        request.timeoutInterval = 900
        let (file, response) = try await session.download(for: request)
        do {
            guard authorizationGeneration == authority else { throw OAuthCredentialState.Failure.obsolete }
            _ = try validate(response: response, data: nil)
            try Task.checkCancellation()
            return file
        } catch { try? FileManager.default.removeItem(at: file); throw error }
    }

    private func normalizedBaseURL() -> String {
        configuration.baseURL.hasSuffix("/")
            ? String(configuration.baseURL.dropLast())
            : configuration.baseURL
    }

}

private final class GoogleDownloadNoRedirect: NSObject, URLSessionTaskDelegate, @unchecked Sendable {
    func urlSession(_ session: URLSession, task: URLSessionTask, willPerformHTTPRedirection response: HTTPURLResponse,
                    newRequest request: URLRequest, completionHandler: @escaping (URLRequest?) -> Void) {
        completionHandler(nil)
    }
}
