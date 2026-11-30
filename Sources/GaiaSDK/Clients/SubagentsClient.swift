import Foundation

open class SubagentsClient: @unchecked Sendable {
    private let api: GaiaClient

    public init(apiClient: GaiaClient) {
        self.api = apiClient
    }

    public func encoded(_ value: String) throws -> String {
        guard !value.isEmpty, let encoded = value.addingPercentEncoding(withAllowedCharacters: .alphanumerics)
        else {
            throw NetworkError.invalidURL
        }
        return encoded
    }
    private func operationHeaders(_ key: String) throws -> [String: String] {
        guard !key.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            throw NetworkError.invalidURL
        }
        return ["Idempotency-Key": key]
    }
    public func spawn(parentRunId: String, request: SpawnSubagentRequest, operationKey: String) async throws
        -> Subagent
    {
        guard let name = Subagent.validatedName(request.name) else {
            throw SubagentRequestError.invalidName
        }
        let normalized = SpawnSubagentRequest(name: name, task: request.task, assistantId: request.assistantId)
        return try await api.requestJSON(
            "/runs/\(encoded(parentRunId))/subagents", method: .POST,
            payload: normalized, headers: operationHeaders(operationKey))
    }
    public func list(parentRunId: String, cursor: String? = nil, limit: Int = 100) async throws -> SubagentPage {
        try await api.requestJSON(
            "/runs/\(encoded(parentRunId))/subagents", queryItems: page(cursor: cursor, limit: limit))
    }
    public func messages(conversationId: String) async throws -> [Message] {
        let messages: [Message] = try await api.requestJSON(
            "/conversations/\(encoded(conversationId))/messages",
            queryItems: [URLQueryItem(name: "includeIntermediate", value: "true")])
        guard messages.allSatisfy({ $0.conversationId == conversationId }) else {
            throw VoiceProtocolError.incompatible
        }
        return messages
    }

    public func get(id: String) async throws -> Subagent { try await api.requestJSON("/subagents/\(encoded(id))") }
    public func history(id: String, cursor: String? = nil, limit: Int = 100) async throws -> SubagentRunPage {
        try await api.requestJSON(
            "/subagents/\(encoded(id))/runs", queryItems: page(cursor: cursor, limit: limit))
    }
    public func followUp(id: String, text: String, operationKey: String) async throws -> RunDTO {
        try await api.requestJSON(
            "/subagents/\(encoded(id))/runs", method: .POST,
            payload: SubagentRunRequest(content: [RunContentItem(type: "text", text: text)]),
            headers: operationHeaders(operationKey))
    }
    public func close(id: String) async throws -> Subagent {
        try await api.requestJSON(
            "/subagents/\(encoded(id))/close", method: .POST, payload: SubagentEmptyRequest())
    }
    public func followUpForParent(id: String, text: String, operationKey: String, parentRunId: String) async throws
        -> RunDTO
    {
        try await api.requestJSON(
            "/subagents/\(encoded(id))/runs", method: .POST,
            payload: SubagentRunRequest(
                content: [RunContentItem(type: "text", text: text)], parentRunId: parentRunId),
            headers: operationHeaders(operationKey))
    }
    private func page(cursor: String?, limit: Int) throws -> [URLQueryItem] {
        guard (1...100).contains(limit) else { throw NetworkError.invalidURL }
        var query = [URLQueryItem(name: "limit", value: String(limit))]
        if let cursor { query.append(URLQueryItem(name: "cursor", value: cursor)) }
        return query
    }
}
private struct SubagentEmptyRequest: Encodable {}

public enum SubagentRequestError: LocalizedError {
    case invalidName

    public var errorDescription: String? {
        "Enter a single-line subagent name of up to 80 UTF-16 code units, without control characters."
    }
}
