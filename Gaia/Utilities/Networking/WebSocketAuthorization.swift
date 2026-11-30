import GaiaSDK
import Foundation

class GaiaWebSocketDelegate: NSObject, URLSessionWebSocketDelegate, @unchecked Sendable {
    func urlSession(_ session: URLSession, task: URLSessionTask, willPerformHTTPRedirection response: HTTPURLResponse,
                    newRequest request: URLRequest, completionHandler: @escaping (URLRequest?) -> Void) {
        completionHandler(ServerProfile.isSelectable ? nil : request)
    }
}

/// Binds refresh notifications and HTTP proof exchange to the authority that opened this socket.
final class WebSocketAuthorization: @unchecked Sendable {
    private let client: WebSocketRenewalClient
    private var observer: NSObjectProtocol?
    private let lock = NSLock()
    private var closed = false

    init(api: APIClient, openingRequest: URLRequest,
         send: @escaping @Sendable (Data) async throws -> Void,
         failed: @escaping @Sendable (WebSocketRenewalClient.Failure) async -> Void) throws {
        let expected = OAuthCredentialState.shared.snapshot()
        guard let token = expected.accessToken, openingRequest.value(forHTTPHeaderField: "Authorization") == "Bearer \(token)" else {
            throw OAuthCredentialState.Failure.obsolete
        }
        let exchange = WebSocketAuthorizationExchange(api: api, expected: expected, token: token)
        client = WebSocketRenewalClient(exchange: { try await exchange.proof($0) }, send: send, failed: failed)
        observer = NotificationCenter.default.addObserver(forName: .gaiaAuthorizationChanged, object: nil, queue: nil) { [weak self] _ in
            guard let self else { return }
            Task { await self.credentialsChanged(expected, failed: failed) }
        }
        // Close the registration race if logout/account replacement occurred while installing the observer.
        if !OAuthCredentialState.shared.isCurrent(expected) { dispose(); throw OAuthCredentialState.Failure.obsolete }
    }
    func consume(_ data: Data) async -> Bool { await client.consume(data) }
    func dispose() {
        lock.lock()
        guard !closed else { lock.unlock(); return }
        closed = true; let observer = self.observer; self.observer = nil
        lock.unlock()
        if let observer { NotificationCenter.default.removeObserver(observer) }
        Task { await client.dispose() }
    }
    deinit {
        if let observer { NotificationCenter.default.removeObserver(observer) }
        let client = client
        Task { await client.dispose() }
    }
    private func isClosed() -> Bool { lock.lock(); defer { lock.unlock() }; return closed }
    private func credentialsChanged(_ expected: OAuthCredentialState.Snapshot,
        failed: @escaping @Sendable (WebSocketRenewalClient.Failure) async -> Void) async {
        guard !isClosed() else { return }
        guard OAuthCredentialState.shared.isCurrent(expected) else {
            dispose(); await failed(.unavailable); return
        }
        await client.credentialsRefreshed()
    }
}

private actor WebSocketAuthorizationExchange {
    private let api: APIClient
    private let expected: OAuthCredentialState.Snapshot
    private var authorizedToken: String
    init(api: APIClient, expected: OAuthCredentialState.Snapshot, token: String) {
        self.api = api; self.expected = expected; authorizedToken = token
    }
    func proof(_ challenge: String) async throws -> WebSocketRenewalClient.Grant {
        try validateAuthority()
        if OAuthCredentialState.shared.snapshot().accessToken == authorizedToken {
            _ = try await AuthService.refreshSocketCredential(apiRoot: api.apiRoot)
        }
        try Task.checkCancellation(); try validateAuthority()
        guard let token = OAuthCredentialState.shared.snapshot().accessToken else { throw OAuthCredentialState.Failure.missingCredential }
        let grant = try await api.renewWebSocketAuthorization(challenge: challenge, bearerToken: token)
        try Task.checkCancellation(); try validateAuthority()
        authorizedToken = token
        return grant
    }
    private func validateAuthority() throws {
        guard OAuthCredentialState.shared.isCurrent(expected) else { throw OAuthCredentialState.Failure.obsolete }
    }
}

struct WebSocketAuthorizationFactory {
    let api: APIClient
    func negotiate(_ original: URLRequest) throws -> URLRequest {
        guard let url = original.url, var parts = URLComponents(url: url, resolvingAgainstBaseURL: false) else { throw NetworkError.invalidURL }
        var query = (parts.queryItems ?? []).filter { $0.name != "authRenewal" }
        query.append(URLQueryItem(name: "authRenewal", value: "1")); parts.queryItems = query
        guard let target = parts.url else { throw NetworkError.invalidURL }
        var request = original; request.url = target; return request
    }
    func make(_ request: URLRequest, send: @escaping @Sendable (Data) async throws -> Void,
        failed: @escaping @Sendable (WebSocketRenewalClient.Failure) async -> Void) throws -> WebSocketAuthorization {
        try WebSocketAuthorization(api: api, openingRequest: request, send: send, failed: failed)
    }
}
