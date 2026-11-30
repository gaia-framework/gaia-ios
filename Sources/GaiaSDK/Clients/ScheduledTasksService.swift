import Foundation

public enum ScheduledTaskOperation: String, Identifiable, Sendable {
    case pause, resume, cancel, delete
    public var id: String { rawValue }
}

public final class ScheduledTasksService: Sendable {
    private let api: GaiaClient

    public init(apiClient: GaiaClient) { api = apiClient }

    public func list() async throws -> [ScheduledTask] {
        try await api.requestJSON("/tasks")
    }

    public func save(original: ScheduledTask?, draft: ScheduledTaskDraft) async throws -> ScheduledTask {
        guard let original else {
            return try await api.requestJSON("/tasks", method: .POST, payload: draft.createBody())
        }
        let path = try taskPath(original.id)
        let verify = api.cancellationCheck()
        let latest: ScheduledTask = try await api.requestJSON(path)
        try verify()
        let body = try draft.updateBody(original: original, latest: latest)
        if body.isEmpty { return latest }
        try Task.checkCancellation()
        return try await api.requestJSON(path, method: .PUT, payload: body)
    }

    public func operate(id: String, action: ScheduledTaskOperation) async throws {
        let path = try taskPath(id)
        if action == .delete {
            _ = try await api.request(path, method: .DELETE)
        } else {
            _ = try await api.request("\(path)/\(action.rawValue)", method: .POST)
        }
    }

    public func executions(id: String) async throws -> [ScheduledTaskExecution] {
        try await api.requestJSON("\(taskPath(id))/executions")
    }

    private func taskPath(_ id: String) throws -> String {
        guard let value = id.addingPercentEncoding(withAllowedCharacters: .alphanumerics), !value.isEmpty else {
            throw ScheduledTaskFailure.validation("Invalid task identifier.")
        }
        return "/tasks/\(value)"
    }
}
