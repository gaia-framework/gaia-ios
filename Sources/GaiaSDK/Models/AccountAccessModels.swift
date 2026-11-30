import Foundation

public struct PasskeyRegistrationOptions: Decodable, Sendable {
    public struct RelyingParty: Decodable, Sendable {
        public let id: String?
        public let name: String?

        public init(id: String?, name: String?) {
            self.id = id
            self.name = name
        }
    }

    public struct User: Decodable, Sendable {
        public let id: String
        public let name: String
        public let displayName: String?

        public init(id: String, name: String, displayName: String?) {
            self.id = id
            self.name = name
            self.displayName = displayName
        }
    }

    public struct AuthenticatorSelection: Decodable, Sendable {
        public let userVerification: String?

        public init(userVerification: String?) {
            self.userVerification = userVerification
        }
    }

    public let challenge: String
    public let rp: RelyingParty
    public let user: User
    public let authenticatorSelection: AuthenticatorSelection?

    public init(
        challenge: String,
        rp: RelyingParty,
        user: User,
        authenticatorSelection: AuthenticatorSelection?
    ) {
        self.challenge = challenge
        self.rp = rp
        self.user = user
        self.authenticatorSelection = authenticatorSelection
    }
}

public struct PasskeyAuthenticationOptions: Decodable, Sendable {
    public let challenge: String
    public let rpId: String?
    public let userVerification: String?

    public init(challenge: String, rpId: String?, userVerification: String?) {
        self.challenge = challenge
        self.rpId = rpId
        self.userVerification = userVerification
    }
}
