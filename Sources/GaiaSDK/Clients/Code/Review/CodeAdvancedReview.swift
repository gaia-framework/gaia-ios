import Foundation

extension CodeCapabilities {
    public func allowsManagedReview(_ session: CodeSession) -> Bool {
        canReview && allowsCommand(session) && session.review?.revision.isEmpty == false
            && session.queuedPrompt?.isEmpty != false
            && targets.contains { $0.id == session.targetId && $0.interactive == true && $0.local != true }
    }

    public func revisions(in session: CodeSession) -> [String] {
        guard ranges == true, allowsManagedReview(session) else { return [] }
        let values =
            [session.review?.base] + (session.checkpoints ?? []).map(Optional.some) + [
                session.commitSha, session.review?.revision,
            ]
        var seen = Set<String>()
        return values.compactMap { $0 }.filter { !$0.isEmpty && $0.utf8.count <= 64 && seen.insert($0).inserted }
    }
}

extension CodeSessionsClient {
    public func range(
        in session: CodeSession, from: String, to: String,
        capabilities: CodeCapabilities
    ) async throws -> CodeSession.Review {
        try verify()
        let revisions = capabilities.revisions(in: session)
        guard isPaired, from != to, revisions.contains(from), revisions.contains(to) else {
            throw NetworkError.invalidResponse
        }
        let result: CodeSession.Review = try await api.requestJSON(
            "/code/sessions/\(codeSessionSegment(session.id))/diff",
            queryItems: [
                .init(name: "scope", value: "range"), .init(name: "from", value: from), .init(name: "to", value: to),
            ])
        try verify()
        guard result.base == from, result.revision == to else { throw NetworkError.invalidResponse }
        return result
    }
}

public struct CodeMergePreview: Decodable, Sendable {
    public let path: String
    public let revision: String
    public let base: String
    public let ours: String
    public let theirs: String
    public let merged: String
    public let conflicts: Int
    public let mergeRevision: String

    public func canSave(_ content: String) -> Bool {
        guard content.utf8.count <= 256 * 1024, !content.utf8.elementsEqual(ours.utf8), !content.contains("\0") else {
            return false
        }
        return !content.split(whereSeparator: \.isNewline).contains { line in
            line == "<<<<<<< Current" || line == ">>>>>>> Incoming" || line == "||||||| Base"
        }
    }
}

extension CodeWorkspaceClient {
    public func mergePreview(path: String, in session: CodeSession, capabilities: CodeCapabilities) async throws
        -> CodeMergePreview
    {
        guard capabilities.mergePreview == true, capabilities.allowsManagedReview(session), !path.isEmpty else {
            throw NetworkError.invalidResponse
        }
        let result: CodeMergePreview = try await api.requestJSON(
            "/code/sessions/\(codeSessionSegment(session.id))/file",
            queryItems: [.init(name: "path", value: path), .init(name: "merge", value: "target")])
        guard result.path.utf8.elementsEqual(path.utf8), !result.revision.isEmpty, !result.mergeRevision.isEmpty,
            (0...127).contains(result.conflicts)
        else { throw NetworkError.invalidResponse }
        return result
    }

    public func saveMerge(
        _ preview: CodeMergePreview, content: String, in session: CodeSession,
        capabilities: CodeCapabilities, requestId: UUID
    ) async throws -> CodeSession {
        guard capabilities.mergePreview == true, capabilities.allowsManagedReview(session),
            !preview.path.isEmpty, !preview.revision.isEmpty, !preview.mergeRevision.isEmpty,
            (0...127).contains(preview.conflicts), preview.canSave(content)
        else { throw NetworkError.invalidResponse }
        let change = MergeChange(
            version: session.version, requestId: requestId, path: preview.path,
            revision: preview.revision, mergeRevision: preview.mergeRevision, content: content)
        let result: CodeSession = try await api.requestJSON(
            "/code/sessions/\(codeSessionSegment(session.id))/file",
            method: .POST, payload: change)
        guard result.id == session.id, result.targetId == session.targetId, result.version > session.version else {
            throw NetworkError.invalidResponse
        }
        return result
    }
}

struct MergeChange: Encodable {
    let version: Int
    let requestId: UUID
    let path: String
    let revision: String
    let mergeRevision: String
    let content: String
}
