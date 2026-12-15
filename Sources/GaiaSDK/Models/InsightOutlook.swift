import Foundation

/// A snapshot of the plan for the current goal. Only currently linked evidence can support it.
public struct InsightOutlook: Decodable, Sendable {
    public enum Status: String, Decodable, Sendable {
        case onTrack = "on_track"
        case atRisk = "at_risk"
        case behind, uncertain
    }

    public struct Milestone: Decodable, Sendable {
        public let label: String
        public let minutes: Int
        public let startAt: String?
        public let finishAt: String?
    }

    public let status: Status
    public let summary: String
    public let targetAt: String?
    public let startBy: String?
    public let milestones: [Milestone]
    public let facts: [String]
    public let risks: [String]
    public let next: String
    public let evidenceIds: [String]

    func validate(links: [InsightSituation.Link]) throws {
        let allowed = Set(links.filter(\.isLinked).map(\.itemId))
        guard !summary.isEmpty, milestones.count <= 10,
              milestones.allSatisfy({ !$0.label.isEmpty && InsightGoalDraft.effortRange.contains($0.minutes) }),
              evidenceIds.count == Set(evidenceIds).count,
              Set(evidenceIds).isSubset(of: allowed) else { throw NetworkError.invalidResponse }
    }
}

/// Counts in this inbox's recent feedback window. These do not measure overall accuracy.
public struct InsightEvaluation: Decodable, Sendable {
    public let days: Int
    public let helpful: Int
    public let inaccurate: Int
    public let mistimed: Int
    public let missed: Int
    public let dismissed: Int
    public let previousHelpful: Int
    public let previousRated: Int
    public let rated: Int
    public let summary: String
    public let advice: String

    func validate() throws {
        guard days > 0, helpful <= rated, previousHelpful <= previousRated,
              [helpful, inaccurate, mistimed, missed, dismissed, previousHelpful].allSatisfy({ $0 >= 0 })
        else { throw NetworkError.invalidResponse }
    }
}

public enum InsightBriefingLength: String, Codable, Sendable {
    case brief, detailed
}
