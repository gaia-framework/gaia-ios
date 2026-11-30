import GaiaSDK
import Foundation

struct AccountLinkCallback {
    let provider: String?
    let status: String?
    let errorMessage: String?

    init(_ url: URL) {
        var components = URLComponents(url: url, resolvingAgainstBaseURL: false)
        // The server serializes form fields with URLSearchParams. Normalize spaces
        // before percent decoding so a literal plus encoded as %2B stays intact.
        let query = components?.percentEncodedQuery?.replacingOccurrences(of: "+", with: "%20")
        components?.percentEncodedQuery = query
        let fields = components?.queryItems
        provider = fields?.first { $0.name == "linkProvider" }?.value
        status = fields?.first { $0.name == "linkStatus" }?.value
        errorMessage = fields?.first { $0.name == "error" }?.value
    }

    func validate(for expected: IdentityLinkProvider) throws {
        if let provider, provider != expected.rawValue { throw NetworkError.invalidResponse }
        if status == "error" { throw NativeIdentityLinkError.providerRejected(errorMessage) }
        guard provider != nil, status == "success" else {
            throw NetworkError.invalidResponse
        }
    }
}

private enum NativeIdentityLinkError: LocalizedError {
    case providerRejected(String?)

    var errorDescription: String? {
        switch self {
        case .providerRejected(let message):
            return message?.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty == false
                ? message
                : "The provider did not complete account linking."
        }
    }
}

enum SignInMethodProvider: String, CaseIterable, Identifiable {
    case email
    case msentra
    case apple
    case google

    var id: String { rawValue }

    var title: String {
        switch self {
        case .email:
            return "Email"
        case .msentra:
            return "Microsoft"
        case .apple:
            return "Apple"
        case .google:
            return "Google"
        }
    }

    var description: String {
        switch self {
        case .email:
            return "Sign in with an email address and password."
        case .msentra:
            return "Sign in to GAIA with your Microsoft account."
        case .apple:
            return "Sign in to GAIA with your Apple Account."
        case .google:
            return "Sign in to GAIA with your Google account."
        }
    }

    var iconName: String {
        switch self {
        case .email:
            return "envelope"
        case .msentra:
            return "building.2"
        case .apple:
            return "apple.logo"
        case .google:
            return "g.circle.fill"
        }
    }

    var identityProvider: IdentityLinkProvider? {
        switch self {
        case .email:
            return nil
        case .msentra:
            return .msentra
        case .apple:
            return .apple
        case .google:
            return .google
        }
    }
}

enum ExternalAccountProvider: String, CaseIterable, Identifiable {
    case discord
    case slack
    case telegram

    var id: String { rawValue }

    var title: String {
        switch self {
        case .discord:
            return "Discord"
        case .slack:
            return "Slack"
        case .telegram:
            return "Telegram"
        }
    }

    var description: String {
        switch self {
        case .discord:
            return "Use GAIA from your Discord account."
        case .slack:
            return "Use GAIA in your Slack workspace."
        case .telegram:
            return "Message GAIA from your Telegram account."
        }
    }

    var iconName: String {
        switch self {
        case .discord:
            return "gamecontroller"
        case .slack:
            return "bubble.left.and.bubble.right"
        case .telegram:
            return "paperplane"
        }
    }

    var identityProvider: IdentityLinkProvider {
        IdentityLinkProvider(rawValue: rawValue) ?? .discord
    }
}

func isFirstPartyProvider(_ provider: String) -> Bool {
    provider == "email" || provider == "msentra" || provider == "apple" || provider == "google"
}

func isExternalProvider(_ provider: String) -> Bool {
    provider == "discord" || provider == "slack" || provider == "telegram"
}

func providerDisplayName(_ provider: String) -> String {
    switch provider {
    case "email":
        return "Email"
    case "msentra":
        return "Microsoft"
    case "apple":
        return "Apple"
    case "google":
        return "Google"
    case "discord":
        return "Discord"
    case "slack":
        return "Slack"
    case "telegram":
        return "Telegram"
    default:
        return provider.capitalized
    }
}

func accountDisplayValue(_ identity: UserIdentitySummary) -> String {
    identity.providerDisplayName ?? identity.providerUsername ?? identity.email ?? identity.providerUserId
}

extension UserIdentitySummary {
    var linkedAccountLabel: String {
        if isExternalProvider(provider) {
            return providerUsername?.trimmedNilIfEmpty ?? providerDisplayName?.trimmedNilIfEmpty
                ?? email?.trimmedNilIfEmpty ?? providerUserId
        }
        return email?.trimmedNilIfEmpty ?? providerUsername?.trimmedNilIfEmpty
            ?? providerDisplayName?.trimmedNilIfEmpty ?? providerUserId
    }

    func needsAccountID(among identities: [Self]) -> Bool {
        providerUserId != linkedAccountLabel && identities.contains { other in
            other.provider == provider && other.id != id &&
                other.linkedAccountLabel.caseInsensitiveCompare(linkedAccountLabel) == .orderedSame
        }
    }
}

func secondaryIdentityValue(_ identity: UserIdentitySummary) -> String {
    if let providerDisplayName = identity.providerDisplayName,
       let providerUsername = identity.providerUsername,
       providerDisplayName != providerUsername {
        return providerUsername
    }

    if (identity.providerDisplayName != nil || identity.providerUsername != nil), let email = identity.email {
        return email
    }

    return "ID: \(identity.providerUserId)"
}

func accountTimestamp(_ value: String) -> Date? {
    (try? Date.ISO8601FormatStyle(includingFractionalSeconds: true).parse(value))
        ?? (try? Date.ISO8601FormatStyle().parse(value))
}

func formatLinkedDate(_ value: String) -> String {
    guard let date = accountTimestamp(value) else { return "Unknown date" }
    return DateFormatter.accountAccessDisplay.string(from: date)
}

func recognizedPasskeyLabel(_ authenticator: UserAuthenticatorSummary) -> String? {
    if let authenticatorName = authenticator.authenticatorName?.trimmedNilIfEmpty {
        if let vendorName = authenticator.vendorName?.trimmedNilIfEmpty,
           vendorName != authenticatorName {
            return "\(authenticatorName) (\(vendorName))"
        }

        return authenticatorName
    }

    return authenticator.vendorName?.trimmedNilIfEmpty
}

func passkeyLabel(_ authenticator: UserAuthenticatorSummary) -> String {
    authenticator.nickname?.trimmedNilIfEmpty
        ?? recognizedPasskeyLabel(authenticator)
        ?? (passkeyStorageLabel(authenticator) == "Passkey credential"
            ? "Passkey"
            : "\(passkeyStorageLabel(authenticator)) passkey")
}

func passkeyDescription(_ authenticator: UserAuthenticatorSummary) -> String {
    let storage = passkeyStorageLabel(authenticator)
    if storage == "Synced or backup-capable" {
        return "Passkey that can sync or be restored across supported devices."
    }
    if storage == "Device-bound" {
        return "Passkey tied to a specific device profile."
    }
    return "Passkey available for enabled GAIA sign-in flows and protected account actions."
}

func passkeyStorageLabel(_ authenticator: UserAuthenticatorSummary) -> String {
    if authenticator.isBackedUp == true || authenticator.deviceType == "multiDevice" {
        return "Synced or backup-capable"
    }

    if authenticator.deviceType == "singleDevice" {
        return "Device-bound"
    }

    return "Passkey credential"
}

/// Distinguish registrations even when a manager supplies the same name for several keys.
func passkeyDistinction(_ authenticator: UserAuthenticatorSummary, among passkeys: [UserAuthenticatorSummary]) -> String? {
    let name = passkeyLabel(authenticator)
    let others = passkeys.filter { $0.id != authenticator.id && passkeyLabel($0).localizedCaseInsensitiveCompare(name) == .orderedSame }
    guard !others.isEmpty else { return nil }
    let date = formatLinkedDate(authenticator.createdAt)
    let registered = "Added \(date)"
    let sameDay = others.filter { formatLinkedDate($0.createdAt) == date }
    guard !sameDay.isEmpty else { return registered }
    let suffix = authenticator.id.suffix(6)
    let reference = sameDay.contains { $0.id.suffix(6) == suffix } ? authenticator.id : String(suffix)
    return "\(registered) · \(reference)"
}

func formatTransport(_ transport: String) -> String {
    switch transport {
    case "internal":
        return "Built into a device"
    case "hybrid":
        return "Nearby device"
    case "usb":
        return "USB security key"
    case "nfc":
        return "NFC security key"
    case "ble":
        return "Bluetooth security key"
    default:
        return transport
    }
}

func unlinkConfirmationMessage(for identity: UserIdentitySummary, among identities: [UserIdentitySummary]) -> String {
    let name = identity.needsAccountID(among: identities)
        ? "\(identity.linkedAccountLabel) (\(identity.providerUserId))" : identity.linkedAccountLabel
    if isFirstPartyProvider(identity.provider) {
        return "Remove \(name) as a \(providerDisplayName(identity.provider)) sign-in for GAIA? You must keep at least one sign-in method."
    }

    return "Disconnect \(name) from your GAIA account on \(providerDisplayName(identity.provider))?"
}

func identityLinkingAssuranceMessage(for action: AccountAccessViewModel.PendingIdentityAction) -> String {
    switch action {
    case .verifiedLink(let provider, _, _):
        return "Choose the \(providerDisplayName(provider.rawValue)) account to link to GAIA."
    case .link(let provider):
        return "Use your GAIA passkey to link \(providerDisplayName(provider.rawValue))."
    case .unlink(let identity):
        return "Use your GAIA passkey to unlink \(providerDisplayName(identity.provider))."
    }
}

func totpManagementAssuranceMessage(for action: AccountAccessViewModel.PendingTotpManagementAction?) -> String {
    guard let action else {
        return "Recent sign-in is required to manage authenticator app verification. Verify with a passkey to continue, or sign in again and retry."
    }

    switch action {
    case .disable:
        return "Recent sign-in is required to disable authenticator app verification. Verify with a passkey to continue, or sign in again and retry."
    case .regenerateRecoveryCodes:
        return "Recent sign-in is required to regenerate authenticator recovery codes. Verify with a passkey to continue, or sign in again and retry."
    }
}

extension String {
    var trimmedNilIfEmpty: String? {
        let trimmed = trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed.isEmpty ? nil : trimmed
    }
}

extension DateFormatter {
    static let accountAccessDisplay: DateFormatter = {
        let formatter = DateFormatter()
        formatter.dateStyle = .medium
        formatter.timeStyle = .none
        return formatter
    }()
}

extension Data {
    init(base64URLEncoded value: String) throws {
        var base64 = value.replacingOccurrences(of: "-", with: "+")
            .replacingOccurrences(of: "_", with: "/")

        let padding = 4 - base64.count % 4
        if padding < 4 {
            base64.append(String(repeating: "=", count: padding))
        }

        guard let data = Data(base64Encoded: base64) else {
            throw NetworkError.invalidResponse
        }

        self = data
    }

    func base64URLEncodedString() -> String {
        base64EncodedString()
            .replacingOccurrences(of: "+", with: "-")
            .replacingOccurrences(of: "/", with: "_")
            .replacingOccurrences(of: "=", with: "")
    }
}
