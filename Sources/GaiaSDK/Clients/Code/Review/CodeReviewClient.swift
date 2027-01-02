import Foundation

public enum CodeDiffScope: String, CaseIterable, Sendable {
    case branch, last, uncommitted, unstaged, staged, committed
}

public struct CodeProjects: Decodable, Sendable {
    public struct Project: Decodable, Identifiable, Sendable {
        public let id: String
        public let name: String
        public let pinned: Bool
    }
    public struct Assignment: Decodable, Sendable {
        public let sessionId: String
        public let projectId: String?
        public let pinned: Bool
        public let archivedVersion: Int?
        public let acknowledgedFailureId: String?
    }
    public struct LinkedCheck: Decodable, Sendable, Equatable {
        public let sessionId: String
        public let version: Int
        public let revision: String
        /// Keep the original spelling. UUID encoding would uppercase server-issued IDs.
        public let requestId: String

        public func matches(_ session: CodeSession) -> Bool {
            sessionId == session.id && version == session.version && revision == session.review?.revision
        }
    }

    /// Only a reviewed revision is sent when saving a group. The server assigns every request ID.
    public struct CheckReview: Encodable, Equatable, Sendable {
        public let sessionId: String
        public let version: Int
        public let revision: String

        public init?(_ task: CodeSession, capabilities: CodeCapabilities) {
            guard task.state == "review", capabilities.checkBatches == true, capabilities.allows(.rerun, for: task),
                !task.id.isEmpty, task.queuedPrompt?.isEmpty != false, let review = task.review,
                capabilities.target(id: task.targetId) != nil
            else { return nil }
            sessionId = task.id
            version = task.version
            revision = review.revision
        }
    }

    public let linkedChecks: [LinkedCheck]?
    public let checkBatch: [LinkedCheck]?
    public let projects: [Project]
    public let items: [Assignment]
    public let version: Int

    public enum Change: Sendable {
        case linkChecks(first: String, second: String)
        case unlinkChecks
        case saveCheckBatch([CheckReview])
        case forgetCheckBatch
        case create(String)
        case assign(session: String, to: String?)
        case pin(session: String, value: Bool)
        case archive(session: String, sessionVersion: Int, archived: Bool)
        case acknowledgeFailure(session: String, failureId: String, acknowledged: Bool)
        case pinProject(id: String, value: Bool)
        case rename(id: String, name: String)
        case remove(id: String)
    }

    struct Request: Encodable {
        let change: Change
        let version: Int
        enum Key: CodingKey { case version, action, reviews, projectId, sessionId, sessionIds, name, pinned, archived, sessionVersion, failureId, acknowledged }
        func encode(to encoder: Encoder) throws {
            var json = encoder.container(keyedBy: Key.self)
            try json.encode(version, forKey: .version)
            switch change {
            case .saveCheckBatch(let reviews):
                guard (2...8).contains(reviews.count), Set(reviews.map(\.sessionId)).count == reviews.count else {
                    throw NetworkError.invalidResponse
                }
                for entry in reviews { _ = try codeSessionSegment(entry.sessionId) }
                try json.encode("saveCheckBatch", forKey: .action)
                try json.encode(reviews, forKey: .reviews)
            case .forgetCheckBatch:
                try json.encode("forgetCheckBatch", forKey: .action)
            case .linkChecks(let first, let second):
                guard first != second, !first.isEmpty, !second.isEmpty else { throw NetworkError.invalidResponse }
                try json.encode("linkChecks", forKey: .action)
                try json.encode([first, second], forKey: .sessionIds)
            case .unlinkChecks:
                try json.encode("unlinkChecks", forKey: .action)
            case .acknowledgeFailure(let id, let failure, let acknowledged):
                guard !failure.isEmpty else { throw NetworkError.invalidResponse }
                _ = try codeSessionSegment(id)
                try json.encode("acknowledgeFailure", forKey: .action)
                try json.encode(id, forKey: .sessionId)
                try json.encode(failure, forKey: .failureId)
                try json.encode(acknowledged, forKey: .acknowledged)
            case .archive(let id, let version, let archived):
                try json.encode("archive", forKey: .action)
                try json.encode(id, forKey: .sessionId)
                try json.encode(version, forKey: .sessionVersion)
                try json.encode(archived, forKey: .archived)
            case .create(let name):
                try json.encode("create", forKey: .action)
                try json.encode(name, forKey: .name)
            case .assign(let session, let project):
                try json.encode("assign", forKey: .action)
                try json.encode(session, forKey: .sessionId)
                try json.encode(project, forKey: .projectId)
            case .pin(let session, let pinned):
                try json.encode("pin", forKey: .action)
                try json.encode(session, forKey: .sessionId)
                try json.encode(pinned, forKey: .pinned)
            case .pinProject(let id, let pinned):
                try json.encode("pinProject", forKey: .action)
                try json.encode(id, forKey: .projectId)
                try json.encode(pinned, forKey: .pinned)
            case .rename(let id, let name):
                try json.encode("rename", forKey: .action)
                try json.encode(id, forKey: .projectId)
                try json.encode(name, forKey: .name)
            case .remove(let id):
                try json.encode("remove", forKey: .action)
                try json.encode(id, forKey: .projectId)
            }
        }
    }

    func validated() throws -> Self {
        guard version >= 0, Set(projects.map(\.id)).count == projects.count,
              Set(items.map(\.sessionId)).count == items.count else { throw NetworkError.invalidResponse }
        if let pair = linkedChecks { try Self.validate(pair, count: 2...2) }
        if let batch = checkBatch { try Self.validate(batch, count: 2...8) }
        return self
    }

    private static func validate(_ entries: [LinkedCheck], count: ClosedRange<Int>) throws {
        guard count.contains(entries.count),
            Set(entries.map(\.sessionId)).count == entries.count,
            entries.allSatisfy({ !$0.sessionId.isEmpty && $0.version > 0 && !$0.revision.isEmpty }),
            Set(entries.compactMap { UUID(uuidString: $0.requestId) }).count == entries.count
        else { throw NetworkError.invalidResponse }
        for entry in entries { _ = try codeSessionSegment(entry.sessionId) }
    }
}

public struct CodeDiscussion: Decodable, Sendable {
    public struct Message: Decodable, Sendable {
        public let question: String
        public let answer: String
    }
    public let messages: [Message]
}

public extension CodeSessionsClient {
    func diff(id: String, scope: CodeDiffScope) async throws -> CodeSession.Review {
        try verify()
        let result: CodeSession.Review = try await api.requestJSON("\(CodeRoute.sessions.path)/\(codeSessionSegment(id))/diff",
            queryItems: [.init(name: "scope", value: scope.rawValue)])
        try verify()
        return result
    }

    func projects() async throws -> CodeProjects {
        try verify()
        let result: CodeProjects = try await api.requestJSON(CodeRoute.projects.path)
        try verify()
        return try result.validated()
    }

    func updateProjects(_ change: CodeProjects.Change, version: Int) async throws -> CodeProjects {
        try verify()
        switch change {
        case .linkChecks, .unlinkChecks, .saveCheckBatch, .forgetCheckBatch:
            guard isPaired else { throw NetworkError.invalidResponse }
        default: break
        }
        let result: CodeProjects = try await api.requestJSON(CodeRoute.projects.path, method: .POST,
            payload: CodeProjects.Request(change: change, version: version))
        try verify()
        guard result.version >= version else { throw NetworkError.invalidResponse }
        switch change {
        case .saveCheckBatch(let approved):
            guard result.version > version, let saved = result.checkBatch, saved.count == approved.count,
                zip(saved, approved).allSatisfy({ receipt, review in
                    receipt.sessionId == review.sessionId && receipt.version == review.version
                        && receipt.revision == review.revision
                })
            else { throw NetworkError.invalidResponse }
        case .acknowledgeFailure(let session, let failure, let acknowledged):
            let saved = result.items.first { $0.sessionId.utf8.elementsEqual(session.utf8) }?.acknowledgedFailureId
            guard acknowledged ? saved?.utf8.elementsEqual(failure.utf8) == true : saved == nil else {
                throw NetworkError.invalidResponse
            }
        case .forgetCheckBatch:
            guard result.version > version, result.checkBatch == nil else { throw NetworkError.invalidResponse }
        default: break
        }
        return try result.validated()
    }

    func discussion(id: String) async throws -> CodeDiscussion {
        try verify()
        let result: CodeDiscussion = try await api.requestJSON("\(CodeRoute.sessions.path)/\(codeSessionSegment(id))/side")
        try verify()
        return result
    }

    func ask(id: String, question: String, requestId: UUID) async throws -> CodeDiscussion {
        struct Question: Encodable { let question: String; let requestId: UUID }
        try verify()
        let body = try api.encode(Question(question: question, requestId: requestId))
        var request = try api.buildRequest("\(CodeRoute.sessions.path)/\(codeSessionSegment(id))/side", method: .POST,
            queryItems: [], body: body, headers: [:], requiresAuth: true)
        request.timeoutInterval = 180
        let (data, response) = try await api.loadData(request, verify: verify)
        _ = try api.validate(response: response, data: data)
        return try api.decode(CodeDiscussion.self, from: data)
    }
}

struct CodeStagingMutation: Encodable {
    let action: String
    let path: String
    let requestId: UUID
    let revision: String
    let version: Int
    let hunk: String?

    init(_ value: Bool, path: String, in item: CodeSession, capabilities: CodeCapabilities,
         requestId: UUID, hunk: CodeHunk?) throws {
        let action = (value ? "stage" : "unstage") + (hunk == nil ? "" : "Hunk")
        guard capabilities.canReview, capabilities.allowsEditing(item), item.queuedPrompt?.isEmpty != false,
              capabilities.actions?.contains(action) == true,
              let revision = item.review?.revision, !revision.isEmpty, !path.isEmpty else { throw NetworkError.invalidResponse }
        if let hunk {
            guard CodeHunk.eligible(item, hunk.scope, capabilities), hunk.path.utf8.elementsEqual(path.utf8),
                  hunk.sessionID == item.id, hunk.version == item.version, hunk.revision == revision,
                  hunk.scope == (value ? .unstaged : .staged) else { throw NetworkError.invalidResponse }
        }
        self.action = action
        self.path = path
        self.requestId = requestId
        self.revision = revision
        version = item.version
        self.hunk = hunk?.selector
    }
}

public extension CodeWorkspaceClient {
    func setStaged(_ value: Bool, path: String, in item: CodeSession,
                   capabilities: CodeCapabilities, requestId: UUID, hunk: CodeHunk? = nil) async throws -> CodeSession {
        let mutation = try CodeStagingMutation(value, path: path, in: item, capabilities: capabilities,
                                               requestId: requestId, hunk: hunk)
        let result: CodeSession = try await api.requestJSON("\(CodeRoute.sessions.path)/\(codeSessionSegment(item.id))/actions",
            method: .POST, payload: mutation)
        guard result.id == item.id, result.targetId == item.targetId, result.version > item.version else {
            throw NetworkError.invalidResponse
        }
        return result
    }
}
