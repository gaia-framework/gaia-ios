import GaiaSDK
import Foundation
import AuthenticationServices

typealias ServerProfile = GaiaServer

extension GaiaServer {
    static let callbackScheme = "com.gaiaframework.gaia"
    static let loginReturn = "\(callbackScheme):/oauth/callback"
    static let accountReturn = "\(callbackScheme):/account-access/callback"

    static let storageKey = "gaia.selectedServer.v1"

    static let isSelectable = true

    static var current: Self? {
        guard isSelectable, let data = UserDefaults.standard.data(forKey: storageKey) else { return nil }
        return try? JSONDecoder().decode(Self.self, from: data)
    }

    var baseURL: String {
        guard !api.path.isEmpty else { return api.absoluteString }
        return String(api.absoluteString.dropLast(api.lastPathComponent.count + 1))
    }

    var websiteDisplayAddress: String {
        let origin = Self.httpsOrigin(frontend) ?? frontend
        return String(origin.absoluteString.trimmingPrefix("https://"))
    }

    var websiteHandlesSignIn: Bool {
        Self.sharesHTTPSOrigin(frontend, issuer)
    }

    func save() throws {
        UserDefaults.standard.set(try JSONEncoder().encode(self), forKey: Self.storageKey)
    }

}

final class RefuseRedirects: NSObject, URLSessionTaskDelegate {
    func urlSession(_ session: URLSession, task: URLSessionTask,
                    willPerformHTTPRedirection response: HTTPURLResponse, newRequest request: URLRequest,
                    completionHandler: @escaping (URLRequest?) -> Void) {
        completionHandler(nil)
    }
}

struct AppleWebReturn {
    let url: URL
    let callback: ASWebAuthenticationSession.Callback

    static var mcpConsent: Self { Self(mcpConsentScheme: ServerProfile.callbackScheme) }

    private init(mcpConsentScheme scheme: String) {
        url = URL(string: "\(scheme):/mcp/callback")!
        callback = .customScheme(scheme)
    }

    init(_ url: URL, accountAccess: Bool = false) throws {
        self.url = url
        let registered = accountAccess ? ServerProfile.accountReturn : ServerProfile.loginReturn
        guard let parts = URLComponents(url: url, resolvingAgainstBaseURL: false) else { throw NetworkError.invalidURL }
        if accountAccess {
            guard let state = parts.queryItems?.first?.value,
                  state.utf8.count == 43, state.allSatisfy({ $0.isASCII && ($0.isLetter || $0.isNumber || $0 == "-" || $0 == "_") }),
                  url.absoluteString == registered + "?client_state=" + state else { throw NetworkError.invalidURL }
        } else if url.absoluteString != registered {
            throw NetworkError.invalidURL
        }

        callback = .customScheme(ServerProfile.callbackScheme)
    }

    func matches(_ returned: URL) -> Bool {
        guard let parts = URLComponents(url: returned, resolvingAgainstBaseURL: false),
              let expected = URLComponents(url: url, resolvingAgainstBaseURL: false),
              parts.scheme == expected.scheme, parts.host == expected.host, parts.port == nil,
              parts.user == nil, parts.password == nil, parts.fragment == nil,
              parts.percentEncodedPath == expected.percentEncodedPath else { return false }
        let items = parts.queryItems ?? []
        guard Set(items.map(\.name)).count == items.count else { return false }
        return (expected.queryItems ?? []).allSatisfy { items.contains($0) }
    }
}
