import Foundation

public struct UserIdentitySummary: Codable, Identifiable, Equatable, Sendable {
    public let id: String
    public let userId: String?
    public let provider: String
    public let providerUserId: String
    public let providerUsername: String?
    public let providerDisplayName: String?
    public let email: String?
    public let verifiedAt: String?
    public let createdAt: String
    public let updatedAt: String

    public init(
        id: String,
        userId: String?,
        provider: String,
        providerUserId: String,
        providerUsername: String?,
        providerDisplayName: String?,
        email: String?,
        verifiedAt: String?,
        createdAt: String,
        updatedAt: String
    ) {
        self.id = id
        self.userId = userId
        self.provider = provider
        self.providerUserId = providerUserId
        self.providerUsername = providerUsername
        self.providerDisplayName = providerDisplayName
        self.email = email
        self.verifiedAt = verifiedAt
        self.createdAt = createdAt
        self.updatedAt = updatedAt
    }
}

// The current-user API also represents database booleans as 0 or 1 on SQLite.
private struct DatabaseBoolean: Codable, Equatable {
    let value: Bool

    init(from decoder: Decoder) throws {
        let container = try decoder.singleValueContainer()
        if let boolean = try? container.decode(Bool.self) {
            value = boolean
        } else {
            switch try container.decode(Int.self) {
            case 0: value = false
            case 1: value = true
            default:
                throw DecodingError.dataCorruptedError(in: container, debugDescription: "Expected a Boolean, 0, or 1.")
            }
        }
    }

    func encode(to encoder: Encoder) throws {
        var container = encoder.singleValueContainer()
        try container.encode(value)
    }
}

public struct UserAuthenticatorSummary: Codable, Identifiable, Equatable, Sendable {
    public let id: String
    public let type: String
    public let provider: String?
    public let nickname: String?
    public let vendorName: String?
    public let authenticatorName: String?
    public let providerIcon: String?
    public let providerLogoLight: String?
    public let providerLogoDark: String?
    public let transports: [String]?
    private let backedUp: DatabaseBoolean?
    public let deviceType: String?
    public let createdAt: String
    public let updatedAt: String?
    public let lastUsedAt: String?

    public var isBackedUp: Bool? { backedUp?.value }
}

public struct CurrentUser: Codable, Identifiable, Equatable, Sendable {
    public let id: String
    public let email: String?
    public let name: String?
    public let role: String
    public let type: String
    public let status: String
    public let identities: [UserIdentitySummary]
    public let authenticators: [UserAuthenticatorSummary]

    public init(
        id: String,
        email: String?,
        name: String?,
        role: String,
        type: String,
        status: String,
        identities: [UserIdentitySummary],
        authenticators: [UserAuthenticatorSummary]
    ) {
        self.id = id
        self.email = email
        self.name = name
        self.role = role
        self.type = type
        self.status = status
        self.identities = identities
        self.authenticators = authenticators
    }
}

public struct MessageResponse: Codable, Equatable, Sendable {
    public let message: String

    public init(message: String) {
        self.message = message
    }
}

public struct AccountEmailChangeStatus: Codable, Equatable, Sendable {
    public let availability: String
    public let status: String
    public let eligibleEmails: [AccountEmailChangeEligibleEmail]
    public let email: String?
    public let expiresAt: String?
    public let resendAvailableAt: String?
    public let resendCount: Int?

    public var isPending: Bool { status == "pending" }
    public var isAvailable: Bool { availability == "available" }

    public init(
        availability: String,
        status: String,
        eligibleEmails: [AccountEmailChangeEligibleEmail],
        email: String?,
        expiresAt: String?,
        resendAvailableAt: String?,
        resendCount: Int?
    ) {
        self.availability = availability
        self.status = status
        self.eligibleEmails = eligibleEmails
        self.email = email
        self.expiresAt = expiresAt
        self.resendAvailableAt = resendAvailableAt
        self.resendCount = resendCount
    }
}

public struct AccountEmailChangeEligibleEmail: Codable, Equatable, Hashable, Identifiable, Sendable {
    public let email: String
    public let providers: [String]

    public var id: String { email }
    public var displayLabel: String {
        let labels = providers.map { provider in
            switch provider {
            case "msentra": return "Microsoft"
            case "email": return "Email"
            case "google": return "Google"
            case "apple": return "Apple"
            default: return provider
            }
        }
        return labels.isEmpty ? email : "\(email) (\(labels.joined(separator: ", ")))"
    }

    public init(email: String, providers: [String]) {
        self.email = email
        self.providers = providers
    }
}
