import Foundation

public struct ActivitySelection: Sendable {
    struct Preview: Decodable, Sendable {
        let selectionId: String
        let title: String
        let expiresAt: String
    }

    public struct Draft: Decodable, Sendable {
        public let objective: String?
        public let steps: [String]
    }

    let preview: Preview
    let session: UUID
    let scope: InsightScope
    public var title: String { preview.title }
    public var expiresAt: String { preview.expiresAt }
}

/// Explicitly selected references only. No automatic screen, clipboard or URL collection.
public extension ActivityClient {
    enum Reference: Sendable {
        case assignment(Delegation)
        case github(String, InsightScope)
    }

    static func githubLink(_ value: String) -> String? { ActivityLink.githubLink(value) }

    func select(_ reference: Reference, session: UUID, sequence: Int) async throws -> ActivitySelection {
        struct Payload: Encodable {
            let purpose = "plan"
            let deviceSessionId: UUID
            let sequence: Int
            let observedAt: String
            let assignmentId: String?
            let revision: Int?
            let url: String?
            let projectId: String?
            let assistantId: String?
        }
        guard sequence > 0 else { throw NetworkError.invalidResponse }
        let scope: InsightScope
        var url: String?
        var value: Delegation?
        switch reference {
        case .assignment(let assignment):
            scope = assignment.item.scope
            value = assignment
        case .github(let raw, let destination):
            guard let link = Self.githubLink(raw) else { throw NetworkError.invalidURL }
            scope = destination
            url = link
        }
        let payload = Payload(deviceSessionId: session, sequence: sequence, observedAt: Date().ISO8601Format(),
                              assignmentId: value?.id, revision: value?.item.revision, url: url,
                              projectId: scope.projectId, assistantId: scope.assistantId)
        let response: ActivitySelection.Preview = try await request(
            .selectActivityContext, body: api.encode(payload))
        return ActivitySelection(preview: response, session: session, scope: scope)
    }

    func resolve(_ selection: ActivitySelection) async throws -> ActivitySelection.Draft {
        struct Resolve: Encodable {
            let deviceSessionId: UUID
            let selectionId: String
            let projectId: String?
            let assistantId: String?
        }
        let payload = Resolve(deviceSessionId: selection.session, selectionId: selection.preview.selectionId,
                              projectId: selection.scope.projectId, assistantId: selection.scope.assistantId)
        return try await request(.resolveActivityContext,
                                 body: api.encode(payload))
    }

    func clear(_ selection: ActivitySelection) async throws -> Bool {
        struct Result: Decodable { let cleared: Bool }
        // The selection receipt is opaque. UUID decoding would change the case used by the server digest.
        let payload = ["deviceSessionId": selection.session.uuidString, "selectionId": selection.preview.selectionId]
        let response: Result = try await request(.clearActivityContext,
                                                 body: api.encode(payload))
        return response.cleared
    }
}
