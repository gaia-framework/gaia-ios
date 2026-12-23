import Foundation

/// Commands are scoped to the authenticated owner and root run. Reuse operationKey for an exact retry.
public struct AgentTeamsClient: Sendable {
    private let api: GaiaClient

    public init(api: GaiaClient) { self.api = api }

    public func catalog() async throws -> AgentTeamCatalog {
        try await api.requestJSON("/agent-teams")
    }

    /// Call on demand when a template owner is choosing a backup for a role.
    public func availableFallbackModels() async throws -> [Model] {
        var seen: Set<String> = []
        return try await api.models.list().filter {
            $0.supportsTools == true && AgentTeamRole.validFallbackID($0.id) && seen.insert($0.id).inserted
        }
    }

    public func createPreset(
        name: String, roles: [AgentTeamRole], template: AgentTeamTemplate? = nil, operationKey: String
    ) async throws -> AgentTeamPreset {
        try await api.requestJSON(
            "/agent-teams", method: .POST,
            body: stableBody(PresetBody(name: name, roles: roles, template: template, expectedRevision: nil)),
            headers: headers(operationKey))
    }

    public func updatePreset(
        id: String, name: String, roles: [AgentTeamRole], template: AgentTeamTemplate? = nil,
        expectedRevision: Int, operationKey: String
    ) async throws -> AgentTeamPreset {
        try await api.requestJSON(
            "/agent-teams/\(GaiaOperation.segment(id))", method: .PUT,
            body: stableBody(PresetBody(name: name, roles: roles, template: template, expectedRevision: expectedRevision)),
            headers: headers(operationKey))
    }

    public func deletePreset(id: String, expectedRevision: Int, operationKey: String) async throws {
        _ = try await api.request(
            "/agent-teams/\(GaiaOperation.segment(id))", method: .DELETE,
            queryItems: [.init(name: "expectedRevision", value: String(expectedRevision))],
            headers: headers(operationKey))
    }

    public func board(rootRunId: String) async throws -> AgentTeam {
        let board: AgentTeam = try await api.requestJSON(path(rootRunId))
        guard board.rootRunId == rootRunId else { throw NetworkError.invalidResponse }
        return board
    }

    public func events(rootRunId: String, after: Int = 0, limit: Int = 50) async throws -> AgentTeamEvents {
        try await api.requestJSON(
            path(rootRunId) + "/events",
            queryItems: [.init(name: "after", value: String(after)), .init(name: "limit", value: String(limit))])
    }

    public func task(rootRunId: String, key: String) async throws -> AgentTeamTask {
        let task: AgentTeamTask = try await api.requestJSON(taskPath(rootRunId, key))
        guard task.key == key else { throw NetworkError.invalidResponse }
        return task
    }

    public func plan(rootRunId: String, plan: AgentTeamPlan, operationKey: String) async throws -> AgentTeam {
        try await api.requestJSON(path(rootRunId), method: .POST, body: stableBody(plan), headers: headers(operationKey))
    }

    public func edit(rootRunId: String, edit: AgentTeamEdit, operationKey: String) async throws -> AgentTeam {
        try await api.requestJSON(path(rootRunId) + "/edits", method: .POST, body: stableBody(edit), headers: headers(operationKey))
    }

    public func assign(
        rootRunId: String, key: String, assignment: AgentTeamAssignment, operationKey: String
    ) async throws -> AgentTeamReceipt {
        try await api.requestJSON(
            taskPath(rootRunId, key) + "/attempts", method: .POST, payload: assignment, headers: headers(operationKey))
    }

    public func decide(
        rootRunId: String, key: String, review: AgentTeamReview, operationKey: String
    ) async throws -> AgentTeam {
        try await api.requestJSON(
            taskPath(rootRunId, key) + "/decisions", method: .POST, payload: review, headers: headers(operationKey))
    }

    /// Replayed plans and templates include JSON Schema property dictionaries.
    /// Keep their wire order stable across attempts, independent of hash iteration order.
    private func stableBody(_ payload: some Encodable) throws -> Data {
        let encoder = JSONEncoder()
        encoder.outputFormatting = .sortedKeys
        do { return try encoder.encode(payload) }
        catch { throw NetworkError.encodingFailed(error) }
    }

    private func headers(_ key: String) throws -> [String: String] {
        guard !key.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
              !key.contains(where: \.isNewline) else { throw NetworkError.invalidURL }
        return ["Idempotency-Key": key]
    }

    private func path(_ root: String) throws -> String {
        "/runs/\(try GaiaOperation.segment(root))/team"
    }

    private func taskPath(_ root: String, _ key: String) throws -> String {
        try path(root) + "/tasks/" + GaiaOperation.segment(key)
    }

    private struct PresetBody: Encodable {
        let name: String
        let roles: [AgentTeamRole]
        let expectedRevision: Int?
        let strategy: String?
        let strictRoles: Bool?
        let tasks: [AgentTeamTaskSpec]?
        let objective: String?
        let projectId: String?
        let shareKnowledge: Bool?

        init(name: String, roles: [AgentTeamRole], template: AgentTeamTemplate?, expectedRevision: Int?) {
            self.name = name
            self.roles = roles.map {
                .init(key: $0.key, name: $0.name, assistantId: $0.assistantId, fallbackModels: $0.fallbackModels)
            }
            self.expectedRevision = expectedRevision
            self.strategy = template?.strategy
            self.strictRoles = template?.strictRoles
            self.tasks = template?.tasks
            self.objective = template?.objective
            self.projectId = template?.projectId
            self.shareKnowledge = template?.shareKnowledge
        }
    }
}
