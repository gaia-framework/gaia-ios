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

    /// The Assistant owns authorization. No token, redirect, query or API prefix crosses into the browser.
    public var githubSettingsURL: URL? {
        guard var url = URLComponents(string: api.apiRoot),
              let host = url.host, !host.isEmpty, url.user == nil, url.password == nil,
              url.scheme == "https" || (url.scheme == "http" && ["localhost", "127.0.0.1", "[::1]"].contains(host))
        else { return nil }
        url.path = ["", "integrations", "github"].joined(separator: "/")
        url.query = nil
        url.fragment = nil
        return url.url
    }

    public init(api: GaiaClient) {
        self.init(api: api, isPaired: false)
    }

    init(
        api: GaiaClient,
        isPaired: Bool,
        prepareWrite: @escaping @Sendable () async throws -> Void = { /* Only paired clients renew a lease. */ }
    ) {
        self.api = api
        self.isPaired = isPaired
        self.prepareWrite = prepareWrite
        verify = api.captureSession() ?? { /* Static credentials have no session to recheck. */ }
    }

    public func capabilities() async throws -> CodeCapabilities {
        try verify()
        let result: CodeCapabilities = try await api.requestJSON(CodeRoute.capabilities.path)
        try verify()
        guard Set(result.targets.map(\.id)).count == result.targets.count else { throw NetworkError.invalidResponse }
        return result
    }

    public func detail(id: String) async throws -> CodeSession {
        try verify()
        let session: CodeSession = try await api.requestJSON("\(CodeRoute.sessions.path)/\(codeSessionSegment(id))")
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
            "\(CodeRoute.sessions.path)/\(codeSessionSegment(id))/history", queryItems: [query])
        try Task.checkCancellation()
        try verify()
        try page.validate(before: before, start: start)
        return page
    }

    public func activityDetail(sessionID: String, entry: CodeSession.Activity.Entry) async throws -> CodeSession.Activity.Detail {
        try verify()
        guard let id = entry.detailID else { throw NetworkError.invalidResponse }
        let result: CodeSession.Activity.Detail = try await api.requestJSON(
            "\(CodeRoute.sessions.path)/\(codeSessionSegment(sessionID))/activity/\(id.uuidString.lowercased())")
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
        let result: Result = try await api.requestJSON("\(CodeRoute.sessions.path)/\(codeSessionSegment(session.id))/freshness")
        try verify()
        guard result.version == session.version else { return .newerVersion }
        return result.current ? .current : .changed
    }

    public func inspect(_ target: CodeCapabilities.Target, baseBranch: String? = nil) async throws -> Checkout {
        try verify()
        guard target.local == true else { throw NetworkError.invalidResponse }
        var query = [URLQueryItem(name: "target", value: target.id)]
        if let baseBranch, !baseBranch.utf8.elementsEqual(target.branch.utf8) {
            guard !baseBranch.isEmpty else { throw NetworkError.invalidResponse }
            query.append(.init(name: "baseBranch", value: baseBranch))
        }
        let result: Checkout = try await api.requestJSON(CodeRoute.repositoryStatus.path, queryItems: query)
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
              capabilities.target(id: target) != nil,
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
        let path = "\(CodeRoute.sessions.path)/\(try codeSessionSegment(session.id))/permissions"
        let result = try await send(path, body: Revocation(permissions: .init(), version: session.version),
                                    session: session)
        guard result.version > session.version, result.permissions?.active != true,
              session.targetId.map({ Data($0.utf8) }) == result.targetId.map({ Data($0.utf8) })
        else { throw NetworkError.invalidResponse }
        return result
    }

    public func create(
        targetId: String, prompt: String, options: CodeTurnOptions = .init(),
        workspace: CodeTaskWorkspace = .init(), capabilities: CodeCapabilities? = nil,
        requestId: UUID, attachments: [CodeAttachmentFile] = []
    ) async throws -> CodeSession {
        let chat = options.newTaskChat
        if let chat {
            guard !isPaired, let capabilities, capabilities.permits(workspace, on: targetId),
                  chat.draftID == nil || capabilities.chatDelegation == true,
                  workspace.additionalTargetIds?.isEmpty != false,
                  let model = options.model ?? capabilities.model,
                  capabilities.selectableModels.contains(model) || (capabilities.selectableModels.isEmpty && model == capabilities.model)
            else { throw NetworkError.invalidResponse }
        }
        if workspace.branchName != nil || workspace.baseBranch != nil || workspace.accessMode != nil
            || workspace.additionalTargetIds != nil || capabilities?.target(id: targetId)?.accessModes != nil {
            guard capabilities?.permits(workspace, on: targetId) == true else { throw NetworkError.invalidResponse }
        }
        if workspace.accessMode == .full && !isPaired { throw NetworkError.invalidResponse }
        if workspace.accessMode == .read, options.allowDebug || options.permissions?.active == true {
            throw NetworkError.invalidResponse
        }
        if let delegation = workspace.delegation, capabilities?.supportedDelegation.contains(delegation) != true {
            throw NetworkError.invalidResponse
        }
        if let selected = workspace.agentWorkspace,
           capabilities?.agentWorkspaces(targetID: targetId, delegation: workspace.delegation).contains(selected) != true {
            throw NetworkError.invalidResponse
        }
        if options.allowDebug, !isPaired || capabilities?.allowsAgentDebug(targetId: targetId) != true {
            throw NetworkError.invalidResponse
        }
        let model = options.model ?? capabilities?.model
        try check(options.reasoningEffort, model: model, capabilities: capabilities)
        let scope = try allowedPermissions(
            options.permissions, for: targetId, capabilities: capabilities, allowDebug: options.allowDebug)
        let ids = try await uploadAttachments(attachments, prompt: prompt, model: model, catalog: capabilities)
        let body = Command(
            requestId: chat?.draftID.map { "draft-" + $0 } ?? requestId.uuidString,
            targetId: targetId, prompt: prompt, version: nil, origin: chat?.origin,
            model: chat == nil ? options.model : model,
            reasoningEffort: options.reasoningEffort, expectedBase: workspace.expectedBase,
            branchName: workspace.branchName, baseBranch: workspace.baseBranch, accessMode: workspace.accessMode,
            additionalTargetIds: chat == nil ? workspace.additionalTargetIds : [],
            allowDebug: options.allowDebug ? true : nil, permissions: scope, attachmentIds: ids,
            delegation: workspace.delegation, agentEdits: workspace.agentWorkspace == nil ? nil : true,
            agentWorkspace: workspace.agentWorkspace)
        let task = try await send(CodeRoute.sessions.path, body: body)
        if let chat {
            // Detail receipts can omit origin. A list refresh confirms the binding.
            guard task.targetId?.utf8.elementsEqual(targetId.utf8) == true,
                  task.origin?.utf8.elementsEqual(chat.origin.utf8) != false,
                  task.draftId == nil || task.draftId == chat.draftID else { throw NetworkError.invalidResponse }
        }
        return task
    }

    /// Text-only sessions carry no repository, delegation or device grant.
    public func startChat(prompt: String, options: CodeTurnOptions = .init(),
                          capabilities: CodeCapabilities, requestId: UUID) async throws -> CodeSession {
        guard capabilities.allowsChat, !options.allowDebug, options.permissions == nil,
              !prompt.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
              options.model.map(capabilities.selectableModels.contains) ?? true else {
            throw NetworkError.invalidResponse
        }
        try check(options.reasoningEffort, model: options.model ?? capabilities.model, capabilities: capabilities)
        let body = Command(requestId: requestId.uuidString, targetId: nil, prompt: prompt, version: nil, chatOnly: true,
                           model: options.model, reasoningEffort: options.reasoningEffort)
        let result = try await send(CodeRoute.sessions.path, body: body)
        guard result.isChat else { throw NetworkError.invalidResponse }
        return result
    }

    /// Binding a chat is a deliberate, versioned transition. A subsequent turn cannot retarget it.
    public func attach(_ session: CodeSession, targetId: String, prompt: String,
                       workspace: CodeTaskWorkspace, capabilities: CodeCapabilities,
                       requestId: UUID) async throws -> CodeSession {
        guard session.isChat, session.canContinue, capabilities.allowsChat,
              let target = capabilities.target(id: targetId), targetId != "@chat",
              capabilities.permits(workspace, on: targetId), workspace.accessMode != .full || isPaired,
              workspace.agentWorkspace == nil, workspace.delegation == nil,
              target.local != true || workspace.expectedBase?.isEmpty == false,
              !prompt.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            throw NetworkError.invalidResponse
        }
        let body = Command(requestId: requestId.uuidString, targetId: targetId, prompt: prompt, version: session.version,
                           expectedBase: workspace.expectedBase, branchName: workspace.branchName,
                           baseBranch: workspace.baseBranch, accessMode: workspace.accessMode,
                           additionalTargetIds: workspace.additionalTargetIds)
        let result = try await send("\(CodeRoute.sessions.path)/\(codeSessionSegment(session.id))/turns",
                                    body: body, session: session)
        guard result.version > session.version, result.chatOnly != true,
              result.targetId?.utf8.elementsEqual(targetId.utf8) == true else { throw NetworkError.invalidResponse }
        return result
    }

    public func turn(
        _ session: CodeSession, prompt: String, options: CodeTurnOptions = .init(),
        capabilities: CodeCapabilities? = nil, requestId: UUID, attachments: [CodeAttachmentFile] = []
    ) async throws -> CodeSession {
        guard session.canContinue else { throw NetworkError.invalidResponse }
        if session.chatOnly == true {
            guard session.isChat, capabilities?.allowsChat == true, attachments.isEmpty,
                  !options.allowDebug, options.permissions?.active != true else { throw NetworkError.invalidResponse }
        }
        if let selected = options.model, capabilities?.selectableTurnModels.contains(selected) != true {
            throw NetworkError.invalidResponse
        }
        if options.allowDebug,
           !isPaired || capabilities?.allowsAgentDebug(targetId: session.targetId, task: session) != true {
            throw NetworkError.invalidResponse
        }
        let model = options.model ?? session.model
        try check(options.reasoningEffort, model: model, capabilities: capabilities)
        let scope = try allowedPermissions(
            options.permissions, for: session.targetId, task: session,
            capabilities: capabilities, allowDebug: options.allowDebug)
        let ids = try await uploadAttachments(attachments, prompt: prompt, model: model, catalog: capabilities)
        let body = Command(
            requestId: requestId.uuidString, targetId: nil, prompt: prompt, version: session.version, model: options.model,
            reasoningEffort: options.reasoningEffort, allowDebug: options.allowDebug ? true : nil,
            permissions: scope, attachmentIds: ids,
            githubHead: !session.isChat && isPaired && options.directComposer ? session.githubChatHead : nil)
        let result = try await send("\(CodeRoute.sessions.path)/\(codeSessionSegment(session.id))/turns", body: body, session: session)
        guard session.isChat == result.isChat else { throw NetworkError.invalidResponse }
        return result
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
        let path = "\(CodeRoute.sessions.path)/\(try codeSessionSegment(session.id))/answer"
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
        let path = "\(CodeRoute.sessions.path)/\(try codeSessionSegment(session.id))/answer"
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
        let path = "\(CodeRoute.sessions.path)/\(try codeSessionSegment(session.id))/approval"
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
        let path = "\(CodeRoute.sessions.path)/\(try codeSessionSegment(session.id))/rename"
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
        let body = Command(requestId: requestId.uuidString, targetId: nil, prompt: text, version: nil, attempt: attempt)
        let result = try await send("\(CodeRoute.sessions.path)/\(codeSessionSegment(session.id))/steer", body: body, session: session)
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
        let body = Command(requestId: requestId.uuidString, targetId: nil, prompt: text, version: session.version,
                           model: model, reasoningEffort: reasoningEffort, attempt: attempt, attachmentIds: ids)
        let result = try await send("\(CodeRoute.sessions.path)/\(codeSessionSegment(session.id))/queue", body: body, session: session)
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
        return try await send("\(CodeRoute.sessions.path)/\(codeSessionSegment(session.id))/stop",
                              body: Command(requestId: requestId.uuidString, targetId: nil, prompt: nil,
                                            version: session.version, attempt: session.attempt),
                              session: session)
    }

    public func issuePairing() async throws -> CodePairing {
        try verify()
        let pair: CodePairing = try await api.requestJSON(CodeRoute.pairings.path, method: .POST, payload: [String: String]())
        try verify()
        return pair
    }

    /// Pairing and the aggregate capabilities list are separate checks. A
    /// paired token can exist even if none of its targets allows editing.
    public func allowsReview(_ action: CodeAction, on session: CodeSession, capabilities: CodeCapabilities) -> Bool {
        guard capabilities.allows(action, for: session) else { return false }
        if action.requiresPairing { return isPaired }
        if isPaired && action.publishes && session.github == true {
            return session.githubActions?.contains(action.rawValue) == true
        }
        return true
    }

    public func act(_ action: CodeAction, on session: CodeSession, capabilities: CodeCapabilities,
                    body: String? = nil, path: String? = nil, line: Int? = nil, requestId: UUID) async throws -> CodeSession {
        struct Decision: Encodable {
            let requestId: UUID
            let version: Int
            let revision: String
            let action: CodeAction
            let failureId: String?
            let body: String?
            let path: String?
            let line: Int?
        }
        guard allowsReview(action, on: session, capabilities: capabilities), let revision = action.revision(for: session),
              action.accepts(body: body, for: session),
              (path == nil && line == nil) || (action == .comment && path?.isEmpty == false && (line ?? 1) > 0)
        else { throw NetworkError.invalidResponse }
        let choice = Decision(requestId: requestId, version: session.version, revision: revision, action: action,
                              failureId: session.state == "failed" && action == .rerun ? session.currentFailure?.id : nil,
                              body: body, path: path, line: line)
        return try await send("\(CodeRoute.sessions.path)/\(codeSessionSegment(session.id))/actions", body: choice, session: session)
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
        guard isPaired, session.state == "review", capabilities.allows(.rerun, for: session),
              capabilities.target(id: session.targetId) != nil,
              check.matches(session), UUID(uuidString: check.requestId) != nil, session.queuedPrompt?.isEmpty != false
        else { throw NetworkError.invalidResponse }
        let result = try await send(
            "\(CodeRoute.sessions.path)/\(codeSessionSegment(session.id))/actions",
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
        let requestId: String
        let targetId: String?
        let prompt: String?
        let version: Int?
        var origin: String? = nil
        var chatOnly: Bool? = nil
        var model: String? = nil
        var reasoningEffort: CodeReasoning? = nil
        var expectedBase: String? = nil
        var branchName: String? = nil
        var baseBranch: String? = nil
        var accessMode: CodeTaskAccess? = nil
        var additionalTargetIds: [String]? = nil
        var allowDebug: Bool? = nil
        var permissions: CodeSession.Permissions? = nil
        var attempt: String? = nil
        var attachmentIds: [String]? = nil
        var delegation: CodeDelegation? = nil
        var agentEdits: Bool? = nil
        var agentWorkspace: CodeAgentWorkspace? = nil
        var githubHead: String? = nil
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
        guard session.version > 0, id?.utf8.elementsEqual(session.id.utf8) != false else { throw NetworkError.invalidResponse }
        if let tasks = session.relatedTasks {
            guard tasks.count <= 16, Set(tasks.map(\.id)).count == tasks.count,
                  tasks.allSatisfy({ $0.id != session.id && !$0.targetId.isEmpty && $0.version > 0 })
            else { throw NetworkError.invalidResponse }
            for task in tasks { _ = try codeSessionSegment(task.id) }
        }
        let offset = session.firstTurnIndex
        guard offset >= 0, (session.history?.count ?? 0) <= Int.max - offset,
              session.turnCount >= offset + (session.history?.count ?? 0) else {
            throw NetworkError.invalidResponse
        }
        _ = try codeSessionSegment(session.id)
        return session
    }
}
