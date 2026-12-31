import Foundation

extension CodeSessionsClient {
    public func agentTranscript(
        sessionID: String, activityID: String, agentID: String, before: String? = nil
    ) async throws -> CodeAgentTranscript {
        try verify()
        guard !activityID.isEmpty, before?.isEmpty != true else {
            throw NetworkError.invalidResponse
        }
        let session = try codeSessionSegment(sessionID)
        let agent = try codeSessionSegment(agentID)
        var query = [URLQueryItem(name: "activity", value: activityID)]
        if let before { query.append(.init(name: "before", value: before)) }

        let page: CodeAgentTranscript = try await api.requestJSON(
            "\(CodeRoute.sessions.path)/\(session)/agents/\(agent)", queryItems: query)
        try Task.checkCancellation()
        try verify()

        if let cursor = page.before, cursor == before || cursor.isEmpty {
            throw NetworkError.invalidResponse
        }
        var seen = Set<String>()
        for message in page.messages {
            guard !message.id.isEmpty, seen.insert(message.id).inserted else {
                throw NetworkError.invalidResponse
            }
        }
        return page
    }
}
