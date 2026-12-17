import Foundation

public enum ActivityAdviceSource: Equatable, Sendable {
    case routine(id: String)
    case assignment(id: String)
    /// Send the edited steps with their saved plan ID to retain routine version boundaries.
    case draft(steps: [String], planId: String? = nil)
}

public struct ActivityAdvice: Decodable, Identifiable, Sendable {
    public struct Example: Decodable, Identifiable, Sendable {
        public var id: String { assignmentId }
        public let assignmentId: String
        public let title: String
    }
    public let id: String
    public let title: String
    public let detail: String
    public let examples: [Example]
    public let check: String?
}

public extension ActivityClient {
    /// Read-only. Dismissing a suggestion is a separate, revision-checked user decision.
    func advice(for source: ActivityAdviceSource, on state: ActivityContinuity) async throws -> ActivityAdvice? {
        struct Request: Encodable {
            let projectId: String?
            let assistantId: String?
            let revision: Int
            var routineId: String?
            var assignmentId: String?
            var steps: [String]?
            var planId: String?
        }
        struct Response: Decodable {
            let revision: Int
            let advice: ActivityAdvice?
        }
        let briefing = state.briefing
        guard briefing.learning && briefing.contextualAdvice == true else { throw NetworkError.invalidResponse }
        var body = Request(projectId: state.scope.projectId, assistantId: state.scope.assistantId, revision: briefing.revision)
        switch source {
        case .routine(let id):
            guard briefing.routines.contains(where: { $0.id == id }) else { throw NetworkError.invalidResponse }
            body.routineId = id
        case .assignment(let id):
            guard UUID(uuidString: id) != nil else { throw NetworkError.invalidResponse }
            body.assignmentId = id
        case .draft(let steps, let planId):
            if let planId {
                guard planId == briefing.plan?.id, UUID(uuidString: planId) != nil else {
                    throw NetworkError.invalidResponse
                }
                body.planId = planId
            }
            guard (1...16).contains(steps.count), steps.allSatisfy({
                !$0.trimmingCharacters(in: .whitespaces).isEmpty && $0.utf16.count <= 300 && !$0.contains(where: \.isNewline)
            }) else { throw NetworkError.invalidResponse }
            body.steps = steps
        }
        let response: Response = try await request(.getDelegationAdvice, body: api.encode(body))
        try Task.checkCancellation()
        guard response.revision == briefing.revision else { throw NetworkError.invalidResponse }
        guard let advice = response.advice else { return nil }
        guard UUID(uuidString: advice.id) != nil, !advice.title.isEmpty, !advice.detail.isEmpty, !advice.examples.isEmpty,
              advice.check.map({ (1...300).contains($0.utf16.count) && !$0.contains(where: \.isNewline) }) != false,
              Set(advice.examples.map(\.id)).count == advice.examples.count,
              advice.examples.allSatisfy({ UUID(uuidString: $0.id) != nil && !$0.title.isEmpty })
        else { throw NetworkError.invalidResponse }
        return advice
    }
}
