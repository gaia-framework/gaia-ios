import GaiaSDK
import AuthenticationServices
import Foundation
import SwiftUI
import UIKit

@MainActor
final class AccountAccessViewModel: ObservableObject {
    enum PendingIdentityAction {
        case link(IdentityLinkProvider)
        case unlink(UserIdentitySummary)
        case verifiedLink(IdentityLinkProvider, token: String, authority: UUID)

        var verifiedProvider: IdentityLinkProvider? {
            if case .verifiedLink(let provider, _, _) = self { return provider }
            return nil
        }
    }

    enum PendingTotpManagementAction {
        case disable
        case regenerateRecoveryCodes

        var passkeyAction: PasskeyStepUpAction {
            switch self {
            case .disable:
                return .totpDisable
            case .regenerateRecoveryCodes:
                return .totpRecoveryCodesRegeneration
            }
        }
    }

    @Published var currentUser: CurrentUser?
    @Published var isLoading = false
    @Published var actionKey: String?
    @Published var errorMessage: String?
    @Published var successMessage: String?
    @Published var pendingIdentityAction: PendingIdentityAction?
    @Published var isPasskeyVerificationInProgress = false
    @Published var totpStatus: TotpStatusResponse?
    @Published var totpEnrollment: StartTotpEnrollmentResponse?
    @Published var recoveryCodes: [String] = []
    @Published var pendingTotpManagementAction: PendingTotpManagementAction?
    @Published var isTotpPasskeyVerificationInProgress = false
    @Published var accountEmailChangeStatus: AccountEmailChangeStatus?
    @Published var pendingAccountEmailChangeAddress: String?
    @Published var isAccountEmailPasskeyVerificationInProgress = false

    private let userService: UserService
    private let authService: AuthService
    private let passkeyCoordinator = PasskeyAuthorizationCoordinator()
    private weak var presentationAnchor: ASPresentationAnchor?

    private(set) var awaitingExternalReturn = false

    init(userService: UserService, authService: AuthService) {
        self.userService = userService
        self.authService = authService
    }

    var hasPasskeys: Bool {
        !(currentUser?.authenticators.filter { $0.type == "webauthn" }.isEmpty ?? true)
    }

    var hasVerifiedEmailSignIn: Bool {
        currentUser?.identities.contains {
            $0.provider == "email" && $0.verifiedAt != nil
        } ?? false
    }

    var isTotpEnabledOnServer: Bool {
        totpStatus?.enabled == true
    }

    var isTotpEnabledForUser: Bool {
        totpStatus?.enrolled == true
    }

    var hasPendingRecoveryCodes: Bool {
        !recoveryCodes.isEmpty
    }

    var isAccountEmailChangeAvailable: Bool {
        accountEmailChangeStatus?.isAvailable == true
    }

    func setPresentationAnchor(_ anchor: ASPresentationAnchor?) {
        presentationAnchor = anchor
        passkeyCoordinator.setPresentationAnchor(anchor)
    }

    func refresh() async {
        isLoading = true
        defer { isLoading = false }

        do {
            currentUser = try await userService.getMe()
            do {
                accountEmailChangeStatus = try await userService.getAccountEmailChangeStatus()
            } catch {
                accountEmailChangeStatus = nil
                errorMessage = "Account email status is temporarily unavailable. Your signed-in session is still active."
            }
            await refreshTotpStatus()
            awaitingExternalReturn = false
        } catch {
            totpStatus = nil
            errorMessage = error.localizedDescription
        }
    }

    func refreshTotpStatus() async {
        totpStatus = try? await authService.accountAccess.getTotpStatus()
    }

    func refreshAfterExternalReturnIfNeeded() async {
        guard awaitingExternalReturn else {
            return
        }

        await refresh()
    }

    func beginLinking(_ provider: IdentityLinkProvider, passkeyVerificationToken: String? = nil) async -> URL? {
        guard actionKey == nil, !isPasskeyVerificationInProgress || passkeyVerificationToken != nil else { return nil }
        pendingIdentityAction = nil
        clearMessages()
        do {
            return try await authService.withExclusiveBrowserFlow {
                await performLinking(provider, passkeyVerificationToken: passkeyVerificationToken)
            }
        } catch {
            handleIdentityLinkError(error, provider: provider)
            return nil
        }
    }

    private func performLinking(_ provider: IdentityLinkProvider, passkeyVerificationToken: String?) async -> URL? {
        let key = "link-\(provider.rawValue)"
        actionKey = key
        defer { actionKey = nil }

        do {
            guard let actorID = currentUser?.id else { throw NetworkError.invalidResponse }
            let callback = try authService.accountAccessReturn()
            let response = try await authService.accountAccess.createIdentityLinkToken(
                provider: provider,
                redirectURI: callback.absoluteString,
                passkeyVerificationToken: passkeyVerificationToken
            )

            guard response.provider == provider else {
                throw NetworkError.invalidResponse
            }

            try await completeRedirectLink(response, provider: provider, callbackURL: callback)
            let updated = try await userService.getMe()
            guard updated.id == actorID, updated.identities.contains(where: { $0.provider == provider.rawValue }) else {
                throw NetworkError.invalidResponse
            }
            currentUser = updated
            successMessage = "\(providerDisplayName(provider.rawValue)) linked successfully."
            return nil
        } catch {
            handleIdentityLinkError(error, provider: provider)
            return nil
        }
    }

    private func completeRedirectLink(
        _ response: IdentityLinkTokenResponse,
        provider: IdentityLinkProvider,
        callbackURL: URL
    ) async throws {
        guard let authorizationUrl = response.authorizationUrl,
              let authorizationURL = URL(string: authorizationUrl),
              response.flow != .hostedProvider || authService.isHostedFrontend(authorizationURL),
              let presentationAnchor else {
            throw NetworkError.invalidURL
        }

        awaitingExternalReturn = true
        defer { awaitingExternalReturn = false }
        let returnedURL = try await authService.completeProviderRedirectLink(
            authorizationURL: authorizationURL,
            callbackURL: callbackURL,
            presentationAnchor: presentationAnchor
        )
        try AccountLinkCallback(returnedURL).validate(for: provider)
    }

    func unlink(_ identity: UserIdentitySummary, passkeyVerificationToken: String? = nil) async -> Bool {
        guard actionKey == nil, !isPasskeyVerificationInProgress || passkeyVerificationToken != nil else { return false }
        pendingIdentityAction = nil
        clearMessages()
        actionKey = unlinkActionKey(for: identity)
        defer { actionKey = nil }

        do {
            try await userService.unlinkIdentity(identity.id, passkeyVerificationToken: passkeyVerificationToken)
            successMessage = "\(providerDisplayName(identity.provider)) account unlinked."
            await refresh()
            return true
        } catch {
            if case .apiError(_, _, let code) = error as? NetworkError,
               code == "assurance_required",
               hasPasskeys {
                pendingIdentityAction = .unlink(identity)
            } else {
                errorMessage = error.localizedDescription
            }
            return false
        }
    }

    func enrollPasskey(nickname: String?) async -> Bool {
        actionKey = "enroll-passkey"
        defer { actionKey = nil }

        do {
            if authService.serverProfile != nil {
                guard let presentationAnchor, let original = currentUser else { throw NetworkError.invalidResponse }
                _ = try await authService.verifyHostedPasskey(action: "passkey_enrollment", nickname: nickname, presentationAnchor: presentationAnchor)
                let updated = try await userService.getMe()
                guard updated.id == original.id, updated.authenticators.contains(where: { candidate in
                    candidate.type == "webauthn" && !original.authenticators.contains(where: { $0.id == candidate.id })
                }) else { throw NetworkError.invalidResponse }
                currentUser = updated
                successMessage = "Passkey enrolled."
                await refresh()
                return true
            }
            let start = try await authService.accountAccess.startPasskeyEnrollment(nickname: nickname)
            let options = try decodeOptions(start.options, as: PasskeyRegistrationOptions.self)
            let responsePayload = try await passkeyCoordinator.createPasskey(using: options)
            _ = try await authService.accountAccess.completePasskeyEnrollment(
                challengeToken: start.challengeToken,
                responsePayload: responsePayload
            )
            successMessage = "Passkey enrolled."
            await refresh()
            return true
        } catch {
            errorMessage = passkeyErrorMessage(for: error)
            return false
        }
    }

    func removePasskey(_ authenticator: UserAuthenticatorSummary) async {
        actionKey = removePasskeyActionKey(for: authenticator)
        defer { actionKey = nil }

        do {
            try await userService.revokeAuthenticator(authenticator.id)
            successMessage = "Passkey removed."
            await refresh()
        } catch {
            errorMessage = error.localizedDescription
        }
    }

    func updatePasskeyNickname(_ authenticator: UserAuthenticatorSummary, nickname: String?) async -> Bool {
        actionKey = editPasskeyActionKey(for: authenticator)
        defer { actionKey = nil }

        do {
            currentUser = try await userService.updateAuthenticatorNickname(authenticator.id, nickname: nickname)
            successMessage = "Passkey nickname updated."
            return true
        } catch {
            errorMessage = error.localizedDescription
            return false
        }
    }

    func addEmailSignInMethod(email: String, password: String) async -> Bool {
        actionKey = "add-email-sign-in"
        defer { actionKey = nil }

        do {
            try await userService.addEmailSignInMethod(email: email, password: password)
            successMessage = "Email sign-in method added. Check your inbox to verify it."
            await refresh()
            return true
        } catch {
            errorMessage = error.localizedDescription
            return false
        }
    }

    func changePassword(currentPassword: String, newPassword: String) async -> Bool {
        actionKey = "change-password"
        defer { actionKey = nil }

        do {
            let response = try await userService.changePassword(currentPassword: currentPassword, newPassword: newPassword)
            successMessage = response.message
            return true
        } catch {
            errorMessage = error.localizedDescription
            return false
        }
    }

    func requestAccountEmailChange(
        newEmail: String,
        currentPassword: String? = nil,
        passkeyVerificationToken: String? = nil
    ) async -> Bool {
        guard isAccountEmailChangeAvailable else {
            errorMessage = "Account email changes require outbound email delivery on this deployment."
            return false
        }

        actionKey = "request-account-email-change"
        defer { actionKey = nil }

        do {
            accountEmailChangeStatus = try await userService.requestAccountEmailChange(
                newEmail: newEmail,
                currentPassword: currentPassword,
                passkeyVerificationToken: passkeyVerificationToken
            )
            pendingAccountEmailChangeAddress = nil
            successMessage = "Confirmation sent. Your current account email remains active until the new address is verified."
            return true
        } catch {
            if case .apiError(_, let message, let code) = error as? NetworkError,
               code == "assurance_required" {
                pendingAccountEmailChangeAddress = newEmail
                errorMessage = message ?? "Sign in again or verify with a passkey to change the canonical GAIA account email."
            } else {
                errorMessage = error.localizedDescription
            }
            return false
        }
    }

    func reauthenticateForAccountEmailChange() async -> Bool {
        guard isAccountEmailChangeAvailable else {
            errorMessage = "Account email changes require outbound email delivery on this deployment."
            return false
        }

        guard let presentationAnchor else {
            errorMessage = "GAIA could not present the secure sign-in window. Try again."
            return false
        }

        actionKey = "reauthenticate-account-email-change"
        defer { actionKey = nil }
        do {
            guard let accountID = currentUser?.id else { throw NetworkError.missingBearerToken }
            _ = try await authService.signInWithBrowser(presentationAnchor: presentationAnchor, requiringAccount: accountID)
            await refresh()
            successMessage = "Sign-in refreshed. Send the account email confirmation again to continue."
            return true
        } catch {
            errorMessage = error.localizedDescription
            return false
        }
    }

    private func verifyPasskey(action: PasskeyStepUpAction) async throws -> String {
        if authService.serverProfile != nil {
            guard let presentationAnchor else { throw NetworkError.invalidResponse }
            return try await authService.verifyHostedPasskey(action: action.rawValue, presentationAnchor: presentationAnchor)
        }
        let start = try await authService.accountAccess.startPasskeyStepUp(action: action)
        let options = try decodeOptions(start.options, as: PasskeyAuthenticationOptions.self)
        let response = try await passkeyCoordinator.verifyPasskey(using: options)
        return try await authService.accountAccess.completePasskeyStepUp(
            action: action, challengeToken: start.challengeToken, responsePayload: response
        ).verificationToken
    }

    func verifyAccountEmailChangeWithPasskey() async -> Bool {
        guard let email = pendingAccountEmailChangeAddress else {
            return false
        }

        isAccountEmailPasskeyVerificationInProgress = true
        defer { isAccountEmailPasskeyVerificationInProgress = false }

        do {
            let verificationToken = try await verifyPasskey(action: .accountEmailChange)
            return await requestAccountEmailChange(
                newEmail: email,
                passkeyVerificationToken: verificationToken
            )
        } catch {
            errorMessage = passkeyErrorMessage(for: error)
            return false
        }
    }

    func resendAccountEmailChange() async {
        guard isAccountEmailChangeAvailable else {
            errorMessage = "Account email changes require outbound email delivery on this deployment."
            return
        }

        actionKey = "resend-account-email-change"
        defer { actionKey = nil }

        do {
            accountEmailChangeStatus = try await userService.resendAccountEmailChange()
            successMessage = "A new confirmation email was sent. The previous link no longer works."
        } catch {
            errorMessage = error.localizedDescription
        }
    }

    func cancelAccountEmailChange() async {
        actionKey = "cancel-account-email-change"
        defer { actionKey = nil }

        do {
            try await userService.cancelAccountEmailChange()
            accountEmailChangeStatus = AccountEmailChangeStatus(
                availability: accountEmailChangeStatus?.availability ?? "available",
                status: "none",
                eligibleEmails: accountEmailChangeStatus?.eligibleEmails ?? [],
                email: nil,
                expiresAt: nil,
                resendAvailableAt: nil,
                resendCount: nil
            )
            pendingAccountEmailChangeAddress = nil
            successMessage = "Pending account email change cancelled."
        } catch {
            errorMessage = error.localizedDescription
        }
    }

    func continuePendingIdentityAction() async -> URL? {
        guard let pendingIdentityAction, actionKey == nil, !isPasskeyVerificationInProgress else {
            return nil
        }
        clearMessages()
        isPasskeyVerificationInProgress = true
        defer { isPasskeyVerificationInProgress = false }

        let authority = OAuthCredentialState.shared.snapshot().authority
        do {
            switch pendingIdentityAction {
            case .verifiedLink(let provider, let token, let verifiedAuthority):
                self.pendingIdentityAction = nil
                guard authority == verifiedAuthority, authService.serverProfile == ServerProfile.current else {
                    errorMessage = "Your sign-in session changed. Start linking again to continue."
                    return nil
                }
                return await beginLinking(provider, passkeyVerificationToken: token)
            case .link(let provider):
                let verificationToken = try await verifyPasskey(action: .identityLinking)
                if authService.serverProfile != nil {
                    // The next tap opens a separate provider session after the passkey sheet dismisses.
                    self.pendingIdentityAction = .verifiedLink(provider, token: verificationToken, authority: authority)
                    return nil
                }
                return await beginLinking(provider, passkeyVerificationToken: verificationToken)
            case .unlink(let identity):
                let verificationToken = try await verifyPasskey(action: .identityLinking)
                _ = await unlink(identity, passkeyVerificationToken: verificationToken)
                return nil
            }
        } catch {
            errorMessage = passkeyErrorMessage(for: error)
            return nil
        }
    }

    func startTotpEnrollment() async -> Bool {
        guard isTotpEnabledOnServer else {
            errorMessage = "Authenticator app verification is not enabled on this GAIA server right now."
            return false
        }

        actionKey = "start-totp-enrollment"
        defer { actionKey = nil }

        do {
            totpEnrollment = try await authService.accountAccess.startTotpEnrollment()
            recoveryCodes = []
            pendingTotpManagementAction = nil
            return true
        } catch {
            errorMessage = error.localizedDescription
            return false
        }
    }

    func completeTotpEnrollment(code: String) async -> Bool {
        guard let totpEnrollment else {
            errorMessage = "Start authenticator app setup again to continue."
            return false
        }

        actionKey = "complete-totp-enrollment"
        defer { actionKey = nil }

        do {
            let result = try await authService.accountAccess.completeTotpEnrollment(
                challengeToken: totpEnrollment.challengeToken,
                code: code
            )
            recoveryCodes = result.recoveryCodes
            successMessage = "Authenticator app verification is enabled. Save your recovery codes before closing this screen."
            await refresh()
            return true
        } catch {
            errorMessage = error.localizedDescription
            return false
        }
    }

    func disableTotp() async -> Bool {
        guard isTotpEnabledForUser else {
            errorMessage = "Authenticator app verification is not set up for this account yet."
            return false
        }

        return await performTotpManagementAction(.disable)
    }

    func regenerateTotpRecoveryCodes() async -> Bool {
        guard isTotpEnabledForUser else {
            errorMessage = "Set up an authenticator app for this account before generating recovery codes."
            return false
        }

        return await performTotpManagementAction(.regenerateRecoveryCodes)
    }

    func verifyPendingTotpManagementActionWithPasskey() async -> Bool {
        guard let pendingTotpManagementAction else {
            return false
        }

        isTotpPasskeyVerificationInProgress = true
        defer { isTotpPasskeyVerificationInProgress = false }

        do {
            let verificationToken = try await verifyPasskey(action: pendingTotpManagementAction.passkeyAction)

            return await performTotpManagementAction(
                pendingTotpManagementAction,
                passkeyVerificationToken: verificationToken
            )
        } catch {
            errorMessage = passkeyErrorMessage(for: error)
            return false
        }
    }

    func clearTotpFlow() {
        totpEnrollment = nil
        recoveryCodes = []
        pendingTotpManagementAction = nil
    }

    func linkActionKey(for provider: IdentityLinkProvider) -> String {
        "link-\(provider.rawValue)"
    }

    func unlinkActionKey(for identity: UserIdentitySummary) -> String {
        "unlink-\(identity.id)"
    }

    func removePasskeyActionKey(for authenticator: UserAuthenticatorSummary) -> String {
        "remove-passkey-\(authenticator.id)"
    }

    func editPasskeyActionKey(for authenticator: UserAuthenticatorSummary) -> String {
        "edit-passkey-\(authenticator.id)"
    }

    func clearMessages() {
        errorMessage = nil
        successMessage = nil
    }

    private func handleIdentityLinkError(_ error: Error, provider: IdentityLinkProvider) {
        if case .apiError(_, _, let code) = error as? NetworkError,
           code == "assurance_required",
           hasPasskeys {
            pendingIdentityAction = .link(provider)
            return
        }

        if let webError = error as? ASWebAuthenticationSessionError, webError.code == .canceledLogin {
            errorMessage = "\(providerDisplayName(provider.rawValue)) linking was canceled."
        } else if let authorizationError = error as? ASAuthorizationError, authorizationError.code == .canceled {
            errorMessage = "Apple linking was canceled."
        } else {
            errorMessage = error.localizedDescription
        }
    }

    private func performTotpManagementAction(
        _ action: PendingTotpManagementAction,
        passkeyVerificationToken: String? = nil
    ) async -> Bool {
        actionKey = action == .disable ? "disable-totp" : "regenerate-totp-recovery-codes"
        defer { actionKey = nil }

        do {
            switch action {
            case .disable:
                try await authService.accountAccess.disableTotp(passkeyVerificationToken: passkeyVerificationToken)
                successMessage = "Authenticator app verification disabled."
                clearTotpFlow()
            case .regenerateRecoveryCodes:
                let response = try await authService.accountAccess.regenerateTotpRecoveryCodes(passkeyVerificationToken: passkeyVerificationToken)
                recoveryCodes = response.recoveryCodes
                totpEnrollment = nil
                successMessage = "Recovery codes regenerated. Save the new set before closing this screen."
            }

            pendingTotpManagementAction = nil
            await refresh()
            return true
        } catch {
            if case .apiError(_, let message, let code) = error as? NetworkError,
               code == "assurance_required",
               hasPasskeys,
               passkeyVerificationToken == nil {
                pendingTotpManagementAction = action
                errorMessage = message ?? totpManagementAssuranceMessage(for: action)
                return false
            }

            errorMessage = error.localizedDescription
            return false
        }
    }

    private func decodeOptions<T: Decodable>(_ options: [String: JSONValue], as type: T.Type) throws -> T {
        let data = try JSONEncoder().encode(options)
        return try JSONDecoder().decode(type, from: data)
    }

    private func passkeyErrorMessage(for error: Error) -> String {
        if let authError = error as? ASAuthorizationError {
            switch authError.code {
            case .failed:
                return "Passkey creation failed before the credential could be completed. This usually means the app-domain association is not fully active yet, the AASA file is not reachable by Apple, or the device cannot complete the WebAuthn request for this relying-party domain."
            case .deviceNotConfiguredForPasskeyCreation:
                return "This device is not currently configured for passkey creation. Enable iCloud Keychain and a device passcode, Face ID, or Touch ID first."
            case .canceled:
                return "Passkey creation was canceled."
            default:
                break
            }
        }

        return error.localizedDescription
    }
}
