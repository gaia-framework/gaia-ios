import Foundation

public struct AvailableIntegration: Codable, Identifiable, Equatable, Sendable {
    public let provider: String
    public let name: String?
    public let description: String?
    public let enabled: Bool?
    public let supportsAppInstallFlow: Bool?
    public var capabilities: [GoogleIntegrationCapability]? = nil

    public var id: String { provider }
    public init(
        provider: String,
        name: String?,
        description: String?,
        enabled: Bool?,
        supportsAppInstallFlow: Bool?,
        capabilities: [GoogleIntegrationCapability]? = nil
    ) {
        self.provider = provider
        self.name = name
        self.description = description
        self.enabled = enabled
        self.supportsAppInstallFlow = supportsAppInstallFlow
        self.capabilities = capabilities
    }

}

public struct ConnectedIntegration: Codable, Identifiable, Equatable, Sendable {
    public let provider: String
    public let providerAccountId: String?
    public let providerAccountUsername: String?
    public let createdAt: String?
    public let scopes: [String]?
    public let isPrimary: Bool?
    public let authType: String?
    public let metadata: [String: JSONValue]?

    public var id: String {
        [provider, providerAccountId ?? providerAccountUsername ?? "unknown", authType ?? "oauth"]
            .joined(separator: ":")
    }

    public var displayName: String {
        providerAccountUsername ?? providerAccountId ?? provider.capitalized
    }

    public var reconnectRequired: Bool {
        metadata?["reconnectRequired"]?.boolValue == true
    }

    public var accountType: String? {
        metadata?["accountType"]?.stringValue
    }
    public init(
        provider: String,
        providerAccountId: String?,
        providerAccountUsername: String?,
        createdAt: String?,
        scopes: [String]?,
        isPrimary: Bool?,
        authType: String?,
        metadata: [String: JSONValue]?
    ) {
        self.provider = provider
        self.providerAccountId = providerAccountId
        self.providerAccountUsername = providerAccountUsername
        self.createdAt = createdAt
        self.scopes = scopes
        self.isPrimary = isPrimary
        self.authType = authType
        self.metadata = metadata
    }

}

public struct GithubInstallationRepository: Decodable, Identifiable, Sendable {
    public let id: String
    public let fullName: String
}

public struct GithubAppInstallation: Codable, Identifiable, Equatable, Sendable {
    public let id: String
    public let accountLogin: String?
    public let accountType: String?
    public let permissions: [String: JSONValue]?

    private enum CodingKeys: String, CodingKey {
        case id
        case accountLogin
        case accountType
        case permissions
    }

    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)

        if let stringValue = try? container.decode(String.self, forKey: .id) {
            id = stringValue
        } else if let intValue = try? container.decode(Int.self, forKey: .id) {
            id = String(intValue)
        } else {
            throw DecodingError.dataCorruptedError(
                forKey: .id, in: container, debugDescription: "Unsupported installation id")
        }

        accountLogin = try container.decodeIfPresent(String.self, forKey: .accountLogin)
        accountType = try container.decodeIfPresent(String.self, forKey: .accountType)
        permissions = try container.decodeIfPresent([String: JSONValue].self, forKey: .permissions)
    }
}
