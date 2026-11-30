import AuthenticationServices
import Foundation
import GaiaSDK

enum MCPConsentError: LocalizedError {
    case configuration, invalidReturn, denied

    var errorDescription: String? {
        switch self {
        case .configuration: "Ask your GAIA administrator to configure the iOS consent callback for this provider."
        case .invalidReturn: "The provider’s response didn’t match this connection request. Start a new connection."
        case .denied: "Permission wasn’t granted. You can connect again at any time."
        }
    }
}

enum MCPAddress {
    static func https(_ string: String) -> URLComponents? {
        guard !string.contains("\\"), let parts = URLComponents(string: string), parts.scheme?.lowercased() == "https",
              let host = parts.host, !host.isEmpty, parts.user == nil, parts.password == nil, parts.fragment == nil else { return nil }
        return parts
    }
}

struct MCPConsent {
    let target = AppleWebReturn.mcpConsent
    let authorization: MCPAuthorization

    init(_ start: MCPAuthorization, api: URL) throws {
        let callback = api.appendingPathComponent("integrations/mcp/native/ios/callback")
        guard let provider = MCPAddress.https(start.authorizationUrl.absoluteString),
              let items = provider.queryItems, !start.state.isEmpty,
              Self.single("state", in: items) == start.state else { throw MCPConsentError.invalidReturn }
        guard Self.single("redirect_uri", in: items) == callback.absoluteString else { throw MCPConsentError.configuration }
        authorization = start
    }

    func receipt(_ url: URL) throws -> String {
        guard target.matches(url), let items = URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems,
              items.count == 2, Self.single("state", in: items) == authorization.state,
              let receipt = Self.single("receipt", in: items), receipt.utf8.count == 43,
              receipt.allSatisfy({ $0.isASCII && ($0.isLetter || $0.isNumber || $0 == "-" || $0 == "_") })
        else { throw MCPConsentError.invalidReturn }
        return receipt
    }

    private static func single(_ name: String, in items: [URLQueryItem]) -> String? {
        let matches = items.filter { $0.name == name }
        return matches.count == 1 ? matches[0].value : nil
    }
}
