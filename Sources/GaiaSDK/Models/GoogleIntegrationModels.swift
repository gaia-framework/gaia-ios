import Foundation

public struct GoogleIntegrationCapability: Codable, Equatable, Identifiable, Sendable {
    public let id: String
    public let name: String
    public let description: String
    public static let allowed: Set<String> = [
        "gmail.read", "gmail.send", "gmail.drafts", "gmail.organize",
        "drive.read", "drive.create", "drive.write",
        "calendar.read", "calendar.write", "contacts.read", "contacts.write",
    ]

    public init(id: String, name: String, description: String) {
        self.id = id
        self.name = name
        self.description = description
    }
}

// New permissions are separated on the wire so earlier account clients never see unknown enum values.
private struct DeskPermissions: Codable, Equatable, Sendable {
    let granted: [String]
    let enabled: [String]
    let missing: [String]
    let isDefaultFor: [String]
}

private enum IntegrationAccountKeys: String, CodingKey {
    case provider, providerAccountId, providerAccountUsername, email, displayName
    case legacyGranted = "grantedCapabilities"
    case legacyEnabled = "enabledCapabilities"
    case legacyDefaults = "isDefaultFor"
    case reconnectRequired, revocationPending, preferredCalendarId, tenantId, accountKind, deskPermissions
}

private func union(_ legacy: [String], _ additions: [String]?) -> [String] {
    guard let additions else { return legacy }
    var known = Set(legacy)
    return legacy + additions.filter { known.insert($0).inserted }
}

public struct GoogleIntegrationAccount: Codable, Equatable, Identifiable, Sendable {
    public let provider: String
    public let providerAccountId: String
    public let providerAccountUsername: String
    public let email: String?
    public let displayName: String?
    private typealias CodingKeys = IntegrationAccountKeys
    private let deskPermissions: DeskPermissions?
    private let legacyGranted: [String]
    private let legacyEnabled: [String]
    private let legacyDefaults: [String]

    public var grantedCapabilities: [String] { union(legacyGranted, deskPermissions?.granted) }
    public var enabledCapabilities: [String] { union(legacyEnabled, deskPermissions?.enabled) }
    public let reconnectRequired: Bool
    public let revocationPending: Bool?
    public var isDefaultFor: [String] { union(legacyDefaults, deskPermissions?.isDefaultFor) }
    public var preferredCalendarId: String? = nil
    public var tenantId: String? = nil
    public var accountKind: String? = nil

    public var id: String { providerAccountId }
    public var label: String { email ?? providerAccountUsername }
    public var missingCapabilities: [String] {
        let granted = Set(grantedCapabilities)
        return union(enabledCapabilities.filter { !granted.contains($0) }, deskPermissions?.missing)
    }
    public func canDefault(for service: String) -> Bool {
        guard !reconnectRequired, revocationPending != true else { return false }
        let usable = Set(enabledCapabilities).intersection(grantedCapabilities)
        guard ["gmail", "drive", "calendar", "contacts"].contains(service) else { return false }
        return usable.intersection(GoogleIntegrationCapability.allowed)
            .contains { $0.hasPrefix(service + ".") }
    }

    public init(
        provider: String,
        providerAccountId: String,
        providerAccountUsername: String,
        email: String?,
        displayName: String?,
        grantedCapabilities: [String],
        enabledCapabilities: [String],
        reconnectRequired: Bool,
        revocationPending: Bool?,
        isDefaultFor: [String],
        preferredCalendarId: String? = nil,
        tenantId: String? = nil,
        accountKind: String? = nil
    ) {
        self.provider = provider
        self.providerAccountId = providerAccountId
        self.providerAccountUsername = providerAccountUsername
        self.email = email
        self.displayName = displayName
        deskPermissions = nil
        legacyGranted = grantedCapabilities
        legacyEnabled = enabledCapabilities
        self.reconnectRequired = reconnectRequired
        self.revocationPending = revocationPending
        legacyDefaults = isDefaultFor
        self.preferredCalendarId = preferredCalendarId
        self.tenantId = tenantId
        self.accountKind = accountKind
    }
}

private enum AccountListKeys: String, CodingKey {
    case accounts
    case serviceDefaults = "defaults"
}

// Older responses supplied the contact default directly. Newer ones mark the selected account instead.
private func accountDefaults(_ original: [String: String], contactIDs: [String]) -> [String: String] {
    var result = original
    if contactIDs.count == 1 { result["contacts"] = contactIDs[0] }
    return result
}

public struct GoogleIntegrationAccountsResponse: Codable, Equatable, Sendable {
    public let accounts: [GoogleIntegrationAccount]
    private typealias CodingKeys = AccountListKeys
    private let serviceDefaults: [String: String]

    public var defaults: [String: String] {
        accountDefaults(serviceDefaults, contactIDs: accounts.filter { $0.isDefaultFor.contains("contacts") }.map(\.id))
    }

    public init(accounts: [GoogleIntegrationAccount], defaults: [String: String]) {
        self.accounts = accounts
        serviceDefaults = defaults
    }
}

public struct GoogleIntegrationStart: Codable, Sendable {
    public let txnId: String
    public let url: String

    public init(txnId: String, url: String) {
        self.txnId = txnId
        self.url = url
    }
}

public struct GoogleIntegrationTransaction: Codable, Equatable, Sendable {
    public let txnId: String
    public let provider: String
    public let status: String
    public let providerAccountId: String?
    public let error: String?

    public init(txnId: String, provider: String, status: String, providerAccountId: String?, error: String?) {
        self.txnId = txnId
        self.provider = provider
        self.status = status
        self.providerAccountId = providerAccountId
        self.error = error
    }
}

public struct MicrosoftIntegrationCapability: Codable, Equatable, Identifiable, Sendable {
    public let id: String
    public let name: String
    public let description: String
    public static let allowed: Set<String> = [
        "outlook.read", "outlook.send", "outlook.drafts", "outlook.organize",
        "onedrive.read", "onedrive.create", "onedrive.write",
        "calendar.read", "calendar.write", "contacts.read", "contacts.write",
    ]

    public init(id: String, name: String, description: String) {
        self.id = id
        self.name = name
        self.description = description
    }
}

public struct MicrosoftIntegrationAccount: Codable, Equatable, Identifiable, Sendable {
    public let provider: String
    public let providerAccountId: String
    public let providerAccountUsername: String
    public let email: String?
    public let displayName: String?
    private typealias CodingKeys = IntegrationAccountKeys
    private let deskPermissions: DeskPermissions?
    private let legacyGranted: [String]
    private let legacyEnabled: [String]
    private let legacyDefaults: [String]

    public var grantedCapabilities: [String] { union(legacyGranted, deskPermissions?.granted) }
    public var enabledCapabilities: [String] { union(legacyEnabled, deskPermissions?.enabled) }
    public let reconnectRequired: Bool
    public let revocationPending: Bool?
    public var isDefaultFor: [String] { union(legacyDefaults, deskPermissions?.isDefaultFor) }
    public var preferredCalendarId: String? = nil
    public var tenantId: String? = nil
    public var accountKind: String? = nil

    public var id: String { providerAccountId }
    public var label: String { email ?? providerAccountUsername }
    public var missingCapabilities: [String] {
        let granted = Set(grantedCapabilities)
        return union(enabledCapabilities.filter { !granted.contains($0) }, deskPermissions?.missing)
    }
    public func canDefault(for service: String) -> Bool {
        guard !reconnectRequired, revocationPending != true else { return false }
        let usable = Set(enabledCapabilities).intersection(grantedCapabilities)
        guard ["outlook", "onedrive", "calendar", "contacts"].contains(service) else { return false }
        return usable.intersection(MicrosoftIntegrationCapability.allowed)
            .contains { $0.hasPrefix(service + ".") }
    }

    public init(
        provider: String,
        providerAccountId: String,
        providerAccountUsername: String,
        email: String?,
        displayName: String?,
        grantedCapabilities: [String],
        enabledCapabilities: [String],
        reconnectRequired: Bool,
        revocationPending: Bool?,
        isDefaultFor: [String],
        preferredCalendarId: String? = nil,
        tenantId: String? = nil,
        accountKind: String? = nil
    ) {
        self.provider = provider
        self.providerAccountId = providerAccountId
        self.providerAccountUsername = providerAccountUsername
        self.email = email
        self.displayName = displayName
        deskPermissions = nil
        legacyGranted = grantedCapabilities
        legacyEnabled = enabledCapabilities
        self.reconnectRequired = reconnectRequired
        self.revocationPending = revocationPending
        legacyDefaults = isDefaultFor
        self.preferredCalendarId = preferredCalendarId
        self.tenantId = tenantId
        self.accountKind = accountKind
    }
}

public struct MicrosoftIntegrationAccountsResponse: Codable, Equatable, Sendable {
    public let accounts: [MicrosoftIntegrationAccount]
    private typealias CodingKeys = AccountListKeys
    private let serviceDefaults: [String: String]

    public var defaults: [String: String] {
        accountDefaults(serviceDefaults, contactIDs: accounts.filter { $0.isDefaultFor.contains("contacts") }.map(\.id))
    }

    public init(accounts: [MicrosoftIntegrationAccount], defaults: [String: String]) {
        self.accounts = accounts
        serviceDefaults = defaults
    }
}

public struct MicrosoftIntegrationStart: Codable, Sendable {
    public let txnId: String
    public let url: String

    public init(txnId: String, url: String) {
        self.txnId = txnId
        self.url = url
    }
}

public struct MicrosoftIntegrationTransaction: Codable, Equatable, Sendable {
    public let txnId: String
    public let provider: String
    public let status: String
    public let providerAccountId: String?
    public let error: String?

    public init(txnId: String, provider: String, status: String, providerAccountId: String?, error: String?) {
        self.txnId = txnId
        self.provider = provider
        self.status = status
        self.providerAccountId = providerAccountId
        self.error = error
    }
}

public struct IntegrationCalendar: Codable, Equatable, Identifiable, Sendable {
    public let id: String
    public let name: String
    public let timeZone: String?
    public let primary: Bool
    public let canWrite: Bool
    public var label: String {
        "\(name) · \(timeZone ?? "Time zone unavailable") · \(canWrite ? "Can edit" : "Read only")\(primary ? " · Primary" : "")"
    }

    public init(id: String, name: String, timeZone: String?, primary: Bool, canWrite: Bool) {
        self.id = id
        self.name = name
        self.timeZone = timeZone
        self.primary = primary
        self.canWrite = canWrite
    }
}

public struct IntegrationCalendarsResponse: Codable, Sendable {
    public let calendars: [IntegrationCalendar]
    public let preferredCalendarId: String?
    public let nextPageToken: String?

    public init(calendars: [IntegrationCalendar], preferredCalendarId: String?, nextPageToken: String?) {
        self.calendars = calendars
        self.preferredCalendarId = preferredCalendarId
        self.nextPageToken = nextPageToken
    }
}
