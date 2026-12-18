import Foundation

public extension ActivityClient {
    /// Activity is independent of Insights grants. A missing catalog need not hide the other one.
    func destinations() async throws -> [InsightSource] {
        struct Entry: Decodable, Sendable {
            let id: String
            let name: String
        }
        struct Assistants: Decodable, Sendable { let assistants: [Entry] }
        try verify?()
        async let projects: [Entry]? = try? request(.init(.GET, GaiaOperation.listProjects.path, access: .bearer))
        async let assistants: Assistants? = try? request(.init(.GET, GaiaOperation.listAssistants.path, access: .bearer))
        let (groups, people) = await (projects, assistants)
        try verify?()
        try Task.checkCancellation()
        guard groups != nil || people != nil else { throw NetworkError.invalidResponse }

        func options(_ values: [Entry]?, kind: String) -> [InsightSource] {
            var seen = Set<UUID>()
            return (values ?? []).compactMap { entry in
                let label = entry.name.trimmingCharacters(in: .whitespacesAndNewlines)
                guard !label.isEmpty, let uuid = UUID(uuidString: entry.id), seen.insert(uuid).inserted else { return nil }
                return InsightSource(id: kind + ":" + entry.id, label: label, kind: kind, description: "")
            }
        }
        return options(groups, kind: "project") + options(people?.assistants, kind: "assistant")
    }

    /// Fetch one destination only, including when both project and assistant are specified.
    func continuity(in scope: InsightScope = .personal) async throws -> ActivityContinuity {
        var query: [URLQueryItem] = []
        if let id = scope.projectId { query.append(.init(name: "projectId", value: id)) }
        if let id = scope.assistantId { query.append(.init(name: "assistantId", value: id)) }
        guard query.allSatisfy({ UUID(uuidString: $0.value ?? "") != nil }) else {
            throw NetworkError.invalidResponse
        }
        let briefing: ActivityBriefing = try await request(.getActivityContinuity, query: query)
        return try briefing.checked(in: scope)
    }

    /// Supply the exact snapshot reviewed by the owner. Never replay an interrupted decision.
    func updateContinuity(_ action: ActivityContinuityAction, on state: ActivityContinuity) async throws -> ActivityContinuity {
        let change = try ContinuityChange(action, on: state)
        let result: ActivityBriefing = try await request(.updateActivityContinuity, body: api.encode(change))
        guard result.revision >= state.briefing.revision else { throw NetworkError.invalidResponse }
        switch action {
        case .plan:
            guard result.plan != nil else { throw NetworkError.invalidResponse }
        case .propose:
            guard let id = result.proposalId, UUID(uuidString: id) != nil else { throw NetworkError.invalidResponse }
        case .planning(let options):
            guard options == result.planning else { throw NetworkError.invalidResponse }
        case .editRoutine(let id, let version, _, _, _), .restoreRoutine(let id, let version, _):
            guard let saved = result.routines.first(where: { $0.id == id }),
                  let currentVersion = saved.version, currentVersion > version else {
                throw NetworkError.invalidResponse
            }
        case .settings(let alerts, let learning):
            guard result.alerts == alerts, result.learning == learning else { throw NetworkError.invalidResponse }
        default: break
        }
        return try result.checked(in: state.scope)
    }
}

private extension ActivityBriefing {
    func checked(in scope: InsightScope) throws -> ActivityContinuity {
        guard revision >= 0, total >= items.count, items.count <= 3, !asOf.isEmpty,
              Set(items.map(\.id)).count == items.count,
              goals.allSatisfy({ (0...$0.milestones.count).contains($0.completed) }),
              learning || (lessons.isEmpty && suggestions.isEmpty && reliability == nil) else {
            throw NetworkError.invalidResponse
        }
        if let planning {
            let goalIDs = (linkableGoals ?? []).map(\.id)
            let assignmentIDs = (recommendations ?? []).map(\.assignmentId)
            guard planning.limit >= 0, (0...planning.limit).contains(planning.maxReplans),
                  Set(goalIDs).count == goalIDs.count, Set(assignmentIDs).count == assignmentIDs.count,
                  Set(routines.map(\.id)).count == routines.count else {
                throw NetworkError.invalidResponse
            }
            guard routines.allSatisfy(\.hasValidHistory) else { throw NetworkError.invalidResponse }
        }
        if let plan {
            guard [.track, .prepare, .review].contains(plan.permission),
                  UUID(uuidString: plan.id) != nil else { throw NetworkError.invalidResponse }
        }
        return ActivityContinuity(scope: scope, briefing: self)
    }
}

private extension ActivityBriefing.Routine {
    var hasValidHistory: Bool {
        let revisions = history ?? []
        let runs = executions ?? []
        let current = version ?? 1
        return current > 0 && validKeys(parameters) &&
            Set(revisions.map(\.version)).count == revisions.count &&
            Set(runs.map(\.assignmentId)).count == runs.count &&
            revisions.allSatisfy { $0.version > 0 && $0.version < current && validKeys($0.parameters) } &&
            runs.allSatisfy { $0.version > 0 && $0.version <= current && UUID(uuidString: $0.assignmentId) != nil }
    }

    func validKeys(_ fields: [Parameter]?) -> Bool {
        let keys = (fields ?? []).map(\.key)
        return keys.count == Set(keys).count && keys.allSatisfy {
            $0.range(of: #"\Ap[1-9][0-9]{0,2}\z"#, options: .regularExpression) != nil
        }
    }
}

private struct ContinuityChange: Encodable {
    let action: String
    let revision: Int
    let projectId: String?
    let assistantId: String?
    var asOf: String?
    var alerts: AssignmentAlerts?
    var learning: Bool?
    var title: String?
    var objective: String?
    var milestones: [String]?
    var targetAt: String?
    var goalId: String?
    var assignmentId: String?
    var assignmentRevision: Int?
    var insightGoalId: String?
    var suggestPlans: Bool?
    var autoReplan: Bool?
    var suggestRoutines: Bool?
    var maxReplans: Int?
    var routineId: String?
    var inputs: [String: String]?
    var defaults: [String: String]?
    var enabled: Bool?
    var version: Int?
    var restoreVersion: Int?
    var lessonId: String?
    var adviceId: String?
    var planId: String?
    var steps: [String]?

    init(_ intent: ActivityContinuityAction, on state: ActivityContinuity) throws {
        let value = state.briefing
        revision = value.revision
        projectId = state.scope.projectId
        assistantId = state.scope.assistantId

        switch intent {
        case .seen:
            guard value.partial.isEmpty else { throw NetworkError.invalidResponse }
            action = "seen"
            asOf = value.asOf
        case .settings(let preference, let optIn):
            action = "settings"
            alerts = preference
            learning = optIn
        case .planning(let options):
            guard let current = value.planning, current.limit == options.limit,
                  (0...current.limit).contains(options.maxReplans) else {
                throw NetworkError.invalidResponse
            }
            action = "planning"
            suggestPlans = options.suggestPlans
            autoReplan = options.autoReplan
            suggestRoutines = options.suggestRoutines
            maxReplans = options.maxReplans
        case .objective(let name, let lines, let target, let link):
            if let link {
                guard value.planning != nil, value.linkableGoals?.contains(where: { $0.id == link }) == true else {
                    throw NetworkError.invalidResponse
                }
                insightGoalId = link
            }
            action = "objective"
            title = try Self.text(name, maximum: 200)
            milestones = try Self.lines(lines, maximum: 50, length: 300)
            targetAt = target?.ISO8601Format()
        case .goal(let change, let id):
            guard value.goals.contains(where: { $0.id == id }) else { throw NetworkError.invalidResponse }
            action = change.rawValue
            goalId = id
        case .saveRoutine(let assignment, let name):
            guard assignment.item.scope == state.scope, assignment.canSaveRoutine else {
                throw NetworkError.invalidResponse
            }
            action = "routine"
            assignmentId = assignment.id
            assignmentRevision = assignment.item.revision
            title = try Self.text(name, maximum: 200)
        case let .editRoutine(id, reviewed, name, values, usable):
            let routine = try Self.routine(in: value, id: id, version: reviewed)
            action = "editRoutine"
            routineId = id
            version = reviewed
            title = try Self.text(name, maximum: 200)
            defaults = try Self.parameters(values, for: routine)
            enabled = usable
        case let .restoreRoutine(id, reviewed, previous):
            let routine = try Self.routine(in: value, id: id, version: reviewed)
            guard routine.history?.contains(where: { $0.version == previous }) == true else {
                throw NetworkError.invalidResponse
            }
            action = "restoreRoutine"
            routineId = id
            version = reviewed
            restoreVersion = previous
        case .deleteRoutine(let id):
            guard value.routines.contains(where: { $0.id == id }) else { throw NetworkError.invalidResponse }
            action = "deleteRoutine"
            routineId = id
        case .dismissAdvice(let id):
            guard value.learning, value.contextualAdvice == true, UUID(uuidString: id) != nil else { throw NetworkError.invalidResponse }
            action = "dismissAdvice"
            adviceId = id
        case .forget(let id):
            guard value.lessons.contains(where: { $0.id == id }) else { throw NetworkError.invalidResponse }
            action = "forget"
            lessonId = id
        case .plan(let source):
            action = "plan"
            switch source {
            case .objective(let name, let lines):
                objective = try Self.text(name, maximum: 500)
                if !lines.isEmpty { milestones = try Self.lines(lines, maximum: 16, length: 300) }
            case .goal(let id):
                guard value.goals.contains(where: { $0.id == id && $0.status == "active" }) else {
                    throw NetworkError.invalidResponse
                }
                goalId = id
            case .routine(let id, let values):
                guard let routine = value.routines.first(where: { $0.id == id }), routine.enabled != false else {
                    throw NetworkError.invalidResponse
                }
                if let values {
                    guard value.planning != nil, routine.version != nil else { throw NetworkError.invalidResponse }
                    inputs = try Self.parameters(values, for: routine)
                }
                routineId = id
            case .replan(let assignment):
                guard assignment.item.scope == state.scope, assignment.canPlanNextSteps else {
                    throw NetworkError.invalidResponse
                }
                assignmentId = assignment.id
                assignmentRevision = assignment.item.revision
            }
        case .propose(let id, let name, let lines):
            guard value.plan?.id == id else { throw NetworkError.invalidResponse }
            action = "propose"
            planId = id
            title = try Self.text(name, maximum: 200)
            steps = try Self.lines(lines, maximum: 16, length: 300)
        case .discard(let id):
            guard value.plan?.id == id else { throw NetworkError.invalidResponse }
            action = "discard"
            planId = id
        }
    }

    private static func routine(in state: ActivityBriefing, id: String, version: Int) throws -> ActivityBriefing.Routine {
        guard state.planning != nil, version > 0,
              let routine = state.routines.first(where: { $0.id == id && $0.version == version }) else {
            throw NetworkError.invalidResponse
        }
        return routine
    }

    private static func parameters(_ values: [String: String], for routine: ActivityBriefing.Routine) throws -> [String: String] {
        let fields = routine.parameters ?? []
        let normalized = values.mapValues { $0.trimmingCharacters(in: .whitespaces) }
        for (key, value) in normalized {
            guard let field = fields.first(where: { $0.key == key }),
                  value.utf16.count <= 160, !value.contains(where: \.isNewline) else {
                throw NetworkError.invalidResponse
            }
            if field.kind == "date", !value.isEmpty, ActivityBriefing.Routine.Parameter.date(from: value) == nil {
                throw NetworkError.invalidResponse
            }
        }
        return normalized
    }

    private static func text(_ input: String, maximum: Int) throws -> String {
        let text = input.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty, text.utf16.count <= maximum else { throw NetworkError.invalidResponse }
        return text
    }

    private static func lines(_ values: [String], maximum: Int, length: Int) throws -> [String] {
        guard (1...maximum).contains(values.count), !values.contains(where: { $0.contains(where: \.isNewline) }) else {
            throw NetworkError.invalidResponse
        }
        return try values.map { try text($0, maximum: length) }
    }
}
