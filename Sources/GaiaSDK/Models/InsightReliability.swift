import Foundation

/// Optional, owner-controlled rules. A missing object means this deployment has no such controls.
public struct InsightReliability: Codable, Equatable, Sendable {
    public var priorities: [String] = []
    public var reserve = 0
    public var bypassCooldown = false
    public var allowBusy = false
    public var criticalQuiet = false
    public var criticalCategories: [String] = []
    public var criticalSources: [String] = []
    public var alertProjects: [String] = []
    public var autoReminders = false
    public var leadMinutes = 15
    public var retryMinutes = 0
    public var retryLimit = 0
    public var planning = false
    public var effortMinutes = 30
    public var travelMinutes = 0
    public var discoverDependencies = false
    public var learnOutcomes = false
    /// A missing key means the deployment does not advertise this control.
    public var learnBehavior: Bool?
    public var predictiveAlerts: Bool?

    public init() {}

    public var trimmedPriorities: [String] {
        priorities.map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }.filter { !$0.isEmpty }
    }

    public var validPriorities: Bool {
        let values = trimmedPriorities
        return values.count <= 10 && Set(values.map { $0.lowercased() }).count == values.count &&
            values.allSatisfy {
                $0.utf16.count <= 140 && $0.unicodeScalars.allSatisfy { $0.properties.generalCategory != .control }
            }
    }

    var validLimits: Bool {
        validPriorities && (0...10).contains(reserve) && (0...1440).contains(leadMinutes) &&
            (0...3).contains(retryLimit) && ((retryLimit == 0 && retryMinutes == 0) || (5...120).contains(retryMinutes)) &&
            (1...480).contains(effortMinutes) && (0...240).contains(travelMinutes)
    }
}

public extension InsightPreferences {
    var hasReminderAccess: Bool {
        sources.contains("learned") && sources.contains("activity") && categories.contains("commitment")
    }

    var hasDependencyAccess: Bool {
        investigate && sources.contains(where: { $0.hasPrefix("github:") }) && categories.contains("dependency")
    }

    /// Remove permissions that no longer have a matching grant. This never selects a new source or channel.
    mutating func reconcileReliability() {
        guard var rules = reliability else { return }
        rules.priorities = rules.trimmedPriorities
        rules.criticalCategories.removeAll { !categories.contains($0) }
        rules.criticalSources.removeAll { $0.hasPrefix("assistant:") || $0.hasPrefix("project:") || !sources.contains($0) }
        rules.alertProjects.removeAll { !sources.contains("project:" + $0) }
        rules.reserve = min(rules.reserve, max(0, dailyLimit))
        if !personalize {
            rules.learnOutcomes = false
            if rules.learnBehavior != nil { rules.learnBehavior = false }
        }
        if !rules.planning && rules.predictiveAlerts != nil { rules.predictiveAlerts = false }
        if !hasDependencyAccess { rules.discoverDependencies = false }
        if !hasReminderAccess { rules.autoReminders = false }
        reliability = rules
    }
}

public struct InsightDelivery: Decodable, Sendable {
    public let stage: String
    public let attempts: Int
    public let acknowledged: Bool
    public let protected: Bool
    public let canProtect: Bool
    public let events: [Event]
    public let outcome: String?
    public let notificationId: String?

    public struct Event: Decodable, Sendable {
        public let stage: String
        public let at: String
        public let detail: String
    }
}

/// Owner actions only. Device receipt is a separate, notification-bound operation.
public enum InsightResponseAction: String, Sendable {
    case acknowledge, protect, unprotect, useful, accurate, incorrect, missed
    case badTiming = "bad_timing"
    case preferPush = "prefer_push"
    case preferVoice = "prefer_voice"
    case alreadyDone = "already_done"
    case clearOutcome = "clear_outcome"

    public var isOutcome: Bool {
        switch self {
        case .acknowledge, .protect, .unprotect: false
        default: true
        }
    }
}
