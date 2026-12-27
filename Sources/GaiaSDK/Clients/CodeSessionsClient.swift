import Foundation

/// Preserve URL-unreserved UUID punctuation for routers that match IDs before decoding.
func codeSessionSegment(_ value: String) throws -> String {
    try GaiaOperation.segment(value).replacingOccurrences(of: "%2D", with: "-")
}

/// Bound to the account that created this handle. Reuse the request ID and original
/// snapshot for uncertain retries. On conflict, read the latest snapshot before deciding again.
public struct CodeSessionsClient: Sendable {
    let api: GaiaClient
    let verify: @Sendable () throws -> Void
    let prepareWrite: @Sendable () async throws -> Void
    /// Only an Assistant credential can create or cancel schedules.
    public let isPaired: Bool

    public init(api: GaiaClient) {
        self.init(api: api, isPaired: false)
    }

    init(api: GaiaClient, isPaired: Bool, prepareWrite: @escaping @Sendable () async throws -> Void = {}) {
        self.api = api
        self.isPaired = isPaired
        self.prepareWrite = prepareWrite
        verify = api.captureSession() ?? {}
    }

    public func capabilities() async throws -> CodeCapabilities {
        try verify()
        let result: CodeCapabilities = try await api.requestJSON("/code/capabilities")
        try verify()
        guard Set(result.targets.map(\.id)).count == result.targets.count else { throw NetworkError.invalidResponse }
        return result
    }

    public struct Page: Decodable, Sendable {
        public let sessions: [CodeSession]
        public let next: String?

        public func appending(to previous: [CodeSession]) -> [CodeSession] {
            var entries = [CodeSession]()
            var positions = [String: Int]()
            for item in previous + sessions {
                if let i = positions[item.id] {
                    if item.supersedes(entries[i]) { entries[i] = item }
                } else {
                    positions[item.id] = entries.count
                    entries.append(item)
                }
            }
            return entries
        }
    }

    public func page(after cursor: String? = nil) async throws -> Page {
        try verify()
        let page: Page = try await api.requestJSON("/code/sessions",
            queryItems: cursor.map { [.init(name: "cursor", value: $0)] } ?? [])
        try verify()
        if let next = page.next, next.isEmpty || next == cursor { throw NetworkError.invalidResponse }
        for item in page.sessions { _ = try checked(item) }
        return page
    }

    public func list() async throws -> [CodeSession] {
        var result: [CodeSession] = []
        var seen = Set<String>()
        var cursor: String?
        repeat {
            try Task.checkCancellation()
            let value = try await page(after: cursor)
            result = value.appending(to: result)
            cursor = value.next
            if let cursor, !seen.insert(cursor).inserted { throw NetworkError.invalidResponse }
        } while cursor != nil
        return result
    }

    public func detail(id: String) async throws -> CodeSession {
        try verify()
        let session: CodeSession = try await api.requestJSON("/code/sessions/\(codeSessionSegment(id))")
        return try checked(session, id: id)
    }

    /// Supply one boundary. The result is always ordered from oldest to newest.
    public func history(
        id: String, before: Int? = nil, start: Int? = nil
    ) async throws -> CodeSession.HistoryPage {
        try verify()
        let query: URLQueryItem
        switch (before, start) {
        case let (value?, nil) where value > 0:
            query = .init(name: "before", value: String(value))
        case let (nil, value?) where value >= 0:
            query = .init(name: "start", value: String(value))
        default:
            throw NetworkError.invalidResponse
        }
        let page: CodeSession.HistoryPage = try await api.requestJSON(
            "/code/sessions/\(codeSessionSegment(id))/history", queryItems: [query])
        try Task.checkCancellation()
        try verify()
        try page.validate(before: before, start: start)
        return page
    }

    public func activityDetail(sessionID: String, entry: CodeSession.Activity.Entry) async throws -> CodeSession.Activity.Detail {
        try verify()
        guard let id = entry.detailID else { throw NetworkError.invalidResponse }
        let result: CodeSession.Activity.Detail = try await api.requestJSON(
            "/code/sessions/\(codeSessionSegment(sessionID))/activity/\(id.uuidString.lowercased())")
        try Task.checkCancellation()
        try verify()
        return result
    }

    public struct Checkout: Decodable, Sendable {
        public let base: String
        public let changed: Int
        public let paths: [String]
        public let check: Bool
    }

    public enum Freshness: Sendable { case current, changed, newerVersion }

    public func freshness(of session: CodeSession) async throws -> Freshness {
        struct Result: Decodable {
            let current: Bool
            let version: Int
        }
        try verify()
        let result: Result = try await api.requestJSON("/code/sessions/\(codeSessionSegment(session.id))/freshness")
        try verify()
        guard result.version == session.version else { return .newerVersion }
        return result.current ? .current : .changed
    }

    public func inspect(_ target: CodeCapabilities.Target) async throws -> Checkout {
        try verify()
        guard target.local == true else { throw NetworkError.invalidResponse }
        let result: Checkout = try await api.requestJSON("/code/repositories/status", queryItems: [
            .init(name: "target", value: target.id)
        ])
        try verify()
        guard result.base.range(of: #"^[0-9a-f]{40}([0-9a-f]{24})?$"#, options: .regularExpression) != nil,
              result.changed >= result.paths.count else { throw NetworkError.invalidResponse }
        return result
    }

    /// No inherited permission is sent by a linked handoff or routine.
    private func allowedPermissions(
        _ permissions: CodeSession.Permissions?, for target: String?, task: CodeSession? = nil,
        capabilities: CodeCapabilities?, allowDebug: Bool
    ) throws -> CodeSession.Permissions? {
        guard let permissions, permissions.active || task?.permissions?.active == true else { return nil }
        guard isPaired, let capabilities, capabilities.sessionPermissions == true, capabilities.available,
              capabilities.canCreate, task?.routine == nil, let target, !target.isEmpty,
              capabilities.targets.filter({ $0.id.utf8.elementsEqual(target.utf8) }).count == 1,
              !permissions.debug || (!allowDebug && capabilities.allowsAgentDebug(targetId: target, task: task)),
              !permissions.autoApprove || !capabilities.approvalTools(for: target).isEmpty
        else { throw NetworkError.invalidResponse }
        return permissions
    }

    /// Active tasks can only lose permissions. A separate pending proposal still requires its own decision.
    public func revokePermissions(
        _ session: CodeSession, capabilities: CodeCapabilities
    ) async throws -> CodeSession {
        struct Revocation: Encodable {
            let permissions: CodeSession.Permissions
            let version: Int
        }
        guard isPaired, capabilities.sessionPermissions == true, capabilities.available,
              session.version > 0, session.permissions?.active == true else { throw NetworkError.invalidResponse }
        let path = "/code/sessions/\(try codeSessionSegment(session.id))/permissions"
        let result = try await send(path, body: Revocation(permissions: .init(), version: session.version),
                                    session: session)
        guard result.version > session.version, result.permissions?.active != true,
              session.targetId.map({ Data($0.utf8) }) == result.targetId.map({ Data($0.utf8) })
        else { throw NetworkError.invalidResponse }
        return result
    }

    public func create(
        targetId: String, prompt: String, model: String? = nil, reasoningEffort: CodeReasoning? = nil,
        expectedBase: String? = nil,
        capabilities: CodeCapabilities? = nil, allowDebug: Bool = false,
        permissions: CodeSession.Permissions? = nil, requestId: UUID, attachments: [CodeAttachmentFile] = [],
        delegation: CodeDelegation? = nil, agentWorkspace: CodeAgentWorkspace? = nil
    ) async throws -> CodeSession {
        if let delegation, capabilities?.supportedDelegation.contains(delegation) != true {
            throw NetworkError.invalidResponse
        }
        if let agentWorkspace,
           capabilities?.agentWorkspaces(targetID: targetId, delegation: delegation).contains(agentWorkspace) != true {
            throw NetworkError.invalidResponse
        }
        if allowDebug, !isPaired || capabilities?.allowsAgentDebug(targetId: targetId) != true {
            throw NetworkError.invalidResponse
        }
        try check(reasoningEffort, model: model ?? capabilities?.model, capabilities: capabilities)
        let scope = try allowedPermissions(permissions, for: targetId, capabilities: capabilities, allowDebug: allowDebug)
        let ids = try await uploadAttachments(attachments, prompt: prompt, model: model ?? capabilities?.model,
                                              catalog: capabilities)
        let body = Command(
            requestId: requestId, targetId: targetId, prompt: prompt, version: nil, model: model,
            reasoningEffort: reasoningEffort, expectedBase: expectedBase, allowDebug: allowDebug ? true : nil,
            permissions: scope, attachmentIds: ids, delegation: delegation,
            agentEdits: agentWorkspace == nil ? nil : true, agentWorkspace: agentWorkspace)
        return try await send("/code/sessions", body: body)
    }

    public func turn(
        _ session: CodeSession, prompt: String, model: String? = nil,
        reasoningEffort: CodeReasoning? = nil,
        capabilities: CodeCapabilities? = nil, allowDebug: Bool = false,
        permissions: CodeSession.Permissions? = nil, requestId: UUID, attachments: [CodeAttachmentFile] = []
    ) async throws -> CodeSession {
        guard session.canContinue else { throw NetworkError.invalidResponse }
        if let model, capabilities?.selectableTurnModels.contains(model) != true {
            throw NetworkError.invalidResponse
        }
        if allowDebug, !isPaired || capabilities?.allowsAgentDebug(targetId: session.targetId, task: session) != true {
            throw NetworkError.invalidResponse
        }
        try check(reasoningEffort, model: model ?? session.model, capabilities: capabilities)
        let scope = try allowedPermissions(permissions, for: session.targetId, task: session,
                                           capabilities: capabilities, allowDebug: allowDebug)
        let ids = try await uploadAttachments(attachments, prompt: prompt, model: model ?? session.model,
                                              catalog: capabilities)
        let body = Command(
            requestId: requestId, targetId: nil, prompt: prompt, version: session.version, model: model,
            reasoningEffort: reasoningEffort, allowDebug: allowDebug ? true : nil, permissions: scope,
            attachmentIds: ids)
        return try await send("/code/sessions/\(codeSessionSegment(session.id))/turns", body: body, session: session)
    }

    /// A question is bound to its ID. The session may advance while the user is typing.
    /// If the response is lost, refresh the session before deciding whether to reply again.
    public func answer(
        _ session: CodeSession, question: CodeSession.Question, reply: CodeSession.Question.Reply,
        capabilities: CodeCapabilities
    ) async throws -> CodeSession {
        struct Reply: Encodable {
            let questionId: String
            let answer: String?
            let skip: Bool?
        }
        guard capabilities.available, capabilities.questions == true, question.items == nil,
              !question.id.isEmpty, session.question == question else { throw NetworkError.invalidResponse }
        let body: Reply
        switch reply {
        case .answer(let text):
            guard CodeSession.Question.accepts(text) else { throw NetworkError.invalidResponse }
            body = Reply(questionId: question.id, answer: text.trimmingCharacters(in: .whitespacesAndNewlines), skip: nil)
        case .skip:
            body = Reply(questionId: question.id, answer: nil, skip: true)
        }
        let path = "/code/sessions/\(try codeSessionSegment(session.id))/answer"
        return try await send(path, body: body, session: session)
    }

    /// Submit a complete group in the original item order. An unanswered item
    /// is never implicitly skipped, even if another item has a voice draft.
    public func answerAll(
        _ session: CodeSession, question: CodeSession.Question, replies: [String: CodeSession.Question.Reply],
        capabilities: CodeCapabilities
    ) async throws -> CodeSession {
        struct Answer: Encodable {
            let id: String
            let answer: String?
            let skip: Bool?
        }
        struct Payload: Encodable {
            let questionId: String
            let answers: [Answer]
        }

        guard capabilities.available, capabilities.questions == true, capabilities.groupedQuestions == true,
              session.question == question, question.validGroup, let items = question.items,
              replies.count == items.count else { throw NetworkError.invalidResponse }

        let answers = try items.map { item -> Answer in
            switch replies[item.id] {
            case .answer(let text) where CodeSession.Question.accepts(text):
                return Answer(id: item.id, answer: text.trimmingCharacters(in: .whitespacesAndNewlines), skip: nil)
            case .skip:
                return Answer(id: item.id, answer: nil, skip: true)
            default:
                throw NetworkError.invalidResponse
            }
        }
        let path = "/code/sessions/\(try codeSessionSegment(session.id))/answer"
        return try await send(path, body: Payload(questionId: question.id, answers: answers), session: session)
    }

    /// One explicit decision for this exact pending list. Re-read on conflict or a lost response.
    public func decide(
        _ session: CodeSession, approval: CodeSession.ToolApproval, decision: CodeSession.ToolApproval.Decision,
        capabilities: CodeCapabilities
    ) async throws -> CodeSession {
        struct Payload: Encodable {
            let approvalId: String
            let decision: CodeSession.ToolApproval.Decision
        }
        guard capabilities.available, capabilities.toolApprovals == true, session.state == "running",
              !approval.id.isEmpty, session.approval == approval, decision == .reject || approval.reviewable
        else { throw NetworkError.invalidResponse }
        let path = "/code/sessions/\(try codeSessionSegment(session.id))/approval"
        return try await send(path, body: Payload(approvalId: approval.id, decision: decision), session: session)
    }

    /// Compare the displayed title, independently of ongoing agent work.
    public func rename(
        _ session: CodeSession, to title: String, capabilities: CodeCapabilities
    ) async throws -> CodeSession {
        struct Rename: Encodable {
            let previousTitle: String
            let title: String
        }
        let name = title.trimmingCharacters(in: .whitespacesAndNewlines)
        guard capabilities.available, capabilities.renameSessions == true, CodeSession.acceptsTitle(name),
              !name.utf8.elementsEqual(session.title.utf8) else { throw NetworkError.invalidResponse }
        let path = "/code/sessions/\(try codeSessionSegment(session.id))/rename"
        let updated = try await send(path, body: Rename(previousTitle: session.title, title: name), session: session)
        guard updated.supersedes(session), updated.title.utf8.elementsEqual(name.utf8) else {
            throw NetworkError.invalidResponse
        }
        return updated
    }

    /// Steer one active attempt without changing its model or queued follow-up.
    public func steer(
        _ session: CodeSession, prompt: String, capabilities: CodeCapabilities, requestId: UUID
    ) async throws -> CodeSession {
        let text = prompt.trimmingCharacters(in: .whitespacesAndNewlines)
        guard capabilities.allowsSteer(session), let attempt = session.attempt,
              !text.isEmpty, text.utf16.count <= 4000 else { throw NetworkError.invalidResponse }
        let body = Command(requestId: requestId, targetId: nil, prompt: text, version: nil, attempt: attempt)
        let result = try await send("/code/sessions/\(codeSessionSegment(session.id))/steer", body: body, session: session)
        guard result.supersedes(session), result.id.utf8.elementsEqual(session.id.utf8),
              result.targetId.map({ Data($0.utf8) }) == session.targetId.map({ Data($0.utf8) }),
              result.guidance(for: requestId)?.prompt.utf8.elementsEqual(text.utf8) == true
        else { throw NetworkError.invalidResponse }
        return result
    }

    /// A queued follow-up belongs to one running attempt. Retry the original
    /// snapshot and request ID even if a later refresh shows a finished turn.
    public func queue(
        _ session: CodeSession, prompt: String, model: String? = nil,
        reasoningEffort: CodeReasoning? = nil, capabilities: CodeCapabilities, requestId: UUID,
        attachments: [CodeAttachmentFile] = []
    ) async throws -> CodeSession {
        let text = prompt.trimmingCharacters(in: .whitespacesAndNewlines)
        guard capabilities.allowsQueue(session), let attempt = session.attempt,
              !text.isEmpty, text.utf16.count <= 4000 else { throw NetworkError.invalidResponse }
        if let model {
            guard model.utf16.count <= 160,
                  capabilities.selectableTurnModels.contains(where: { $0.utf8.elementsEqual(model.utf8) })
            else { throw NetworkError.invalidResponse }
        }
        try check(reasoningEffort, model: model ?? session.model, capabilities: capabilities)
        let ids = try await uploadAttachments(attachments, prompt: text, model: model ?? session.model,
                                              catalog: capabilities)
        let body = Command(requestId: requestId, targetId: nil, prompt: text, version: session.version,
                           model: model, reasoningEffort: reasoningEffort, attempt: attempt, attachmentIds: ids)
        let result = try await send("/code/sessions/\(codeSessionSegment(session.id))/queue", body: body, session: session)
        guard result.supersedes(session),
              result.targetId.map({ Data($0.utf8) }) == session.targetId.map({ Data($0.utf8) })
        else { throw NetworkError.invalidResponse }
        // An idempotent replay returns the latest task, which may have
        // consumed this queue slot and advanced to a different attempt.
        if result.state == "running", result.attempt == attempt {
            guard result.queuedPrompt?.utf8.elementsEqual(text.utf8) == true,
                  result.queuedAttachments?.map(\.id) ?? [] == (ids ?? []),
                  (result.queuedModel ?? result.model).utf8.elementsEqual((model ?? session.model).utf8)
            else { throw NetworkError.invalidResponse }
        }
        return result
    }

    public func stop(_ session: CodeSession, requestId: UUID) async throws -> CodeSession {
        guard session.canStop else { throw NetworkError.invalidResponse }
        return try await send("/code/sessions/\(codeSessionSegment(session.id))/stop",
                              body: Command(requestId: requestId, targetId: nil, prompt: nil,
                                            version: session.version, attempt: session.attempt),
                              session: session)
    }

    public func issuePairing() async throws -> CodePairing {
        try verify()
        let pair: CodePairing = try await api.requestJSON("/code/pairings", method: .POST, payload: [String: String]())
        try verify()
        return pair
    }

    /// Pairing and the aggregate capabilities list are separate checks. A
    /// paired token can exist even if none of its targets allows editing.
    public func allowsReview(_ action: CodeAction, on session: CodeSession, capabilities: CodeCapabilities) -> Bool {
        guard capabilities.allows(action, for: session) else { return false }
        if action.requiresPairing { return isPaired }
        if isPaired && (action == .draft || (action == .push && session.github == true)) { return false }
        return true
    }

    public func act(_ action: CodeAction, on session: CodeSession, capabilities: CodeCapabilities,
                    body: String? = nil, path: String? = nil, line: Int? = nil, requestId: UUID) async throws -> CodeSession {
        struct Decision: Encodable {
            let requestId: UUID
            let version: Int
            let revision: String
            let action: CodeAction
            let body: String?
            let path: String?
            let line: Int?
        }
        guard allowsReview(action, on: session, capabilities: capabilities), let revision = action.revision(for: session),
              action.accepts(body: body),
              (path == nil && line == nil) || (action == .comment && path?.isEmpty == false && (line ?? 1) > 0)
        else { throw NetworkError.invalidResponse }
        let choice = Decision(requestId: requestId, version: session.version, revision: revision, action: action,
                              body: body, path: path, line: line)
        return try await send("/code/sessions/\(codeSessionSegment(session.id))/actions", body: choice, session: session)
    }

    /// Resume an approved check using the exact server-issued idempotency key.
    public func rerunLinkedCheck(_ check: CodeProjects.LinkedCheck, on session: CodeSession,
                                 capabilities: CodeCapabilities) async throws -> CodeSession {
        guard capabilities.linkedChecks == true else { throw NetworkError.invalidResponse }
        return try await submitCheck(check, on: session, capabilities: capabilities)
    }

    /// Reuse the exact approved request ID for one unchanged review in a saved group.
    public func rerunBatchCheck(
        _ check: CodeProjects.LinkedCheck, on session: CodeSession, capabilities: CodeCapabilities
    ) async throws -> CodeSession {
        guard CodeProjects.CheckReview(session, capabilities: capabilities) != nil else {
            throw NetworkError.invalidResponse
        }
        return try await submitCheck(check, on: session, capabilities: capabilities)
    }

    private func submitCheck(
        _ check: CodeProjects.LinkedCheck, on session: CodeSession, capabilities: CodeCapabilities
    ) async throws -> CodeSession {
        guard isPaired, capabilities.allows(.rerun, for: session),
              capabilities.targets.contains(where: { $0.id == session.targetId }),
              check.matches(session), UUID(uuidString: check.requestId) != nil, session.queuedPrompt?.isEmpty != false
        else { throw NetworkError.invalidResponse }
        let result = try await send(
            "/code/sessions/\(codeSessionSegment(session.id))/actions",
            body: LinkedCheckRequest(check), session: session)
        guard result.targetId == session.targetId else { throw NetworkError.invalidResponse }
        return result
    }

    struct LinkedCheckRequest: Encodable {
        let requestId: String
        let version: Int
        let revision: String
        let action = CodeAction.rerun

        init(_ check: CodeProjects.LinkedCheck) {
            requestId = check.requestId
            version = check.version
            revision = check.revision
        }
    }

    private func check(_ effort: CodeReasoning?, model: String?, capabilities: CodeCapabilities?) throws {
        guard let effort else { return }
        guard let model, capabilities?.supports(effort, for: model) == true else {
            throw NetworkError.invalidResponse
        }
    }

    private struct Command: Encodable {
        let requestId: UUID
        let targetId: String?
        let prompt: String?
        let version: Int?
        var model: String? = nil
        var reasoningEffort: CodeReasoning? = nil
        var expectedBase: String? = nil
        var allowDebug: Bool? = nil
        var permissions: CodeSession.Permissions? = nil
        var attempt: String? = nil
        var attachmentIds: [String]? = nil
        var delegation: CodeDelegation? = nil
        var agentEdits: Bool? = nil
        var agentWorkspace: CodeAgentWorkspace? = nil
    }

    private func send(_ path: String, body: some Encodable, session: CodeSession? = nil) async throws -> CodeSession {
        try verify()
        try await prepareWrite()
        try Task.checkCancellation()
        try verify()
        // The Code host fingerprints the JSON object in wire order.
        // Keep retries deterministic without changing the shared client encoder.
        let encoder = JSONEncoder()
        encoder.outputFormatting = .sortedKeys
        let result: CodeSession
        do {
            result = try await api.requestJSON(path, method: .POST, body: encoder.encode(body))
        } catch let problem as NetworkError {
            if let command = body as? Command, command.attachmentIds != nil {
                switch problem {
                case .httpError(413, _), .httpError(415, _), .httpError(422, _),
                     .apiError(413, _, _), .apiError(415, _, _), .apiError(422, _, _):
                    throw CodeAttachmentError.refused
                default: break
                }
            }
            throw problem
        }
        guard result.version >= (session?.version ?? 1) else { throw NetworkError.invalidResponse }
        return try checked(result, id: session?.id)
    }

    func checked(_ session: CodeSession, id: String? = nil) throws -> CodeSession {
        try verify()
        guard session.version > 0, id == nil || session.id == id else { throw NetworkError.invalidResponse }
        let offset = session.firstTurnIndex
        guard offset >= 0, (session.history?.count ?? 0) <= Int.max - offset,
              session.turnCount >= offset + (session.history?.count ?? 0) else {
            throw NetworkError.invalidResponse
        }
        _ = try codeSessionSegment(session.id)
        return session
    }
}
