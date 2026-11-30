import Foundation

open class UsersClient: @unchecked Sendable {
    private let apiClient: GaiaClient

    public init(apiClient: GaiaClient) {
        self.apiClient = apiClient
    }

    public func registerUser(email: String, password: String) async throws {
        _ = try await apiClient.request(
            "/users/register",
            method: .POST,
            body: try apiClient.encode(RegisterUserRequest(email: email, password: password)),
            requiresAuth: false
        )
    }

    /// Read the account identity without requiring the rest of the profile payload.
    public func currentAccountID() async throws -> String {
        struct Account: Decodable { let id: String }
        let account: Account = try await apiClient.requestJSON("/users/me")
        return account.id
    }

    public func getMe() async throws -> CurrentUser {
        try await apiClient.requestJSON("/users/me")
    }

    public func unlinkIdentity(_ identityId: String, passkeyVerificationToken: String? = nil) async throws {
        _ = try await apiClient.request(
            "/users/me/identities/\(identityId)",
            method: .DELETE,
            headers: passkeyVerificationToken.map { ["X-Passkey-Verification-Token": $0] } ?? [:]
        )
    }

    public func revokeAuthenticator(_ authenticatorId: String) async throws {
        _ = try await apiClient.request(
            "/users/me/authenticators/\(authenticatorId)",
            method: .DELETE
        )
    }

    public func updateAuthenticatorNickname(_ authenticatorId: String, nickname: String?) async throws -> CurrentUser {
        try await apiClient.requestJSON(
            "/users/me/authenticators/\(authenticatorId)",
            method: .PATCH,
            payload: UpdateAuthenticatorNicknameRequest(nickname: nickname)
        )
    }

    public func addEmailSignInMethod(email: String, password: String) async throws {
        let _: EmptyResponse = try await apiClient.requestJSON(
            "/users/me/email-sign-in-method",
            method: .POST,
            payload: RegisterUserRequest(email: email, password: password)
        )
    }

    public func changePassword(currentPassword: String, newPassword: String) async throws -> MessageResponse {
        try await apiClient.requestJSON(
            "/users/me/password/change",
            method: .POST,
            payload: ChangePasswordRequest(currentPassword: currentPassword, newPassword: newPassword)
        )
    }

    public func getAccountEmailChangeStatus() async throws -> AccountEmailChangeStatus {
        try await apiClient.requestJSON("/users/me/account-email-change")
    }

    public func requestAccountEmailChange(
        newEmail: String,
        currentPassword: String? = nil,
        passkeyVerificationToken: String? = nil
    ) async throws -> AccountEmailChangeStatus {
        try await apiClient.requestJSON(
            "/users/me/account-email-change",
            method: .POST,
            payload: AccountEmailChangeRequest(
                newEmail: newEmail,
                currentPassword: currentPassword,
                passkeyVerificationToken: passkeyVerificationToken
            )
        )
    }

    public func resendAccountEmailChange() async throws -> AccountEmailChangeStatus {
        try await apiClient.requestJSON(
            "/users/me/account-email-change/resend",
            method: .POST,
            payload: EmptyResponse()
        )
    }

    public func cancelAccountEmailChange() async throws {
        _ = try await apiClient.request(
            "/users/me/account-email-change",
            method: .DELETE
        )
    }
}

private struct AccountEmailChangeRequest: Codable {
    let newEmail: String
    let currentPassword: String?
    let passkeyVerificationToken: String?
}

private struct RegisterUserRequest: Codable {
    let email: String
    let password: String
}

private struct UpdateAuthenticatorNicknameRequest: Codable {
    let nickname: String?
}

private struct ChangePasswordRequest: Codable {
    let currentPassword: String
    let newPassword: String
}

private struct EmptyResponse: Codable {}
