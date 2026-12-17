import Foundation

/// Ongoing context for a goal in an authorized inbox. The server rechecks
/// access to linked updates on every refresh, including past activity.
public struct InsightSituation: Decodable, Identifiable, Sendable {
    public let id: String
    public let title: String
    public let summary: String
    public let updatedAt: String
    public let plan: String?
    public let investigation: String?
    public let outlook: InsightOutlook?
    public let links: [Link]
    public let history: [Event]

    public struct Event: Decodable, Sendable {
        public let at: String
        public let detail: String
    }

    public struct Link: Decodable, Identifiable, Sendable {
        public var id: String { itemId }
        public let itemId: String
        public let title: String
        public let reason: String
        public let relationship: Relationship
        public let itemRevision: Int?
        public let relation: String?
        public let needsReview: Bool?

        public var canRelate: Bool { relationship != .excluded && itemRevision != nil }

        public var isLinked: Bool { relationship == .verified || relationship == .confirmed }

        public func allows(_ decision: Decision) -> Bool {
            switch decision {
            case .confirm: needsReview != true && (relationship == .suggested || relationship == .available)
            case .exclude: isLinked || relationship == .suggested
            case .restore: relationship == .excluded
            }
        }
    }

    public enum Relationship: String, Decodable, Sendable {
        case verified, confirmed, suggested, excluded, available
    }

    /// How a single update contributes to this goal, independent of its confirmation status.
    public enum Relation: String, CaseIterable, Sendable {
        case relatesTo, dependsOn, blocks, supports, verifies, supersedes, fulfills
    }

    public enum Decision: String, Sendable {
        case confirm, exclude, restore
    }

    static func validate(_ situations: [Self], goals: [InsightGoal]) throws {
        let ids = Set(situations.map(\.id))
        guard ids.count == situations.count, ids.isSubset(of: Set(goals.map(\.id))) else {
            throw NetworkError.invalidResponse
        }
        for situation in situations {
            try situation.outlook?.validate(links: situation.links)
            guard !situation.title.isEmpty, !situation.updatedAt.isEmpty,
                  Set(situation.links.map(\.id)).count == situation.links.count,
                  situation.links.allSatisfy({ !$0.id.isEmpty && !$0.title.isEmpty }) else {
                throw NetworkError.invalidResponse
            }
        }
    }
}
