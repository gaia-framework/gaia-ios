import Foundation

/// Shared by owner API calls and the isolated share extension.
enum ActivityLink {
    static func githubLink(_ value: String) -> String? {
        guard let parts = URLComponents(string: value.trimmingCharacters(in: .whitespacesAndNewlines)),
              parts.scheme?.lowercased() == "https", parts.host?.lowercased() == "github.com",
              parts.user == nil, parts.password == nil, parts.port == nil else { return nil }
        let path = parts.percentEncodedPath
        let pattern = #"^/[A-Za-z0-9][A-Za-z0-9-]{0,38}/[A-Za-z0-9_.-]{1,100}/(?:pull/[1-9][0-9]{0,10}|releases/tag/[A-Za-z0-9][A-Za-z0-9._+-]{0,99})$"#
        guard path.range(of: pattern, options: .regularExpression) != nil,
              !path.split(separator: "/").contains(where: { $0 == "." || $0 == ".." }) else { return nil }
        return "https://github.com" + path
    }
}
