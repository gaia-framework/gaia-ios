import Foundation
import GaiaSDK
import SwiftUI

@MainActor
final class TeamPlanModel: ObservableObject {
    enum Command {
        case plan(AgentTeamPlan)
        case edit(AgentTeamEdit)
        case assign(String, AgentTeamAssignment)
        case decide(String, AgentTeamReview)

        // A peer note or another worker finishing advances the board, but leaves
        // an unrelated decision valid. Match the revisions the server checks.
        func isCurrent(on board: AgentTeam) -> Bool {
            switch self {
            case .plan: return false
            case .edit(let edit): return edit.expectedRevision == board.revision
            case .assign(let key, let assignment):
                guard let task = board.tasks.first(where: { $0.key == key }),
                      let role = board.roles.first(where: { $0.key == task.role }) else { return false }
                return task.state == "ready" && board.hasAttemptsLeft(task) && board.assignmentBlocker(task) == nil
                    && assignment.expectedTaskRevision == task.revision
                    && assignment.expectedBindingRevision == (role.bindingRevision ?? 1)
            case .decide(let key, let review):
                guard let task = board.tasks.first(where: { $0.key == key }) else { return false }
                return review.expectedTaskRevision == task.revision
                    && review.attempt == task.attempts.last?.attempt && review.childRunId == task.attempts.last?.childRunId
            }
        }
    }

    private struct Pending {
        let root: String
        let generation: UUID?
        let key: String
        let command: Command
    }

    @Published private(set) var board: AgentTeam?
    @Published private(set) var events: [AgentTeamEvent] = []
    @Published private(set) var error: String?
    @Published private(set) var notice: String?
    @Published private(set) var writing = false
    @Published private var pending: Pending?
    private var observation = UUID()
    private var activeRoot: String?
    private var generation: UUID?
    private var readRevision = 0

    var canRetry: Bool { pending != nil && pending?.root == activeRoot && !writing }
    var canStart: Bool { board == nil && !writing && pending == nil }
    var canEdit: Bool { board?.status == "active" && !writing && pending == nil && error == nil }

    func observe(root: String, service: SubagentsService, hasPlan: Bool = true) async {
        let token = UUID()
        observation = token
        if generation != service.authorizationGeneration {
            pending = nil
            notice = nil
            activeRoot = nil
        }
        generation = service.authorizationGeneration
        if root != activeRoot {
            board = nil
            events = []
            error = nil
            if let pending {
                notice = pending.root == root ? "Save unconfirmed. Retry the original change."
                    : "Return to the previous plan to confirm its change."
            } else { notice = nil }
            activeRoot = root
        }
        guard hasPlan else { return }
        repeat {
            if !writing { await refresh(service: service) }
            guard observation == token, generation == service.authorizationGeneration,
                  writing || board?.status == "active" || board?.status == "sealed" || error != nil else { return }
            do { try await Task.sleep(for: .seconds(4)) } catch { return }
        } while !Task.isCancelled
    }

    func refresh(service: SubagentsService) async {
        guard let root = activeRoot, generation == service.authorizationGeneration else { return }
        readRevision += 1
        let revision = readRevision
        do {
            let result = try await service.teams.board(rootRunId: root)
            var history = events
            do {
                history = try await historyThrough(result, previous: history, service: service)
            } catch where !history.isEmpty && [400, 409, 410].contains(status(error)) {
                history = try await historyThrough(result, previous: [], service: service)
            }
            try Task.checkCancellation()
            guard revision == readRevision, root == activeRoot, generation == service.authorizationGeneration else { return }
            board = result
            events = history
            error = nil
        } catch {
            guard !Task.isCancelled, revision == readRevision, root == activeRoot else { return }
            if generation != service.authorizationGeneration || [401, 403, 404].contains(status(error)) {
                board = nil
                events = []
                if pending?.root == root || generation != service.authorizationGeneration { pending = nil }
                self.error = "Plan unavailable. Check your access."
            } else {
                self.error = "Couldn’t update the plan. Reconnecting…"
            }
        }
    }

    private func historyThrough(_ snapshot: AgentTeam, previous: [AgentTeamEvent], service: SubagentsService) async throws
        -> [AgentTeamEvent]
    {
        var entries = Dictionary(uniqueKeysWithValues: previous.map { ($0.sequence, $0) })
        var cursor = previous.last?.sequence ?? 0
        while cursor < snapshot.sequence {
            try Task.checkCancellation()
            guard generation == service.authorizationGeneration else { throw CancellationError() }
            let page = try await service.teams.events(rootRunId: snapshot.rootRunId, after: cursor)
            for event in page.items where event.sequence > cursor && event.sequence <= snapshot.sequence {
                entries[event.sequence] = event
            }
            let next = page.nextCursor ?? snapshot.sequence
            guard next > cursor else { throw NetworkError.invalidResponse }
            cursor = next
        }
        return entries.values.sorted { $0.sequence < $1.sequence }
    }

    func create(_ newPlan: AgentTeamPlan, root: String, service: SubagentsService) async {
        guard activeRoot == root, generation == service.authorizationGeneration, !writing, pending == nil else { return }
        guard board == nil else {
            notice = "The lead already created a plan. Add a task to the current plan."
            return
        }
        pending = Pending(root: root, generation: generation, key: UUID().uuidString, command: .plan(newPlan))
        await retry(service: service)
    }

    func submit(_ command: Command, on snapshot: AgentTeam, service: SubagentsService) async {
        guard generation == service.authorizationGeneration, !writing, pending == nil else { return }
        guard canEdit else {
            notice = "The plan is no longer editable. Check its current state."
            return
        }
        guard let board, board.rootRunId == snapshot.rootRunId, board.rootRunId == activeRoot,
              command.isCurrent(on: board) else {
            notice = "The plan changed. Review the latest task before trying again."
            return
        }
        pending = Pending(root: snapshot.rootRunId, generation: generation, key: UUID().uuidString, command: command)
        await retry(service: service)
    }

    func retry(service: SubagentsService) async {
        guard let request = pending, request.root == activeRoot, !writing,
              service.authorizationGeneration == request.generation else { return }
        readRevision += 1
        writing = true
        defer { writing = false }
        notice = nil
        do {
            let teams = service.teams
            switch request.command {
            case .plan(let plan):
                _ = try await teams.plan(rootRunId: request.root, plan: plan, operationKey: request.key)
            case .assign(let task, let assignment):
                _ = try await teams.assign(rootRunId: request.root, key: task, assignment: assignment, operationKey: request.key)
            case .edit(let edit):
                _ = try await teams.edit(rootRunId: request.root, edit: edit, operationKey: request.key)
            case .decide(let task, let review):
                _ = try await teams.decide(rootRunId: request.root, key: task, review: review, operationKey: request.key)
            }
            guard pending?.key == request.key, request.generation == service.authorizationGeneration else { return }
            pending = nil
            notice = nil
        } catch {
            guard pending?.key == request.key, request.generation == service.authorizationGeneration else { return }
            let code = status(error)
            if (400...499).contains(code) && ![408, 429].contains(code) {
                pending = nil
                switch error {
                case NetworkError.apiError(_, _, "team_evidence_missing"):
                    notice = "Some evidence is no longer available. Update the selection and try again."
                case NetworkError.apiError(_, _, "team_resource_lost"):
                    notice = "This assignment lost its resource reservation. Review the latest attempt before continuing."
                case NetworkError.apiError(_, _, "team_resource_busy"):
                    notice = "A resource is already in use. Wait for the other assignment to finish."
                default:
                    notice = code == 409 ? "The plan changed or a requirement is unmet. Review the latest task before trying again."
                        : "Change declined. Check the current task and permissions."
                }
            } else {
                notice = "Save unconfirmed. Retry the original request on its original plan."
            }
        }
        guard request.root == activeRoot else {
            if pending != nil { notice = "Return to the previous plan to confirm its change." }
            return
        }
        // A missing board is expected until a plan is confirmed. Keep its exact retry key.
        if case .plan = request.command, pending != nil { return }
        await refresh(service: service)
    }

    private func status(_ error: Error) -> Int {
        switch error {
        case NetworkError.apiError(let code, _, _), NetworkError.httpError(let code, _): code
        default: 0
        }
    }
}

extension AgentTeam {
    func roleName(for task: AgentTeamTask) -> String {
        roles.first(where: { $0.key == task.role })?.name ?? task.role
    }

    func taskLabel(_ key: String) -> String {
        guard let task = tasks.first(where: { $0.key == key }) else { return key }
        return "\(key) · \(roleName(for: task))"
    }

    /// A later assignment may use a different role. Label messages and artifacts
    /// using the exact originating attempt instead of the task's current assignee.
    func assignmentLabel(taskKey key: String, childRunId: String?) -> String {
        guard let childRunId, let task = tasks.first(where: { $0.key == key }),
              let attempt = task.attempts.first(where: { $0.childRunId == childRunId }) else { return key }
        let role = attempt.role.map { saved in roles.first(where: { $0.key == saved })?.name ?? saved }
        let parts: [String?] = [key, role, "Attempt \(attempt.attempt)"]
        return parts.compactMap { $0 }.joined(separator: " · ")
    }

    /// An old event must never open the most recent run for a reused worker.
    func attempt(for event: AgentTeamEvent) -> AgentTeamAttempt? {
        guard let id = event.childRunId, let key = event.taskKey else { return nil }
        return tasks.first { $0.key == key }?.attempts.first {
            $0.childRunId == id && (event.attempt == nil || event.attempt == $0.attempt)
        }
    }

    func hasAttemptsLeft(_ task: AgentTeamTask) -> Bool {
        task.attempts.count < min(task.maxAttempts ?? Int.max, limits?.maxAttempts ?? Int.max)
    }

    func assignmentBlocker(_ task: AgentTeamTask) -> String? {
        if task.independentReview == true, let worker = roles.first(where: { $0.key == task.role })?.subagentId,
           tasks.contains(where: { task.dependsOn.contains($0.key) && $0.attempts.contains { $0.subagentId == worker } }) {
            return "This worker contributed to an earlier task. Choose an independent reviewer."
        }
        let writes = task.resources ?? []
        let reads = task.readResources ?? []
        guard !writes.isEmpty || !reads.isEmpty else { return nil }
        for other in tasks where other.key != task.key && other.state == "assigned" {
            let locked = other.resources ?? []
            let used = locked + (other.readResources ?? [])
            if let shared = writes.first(where: used.contains) ?? reads.first(where: locked.contains) {
                return "Waiting for \(taskLabel(other.key)) to release \(shared)."
            }
        }
        return nil
    }

    func unpublishedRequirements(for task: AgentTeamTask) -> [String] {
        guard let expected = task.requiredArtifacts, !expected.isEmpty else { return [] }
        let available = Set(availableArtifacts(for: task).map(\.key))
        return expected.filter { !available.contains($0) }
    }

    func fallbackSummary(_ role: AgentTeamRole) -> String? {
        guard let choices = role.fallbackModels, !choices.isEmpty else { return nil }
        let state = strategy == "hybrid" || strategy == "automatic" ? "Fallback order" : "Fallbacks inactive"
        return "\(state) · \(choices.joined(separator: " → "))"
    }

    func availableArtifacts(for task: AgentTeamTask) -> [AgentTeamArtifact] {
        guard let child = task.attempts.last?.childRunId else { return [] }
        var keys: Set<String> = []
        return (artifacts ?? []).filter { $0.taskKey == task.key && $0.childRunId == child }
            .sorted { $0.version > $1.version }.filter { keys.insert($0.key).inserted }
            .sorted { $0.key < $1.key }
    }

    func deliveryStatus(_ note: AgentTeamNote) -> String {
        if note.acknowledgedAt != nil { return "Acknowledged" }
        if note.deliveredAt != nil { return "Retrieved" }
        // A closed team cannot retrieve more notes, even if an attempt still looks active.
        guard status == "active" || status == "sealed" else { return "Not retrieved" }
        guard let id = note.recipientRunId,
              let recipient = tasks.first(where: { $0.key == note.to }),
              let attempt = recipient.attempts.first(where: { $0.childRunId == id }) else { return "Unknown" }
        guard recipient.state == "assigned", recipient.attempts.last?.childRunId == id,
              recipient.allowMessages != false, limits?.messaging != false else { return "Not retrieved" }
        return ["completed", "failed", "cancelled"].contains(attempt.status) ? "Not retrieved" : "Pending"
    }
}

/// One editor covers a new plan, adding a task, and correcting a blocked or unassigned task.
struct TeamTaskDraft {
    let board: AgentTeam?
    let original: AgentTeamTask?
    let excluded: Set<String>
    let dependencyLimit: Int
    var objective = ""
    var key: String
    var role: String
    var specialist = TeamDraft.Role(id: "manual_" + UUID().uuidString)
    var instructions: String
    var acceptance: String
    var dependencies: Set<String>
    var messages: Bool
    var strategy: String?
    var requirements: TeamRequirements

    init(board: AgentTeam?, task: AgentTeamTask? = nil) {
        self.board = board
        original = task
        let tasks = board?.tasks ?? []
        // Exclude the task itself and every direct or transitive dependent.
        var descendants: Set<String> = []
        if let task {
            descendants.insert(task.key)
            var count: Int
            repeat {
                count = descendants.count
                for other in tasks where !descendants.isDisjoint(with: other.dependsOn) {
                    descendants.insert(other.key)
                }
            } while descendants.count > count
        }
        excluded = descendants
        let used = tasks.filter { $0.key != task?.key }.reduce(0) { $0 + $1.dependsOn.count }
        dependencyLimit = min(64, max(0, (board?.limits?.maxDependencies ?? Int.max) - used))
        var index = tasks.count + 1
        while tasks.contains(where: { $0.key == "Task\(index)" }) { index += 1 }
        key = task?.key ?? "Task\(index)"
        role = task?.role ?? ""
        instructions = task?.instructions ?? ""
        acceptance = task?.acceptance ?? ""
        dependencies = Set(task?.dependsOn ?? [])
        messages = task?.allowMessages == true
        requirements = .init(expected: task?.expectedResult, findings: task?.requiredFindings, artifacts: task?.requiredArtifacts,
                             resources: task?.resources, readResources: task?.readResources,
                             independent: task?.independentReview, attempts: task?.maxAttempts,
                             requests: task?.maxRequests, schema: task?.resultSchema)
        if role.isEmpty && board?.strictRoles == true { role = board?.roles.first?.key ?? "" }
    }

    var canAddRole: Bool { board?.strictRoles != true && (board?.roles.count ?? 0) < min(board?.limits?.maxTasks ?? 64, 64) }
    var choices: [AgentTeamTask] { board?.tasks.filter { !excluded.contains($0.key) } ?? [] }
    var taskKeyValid: Bool {
        key.range(of: #"^[A-Za-z][A-Za-z0-9_-]{0,47}\z"#, options: .regularExpression) != nil
            && (original?.key == key || (original == nil && board?.tasks.contains { $0.key == key } != true))
    }

    var reviewIssue: String? {
        requirements.reviewIssue(key: key, role: role, dependencies: dependencies, tasks: board?.tasks ?? [])
    }

    func command(messaging: Bool) -> TeamPlanModel.Command? {
        let text = instructions.trimmingCharacters(in: .whitespacesAndNewlines)
        let criteria = acceptance.trimmingCharacters(in: .whitespacesAndNewlines)
        let selected = choices.filter { dependencies.contains($0.key) }
        guard taskKeyValid, !text.isEmpty, text.utf16.count <= 12_000, !criteria.isEmpty, criteria.utf16.count <= 2_000,
              dependencies.count <= dependencyLimit, selected.count == dependencies.count,
              !selected.contains(where: { ["abandoned", "cancelled"].contains($0.state) }) else { return nil }
        let roles: [AgentTeamRole]?
        if role.isEmpty {
            guard canAddRole, let name = Subagent.validatedName(specialist.name),
                  board?.roles.contains(where: { $0.key == specialist.id }) != true else { return nil }
            roles = [AgentTeamRole(key: specialist.id, name: name,
                                   assistantId: specialist.assistantId.isEmpty ? nil : specialist.assistantId)]
        } else {
            guard board?.roles.contains(where: { $0.key == role }) == true else { return nil }
            roles = nil
        }
        guard reviewIssue == nil, requirements.valid(maxAttempts: board?.limits?.maxAttempts ?? 64) else { return nil }
        let task = requirements.spec(key: key, role: roles?.first?.key ?? role, instructions: text,
                                     acceptance: criteria, dependencies: selected.map(\.key),
                                     allowMessages: messages && messaging)
        if let board {
            return .edit(AgentTeamEdit(expectedRevision: board.revision, roles: roles, tasks: [task]))
        }
        let goal = objective.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !goal.isEmpty, goal.utf16.count <= 2_000, let roles else { return nil }
        return .plan(AgentTeamPlan(objective: goal, roles: roles, tasks: [task], strategy: strategy))
    }
}
