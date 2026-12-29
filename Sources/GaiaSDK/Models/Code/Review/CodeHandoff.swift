import Foundation

/// A handoff is a lookup key, never an access grant. Resolve it only with
/// the authenticated client's current account. Never request the pasted URL.
public struct CodeHandoff: Equatable, Sendable {
    public let id: String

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
