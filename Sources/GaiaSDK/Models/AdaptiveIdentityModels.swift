import Foundation

public enum AdaptiveIdentityOwner: Hashable, Sendable {
    case builtIn
    case assistant(String)
}

public enum AdaptiveIdentityMode: String, Codable, CaseIterable, Sendable {
    case off, use, learn
}

public enum IdentityJournalKind: String, Codable, CaseIterable, Sendable {
    case experience, reflection, preference, lesson
}

public enum IdentityJournalAuthor: String, Codable, CaseIterable, Sendable {
    case identity, owner, shared
}

public struct AdaptiveIdentitySettings: Decodable, Sendable {
    public let mode: AdaptiveIdentityMode
    public let available: Bool
    public let learningAvailable: Bool
    public let conversationLearningEnabled: Bool?
    public let historyEnabled: Bool?
    public let reflectionConfigured: Bool?
    public let shadow: Bool?
    public let voiceRoutes: IdentityVoiceRoutes?
    public let worker: IdentityReflectionWorker?
    public let revision: Int

    /// The owner can always withdraw consent, including while a deployment is disabled.
    public func allows(_ mode: AdaptiveIdentityMode) -> Bool {
        switch mode {
        case .off: return true
        case .use: return available
        case .learn: return available && learningAvailable
        }
    }
}

public struct IdentityJournalEntry: Decodable, Identifiable, Sendable {
    public let id: String
    public let kind: IdentityJournalKind
    public let content: String
    public let projectId: String?
    public let conversationId: String
    public let messageId: String
    public let evidence: String
    public let occurredAt: String
    public let recordedAt: String
    public let revision: Int
    public let pinned: Bool
    public let retired: Bool
    public let author: String
    public let previousContent: String?
    public let causeEntryId: String?

    public var authorLabel: String {
        switch author {
        case "owner": return "You"
        case "shared": return "Shared lesson"
        default: return "Identity"
        }
    }

    public static func displayDate(_ raw: String) -> String {
        let detailed = Date.ISO8601FormatStyle(includingFractionalSeconds: true)
        return ((try? detailed.parse(raw)) ?? (try? Date.ISO8601FormatStyle().parse(raw)))?
            .formatted(date: .abbreviated, time: .shortened) ?? raw
    }
}

public struct IdentityReflectionWorker: Decodable, Sendable {
    public enum Status: String, Decodable, Sendable {
        case running, stale, unavailable
    }

    public let status: Status
    public let lastSeenAt: String?
    public let oldestPendingAgeMs: Int64?
}

public struct IdentityRemovalImpact: Decodable, Sendable {
    public struct Tendency: Decodable, Identifiable, Sendable {
        public let id: String
        public let content: String
    }

    public let affectedTendencies: [Tendency]?
    public let affectedTendenciesTruncated: Bool?
    public let entries: Int
    public let derivedEntries: Int
    public let sharedLessons: Int
}

public struct IdentityVoiceRoutes: Decodable, Sendable {
    public struct Capability: Decodable, Sendable {
        public let profile: Bool
        public let selfMemoryTools: Bool
        public let learnsFromFinalSpeech: Bool
    }

    public let managed: Capability
    public let gateway: Capability
    public let direct: Capability
}

public enum IdentityJournalStatus: String, Sendable, CaseIterable {
    case active, retired
}

public struct IdentityJournalDetail: Decodable, Sendable {
    public struct Related: Decodable, Sendable {
        public let relation: String
        public let entry: IdentityJournalEntry
    }

    public struct Action: Decodable, Sendable {
        public let functionName: String
        public let status: String
    }

    public let entry: IdentityJournalEntry
    public let related: [Related]
    public let actions: [Action]
}

public struct IdentityJournalPage: Decodable, Sendable {
    public let entries: [IdentityJournalEntry]
    public let nextCursor: String?
}
