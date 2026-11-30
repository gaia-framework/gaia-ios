import Foundation

public struct GoogleIntegrationCapability: Codable, Equatable, Identifiable, Sendable {
    public let id: String
    public let name: String
    public let description: String
    public static let allowed: Set<String> = [
        "gmail.read", "gmail.send", "drive.read", "calendar.read", "calendar.write",
    ]

    public init(id: String, name: String, description: String) {
        self.id = id
        self.name = name
        self.description = description
    }
}

public struct GoogleIntegrationAccount: Codable, Equatable, Identifiable, Sendable {
    public let provider: String
    public let providerAccountId: String
    public let providerAccountUsername: String
    public let email: String?
    public let displayName: String?
    public let grantedCapabilities: [String]
    public let enabledCapabilities: [String]
    public let reconnectRequired: Bool
    public let revocationPending: Bool?
    public let isDefaultFor: [String]
    public var preferredCalendarId: String? = nil
    public var tenantId: String? = nil
    public var accountKind: String? = nil

    public var id: String { providerAccountId }
    public var label: String { email ?? providerAccountUsername }
    public var missingCapabilities: [String] { enabledCapabilities.filter { !grantedCapabilities.contains($0) } }
    public func canDefault(for service: String) -> Bool {
        guard !reconnectRequired, revocationPending != true else { return false }
        let usable = Set(enabledCapabilities).intersection(grantedCapabilities)
        return service == "gmail"
            ? !usable.intersection(["gmail.read", "gmail.send"]).isEmpty
            : service == "drive" && usable.contains("drive.read")
                || service == "calendar" && !usable.intersection(["calendar.read", "calendar.write"]).isEmpty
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
        self.grantedCapabilities = grantedCapabilities
        self.enabledCapabilities = enabledCapabilities
        self.reconnectRequired = reconnectRequired
        self.revocationPending = revocationPending
        self.isDefaultFor = isDefaultFor
        self.preferredCalendarId = preferredCalendarId
        self.tenantId = tenantId
        self.accountKind = accountKind
    }
}

public struct GoogleIntegrationAccountsResponse: Codable, Equatable, Sendable {
    public let accounts: [GoogleIntegrationAccount]
    public let defaults: [String: String]

    public init(accounts: [GoogleIntegrationAccount], defaults: [String: String]) {
        self.accounts = accounts
        self.defaults = defaults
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
        "outlook.read", "outlook.send", "onedrive.read", "calendar.read", "calendar.write",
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
    public let grantedCapabilities: [String]
    public let enabledCapabilities: [String]
    public let reconnectRequired: Bool
    public let revocationPending: Bool?
    public let isDefaultFor: [String]
    public var preferredCalendarId: String? = nil
    public var tenantId: String? = nil
    public var accountKind: String? = nil

    public var id: String { providerAccountId }
    public var label: String { email ?? providerAccountUsername }
    public var missingCapabilities: [String] { enabledCapabilities.filter { !grantedCapabilities.contains($0) } }
    public func canDefault(for service: String) -> Bool {
        guard !reconnectRequired, revocationPending != true else { return false }
        let usable = Set(enabledCapabilities).intersection(grantedCapabilities)
        return service == "outlook"
            ? !usable.intersection(["outlook.read", "outlook.send"]).isEmpty
            : service == "onedrive" && usable.contains("onedrive.read")
                || service == "calendar" && !usable.intersection(["calendar.read", "calendar.write"]).isEmpty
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
        self.grantedCapabilities = grantedCapabilities
        self.enabledCapabilities = enabledCapabilities
        self.reconnectRequired = reconnectRequired
        self.revocationPending = revocationPending
        self.isDefaultFor = isDefaultFor
        self.preferredCalendarId = preferredCalendarId
        self.tenantId = tenantId
        self.accountKind = accountKind
    }
}

public struct MicrosoftIntegrationAccountsResponse: Codable, Equatable, Sendable {
    public let accounts: [MicrosoftIntegrationAccount]
    public let defaults: [String: String]

    public init(accounts: [MicrosoftIntegrationAccount], defaults: [String: String]) {
        self.accounts = accounts
        self.defaults = defaults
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
