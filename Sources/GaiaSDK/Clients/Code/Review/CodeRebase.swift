import Foundation

extension CodeCapabilities {
    public func allowsRebase(_ task: CodeSession) -> Bool {
        rebase == true && allowsManagedReview(task) && task.commitSha?.isEmpty == false
            && task.commitRevision == task.review?.revision && task.pushed == nil && task.pullRequest == nil
            && task.branch == "gaia/" + task.id && task.review?.base?.isEmpty == false
    }
}

public struct CodeRebasePreview: Decodable, Sendable {
    public struct Conflict: Decodable, Sendable, Identifiable {
        public enum Kind: String, Decodable, Sendable { case text, rename, binary }
        public let id: String
        public let kind: Kind
        public let paths: [String]
    }

    public struct Choice: Encodable, Sendable, Identifiable, Equatable {
        public enum Side: String, Encodable, Sendable { case task, target }
        public let id: String
        public let side: Side
        public init(id: String, side: Side) {
            self.id = id
            self.side = side
        }
    }

    public let head: String
    public let base: String
    public let target: String
    public let commits: Int
    public let ready: Bool
    public let conflicts: [Conflict]

    func validate(for task: CodeSession) throws {
        guard head == task.commitSha, !head.isEmpty, base == task.review?.base, !base.isEmpty,
            !target.isEmpty, (1...256).contains(commits), ready == conflicts.isEmpty,
            Set(conflicts.map(\.id)).count == conflicts.count,
            conflicts.allSatisfy({ !$0.id.isEmpty && !$0.paths.isEmpty && !$0.paths.contains("") })
        else { throw NetworkError.invalidResponse }
    }
}

/// Keep the exact conflict choices that produced a ready preview. Neither
/// the caller nor the approval sheet can substitute a new set at apply time.
public struct CodeRebasePlan: Sendable {
    public let preview: CodeRebasePreview
    public let choices: [CodeRebasePreview.Choice]
    public let task: CodeSession

    init(_ preview: CodeRebasePreview, task: CodeSession, choices: [CodeRebasePreview.Choice] = []) throws {
        try preview.validate(for: task)
        guard choices.count + preview.conflicts.count <= 256, Set(choices.map(\.id)).count == choices.count,
            Set(choices.map(\.id)).isDisjoint(with: preview.conflicts.map(\.id))
        else { throw NetworkError.invalidResponse }
        self.task = task
        self.preview = preview
        self.choices = choices
    }

    func request(adding selections: [CodeRebasePreview.Choice], apply: Bool, requestId: UUID) throws -> RebaseRequest {
        guard preview.target != preview.base, preview.ready == apply, let revision = task.review?.revision,
            selections.count == preview.conflicts.count,
            Set(selections.map(\.id)) == Set(preview.conflicts.map(\.id))
        else { throw NetworkError.invalidResponse }
        return RebaseRequest(
            head: preview.head, base: preview.base, target: preview.target, version: task.version,
            revision: revision, requestId: requestId, choices: choices + selections, apply: apply)
    }
}

struct RebaseRequest: Encodable {
    let head: String
    let base: String
    let target: String
    let version: Int
    let revision: String
    let requestId: UUID
    let choices: [CodeRebasePreview.Choice]
    let apply: Bool
}

extension CodeWorkspaceClient {
    public func previewRebase(in task: CodeSession, capabilities: CodeCapabilities) async throws -> CodeRebasePlan {
        guard capabilities.allowsRebase(task) else { throw NetworkError.invalidResponse }
        let preview: CodeRebasePreview = try await api.requestJSON(
            "\(CodeRoute.sessions.path)/\(codeSessionSegment(task.id))/rebase")
        return try CodeRebasePlan(preview, task: task)
    }

    public func resolveRebase(
        _ plan: CodeRebasePlan, adding choices: [CodeRebasePreview.Choice],
        capabilities: CodeCapabilities, requestId: UUID
    ) async throws -> CodeRebasePlan {
        guard capabilities.allowsRebase(plan.task) else { throw NetworkError.invalidResponse }
        let body = try plan.request(adding: choices, apply: false, requestId: requestId)
        let next: CodeRebasePreview = try await api.requestJSON(
            "\(CodeRoute.sessions.path)/\(codeSessionSegment(plan.task.id))/rebase",
            method: .POST, payload: body)
        guard next.target == body.target, next.commits == plan.preview.commits else {
            throw NetworkError.invalidResponse
        }
        return try CodeRebasePlan(next, task: plan.task, choices: body.choices)
    }

    public func applyRebase(_ plan: CodeRebasePlan, capabilities: CodeCapabilities, requestId: UUID) async throws
        -> CodeSession
    {
        guard capabilities.allowsRebase(plan.task) else { throw NetworkError.invalidResponse }
        let body = try plan.request(adding: [], apply: true, requestId: requestId)
        let result: CodeSession = try await api.requestJSON(
            "\(CodeRoute.sessions.path)/\(codeSessionSegment(plan.task.id))/rebase",
            method: .POST, payload: body)
        guard result.id == plan.task.id, result.targetId == plan.task.targetId,
            result.version > plan.task.version
        else { throw NetworkError.invalidResponse }
        return result
    }
}
