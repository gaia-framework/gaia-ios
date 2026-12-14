import GaiaSDK
import Foundation
import XCTest
@testable import Gaia

/// Live suites must name the exact discovered API of their disposable deployment before using its session.
func requireLiveTestServer(
    expectedAPI: String? = ProcessInfo.processInfo.environment["GAIA_LIVE_TEST_API_URL"],
    selected: ServerProfile? = ServerProfile.current
) throws -> ServerProfile {
    guard let expectedAPI, let selected, selected.api.scheme == "https",
          selected.api.absoluteString == expectedAPI else {
        throw XCTSkip("Set GAIA_LIVE_TEST_API_URL to the selected QA server’s exact HTTPS API URL.")
    }
    return selected
}

final class LiveTestServerSelectionTests: XCTestCase {
    func testRequiresExplicitMatchIncludingPortAndMount() throws {
        let root = try XCTUnwrap(URL(string: "https://qa.example.test:9443"))
        let api = root.appending(path: "gaia/v2")
        let profile = ServerProfile(issuer: root, frontend: root, api: api)
        XCTAssertEqual(try requireLiveTestServer(expectedAPI: api.absoluteString, selected: profile), profile)
        for address in [nil, "https://qa.example.test:9443/api/v1", "https://qa.example.test/gaia/v2", "https://other.example.test:9443/gaia/v2"] {
            XCTAssertThrowsError(try requireLiveTestServer(expectedAPI: address, selected: profile)) { XCTAssertTrue($0 is XCTSkip) }
        }
        XCTAssertThrowsError(try requireLiveTestServer(expectedAPI: api.absoluteString, selected: nil))
    }
}

/// Opt-in native integration against the operator’s existing signed-in QA account.
/// Creates only owned test conversations; no global policy or credentials are replaced.
@MainActor final class LiveRunExecutionAcceptanceTests: XCTestCase {

    func testLiveCompanionOwnership() async throws {
        try XCTSkipUnless(ProcessInfo.processInfo.environment["GAIA_LIVE_COMPANION"] == "1")
        _ = try requireLiveTestServer()
        try XCTSkipUnless(!VoiceSessionManager.hasActiveCall)
        let services = try ServiceHelper.setupServices()
        services.voiceService.companion = CompanionCenter(client: services.voiceService.companion.client, persistent: false)
        let manager = VoiceSessionManager(services: services)
        let center = manager.companion
        defer { manager.dispose() }
        try await manager.loadModels(provider: "", legacyModel: nil, voice: "")
        let model = try XCTUnwrap(manager.models.first { $0.isLive && $0.availability.configured })
        manager.selectModel(model.id)
        center.prefs = CompanionPreferences(enabled: true, auto: true, chat: .expressive)
        manager.start(conversationId: nil, reasoningModel: "openai/gpt-6.1-sol", instructions: nil,
                      toolNames: [], handlers: RealtimeChatEventHandlers())
        XCTAssertEqual(manager.liveState.connection, .connecting)
        XCTAssertTrue(center.voicePresented)
        manager.isMuted = true
        manager.liveSession?.setOutputMuted(true)
        try await eventually("Live call becomes active", timeout: 45) { manager.isSessionCreated }
        center.minimize(manager)
        XCTAssertTrue(center.call === manager)
        XCTAssertFalse(center.canPresentChat)
        XCTAssertFalse(center.claimRunCue("other-chat:working"))
        XCTAssertTrue(center.resumeInline(manager))
        XCTAssertTrue(center.voicePresented)
        center.prefs.enabled = false
        XCTAssertFalse(manager.showsCompanion)
        XCTAssertTrue(manager.isConnected)
        manager.disconnect()
        XCTAssertFalse(center.voicePresented)
        XCTAssertNil(center.call)
        try await eventually("Live call closes", timeout: 10) { !manager.isConnected }
        center.prefs.enabled = true
        XCTAssertTrue(center.canPresentChat)
        XCTAssertFalse(manager.showsCompanion)
    }

    func testSavedSourcesOnMarin() async throws {
        let environment = ProcessInfo.processInfo.environment
        try XCTSkipUnless(environment["GAIA_SAVED_SOURCES_LIVE"] == "1")
        _ = try requireLiveTestServer()
        let chatID = try XCTUnwrap(environment["GAIA_SOURCE_CHAT"], "Provide a saved test conversation")
        try await eventually("Signed-in test session is available", timeout: 15) {
            KeychainHelper.getFromKeychain(key: "BEARER_TOKEN") != nil
        }
        let services = try ServiceHelper.setupServices()
        var ids = [chatID]
        if environment["GAIA_SOURCE_HISTORY_SCAN"] == "1" {
            let chats = try await services.conversationService.fetchChats()
            ids += chats.filter { chat in
                chat.id != chatID && ["web", "retrieval", "source", "search", "voice", "approval"].contains { chat.title.localizedCaseInsensitiveContains($0) }
            }.map(\.id)
        }
        print("Checking saved retrieval fixtures in \(ids.count) candidate conversations")
        var terminalCount = 0
        for id in ids {
            let messages = try await services.messageService.fetchMessages(chatId: id)
            let savedAnswers = messages.filter { $0.role == "assistant" && !($0.webSources?.viewableEntries.isEmpty ?? true) }
            guard !savedAnswers.isEmpty else { continue }
            let reload = try await services.messageService.fetchMessages(chatId: id)
            let runs = try await services.runsService.listRuns(conversationId: id)
            for saved in savedAnswers {
                let sources = try XCTUnwrap(saved.webSources)
                XCTAssertEqual(reload.first { $0.id == saved.id }?.webSources, sources)
                if let voiceID = saved.voice?.sessionId {
                    let archive = try await services.voiceService.snapshot(voiceID)
                    XCTAssertEqual(archive.session.conversationId, id)
                    XCTAssertEqual(archive.session.sessionId, voiceID)
                    print("Verified saved voice retrieval archive")
                }
                guard let runID = saved.runId ?? saved.voice?.runId ?? runs.first(where: { $0.resultMessageId == saved.id })?.id else { continue }
                let result = try await services.runsService.getRunResult(runID)
                XCTAssertEqual(result.message?.id, saved.id)
                XCTAssertEqual(result.message?.webSources, sources)
                let recovery = try await services.runsService.getRunRecovery(runID)
                XCTAssertEqual(recovery.resultMessageId, saved.id)
                guard [.completed, .cancelled, .failed].contains(recovery.status) else { continue }

                // Reconnect from sequence zero against the existing terminal Run to replay its saved events.
                let initial = RunRecoveryResponse(
                    runId: runID, conversationId: id, status: .running, statusDetail: nil,
                    latestSequence: 0, partialMessage: nil, resultMessageId: nil, errorMessage: nil,
                    errorCode: nil, errorRetryable: nil, pendingApproval: nil)
                var receivedEvents = 0
                let stream = try await services.runsService.continueRunFromRecovery(
                    snapshot: initial, handlers: RunStreamHandlers(onMessageDelta: { _, _ in receivedEvents += 1 },
                        onToolInvocationUpdated: { _ in receivedEvents += 1 },
                        onMessageCompleted: { _, _ in receivedEvents += 1 }))
                XCTAssertGreaterThan(receivedEvents, 0, "Must receive a recorded message or tool event")
                XCTAssertEqual(stream.finalStatus.rawValue, recovery.status.rawValue)
                XCTAssertEqual(stream.resultMessageId, saved.id)
                XCTAssertEqual(stream.webSources, sources)
                print("Verified saved retrieval Run: status=\(recovery.status.rawValue) pages=\(sources.viewableEntries.count) events=\(receivedEvents)")
                terminalCount += 1
            }
        }
        XCTAssertGreaterThan(terminalCount, 0)
    }

    /// Real native Live session; typed decisions use the same voice control path as spoken decisions.
    /// This is deliberately not evidence of acoustic recognition or physical playback.
    func testLiveChildDecisionsOnMarin() async throws {
        try XCTSkipUnless(ProcessInfo.processInfo.environment["GAIA_LIVE_CHILD_VOICE"] == "1")
        _ = try requireLiveTestServer()
        try await eventually("Existing session restores", timeout: 20) {
            KeychainHelper.getFromKeychain(key: "BEARER_TOKEN") != nil
        }
        let services = try ServiceHelper.setupServices()
        let runs = services.runsService
        let catalog = try await services.voiceService.models()
        let model = try XCTUnwrap(catalog.first { $0.isLive && $0.availability.configured })
        let tools = try await services.toolService.listTools()
        let calculator = try XCTUnwrap(tools.flatMap(\.functions).map(\.name).first {
            $0.localizedCaseInsensitiveContains("approval") && $0.localizedCaseInsensitiveContains("calculator")
        })
        if ProcessInfo.processInfo.environment["GAIA_LIVE_CHILD_VOICE_READ_ONLY"] == "1" {
            let chats = try await services.conversationService.fetchChats().filter { $0.title.hasPrefix("Native voice decisions ") }
            for chat in chats {
                for saved in try await services.voiceService.sessions(conversationId: chat.id).sessions {
                    let snapshot = try await services.voiceService.snapshot(saved.sessionId)
                    var taskStates: [String] = []
                    for task in snapshot.tasks {
                        let parent = try await runs.getRun(task.runId)
                        taskStates.append("parent=\(parent.id):\(parent.status)")
                        XCTAssertFalse([RunStatus.queued, .running].contains(parent.status), "Owned test parent must be terminal")
                        for worker in try await services.subagentsService.list(parentRunId: parent.id).subagents {
                            if let id = worker.currentRunId ?? worker.latestRunId {
                                let child = try await runs.getRun(id)
                                taskStates.append("child=\(child.id):\(child.status)")
                                XCTAssertFalse([RunStatus.queued, .running].contains(child.status), "Owned test child must be terminal")
                            }
                        }
                    }
                    XCTAssertEqual(snapshot.session.status, "closed", "Owned native test call must be closed")
                    print("LIVE_CLEANUP session=\(saved.sessionId) status=\(snapshot.session.status) \(taskStates.joined(separator: "; "))")
                    let evidence = XCTAttachment(string: "chat=\(chat.id) session=\(saved.sessionId) status=\(snapshot.session.status); tasks=\(snapshot.tasks.map(\.runId)); captions=" + snapshot.entries.map { "\($0.speaker) partial=\($0.partial): \($0.text)" }.joined(separator: "\n"))
                    evidence.name = "Native-voice-read-only-diagnostic"; evidence.lifetime = .keepAlways; add(evidence)
                }
            }
            return
        }
        let chat = try await services.conversationService.createConversation(
            title: "Native voice decisions " + String(UUID().uuidString.prefix(6)),
            model: "openai/gpt-6.1-sol", delegation: DelegationSettings(enabled: true))
        let session = LiveVoiceSession(services: services)
        let ownedRuns = LiveAcceptanceRuns()
        addTeardownBlock { @MainActor in
            session.end()
            for id in ownedRuns.ids {
                if let run = try? await runs.getRun(id), [.queued, .running].contains(run.status) {
                    try? await runs.cancelRun(id)
                }
            }
            session.dispose()
        }
        // Bound this separately authorized native call even if a provider does not settle.
        let deadline = Task { @MainActor in
            try? await Task.sleep(nanoseconds: 360_000_000_000)
            if !Task.isCancelled { session.end() }
        }
        defer {
            let evidence = XCTAttachment(string: "state=\(session.state.connection); session=\(session.state.sessionId ?? "none"); error=\(session.state.error ?? "none"); runs=\(session.state.taskRunIds); captions=" + session.state.captionRows.map { "\($0.speaker): \($0.text)" }.joined(separator: "\n"))
            evidence.name = "Native-live-final-state"; evidence.lifetime = .keepAlways; add(evidence)
            deadline.cancel(); session.end()
        }
        session.start(VoiceCallConfiguration(model: model, voice: model.defaultVoice,
            conversationId: chat.id, reasoningModel: "openai/gpt-6.1-sol", instructions: nil,
            toolNames: [calculator]))
        try await eventually("Live audio transport is active", timeout: 45) {
            session.state.connection == .active
        }
        session.setMuted(true)
        session.setOutputMuted(ProcessInfo.processInfo.environment["GAIA_LIVE_OUTPUT_ENABLED"] != "1")
        let sessionID = try XCTUnwrap(session.state.sessionId)
        let epoch = session.state.epoch
        print("LIVE_ACCEPTANCE conversation=\(chat.id) title=\(chat.title) session=\(sessionID)")
        if ProcessInfo.processInfo.environment["GAIA_LIVE_PLAIN_ONLY"] == "1" {
            var previousText = ""
            var lastChange = Date()
            try await eventually("Initial caption activity settles before typed input", timeout: 30) {
                let text = session.state.captions.map(\.text).joined()
                if text != previousText {
                    previousText = text
                    lastChange = Date()
                }
                return Date().timeIntervalSince(lastChange) >= 3
            }
        }
        if ProcessInfo.processInfo.environment["GAIA_LIVE_CHILD_SKIP_PLAIN"] != "1" {
            try await session.sendText("Without delegating or calling tools, what is two plus three? Give only the number.")
            try await eventually("Actual assistant caption contains the requested answer", timeout: 40) {
                session.state.captionRows.contains {
                    $0.speaker != "user" && ($0.text.contains("5") || $0.text.localizedCaseInsensitiveContains("five"))
                }
            }
            XCTAssertTrue(session.state.taskRunIds.isEmpty, "A simple typed answer should not admit delegated work")
        }
        if ProcessInfo.processInfo.environment["GAIA_LIVE_PLAIN_ONLY"] == "1" {
            session.end()
            return
        }
        try await session.sendText("Spawn exactly two retained subagents named Alpha and Beta. Alpha must call \(calculator) for 17 times 23. Beta must call \(calculator) for 7 plus 8. Both must wait for approval. Wait for both results; do not calculate yourself or replace either worker.")
        try await eventually("One delegated parent is admitted", timeout: 60) {
            !session.state.taskRunIds.isEmpty
        }
        let parent = try XCTUnwrap(session.state.taskRunIds.first)
        ownedRuns.ids.append(parent)
        var workers: [Subagent] = []
        try await eventually("Both exact children reach approval", timeout: 90) {
            workers = try await services.subagentsService.list(parentRunId: parent).subagents
            guard workers.count == 2 else { return false }
            for worker in workers {
                guard let id = worker.currentRunId ?? worker.latestRunId else { return false }
                if !ownedRuns.ids.contains(id) { ownedRuns.ids.insert(id, at: 0) }
                guard try await runs.getRunRecovery(id).pendingApproval?.status == .pending else { return false }
            }
            return true
        }
        let alpha = try XCTUnwrap(workers.first { $0.displayName.localizedCaseInsensitiveContains("Alpha") })
        let beta = try XCTUnwrap(workers.first { $0.displayName.localizedCaseInsensitiveContains("Beta") })
        let alphaRun = try XCTUnwrap(alpha.currentRunId ?? alpha.latestRunId)
        let betaRun = try XCTUnwrap(beta.currentRunId ?? beta.latestRunId)
        let alphaRecovery = try await runs.getRunRecovery(alphaRun)
        let alphaApproval = try XCTUnwrap(alphaRecovery.pendingApproval)
        let betaRecovery = try await runs.getRunRecovery(betaRun)
        let betaApproval = try XCTUnwrap(betaRecovery.pendingApproval)
        let ids = "conversation=\(chat.id) session=\(sessionID) epoch=\(epoch); parent=\(parent); alpha=\(alpha.id)/\(alphaRun)/\(alphaApproval.approvalRequestId); beta=\(beta.id)/\(betaRun)/\(betaApproval.approvalRequestId)"
        print("LIVE_ACCEPTANCE pending \(ids)")
        let pendingEvidence = XCTAttachment(string: ids)
        pendingEvidence.name = "Native-live-pending-child-identities"; pendingEvidence.lifetime = .keepAlways; add(pendingEvidence)
        // Caption rows are temporal groups, not finalized provider turns; partial may remain true.
        // Only the server can grant decision authority. Check the displayed request here and
        // verify the exact canonical approval below rather than inferring authority from captions.
        try await eventually("Voice presents the Alpha request before a decision", timeout: 35) {
            session.state.captions.contains {
                $0.speaker == "assistant"
                    && $0.text.localizedCaseInsensitiveContains("Alpha")
                    && ($0.text.contains("17") || $0.text.localizedCaseInsensitiveContains("seventeen") || $0.text.localizedCaseInsensitiveContains("one seven"))
                    && ($0.text.contains("23") || $0.text.replacingOccurrences(of: "-", with: " ").localizedCaseInsensitiveContains("twenty three") || $0.text.localizedCaseInsensitiveContains("two three"))
            }
        }
        print("LIVE_ACCEPTANCE Alpha readback presented")
        try await session.sendText("Approve Alpha's pending calculator for 17 times 23. Do not approve Beta.")
        try await eventually("Exact Alpha decision changes canonically", timeout: 45) {
            let recovery = try await runs.getRunRecovery(alphaRun)
            return recovery.pendingApproval?.status == .approved || recovery.status == .completed
        }
        let betaUnchanged = try await runs.getRunRecovery(betaRun)
        XCTAssertEqual(betaUnchanged.pendingApproval?.approvalRequestId, betaApproval.approvalRequestId)
        XCTAssertEqual(betaUnchanged.pendingApproval?.status, .pending)
        try await eventually("Voice presents the Beta request before a decision", timeout: 35) {
            session.state.captions.contains {
                $0.speaker == "assistant" && $0.text.localizedCaseInsensitiveContains("Beta")
                    && ($0.text.contains("7") || $0.text.localizedCaseInsensitiveContains("seven"))
            }
        }
        print("LIVE_ACCEPTANCE Alpha approved; Beta remains pending")
        try await session.sendText("Reject Beta's pending calculator for 7 plus 8. Do not run that calculation.")
        try await eventually("Exact Beta rejection is canonical", timeout: 45) {
            let recovery = try await runs.getRunRecovery(betaRun)
            return recovery.pendingApproval?.status == .rejected || recovery.status == .completed
        }
        session.end()
        try await eventually("Same parent and children finish after End Call", timeout: 80) {
            for id in [parent, alphaRun, betaRun] {
                guard try await runs.getRun(id).status == .completed else { return false }
            }
            return true
        }
        XCTAssertEqual(session.state.sessionId, sessionID)
        XCTAssertEqual(session.state.connection, .closed)
        let retained = try await services.subagentsService.list(parentRunId: parent).subagents
        XCTAssertEqual(Set(retained.map(\.id)), Set(workers.map(\.id)))
        let alphaResult = try await runs.getRunResult(alphaRun)
        let betaResult = try await runs.getRunResult(betaRun)
        let alphaTools = alphaResult.message?.content.filter { $0.type == "tool_invocation" && $0.functionName == calculator } ?? []
        let betaTools = betaResult.message?.content.filter { $0.type == "tool_invocation" && $0.functionName == calculator } ?? []
        XCTAssertEqual(alphaTools.count, 1)
        XCTAssertEqual(betaTools.count, 1)
        XCTAssertFalse(betaTools.contains { $0.status == "completed" })
        let evidence = XCTAttachment(string: ids + "; exact typed voice approval/rejection; same workers and parent complete; microphone/output muted; no acoustic claim")
        evidence.name = "Native-live-child-decision-outcome"; evidence.lifetime = .keepAlways; add(evidence)
    }

    func testBudgetPauseCancellationAndExplicitResumeOnMarin() async throws {
        try XCTSkipUnless(ProcessInfo.processInfo.environment["GAIA_LIVE_RUN_EXECUTION"] == "1")
        let profile = try requireLiveTestServer()
        try await eventually("Existing app session restores", timeout: 20) {
            KeychainHelper.getFromKeychain(key: "BEARER_TOKEN") != nil
        }
        let api = APIClient(configuration: APIClientConfiguration(
            baseURL: profile.api.absoluteString, apiVersion: "", apiKey: KeychainHelper.getFromKeychain(key: "API_KEY") ?? ""))
        let services = try ServiceHelper.setupServices()
        let runs = services.runsService
        let ownedRuns = LiveAcceptanceRuns()
        addTeardownBlock { @MainActor in
            for id in ownedRuns.ids {
                if let run = try? await runs.getRun(id), run.status == .queued || run.status == .running {
                    try? await runs.cancelRun(id)
                }
            }
        }
        let defaults = try XCTUnwrap(UserDefaults(suiteName: "gaia-live-pause-" + UUID().uuidString))
        var evidence: [String] = []
        for phase in ["cancel", "resume"] {
            let chat = try await services.conversationService.createConversation(
                title: "Mac checkpoint \(phase) " + String(UUID().uuidString.prefix(6)),
                model: "openai/gpt-6.1-sol", delegation: DelegationSettings(enabled: false))
            let payload: [String: JSONValue] = [
                "conversationId": .string(chat.id), "model": .string("openai/gpt-6.1-sol"),
                "content": .array([.object(["type": .string("text"), "text": .string("Do not call tools. Reply exactly CHECKPOINT_RESUMED_OK.")])]),
                "execution": .object(["maxToolCallRounds": .number(1), "maxDurationMs": .number(120_000),
                                       "budget": .object(["maxRequests": .number(0)])])
            ]
            let created: CreateRunResponse = try await api.requestJSON("/runs", method: .POST, payload: payload)
            ownedRuns.ids.append(created.runId)
            try await eventually("Run pauses before any provider request", timeout: 45) {
                try await runs.getRunRecovery(created.runId).statusDetail == "waiting_for_budget"
            }
            let before = try await runs.getRunExecutionStatus(created.runId)
            XCTAssertEqual(before.budgetRequired, true)
            XCTAssertEqual(before.consumedToolRounds, 0)
            evidence.append("\(phase): conversation=\(chat.id) run=\(created.runId) paused; policyRevision=\(before.policyRevision ?? -1)")
            let model = ChatViewModel(runsService: runs, id: chat.id, pendingRunId: created.runId, runStateDefaults: defaults)
            model.loadIfNeeded()
            try await eventually("Native view model presents the canonical pause", timeout: 15) {
                model.executionPause?.statusDetail == "waiting_for_budget" && !model.isRecoveringRun
            }
            XCTAssertEqual(model.activeRunId, created.runId)
            XCTAssertTrue(model.messages.allSatisfy { !$0.isPending })
            model.suspendChatObservation()
            model.resumeChatObservation()
            model.loadIfNeeded()
            try await eventually("Navigation preserves the same paused Run", timeout: 15) {
                model.executionPause?.runId == created.runId && !model.isRecoveringRun
            }
            let afterNavigation = try await runs.getRunRecovery(created.runId)
            XCTAssertEqual(afterNavigation.statusDetail, "waiting_for_budget")
            if phase == "cancel" {
                model.cancelActiveRun()
                try await eventually("Stop settles from authoritative cancellation", timeout: 20) {
                    model.activeRunId == nil && model.executionPause == nil
                }
                let cancelled = try await runs.getRun(created.runId)
                XCTAssertEqual(cancelled.status, .cancelled)
                evidence.append("cancel: same Run cancelled after native Stop")
                model.suspendChatObservation()
                continue
            }
            model.suspendChatObservation()
            let revision = try XCTUnwrap(before.policyRevision)
            let extensionRequest = RunPolicyExtension(idempotencyKey: UUID().uuidString,
                expectedRevision: revision, limits: ["maxToolCallRounds": .number(2)])
            let extended = try await runs.extendExecutionPolicy(created.runId, extension: extensionRequest)
            let replay = try await runs.extendExecutionPolicy(created.runId, extension: extensionRequest)
            XCTAssertEqual(extended.revision, replay.revision, "Retrying one operation must not extend twice")
            XCTAssertGreaterThan(extended.revision, revision)
            do {
                _ = try await runs.extendExecutionPolicy(created.runId, extension: RunPolicyExtension(
                    idempotencyKey: UUID().uuidString, expectedRevision: revision,
                    limits: ["maxToolCallRounds": .number(3)]))
                XCTFail("A new extension with a stale revision must be rejected")
            } catch NetworkError.apiError(let status, _, let code) {
                XCTAssertEqual(status, 409)
                XCTAssertEqual(code, "run_policy_revision_conflict")
            }
            guard case .number(let sharedRevision)? = before.sharedBudget?.objectValue?["revision"] else {
                XCTFail("Execution status must expose the shared budget revision")
                throw VoiceProtocolError.incompatible
            }
            let budgetRequest = RunPolicyExtension(idempotencyKey: UUID().uuidString,
                expectedRevision: Int(sharedRevision), limits: ["maxRequests": .number(1)])
            let budget = try await runs.extendSharedBudget(created.runId, extension: budgetRequest)
            let budgetReplay = try await runs.extendSharedBudget(created.runId, extension: budgetRequest)
            XCTAssertEqual(budget, budgetReplay)
            let afterExtension = try await runs.getRunRecovery(created.runId)
            XCTAssertEqual(afterExtension.statusDetail, "waiting_for_budget",
                           "An extension must not implicitly resume execution")
            let resumed = try await runs.resumeInterruptedRun(created.runId)
            XCTAssertEqual(resumed.runId, created.runId)
            try await eventually("Explicit resume completes the same Run", timeout: 90) {
                try await runs.getRun(created.runId).status == .completed
            }
            let result = try await runs.getRunResult(created.runId)
            let resultText = result.message?.content.filter { $0.type == "text" }.compactMap(\.text).joined(separator: " ") ?? ""
            XCTAssertTrue(resultText.contains("CHECKPOINT_RESUMED_OK"))
            let final = try await runs.getRunExecutionStatus(created.runId)
            XCTAssertEqual(final.policyRevision, extended.revision)
            evidence.append("resume: policy revision=\(extended.revision), idempotent execution/shared extensions, stale revision rejected, same Run completed with expected result")
        }
        let attachment = XCTAttachment(string: evidence.joined(separator: "\n"))
        attachment.name = "Live-checkpoint-Run-evidence"
        attachment.lifetime = .keepAlways
        add(attachment)
    }

    func testLostChildApprovalResponseRecoversWithoutSubmittingAgain() async throws {
        try XCTSkipUnless(ProcessInfo.processInfo.environment["GAIA_LIVE_CHILD_APPROVAL"] == "1")
        let profile = try requireLiveTestServer()
        try await eventually("Existing app session restores", timeout: 20) {
            KeychainHelper.getFromKeychain(key: "BEARER_TOKEN") != nil
        }
        let api = APIClient(configuration: .init(baseURL: profile.api.absoluteString, apiVersion: "",
            apiKey: KeychainHelper.getFromKeychain(key: "API_KEY") ?? ""))
        let services = try ServiceHelper.setupServices()
        let runs = services.runsService
        let tools = try await services.toolService.listTools()
        let calculatorName = tools.flatMap(\.functions).map(\.name).first {
            $0.localizedCaseInsensitiveContains("approval") && $0.localizedCaseInsensitiveContains("calculator")
        }
        try XCTSkipUnless(calculatorName != nil, "The isolated backend needs its harmless approval calculator function")
        let calculator = try XCTUnwrap(calculatorName)
        let chat = try await services.conversationService.createConversation(
            title: "Mac uncertain child approval " + String(UUID().uuidString.prefix(6)),
            model: "openai/gpt-6.1-sol", delegation: DelegationSettings(enabled: true))
        let text = "Spawn one subagent named Calculator reviewer. It must call \(calculator) to calculate 2+3, wait for approval, then report the result. Wait for its result and retain it. Do not calculate it yourself."
        let payload: [String: JSONValue] = [
            "conversationId": .string(chat.id), "model": .string("openai/gpt-6.1-sol"),
            "content": .array([.object(["type": .string("text"), "text": .string(text)])]),
            "tools": .array([.object(["name": .string(calculator)])]),
            "execution": .object(["maxDurationMs": .number(120_000), "budget": .object([
                "maxRequests": .number(8), "maxAdmissions": .number(1)])])
        ]
        let parent: CreateRunResponse = try await api.requestJSON("/runs", method: .POST, payload: payload)
        let owned = LiveAcceptanceRuns([parent.runId])
        addTeardownBlock { @MainActor in
            for id in owned.ids {
                if let run = try? await runs.getRun(id), run.status == .queued || run.status == .running {
                    try? await runs.cancelRun(id)
                }
            }
        }
        var worker: Subagent?
        try await eventually("Parent admits one exact child", timeout: 60) {
            worker = try await services.subagentsService.list(parentRunId: parent.runId).subagents.first
            return worker != nil
        }
        let child = try XCTUnwrap(worker)
        let childRun = try XCTUnwrap(child.currentRunId ?? child.latestRunId)
        owned.ids.insert(childRun, at: 0)
        var approval: PendingRunApproval?
        try await eventually("Child reaches its calculator approval", timeout: 60) {
            approval = try await runs.getRunRecovery(childRun).pendingApproval
            return approval?.status == .pending
        }
        let pending = try XCTUnwrap(approval)
        do {
            try await runs.approveRunApproval(parent.runId, approvalRequestId: pending.approvalRequestId)
            XCTFail("Parent identity cannot approve a child's action")
            throw VoiceProtocolError.incompatible
        } catch NetworkError.apiError(let status, _, _) { XCTAssertTrue([400, 403, 404, 409].contains(status)) }
          catch NetworkError.httpError(let status, _) { XCTAssertTrue([400, 403, 404, 409].contains(status)) }
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: directory) }
        let boundary = LostLiveApprovalResponse(runs: runs)
        let store = VoiceApprovalDecisionStore(directory: directory)
        let review = VoiceTaskReview(runs: boundary, decisions: store)
        await review.refresh(runIds: [childRun], conversationId: child.conversationId)
        XCTAssertEqual(review.items.first?.approvalForReview?.approvalRequestId, pending.approvalRequestId)
        await review.decide(runId: childRun, approvalId: pending.approvalRequestId, decision: .approving)
        XCTAssertEqual(boundary.submissions, 1)
        await review.refresh(runIds: [childRun], conversationId: child.conversationId)
        await review.decide(runId: childRun, approvalId: pending.approvalRequestId, decision: .approving)
        let reopened = VoiceTaskReview(runs: boundary, decisions: store)
        await reopened.refresh(runIds: [childRun], conversationId: child.conversationId)
        await reopened.decide(runId: childRun, approvalId: pending.approvalRequestId, decision: .approving)
        XCTAssertEqual(boundary.submissions, 1, "Recovery and reopening cannot resubmit an uncertain decision")
        try await eventually("Same child and parent finish", timeout: 90) {
            let childStatus = try await runs.getRun(childRun).status
            let parentStatus = try await runs.getRun(parent.runId).status
            return childStatus == .completed && parentStatus == .completed
        }
        let result = try await runs.getRunResult(childRun)
        let invocations = result.message?.content.filter {
            $0.type == "tool_invocation" && ($0.functionName == calculator || $0.toolId == calculator)
        } ?? []
        XCTAssertEqual(invocations.count, 1)
        let evidence = XCTAttachment(string: "conversation=\(chat.id) parent=\(parent.runId) worker=\(child.id) child=\(childRun) approval=\(pending.approvalRequestId); wrong-parent rejected; client boundary hid one real approval response; submissions=\(boundary.submissions); same parent/child completed")
        evidence.name = "Live-child-approval-response-loss-evidence"; evidence.lifetime = .keepAlways; add(evidence)
    }

    func testRealToolProgressSurvivesBudgetPauseAndExplicitResume() async throws {
        try XCTSkipUnless(ProcessInfo.processInfo.environment["GAIA_LIVE_PARTIAL_PAUSE"] == "1")
        let profile = try requireLiveTestServer()
        try await eventually("Existing app session restores", timeout: 20) {
            KeychainHelper.getFromKeychain(key: "BEARER_TOKEN") != nil
        }
        let api = APIClient(configuration: .init(baseURL: profile.api.absoluteString, apiVersion: "",
            apiKey: KeychainHelper.getFromKeychain(key: "API_KEY") ?? ""))
        let services = try ServiceHelper.setupServices()
        let runs = services.runsService
        let tools = try await services.toolService.listTools()
        let name = tools.flatMap(\.functions).map(\.name).first {
            $0.localizedCaseInsensitiveContains("approval") && $0.localizedCaseInsensitiveContains("calculator")
        }
        try XCTSkipUnless(name != nil, "The isolated backend needs its harmless approval calculator function")
        let calculator = try XCTUnwrap(name)
        if let previous = try await services.conversationService.fetchChats().first(where: {
            $0.title.hasPrefix("Mac retained tool pause ")
        }), let previousRun = try await runs.listConversationRuns(conversationId: previous.id).first {
            let old = XCTAttachment(string: "prior fixture conversation=\(previous.id) run=\(previousRun.id) status=\(previousRun.status.rawValue) detail=\(previousRun.statusDetail ?? "none")")
            old.name = "Prior-retained-tool-fixture-status"; old.lifetime = .keepAlways; add(old)
        }
        let chat = try await services.conversationService.createConversation(
            title: "Mac retained tool pause " + String(UUID().uuidString.prefix(6)),
            model: "openai/gpt-6.1-sol", delegation: DelegationSettings(enabled: false))
        let payload: [String: JSONValue] = [
            "conversationId": .string(chat.id), "model": .string("openai/gpt-6.1-sol"),
            "content": .array([.object(["type": .string("text"), "text": .string(
                "Say PARTIAL_BEFORE_TOOL, then call \(calculator) once for 2+3. After its approved result, reply exactly PARTIAL_PAUSE_RESUMED_5.")])]),
            "tools": .array([.object(["name": .string(calculator)])]),
            "execution": .object(["maxDurationMs": .number(120_000),
                "budget": .object(["maxRequests": .number(1)])])
        ]
        let created: CreateRunResponse = try await api.requestJSON("/runs", method: .POST, payload: payload)
        addTeardownBlock { @MainActor in
            if let run = try? await runs.getRun(created.runId), run.status == .running || run.status == .queued {
                try? await runs.cancelRun(created.runId)
            }
        }
        var approval: PendingRunApproval?
        try await eventually("Real calculator reaches approval", timeout: 45) {
            approval = try await runs.getRunRecovery(created.runId).pendingApproval
            return approval?.status == .pending
        }
        try await runs.approveRunApproval(created.runId, approvalRequestId: try XCTUnwrap(approval).approvalRequestId)
        try await eventually("Completed tool reaches the configured request-budget pause", timeout: 45) {
            try await runs.getRunRecovery(created.runId).statusDetail == "waiting_for_budget"
        }
        let paused = try await runs.getRunRecovery(created.runId)
        let saved = paused.partialMessage?.contentItems.filter {
            $0.type == "tool_invocation" && ($0.functionName == calculator || $0.toolId == calculator)
        } ?? []
        XCTAssertEqual(saved.count, 1, "Canonical recovery must retain the approved calculator invocation")
        XCTAssertTrue(paused.partialMessage?.contentItems.compactMap(\.text).joined(separator: " ").contains("PARTIAL_BEFORE_TOOL") == true)
        let state = XCTAttachment(data: try JSONEncoder().encode(paused), uniformTypeIdentifier: "public.json")
        state.name = "Canonical-budget-pause-recovery"; state.lifetime = .keepAlways; add(state)
        // Production loading hydrates both canonical messages and the recovery snapshot.
        // A recovery-only fixture cannot establish retention of separately persisted messages.
        let model = ChatViewModel(services: services, id: chat.id, pendingRunId: created.runId)
        defer { model.suspendChatObservation() }
        func visibleCalculator() -> [MessageContentItem] {
            model.messages.flatMap(\.toolInvocationItems).filter {
                $0.functionName == calculator || $0.toolId == calculator
            }
        }
        model.loadIfNeeded()
        try await eventually("Native model recovers the saved tool and pause", timeout: 15) {
            model.executionPause?.runId == created.runId && !model.isRecoveringRun && !model.isLoading
        }
        XCTAssertEqual(visibleCalculator().count, 1)
        XCTAssertEqual(visibleCalculator().first?.toolInvocationId, saved.first?.toolInvocationId)
        XCTAssertEqual(visibleCalculator().first?.status, saved.first?.status)
        XCTAssertTrue(model.messages.flatMap(\.content).compactMap(\.text).joined(separator: " ").contains("PARTIAL_BEFORE_TOOL"))
        let beforeReload = visibleCalculator()
        model.suspendChatObservation(); model.resumeChatObservation(); model.loadIfNeeded()
        try await eventually("Reload preserves the same partial tool without execution", timeout: 15) {
            model.executionPause?.runId == created.runId && !model.isRecoveringRun && !model.isLoading
        }
        XCTAssertEqual(visibleCalculator(), beforeReload)
        model.suspendChatObservation()
        let execution = try await runs.getRunExecutionStatus(created.runId)
        guard case .number(let revision)? = execution.sharedBudget?.objectValue?["revision"] else {
            XCTFail("Execution status must expose the shared budget revision")
            throw VoiceProtocolError.incompatible
        }
        _ = try await runs.extendSharedBudget(created.runId, extension: .init(
            idempotencyKey: UUID().uuidString, expectedRevision: Int(revision),
            limits: ["maxRequests": .number(2)]))
        let afterExtension = try await runs.getRunRecovery(created.runId)
        XCTAssertEqual(afterExtension.statusDetail, "waiting_for_budget")
        _ = try await runs.resumeInterruptedRun(created.runId)
        try await eventually("Explicit resume completes without repeating the calculator", timeout: 60) {
            try await runs.getRun(created.runId).status == .completed
        }
        let result = try await runs.getRunResult(created.runId)
        let finalCalculator = result.message?.content.filter {
            $0.type == "tool_invocation" && ($0.functionName == calculator || $0.toolId == calculator)
        } ?? []
        XCTAssertEqual(finalCalculator.count, 1)
        XCTAssertEqual(finalCalculator.first?.toolInvocationId, saved.first?.toolInvocationId)
        XCTAssertTrue(result.message?.content.compactMap(\.text).joined(separator: " ").contains("PARTIAL_PAUSE_RESUMED_5") == true)
        let evidence = XCTAttachment(string: "conversation=\(chat.id) run=\(created.runId); canonical calculator identity/status retained during budget pause and full native history reload; explicit extension/resume; final calculator count=1")
        evidence.name = "Live-retained-tool-pause-evidence"; evidence.lifetime = .keepAlways; add(evidence)
    }

    private func eventually(_ message: String, timeout: TimeInterval,
                            condition: () async throws -> Bool) async throws {
        let deadline = Date().addingTimeInterval(timeout)
        while Date() < deadline {
            if try await condition() { return }
            try await Task.sleep(nanoseconds: 500_000_000)
        }
        XCTFail(message)
        throw URLError(.timedOut)
    }
}

/// Real backend requests with the successful approval response deliberately hidden from the review.
/// This qualifies the client uncertainty boundary, not physical packet-loss or spoken approval.
@MainActor private final class LostLiveApprovalResponse: VoiceRunReviewServing {
    let runs: RunsService
    private(set) var submissions = 0
    init(runs: RunsService) { self.runs = runs }
    var authorizationGeneration: UUID? { runs.authorizationGeneration }
    func approvalDecisionScope() async throws -> VoiceApprovalDecisionScope { try await runs.approvalDecisionScope() }
    func getRunRecovery(_ id: String) async throws -> RunRecoveryResponse { try await runs.getRunRecovery(id) }
    func getRunResult(_ id: String) async throws -> RunResultResponse { try await runs.getRunResult(id) }
    func approveRunApproval(_ id: String, approvalRequestId: String) async throws {
        submissions += 1
        try await runs.approveRunApproval(id, approvalRequestId: approvalRequestId)
        throw URLError(.networkConnectionLost)
    }
    func rejectRunApproval(_ id: String, approvalRequestId: String) async throws {
        XCTFail("This fixture exercises only the owned calculator approval")
        throw VoiceProtocolError.incompatible
    }
    func cancelRun(_ id: String) async throws { try await runs.cancelRun(id) }
}

/// Mutable cleanup ownership stays on the same actor as the acceptance session.
@MainActor private final class LiveAcceptanceRuns {
    var ids: [String]

    init(_ ids: [String] = []) {
        self.ids = ids
    }
}
