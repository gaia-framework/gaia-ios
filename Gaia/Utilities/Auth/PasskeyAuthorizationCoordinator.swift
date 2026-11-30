import GaiaSDK
import AuthenticationServices

enum PasskeyAuthorizationCoordinatorError: LocalizedError {
    case missingPresentationAnchor

    var errorDescription: String? {
        switch self {
        case .missingPresentationAnchor:
            return "Unable to present the passkey sheet because no presentation anchor is available yet."
        }
    }
}

@MainActor
final class PasskeyAuthorizationCoordinator: NSObject, ASAuthorizationControllerDelegate, ASAuthorizationControllerPresentationContextProviding {
    private var continuation: CheckedContinuation<[String: JSONValue], Error>?
    private weak var presentationAnchorRef: ASPresentationAnchor?

    func setPresentationAnchor(_ anchor: ASPresentationAnchor?) {
        presentationAnchorRef = anchor
    }

    func createPasskey(using options: PasskeyRegistrationOptions) async throws -> [String: JSONValue] {
        guard let relyingPartyIdentifier = options.rp.id?.trimmedNilIfEmpty else {
            throw NetworkError.invalidResponse
        }

        let provider = ASAuthorizationPlatformPublicKeyCredentialProvider(relyingPartyIdentifier: relyingPartyIdentifier)
        let request = provider.createCredentialRegistrationRequest(
            challenge: try Data(base64URLEncoded: options.challenge),
            name: options.user.name,
            userID: try Data(base64URLEncoded: options.user.id)
        )

        if let preference = options.authenticatorSelection?.userVerification {
            request.userVerificationPreference = userVerificationPreference(for: preference)
        }

        return try await perform(request: request)
    }

    func verifyPasskey(using options: PasskeyAuthenticationOptions) async throws -> [String: JSONValue] {
        guard let relyingPartyIdentifier = options.rpId?.trimmedNilIfEmpty else {
            throw NetworkError.invalidResponse
        }

        let provider = ASAuthorizationPlatformPublicKeyCredentialProvider(relyingPartyIdentifier: relyingPartyIdentifier)
        let request = provider.createCredentialAssertionRequest(challenge: try Data(base64URLEncoded: options.challenge))
        request.userVerificationPreference = userVerificationPreference(for: options.userVerification)
        return try await perform(request: request)
    }

    func presentationAnchor(for controller: ASAuthorizationController) -> ASPresentationAnchor {
        presentationAnchorRef ?? ASPresentationAnchor()
    }

    func authorizationController(controller: ASAuthorizationController, didCompleteWithAuthorization authorization: ASAuthorization) {
        if let credential = authorization.credential as? ASAuthorizationPlatformPublicKeyCredentialRegistration {
            continuation?.resume(returning: registrationPayload(from: credential))
            continuation = nil
            return
        }

        if let credential = authorization.credential as? ASAuthorizationPlatformPublicKeyCredentialAssertion {
            continuation?.resume(returning: assertionPayload(from: credential))
            continuation = nil
            return
        }

        continuation?.resume(throwing: NetworkError.invalidResponse)
        continuation = nil
    }

    func authorizationController(controller: ASAuthorizationController, didCompleteWithError error: Error) {
        continuation?.resume(throwing: error)
        continuation = nil
    }

    private func perform(request: ASAuthorizationRequest) async throws -> [String: JSONValue] {
        guard presentationAnchorRef != nil else {
            throw PasskeyAuthorizationCoordinatorError.missingPresentationAnchor
        }

        return try await withCheckedThrowingContinuation { continuation in
            self.continuation = continuation
            let controller = ASAuthorizationController(authorizationRequests: [request])
            controller.delegate = self
            controller.presentationContextProvider = self
            controller.performRequests()
        }
    }

    private func registrationPayload(from credential: ASAuthorizationPlatformPublicKeyCredentialRegistration) -> [String: JSONValue] {
        [
            "id": .string(credential.credentialID.base64URLEncodedString()),
            "rawId": .string(credential.credentialID.base64URLEncodedString()),
            "type": .string("public-key"),
            "response": .object([
                "attestationObject": .string(credential.rawAttestationObject?.base64URLEncodedString() ?? ""),
                "clientDataJSON": .string(credential.rawClientDataJSON.base64URLEncodedString())
            ]),
            "clientExtensionResults": .object([:])
        ]
    }

    private func assertionPayload(from credential: ASAuthorizationPlatformPublicKeyCredentialAssertion) -> [String: JSONValue] {
        var response: [String: JSONValue] = [
            "clientDataJSON": .string(credential.rawClientDataJSON.base64URLEncodedString()),
            "authenticatorData": .string(credential.rawAuthenticatorData.base64URLEncodedString()),
            "signature": .string(credential.signature.base64URLEncodedString())
        ]

        if let userID = credential.userID {
            response["userHandle"] = .string(userID.base64URLEncodedString())
        }

        return [
            "id": .string(credential.credentialID.base64URLEncodedString()),
            "rawId": .string(credential.credentialID.base64URLEncodedString()),
            "type": .string("public-key"),
            "response": .object(response),
            "clientExtensionResults": .object([:])
        ]
    }

    private func userVerificationPreference(for value: String?) -> ASAuthorizationPublicKeyCredentialUserVerificationPreference {
        switch value {
        case "required":
            return .required
        case "discouraged":
            return .discouraged
        default:
            return .preferred
        }
    }
}