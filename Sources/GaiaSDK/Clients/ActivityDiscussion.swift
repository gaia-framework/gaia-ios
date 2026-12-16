import Foundation

/// One explicit turn in a new, regular chat. No passive selection or plan text
/// is forwarded. The server tool resolves the reference inside that chat's scope.
public struct ActivityDiscussion: Sendable, Identifiable {
    public let id = UUID()
    public let model: String
    public let target: Delegation
    fileprivate let account: String
    fileprivate let client: GaiaClient

    public var reference: String { "Assignment ID \(target.id), revision \(target.item.revision)" }
}

public extension ActivityClient {
    func prepareDiscussion(_ target: Delegation, preferredModel: String) async throws -> ActivityDiscussion {
        let access = try await capabilities()
        guard access.enabled, access.context else { throw NetworkError.invalidResponse }
        let latest = try await detail(target.id)
        guard latest.item.revision == target.item.revision, latest.item.scope == target.item.scope,
              latest.objective == target.objective else { throw NetworkError.invalidResponse }
        let account = try await api.users.currentAccountID()
        var model = preferredModel
        if let id = target.item.assistantId {
            let current = try await api.assistants.getAssistant(id: GaiaOperation.segment(id))
            guard current.id == id else { throw NetworkError.invalidResponse }
            model = current.model
        }
        try verify?()
        guard !model.isEmpty, !account.isEmpty else { throw NetworkError.invalidResponse }
        return .init(model: model, target: target, account: account, client: api)
    }

    /// The caller must never retry a lost create or run response automatically.
    func discuss(_ review: ActivityDiscussion, question: String, regularChatConfirmed: Bool,
                 streaming: Bool) async throws -> CreateRunResponse {
        guard regularChatConfirmed, review.client === api,
              !question.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            throw NetworkError.invalidResponse
        }
        let checked = try await prepareDiscussion(review.target, preferredModel: review.model)
        guard checked.account == review.account, checked.model == review.model else {
            throw NetworkError.invalidResponse
        }
        let scope = review.target.item.scope
        let body: [String: JSONValue] = [
            "title": .string("Discuss an assignment"), "model": .string(review.model), "fresh": .bool(false),
            "projectId": scope.projectId.map(JSONValue.string) ?? .null,
            "assistantId": scope.assistantId.map(JSONValue.string) ?? .null
        ]
        struct Chat: Decodable {
            let id: String
            let userId: String
            let projectId: String?
            let assistantId: String?
            let fresh: Bool
            let model: String
        }
        try Task.checkCancellation()
        let chat: Chat = try await request(.init(.POST, GaiaOperation.createConversation.path, access: .bearer),
                                           body: api.encode(body))
        guard !chat.id.isEmpty, chat.userId == review.account, !chat.fresh, chat.model == review.model,
              chat.projectId == scope.projectId, chat.assistantId == scope.assistantId else {
            throw NetworkError.invalidResponse
        }
        let active = try await detail(review.target.id)
        guard active.item.revision == review.target.item.revision, active.item.scope == scope else {
            throw NetworkError.invalidResponse
        }
        try Task.checkCancellation()
        let message = question + "\n\n" + review.reference
        let turn = CreateRunRequest(conversationId: chat.id, content: [.init(type: "text", text: message)],
                                    model: chat.model, instructions: nil, tools: [.init(name: "get_delegation")],
                                    providerStreamingEnabled: streaming)
        let run: CreateRunResponse = try await request(.init(.POST, GaiaOperation.createRun.path, access: .bearer),
                                                       body: api.encode(turn))
        guard run.conversationId == chat.id, !run.runId.isEmpty else { throw NetworkError.invalidResponse }
        return run
    }
}
