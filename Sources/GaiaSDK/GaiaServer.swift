import Foundation

/// A GAIA deployment resolved and validated through its Apple discovery metadata.
public struct GaiaServer: Codable, Equatable, Sendable {
    public let issuer: URL
    public let frontend: URL
    public let api: URL

    public init(issuer: URL, frontend: URL, api: URL) {
        self.issuer = issuer
        self.frontend = frontend
        self.api = api
    }

    public func ownsRequest(_ url: URL) -> Bool {
        guard var parts = URLComponents(url: url, resolvingAgainstBaseURL: false), parts.fragment == nil else {
            return false
        }
        if parts.scheme == "wss" { parts.scheme = "https" }
        parts.query = nil
        guard let target = parts.url else { return false }
        return Self.sharesHTTPSOrigin(target, issuer)
    }

    public enum DiscoveryError: LocalizedError {
        case address, response, incompatible, mismatch
        public var errorDescription: String? {
            switch self {
            case .address: "Enter the HTTPS address you use to open GAIA."
            case .response: "The server could not return its GAIA connection settings."
            case .incompatible: "This server needs the GAIA Apple app connection feature enabled."
            case .mismatch: "The website and authorization server returned different connection settings."
            }
        }
    }

    private struct Metadata: Decodable {
        struct Mobile: Decodable {
            let version: Int
            let appleLogin: String?
            let frontendURL: URL
            let apiBaseURL: URL

            enum CodingKeys: String, CodingKey {
                case version
                case appleLogin = "apple_login"
                case frontendURL = "frontend_url"
                case apiBaseURL = "api_base_url"
            }
        }
        let issuer: URL
        let authorizationEndpoint: URL
        let tokenEndpoint: URL
        let revocationEndpoint: URL
        let codeChallengeMethodsSupported: [String]
        let gaiaMobile: Mobile?

        enum CodingKeys: String, CodingKey {
            case issuer
            case authorizationEndpoint = "authorization_endpoint"
            case tokenEndpoint = "token_endpoint"
            case revocationEndpoint = "revocation_endpoint"
            case codeChallengeMethodsSupported = "code_challenge_methods_supported"
            case gaiaMobile = "gaia_mobile"
        }
    }

    /// Resolve the address and corroborate a separately advertised issuer before using credentials.
    public static func discover(_ address: String) async throws -> Self {
        try await resolve(address, verifySeparateIssuer: true, fetch: fetch(from:))
    }

    /// Preview used by interactive clients. Call verifyIssuer() when the user confirms.
    public static func discoveryCandidate(_ address: String) async throws -> Self {
        try await resolve(address, verifySeparateIssuer: false, fetch: fetch(from:))
    }

    static func resolve(_ address: String, verifySeparateIssuer: Bool, fetch: (URL) async throws -> Self) async throws -> Self {
        let input = address.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !input.isEmpty,
            let url = URL(string: input.contains("://") ? input : "https://" + input),
            let origin = httpsOrigin(url)
        else { throw DiscoveryError.address }
        let profile = try await fetch(origin)
        guard sharesHTTPSOrigin(profile.frontend, origin) || sharesHTTPSOrigin(profile.issuer, origin) else {
            throw DiscoveryError.mismatch
        }
        if verifySeparateIssuer, !sharesHTTPSOrigin(origin, profile.issuer) {
            guard try await fetch(profile.issuer) == profile else { throw DiscoveryError.mismatch }
        }
        return profile
    }

    public func isNewAPIMount(for saved: Self) -> Bool {
        issuer == saved.issuer && frontend == saved.frontend && api != saved.api && Self.sharesHTTPSOrigin(api, issuer)
    }

    public func refreshedAPIMount() async throws -> Self {
        try await refreshedAPIMount(using: Self.fetch(from:))
    }

    public func refreshedAPIMount(using fetch: (URL) async throws -> Self) async throws -> Self {
        let advertised = try await fetch(issuer)
        guard advertised != self else { return self }
        guard advertised.isNewAPIMount(for: self), let website = Self.httpsOrigin(frontend) else {
            throw DiscoveryError.mismatch
        }
        if !Self.sharesHTTPSOrigin(website, issuer) {
            guard try await fetch(website) == advertised else { throw DiscoveryError.mismatch }
        }
        return advertised
    }

    public func verifyIssuer() async throws {
        guard try await Self.fetch(from: issuer) == self else { throw DiscoveryError.mismatch }
    }

    private static func fetch(from origin: URL) async throws -> Self {
        let url = origin.appending(path: ".well-known/oauth-authorization-server")
        var request = URLRequest(url: url, cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: 12)
        request.setValue("application/json", forHTTPHeaderField: "Accept")
        let configuration = URLSessionConfiguration.ephemeral
        // The first LAN request can wait here while the user answers the system permission prompt.
        configuration.waitsForConnectivity = true
        configuration.timeoutIntervalForResource = 30
        configuration.httpShouldSetCookies = false
        configuration.urlCredentialStorage = nil
        let session = URLSession(configuration: configuration, delegate: RejectRedirects(), delegateQueue: nil)
        defer { session.invalidateAndCancel() }
        let (stream, response) = try await session.bytes(for: request)
        guard (response as? HTTPURLResponse)?.statusCode == 200 else { throw DiscoveryError.response }
        var data = Data()
        for try await byte in stream {
            guard data.count < 65536 else { throw DiscoveryError.response }
            data.append(byte)
        }
        return try decodeMetadata(data)
    }

    public static func decodeMetadata(_ data: Data) throws -> Self {
        let metadata = try JSONDecoder().decode(Metadata.self, from: data)
        guard let mobile = metadata.gaiaMobile, mobile.version == 1,
            mobile.appleLogin == "app_scheme_v1",
            metadata.codeChallengeMethodsSupported.contains("S256")
        else { throw DiscoveryError.incompatible }
        let api = mobile.apiBaseURL
        guard httpsOrigin(metadata.issuer) == metadata.issuer, sharesHTTPSOrigin(api, metadata.issuer),
            let apiOrigin = httpsOrigin(api), httpsOrigin(mobile.frontendURL) != nil,
            let path = URLComponents(url: api, resolvingAgainstBaseURL: false)?.percentEncodedPath,
            path.isEmpty || path == "/" || (path.hasPrefix("/") && !path.hasSuffix("/") && !path.contains("//")),
            path.dropFirst().split(separator: "/").allSatisfy({ segment in
                segment != "." && segment != ".."
                    && segment.allSatisfy { $0.isASCII && ($0.isLetter || $0.isNumber || "-._~".contains($0)) }
            }),
            metadata.authorizationEndpoint == api.appending(path: "oauth/authorize"),
            metadata.tokenEndpoint == api.appending(path: "oauth/token"),
            metadata.revocationEndpoint == api.appending(path: "oauth/revoke")
        else { throw DiscoveryError.mismatch }
        // The origin and its single trailing slash denote the same root mount.
        let apiBase = path == "/" ? apiOrigin : api
        return Self(issuer: metadata.issuer, frontend: mobile.frontendURL, api: apiBase)
    }

    // Origin checks use host and effective port. Preserve the advertised issuer verbatim for OAuth.
    public static func sharesHTTPSOrigin(_ lhs: URL, _ rhs: URL) -> Bool {
        guard let left = httpsOrigin(lhs), let right = httpsOrigin(rhs),
            let leftHost = left.host(), let rightHost = right.host()
        else { return false }
        return leftHost.caseInsensitiveCompare(rightHost) == .orderedSame && (left.port ?? 443) == (right.port ?? 443)
    }

    public static func httpsOrigin(_ url: URL) -> URL? {
        guard var parts = URLComponents(url: url, resolvingAgainstBaseURL: false),
            parts.scheme?.lowercased() == "https", let host = parts.host, !host.isEmpty, parts.user == nil,
            parts.password == nil, parts.query == nil, parts.fragment == nil
        else { return nil }
        parts.scheme = "https"
        parts.path = ""
        return parts.url
    }
}
