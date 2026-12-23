import Foundation

public struct InteractiveAnswerState: Codable, Equatable, Sendable {
    public let revision: Int
    public let values: [String: String]

    public init(revision: Int, values: [String: String]) {
        self.revision = revision
        self.values = values
    }
}

open class ConversationsClient: @unchecked Sendable {
    private let apiClient: GaiaClient
    public init(apiClient: GaiaClient) { self.apiClient = apiClient }

    public func fetchConversationList() async throws -> ConversationListResponse {
        try await apiClient.requestJSON(
            "/conversations",
            headers: noCacheHeaders()
        )
    }

    public func fetchChats() async throws -> [Chat] {
        try await fetchConversationList().conversations
    }

    public func createConversation(
        title: String,
        model: String,
        instructions: String? = nil,
        assistantId: String? = nil,
        fresh: Bool? = nil,
        delegation: DelegationSettings? = nil
    ) async throws -> Chat {
        try await createConversation(title: title, model: model, instructions: instructions,
                                     assistantId: assistantId, fresh: fresh, workUpdates: nil, delegation: delegation)
    }

    public func createConversation(
        title: String,
        model: String,
        instructions: String? = nil,
        assistantId: String? = nil,
        fresh: Bool? = nil,
        workUpdates: WorkUpdates?,
        delegation: DelegationSettings? = nil
    ) async throws -> Chat {
        try await apiClient.requestJSON(
            "/conversations",
            method: .POST,
            payload: CreateConversationRequest(
                title: title,
                model: model,
                instructions: instructions,
                assistantId: assistantId,
                fresh: fresh,
                workUpdates: workUpdates,
                delegation: delegation
            ),
            headers: noCacheHeaders()
        )
    }

    public func fetchChat(chatId: String) async throws -> Chat {
        try await apiClient.requestJSON(
            "/conversations/\(chatId)",
            headers: noCacheHeaders()
        )
    }

    public func updateChatModel(chatId: String, model: String) async throws {
        _ = try await apiClient.perform(.updateConversationModel(conversationId: chatId),
                                        headers: ["Content-Type": "application/json"],
                                        body: apiClient.encode(["model": model]))
    }

    public func updateChatInstructions(chatId: String, instructions: String) async throws {
        _ = try await apiClient.request(
            "/conversations/\(chatId)/instructions",
            method: .PUT,
            body: try apiClient.encode(UpdateConversationInstructionsRequest(instructions: instructions)),
            headers: noCacheHeaders()
        )
    }

    public func updateFresh(chatId: String, fresh: Bool) async throws {
        try await apiClient.requestVoid("/conversations/\(chatId)", method: .PUT, payload: ["fresh": fresh])
    }

    public func updateWorkUpdates(chatId: String, workUpdates: WorkUpdates) async throws {
        try await apiClient.requestVoid("/conversations/\(chatId)", method: .PUT, payload: ["workUpdates": workUpdates])
    }

    public func updateDelegation(chatId: String, delegation: DelegationSettings?) async throws {
        // The optional dictionary value encodes an explicit null to restore Assistant inheritance.
        try await apiClient.requestVoid("/conversations/\(chatId)", method: .PUT, payload: ["delegation": delegation])
    }

    public func markConversationRead(conversationId: String, readThroughSequence: Int? = nil) async throws
        -> ConversationReadReceipt
    {
        try await apiClient.requestJSON(
            "/conversations/\(conversationId)/read",
            method: .POST,
            payload: ReadConversationRequest(readThroughSequence: readThroughSequence),
            headers: noCacheHeaders()
        )
    }

    public func fetchMessages(chatId: String, includeIntermediate: Bool = false) async throws -> [Message] {
        let query = includeIntermediate ? [URLQueryItem(name: "includeIntermediate", value: "true")] : []
        let (data, response) = try await apiClient.rawResponse("/conversations/\(chatId)/messages", queryItems: query)

        if let httpResponse = response as? HTTPURLResponse,
            !(200...299).contains(httpResponse.statusCode)
        {
            throw NetworkError.invalidResponse
        }

        guard !data.isEmpty else {
            throw NetworkError.noData
        }

        let decoder = JSONDecoder()
        if let errorResponse = try? decoder.decode(ErrorResponse.self, from: data) {
            throw errorResponse
        }

        return try decoder.decode([Message].self, from: data)
    }

    private func interactivePath(_ conversation: String, _ message: String, _ invocation: String) throws -> String {
        func segment(_ id: String) throws -> String {
            guard !id.isEmpty, id != ".", id != "..", id.utf8.count <= 512,
                  !id.contains("\\"), !id.contains("/"),
                  let value = id.addingPercentEncoding(withAllowedCharacters: .alphanumerics.union(CharacterSet(charactersIn: "-_.")))
            else { throw NetworkError.invalidURL }
            return value
        }
        return try "/conversations/\(segment(conversation))/messages/\(segment(message))/interactive-state/\(segment(invocation))"
    }

    public func getInteractiveState(conversation: String, message: String, invocation: String) async throws -> InteractiveAnswerState {
        try await apiClient.requestJSON(interactivePath(conversation, message, invocation), headers: noCacheHeaders())
    }

    /// Only send validated selections. A 409 requires an explicit reload, never a blind retry.
    public func putInteractiveState(conversation: String, message: String, invocation: String,
                                    state: InteractiveAnswerState) async throws -> InteractiveAnswerState {
        try await apiClient.requestJSON(interactivePath(conversation, message, invocation), method: .PUT,
                                        payload: state, headers: noCacheHeaders())
    }

    private func noCacheHeaders() -> [String: String] {
        [
            "Cache-Control": "no-cache, no-store, max-age=0",
            "Pragma": "no-cache",
        ]
    }
}

private struct CreateConversationRequest: Codable {
    let title: String
    let model: String
    let instructions: String?
    let assistantId: String?
    let fresh: Bool?
    let workUpdates: WorkUpdates?
    let delegation: DelegationSettings?
}

private struct UpdateConversationInstructionsRequest: Codable {
    let instructions: String
}

private struct ReadConversationRequest: Codable {
    let readThroughSequence: Int?
}

public struct ConversationReadReceipt: Codable, Sendable {
    public let conversationId: String
    public let lastReadMessageSequence: Int?

    enum CodingKeys: String, CodingKey {
        case conversationId
        case lastReadMessageSequence
    }

    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        conversationId = try container.decode(String.self, forKey: .conversationId)

        if !(container.contains(.lastReadMessageSequence)), true {
            lastReadMessageSequence = nil
        } else if try container.decodeNil(forKey: .lastReadMessageSequence) {
            lastReadMessageSequence = nil
        } else if let intValue = try? container.decode(Int.self, forKey: .lastReadMessageSequence) {
            lastReadMessageSequence = intValue
        } else if let stringValue = try? container.decode(String.self, forKey: .lastReadMessageSequence) {
            lastReadMessageSequence = Int(stringValue)
        } else {
            lastReadMessageSequence = nil
        }
    }
}
