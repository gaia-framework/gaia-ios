import Foundation

public struct AccountAccessClient: Sendable {
    let apiClient: GaiaClient

    public func listAuthorizationSessions() async throws -> [AuthorizationSessionSummary] {
        let response: AuthorizationSessionsResponse = try await apiClient.requestJSON("/auth/sessions")
        return response.sessions
    }

    public func revokeAuthorizationSession(_ sessionId: String) async throws {
        _ = try await apiClient.request(
            "/auth/sessions/\(sessionId.addingPercentEncoding(withAllowedCharacters: .urlPathAllowed) ?? sessionId)",
            method: .DELETE
        )
    }

    public func revokeOtherAuthorizationSessions() async throws -> Int {
        let response: AuthorizationSessionsRevokedResponse = try await apiClient.requestJSON(
            "/auth/sessions/revoke-others",
            method: .POST,
            payload: EmptyPayload()
        )
        return response.revoked
    }

    public func revokeAllAuthorizationSessions() async throws -> Int {
        let response: AuthorizationSessionsRevokedResponse = try await apiClient.requestJSON(
            "/auth/sessions/revoke-all",
            method: .POST,
            payload: EmptyPayload()
        )
        return response.revoked
    }

    public func startPasskeyEnrollment(nickname: String?) async throws -> StartPasskeyEnrollmentResponse {
        try await apiClient.requestJSON(
            "/auth/passkeys/enrollment/start",
            method: .POST,
            payload: PasskeyEnrollmentStartRequest(nickname: nickname)
        )
    }

    public func completePasskeyEnrollment(challengeToken: String, responsePayload: [String: JSONValue]) async throws -> UserAuthenticatorSummary {
        try await apiClient.requestJSON(
            "/auth/passkeys/enrollment/complete",
            method: .POST,
            payload: CompletePasskeyRequest(
                challengeToken: challengeToken,
                response: responsePayload
            )
        )
    }

    public func getTotpStatus() async throws -> TotpStatusResponse {
        try await apiClient.requestJSON("/auth/totp/status")
    }

    public func startTotpEnrollment() async throws -> StartTotpEnrollmentResponse {
        try await apiClient.requestJSON(
            "/auth/totp/enrollment/start",
            method: .POST,
            payload: EmptyPayload()
        )
    }

    public func completeTotpEnrollment(challengeToken: String, code: String) async throws -> CompleteTotpEnrollmentResponse {
        try await apiClient.requestJSON(
            "/auth/totp/enrollment/complete",
            method: .POST,
            payload: CompleteTotpRequest(challengeToken: challengeToken, code: code)
        )
    }

    public func disableTotp(passkeyVerificationToken: String? = nil) async throws {
        _ = try await apiClient.request(
            "/auth/totp",
            method: .DELETE,
            headers: passkeyVerificationToken.map { ["X-Passkey-Verification-Token": $0] } ?? [:]
        )
    }

    public func regenerateTotpRecoveryCodes(passkeyVerificationToken: String? = nil) async throws -> RegenerateTotpRecoveryCodesResponse {
        try await apiClient.requestJSON(
            "/auth/totp/recovery-codes/regenerate",
            method: .POST,
            payload: TotpManagementRequest(passkeyVerificationToken: passkeyVerificationToken)
        )
    }

    public func startPasskeyStepUp(action: PasskeyStepUpAction) async throws -> StartPasskeyStepUpResponse {
        try await apiClient.requestJSON(
            "/auth/passkeys/step-up/start",
            method: .POST,
            payload: StartPasskeyStepUpRequest(action: action.rawValue)
        )
    }

    public func completePasskeyStepUp(
        action: PasskeyStepUpAction,
        challengeToken: String,
        responsePayload: [String: JSONValue]
    ) async throws -> CompletePasskeyStepUpResponse {
        try await apiClient.requestJSON(
            "/auth/passkeys/step-up/complete",
            method: .POST,
            payload: CompletePasskeyStepUpRequest(
                action: action.rawValue,
                challengeToken: challengeToken,
                response: responsePayload
            )
        )
    }

    public func createIdentityLinkToken(
        provider: IdentityLinkProvider,
        redirectURI: String,
        passkeyVerificationToken: String? = nil
    ) async throws -> IdentityLinkTokenResponse {
        try await apiClient.requestJSON(
            "/auth/link-tokens",
            method: .POST,
            payload: CreateIdentityLinkTokenRequest(
                provider: provider.rawValue,
                redirectUri: redirectURI,
                targetUserId: nil,
                passkeyVerificationToken: passkeyVerificationToken
            )
        )
    }

    public struct HostedPasskeyStart: Decodable, Sendable {
        public let action: String
        public let actionToken: String
        public let authorizationUrl: URL
    }

    public func startHostedPasskey(action: String, nickname: String?, redirectURI: String) async throws -> HostedPasskeyStart {
        var payload = ["action": action, "redirectUri": redirectURI]
        if action == "passkey_enrollment" { payload["nickname"] = nickname }
        return try await apiClient.requestJSON(
            "/auth/passkeys/account-access/actions", method: .POST, payload: payload
        )
    }
}

public enum PasskeyStepUpAction: String, Sendable {
    case identityLinking = "identity_linking"
    case accountEmailChange = "account_email_change"
    case totpDisable = "totp_disable"
    case totpRecoveryCodesRegeneration = "totp_recovery_codes_regeneration"
}

private struct EmptyPayload: Codable, Equatable {}

private struct AuthorizationSessionsResponse: Codable {
    let sessions: [AuthorizationSessionSummary]
}

private struct AuthorizationSessionsRevokedResponse: Codable {
    let revoked: Int
}

private struct PasskeyEnrollmentStartRequest: Codable {
    let nickname: String?
}

private struct CompletePasskeyRequest: Codable {
    let challengeToken: String
    let response: [String: JSONValue]
}

private struct CompleteTotpRequest: Codable {
    let challengeToken: String
    let code: String
}

private struct StartPasskeyStepUpRequest: Codable {
    let action: String
}

private struct CompletePasskeyStepUpRequest: Codable {
    let action: String
    let challengeToken: String
    let response: [String: JSONValue]
}

private struct CreateIdentityLinkTokenRequest: Codable {
    let provider: String
    let redirectUri: String
    let targetUserId: String?
    let passkeyVerificationToken: String?
}

private struct TotpManagementRequest: Codable {
    let passkeyVerificationToken: String?
}
