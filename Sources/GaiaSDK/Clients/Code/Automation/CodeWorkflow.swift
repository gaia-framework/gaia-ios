import Foundation

/// A workflow references an immutable set of approved routine definitions.
public struct CodeWorkflow: Decodable, Identifiable, Sendable {
    public enum State: String, Decodable, Sendable { case running, complete, cancelled, blocked }

    public struct Step: Decodable, Identifiable, Sendable {
        public enum Status: String, Decodable, Sendable { case waiting, running, passed, failed, blocked }

        public let id: String
        public let revision: String
        public let state: Status
        public let after: [String]
        public let taskId: String?
    }

    public struct Selection: Encodable, Identifiable, Equatable, Sendable {
        public let id: String
        public let revision: String
        public let after: [String]

        public init(_ routine: CodeRoutine, after: [String] = []) {
            id = routine.id
            revision = routine.revision
            if let required = routine.requiresPassing, !after.contains(required) {
                self.after = after + [required]
            } else {
                self.after = after
            }
        }
    }

    public let id: String
    public let state: State
    public let steps: [Step]

    struct Start: Encodable {
        let requestId: UUID
        let steps: [Selection]
    }

    struct Stop: Encodable { let cancel: String }
    struct Envelope: Decodable { let workflow: CodeWorkflow? }

    static func validate(
        _ entries: [Selection], routines: [CodeRoutine], catalog: CodeCapabilities
    ) throws {
        guard catalog.supportsWorkflows, (2...8).contains(entries.count),
            Set(routines.map(\.id)).count == routines.count else { throw NetworkError.invalidResponse }

        var earlier = Set<String>()
        for entry in entries {
            guard !entry.id.isEmpty, !entry.revision.isEmpty,
                let approved = routines.first(where: { $0.id == entry.id }),
                catalog.targets.contains(where: { $0.id == approved.targetId }),
                approved.canJoinWorkflow,
                Selection(approved, after: entry.after) == entry,
                Set(entry.after).count == entry.after.count, Set(entry.after).isSubset(of: earlier),
                earlier.insert(entry.id).inserted
            else { throw NetworkError.invalidResponse }
        }
    }

    func validate(routines: [CodeRoutine], catalog: CodeCapabilities, expected: [Selection]? = nil) throws {
        let tasks = steps.compactMap(\.taskId)
        guard UUID(uuidString: id) != nil, Set(tasks).count == tasks.count,
            tasks.allSatisfy({ CodeHandoff($0)?.id == $0 })
        else { throw NetworkError.invalidResponse }
        let entries = try steps.map { step in
            guard let definition = routines.first(where: { $0.id == step.id && $0.revision == step.revision }) else {
                throw NetworkError.invalidResponse
            }
            let selection = Selection(definition, after: step.after)
            guard selection.after == step.after else { throw NetworkError.invalidResponse }
            return selection
        }
        try Self.validate(entries, routines: routines, catalog: catalog)
        guard expected == nil || entries == expected else { throw NetworkError.invalidResponse }
    }
}

extension CodeRoutine {
    public var canJoinWorkflow: Bool {
        !id.isEmpty && !targetId.isEmpty && !revision.isEmpty
            && ["checks", "review", "maintenance"].contains(kind)
            && (!usesModel || (!model.isEmpty && !prompt.isEmpty))
            && requiresPassing != id && requiresPassing != ""
    }
}

extension CodeSessionsClient {
    private func workflowAuthority(_ catalog: CodeCapabilities) async throws -> [CodeRoutine] {
        try verify()
        guard isPaired, catalog.supportsWorkflows else { throw NetworkError.invalidResponse }
        let current = try await capabilities()
        guard current.draftScope == catalog.draftScope, current.supportsWorkflows else {
            throw NetworkError.invalidResponse
        }
        let approved = try await routines()
        return approved.filter { routine in
            guard let target = current.targets.first(where: { $0.id == routine.targetId }) else { return false }
            return catalog.targets.contains {
                $0.id == target.id && $0.name == target.name && $0.host == target.host && $0.branch == target.branch
            }
        }
    }

    public func workflow(catalog: CodeCapabilities) async throws -> CodeWorkflow? {
        let approved = try await workflowAuthority(catalog)
        let response: CodeWorkflow.Envelope = try await api.requestJSON("/code/workflow")
        try verify()
        try response.workflow?.validate(routines: approved, catalog: catalog)
        return response.workflow
    }

    public func startWorkflow(
        _ entries: [CodeWorkflow.Selection], catalog: CodeCapabilities, requestId: UUID
    ) async throws -> CodeWorkflow {
        guard isPaired, catalog.supportsWorkflows else { throw NetworkError.invalidResponse }
        let approved = try await workflowAuthority(catalog)
        try CodeWorkflow.validate(entries, routines: approved, catalog: catalog)
        try Task.checkCancellation()
        let response: CodeWorkflow.Envelope = try await api.requestJSON(
            "/code/workflow", method: .POST, payload: CodeWorkflow.Start(requestId: requestId, steps: entries))
        try verify()
        guard let plan = response.workflow else { throw NetworkError.invalidResponse }
        try plan.validate(routines: approved, catalog: catalog, expected: entries)
        return plan
    }

    public func cancelWorkflow(_ plan: CodeWorkflow, catalog: CodeCapabilities) async throws -> CodeWorkflow {
        guard isPaired, plan.state == .running else { throw NetworkError.invalidResponse }
        let approved = try await workflowAuthority(catalog)
        try plan.validate(routines: approved, catalog: catalog)
        try Task.checkCancellation()
        let response: CodeWorkflow.Envelope = try await api.requestJSON(
            "/code/workflow", method: .POST, payload: CodeWorkflow.Stop(cancel: plan.id))
        try verify()
        guard let updated = response.workflow, updated.id == plan.id, updated.state != .running else {
            throw NetworkError.invalidResponse
        }
        guard updated.steps.count == plan.steps.count,
            zip(updated.steps, plan.steps).allSatisfy({
                $0.id == $1.id && $0.revision == $1.revision && $0.after == $1.after
            })
        else { throw NetworkError.invalidResponse }
        try updated.validate(routines: approved, catalog: catalog)
        return updated
    }

    public func openWorkflowTask(_ step: CodeWorkflow.Step) async throws -> CodeSession {
        guard isPaired, let id = step.taskId, CodeHandoff(id)?.id == id else { throw NetworkError.invalidResponse }
        let task = try await detail(id: id)
        guard task.id == id, task.routine?.id == step.id, task.routine?.revision == step.revision else {
            throw NetworkError.invalidResponse
        }
        return task
    }
}
