import Foundation

public struct Watcher: Decodable, Identifiable, Sendable {
    public struct ContextScope: Decodable, Sendable {
        public let projectId: String?
    }
    public let id: String
    public let name: String
    public let instruction: String
    public let status: String
    public let observe: [String: JSONValue]
    public let schedule: [String: JSONValue]?
    public let repeatMode: String
    public let nextCheckAt: String?
    public let lastError: String?
    public let matchBehavior: String?
    public let firstCheck: String?
    public let onMatch: String?
    public let conversationId: String?
    public let contextScope: ContextScope?
    public let model: String?
    public let lookupTools: [String]?
    public let actionTools: [String]?
    public let cooldownSeconds: Int?
    public let comparison: [String: JSONValue]?

    enum CodingKeys: String, CodingKey {
        case id, name, instruction, status, observe, schedule, nextCheckAt, lastError
        case matchBehavior, firstCheck, onMatch, conversationId, contextScope, model, lookupTools, actionTools, cooldownSeconds, comparison
        case repeatMode = "repeat"
    }

    public var title: String { name.isEmpty ? instruction : name }
    public var source: String {
        [observe["function"]?.stringValue ?? observe["eventType"]?.stringValue,
         observe["streamKey"]?.stringValue].compactMap { $0 }.joined(separator: " · ")
    }
}

public struct WatcherCheck: Decodable, Identifiable, Sendable {
    public let id: String
    public let scheduledAt: String
    public let status: String
    public let decision: String?
    public let summary: String?
    public let deliveryStatus: String?
    public let gapStartedAt: String?
    public let gapEndedAt: String?
}

public final class WatchersService: Sendable {
    private struct WatcherList: Decodable { let watchers: [Watcher] }
    private struct CheckResponse: Decodable { let check: WatcherCheck }
    private struct History: Decodable { let checks: [WatcherCheck] }
    private struct Saved: Decodable { let watcher: Watcher }

    private let api: GaiaClient

    public init(apiClient: GaiaClient) { api = apiClient }

    public func list() async throws -> [Watcher] {
        try await api.requestJSON(GaiaOperation.listWatchers.path, responseType: WatcherList.self).watchers
    }

    public func get(id: String) async throws -> Watcher {
        let operation = try GaiaOperation.getWatcher(id: id)
        return try await api.requestJSON(operation.path, responseType: Saved.self).watcher
    }

    public func check(id: String, checkId: String) async throws -> WatcherCheck {
        let operation = try GaiaOperation.getWatcherCheck(id: id, checkId: checkId)
        return try await api.requestJSON(operation.path, responseType: CheckResponse.self).check
    }

    public func history(id: String) async throws -> [WatcherCheck] {
        let operation = try GaiaOperation.listWatcherChecks(id: id)
        return try await api.requestJSON(operation.path, responseType: History.self).checks
    }

    @discardableResult
    public func save(id: String?, body: [String: JSONValue]) async throws -> Watcher {
        let operation = try id.map { try GaiaOperation.updateWatcher(id: $0) } ?? .createWatcher
        return try await api.requestJSON(operation.path, method: operation.method, payload: body, responseType: Saved.self).watcher
    }

    public enum Operation: String, Sendable { case pause, resume, delete }

    public func operate(id: String, operation: Operation) async throws {
        let descriptor: GaiaOperation
        switch operation {
        case .pause: descriptor = try .pauseWatcher(id: id)
        case .resume: descriptor = try .resumeWatcher(id: id)
        case .delete: descriptor = try .deleteWatcher(id: id)
        }
        _ = try await api.perform(descriptor)
    }
}
