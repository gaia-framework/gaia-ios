import GaiaSDK
import Foundation
import AuthenticationServices
import CryptoKit

extension Notification.Name {
    /// Posted on MainActor before logout, and when local credentials are cleared.
    static let gaiaSessionEnding = Notification.Name("gaia.session.ending")
    static let gaiaAuthorizationChanged = Notification.Name("gaia.authorization.changed")
}

extension OAuthCredentialState {
    static let shared = OAuthCredentialState(read: { KeychainHelper.getFromKeychain(key: $0) },
        write: { KeychainHelper.storeInKeychain(key: $0, value: $1) }, remove: { KeychainHelper.deleteFromKeychain(key: $0) },
        changed: {
            Task { @MainActor in
                NotificationCenter.default.post(name: .gaiaAuthorizationChanged, object: nil)
                if KeychainHelper.getFromKeychain(key: "BEARER_TOKEN") == nil {
                    NotificationCenter.default.post(name: .gaiaSessionEnding, object: nil)
                }
            }
        })
}

class AuthService {
    private let session: URLSession
    private let apiRoot: String
    private let apiKey: String
    let serverProfile: ServerProfile?
    private let oauthRedirectURI: String
    private let apiClient: APIClient
    @MainActor private static var activeBrowserFlow: BrowserFlow?
    @TaskLocal private static var browserFlowID: UUID?

    init(baseURL: String, apiVersion: String, apiKey: String, oauthRedirectURI: String? = nil, apiClient: APIClient? = nil) {
        let profile = ServerProfile.current
        self.serverProfile = profile
        self.session = GaiaNetworkSession.current
        self.apiRoot = APIClientConfiguration.apiRoot(baseURL: baseURL, apiVersion: apiVersion)
        self.apiKey = apiKey
        self.oauthRedirectURI = oauthRedirectURI ?? ServerProfile.loginReturn
        self.apiClient = apiClient ?? APIClient(
            configuration: APIClientConfiguration(
                baseURL: baseURL,
                apiVersion: apiVersion,
                apiKey: apiKey
            )
        )
    }

    @MainActor
    func withExclusiveBrowserFlow<T>(signingIn: Bool = false, _ operation: @MainActor () async throws -> T) async throws -> T {
        guard AuthService.activeBrowserFlow == nil else { throw NetworkError.browserAuthenticationInProgress }
        guard serverProfile == ServerProfile.current else { throw OAuthCredentialState.Failure.obsolete }
        let flow = BrowserFlow(owner: self, signingIn: signingIn)
        AuthService.activeBrowserFlow = flow
        defer {
            if AuthService.activeBrowserFlow === flow { AuthService.activeBrowserFlow = nil }
        }
        return try await AuthService.$browserFlowID.withValue(flow.id) {
            let result = try await operation()
            try requireCurrentBrowserFlow()
            return result
        }
    }

    @MainActor
    @discardableResult
    private func requireCurrentBrowserFlow() throws -> BrowserFlow {
        guard let flow = AuthService.activeBrowserFlow, flow.owner === self,
              flow.id == AuthService.browserFlowID, serverProfile == ServerProfile.current else {
            throw OAuthCredentialState.Failure.obsolete
        }
        return flow
    }

    @MainActor
    func signInWithBrowser(presentationAnchor: ASPresentationAnchor, requiringAccount accountID: String? = nil) async throws -> TokenResponse {
        guard serverProfile != nil else { throw OAuthCredentialState.Failure.obsolete }
        return try await withExclusiveBrowserFlow(signingIn: true) {
            try await performBrowserSignIn(presentationAnchor: presentationAnchor, requiringAccount: accountID)
        }
    }

    @MainActor
    private func performBrowserSignIn(presentationAnchor: ASPresentationAnchor, requiringAccount accountID: String?) async throws -> TokenResponse {
        let signInAttempt = OAuthCredentialState.shared.beginSignIn()
        let verifier = Self.base64URL(Data((0..<64).map { _ in UInt8.random(in: .min ... .max) }))
        let challenge = Self.base64URL(Data(SHA256.hash(data: Data(verifier.utf8))))
        let state = Self.base64URL(Data((0..<32).map { _ in UInt8.random(in: .min ... .max) }))
        guard let redirectURL = URL(string: oauthRedirectURI) else { throw NetworkError.invalidURL }
        let target = try AppleWebReturn(redirectURL)
        let redirectURI = redirectURL.absoluteString

        guard var components = URLComponents(string: "\(apiRoot)/oauth/authorize") else {
            throw NetworkError.invalidURL
        }
        components.queryItems = [
            URLQueryItem(name: "client_id", value: "gaia-ios"),
            URLQueryItem(name: "response_type", value: "code"),
            URLQueryItem(name: "redirect_uri", value: redirectURI),
            URLQueryItem(name: "code_challenge", value: challenge),
            URLQueryItem(name: "code_challenge_method", value: "S256"),
            URLQueryItem(name: "scope", value: "openid profile offline_access"),
            URLQueryItem(name: "state", value: state),
        ]
        if accountID != nil {
            components.queryItems?.append(URLQueryItem(name: "prompt", value: "login"))
        }
        guard let authorizeURL = components.url else {
            throw NetworkError.invalidURL
        }

        let callbackURL = try await presentBrowser(at: authorizeURL, target: target, presentationAnchor: presentationAnchor)
        guard let callback = URLComponents(url: callbackURL, resolvingAgainstBaseURL: false),
              serverProfile == nil || callback.queryItems?.first(where: { $0.name == "iss" })?.value == serverProfile?.issuer.absoluteString,
              callback.queryItems?.first(where: { $0.name == "state" })?.value == state else {
            throw NetworkError.invalidResponse
        }
        if callback.queryItems?.contains(where: { $0.name == "error" }) == true {
            throw NetworkError.apiError(statusCode: 403, message: "This account could not authorize GAIA on the selected server.", code: "access_denied")
        }
        guard let code = callback.queryItems?.first(where: { $0.name == "code" })?.value,
              !code.isEmpty else {
            throw NetworkError.invalidResponse
        }

        guard serverProfile == ServerProfile.current else { throw OAuthCredentialState.Failure.obsolete }
        let response = try await exchangeToken([
            "grant_type": "authorization_code",
            "client_id": "gaia-ios",
            "code": code,
            "redirect_uri": redirectURI,
            "code_verifier": verifier,
        ])
        try Task.checkCancellation()
        guard serverProfile == ServerProfile.current else { throw OAuthCredentialState.Failure.obsolete }
        do {
            try OAuthCredentialState.shared.commitSignIn(response, attempt: signInAttempt, requiringAccount: accountID)
        } catch NetworkError.reauthenticationAccountMismatch {
            try? await revokeRefreshToken(response.refreshToken)
            throw NetworkError.reauthenticationAccountMismatch
        }
        return response
    }

    @MainActor
    func cancelBrowserSignIn() {
        guard let flow = AuthService.activeBrowserFlow, flow.owner === self, flow.signingIn else { return }
        cancelBrowserFlowsForServer()
    }

    @MainActor
    func cancelBrowserFlowsForServer() {
        guard let flow = AuthService.activeBrowserFlow, flow.owner.serverProfile == serverProfile else { return }
        AuthService.activeBrowserFlow = nil
        if flow.signingIn { OAuthCredentialState.shared.cancelSignIn() }
        flow.cancel()
    }

    func refreshTokenAsync() async throws -> String {
        try await Self.refreshSocketCredential(apiRoot: apiRoot)
    }

    static func refreshSocketCredential(apiRoot: String) async throws -> String {
        let expected = OAuthCredentialState.shared.snapshot()
        guard ServerProfile.current?.api.absoluteString == apiRoot else {
            throw OAuthCredentialState.Failure.obsolete
        }
        guard expected.refreshToken != nil else { throw OAuthCredentialState.Failure.missingCredential }
        guard let url = URL(string: "\(apiRoot)/oauth/token") else { throw NetworkError.invalidURL }
        return try await OAuthRefreshCoordinator.shared.refresh(endpoint: url, expected: expected, session: GaiaNetworkSession.current)
    }

    func logoutAsync() async throws {
        if let token = try await endLocalSession() {
            try await revokeRefreshToken(token)
        }
    }

    @MainActor
    func endLocalSession() throws -> String? {
        guard serverProfile == ServerProfile.current else { throw OAuthCredentialState.Failure.obsolete }
        cancelBrowserFlowsForServer()
        // Audio stops as soon as logout starts, even when token revocation is slow or unavailable.
        NotificationCenter.default.post(name: .gaiaSessionEnding, object: nil)
        let refreshToken = OAuthCredentialState.shared.snapshot().refreshToken
        clearSessionCredentials()
        return refreshToken
    }

    func revokeRefreshToken(_ refreshToken: String) async throws {
        guard let url = URL(string: "\(apiRoot)/oauth/revoke") else {
            throw NetworkError.invalidURL
        }
        var request = URLRequest(url: url)
        request.httpMethod = "POST"
        request.setValue("application/x-www-form-urlencoded", forHTTPHeaderField: "Content-Type")
        request.httpBody = Self.formBody([
            "client_id": "gaia-ios",
            "token": refreshToken,
            "token_type_hint": "refresh_token",
        ])
        let (_, response) = try await session.data(for: request)
        guard let httpResponse = response as? HTTPURLResponse,
              (200 ... 299).contains(httpResponse.statusCode) else {
            throw NetworkError.invalidResponse
        }
    }

    private func exchangeToken(_ fields: [String: String]) async throws -> TokenResponse {
        guard let url = URL(string: "\(apiRoot)/oauth/token") else {
            throw NetworkError.invalidURL
        }
        var request = URLRequest(url: url)
        request.httpMethod = "POST"
        request.setValue("application/x-www-form-urlencoded", forHTTPHeaderField: "Content-Type")
        request.httpBody = Self.formBody(fields)
        let (data, response) = try await session.data(for: request)
        guard let httpResponse = response as? HTTPURLResponse,
              (200 ... 299).contains(httpResponse.statusCode) else {
            throw NetworkError.invalidResponse
        }
        return try JSONDecoder().decode(TokenResponse.self, from: data)
    }

    private func clearSessionCredentials() { OAuthCredentialState.shared.clear() }

    private static func formBody(_ fields: [String: String]) -> Data? {
        var components = URLComponents()
        components.queryItems = fields.sorted(by: { $0.key < $1.key }).map(URLQueryItem.init)
        return components.percentEncodedQuery?.data(using: .utf8)
    }

    private static func base64URL(_ data: Data) -> String {
        data.base64EncodedString().replacingOccurrences(of: "+", with: "-").replacingOccurrences(of: "/", with: "_").replacingOccurrences(of: "=", with: "")
    }

    var accountAccess: AccountAccessClient { apiClient.accountAccess }

    func revokeAllAuthorizationSessions() async throws -> Int {
        let expected = OAuthCredentialState.shared.snapshot()
        let revoked = try await accountAccess.revokeAllAuthorizationSessions()
        OAuthCredentialState.shared.clear(expected: expected)
        return revoked
    }

    func accountAccessReturn() throws -> URL {
        guard let serverProfile, serverProfile == ServerProfile.current else { throw OAuthCredentialState.Failure.obsolete }
        let state = Self.base64URL(Data((0..<32).map { _ in UInt8.random(in: .min ... .max) }))
        guard !ServerProfile.accountReturn.isEmpty, let url = URL(string: ServerProfile.accountReturn + "?client_state=" + state) else { throw NetworkError.invalidURL }
        return url
    }

    @MainActor
    func verifyHostedPasskey(action: String, nickname: String? = nil, presentationAnchor: ASPresentationAnchor) async throws -> String {
        try await withExclusiveBrowserFlow {
            try await performHostedPasskey(action: action, nickname: nickname, presentationAnchor: presentationAnchor)
        }
    }

    @MainActor
    private func performHostedPasskey(action: String, nickname: String?, presentationAnchor: ASPresentationAnchor) async throws -> String {
        let callback = try accountAccessReturn()
        let start = try await accountAccess.startHostedPasskey(
            action: action, nickname: nickname, redirectURI: callback.absoluteString)
        guard start.action == action, isHostedFrontend(start.authorizationUrl) else { throw NetworkError.invalidResponse }
        let target = try AppleWebReturn(callback, accountAccess: true)
        let result = try await presentBrowser(at: start.authorizationUrl, target: target, presentationAnchor: presentationAnchor)
        let items = URLComponents(url: result, resolvingAgainstBaseURL: false)?.queryItems ?? []
        guard items.contains(URLQueryItem(name: "passkeyStatus", value: "success")),
              items.contains(URLQueryItem(name: "passkeyAction", value: action)),
              serverProfile == ServerProfile.current else { throw NetworkError.invalidResponse }
        return start.actionToken
    }

    func isHostedFrontend(_ url: URL) -> Bool {
        guard let serverProfile, var parts = URLComponents(url: url, resolvingAgainstBaseURL: false),
              parts.fragment == nil else { return false }
        parts.query = nil
        guard let address = parts.url else { return false }
        return ServerProfile.sharesHTTPSOrigin(address, serverProfile.frontend)
    }

    @MainActor
    func completeProviderRedirectLink(
        authorizationURL: URL,
        callbackURL: URL,
        presentationAnchor: ASPresentationAnchor
    ) async throws -> URL {
        guard authorizationURL.scheme == "https", authorizationURL.host != nil,
              authorizationURL.user == nil, authorizationURL.password == nil else { throw NetworkError.invalidURL }
        let target = try AppleWebReturn(callbackURL, accountAccess: true)
        return try await presentBrowser(at: authorizationURL, target: target, presentationAnchor: presentationAnchor)
    }

    @MainActor
    func connectMCP(id: String, presentationAnchor: ASPresentationAnchor) async throws {
        guard let api = serverProfile?.api else { throw MCPConsentError.configuration }
        let generation = apiClient.authorizationGeneration
        try await withExclusiveBrowserFlow {
            let flow = try requireCurrentBrowserFlow()
            @MainActor func checkSession() throws {
                try Task.checkCancellation()
                try requireCurrentBrowserFlow()
                guard generation == apiClient.authorizationGeneration else { throw OAuthCredentialState.Failure.obsolete }
            }
            try await withTaskCancellationHandler {
                try checkSession()
                let start: MCPAuthorization
                do { start = try await apiClient.mcp.start(id: id) }
                catch NetworkError.httpError(409, _) { throw MCPConsentError.configuration }
                catch NetworkError.apiError(409, _, _) { throw MCPConsentError.configuration }
                try checkSession()
                let consent = try MCPConsent(start, api: api)
                let url = try await presentBrowser(at: start.authorizationUrl, target: consent.target, presentationAnchor: presentationAnchor)
                try checkSession()
                let receipt = try consent.receipt(url)
                let outcome = try await apiClient.mcp.redeemApple(id: id, state: start.state, receipt: receipt)
                try checkSession()
                if outcome == .denied { throw MCPConsentError.denied }
            } onCancel: {
                Task { @MainActor in
                    if Self.activeBrowserFlow === flow { flow.cancel() }
                }
            }
        }
    }

    @MainActor
    private func presentBrowser(at authorizationURL: URL, target: AppleWebReturn, presentationAnchor: ASPresentationAnchor) async throws -> URL {
        let flow = try requireCurrentBrowserFlow()
        let returnedURL: URL = try await withCheckedThrowingContinuation { continuation in
            let context = OAuthPresentationContextProvider(anchor: presentationAnchor)
            let session = ASWebAuthenticationSession(url: authorizationURL, callback: target.callback) { url, error in
                Task { @MainActor in
                    if let error {
                        flow.finish(.failure(error))
                    } else if let url, target.matches(url) {
                        flow.finish(.success(url))
                    } else {
                        flow.finish(.failure(NetworkError.invalidResponse))
                    }
                }
            }
            session.presentationContextProvider = context
            session.prefersEphemeralWebBrowserSession = false
            flow.session = session
            flow.context = context
            flow.continuation = continuation
            if !session.start() { flow.finish(.failure(NetworkError.browserPresentationUnavailable)) }
        }
        try requireCurrentBrowserFlow()
        return returnedURL
    }

    @MainActor
    private final class BrowserFlow {
        let id = UUID()
        let owner: AuthService
        let signingIn: Bool
        var session: ASWebAuthenticationSession?
        var context: OAuthPresentationContextProvider?
        var continuation: CheckedContinuation<URL, Error>?

        init(owner: AuthService, signingIn: Bool) {
            self.owner = owner
            self.signingIn = signingIn
        }

        func cancel() {
            session?.cancel()
            finish(.failure(OAuthCredentialState.Failure.obsolete))
        }

        func finish(_ result: Result<URL, Error>) {
            let pending = continuation
            continuation = nil
            session = nil
            context = nil
            pending?.resume(with: result)
        }
    }
}

@MainActor
private final class OAuthPresentationContextProvider: NSObject, ASWebAuthenticationPresentationContextProviding {
    private let anchor: ASPresentationAnchor

    init(anchor: ASPresentationAnchor) {
        self.anchor = anchor
    }

    func presentationAnchor(for session: ASWebAuthenticationSession) -> ASPresentationAnchor {
        anchor
    }
}

enum OAuthRefreshError: Error {
    case invalidGrant
}

private actor OAuthRefreshCoordinator {
    static let shared = OAuthRefreshCoordinator()
    private struct Flight {
        let id: UUID; let endpoint: URL; let authority: UUID; let revision: UInt64; let task: Task<String, Error>
    }
    private var inFlight: Flight?

    func refresh(endpoint: URL, expected: OAuthCredentialState.Snapshot, session: URLSession) async throws -> String {
        let current = OAuthCredentialState.shared.snapshot()
        guard current.authority == expected.authority else { throw OAuthCredentialState.Failure.obsolete }
        if current.revision != expected.revision, let token = current.accessToken { return token }
        if let inFlight, inFlight.endpoint == endpoint, inFlight.authority == expected.authority, inFlight.revision == expected.revision {
            return try await inFlight.task.value
        }
        guard let refreshToken = expected.refreshToken else { throw OAuthCredentialState.Failure.missingCredential }
        let task = Task<String, Error> {
            do {
                var components = URLComponents()
                components.queryItems = [URLQueryItem(name: "client_id", value: "gaia-ios"),
                    URLQueryItem(name: "grant_type", value: "refresh_token"), URLQueryItem(name: "refresh_token", value: refreshToken)]
                var request = URLRequest(url: endpoint)
                request.httpMethod = "POST"
                request.setValue("application/x-www-form-urlencoded", forHTTPHeaderField: "Content-Type")
                request.httpBody = components.percentEncodedQuery?.data(using: .utf8)
                let (data, response) = try await session.data(for: request)
                guard let httpResponse = response as? HTTPURLResponse else { throw NetworkError.invalidResponse }
                if httpResponse.statusCode == 400 || httpResponse.statusCode == 401 { throw OAuthRefreshError.invalidGrant }
                guard (200 ... 299).contains(httpResponse.statusCode) else {
                    throw NetworkError.httpError(statusCode: httpResponse.statusCode, message: nil)
                }
                let credentials = try JSONDecoder().decode(TokenResponse.self, from: data)
                // Commit before completing the shared flight, so another caller cannot reuse a rotated refresh token.
                return try OAuthCredentialState.shared.commitRefresh(credentials, expected: expected)
            } catch is OAuthRefreshError {
                guard OAuthCredentialState.shared.clear(expected: expected) else { throw OAuthCredentialState.Failure.obsolete }
                throw OAuthRefreshError.invalidGrant
            }
        }
        let id = UUID()
        inFlight = Flight(id: id, endpoint: endpoint, authority: expected.authority, revision: expected.revision, task: task)
        defer { if inFlight?.id == id { inFlight = nil } }
        return try await task.value
    }
}
