import Foundation

public extension InsightGoal {
    /// A goal may still be marked active immediately after its last milestone is checked off.
    var isPlannable: Bool {
        state == .active && steps.contains { !$0.done }
    }

    /// Clearing external prerequisites must leave some work to schedule.
    var canCompareDependencyTiming: Bool {
        state == .active && steps.contains { !$0.done && $0.automatic } &&
            steps.contains { !$0.done && !$0.automatic }
    }
}

/// One uninterrupted interval. A nil constraint lets GAIA use the current schedule.
public enum InsightAvailability: Equatable, Sendable {
    case minutes(Int)
    case until(Date)

    /// A rolling 24 hours of elapsed time, including daylight-saving transitions.
    public static func endTimes(from now: Date) -> ClosedRange<Date> {
        // The server requires a strictly future end, and ISO8601Format drops fractions.
        let first = Date(timeIntervalSince1970: now.timeIntervalSince1970.rounded(.down) + 1)
        return first...now.addingTimeInterval(24 * 60 * 60)
    }
}

public struct InsightNextAction: Decodable, Sendable {
    public enum Status: String, Decodable, Sendable { case recommended, noFit = "no_fit", uncertain }
    public struct Recommendation: Decodable, Sendable {
        public enum EstimateSource: String, Decodable, Sendable { case owner, history, `default` }
        public let goalId: String?
        public let itemId: String?
        public let title: String
        public let step: String?
        public let estimatedMinutes: Int
        public let estimateSource: EstimateSource
        public let reason: String
    }

    public let revision: Int
    public let asOf: String
    public let availableMinutes: Int
    public let status: Status
    public let recommendation: Recommendation?
    public let limitations: [String]
}

/// Only the named hypothetical is encoded. No saved goal or approval is submitted.
public enum InsightScenario: Equatable, Sendable, Encodable {
    case delayStart(Date)
    case target(Date)
    case busy(start: Date, end: Date)
    case effort(step: Int, minutes: Int)
    case dependency(availableAt: Date)
    case prioritize(beforeGoalId: String)

    /// Match the server’s rolling six-week horizon. Apply the same whole-second
    /// precision used by ISO8601Format when comparing an interval’s endpoints.
    public static func dates(from now: Date) -> ClosedRange<Date> {
        let first = Date(timeIntervalSince1970: now.timeIntervalSince1970.rounded(.up))
        return first...now.addingTimeInterval(42 * 86_400)
    }

    public func timingIsValid(at now: Date) -> Bool {
        let dates = Self.dates(from: now)
        switch self {
        case .delayStart(let date), .target(let date), .dependency(let date):
            return dates.contains(date)
        case .busy(let start, let end):
            return dates.contains(start) && dates.contains(end) &&
                end.timeIntervalSince1970.rounded(.down) > start.timeIntervalSince1970.rounded(.down)
        case .effort, .prioritize:
            return true
        }
    }

    private enum Key: String, CodingKey { case type, startAt, endAt, targetAt, availableAt, step, minutes, beforeGoalId }

    public func encode(to encoder: Encoder) throws {
        var values = encoder.container(keyedBy: Key.self)
        switch self {
        case .delayStart(let time):
            try values.encode("delay_start", forKey: .type)
            try values.encode(time.ISO8601Format(), forKey: .startAt)
        case .target(let time):
            try values.encode("target", forKey: .type)
            try values.encode(time.ISO8601Format(), forKey: .targetAt)
        case .busy(let start, let end):
            guard end > start else { throw NetworkError.invalidResponse }
            try values.encode("busy", forKey: .type)
            try values.encode(start.ISO8601Format(), forKey: .startAt)
            try values.encode(end.ISO8601Format(), forKey: .endAt)
        case .effort(let step, let minutes):
            guard (1...10).contains(step), (1...1440).contains(minutes) else { throw NetworkError.invalidResponse }
            try values.encode("effort", forKey: .type)
            try values.encode(step, forKey: .step)
            try values.encode(minutes, forKey: .minutes)
        case .dependency(let time):
            try values.encode("dependency", forKey: .type)
            try values.encode(time.ISO8601Format(), forKey: .availableAt)
        case .prioritize(let id):
            try values.encode("prioritize", forKey: .type)
            try values.encode(id, forKey: .beforeGoalId)
        }
    }
}

public struct InsightComparison: Decodable, Sendable {
    public struct Effect: Decodable, Sendable {
        public let goalId: String
        public let title: String
        public let before: String
        public let after: String
    }
    public let revision: Int
    public let asOf: String
    public let assumption: String
    public let current: InsightOutlook?
    public let proposed: InsightOutlook?
    public let affected: [Effect]
    public let limitations: [String]
}

public extension InsightsClient {
    func nextAction(on page: InsightContinuity, availability: InsightAvailability? = nil,
                    goalId: String? = nil) async throws -> InsightNextAction {
        struct Request: Encodable {
            let projectId: String?
            let assistantId: String?
            let revision: Int
            let goalId: String?
            var availableMinutes: Int?
            var availableUntil: String?
        }
        guard page.contextualPlanning == true,
              goalId.map({ id in page.goals.contains { $0.id == id && $0.isPlannable } }) != false
        else { throw NetworkError.invalidResponse }
        var body = Request(projectId: page.scope.projectId, assistantId: page.scope.assistantId,
                           revision: page.revision, goalId: goalId)
        switch availability {
        case .minutes(let count):
            guard (1...1440).contains(count) else { throw NetworkError.invalidResponse }
            body.availableMinutes = count
        case .until(let time):
            guard InsightAvailability.endTimes(from: Date()).contains(time) else {
                throw NetworkError.invalidResponse
            }
            body.availableUntil = time.ISO8601Format()
        case nil: break
        }
        let result: InsightNextAction = try await ownerRequest(.recommendNextAction, payload: body)
        try Task.checkCancellation()
        guard result.revision == page.revision, let evaluated = InsightGoalDraft.date(result.asOf),
              (0...(body.availableMinutes ?? 1440)).contains(result.availableMinutes),
              (result.status == .recommended) == (result.recommendation != nil) else { throw NetworkError.invalidResponse }
        if let until = body.availableUntil.flatMap(InsightGoalDraft.date),
           evaluated.addingTimeInterval(Double(result.availableMinutes) * 60) > until {
            throw NetworkError.invalidResponse
        }
        if let action = result.recommendation {
            guard !action.title.isEmpty, !action.reason.isEmpty, (1...1440).contains(action.estimatedMinutes),
                  action.estimatedMinutes <= result.availableMinutes, goalId == nil || action.goalId == goalId,
                  action.goalId.map({ id in page.goals.contains { $0.id == id && $0.isPlannable } }) != false
            else { throw NetworkError.invalidResponse }
        }
        return result
    }

    func compare(_ scenario: InsightScenario, goalId: String, on page: InsightContinuity) async throws -> InsightComparison {
        struct Request: Encodable {
            let projectId: String?
            let assistantId: String?
            let revision: Int
            let goalId: String
            let scenario: InsightScenario
        }
        guard page.contextualPlanning == true,
              let goal = page.goals.first(where: { $0.id == goalId && $0.isPlannable })
        else { throw NetworkError.invalidResponse }
        guard scenario.timingIsValid(at: Date()) else { throw NetworkError.invalidResponse }
        if case .effort(let number, let minutes) = scenario {
            guard number > 0, number <= goal.steps.count, !goal.steps[number - 1].done,
                  (1...1440).contains(minutes) else { throw NetworkError.invalidResponse }
        }
        let candidates = Set(page.goals.filter { $0.isPlannable && $0.id != goalId }.map(\.id))
        if case .dependency = scenario, !goal.canCompareDependencyTiming { throw NetworkError.invalidResponse }
        if case .prioritize(let id) = scenario, !candidates.contains(id) { throw NetworkError.invalidResponse }
        let body = Request(projectId: page.scope.projectId, assistantId: page.scope.assistantId,
                           revision: page.revision, goalId: goalId, scenario: scenario)
        let result: InsightComparison = try await ownerRequest(.comparePlanningScenario, payload: body)
        try Task.checkCancellation()
        guard result.revision == page.revision, InsightGoalDraft.date(result.asOf) != nil,
              !result.assumption.isEmpty, Set(result.affected.map(\.goalId)).count == result.affected.count,
              result.affected.allSatisfy({ candidates.contains($0.goalId) })
        else { throw NetworkError.invalidResponse }
        let links = page.situations.first { $0.id == goalId }?.links ?? []
        try result.current?.validate(links: links)
        try result.proposed?.validate(links: links)
        return result
    }
}
