/// Draft nodes, expressions and presentation fields round-trip as JSON across app versions.
import Foundation

public struct GaiaWorkflow: Decodable, Identifiable, Sendable {
    public let id: String
    public let name: String
    public let draft: [String: JSONValue]
    public let resourceBindings: [String: JSONValue]?
    public let revision: Int
    public private(set) var publishedVersion: Int?
    public let status: String
    public let projectId: String?

    public func recordingPublication(_ snapshot: GaiaWorkflowVersion) -> Self {
        var updated = self
        updated.publishedVersion = max(publishedVersion ?? 0, snapshot.version)
        return updated
    }
}

public struct GaiaWorkflowVersion: Decodable, Identifiable, Sendable {
    public let id: String
    public let version: Int
    public let definition: [String: JSONValue]
    public let resourceBindings: [String: JSONValue]?
    public let createdAt: String
}

public extension GaiaWorkflowVersion {
    static func pinnedVersion(in history: [Self], preferred: Int?, latest: Int?) -> Int? {
        let numbers = Set(history.map(\.version))
        return [preferred, latest].compactMap { $0 }.first(where: numbers.contains) ?? numbers.max()
    }
}

public struct GaiaWorkflowChildChoice: Identifiable, Sendable {
    public let id: String
    public let name: String
    public let latestVersion: Int
}

public struct GaiaWorkflowExecution: Decodable, Identifiable, Sendable {
    public enum WatcherOrigin: Equatable, Sendable {
        case check(watcherId: String, checkId: String)
        case history(watcherId: String)
    }

    public struct BindingOrigin: Decodable, Sendable {
        public let id: String
        public let generation: Int
        public let sourceId: String
        public let eventId: String
        public let watcherCheckId: String?

        public func watcherOrigin(bindings: [GaiaWorkflowBinding]) -> WatcherOrigin? {
            guard Self.validID(sourceId) else { return nil }
            if let watcherCheckId {
                return Self.validID(watcherCheckId) ? .check(watcherId: sourceId, checkId: watcherCheckId) : nil
            }
            guard let source = bindings.first(where: { $0.id == id })?.source,
                  source["kind"] == .string("watcher"), source["id"] == .string(sourceId) else { return nil }
            switch source["mode"] {
            case nil, .string("per-match"):
                return Self.validID(eventId) ? .check(watcherId: sourceId, checkId: eventId) : nil
            case .string("per-item"): return .history(watcherId: sourceId)
            default: return nil
            }
        }

        private static func validID(_ id: String) -> Bool {
            id.range(of: #"\A[A-Za-z0-9_:-][A-Za-z0-9._:-]{0,159}\z"#, options: .regularExpression) != nil
        }
    }

    public let binding: BindingOrigin?
    public let id: String
    public let workflowId: String
    public let version: Int
    public let status: String
    public let reason: String?
    public let runtimeProfile: String
    public let parentExecutionId: String?
    public let rerunOfExecutionId: String?
    public let historyPrunedAt: String?
    public let firstAvailableSequence: Int?
    public let input: JSONValue
    public let output: JSONValue?
    public let currentNodeId: String?
    public let createdAt: String
    public let sequence: Int
}

public struct GaiaWorkflowStep: Decodable, Identifiable, Sendable {
    public let mappedInput: JSONValue?
    public let supersedesOccurrenceId: String?
    public let supersededByOccurrenceId: String?
    public let id: String
    public let nodeId: String
    public let kind: String
    public let status: String
    public let output: JSONValue?
    public let operationId: String
    public let attempts: Int
    public let reference: String?
    public let effectPhase: String?
    public let dueAt: String?
}

public struct GaiaWorkflowEvent: Decodable, Identifiable, Sendable {
    public var id: Int { sequence }
    public let sequence: Int
    public let type: String
    public let createdAt: String
    public let payload: JSONValue?
}

public struct GaiaWorkflowEvents: Decodable, Sendable {
    public let events: [GaiaWorkflowEvent]
    public let nextCursor: Int
    public let highWater: Int
}

public struct GaiaWorkflowValidation: Decodable, Sendable {
    public struct Diagnostic: Decodable, Sendable {
        public let message: String
        public let path: String?
        public let nodeId: String?
    }

    public let valid: Bool
    public let diagnostics: [Diagnostic]
}

public struct GaiaWorkflowCapabilities: Decodable, Sendable {
    public struct Profile: Decodable, Sendable {
        public let id: String
        public let engine: String
    }

    public struct Function: Decodable, Sendable {
        public let name: String
        public let description: String?
        public let parameters: JSONValue?
        public let outputSchema: JSONValue?
        public let approvalMode: String?
        public let registrationId: String?
        public let accountSource: String?
    }

    public let schemaVersions: [Int]
    public let runtimeProfiles: [Profile]
    public let defaultProfile: String
    public let nodeKinds: [String]
    public var functions: [Function]
    public fileprivate(set) var nextCursor: String?
}

public struct GaiaWorkflowBinding: Decodable, Identifiable, Sendable {
    public let id: String
    public let version: Int
    public let status: String
    public let generation: Int
    public let source: [String: JSONValue]
    public let mapping: [String: [String]]?
}

public struct GaiaWorkflowToolApproval: Decodable, Identifiable, Sendable {
    public let id: String
    public let name: String
    public let stepId: String
    public let status: String
    public let argumentsPreview: JSONValue
    public let requestHash: String
    public let expiresAt: String?
    public let decisionReceiptId: String?
    public let target: [String: JSONValue]?
}

public struct GaiaWorkflowTemplate: Codable, Sendable {
    public struct Slot: Codable, Identifiable, Sendable {
        public let id: String
        public let label: String
        public let type: String
        public let path: [String]
    }

    public let format: String
    public let formatVersion: Int
    public let name: String
    public let definition: [String: JSONValue]
    public let slots: [Slot]
}

public struct GaiaWorkflowPage: Decodable, Sendable {
    public let workflows: [GaiaWorkflow]
    public let nextCursor: String?
}

public struct GaiaWorkflowExecutionPage: Decodable, Sendable {
    public let executions: [GaiaWorkflowExecution]
    public let nextCursor: String?
}

public final class WorkflowsService: Sendable {
    private struct Record: Decodable {
        let workflow: GaiaWorkflow
    }

    private struct Template: Decodable {
        let template: GaiaWorkflowTemplate
    }

    private struct Published: Decodable {
        let version: GaiaWorkflowVersion
    }

    private struct Versions: Decodable {
        let versions: [GaiaWorkflowVersion]
    }

    private struct Run: Decodable {
        let execution: GaiaWorkflowExecution
    }

    private struct Steps: Decodable {
        let steps: [GaiaWorkflowStep]
    }

    private struct Trigger: Decodable {
        let binding: GaiaWorkflowBinding
    }

    private struct Triggers: Decodable {
        let bindings: [GaiaWorkflowBinding]
    }

    private struct Approval: Decodable {
        let approval: GaiaWorkflowToolApproval
    }

    private let api: GaiaClient

    public init(api: GaiaClient) { self.api = api }

    private func read<Response: Decodable>(
        _ operation: GaiaOperation, _ type: Response.Type = Response.self,
        body: JSONValue? = nil, headers: [String: String] = [:],
        query: [URLQueryItem] = []
    ) async throws -> Response {
        let data = try body.map { try JSONEncoder().encode($0) }
        var fields = headers
        if data != nil { fields["Content-Type"] = "application/json" }
        let (response, _) = try await api.perform(operation, query: query, headers: fields, body: data)
        return try JSONDecoder().decode(type, from: response)
    }

    public func list() async throws -> [GaiaWorkflow] {
        let verifyAuthority = api.captureSession()
        var items: [GaiaWorkflow] = []
        var cursor: String?
        var seen = Set<String>()
        repeat {
            try Task.checkCancellation()
            try verifyAuthority?()
            let page = try await listPage(cursor: cursor)
            try verifyAuthority?()
            items.append(contentsOf: page.workflows)
            cursor = page.nextCursor
            if let cursor, !seen.insert(cursor).inserted { throw NetworkError.invalidResponse }
        } while cursor != nil
        return items
    }

    public func listPage(
        status: String? = nil, projectId: String? = nil, search: String? = nil, cursor: String? = nil, limit: Int = 25
    ) async throws -> GaiaWorkflowPage {
        try await read(
            .listWorkflows,
            query: query([
                "status": status, "projectId": projectId, "search": search, "cursor": cursor, "limit": String(limit),
            ]))
    }

    /// Only published workflows in the parent’s project can be pinned as children.
    public func publishedChildren(parentId: String, projectId: String?) async throws -> [GaiaWorkflowChildChoice] {
        let verifyAuthority = api.captureSession()
        var choices: [GaiaWorkflowChildChoice] = []
        var cursor: String?
        var seen: Set<String> = []
        var ids: Set<String> = []
        repeat {
            try verifyAuthority?()
            let page = try await listPage(status: "active", projectId: projectId, cursor: cursor, limit: 100)
            try verifyAuthority?()
            try Task.checkCancellation()
            for item in page.workflows {
                guard item.id != parentId, item.projectId == projectId, item.status == "active",
                    let version = item.publishedVersion, version > 0, ids.insert(item.id).inserted else { continue }
                choices.append(.init(id: item.id, name: item.name, latestVersion: version))
            }
            cursor = page.nextCursor
            if let cursor, !seen.insert(cursor).inserted { throw NetworkError.invalidResponse }
        } while cursor != nil
        return choices.sorted {
            let order = $0.name.localizedCaseInsensitiveCompare($1.name)
            return order == .orderedSame ? $0.id < $1.id : order == .orderedAscending
        }
    }

    private func query(_ values: [String: String?]) -> [URLQueryItem] {
        values.compactMap { key, value in value.map { URLQueryItem(name: key, value: $0) } }
    }

    public func get(_ id: String) async throws -> GaiaWorkflow {
        try await read(.getWorkflow(id: id), Record.self).workflow
    }

    public func archive(_ id: String, revision: Int) async throws -> GaiaWorkflow {
        try await update(id, changes: ["status": .string("archived")], revision: revision)
    }

    /// Archive the exact workflow revision and publication that the owner reviewed.
    public func archive(_ workflow: GaiaWorkflow) async throws -> GaiaWorkflow {
        let tag = "\"\(workflow.revision)-\(workflow.publishedVersion ?? 0)\""
        return try await read(.updateWorkflow(id: workflow.id), Record.self, body: .object(["status": .string("archived")]),
                              headers: ["If-Match": tag]).workflow
    }

    public func exportTemplate(_ id: String, version: Int? = nil) async throws -> GaiaWorkflowTemplate {
        let query = version.map { [URLQueryItem(name: "version", value: String($0))] } ?? []
        return try await read(.exportWorkflowTemplate(id: id), Template.self, query: query).template
    }

    public func importTemplate(
        _ template: GaiaWorkflowTemplate, bindings: [String: JSONValue], name: String? = nil, projectId: String? = nil
    ) async throws -> GaiaWorkflow {
        var body: [String: JSONValue] = [
            "template": try JSONDecoder().decode(JSONValue.self, from: JSONEncoder().encode(template)),
            "bindings": .object(bindings),
        ]
        if let name { body["name"] = .string(name) }
        if let projectId { body["projectId"] = .string(projectId) }
        return try await read(.importWorkflowTemplate, Record.self, body: .object(body)).workflow
    }

    public func create(name: String, draft: [String: JSONValue]? = nil, projectId: String? = nil) async throws
        -> GaiaWorkflow
    {
        var body: [String: JSONValue] = ["name": .string(name)]
        if let draft { body["draft"] = .object(draft) }
        if let projectId { body["projectId"] = .string(projectId) }
        return try await read(.createWorkflow, Record.self, body: .object(body)).workflow
    }

    public func save(_ id: String, draft: [String: JSONValue], revision: Int) async throws -> GaiaWorkflow {
        try await read(
            .replaceWorkflowDraft(id: id), Record.self, body: .object(draft), headers: ["If-Match": "\"\(revision)\""]
        ).workflow
    }

    public func update(_ id: String, changes: [String: JSONValue], revision: Int) async throws -> GaiaWorkflow {
        try await read(
            .updateWorkflow(id: id), Record.self, body: .object(changes), headers: ["If-Match": "\"\(revision)\""]
        ).workflow
    }

    public func save(
        _ id: String, definition: [String: JSONValue], resourceBindings: [String: JSONValue], revision: Int
    ) async throws -> GaiaWorkflow {
        try await read(
            .replaceWorkflowDraft(id: id), Record.self,
            body: .object(["definition": .object(definition), "resourceBindings": .object(resourceBindings)]),
            headers: ["If-Match": "\"\(revision)\""]
        ).workflow
    }

    public func validate(_ id: String, draft: [String: JSONValue], resourceBindings: [String: JSONValue]? = nil) async throws -> GaiaWorkflowValidation {
        var body: [String: JSONValue] = ["draft": .object(draft)]
        if let resourceBindings { body["resourceBindings"] = .object(resourceBindings) }
        return try await read(.validateWorkflow(id: id), body: .object(body))
    }

    public func publish(_ id: String, revision: Int, key: String) async throws -> GaiaWorkflowVersion {
        try await read(
            .publishWorkflow(id: id), Published.self, body: .object(["revision": .number(Double(revision))]),
            headers: ["Idempotency-Key": key]
        ).version
    }

    public func versions(_ id: String) async throws -> [GaiaWorkflowVersion] {
        try await read(.listWorkflowVersions(id: id), Versions.self).versions
    }

    public func version(_ id: String, version: Int) async throws -> GaiaWorkflowVersion {
        try await read(.getWorkflowVersion(id: id, version: String(version)), Published.self).version
    }

    public func start(
        _ id: String, input: JSONValue, version: Int, runtimeProfile: String? = nil, conversationId: String? = nil,
        key: String
    ) async throws -> GaiaWorkflowExecution {
        var body: [String: JSONValue] = ["input": input, "version": .number(Double(version))]
        if let runtimeProfile { body["runtimeProfile"] = .string(runtimeProfile) }
        if let conversationId { body["conversationId"] = .string(conversationId) }
        return try await read(
            .startWorkflowExecution(id: id), Run.self, body: .object(body), headers: ["Idempotency-Key": key]
        ).execution
    }

    public func executions(workflowId: String? = nil) async throws -> [GaiaWorkflowExecution] {
        let verifyAuthority = api.captureSession()
        let operation =
            try workflowId.map { try GaiaOperation.listExecutionsForWorkflow(id: $0) } ?? .listWorkflowExecutions
        var items: [GaiaWorkflowExecution] = []
        var cursor: String?
        var seen = Set<String>()
        repeat {
            try Task.checkCancellation()
            try verifyAuthority?()
            let page = try await read(operation, GaiaWorkflowExecutionPage.self, query: query(["cursor": cursor]))
            try verifyAuthority?()
            items.append(contentsOf: page.executions)
            cursor = page.nextCursor
            if let cursor, !seen.insert(cursor).inserted { throw NetworkError.invalidResponse }
        } while cursor != nil
        return items
    }

    public func executionPage(
        workflowId: String? = nil, parentExecutionId: String? = nil, status: String? = nil,
        since: String? = nil, until: String? = nil, cursor: String? = nil, limit: Int = 25
    ) async throws -> GaiaWorkflowExecutionPage {
        try await read(
            .listWorkflowExecutions,
            query: query([
                "workflowId": workflowId, "parentExecutionId": parentExecutionId,
                "status": status, "since": since, "until": until, "cursor": cursor, "limit": String(limit),
            ]))
    }

    /// Reload the visible child pages together, following the current cursors from the first page.
    public func childExecutions(parentExecutionId: String, pageCount: Int) async throws -> GaiaWorkflowExecutionPage {
        let verifyAuthority = api.captureSession()
        var executions: [GaiaWorkflowExecution] = []
        var ids = Set<String>()
        var cursors = Set<String>()
        var cursor: String?
        for _ in 0..<max(1, pageCount) {
            try Task.checkCancellation()
            try verifyAuthority?()
            let page = try await executionPage(parentExecutionId: parentExecutionId, cursor: cursor)
            try verifyAuthority?()
            executions.append(contentsOf: page.executions.filter { ids.insert($0.id).inserted })
            cursor = page.nextCursor
            guard let cursor else { break }
            guard cursors.insert(cursor).inserted else { throw NetworkError.invalidResponse }
        }
        return GaiaWorkflowExecutionPage(executions: executions, nextCursor: cursor)
    }

    public func getExecution(_ id: String) async throws -> GaiaWorkflowExecution {
        try await read(.getWorkflowExecution(id: id), Run.self).execution
    }

    public func agentRun(_ id: String) async throws -> RunDTO {
        _ = try GaiaOperation.segment(id)
        return try await api.runs.getRun(id)
    }

    public func steps(_ id: String) async throws -> [GaiaWorkflowStep] {
        try await read(.listWorkflowSteps(id: id), Steps.self).steps
    }

    public func events(_ id: String, after: Int = 0) async throws -> GaiaWorkflowEvents {
        try await read(.listWorkflowEvents(id: id), query: [URLQueryItem(name: "after", value: String(after))])
    }

    public enum Decision: String, Sendable { case approve, reject }

    public func decide(_ id: String, stepId: String, decision: Decision, key: String) async throws
        -> GaiaWorkflowExecution
    {
        try await read(
            .signalWorkflowExecution(id: id), Run.self,
            body: .object(["stepId": .string(stepId), "decision": .string(decision.rawValue)]),
            headers: ["Idempotency-Key": key]
        ).execution
    }

    public func cancel(_ id: String, key: String) async throws -> GaiaWorkflowExecution {
        try await read(.cancelWorkflowExecution(id: id), Run.self, headers: ["Idempotency-Key": key]).execution
    }

    public func resolve(
        _ id: String, stepId: String, completed: Bool, evidence: String, output: JSONValue? = nil, key: String
    ) async throws -> GaiaWorkflowExecution {
        var body: [String: JSONValue] = [
            "stepId": .string(stepId), "outcome": .string(completed ? "completed" : "failed"),
            "evidence": .string(evidence),
        ]
        if let output { body["output"] = output }
        return try await read(
            .resolveWorkflowStep(id: id), Run.self, body: .object(body), headers: ["Idempotency-Key": key]
        ).execution
    }

    public func capabilityPage(
        conversationId: String? = nil, projectId: String? = nil, search: String? = nil, cursor: String? = nil
    ) async throws -> GaiaWorkflowCapabilities {
        try await read(
            .getWorkflowCapabilities,
            query: query(["conversationId": conversationId, "projectId": projectId, "search": search, "cursor": cursor])
        )
    }

    public func capabilities(conversationId: String? = nil, projectId: String? = nil) async throws
        -> GaiaWorkflowCapabilities
    {
        let verifyAuthority = api.captureSession()
        try verifyAuthority?()
        var result = try await capabilityPage(conversationId: conversationId, projectId: projectId)
        try verifyAuthority?()
        var seen: Set<String> = []
        while let next = result.nextCursor {
            guard seen.insert(next).inserted else { throw NetworkError.invalidResponse }
            try verifyAuthority?()
            let page = try await capabilityPage(conversationId: conversationId, projectId: projectId, cursor: next)
            try verifyAuthority?()
            result.functions.append(contentsOf: page.functions)
            result.nextCursor = page.nextCursor
        }
        return result
    }

    public func availableWatchers(projectId: String? = nil) async throws -> [Watcher] {
        try await api.watchers.list().filter { $0.contextScope?.projectId == projectId }
    }

    public func availableProjects() async throws -> [GaiaProject] {
        try await api.projects.list()
    }

    public func availableRepositories(installationId: String) async throws -> [GithubInstallationRepository] {
        try await api.integrations.listGithubAppRepositories(installationId: installationId)
    }

    public func availableDevices() async throws -> [ConnectedDevice] {
        try await api.connectedDevices.listDevices().filter { $0.trusted && $0.revokedAt == nil && $0.status != "revoked" }
    }

    public func availableAccounts(provider: String) async throws -> [(id: String, label: String)] {
        switch provider {
        case "github-installation":
            return try await api.integrations.listGithubAppInstallations(linkedOnly: true).map { ($0.id, $0.accountLogin ?? $0.id) }
        case "spotify-account":
            return try await api.integrations.listConnectedIntegrations().compactMap { item in
                guard item.provider == "spotify", let id = item.providerAccountId else { return nil }
                return (id, item.providerAccountUsername ?? id)
            }
        case "mcp-connection":
            return try await api.mcp.endpoints().servers.map { ($0.id, $0.label) }
        case "google":
            return try await api.integrations.googleAccounts().accounts.map {
                ($0.providerAccountId, $0.displayName ?? $0.providerAccountUsername)
            }
        case "microsoft":
            return try await api.integrations.microsoftAccounts().accounts.map {
                ($0.providerAccountId, $0.displayName ?? $0.providerAccountUsername)
            }
        default: return []
        }
    }

    public func availableModels() async throws -> [Model] {
        try await api.models.list()
    }

    public func availableTeams(projectId: String?) async throws -> [AgentTeamPreset] {
        let catalog = try await api.agentTeams.catalog()
        guard catalog.enabled, (catalog.coordinationVersion ?? 0) >= 1 else { return [] }
        return catalog.availablePresets(projectId: projectId)
    }

    public func availableAssistants() async throws -> [Assistant] {
        try await api.assistants.getAssistants()
    }

    public func repeatStep(_ id: String, stepId: String, evidence: String, key: String) async throws
        -> GaiaWorkflowExecution
    {
        try await read(
            .resolveWorkflowStep(id: id), Run.self,
            body: .object([
                "stepId": .string(stepId), "outcome": .string("repeat"), "evidence": .string(evidence),
                "acknowledgeDuplicateRisk": .bool(true),
            ]),
            headers: ["Idempotency-Key": key]
        ).execution
    }

    public func rerun(_ id: String, key: String) async throws -> GaiaWorkflowExecution {
        let route = GaiaOperation(
            .POST, "/workflow-executions/\(try GaiaOperation.segment(id))/reruns", access: .bearerOrKey)
        return try await read(route, Run.self, body: .object([:]), headers: ["Idempotency-Key": key]).execution
    }

    public func bindings(_ id: String) async throws -> [GaiaWorkflowBinding] {
        try await read(.listWorkflowBindings(id: id), Triggers.self).bindings
    }

    /// Reuse the same key when retrying the same binding after an interrupted response.
    public func bind(_ id: String, body: [String: JSONValue], key: String = UUID().uuidString) async throws -> GaiaWorkflowBinding {
        try await read(.createWorkflowBinding(id: id), Trigger.self, body: .object(body),
                       headers: ["Idempotency-Key": key]).binding
    }

    public func deliverWebhook(_ id: String, bindingId: String, payload: [String: JSONValue], deliveryKey: String)
        async throws -> GaiaWorkflowExecution
    {
        try await read(
            .deliverWorkflowWebhook(id: id, bindingId: bindingId), Run.self, body: .object(payload),
            headers: ["Idempotency-Key": deliveryKey]
        ).execution
    }

    public func pauseBinding(_ id: String, bindingId: String, paused: Bool) async throws -> GaiaWorkflowBinding {
        try await read(
            .setWorkflowBindingState(id: id, bindingId: bindingId), Trigger.self,
            body: .object(["status": .string(paused ? "paused" : "active")])
        ).binding
    }

    public func retireBinding(_ id: String, bindingId: String) async throws {
        _ = try await api.perform(.retireWorkflowBinding(id: id, bindingId: bindingId))
    }

    public func toolApproval(_ operationId: String) async throws -> GaiaWorkflowToolApproval {
        try await read(.getToolOperationApproval(id: operationId), Approval.self).approval
    }

    public func decideTool(_ approval: GaiaWorkflowToolApproval, decision: Decision, key: String) async throws
        -> GaiaWorkflowToolApproval
    {
        try await read(
            .decideToolOperationApproval(id: approval.id), Approval.self,
            body: .object(["decision": .string(decision.rawValue), "requestHash": .string(approval.requestHash)]),
            headers: ["Idempotency-Key": key]
        ).approval
    }
}
