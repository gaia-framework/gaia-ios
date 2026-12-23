import GaiaSDK
import Foundation

struct SendRunChatMessageOptions: Sendable {
    let videoUnderstanding: VideoUnderstandingOptions?
    let audioUnderstanding: AudioUnderstandingOptions?
    let fastMode: Bool?
    var imageEditSelection: ImageEditSelection?
    let model: String?
    let images: [RunContentItem]
    let instructions: String?
    let tools: [String]
    let computerId: String?
    let workspaceIds: [String]?
    let providerStreamingEnabled: Bool?

    init(
        model: String? = nil,
        images: [RunContentItem] = [],
        instructions: String? = nil,
        tools: [String] = [],
        providerStreamingEnabled: Bool? = nil,
        computerId: String? = nil,
        workspaceIds: [String]? = nil,
        imageEditSelection: ImageEditSelection? = nil,
        videoUnderstanding: VideoUnderstandingOptions? = nil,
        audioUnderstanding: AudioUnderstandingOptions? = nil,
        fastMode: Bool? = nil
    ) {
        self.videoUnderstanding = videoUnderstanding
        self.audioUnderstanding = audioUnderstanding
        self.fastMode = fastMode == true ? true : nil
        self.computerId = computerId
        self.workspaceIds = workspaceIds
        self.imageEditSelection = imageEditSelection
        self.model = model
        self.images = images
        self.instructions = instructions
        self.tools = tools
        self.providerStreamingEnabled = providerStreamingEnabled
    }
}

struct RunStreamHandlers {
    var onRunCreated: (@MainActor (CreateRunResponse) async -> Void)?
    var onMessageDelta: (@MainActor (String, RunContentItem?) async -> Void)?
    var onIntermediateMessageDelta: (@MainActor (String, RunContentItem?) async -> Void)?
    var onReasoningDelta: (@MainActor (String) async -> Void)?
    var onReasoningDone: (@MainActor (String, RunContentItem?) async -> Void)?
    var onToolInvocationUpdated: (@MainActor (RunContentItem) async -> Void)?
    var onMessageCompleted: (@MainActor (String?, [RunContentItem]?) async -> Void)?
    var onApprovalRequired: (@MainActor (PendingRunApproval) async -> Void)?
    var onApprovalApproved: (@MainActor (String) async -> Void)?
    var onApprovalRejected: (@MainActor (String) async -> Void)?
    var onRunCompleted: (@MainActor () async -> Void)?
    var onRunCancelled: (@MainActor () async -> Void)?
    var onRunFailed: (@MainActor (String?) async -> Void)?
    var onRunPaused: (@MainActor (RunExecutionPause) async -> Void)?
}

protocol RunStatusServing {
    func listConversationRuns(conversationId: String) async throws -> [RunDTO]
    func getRun(_ runId: String) async throws -> RunDTO
}

protocol RunServing {
    func findLatestActiveRun(conversationId: String) async throws -> RunDTO?
    func getRunRecovery(_ runId: String) async throws -> RunRecoveryResponse
    func approveRunApproval(_ runId: String, approvalRequestId: String) async throws
    func rejectRunApproval(_ runId: String, approvalRequestId: String) async throws
    func cancelRun(_ runId: String) async throws
    func continueRunFromRecovery(snapshot: RunRecoveryResponse, handlers: RunStreamHandlers) async throws -> RunChatStreamResponse
    func sendMessageWithRunStream(message: String, conversationId: String, options: SendRunChatMessageOptions, handlers: RunStreamHandlers) async throws -> RunChatStreamResponse
}

final class RunsService: RunsClient, RunServing, RunStatusServing, @unchecked Sendable {
    private let apiClient: APIClient
    private let pollingIntervalNanoseconds: UInt64 = 2_000_000_000
    private let sseRecoveryDelaysNanoseconds: [UInt64] = [750_000_000, 1_500_000_000]
    private let resultLookupDelaysNanoseconds: [UInt64] = [200_000_000, 400_000_000, 800_000_000, 1_200_000_000, 2_000_000_000]
    private let maxSseAttempts = 3

    init(apiClient: APIClient) {
        self.apiClient = apiClient
        super.init(apiClient: apiClient)
    }

    @MainActor lazy var experienceReporter = RunExperienceReporter(client: self)
    var authorizationGeneration: UUID? { apiClient.authorizationGeneration }
    func approvalDecisionScope() async throws -> VoiceApprovalDecisionScope { try await apiClient.approvalDecisionScope() }

    func sendMessageWithRunStream(
        message: String,
        conversationId: String,
        options: SendRunChatMessageOptions = .init(),
        handlers: RunStreamHandlers = .init()
    ) async throws -> RunChatStreamResponse {
        var request = CreateRunRequest(
            conversationId: conversationId,
            content: buildContent(message: message, images: options.images),
            model: options.model,
            instructions: options.instructions,
            tools: options.tools.isEmpty ? nil : options.tools.map { ToolReference(name: $0) },
            providerStreamingEnabled: options.providerStreamingEnabled,
            imageEditSelection: options.imageEditSelection,
            videoUnderstanding: options.videoUnderstanding,
            audioUnderstanding: options.audioUnderstanding,
            fastMode: options.fastMode
        )
        request.place(on: options.computerId, retaining: options.workspaceIds)
        let run = try await createRun(request)
        guard run.conversationId == conversationId, !run.runId.isEmpty else { throw NetworkError.invalidResponse }

        log("Created run", [
            "runId": run.runId,
            "conversationId": conversationId,
            "status": run.status.rawValue,
        ])

        await handlers.onRunCreated?(run)

        let stream = try await streamRunWithFallback(runId: run.runId, handlers: handlers)
        let finalStatus = finalStreamStatus(from: stream, fallbackStatus: .failed)
        log("Run stream finished", [
            "runId": run.runId,
            "terminalEvent": stream.terminalEvent ?? "nil",
            "finalStatus": finalStatus.rawValue,
            "resultMessageId": stream.resultMessageId ?? "nil",
            "assistantTextLength": String(stream.assistantText.count),
            "intermediateMessageCount": String(stream.content.filter { $0.type == "intermediate_text" }.count),
            "reasoningTextLength": String(stream.reasoningText.count),
        ])
        let result = finalStatus == .completed ? try await completedResult(runId: run.runId, stream: stream) : nil
        let content = Self.mergeContent(existing: stream.content, incoming: result?.message?.content.map(Self.runContentItem(from:)) ?? [])
        let assistantText = content
            .filter { $0.type == "text" }
            .compactMap(\ .text)
            .joined(separator: "\n")

        return RunChatStreamResponse(
            runId: run.runId,
            conversationId: conversationId,
            resultMessageId: result?.message?.id ?? stream.resultMessageId,
            content: content,
            text: assistantText.isEmpty ? stream.assistantText : assistantText,
            intermediateMessages: content.filter { $0.type == "intermediate_text" }.compactMap(\ .text),
            reasoningText: stream.reasoningText,
            finalStatus: finalStatus,
            result: result,
            terminalPayload: stream.terminalPayload,
            pendingApproval: stream.approvalRequired,
            webSources: MessageWebSources.matchingSnapshot(incoming: result?.message?.webSources,
                incomingMessageId: result?.message?.id, retained: stream.webSources, retainedMessageId: stream.resultMessageId),
            conversationSources: ConversationSource.matchingSnapshot(incoming: result?.message?.conversationSources,
                incomingMessageId: result?.message?.id ?? stream.resultMessageId,
                retained: stream.conversationSources, retainedMessageId: stream.resultMessageId),
            pause: stream.pause
        )
    }

    func continueRunFromRecovery(
        snapshot: RunRecoveryResponse,
        handlers: RunStreamHandlers = .init()
    ) async throws -> RunChatStreamResponse {
        let seedMessageId = snapshot.resultMessageId ?? snapshot.partialMessage?.messageId
        let seedReferences = ConversationSource.matchingSnapshot(
            incoming: nil, incomingMessageId: seedMessageId, retained: snapshot.partialMessage?.conversationSources,
            retainedMessageId: snapshot.partialMessage?.messageId)
        let seedSources = MessageWebSources.matchingSnapshot(
            incoming: nil, incomingMessageId: seedMessageId,
            retained: snapshot.partialMessage?.webSources, retainedMessageId: snapshot.partialMessage?.messageId
        )
        let stream: StreamRunEventsResult
        if let pause = RunExecutionPause.from(snapshot) {
            await handlers.onRunPaused?(pause)
            stream = StreamRunEventsResult(lastSequence: snapshot.latestSequence, terminalEvent: nil, terminalPayload: nil,
                approvalRequired: snapshot.pendingApproval, resultMessageId: seedMessageId,
                assistantText: Self.extractText(from: snapshot.partialMessage?.contentItems ?? []) ?? "",
                content: snapshot.partialMessage?.contentItems ?? [], reasoningText: "", webSources: seedSources,
                conversationSources: seedReferences, pause: pause)
        } else {
            stream = try await streamRunWithFallback(
                runId: snapshot.runId,
                handlers: handlers,
                after: snapshot.latestSequence,
                seedAssistantText: Self.extractText(from: snapshot.partialMessage?.contentItems ?? []) ?? "",
                seedContent: snapshot.partialMessage?.contentItems ?? [],
                seedReasoningText: "",
                seedResultMessageId: seedMessageId,
                seedWebSources: seedSources, seedReferences: seedReferences
            )
        }

        let finalStatus = finalStreamStatus(from: stream, fallbackStatus: mapRunStatus(snapshot.status))
        let result = finalStatus == .completed ? try await completedResult(runId: snapshot.runId, stream: stream) : nil
        let content = Self.mergeContent(existing: stream.content, incoming: result?.message?.content.map(Self.runContentItem(from:)) ?? [])
        let assistantText = content
            .filter { $0.type == "text" }
            .compactMap { $0.text }
            .joined(separator: "\n")

        return RunChatStreamResponse(
            runId: snapshot.runId,
            conversationId: snapshot.conversationId,
            resultMessageId: result?.message?.id ?? stream.resultMessageId,
            content: content,
            text: assistantText.isEmpty ? stream.assistantText : assistantText,
            intermediateMessages: content.filter { $0.type == "intermediate_text" }.compactMap { $0.text },
            reasoningText: stream.reasoningText,
            finalStatus: finalStatus,
            result: result,
            terminalPayload: stream.terminalPayload,
            pendingApproval: finalStatus == .waitingForApproval || finalStatus == .paused ? stream.approvalRequired : nil,
            webSources: MessageWebSources.matchingSnapshot(incoming: result?.message?.webSources,
                incomingMessageId: result?.message?.id, retained: stream.webSources, retainedMessageId: stream.resultMessageId),
            conversationSources: ConversationSource.matchingSnapshot(incoming: result?.message?.conversationSources,
                incomingMessageId: result?.message?.id ?? stream.resultMessageId,
                retained: stream.conversationSources, retainedMessageId: stream.resultMessageId),
            pause: stream.pause
        )
    }

    private func pollRunRecoveryUntilPausedOrTerminal(
        _ runId: String, seeded: StreamRunEventsResult, handlers: RunStreamHandlers
    ) async throws -> StreamRunEventsResult {
        var accumulator = seeded
        while true {
            try Task.checkCancellation()
            let snapshot = try await getRunRecovery(runId)
            try Task.checkCancellation()
            guard snapshot.runId == runId else { throw URLError(.badServerResponse) }
            // Recovery status and pending approval are read independently of the event cursor.
            // In particular, the backend's minimal recovery fallback uses latestSequence = 0.
            accumulator = try await applyPolledRecovery(snapshot, seeded: accumulator, handlers: handlers)
            if accumulator.terminalEvent != nil || accumulator.approvalRequired != nil || accumulator.pause != nil { return accumulator }
            try await Task.sleep(nanoseconds: pollingIntervalNanoseconds)
        }
    }

    private func applyPolledRecovery(
        _ snapshot: RunRecoveryResponse, seeded: StreamRunEventsResult, handlers: RunStreamHandlers
    ) async throws -> StreamRunEventsResult {
        let snapshotContent = snapshot.partialMessage?.contentItems ?? []
        let isOlderProjection = snapshot.latestSequence < (seeded.lastSequence ?? 0)
        // Tool updates merge monotonically; older text/media projections must not replace
        // content already received over SSE. Lifecycle metadata still needs to be observed.
        let incoming = isOlderProjection
            ? seeded.content + snapshotContent.filter { $0.type == "tool_invocation" } : snapshotContent
        let content = Self.mergeContent(existing: seeded.content, incoming: incoming)

        for item in content where item.type == "tool_invocation" && !seeded.content.contains(item) {
            try Task.checkCancellation()
            await handlers.onToolInvocationUpdated?(item)
        }
        try Task.checkCancellation()
        let terminalEvent = statusToTerminalEvent(snapshot.status)
        let pendingApproval = terminalEvent == nil
            ? unresolvedPolledApproval(snapshot.pendingApproval, snapshotContent: snapshotContent, mergedContent: content) : nil
        let terminalPayload = terminalEvent == nil ? nil : makeTerminalPayload(from: snapshot)
        switch snapshot.status {
        case .completed: await handlers.onRunCompleted?()
        case .cancelled: await handlers.onRunCancelled?()
        case .failed: await handlers.onRunFailed?(failureMessage(from: terminalPayload))
        case .queued, .running:
            if let pendingApproval { await handlers.onApprovalRequired?(pendingApproval) }
        }
        let pause = RunExecutionPause.from(snapshot)
        if let pause { await handlers.onRunPaused?(pause) }
        return StreamRunEventsResult(
            lastSequence: max(snapshot.latestSequence, seeded.lastSequence ?? 0),
            terminalEvent: terminalEvent, terminalPayload: terminalPayload,
            approvalRequired: pendingApproval, resultMessageId: snapshot.resultMessageId ?? (isOlderProjection ? nil : snapshot.partialMessage?.messageId) ?? seeded.resultMessageId,
            assistantText: Self.extractText(from: content) ?? seeded.assistantText,
            content: content, reasoningText: seeded.reasoningText,
            webSources: recoverySources(snapshot, retaining: seeded, older: isOlderProjection),
            conversationSources: recoveryReferences(snapshot, retaining: seeded, older: isOlderProjection), pause: pause
        )
    }

    private func unresolvedPolledApproval(
        _ approval: PendingRunApproval?, snapshotContent: [RunContentItem], mergedContent: [RunContentItem]
    ) -> PendingRunApproval? {
        guard let approval, approval.status == .pending else { return nil }
        // Suppress an older approval only with matching invocation evidence for every gated
        // call. Provider call IDs are not necessarily the canonical invocation IDs.
        let gatedItems = snapshotContent.filter {
            $0.type == "tool_invocation" && $0.pendingApproval?.approvalRequestId == approval.approvalRequestId
        }
        guard !gatedItems.isEmpty, gatedItems.count == approval.gatedToolCalls.count else { return approval }
        let resolved = gatedItems.allSatisfy { gated in
            mergedContent.contains { item in
                ChatMessage.isSameToolInvocation(MessageContentItem(runContentItem: gated), MessageContentItem(runContentItem: item))
                    && ["approved", "executing", "running", "completed", "failed", "rejected", "denied", "cancelled"].contains(item.status ?? "")
            }
        }
        return resolved ? nil : approval
    }

    private func streamRunWithFallback(
        runId: String,
        handlers: RunStreamHandlers,
        after: Int? = nil,
        seedAssistantText: String = "",
        seedContent: [RunContentItem] = [],
        seedReasoningText: String = "",
        seedResultMessageId: String? = nil,
        seedWebSources: MessageWebSources? = nil,
        seedReferences: [ConversationSource]? = nil
    ) async throws -> StreamRunEventsResult {
        var accumulator = StreamRunEventsResult(
            lastSequence: after,
            terminalEvent: nil,
            terminalPayload: nil,
            approvalRequired: nil,
            resultMessageId: seedResultMessageId,
            assistantText: seedAssistantText,
            content: seedContent,
            reasoningText: seedReasoningText,
            webSources: seedWebSources, conversationSources: seedReferences
        )

        for attempt in 1...maxSseAttempts {
            try Task.checkCancellation()
            do {
                let stream = try await streamRunEvents(runId, after: accumulator.lastSequence, seeded: accumulator, handlers: handlers)

                if stream.terminalEvent != nil || stream.approvalRequired != nil || stream.pause != nil {
                    return stream
                }

                if let recovery = try? await getRunRecovery(runId),
                   let pendingApproval = recovery.pendingApproval {
                    await handlers.onApprovalRequired?(pendingApproval)
                    return StreamRunEventsResult(
                        lastSequence: recovery.latestSequence,
                        terminalEvent: nil,
                        terminalPayload: nil,
                        approvalRequired: pendingApproval,
                        resultMessageId: recovery.resultMessageId ?? recovery.partialMessage?.messageId ?? stream.resultMessageId,
                        assistantText: Self.extractText(from: recovery.partialMessage?.contentItems ?? []) ?? stream.assistantText,
                        content: recovery.partialMessage?.contentItems ?? stream.content,
                        reasoningText: stream.reasoningText,
                        webSources: recoverySources(recovery, retaining: stream),
                        conversationSources: recoveryReferences(recovery, retaining: stream)
                    )
                }

                accumulator = stream
            } catch {
                try Task.checkCancellation()
                log("Run stream attempt failed", [
                    "runId": runId,
                    "attempt": String(attempt),
                    "error": error.localizedDescription,
                ])
                let run = try? await getRun(runId)
                if let run, run.status == .completed || run.status == .cancelled || run.status == .failed {
                    let terminalPayload = makeTerminalPayload(from: run)
                    if run.status == .failed {
                        await handlers.onRunFailed?(failureMessage(from: run))
                    } else if run.status == .cancelled {
                        await handlers.onRunCancelled?()
                    } else if run.status == .completed {
                        await handlers.onRunCompleted?()
                    }

                    log("Observed terminal run state during fallback", [
                        "runId": runId,
                        "status": run.status.rawValue,
                        "statusDetail": run.statusDetail ?? "nil",
                        "errorMessage": run.errorMessage ?? "nil",
                        "resultMessageId": run.resultMessageId ?? "nil",
                    ])

                    return StreamRunEventsResult(
                        lastSequence: accumulator.lastSequence,
                        terminalEvent: statusToTerminalEvent(run.status),
                        terminalPayload: terminalPayload,
                        approvalRequired: nil,
                        resultMessageId: run.resultMessageId ?? accumulator.resultMessageId,
                        assistantText: accumulator.assistantText,
                        content: accumulator.content,
                        reasoningText: accumulator.reasoningText,
                        webSources: MessageWebSources.matchingSnapshot(incoming: nil, incomingMessageId: run.resultMessageId,
                            retained: accumulator.webSources, retainedMessageId: accumulator.resultMessageId),
                        conversationSources: ConversationSource.matchingSnapshot(incoming: nil,
                            incomingMessageId: run.resultMessageId ?? accumulator.resultMessageId,
                            retained: accumulator.conversationSources, retainedMessageId: accumulator.resultMessageId)
                    )
                }

                if let recovery = try? await getRunRecovery(runId),
                   let pendingApproval = recovery.pendingApproval {
                    await handlers.onApprovalRequired?(pendingApproval)
                    return StreamRunEventsResult(
                        lastSequence: recovery.latestSequence,
                        terminalEvent: nil,
                        terminalPayload: nil,
                        approvalRequired: pendingApproval,
                        resultMessageId: recovery.resultMessageId ?? recovery.partialMessage?.messageId ?? accumulator.resultMessageId,
                        assistantText: Self.extractText(from: recovery.partialMessage?.contentItems ?? []) ?? accumulator.assistantText,
                        content: recovery.partialMessage?.contentItems ?? accumulator.content,
                        reasoningText: accumulator.reasoningText,
                        webSources: recoverySources(recovery, retaining: accumulator),
                        conversationSources: recoveryReferences(recovery, retaining: accumulator)
                    )
                }

                if attempt < maxSseAttempts {
                    try await Task.sleep(nanoseconds: sseRecoveryDelaysNanoseconds[min(attempt - 1, sseRecoveryDelaysNanoseconds.count - 1)])
                }
            }
        }

        return try await pollRunRecoveryUntilPausedOrTerminal(runId, seeded: accumulator, handlers: handlers)
    }

    private func streamRunEvents(
        _ runId: String,
        after: Int?,
        seeded: StreamRunEventsResult,
        handlers: RunStreamHandlers
    ) async throws -> StreamRunEventsResult {
        var lastSequence = seeded.lastSequence
        var terminalEvent = seeded.terminalEvent
        var pause = seeded.pause
        var terminalPayload = seeded.terminalPayload
        var approvalRequired = seeded.approvalRequired
        var resultMessageId = seeded.resultMessageId
        var assistantText = seeded.assistantText
        var content = seeded.content
        var activeTextContentItemId = content.first(where: { $0.type == "text" })?.contentItemId
        var activeIntermediateMessage = ""
        var activeIntermediateContentItemId: String?
        var reasoningText = seeded.reasoningText
        var savedMessage = seeded.message
        var webSources = seeded.webSources
        var references = seeded.conversationSources

        func currentContent() -> [RunContentItem] {
            let trimmedActive = activeIntermediateMessage.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !trimmedActive.isEmpty else {
                return content
            }

            return upsertContentItem(
                content,
                with: RunContentItem(type: "intermediate_text", text: trimmedActive, contentItemId: activeIntermediateContentItemId)
            )
        }

        func handleEvent(_ parsed: RunEvent) async {
            guard !Task.isCancelled, terminalEvent == nil, let eventName = parsed.event else {
                return
            }

            if let sequence = parsed.sequence, let lastSequence, sequence <= lastSequence { return }

            lastSequence = parsed.sequence ?? lastSequence
            let payload = parsed.data
            log("Run SSE event", [
                "runId": runId,
                "event": eventName,
                "sequence": parsed.sequence.map(String.init) ?? "nil",
            ])

            switch eventName {
            case "message.delta":
                if let delta = payload?.objectValue?["delta"]?.stringValue {
                    activeTextContentItemId = payload?.objectValue?["contentItemId"]?.stringValue ?? activeTextContentItemId
                    assistantText += delta
                    let textItem = RunContentItem(type: "text", text: assistantText, contentItemId: activeTextContentItemId)
                    content = upsertContentItem(content, with: textItem)
                    await handlers.onMessageDelta?(delta, textItem)
                }
            case "message.intermediate.delta":
                if let delta = payload?.objectValue?["delta"]?.stringValue {
                    activeIntermediateMessage += delta
                    activeIntermediateContentItemId = payload?.objectValue?["contentItemId"]?.stringValue ?? activeIntermediateContentItemId
                    let intermediateItem = RunContentItem(
                        type: "intermediate_text",
                        text: payload?.objectValue?["text"]?.stringValue ?? activeIntermediateMessage,
                        contentItemId: activeIntermediateContentItemId
                    )
                    content = upsertContentItem(content, with: intermediateItem)
                    await handlers.onIntermediateMessageDelta?(delta, intermediateItem)
                }
            case "message.intermediate.completed":
                let messagePayload = payload?.objectValue?["message"]
                let extractedIntermediateItems = decodeContentItems(fromMessagePayload: messagePayload).filter { $0.type == "intermediate_text" }
                if !extractedIntermediateItems.isEmpty {
                    for item in extractedIntermediateItems {
                        content = upsertContentItem(content, with: item)
                    }
                    activeIntermediateMessage = ""
                    activeIntermediateContentItemId = nil
                }
            case "message.reasoning_text.delta":
                if let delta = payload?.objectValue?["delta"]?.stringValue {
                    reasoningText += delta
                    await handlers.onReasoningDelta?(delta)
                }
            case "message.reasoning_text.done":
                if let text = payload?.objectValue?["text"]?.stringValue,
                   !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                    reasoningText = ""
                    let reasoningItem = RunContentItem(
                        type: "reasoning_text",
                        text: text,
                        contentItemId: payload?.objectValue?["contentItemId"]?.stringValue
                    )
                    content = upsertContentItem(content, with: reasoningItem)
                    await handlers.onReasoningDone?(text, reasoningItem)
                }
            case "message.tool_invocation.updated":
                if let toolInvocation = decodeRunContentItem(from: payload?.objectValue?["toolInvocation"]),
                   toolInvocation.type == "tool_invocation" {
                    content = upsertContentItem(content, with: toolInvocation)
                    await handlers.onToolInvocationUpdated?(toolInvocation)
                }
            case "message.completed":
                let messagePayload = payload?.objectValue?["message"]
                let messageId = messagePayload?.objectValue?["id"]?.stringValue
                let incomingSources = decodeSavedSources(from: messagePayload)
                let data = messagePayload?.objectValue?["conversationSources"].flatMap { try? JSONEncoder().encode($0) }
                references = ConversationSource.matchingSnapshot(
                    incoming: data.flatMap { try? JSONDecoder().decode([ConversationSource].self, from: $0) },
                    incomingMessageId: messageId, retained: references, retainedMessageId: resultMessageId)
                webSources = MessageWebSources.matchingSnapshot(incoming: incomingSources, incomingMessageId: messageId,
                    retained: webSources, retainedMessageId: resultMessageId)
                resultMessageId = messageId ?? resultMessageId

                let extractedContent = decodeContentItems(fromMessagePayload: messagePayload)
                if !extractedContent.isEmpty {
                    content = Self.mergeContent(existing: content, incoming: extractedContent)
                    assistantText = Self.extractText(from: content) ?? assistantText
                    activeTextContentItemId = content.first(where: { $0.type == "text" })?.contentItemId
                    reasoningText = ""
                    activeIntermediateMessage = ""
                    activeIntermediateContentItemId = nil
                }

                await handlers.onMessageCompleted?(messageId, extractedContent.isEmpty ? nil : extractedContent)
            case "approval.required":
                if let approval = decodePendingApproval(from: payload) {
                    approvalRequired = approval
                    await handlers.onApprovalRequired?(approval)
                }
            case "approval.approved":
                if let approvalId = payload?.objectValue?["approvalRequestId"]?.stringValue, !approvalId.isEmpty {
                    if approvalRequired?.approvalRequestId == approvalId { approvalRequired = nil }
                    await handlers.onApprovalApproved?(approvalId)
                }
            case "approval.rejected":
                if let approvalId = payload?.objectValue?["approvalRequestId"]?.stringValue, !approvalId.isEmpty {
                    if approvalRequired?.approvalRequestId == approvalId { approvalRequired = nil }
                    await handlers.onApprovalRejected?(approvalId)
                }
            case "run.waiting_for_budget", "run.recovery_required":
                let current = RunExecutionPause(runId: runId,
                    statusDetail: eventName == "run.waiting_for_budget" ? "waiting_for_budget" : "waiting_for_recovery")
                pause = current
                await handlers.onRunPaused?(current)
            case "run.completed":
                terminalEvent = eventName
                terminalPayload = payload
                let previousMessageId = resultMessageId
                resultMessageId = payload?.objectValue?["resultMessageId"]?.stringValue ?? resultMessageId
                references = ConversationSource.matchingSnapshot(incoming: nil, incomingMessageId: resultMessageId,
                    retained: references, retainedMessageId: previousMessageId)
                webSources = MessageWebSources.matchingSnapshot(incoming: nil, incomingMessageId: resultMessageId,
                    retained: webSources, retainedMessageId: previousMessageId)
                if let message = decodeSavedMessage(from: payload?.objectValue?["message"], expectedId: payload?.objectValue?["resultMessageId"]?.stringValue) {
                    savedMessage = message
                    resultMessageId = message.id
                    content = message.content.map(Self.runContentItem(from:))
                    // The saved response supersedes unfinished streaming buffers.
                    activeIntermediateMessage = ""
                    activeIntermediateContentItemId = nil
                    reasoningText = ""
                    assistantText = Self.extractText(from: content) ?? ""
                    references = ConversationSource.matchingSnapshot(incoming: message.conversationSources, incomingMessageId: message.id,
                        retained: references, retainedMessageId: previousMessageId)
                    webSources = MessageWebSources.matchingSnapshot(incoming: message.webSources, incomingMessageId: message.id,
                        retained: webSources, retainedMessageId: previousMessageId)
                }
                await handlers.onRunCompleted?()
            case "run.cancelled":
                terminalEvent = eventName
                terminalPayload = payload
                await handlers.onRunCancelled?()
            case "run.failed", "error":
                terminalEvent = eventName
                terminalPayload = payload
                let errorMessage = failureMessage(from: payload)
                await handlers.onRunFailed?(errorMessage)
            default:
                break
            }
        }

        try await readEvents(runId: runId, after: after) { event in
            await handleEvent(event)
            return terminalEvent == nil && approvalRequired == nil && pause == nil
        }

        return StreamRunEventsResult(
            lastSequence: lastSequence,
            terminalEvent: terminalEvent,
            terminalPayload: terminalPayload,
            approvalRequired: approvalRequired,
            resultMessageId: resultMessageId,
            assistantText: assistantText,
            content: currentContent(),
            reasoningText: reasoningText,
            message: savedMessage,
            webSources: webSources, conversationSources: references, pause: pause
        )
    }

    private func getRunResultWithRetry(_ runId: String) async throws -> RunResultResponse {
        for delay in resultLookupDelaysNanoseconds {
            do {
                return try await getRunResult(runId)
            } catch {
                log("Retrying run result fetch", [
                    "runId": runId,
                    "delayNs": String(delay),
                    "error": error.localizedDescription,
                ])
                try await Task.sleep(nanoseconds: delay)
            }
        }

        return try await getRunResult(runId)
    }

    private func buildContent(message: String, images: [RunContentItem]) -> [RunContentItem] {
        message.isEmpty && !images.isEmpty ? images : [RunContentItem(type: "text", text: message, url: nil)] + images
    }



    private func decodeContentItems(fromMessagePayload payload: JSONValue?) -> [RunContentItem] {
        guard let contentItems = payload?.objectValue?["content"]?.arrayValue else {
            return []
        }

        return contentItems.compactMap(decodeRunContentItem(from:))
    }

    private func decodeSavedMessage(from value: JSONValue?, expectedId: String?) -> Message? {
        // History tolerates missing IDs and content. The event may replace the result fetch
        // only when it identifies a saved assistant reply and includes its content.
        guard let value, let fields = value.objectValue,
              let id = fields["id"]?.stringValue, !id.isEmpty,
              expectedId == nil || expectedId == id,
              fields["role"]?.stringValue == "assistant",
              let content = fields["content"],
              let data = try? JSONEncoder().encode(value),
              let message = try? JSONDecoder().decode(Message.self, from: data),
              !message.content.isEmpty || content == .array([]) || content == .string("") else { return nil }

        return message
    }

    private func recoveryReferences(_ snapshot: RunRecoveryResponse, retaining seeded: StreamRunEventsResult,
                                    older: Bool = false) -> [ConversationSource]? {
        let partial = older ? nil : snapshot.partialMessage
        let resultID = snapshot.resultMessageId ?? partial?.messageId ?? seeded.resultMessageId
        return ConversationSource.matchingSnapshot(
            incoming: partial?.messageId == resultID ? partial?.conversationSources : nil,
            incomingMessageId: resultID, retained: seeded.conversationSources, retainedMessageId: seeded.resultMessageId)
    }

    private func recoverySources(_ snapshot: RunRecoveryResponse, retaining seeded: StreamRunEventsResult, older: Bool = false) -> MessageWebSources? {
        let partialId = snapshot.partialMessage?.messageId

        if let resultId = snapshot.resultMessageId, let partialId, resultId != partialId {
            return MessageWebSources.matchingSnapshot(
                incoming: nil, incomingMessageId: resultId,
                retained: seeded.webSources, retainedMessageId: seeded.resultMessageId
            )
        }

        return MessageWebSources.matchingSnapshot(
            incoming: older ? nil : snapshot.partialMessage?.webSources,
            incomingMessageId: snapshot.resultMessageId ?? (older ? nil : partialId),
            retained: seeded.webSources, retainedMessageId: seeded.resultMessageId
        )
    }

    private func decodeSavedSources(from value: JSONValue?) -> MessageWebSources? {
        guard let sources = value?.objectValue?["webSources"],
              let data = try? JSONEncoder().encode(sources) else { return nil }

        return try? JSONDecoder().decode(MessageWebSources.self, from: data)
    }

    private func completedResult(runId: String, stream: StreamRunEventsResult) async throws -> RunResultResponse? {
        if let message = stream.message {
            return RunResultResponse(runId: runId, status: "completed", message: message,
                                     errorMessage: nil, errorCode: nil, errorRetryable: nil)
        }

        return try await getRunResultWithRetry(runId)
    }

    private func decodeRunContentItem(from value: JSONValue?) -> RunContentItem? {
        guard let object = value?.objectValue,
              let data = try? JSONSerialization.data(withJSONObject: Self.jsonObject(from: .object(object))),
              let item = try? JSONDecoder().decode(RunContentItem.self, from: data) else {
            return nil
        }

        return item
    }

    private func appendReasoningContentItem(_ content: [RunContentItem], text: String, contentItemId: String? = nil) -> [RunContentItem] {
        let trimmedText = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmedText.isEmpty else {
            return content
        }

        var nextContent = content.filter { !($0.type == "text" && ($0.text?.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ?? true)) }
        if let contentItemId,
           let itemIndex = nextContent.firstIndex(where: { $0.type == "reasoning_text" && $0.contentItemId == contentItemId }) {
            nextContent[itemIndex] = RunContentItem(type: "reasoning_text", text: trimmedText, contentItemId: contentItemId)
            return nextContent
        }

        nextContent.append(RunContentItem(type: "reasoning_text", text: trimmedText, contentItemId: contentItemId))
        return nextContent
    }

    private func upsertTextContentItem(_ content: [RunContentItem], contentType: String, text: String, contentItemId: String? = nil) -> [RunContentItem] {
        var nextContent = content
        let itemIndex = nextContent.firstIndex {
            $0.type == contentType && (contentType != "intermediate_text" || $0.contentItemId == contentItemId)
        }

        let updatedItem = RunContentItem(type: contentType, text: text, contentItemId: contentItemId)

        if let itemIndex {
            nextContent[itemIndex] = updatedItem
            return nextContent
        }

        if contentType == "text" {
            nextContent.append(updatedItem)
        } else {
            let insertionIndex = nextContent.firstIndex(where: { $0.type == "text" }) ?? nextContent.endIndex
            nextContent.insert(updatedItem, at: insertionIndex)
        }

        return nextContent
    }

    func upsertContentItem(_ content: [RunContentItem], with item: RunContentItem) -> [RunContentItem] {
        if item.type == "tool_invocation" {
            var message = ChatMessage(message: "", isUser: false, content: content.map(MessageContentItem.init(runContentItem:)))
            message.upsertContentItem(MessageContentItem(runContentItem: item))
            return message.content.map(Self.runContentItem(from:))
        }
        var nextContent = (item.type == "tool_invocation" || item.type == "reasoning_text")
            ? content.filter { !($0.type == "text" && ($0.text?.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ?? true)) }
            : content

        if item.type == "reasoning_text" {
            return appendReasoningContentItem(nextContent, text: item.text ?? "", contentItemId: item.contentItemId)
        }

        let itemIndex = nextContent.firstIndex { existingItem in
            if item.type == "text", let contentItemId = item.contentItemId {
                return existingItem.type == "text" && existingItem.contentItemId == contentItemId
            }

            if item.type == "tool_invocation", let toolInvocationId = item.toolInvocationId {
                return existingItem.type == "tool_invocation" && existingItem.toolInvocationId == toolInvocationId
            }

            if item.type == "intermediate_text", let contentItemId = item.contentItemId {
                return existingItem.type == "intermediate_text" && existingItem.contentItemId == contentItemId
            }

            return existingItem.type == item.type
        }

        if let itemIndex {
            nextContent[itemIndex] = item
            return nextContent
        }

        if item.type == "text" {
            nextContent.append(item)
        } else {
            let insertionIndex = nextContent.firstIndex(where: { $0.type == "text" }) ?? nextContent.endIndex
            nextContent.insert(item, at: insertionIndex)
        }
        return nextContent
    }

    private static func extractText(from content: [RunContentItem]) -> String? {
        let combined = content
            .filter { $0.type == "text" }
            .compactMap(\ .text)
            .joined()
        return combined.isEmpty ? nil : combined
    }

    private func terminalEventToStatus(_ event: String?) -> RunStreamFinalStatus? {
        switch event {
        case "run.completed":
            return .completed
        case "run.cancelled":
            return .cancelled
        case "run.failed", "error":
            return .failed
        default:
            return nil
        }
    }

    private func mapRunStatus(_ status: RunStatus) -> RunStreamFinalStatus {
        switch status {
        case .completed:
            return .completed
        case .cancelled:
            return .cancelled
        case .failed:
            return .failed
        case .queued, .running:
            return .failed
        }
    }

    private func finalStreamStatus(from stream: StreamRunEventsResult, fallbackStatus: RunStreamFinalStatus) -> RunStreamFinalStatus {
        if stream.pause != nil { return .paused }
        if stream.approvalRequired != nil {
            return .waitingForApproval
        }

        return terminalEventToStatus(stream.terminalEvent) ?? fallbackStatus
    }

    private func statusToTerminalEvent(_ status: RunStatus) -> String? {
        switch status {
        case .completed:
            return "run.completed"
        case .cancelled:
            return "run.cancelled"
        case .failed:
            return "run.failed"
        case .queued, .running:
            return nil
        }
    }

    private func makeTerminalPayload(from run: RunDTO) -> JSONValue? {
        var payload: [String: JSONValue] = [
            "status": .string(run.status.rawValue),
        ]

        if let statusDetail = run.statusDetail {
            payload["statusDetail"] = .string(statusDetail)
        }

        if let errorMessage = run.errorMessage {
            payload["errorMessage"] = .string(errorMessage)
            payload["message"] = .string(errorMessage)
            payload["error"] = .string(errorMessage)
        }

        if let errorCode = run.errorCode {
            payload["errorCode"] = .string(errorCode)
            payload["code"] = .string(errorCode)
        }

        if let errorRetryable = run.errorRetryable {
            payload["errorRetryable"] = .bool(errorRetryable)
            payload["retryable"] = .bool(errorRetryable)
        }

        if let resultMessageId = run.resultMessageId {
            payload["resultMessageId"] = .string(resultMessageId)
        }

        return .object(payload)
    }

    private func makeTerminalPayload(from snapshot: RunRecoveryResponse) -> JSONValue {
        var payload: [String: JSONValue] = ["status": .string(snapshot.status.rawValue)]
        let strings = ["statusDetail": snapshot.statusDetail, "errorMessage": snapshot.errorMessage,
                       "message": snapshot.errorMessage, "error": snapshot.errorMessage,
                       "errorCode": snapshot.errorCode, "code": snapshot.errorCode,
                       "resultMessageId": snapshot.resultMessageId]
        for (key, value) in strings {
            if let value { payload[key] = .string(value) }
        }
        if let retryable = snapshot.errorRetryable {
            payload["errorRetryable"] = .bool(retryable)
            payload["retryable"] = .bool(retryable)
        }
        return .object(payload)
    }

    private func failureMessage(from run: RunDTO) -> String {
        run.errorMessage
            ?? run.statusDetail
            ?? fallbackFailureMessage(code: run.errorCode, retryable: run.errorRetryable)
    }

    private func failureMessage(from payload: JSONValue?) -> String {
        let object = payload?.objectValue
        return object?["errorMessage"]?.stringValue
            ?? object?["error"]?.stringValue
            ?? object?["message"]?.stringValue
            ?? fallbackFailureMessage(
                code: object?["errorCode"]?.stringValue ?? object?["code"]?.stringValue,
                retryable: object?["errorRetryable"]?.boolValue ?? object?["retryable"]?.boolValue
            )
    }

    private func fallbackFailureMessage(code: String?, retryable: Bool?) -> String {
        switch code {
        case "llm_context_window_exceeded":
            return "The selected model does not have enough context for this request. Reduce the conversation or enabled tools, or choose a larger-context model."
        case "llm_response_incomplete":
            return "The model response ended before it completed. Please try again."
        case "provider_rate_limited":
            return "The model provider is temporarily rate limited. Please try again shortly."
        case "provider_request_rejected":
            return "The model provider rejected this request. Review the selected model and request settings."
        case "provider_unavailable":
            return "The selected model provider is temporarily unavailable. Please try again."
        case "provider_timeout":
            return "The model provider did not respond in time. Please try again."
        case "operation_cancelled":
            return "The operation was cancelled."
        default:
            return retryable == false
                ? "GAIA could not complete this response."
                : "GAIA could not complete this response. Please try again."
        }
    }

    private func decodePendingApproval(from payload: JSONValue?) -> PendingRunApproval? {
        guard let object = payload?.objectValue else {
            return nil
        }

        guard let approvalRequestId = object["approvalRequestId"]?.stringValue,
              let checkpointId = object["checkpointId"]?.stringValue,
              let summary = object["summary"]?.stringValue else {
            log("Failed to decode pending approval", [
                "error": "Missing required approval fields",
                "payload": Self.jsonValueDescription(.object(object)),
            ])
            return nil
        }

        let status = RunApprovalStatus(rawValue: object["status"]?.stringValue ?? "pending") ?? .pending
        let createdAt = object["createdAt"]?.stringValue ?? ISO8601DateFormatter().string(from: Date())
        let gatedToolCalls = decodeGatedToolCalls(from: object["gatedToolCalls"]?.arrayValue)
        let completedToolCalls = decodeCompletedToolCalls(from: object["completedToolCalls"]?.arrayValue)

        return PendingRunApproval(
            approvalRequestId: approvalRequestId,
            checkpointId: checkpointId,
            summary: summary,
            status: status,
            createdAt: createdAt,
            gatedToolCalls: gatedToolCalls,
            completedToolCalls: completedToolCalls.isEmpty ? nil : completedToolCalls
        )
    }

    private func decodeGatedToolCalls(from values: [JSONValue]?) -> [RunApprovalGatedToolCall] {
        guard let values else {
            return []
        }

        return values.enumerated().map { index, value in
            guard let object = value.objectValue,
                  let providerCallId = object["providerCallId"]?.stringValue,
                  let toolName = object["toolName"]?.stringValue,
                  let summary = object["summary"]?.stringValue else {
                return RunApprovalGatedToolCall(
                    providerCallId: "invalid-\(index)", toolName: "", toolArgumentsHash: nil,
                    summary: "Tool approval details unavailable", approvalCategory: nil,
                    displayArguments: nil, requestedPayloadPreview: nil)
            }

            return RunApprovalGatedToolCall(
                providerCallId: providerCallId,
                toolName: toolName,
                toolArgumentsHash: object["toolArgumentsHash"]?.stringValue,
                summary: summary,
                approvalCategory: object["approvalCategory"]?.stringValue,
                displayArguments: decodeDisplayArguments(from: object["displayArguments"]?.objectValue),
                requestedPayloadPreview: object["requestedPayloadPreview"]
            )
        }
    }

    private func decodeDisplayArguments(from object: [String: JSONValue]?) -> RunApprovalDisplayArguments? {
        guard let object,
              let value = object["value"] else {
            return nil
        }

        return RunApprovalDisplayArguments(
            value: value,
            redactions: decodeDisplayArgumentRedactions(from: object["redactions"]?.arrayValue),
            collapsed: decodeCollapsedArgumentFields(from: object["collapsed"]?.arrayValue)
        )
    }

    private func decodeDisplayArgumentRedactions(from values: [JSONValue]?) -> [RunApprovalArgumentRedaction] {
        guard let values else {
            return []
        }

        return values.compactMap { value in
            guard let object = value.objectValue,
                  let path = object["path"]?.stringValue,
                  let reason = object["reason"]?.stringValue else {
                return nil
            }

            return RunApprovalArgumentRedaction(path: path, reason: reason)
        }
    }

    private func decodeCollapsedArgumentFields(from values: [JSONValue]?) -> [RunApprovalCollapsedArgumentField] {
        guard let values else {
            return []
        }

        return values.compactMap { value in
            guard let object = value.objectValue,
                  let path = object["path"]?.stringValue,
                  let reason = object["reason"]?.stringValue else {
                return nil
            }

            return RunApprovalCollapsedArgumentField(
                path: path,
                label: object["label"]?.stringValue,
                reason: reason
            )
        }
    }

    private func decodeCompletedToolCalls(from values: [JSONValue]?) -> [RunApprovalCompletedToolCall] {
        guard let values else {
            return []
        }

        return values.compactMap { value in
            guard let object = value.objectValue,
                  let providerCallId = object["providerCallId"]?.stringValue,
                  let toolName = object["toolName"]?.stringValue,
                  let executionStatusRaw = object["executionStatus"]?.stringValue,
                  let executionStatus = RunToolCallExecutionStatus(rawValue: executionStatusRaw) else {
                return nil
            }

            return RunApprovalCompletedToolCall(
                providerCallId: providerCallId,
                toolName: toolName,
                executionStatus: executionStatus,
                displayArguments: decodeDisplayArguments(from: object["displayArguments"]?.objectValue),
                requestedPayloadPreview: object["requestedPayloadPreview"],
                outputPreview: object["outputPreview"],
                errorPreview: object["errorPreview"]
            )
        }
    }

    private func log(_ message: String, _ fields: [String: String]) {
        let serializedFields = fields
            .sorted { $0.key < $1.key }
            .map { "\($0.key)=\($0.value)" }
            .joined(separator: " ")
        print("[RunsService] \(message) \(serializedFields)")
    }

    private static func jsonValueDescription(_ value: JSONValue) -> String {
        if let data = try? JSONEncoder().encode(value),
           let string = String(data: data, encoding: .utf8) {
            return string
        }

        return "<unprintable-json>"
    }

    private static func jsonObject(from value: JSONValue) -> Any {
        switch value {
        case .string(let value):
            return value
        case .number(let value):
            return value
        case .bool(let value):
            return value
        case .null:
            return NSNull()
        case .array(let values):
            return values.map(jsonObject(from:))
        case .object(let object):
            return object.mapValues(jsonObject(from:))
        }
    }

    private static func runContentItem(from item: MessageContentItem) -> RunContentItem {
        RunContentItem(
            type: item.type,
            text: item.text,
            url: item.url,
            contentItemId: item.contentItemId,
            toolInvocationId: item.toolInvocationId,
            toolId: item.toolId,
            functionName: item.functionName,
            status: item.status,
            displayArguments: item.displayArguments,
            displayResult: item.displayResult,
            pendingApproval: item.pendingApproval,
            mediaId: item.mediaId, fileName: item.fileName, mimeType: item.mimeType,
            fileSize: item.fileSize, urlExpiresAt: item.urlExpiresAt
        )
    }

    static func mergeContent(existing: [RunContentItem], incoming: [RunContentItem]) -> [RunContentItem] {
        ChatMessage.mergeCompletedContent(
            existingContent: existing.map(MessageContentItem.init(runContentItem:)),
            nextContent: incoming.map(MessageContentItem.init(runContentItem:))
        ).map(runContentItem(from:))
    }
}
