import Foundation

public struct InsightsStatus: Decodable, Sendable {
    public let available: Bool
    public let shadow: Bool
    /// The operator setting alone. The effective shadow setting also includes the owner's preview.
    public let serverShadow: Bool?
    public let notificationCeiling: Int?
    public let timedReminders: Bool?
    public let running: Bool
    public let oldestDueSeconds: Double?
    public let modelEnabled: Bool
    public let actionsEnabled: Bool
    /// Older deployments omit these independent operator switches.
    public let voiceEnabled: Bool?
    public let notificationsEnabled: Bool?
    /// Catch-up and quiet explanations require an explicit capability.
    public let reviewEnabled: Bool?
    public let continuityEnabled: Bool?
    public let reliabilityEnabled: Bool?
    public let automaticRemindersEnabled: Bool?
    /// Absent on deployments without owner-level model budgets.
    public let modelRequestCeiling: Int?
    public let serverTime: String

    public var allowsVoice: Bool { available && !shadow && voiceEnabled != false }
    public var allowsNotifications: Bool { available && !shadow && notificationsEnabled != false }
    public var supportsAutomaticReminders: Bool {
        available && actionsEnabled && reliabilityEnabled == true && automaticRemindersEnabled != false
    }
    public var alertLimit: Int { min(max(notificationCeiling ?? 100, 0), 100) }
}

/// A single review page bound to the exact destination used to request it.
public struct InsightCatchUp: Sendable {
    public let scope: InsightScope
    public let items: [Insight]
    public let lastVisitAt: String?
    public let asOf: String
    public let checkpoint: String?
    public let remaining: Int
}

/// A simulation can change only delivery choices. Omitted values keep the current setting.
public struct InsightDeliveryPreview: Encodable, Equatable, Sendable {
    public enum Level: String, Codable, Sendable { case minimal, balanced, proactive, custom }
    public var quietStart: String?
    public var quietEnd: String?
    public var dailyLimit: Int?
    public var level: Level?
    public var toast: Bool?
    public var push: Bool?
    public var voice: Bool?

    public init(quietStart: String? = nil, quietEnd: String? = nil, dailyLimit: Int? = nil,
                level: Level? = nil, toast: Bool? = nil, push: Bool? = nil, voice: Bool? = nil) {
        self.quietStart = quietStart
        self.quietEnd = quietEnd
        self.dailyLimit = dailyLimit
        self.level = level
        self.toast = toast
        self.push = push
        self.voice = voice
    }
}

public struct InsightQuietReport: Decodable, Sendable {
    public struct Reason: Decodable, Sendable {
        public let code: String
        public let label: String
        /// Zero describes a global policy, independent of the number of items.
        public let count: Int
    }
    public struct Simulation: Decodable, Sendable {
        public let eligible: Int
        public let reasons: [Reason]
    }
    public let asOf: String
    public let reasons: [Reason]
    public let eligible: Int
    public let preview: Simulation?
}

// Missing means unsupported while a present null means supported and switched off.
@propertyWrapper public struct InsightFocus: Codable, Equatable, Sendable {
    public var wrappedValue: String?
    fileprivate let supported: Bool

    public init(wrappedValue: String? = nil, supported: Bool = true) {
        self.wrappedValue = wrappedValue
        self.supported = supported
    }
}

private extension KeyedDecodingContainer {
    func decode(_: InsightFocus.Type, forKey key: Key) throws -> InsightFocus {
        .init(wrappedValue: try decodeIfPresent(String.self, forKey: key), supported: contains(key))
    }
}

private extension KeyedEncodingContainer {
    mutating func encode(_ field: InsightFocus, forKey key: Key) throws {
        if field.supported { try encode(field.wrappedValue, forKey: key) }
    }
}

/// Edit a copy of the current preferences. The service checks revision on every change.
public struct InsightPreferences: Codable, Equatable, Sendable {
    public let revision: Int
    public var enabled: Bool
    public var paused: Bool
    public var shadow: Bool?
    public var respectAvailability: Bool?
    public var reflectOnFeedback: Bool?
    public var reliability: InsightReliability?
    @InsightFocus public var focusUntil: String?
    public var supportsFocus: Bool { _focusUntil.supported }
    public var level: String
    public var categories: [String]
    public var sources: [String]
    /// Inline, owner-authorized questions in the current chat or call. Nil on older servers.
    public var clarifyDates: Bool?
    public var timeZone: String
    public var quietStart: String
    public var quietEnd: String
    public var dailyLimit: Int
    public var dailyModelLimit: Int?
    public var briefingTime: String?
    public var voice: Bool
    public var personalize: Bool
    public var model: Bool
    public var investigate: Bool
    public var semantic: Bool?
    public var toast: Bool
    public var push: Bool

    public func effectiveAlertLimit(on status: InsightsStatus) -> Int {
        min(max(dailyLimit, 0), status.alertLimit)
    }

    public func effectiveModelLimit(on status: InsightsStatus) -> Int? {
        guard let ceiling = status.modelRequestCeiling, (0...1000).contains(ceiling) else { return nil }
        return min(max(dailyModelLimit ?? ceiling, 0), ceiling)
    }
}

public struct InsightDiagnostics: Decodable, Sendable {
    public let lastSweepAt: String?
    public let pending: Int
    public let staleLease: Bool
    public let modelRequests: Int
    public let interruptions: Int
    public let sources: [Source]

    public struct Source: Decodable, Identifiable, Sendable {
        public var id: String { source }
        public let source: String
        public let status: String
        public let checkedAt: String
        public let retryAt: String?
    }
}

/// The scope and settings revision are retained from the original preview request.
public struct InsightHistoryPreview: Identifiable, Sendable {
    public let id: String
    public let revision: Int
    public let scope: InsightScope
    public let expiresAt: String
    public let items: [Item]

    public struct Item: Decodable, Identifiable, Sendable {
        public let id: String
        public let title: String
        public let summary: String
        public let source: String
        public let observedAt: String
    }
}

public struct InsightSource: Decodable, Identifiable, Sendable {
    public let id: String
    public let label: String
    public let kind: String
    public let description: String
}

public struct InsightScope: Codable, Hashable, Sendable {
    public let projectId: String?
    public let assistantId: String?

    public init(projectId: String? = nil, assistantId: String? = nil) {
        self.projectId = projectId
        self.assistantId = assistantId
    }

    public static let personal = Self()

    public func contains(_ item: Insight) -> Bool {
        item.projectId == projectId && item.assistantId == assistantId
    }
}

public struct InsightPage: Decodable, Sendable {
    public let items: [Insight]
    public let nextCursor: String?
}

public struct InsightEvidence: Decodable, Sendable {
    public let label: String
    public let excerpt: String
    public let observedAt: String
    public let source: String
    public let conversationId: String?
    public let messageId: String?
    public let url: String?
}

/// Classification, kind, state and action names remain open for newer servers.
public struct Insight: Decodable, Identifiable, Sendable {
    public let id: String
    public let revision: Int
    public let kind: String
    public let title: String
    public let summary: String
    public let why: String
    public let classification: String
    public let state: String
    public let urgent: Bool
    public let priority: String?
    public let planningNote: String?
    public let delivery: InsightDelivery?
    public let read: Bool
    public let createdAt: String
    public let verifiedAt: String
    public let expiresAt: String
    public let snoozedUntil: String?
    /// Present only when an exact deadline has been confirmed. Card expiry is not a deadline.
    public let confirmedDueAt: String?
    public let investigation: String?
    public let projectId: String?
    public let assistantId: String?
    public let evidence: [InsightEvidence]
    public let actions: [String]
    public let activity: [InsightActivity]?
    /// Metadata only. Historical evidence is never restored from a previous revision.
    public let revisions: [InsightRevision]?
}

public struct InsightRevision: Decodable, Sendable {
    public let revision: Int
    public let at: String
    public let reason: String
}

public struct InsightActivity: Decodable, Sendable {
    public let action: String
    public let status: String
    public let at: String
    public let conversationId: String?
    public let runId: String?
}

public enum InsightFeedback: String, Sendable {
    case read, snooze, dismiss, resolve, inaccurate, fewer, undo, mute
    case wrongTiming = "wrong_timing"
}

public enum InsightReminderTiming: String, CaseIterable, Codable, Sendable {
    case deadline
    case before15Minutes = "before_15m"
    case beforeOneHour = "before_1h"
    case morning
    case inOneHour = "in_1h"
    case custom

    public var requiresDeadline: Bool { self != .inOneHour && self != .custom }

    /// Preview eligibility uses the server clock and the owner's saved time zone.
    public func reminderDate(now: Date, due: Date?, timeZone: TimeZone, custom: Date? = nil) -> Date? {
        let date: Date
        switch self {
        case .inOneHour: date = now.addingTimeInterval(3600)
        case .custom:
            guard let custom else { return nil }
            date = custom
        case .deadline, .before15Minutes, .beforeOneHour, .morning:
            guard let due else { return nil }
            if self == .morning {
                var calendar = Calendar(identifier: .gregorian)
                calendar.timeZone = timeZone
                guard let morning = calendar.date(bySettingHour: 9, minute: 0, second: 0, of: due,
                                                  matchingPolicy: .strict),
                      calendar.isDate(morning, inSameDayAs: due) else { return nil }
                date = morning
            } else {
                let offset: TimeInterval = if self == .beforeOneHour {
                    -3600
                } else if self == .before15Minutes { -900 } else { 0 }
                date = due.addingTimeInterval(offset)
            }
        }
        guard date > now, date <= now.addingTimeInterval(365 * 86400), date <= (due ?? .distantFuture) else { return nil }
        return date
    }
}

public struct InsightActionPreview: Decodable, Identifiable, Sendable {
    public let id: String
    public let title: String
    public let description: String
    public let expiresAt: String
    public let requiresApproval: Bool
}

public struct InsightActionReceipt: Decodable, Sendable {
    public let status: String
    public let summary: String
    public let conversationId: String?
    public let runId: String?
}
