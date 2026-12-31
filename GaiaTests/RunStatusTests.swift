import GaiaSDK
import XCTest
@testable import Gaia

final class RunStatusPresentationTests: XCTestCase {
    func testWatcherRunProvenanceAndFunctionCatalogSchema() throws {
        let run = try JSONDecoder().decode(RunDTO.self, from: Data(#"{"id":"r","conversationId":"c","status":"completed","origin":"watcher","watcherId":"w","watcherCheckId":"check"}"#.utf8))
        XCTAssertEqual(run.origin, "watcher")
        XCTAssertEqual(run.watcherId, "w")
        XCTAssertEqual(run.watcherCheckId, "check")
        let function = try JSONDecoder().decode(ToolFunction.self, from: Data(#"{"name":"inventory","parameters":{"type":"object","properties":{"sku":{"type":"string"}},"required":["sku"]}}"#.utf8))
        XCTAssertEqual(function.parameters?["required"], .array([.string("sku")]))
    }

    func testAllRunStatusesAndDetailsHaveTruthfulLabels() throws {
        for (status, label) in [(RunStatus.queued, "Queued"), (.running, "Running"), (.completed, "Completed"),
                                (.failed, "Failed"), (.cancelled, "Cancelled")] {
            XCTAssertEqual(RunStatusPresentation.label(for: try statusRun(status: status)), label)
        }
        for (detail, label) in [("cancelling", "Cancelling"), ("waiting_for_approval", "Waiting for approval"),
                                ("waiting_for_workspace", "Preparing workspace"), ("waiting_for_voice_context", "Waiting for your response"),
                                ("waiting_for_recovery", "Paused for recovery"), ("waiting_for_budget", "Paused for budget")] {
            XCTAssertEqual(RunStatusPresentation.label(for: try statusRun(detail: detail)), label)
        }
        let run = try statusRun()
        XCTAssertEqual(RunStatusPresentation.label(for: run, context: .init(reconnectingRunId: "run")), "Reconnecting")
        XCTAssertEqual(RunStatusPresentation.label(for: run, context: .init(approvalRunId: "run", reconnectingRunId: "run")), "Waiting for approval")
        XCTAssertEqual(RunStatusPresentation.label(for: run, context: .init(cancellingRunId: "run", approvalRunId: "run")), "Cancelling")
        XCTAssertEqual(RunStatusPresentation.label(for: try statusRun(status: .completed, detail: "cancelling")), "Completed")
    }

    func testDurationIncludesQueueAndApprovalAndFreezesAtBackendCompletion() throws {
        let run = try statusRun(status: .completed, created: "2026-10-21T12:00:00.000Z", completed: "2026-10-21T12:02:00.999Z")
        for seconds in [1000.0, 2000.0] {
            XCTAssertEqual(RunStatusPresentation.elapsedSeconds(for: run, now: statusNow.addingTimeInterval(seconds)), 120)
            XCTAssertEqual(RunStatusPresentation.duration(for: run, now: statusNow.addingTimeInterval(seconds)), "2m 00s")
        }
        XCTAssertEqual(RunStatusPresentation.duration(for: try statusRun(), now: statusNow.addingTimeInterval(27)), "27s")
        XCTAssertEqual(RunStatusPresentation.duration(for: try statusRun(), now: statusNow.addingTimeInterval(3661)), "1h 01m")
    }

    func testMissingInvalidAndReversedTimestampsNeverInventDuration() throws {
        for created in [nil, "bad", ""] as [String?] {
            XCTAssertNil(RunStatusPresentation.elapsedSeconds(for: try statusRun(created: created), now: statusNow))
        }
        for completed in [nil, "bad", "2026-10-21T11:59:00Z"] as [String?] {
            for status in [RunStatus.completed, .failed, .cancelled] {
                XCTAssertEqual(RunStatusPresentation.duration(for: try statusRun(status: status, completed: completed), now: statusNow), "Duration unavailable")
            }
        }
        XCTAssertNil(RunStatusPresentation.elapsedSeconds(for: try statusRun(created: "2026-10-21T13:00:00Z"), now: statusNow))
    }

    func testKnownTerminalStreamStopsCachedActiveClockUntilPersistedEndArrives() throws {
        let run = try statusRun()
        let context = RunStatusContext(settledRunStatuses: ["run": .completed, "previous": .cancelled])
        XCTAssertTrue(context.isSettled("run"))
        XCTAssertEqual(RunStatusPresentation.label(for: run, context: context), "Completed")
        XCTAssertEqual(RunStatusPresentation.duration(for: run, now: statusNow.addingTimeInterval(900), context: context), "Duration unavailable")
        XCTAssertEqual(RunStatusPresentation.label(for: try statusRun(status: .failed), context: context), "Failed")
    }

    func testFirstVisibleAssistantOwnsOneRowWithoutCombiningHistory() throws {
        let messages = [ChatMessage(id: "user", message: "Ask", isUser: true, runId: "run"),
                        ChatMessage(id: "first", message: "Before tool", isUser: false, runId: "run"),
                        ChatMessage(id: "second", message: "After tool", isUser: false, runId: "run")]
        let anchors = RunStatusAnchors(messages: messages, runs: [try statusRun()], visible: { _ in true })
        XCTAssertEqual(Set(anchors.rows.keys), ["first"])
        XCTAssertTrue(anchors.unanchored.isEmpty)
        XCTAssertEqual(messages.map(\.id), ["user", "first", "second"])
        let window = RunStatusAnchors(messages: messages, runs: [try statusRun()], visible: { $0.id == "second" })
        XCTAssertEqual(Set(window.rows.keys), ["second"])
    }

    func testCollapsedToolAndReasoningCannotHideLaterTextAnchor() throws {
        let tool = MessageContentItem(type: "tool_invocation", text: nil, url: nil, functionName: "weather", status: "completed")
        let messages = [ChatMessage(id: "tool", message: "", isUser: false, content: [tool], runId: "run"),
                        ChatMessage(id: "reasoning", message: "", isUser: false,
                                    content: [MessageContentItem(type: "reasoning_text", text: "Summary", url: nil)], runId: "run"),
                        ChatMessage(id: "answer", message: "Answer", isUser: false, runId: "run")]
        let anchors = RunStatusAnchors(messages: messages, runs: [try statusRun()]) {
            ChatContentVisibility.isVisible($0, intermediate: false, reasoning: false, tools: false)
        }
        XCTAssertEqual(Set(anchors.rows.keys), ["answer"])
        let expanded = RunStatusAnchors(messages: messages, runs: [try statusRun()]) {
            ChatContentVisibility.isVisible($0, intermediate: true, reasoning: true, tools: true)
        }
        XCTAssertEqual(Set(expanded.rows.keys), ["tool"])
    }

    func testResultMessageFallbackAndVoiceExclusion() throws {
        let run = try statusRun(resultMessageId: "backend-result")
        let result = ChatMessage(id: "local-result", message: "Answer", isUser: false, backendMessageId: "backend-result")
        XCTAssertEqual(Set(RunStatusAnchors(messages: [result], runs: [run], visible: { _ in true }).rows.keys), ["local-result"])
        let voice = ChatMessage(message: "Voice", isUser: false, runId: "run", isRealtime: true)
        let anchors = RunStatusAnchors(messages: [voice, result], runs: [run], visible: { _ in true })
        XCTAssertTrue(anchors.rows.isEmpty)
        XCTAssertTrue(anchors.unanchored.isEmpty)
    }

    func testPersistedGPTLiveVoiceMetadataExcludesResultFallbackWithoutChangingRealtimeBehavior() throws {
        let run = try statusRun(resultMessageId: "backend-result")
        for kind in ["spoken", "task_result"] {
            let data = try JSONSerialization.data(withJSONObject: ["id": "backend-result", "role": "assistant", "content": "Voice",
                "voice": ["sessionId": "session", "kind": kind, "taskId": "task", "contextRevision": 2]])
            let apiMessage = try JSONDecoder().decode(Message.self, from: data)
            let message = ChatMessage(apiMessage: apiMessage)
            XCTAssertEqual(message.voice?.kind, kind)
            XCTAssertEqual(message.voice?.contextRevision, 2)
            XCTAssertFalse(message.isRealtime)
            let anchors = RunStatusAnchors(messages: [message], runs: [run], visible: { _ in true })
            XCTAssertTrue(anchors.rows.isEmpty)
            XCTAssertTrue(anchors.unanchored.isEmpty)
            XCTAssertEqual(try JSONDecoder().decode(Message.self, from: JSONEncoder().encode(apiMessage)).voice, apiMessage.voice)
        }
        let legacy = try JSONDecoder().decode(Message.self, from: Data(#"{"id":"legacy","role":"assistant","content":"Answer"}"#.utf8))
        XCTAssertFalse(ChatMessage(apiMessage: legacy).isVoiceMessage)
        XCTAssertNil(legacy.runId)
        let identified = try JSONDecoder().decode(Message.self, from: Data(#"{"id":"identified","role":"assistant","content":"Answer","runId":"run"}"#.utf8))
        XCTAssertEqual(ChatMessage(apiMessage: identified).runId, "run")
    }

    func testMalformedOptionalAssociationsCannotBlockOtherwiseValidMessageHistory() throws {
        let malformed: [Any] = [NSNull(), "not metadata", ["sessionId": "session"], 27]
        for value in malformed {
            let data = try JSONSerialization.data(withJSONObject: ["id": "message", "role": "assistant", "content": "Keep this answer",
                "runId": 123, "voice": value])
            let apiMessage = try JSONDecoder().decode(Message.self, from: data)
            let message = ChatMessage(apiMessage: apiMessage)
            XCTAssertEqual(message.message, "Keep this answer")
            XCTAssertNil(message.runId)
            XCTAssertNil(message.voice)
            XCTAssertFalse(message.isRealtime)
        }
    }

    func testExplicitParentProgressRemainsVisibleWhenDiagnosticAndReasoningTextAreHidden() {
        let update = MessageContentItem(type: "intermediate_text", text: "Checking the details", url: nil, contentItemId: "subagent_update_parent_1")
        let legacy = MessageContentItem(type: "intermediate_text", text: "Diagnostic intermediate", url: nil)
        let reasoning = MessageContentItem(type: "reasoning_text", text: "Hidden reasoning", url: nil, contentItemId: "subagent_update_wrong_type")
        let message = ChatMessage(message: "", isUser: false, content: [legacy, reasoning, update])
        XCTAssertEqual(ChatContentVisibility.items(in: message, intermediate: false, reasoning: false, tools: false), [update])
        XCTAssertEqual(ChatContentVisibility.items(in: message, intermediate: true, reasoning: false, tools: false), [legacy, update])
    }

    func testExplicitParentUpdatesKeepCompletedLiveResultsInlineInCanonicalOrder() throws {
        let saved = try JSONDecoder().decode(Message.self, from: Data(#"""
            {
                "id": "saved-result",
                "role": "assistant",
                "voice": {
                    "sessionId": "session",
                    "kind": "task_result",
                    "taskId": "task"
                },
                "content": [
                    {
                        "type": "text",
                        "text": "Starting the comparison",
                        "contentItemId": "intro"
                    },
                    {
                        "type": "intermediate_text",
                        "text": "Checked the first source",
                        "contentItemId": "subagent_update_parent_1"
                    },
                    {
                        "type": "intermediate_text",
                        "text": "Hidden diagnostic",
                        "contentItemId": "diagnostic"
                    },
                    {
                        "type": "intermediate_text",
                        "text": "Checked the second source",
                        "contentItemId": "subagent_update_parent_2"
                    },
                    {
                        "type": "text",
                        "text": "Final comparison",
                        "contentItemId": "answer"
                    }
                ]
            }
            """#.utf8))
        let message = ChatMessage(apiMessage: saved)
        let originalContent = message.content
        XCTAssertFalse(message.isPending)
        XCTAssertFalse(ChatContentVisibility.collapsesVoiceTaskResult(message, enabled: true))
        let visible = ChatContentVisibility.items(in: message, intermediate: false, reasoning: false, tools: false)
        XCTAssertEqual(visible.map(\.contentItemId), ["intro", "subagent_update_parent_1", "subagent_update_parent_2", "answer"])
        XCTAssertEqual(visible.map(\.text), ["Starting the comparison", "Checked the first source", "Checked the second source", "Final comparison"])
        XCTAssertEqual(message.content, originalContent)
        var streaming = message
        streaming.isPending = true
        XCTAssertFalse(ChatContentVisibility.collapsesVoiceTaskResult(streaming, enabled: true))
        XCTAssertEqual(ChatContentVisibility.items(in: streaming, intermediate: false, reasoning: false, tools: false), visible)
    }

    func testOrdinaryLiveResultsRetainCollapseAndDiagnosticReasoningPreferences() {
        let diagnostic = MessageContentItem(type: "intermediate_text", text: "Diagnostic", url: nil, contentItemId: "diagnostic")
        let reasoning = MessageContentItem(type: "reasoning_text", text: "Reasoning", url: nil, contentItemId: "subagent_update_wrong_type")
        let emptyUpdate = MessageContentItem(type: "intermediate_text", text: "  ", url: nil, contentItemId: "subagent_update_empty")
        let answer = MessageContentItem(type: "text", text: "Final answer", url: nil, contentItemId: "answer")
        let message = ChatMessage(message: "", isUser: false, content: [diagnostic, reasoning, emptyUpdate, answer],
                                  voice: MessageVoiceMetadata(sessionId: "session", kind: "task_result", taskId: "task", runId: "run"))
        XCTAssertTrue(ChatContentVisibility.collapsesVoiceTaskResult(message, enabled: true))
        XCTAssertFalse(ChatContentVisibility.collapsesVoiceTaskResult(message, enabled: false))
        XCTAssertEqual(ChatContentVisibility.items(in: message, intermediate: false, reasoning: false, tools: false), [answer])
        XCTAssertEqual(ChatContentVisibility.items(in: message, intermediate: true, reasoning: false, tools: false), [diagnostic, answer])
        XCTAssertEqual(ChatContentVisibility.items(in: message, intermediate: false, reasoning: true, tools: false), [reasoning, answer])
    }

    func testEveryContentVisibilityCombinationAnchorsOnceToFirstVisibleSegment() throws {
        let messages = [ChatMessage(id: "intermediate", message: "", isUser: false,
                                    content: [MessageContentItem(type: "intermediate_text", text: "Progress", url: nil)], runId: "run"),
                        ChatMessage(id: "reasoning", message: "", isUser: false,
                                    content: [MessageContentItem(type: "reasoning_text", text: "Summary", url: nil)], runId: "run"),
                        ChatMessage(id: "tool", message: "", isUser: false,
                                    content: [MessageContentItem(type: "tool_invocation", text: nil, url: nil,
                                                                 functionName: "weather", status: "completed")], runId: "run"),
                        ChatMessage(id: "answer", message: "Answer", isUser: false, runId: "run")]
        for intermediate in [false, true] {
            for reasoning in [false, true] {
                for tools in [false, true] {
                    let anchors = RunStatusAnchors(messages: messages, runs: [try statusRun()]) {
                        ChatContentVisibility.isVisible($0, intermediate: intermediate, reasoning: reasoning, tools: tools)
                    }
                    let expected = if intermediate {
                        "intermediate"
                    } else if reasoning {
                        "reasoning"
                    } else if tools { "tool" } else { "answer" }
                    XCTAssertEqual(Set(anchors.rows.keys), [expected])
                    XCTAssertTrue(anchors.unanchored.isEmpty)
                }
            }
        }
    }

    func testHiddenToolKeepsRequiredApprovalAndGeneratedMediaVisible() throws {
        let approval = try JSONDecoder().decode(PendingRunApproval.self, from: Data(#"{"approvalRequestId":"approval","checkpointId":"checkpoint","summary":"Approve","status":"pending","createdAt":"2026-10-21T12:00:00Z","gatedToolCalls":[]}"#.utf8))
        let pending = MessageContentItem(type: "tool_invocation", text: nil, url: nil, functionName: "weather",
                                         status: "requires_approval", pendingApproval: approval)
        let images = try JSONDecoder().decode(JSONValue.self, from: Data(#"{"images":[{"mediaId":"saved-image","mimeType":"image/png"}]}"#.utf8))
        let generated = MessageContentItem(type: "tool_invocation", text: nil, url: nil, functionName: "generate_image",
                                           status: "completed", displayResult: images)
        let music = MessageContentItem(type: "tool_invocation", text: nil, url: nil, functionName: "generate_music",
                                       status: "completed", displayResult: .object(["audio": .array([
                                        .object(["type": .string("audio"), "mediaId": .string("song")])
                                       ])]))
        let noPlayer = ChatMessage(message: "", isUser: false, content: [music], runId: "run")
        XCTAssertTrue(ChatContentVisibility.items(in: noPlayer, intermediate: false, reasoning: false,
                                                  tools: false, audio: false).isEmpty)
        for item in [pending, generated, music] {
            let message = ChatMessage(message: "", isUser: false, content: [item], runId: "run")
            XCTAssertTrue(ChatContentVisibility.isVisible(message, intermediate: false, reasoning: false, tools: false))
            XCTAssertEqual(ChatContentVisibility.items(in: message, intermediate: false, reasoning: false, tools: false), [item])
        }
    }

    func testAudioAttachmentsKeepTheirStatusAnchorAndVoiceMetadataSurvivesMapping() throws {
        let audio = MessageContentItem(type: "audio", text: nil, url: nil, mediaId: "audio-id")
        let message = ChatMessage(id: "audio", message: "", isUser: false, content: [audio], runId: "run")
        XCTAssertEqual(ChatContentVisibility.items(in: message, intermediate: false, reasoning: false, tools: false), [audio])
        XCTAssertTrue(ChatContentVisibility.items(in: message, intermediate: false, reasoning: false, tools: false, audio: false).isEmpty)
        let anchors = RunStatusAnchors(messages: [message], runs: [try statusRun()]) {
            ChatContentVisibility.isVisible($0, intermediate: false, reasoning: false, tools: false)
        }
        XCTAssertEqual(Set(anchors.rows.keys), ["audio"])
        let data = Data(#"{"id":"spoken","role":"assistant","content":"Hello","voice":{"sessionId":"call","kind":"spoken","runId":"voice-run","contextRevision":3}}"#.utf8)
        let mapped = ChatMessage(apiMessage: try JSONDecoder().decode(Message.self, from: data))
        XCTAssertEqual(mapped.voice?.runId, "voice-run")
        XCTAssertEqual(mapped.voice?.contextRevision, 3)
        XCTAssertTrue(mapped.isVoiceMessage)
        XCTAssertFalse(mapped.isRealtime)
    }

    func testOnlyActiveRunsWithoutVisibleSegmentsGetStandaloneRow() throws {
        let runs = [try statusRun(id: "running"), try statusRun(id: "queued", status: .queued),
                    try statusRun(id: "completed", status: .completed)]
        XCTAssertEqual(Set(RunStatusAnchors(messages: [], runs: runs, visible: { _ in true }).unanchored.map(\.id)), ["running", "queued"])
    }

    func testPreferenceDefaultsOnAndRetainsPersistedOff() throws {
        let suite = "RunStatusTests.\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let settings = SettingsManager(defaults: defaults)
        XCTAssertTrue(settings.showRunStatusAndDuration)
        settings.showRunStatusAndDuration = false
        XCTAssertFalse(SettingsManager(defaults: defaults).showRunStatusAndDuration)
        settings.showRunStatusAndDuration = true
        XCTAssertTrue(SettingsManager(defaults: defaults).showRunStatusAndDuration)
    }
}

@MainActor
final class ConversationRunsTests: XCTestCase {
    func testFinishedHistoryReconcilesOnceOnResumeWithoutPolling() async throws {
        let service = StatusRunServiceStub()
        service.history = [try statusRun(status: .completed)]
        let model = ConversationRunsViewModel(service: service, delay: { throw StatusTestError.stop })
        model.observe(conversationId: "chat", activeRunId: nil)
        await eventually { model.runs.count == 1 }
        model.suspend()
        model.observe(conversationId: "chat", activeRunId: nil)
        for _ in 0..<100 { await Task.yield() }
        XCTAssertEqual(service.historyRequests, ["chat", "chat"])
        XCTAssertTrue(service.getRequests.isEmpty)
        model.suspend()
    }

    func testResumeDiscoversRunCompletedByAnotherClientWhileSuspended() async throws {
        let service = StatusRunServiceStub()
        service.history = [try statusRun(id: "old", status: .completed)]
        let model = ConversationRunsViewModel(service: service, delay: { await Task.yield() })
        model.observe(conversationId: "chat", activeRunId: nil)
        await eventually { model.runs.count == 1 }
        model.suspend()
        service.history.append(try statusRun(id: "new", status: .completed,
                                            completed: "2026-10-21T12:02:00Z"))
        service.holdHistory = true
        model.observe(conversationId: "chat", activeRunId: nil)
        await eventually { service.historyContinuation != nil }
        XCTAssertEqual(model.runs.map(\.id), ["old"], "Keep existing rows during reconciliation")
        service.historyContinuation?.resume(returning: service.history)
        service.historyContinuation = nil
        await eventually { model.runs.count == 2 }
        for _ in 0..<100 { await Task.yield() }
        XCTAssertEqual(service.historyRequests.count, 2)
        XCTAssertTrue(service.getRequests.isEmpty, "Completed history must not start polling")
        XCTAssertEqual(model.runs.first(where: { $0.id == "new" })?.completedAt, "2026-10-21T12:02:00Z")
        model.suspend()
    }

    func testNewPersistedSequenceDiscoversCompletedRunWithoutSuspending() async throws {
        let service = StatusRunServiceStub()
        service.history = [try statusRun(id: "old", status: .completed)]
        let model = ConversationRunsViewModel(service: service, delay: { await Task.yield() })
        model.observe(conversationId: "chat", activeRunId: nil, latestMessageSequence: 2)
        await eventually { model.runs.count == 1 }
        service.history.append(try statusRun(id: "new", status: .completed))
        model.observe(conversationId: "chat", activeRunId: nil, latestMessageSequence: 4)
        await eventually { model.runs.count == 2 }
        model.observe(conversationId: "chat", activeRunId: nil, latestMessageSequence: 4)
        for _ in 0..<100 { await Task.yield() }
        XCTAssertEqual(service.historyRequests.count, 2, "An unchanged revision must not relist history")
        XCTAssertTrue(service.getRequests.isEmpty)
        model.suspend()
    }

    func testFastCompletionDiscoversUnknownSettledIdWithoutRelistingHistory() async throws {
        let service = StatusRunServiceStub()
        let model = ConversationRunsViewModel(service: service, delay: { await Task.yield() })
        model.observe(conversationId: "chat", activeRunId: nil)
        await eventually { service.historyRequests.count == 1 }
        service.updates = [.success(try statusRun(status: .completed))]
        model.observe(conversationId: "chat", activeRunId: nil, settledRunStatuses: ["run": .completed])
        await eventually { model.runs.count == 1 }
        for _ in 0..<100 { await Task.yield() }
        XCTAssertEqual(service.historyRequests.count, 1)
        XCTAssertEqual(service.getRequests, ["run"])
        model.suspend()
    }

    func testOnlyActiveIdsRefreshUntilTerminalSnapshotThenStop() async throws {
        let service = StatusRunServiceStub()
        service.history = [try statusRun(), try statusRun(id: "finished", status: .completed)]
        service.updates = [.success(try statusRun(status: .running)), .success(try statusRun(status: .completed, completed: "2026-10-21T12:02:00Z"))]
        let model = ConversationRunsViewModel(service: service, delay: { await Task.yield() })
        model.observe(conversationId: "chat", activeRunId: "run")
        await eventually { model.runs.first(where: { $0.id == "run" })?.status == .completed }
        for _ in 0..<100 { await Task.yield() }
        XCTAssertEqual(service.historyRequests.count, 1)
        XCTAssertEqual(service.getRequests, ["run", "run"])
        XCTAssertEqual(model.runs.first(where: { $0.id == "run" })?.completedAt, "2026-10-21T12:02:00Z")
        model.suspend()
    }

    func testNewRunIdRefreshDoesNotRelistFinishedHistory() async throws {
        let service = StatusRunServiceStub()
        service.history = [try statusRun(id: "previous", status: .completed)]
        let model = ConversationRunsViewModel(service: service, delay: { throw StatusTestError.stop })
        model.observe(conversationId: "chat", activeRunId: nil)
        await eventually { model.runs.count == 1 }
        service.updates = [.success(try statusRun(status: .completed))]
        model.observe(conversationId: "chat", activeRunId: "run")
        await eventually { model.runs.count == 2 }
        XCTAssertEqual(service.historyRequests.count, 1)
        XCTAssertEqual(service.getRequests, ["run"])
        model.suspend()
    }

    func testStreamTerminalOutcomeBoundsStaleActiveMetadataReadsAcrossResume() async throws {
        let service = StatusRunServiceStub()
        service.history = [try statusRun()]
        service.updates = try (0..<5).map { _ in .success(try statusRun()) }
        let model = ConversationRunsViewModel(service: service, delay: { await Task.yield() })
        model.observe(conversationId: "chat", activeRunId: nil, settledRunStatuses: ["run": .completed])
        await eventually { service.getRequests.count == 3 }
        model.suspend()
        model.observe(conversationId: "chat", activeRunId: nil, settledRunStatuses: ["run": .completed])
        for _ in 0..<100 { await Task.yield() }
        XCTAssertEqual(service.getRequests.count, 3)
        XCTAssertEqual(service.historyRequests.count, 2)
        model.suspend()
    }

    func testMetadataFailuresAreBoundedAndKeepHistoryAvailable() async throws {
        let service = StatusRunServiceStub()
        service.history = [try statusRun()]
        let model = ConversationRunsViewModel(service: service, delay: { await Task.yield() })
        model.observe(conversationId: "chat", activeRunId: nil)
        await eventually { service.getRequests.count == 3 }
        for _ in 0..<100 { await Task.yield() }
        XCTAssertEqual(service.getRequests.count, 3)
        XCTAssertEqual(model.runs.count, 1)
        model.suspend()
        service.updates = [.success(try statusRun(status: .completed))]
        model.observe(conversationId: "chat", activeRunId: nil)
        await eventually { model.runs.first?.status == .completed }
        XCTAssertEqual(service.getRequests.count, 4)
        XCTAssertEqual(service.historyRequests.count, 2)
        model.suspend()

        let offline = StatusRunServiceStub()
        offline.failHistory = true
        let failing = ConversationRunsViewModel(service: offline, delay: { await Task.yield() })
        failing.observe(conversationId: "chat", activeRunId: nil)
        await eventually { offline.historyRequests.count == 3 }
        for _ in 0..<100 { await Task.yield() }
        XCTAssertEqual(offline.historyRequests.count, 3)
        XCTAssertTrue(failing.runs.isEmpty)
        failing.suspend()
    }

    func testSuspendAndConversationSwitchIgnoreLateResponse() async throws {
        let service = StatusRunServiceStub()
        service.holdHistory = true
        let model = ConversationRunsViewModel(service: service, delay: { throw StatusTestError.stop })
        model.observe(conversationId: "chat", activeRunId: nil)
        await eventually { service.historyContinuation != nil }
        model.suspend()
        service.historyContinuation?.resume(returning: [try statusRun()])
        service.historyContinuation = nil
        for _ in 0..<100 { await Task.yield() }
        XCTAssertTrue(model.runs.isEmpty)
        service.holdHistory = false
        service.history = [try statusRun(), try statusRun(id: "other", conversationId: "other", status: .completed)]
        model.observe(conversationId: "other", activeRunId: nil)
        await eventually { model.runs.count == 1 }
        XCTAssertEqual(model.runs.map(\.id), ["other"])
        model.suspend()
    }

    func testWrongConversationOrRunResponseIsBoundedAndNeverDisplayed() async throws {
        let service = StatusRunServiceStub()
        service.updates = [.success(try statusRun(conversationId: "other")), .success(try statusRun(id: "other")), .success(try statusRun(conversationId: "other"))]
        let model = ConversationRunsViewModel(service: service, delay: { await Task.yield() })
        model.observe(conversationId: "chat", activeRunId: "run")
        await eventually { service.getRequests.count == 3 }
        XCTAssertTrue(model.runs.isEmpty)
        model.suspend()
    }

    func testSuspendInvalidatesAnIndividualRunResponse() async throws {
        let service = StatusRunServiceStub()
        service.history = [try statusRun()]
        service.holdGet = true
        let model = ConversationRunsViewModel(service: service, delay: { throw StatusTestError.stop })
        model.observe(conversationId: "chat", activeRunId: "run")
        await eventually { service.getContinuation != nil }
        model.suspend()
        service.getContinuation?.resume(returning: try statusRun(status: .completed))
        service.getContinuation = nil
        for _ in 0..<100 { await Task.yield() }
        XCTAssertEqual(model.runs.first?.status, .running)
        XCTAssertEqual(service.getRequests, ["run"])
    }

    private func eventually(_ condition: () -> Bool, file: StaticString = #filePath, line: UInt = #line) async {
        for _ in 0..<2000 {
            if condition() { return }
            await Task.yield()
        }
        XCTFail("Run metadata condition did not settle", file: file, line: line)
    }
}

private enum StatusTestError: Error { case stop }

@MainActor
private final class StatusRunServiceStub: RunStatusServing {
    var history: [RunDTO] = []
    var updates: [Result<RunDTO, Error>] = []
    var historyRequests: [String] = []
    var getRequests: [String] = []
    var failHistory = false
    var holdHistory = false
    var historyContinuation: CheckedContinuation<[RunDTO], Error>?
    var holdGet = false
    var getContinuation: CheckedContinuation<RunDTO, Error>?

    func listConversationRuns(conversationId: String) async throws -> [RunDTO] {
        historyRequests.append(conversationId)
        if holdHistory { return try await withCheckedThrowingContinuation { historyContinuation = $0 } }
        if failHistory { throw StatusTestError.stop }
        return history
    }

    func getRun(_ runId: String) async throws -> RunDTO {
        getRequests.append(runId)
        if holdGet { return try await withCheckedThrowingContinuation { getContinuation = $0 } }
        guard !updates.isEmpty else { throw StatusTestError.stop }
        return try updates.removeFirst().get()
    }
}

private let statusNow = Date(timeIntervalSince1970: 1_792_584_000) // 2026-10-21T12:00:00Z

private func statusRun(id: String = "run", conversationId: String = "chat", status: RunStatus = .running,
                       detail: String? = nil, created: String? = "2026-10-21T12:00:00Z", completed: String? = nil,
                       resultMessageId: String? = nil) throws -> RunDTO {
    var json: [String: Any] = ["id": id, "conversationId": conversationId, "status": status.rawValue]
    json["statusDetail"] = detail
    json["createdAt"] = created
    json["completedAt"] = completed
    json["resultMessageId"] = resultMessageId
    return try JSONDecoder().decode(RunDTO.self, from: JSONSerialization.data(withJSONObject: json))
}

#if canImport(UIKit)
import SwiftUI

/// Native rendering evidence for the supplementary row, independent of backend availability.
@MainActor
final class RunStatusLayoutTests: XCTestCase {
    func testCompactWideAndAccessibleRunRows() throws {
        let active = ISO8601DateFormatter().string(from: Date().addingTimeInterval(-27))
        let runs = [try statusRun(id: "queued", status: .queued, created: active),
                    try statusRun(id: "running", created: active),
                    try statusRun(id: "approval", detail: "waiting_for_approval", created: active),
                    try statusRun(id: "completed", status: .completed, completed: "2026-10-21T12:02:00Z"),
                    try statusRun(id: "failed", status: .failed, completed: "2026-10-21T12:00:42Z"),
                    try statusRun(id: "cancelled", status: .cancelled, completed: "2026-10-21T12:00:15Z")]
        for (name, width, size, scheme) in [
            ("compact-dark", 320.0, DynamicTypeSize.large, ColorScheme.dark),
            ("wide-light", 760.0, .large, .light),
            ("compact-accessibility", 320.0, .accessibility3, .dark)
        ] {
            let content = VStack(alignment: .leading, spacing: 24) {
                ForEach(runs) { run in
                    VStack(alignment: .leading, spacing: 4) {
                        RunStatusRow(run: run)
                        Text("Assistant response").font(.body).fixedSize(horizontal: false, vertical: true)
                    }
                }
            }
            .padding(20)
            .frame(width: width, alignment: .leading)
            .background(Color(uiColor: .systemBackground))
            .tint(.primary)
            .environment(\.dynamicTypeSize, size)
            .environment(\.colorScheme, scheme)
            let renderer = ImageRenderer(content: content)
            renderer.scale = 2
            let image = try XCTUnwrap(renderer.uiImage)
            XCTAssertEqual(image.size.width, width, accuracy: 1)
            let attachment = XCTAttachment(image: image)
            attachment.name = "Run-rows-" + name
            attachment.lifetime = .keepAlways
            add(attachment)
        }
    }
}
#endif

final class WatcherArgumentValidationTests: XCTestCase {
    private let schema: [String: JSONValue] = [
        "required": .array([.string("location")]),
        "properties": .object([
            "location": .object(["type": .string("string")]),
            "unit": .object(["type": .string("string"), "enum": .array([.string("Fahrenheit"), .string("Celsius")])]),
            "count": .object(["type": .string("integer")])
        ])
    ]

    func testRequiredArgumentsRejectNullPlaceholderAndAcceptAbsentOptionalValue() {
        XCTAssertNotNil(WatcherArguments.validationMessage(for: [:], schema: schema))
        XCTAssertNotNil(WatcherArguments.validationMessage(for: ["location": .null], schema: schema))
        XCTAssertNil(WatcherArguments.validationMessage(for: ["location": .string("Oslo")], schema: schema))
    }

    func testTypedAndEnumeratedFieldsValidateUserEditedJSON() {
        let location = JSONValue.string("Oslo")
        XCTAssertNil(WatcherArguments.validationMessage(for: ["location": location, "unit": .string("Fahrenheit"), "count": .number(2)], schema: schema))
        XCTAssertNotNil(WatcherArguments.validationMessage(for: ["location": location, "unit": .string("unadvertised")], schema: schema))
        XCTAssertNotNil(WatcherArguments.validationMessage(for: ["location": location, "count": .number(2.5)], schema: schema))
        XCTAssertNotNil(WatcherArguments.validationMessage(for: ["location": location, "count": .string("-")], schema: schema))
    }

    func testPreservesExtendedSchemaTypesForServerValidation() {
        let nullable: [String: JSONValue] = [
            "required": .array([.string("note")]),
            "properties": .object(["note": .object(["type": .array([.string("string"), .string("null")])])])
        ]
        XCTAssertNil(WatcherArguments.validationMessage(for: ["note": .null], schema: nullable))
    }
}


final class WatcherMatchSettingsTests: XCTestCase {
    func testWatchAgainSeedsFromCompletedWatcherAndCreatesWithoutItsIdentity() throws {
        let json = #"{"id":"original","name":"Playlist","status":"completed","instruction":"New tracks","observe":{"kind":"tool","function":"get_playlist_items","arguments":{"playlistId":"abc"}},"repeat":"once","firstCheck":"evaluate","conversationId":"chat","model":"selected"}"#
        let watcher = try JSONDecoder().decode(Watcher.self, from: Data(json.utf8))
        let target = WatcherEditorTarget.again(watcher)
        XCTAssertNil(target.original)
        XCTAssertEqual(target.seed?.observe, watcher.observe)
        XCTAssertEqual(WatcherEditorTarget.edit(watcher).original?.id, watcher.id)

        var settings = WatcherMatchSettings(target.seed)
        settings.baseline = target.isWatchAgain
        var body: [String: JSONValue] = [:]
        try settings.apply(to: &body, original: target.original)
        XCTAssertEqual(body["firstCheck"], .string("baseline"))
        XCTAssertEqual(body["conversationId"], .string("chat"))
        XCTAssertEqual(body["model"], .string("selected"))
        XCTAssertEqual(watcher.firstCheck, "evaluate")
    }

    func testCooldownUsesServerBounds() throws {
        var settings = WatcherMatchSettings(nil)
        var body: [String: JSONValue] = [:]
        settings.cooldown = "86400"
        try settings.apply(to: &body, original: nil)
        XCTAssertEqual(body["cooldownSeconds"], .number(86400))
        settings.cooldown = "86401"
        XCTAssertThrowsError(try settings.apply(to: &body, original: nil))
    }

    func testExistingModelCannotBeSilentlyClearedButNewCopyCanInherit() throws {
        let json = #"{"id":"w","name":"Inventory","instruction":"Check stock","status":"active","observe":{},"repeat":"once","model":"saved"}"#
        let watcher = try JSONDecoder().decode(Watcher.self, from: Data(json.utf8))
        var settings = WatcherMatchSettings(watcher)
        settings.model = " "
        var body: [String: JSONValue] = [:]
        XCTAssertThrowsError(try settings.apply(to: &body, original: watcher))
        try settings.apply(to: &body, original: nil)
        XCTAssertNil(body["model"])
    }

    func testExplicitQuietFirstCheckPersistsForAnOngoingCondition() throws {
        var settings = WatcherMatchSettings(nil)
        settings.baseline = true
        var body: [String: JSONValue] = [:]
        try settings.apply(to: &body, original: nil)
        XCTAssertEqual(body["firstCheck"], .string("baseline"))
    }

    func testChangingMatchPolicyIncludesExplicitEvaluationOverride() throws {
        var settings = WatcherMatchSettings(nil)
        settings.behavior = "transition"
        settings.baseline = false
        var body: [String: JSONValue] = [:]
        try settings.apply(to: &body, original: nil)
        XCTAssertEqual(body["matchBehavior"], .string("transition"))
        XCTAssertEqual(body["firstCheck"], .string("evaluate"))
    }
}

final class WatcherScheduleDraftTests: XCTestCase {
    func testToolDefaultsToFiveMinutesAndEventDefaultsToEveryEvent() throws {
        let tool = WatcherScheduleDraft(schedule: nil, event: false)
        XCTAssertEqual(tool.choice, .interval(300))
        XCTAssertEqual(try tool.value(), .object(["intervalSeconds": .number(300)]))
        let event = WatcherScheduleDraft(schedule: nil, event: true)
        XCTAssertEqual(event.choice, .eachEvent)
        XCTAssertNil(try event.value())
    }

    func testCustomIntervalsRoundTripAndRespectServerBounds() throws {
        let stored: [String: JSONValue] = ["intervalSeconds": .number(47)]
        var draft = WatcherScheduleDraft(schedule: stored, event: false)
        XCTAssertEqual(draft.choice, .custom)
        XCTAssertEqual(try draft.value(), .object(stored))
        for value in ["0", "31536001", "5.5"] {
            draft.customSeconds = value
            XCTAssertThrowsError(try draft.value())
        }
    }

    func testCalendarRoundTripAndSwitchingModesUsesOnlyNewSchedule() throws {
        let stored: [String: JSONValue] = ["recurrenceRule": .string("0 9 * * 1"), "timezone": .string("UTC")]
        var draft = WatcherScheduleDraft(schedule: stored, event: true)
        XCTAssertEqual(draft.choice, .calendar)
        XCTAssertEqual(try draft.value(), .object(stored))
        draft.choice = .interval(3_600)
        XCTAssertEqual(try draft.value(), .object(["intervalSeconds": .number(3_600)]))
        draft.choice = .eachEvent
        XCTAssertNil(try draft.value())
    }
}
