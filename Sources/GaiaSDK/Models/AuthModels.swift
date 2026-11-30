import Foundation

public struct TotpStatusResponse: Codable, Equatable, Sendable {
    public let enabled: Bool
    public let enrolled: Bool
    public let authenticatorId: String?
    public let createdAt: String?
    public let verifiedAt: String?
    public let backupCodesEnabled: Bool
    public let backupCodesRemaining: Int

    public init(
        enabled: Bool,
        enrolled: Bool,
        authenticatorId: String?,
        createdAt: String?,
        verifiedAt: String?,
        backupCodesEnabled: Bool,
        backupCodesRemaining: Int
    ) {
        self.enabled = enabled
        self.enrolled = enrolled
        self.authenticatorId = authenticatorId
        self.createdAt = createdAt
        self.verifiedAt = verifiedAt
        self.backupCodesEnabled = backupCodesEnabled
        self.backupCodesRemaining = backupCodesRemaining
    }
}

public struct StartTotpEnrollmentResponse: Codable, Equatable, Sendable {
    public let challengeToken: String
    public let expiresAt: String
    public let secret: String
    public let issuer: String
    public let accountName: String
    public let otpauthUri: String
    public let algorithm: String
    public let digits: Int
    public let periodSeconds: Int

    public init(
        challengeToken: String,
        expiresAt: String,
        secret: String,
        issuer: String,
        accountName: String,
        otpauthUri: String,
        algorithm: String,
        digits: Int,
        periodSeconds: Int
    ) {
        self.challengeToken = challengeToken
        self.expiresAt = expiresAt
        self.secret = secret
        self.issuer = issuer
        self.accountName = accountName
        self.otpauthUri = otpauthUri
        self.algorithm = algorithm
        self.digits = digits
        self.periodSeconds = periodSeconds
    }
}

public struct CompleteTotpEnrollmentResponse: Codable, Equatable, Sendable {
    public let authenticatorId: String
    public let createdAt: String
    public let verifiedAt: String
    public let recoveryCodes: [String]

    public init(authenticatorId: String, createdAt: String, verifiedAt: String, recoveryCodes: [String]) {
        self.authenticatorId = authenticatorId
        self.createdAt = createdAt
        self.verifiedAt = verifiedAt
        self.recoveryCodes = recoveryCodes
    }
}

public struct RegenerateTotpRecoveryCodesResponse: Codable, Equatable, Sendable {
    public let recoveryCodes: [String]

    public init(recoveryCodes: [String]) {
        self.recoveryCodes = recoveryCodes
    }
}

public struct StartPasskeyEnrollmentResponse: Codable, Equatable, Sendable {
    public let challengeToken: String
    public let expiresAt: String
    public let options: [String: JSONValue]

    public init(challengeToken: String, expiresAt: String, options: [String: JSONValue]) {
        self.challengeToken = challengeToken
        self.expiresAt = expiresAt
        self.options = options
    }
}

public struct StartPasskeyStepUpResponse: Codable, Equatable, Sendable {
    public let action: String
    public let challengeToken: String
    public let expiresAt: String
    public let options: [String: JSONValue]

    public init(action: String, challengeToken: String, expiresAt: String, options: [String: JSONValue]) {
        self.action = action
        self.challengeToken = challengeToken
        self.expiresAt = expiresAt
        self.options = options
    }
}

public struct CompletePasskeyStepUpResponse: Codable, Equatable, Sendable {
    public let action: String
    public let verificationToken: String
    public let expiresAt: String
    public let authenticatorId: String

    public init(action: String, verificationToken: String, expiresAt: String, authenticatorId: String) {
        self.action = action
        self.verificationToken = verificationToken
        self.expiresAt = expiresAt
        self.authenticatorId = authenticatorId
    }
}

public struct IdentityLinkTokenResponse: Decodable, Equatable, Sendable {
    public enum Flow: String, Decodable, Sendable {
        case providerRedirect = "provider_redirect"
        case hostedProvider = "hosted_provider"
    }

    public let flow: Flow
    public let provider: IdentityLinkProvider
    public let expiresAt: String
    public let authorizationUrl: String?

    public init(flow: Flow, provider: IdentityLinkProvider, expiresAt: String, authorizationUrl: String?) {
        self.flow = flow
        self.provider = provider
        self.expiresAt = expiresAt
        self.authorizationUrl = authorizationUrl
    }
}

public struct AuthorizationSessionSummary: Codable, Identifiable, Equatable, Sendable {
    public let id: String
    public let clientId: String
    public let clientLabel: String
    public let scopes: [String]
    public let assuranceLevel: String
    public let createdAt: String
    public let lastUsedAt: String
    public let expiresAt: String
    public let current: Bool
    public let authenticationProvider: String?

    public var authenticationLabel: String {
        switch authenticationProvider {
        case "google": return "Google"
        case "msentra": return "Microsoft"
        case "apple": return "Apple"
        case "passkey": return "Passkey"
        case "email": return "Email"
        default: return "GAIA"
        }
    }

    public init(
        id: String,
        clientId: String,
        clientLabel: String,
        scopes: [String],
        assuranceLevel: String,
        createdAt: String,
        lastUsedAt: String,
        expiresAt: String,
        current: Bool,
        authenticationProvider: String?
    ) {
        self.id = id
        self.clientId = clientId
        self.clientLabel = clientLabel
        self.scopes = scopes
        self.assuranceLevel = assuranceLevel
        self.createdAt = createdAt
        self.lastUsedAt = lastUsedAt
        self.expiresAt = expiresAt
        self.current = current
        self.authenticationProvider = authenticationProvider
    }
}

public enum IdentityLinkProvider: String, CaseIterable, Identifiable, Codable, Sendable {
    case msentra
    case apple
    case google
    case discord
    case slack
    case telegram

    public var id: String { rawValue }
}
