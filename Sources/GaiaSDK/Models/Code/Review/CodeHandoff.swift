import Foundation

/// A handoff is a lookup key, never an access grant. Resolve it only with
/// the authenticated client's current account. Never request the pasted URL.
public struct CodeHandoff: Equatable, Sendable {
    public let id: String

    private static let scheme = "gaia-code"

    public init?(nativeURL url: URL) {
        let prefix = "\(Self.scheme)://session/"
        guard url.absoluteString.hasPrefix(prefix) else { return nil }
        let value = String(url.absoluteString.dropFirst(prefix.count))
        guard Self.validID(value) else { return nil }
        id = value
    }

    public var nativeURL: URL? { URL(string: "\(Self.scheme)://session/\(id)") }

    /// Only use the deployment's configured Code site. The destination authenticates separately.
    public func webURL(origin: String?) -> URL? {
        guard let origin, origin.utf8.count <= 2048, !origin.contains("\\"),
              var url = URLComponents(string: origin), url.scheme == "https",
              let host = url.host, !host.isEmpty, url.percentEncodedHost == host,
              url.user == nil, url.password == nil, url.query == nil, url.fragment == nil,
              ["", "/"].contains(url.percentEncodedPath), (1...65535).contains(url.port ?? 443),
              !origin.hasSuffix(":"), !origin.hasSuffix(":/") else { return nil }
        url.path = "/"
        url.queryItems = [URLQueryItem(name: "session", value: id)]
        return url.url
    }

    public init?(_ input: String) {
        let value = input.trimmingCharacters(in: .whitespacesAndNewlines)
        if Self.validID(value) { id = value; return }
        guard value.utf8.count <= 2048, !value.contains("\\"),
              let url = URLComponents(string: value), let host = url.host?.lowercased(), !host.isEmpty,
              url.scheme == "https" || (url.scheme == "http" && ["localhost", "127.0.0.1", "[::1]"].contains(host)),
              url.user == nil, url.password == nil, url.fragment == nil, ["", "/"].contains(url.percentEncodedPath),
              url.queryItems?.count == 1, let field = url.queryItems?.first, field.name == "session",
              let id = field.value, Self.validID(id) else { return nil }
        self.id = id
    }

    private static func validID(_ value: String) -> Bool {
        (1...128).contains(value.utf8.count) && value.allSatisfy {
            $0.isASCII && ($0.isLetter || $0.isNumber || $0 == "_" || $0 == "-")
        }
    }
}
