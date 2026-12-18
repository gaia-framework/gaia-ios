import Foundation

/// The revision and destination are bound to the server snapshot used for the next edit.
public struct InsightContinuity: Sendable {
    public let scope: InsightScope
    public let revision: Int
    public let contextualPlanning: Bool?
    public let rememberFeedback: Bool
    public let smartCatchUp: Bool
    public let backgroundInvestigations: Bool
    public let reviewBehavior: Bool
    public let goals: [InsightGoal]
    public let signals: [Signal]
    public let groups: [Group]
    public let reflections: [String]
    public let suggestions: [Suggestion]
    public let situations: [InsightSituation]
    public let investigationLimit: Int?
    public let spokenBriefings: Bool?
    public let briefingLength: InsightBriefingLength?
    public let evaluation: InsightEvaluation?
    public let workSchedule: [InsightWorkday]?
    public let timeZone: String?

    /// The planning fields arrived with the opt-in spoken briefing capability.
    public var supportsGoalPlanning: Bool { spokenBriefings != nil }

    public static let investigationLimits = 0...12

    public struct Suggestion: Decodable, Sendable, Identifiable {
        public let id: String
        public let text: String
        public let undo: Bool?
        public let effect: String?
        public let question: Bool?
        public let evidence: String?

        /// Channel advice opens settings. Only the user can grant delivery access.
        public var canAccept: Bool { effect == nil || effect == "briefing" }
    }

    public func availableChecks(excluding goalID: String?) -> Int {
        let used = goals.filter { $0.state == .active && $0.id != goalID }
            .flatMap(\.steps).filter(\.automatic).count
        return max(0, 12 - used)
    }

    public struct Signal: Decodable, Sendable, Identifiable {
        public let id: String
        public let kind: String
        public let reason: String
        public let expiresAt: String
    }

    public struct Group: Decodable, Sendable {
        public let title: String
        public let summary: String
        public let itemIds: [String]
        public let urgent: Bool
    }

    struct Response: Decodable {
        let revision: Int
        let contextualPlanning: Bool?
        let rememberFeedback: Bool
        let smartCatchUp: Bool
        let backgroundInvestigations: Bool
        let reviewBehavior: Bool
        let goals: [InsightGoal]
        let signals: [Signal]
        let groups: [Group]
        let reflections: [String]
        let suggestions: [Suggestion]?
        let situations: [InsightSituation]?
        let investigationLimit: Int?
        let spokenBriefings: Bool?
        let briefingLength: InsightBriefingLength?
        let evaluation: InsightEvaluation?
        let workSchedule: [InsightWorkday]?
        let timeZone: String?

        func bound(to scope: InsightScope) throws -> InsightContinuity {
            let suggestions = self.suggestions ?? []
            let situations = self.situations ?? []
            try InsightSituation.validate(situations, goals: goals)
            try evaluation?.validate()
            if let workSchedule, InsightWorkday.problem(in: workSchedule) != nil { throw NetworkError.invalidResponse }
            for goal in goals {
                if let target = goal.targetAt, InsightGoalDraft.date(target) == nil { throw NetworkError.invalidResponse }
                for step in goal.steps {
                    if let minutes = step.minutes, !InsightGoalDraft.effortRange.contains(minutes) {
                        throw NetworkError.invalidResponse
                    }
                }
            }
            if let investigationLimit, !InsightContinuity.investigationLimits.contains(investigationLimit) {
                throw NetworkError.invalidResponse
            }
            guard revision >= 0, goals.count <= 12, Set(goals.map(\.id)).count == goals.count,
                  Set(suggestions.map(\.id)).count == suggestions.count,
                  suggestions.allSatisfy({ !$0.id.isEmpty && !$0.text.isEmpty }),
                  Set(signals.map(\.id)).count == signals.count,
                  goals.allSatisfy({ !$0.id.isEmpty && (1...10).contains($0.steps.count) }),
                  signals.allSatisfy({ !$0.id.isEmpty }) else { throw NetworkError.invalidResponse }
            return InsightContinuity(scope: scope, revision: revision, contextualPlanning: contextualPlanning,
                                     rememberFeedback: rememberFeedback,
                                     smartCatchUp: smartCatchUp, backgroundInvestigations: backgroundInvestigations,
                                     reviewBehavior: reviewBehavior, goals: goals, signals: signals,
                                     groups: groups, reflections: reflections, suggestions: suggestions,
                                     situations: situations, investigationLimit: investigationLimit,
                                     spokenBriefings: spokenBriefings, briefingLength: briefingLength,
                                     evaluation: evaluation, workSchedule: workSchedule?.sorted { $0.day < $1.day },
                                     timeZone: timeZone)
        }
    }
}

public struct InsightGoal: Decodable, Identifiable, Sendable {
    public enum State: String, Codable, Sendable, CaseIterable {
        case active, paused, completed
    }
    public let id: String
    public let title: String
    public let state: State
    public let targetAt: String?
    public let steps: [Step]
    public let matches: [String]

    public struct Step: Decodable, Sendable {
        public let label: String
        public let done: Bool
        public let detail: String
        public let minutes: Int?
        public var automatic: Bool { InsightGoalDraft.Step.isTracked(label) }
    }
}

public struct InsightGoalDraft: Sendable, Equatable {
    public let id: String?
    public var title: String
    public var state: InsightGoal.State
    public var targetAt: Date?
    public var steps: [Step]

    public static let effortRange = 1...4800

    // The value-type ISO formatter can truncate a millisecond on each edit.
    // Preserve the server’s millisecond precision when toggling a milestone.
    private static var timestamp: ISO8601DateFormatter {
        let formatter = ISO8601DateFormatter()
        formatter.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        return formatter
    }

    static func date(_ value: String) -> Date? {
        timestamp.date(from: value) ?? (try? Date(value, strategy: .iso8601))
    }

    var encodedTarget: JSONValue {
        targetAt.map { .string(Self.timestamp.string(from: $0)) } ?? .null
    }

    public init(goal: InsightGoal? = nil) {
        id = goal?.id
        title = goal?.title ?? ""
        state = goal?.state ?? .active
        targetAt = goal?.targetAt.flatMap(Self.date)
        steps = goal?.steps.map { Step(label: $0.label, done: $0.done, minutes: $0.minutes) } ?? [Step()]
    }

    public var validTitle: Bool {
        let value = title.trimmingCharacters(in: .whitespacesAndNewlines)
        return (1...100).contains(value.utf16.count) && Self.singleLine(value)
    }

    private static func singleLine(_ value: String) -> Bool {
        value.rangeOfCharacter(from: .newlines) == nil && value.utf16.allSatisfy { $0 >= 32 && $0 != 127 }
    }

    public var hasRepeatedSteps: Bool { Set(steps.map(\.trimmed)).count != steps.count }
    public var valid: Bool {
        validTitle && (1...10).contains(steps.count) && !hasRepeatedSteps && steps.allSatisfy(\.valid)
    }

    public struct Step: Sendable, Equatable, Identifiable {
        public let id = UUID()
        public var label: String
        public var done: Bool

        public var minutes: Int?

        public init(label: String = "", done: Bool = false, minutes: Int? = nil) {
            self.minutes = minutes
            self.label = label
            self.done = done
        }

        public var trimmed: String { label.trimmingCharacters(in: .whitespacesAndNewlines) }
        public var automatic: Bool { Self.isTracked(trimmed) }
        public var usesRegistry: Bool { trimmed.hasPrefix("npm ") }
        static func isTracked(_ label: String) -> Bool {
            guard let split = label.firstIndex(where: \.isWhitespace) else { return false }
            return ["pr", "release", "npm", "consumer"].contains(String(label[..<split]))
        }

        public var valid: Bool {
            if let minutes, !InsightGoalDraft.effortRange.contains(minutes) { return false }
            let value = trimmed
            guard (1...180).contains(value.utf16.count), InsightGoalDraft.singleLine(value) else { return false }
            guard automatic else { return true }
            let repository = #"[a-zA-Z0-9_-]{1,100}/[a-zA-Z0-9_][a-zA-Z0-9_.-]{0,99}"#
            let package = #"(?:@[a-z0-9][a-z0-9_.-]*/)?[a-z0-9][a-z0-9_.-]*@[0-9]{1,9}\.[0-9]{1,9}\.[0-9]{1,9}(?:-[a-zA-Z0-9][a-zA-Z0-9.-]*)?"#
            let pattern: String
            if usesRegistry {
                pattern = "npm " + package
            } else if value.hasPrefix("pr ") {
                pattern = "pr " + repository + "#[1-9][0-9]{0,8}"
            } else if value.hasPrefix("release ") {
                pattern = "release " + repository + " [a-zA-Z0-9_][a-zA-Z0-9_.-]{0,99}"
            } else {
                pattern = "consumer " + repository + " " + package
            }
            return value.range(of: "^" + pattern + "$", options: .regularExpression) != nil
        }
    }
}

public enum InsightContinuityChange: Sendable {
    case settings(rememberFeedback: Bool? = nil, smartCatchUp: Bool? = nil,
                  backgroundInvestigations: Bool? = nil, reviewBehavior: Bool? = nil,
                  investigationLimit: Int? = nil, spokenBriefings: Bool? = nil,
                  briefingLength: InsightBriefingLength? = nil, workSchedule: [InsightWorkday]? = nil,
                  timeZone: String? = nil)
    case relate(id: String, itemId: String, relation: InsightSituation.Relation, itemRevision: Int)
    case situationLink(id: String, itemId: String, decision: InsightSituation.Decision)
    case saveGoal(InsightGoalDraft)
    case deleteGoal(id: String)
    case reviewSuggestion(id: String, accept: Bool)
    case reset(id: String? = nil)

    func payload(for page: InsightContinuity) throws -> [String: JSONValue] {
        var body: [String: JSONValue] = ["revision": .number(Double(page.revision))]
        if let project = page.scope.projectId { body["projectId"] = .string(project) }
        if let assistant = page.scope.assistantId { body["assistantId"] = .string(assistant) }
        switch self {
        case let .settings(feedback, catchUp, investigations, behavior, limit, spoken, length, schedule, zone):
            if let zone {
                guard page.timeZone != nil, InsightTimeZone.resolve(zone) != nil else {
                    throw NetworkError.invalidResponse
                }
                if zone != page.timeZone { body["timeZone"] = .string(zone) }
            }
            if let schedule {
                guard page.workSchedule != nil, InsightWorkday.problem(in: schedule) == nil else {
                    throw NetworkError.invalidResponse
                }
                body["workSchedule"] = .array(schedule.sorted { $0.day < $1.day }.map(\.payload))
            }
            if let spoken {
                guard page.spokenBriefings != nil else { throw NetworkError.invalidResponse }
                body["spokenBriefings"] = .bool(spoken)
            }
            if let length {
                guard page.briefingLength != nil else { throw NetworkError.invalidResponse }
                body["briefingLength"] = .string(length.rawValue)
            }
            if let limit {
                guard page.investigationLimit != nil, InsightContinuity.investigationLimits.contains(limit) else {
                    throw NetworkError.invalidResponse
                }
                body["investigationLimit"] = .number(Double(limit))
            } else if body["timeZone"] == nil, schedule == nil, length == nil,
                      [feedback, catchUp, investigations, behavior, spoken].allSatisfy({ $0 == nil }) {
                throw NetworkError.invalidResponse
            }
            body["action"] = .string("settings")
            body["rememberFeedback"] = feedback.map(JSONValue.bool)
            body["smartCatchUp"] = catchUp.map(JSONValue.bool)
            body["backgroundInvestigations"] = investigations.map(JSONValue.bool)
            body["reviewBehavior"] = behavior.map(JSONValue.bool)
        case let .relate(id, itemId, relation, itemRevision):
            guard let situation = page.situations.first(where: { $0.id == id }),
                  let link = situation.links.first(where: { $0.id == itemId }),
                  link.canRelate, link.itemRevision == itemRevision else { throw NetworkError.invalidResponse }
            body["action"] = .string("situation_link")
            body["id"] = .string(id)
            body["itemId"] = .string(itemId)
            body["decision"] = .string("confirm")
            body["relation"] = .string(relation.rawValue)
            body["itemRevision"] = .number(Double(itemRevision))
        case let .situationLink(id, itemId, decision):
            guard let situation = page.situations.first(where: { $0.id == id }),
                  let link = situation.links.first(where: { $0.id == itemId }),
                  link.allows(decision) else { throw NetworkError.invalidResponse }
            body["action"] = .string("situation_link")
            body["id"] = .string(id)
            body["itemId"] = .string(itemId)
            body["decision"] = .string(decision.rawValue)
        case .saveGoal(let draft):
            guard draft.valid, draft.state != .active ||
                    draft.steps.filter(\.automatic).count <= page.availableChecks(excluding: draft.id) else {
                throw NetworkError.invalidResponse
            }
            if let id = draft.id {
                guard page.goals.contains(where: { $0.id == id }) else { throw NetworkError.invalidResponse }
                body["id"] = .string(id)
            } else if page.goals.count >= 12 { throw NetworkError.invalidResponse }
            body["action"] = .string("save_goal")
            body["title"] = .string(draft.title.trimmingCharacters(in: .whitespacesAndNewlines))
            body["state"] = .string(draft.state.rawValue)
            if page.supportsGoalPlanning {
                body["targetAt"] = draft.encodedTarget
            } else if draft.targetAt != nil || draft.steps.contains(where: { $0.minutes != nil }) {
                throw NetworkError.invalidResponse
            }
            body["steps"] = .array(draft.steps.map { step in
                var value: [String: JSONValue] = ["label": .string(step.trimmed), "done": .bool(!step.automatic && step.done)]
                if page.supportsGoalPlanning {
                    value["minutes"] = step.minutes.map { .number(Double($0)) } ?? .null
                }
                return .object(value)
            })
        case .deleteGoal(let id):
            guard page.goals.contains(where: { $0.id == id }) else { throw NetworkError.invalidResponse }
            body["action"] = .string("delete_goal")
            body["id"] = .string(id)
        case .reviewSuggestion(let id, let accept):
            guard let suggestion = page.suggestions.first(where: { $0.id == id }),
                  !accept || suggestion.canAccept,
                  accept || suggestion.undo != true else { throw NetworkError.invalidResponse }
            body["action"] = .string(accept ? "accept_suggestion" : "dismiss_suggestion")
            body["id"] = .string(id)
        case .reset(let id):
            if let id {
                guard page.signals.contains(where: { $0.id == id }) else { throw NetworkError.invalidResponse }
                body["id"] = .string(id)
            }
            body["action"] = .string("reset")
        }
        return body
    }
}
