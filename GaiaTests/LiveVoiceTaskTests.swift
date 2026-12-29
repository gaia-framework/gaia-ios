import GaiaSDK
import XCTest
@testable import Gaia

@MainActor final class DeskReviewPresentationTests: XCTestCase {
    func testReviewLinksRequireCompletedDeskToolMetadata() {
        let first = UUID().uuidString
        let second = UUID().uuidString
        func result(_ id: String, status: String = "pending") -> JSONValue {
            .object(["reviewId": .string(id), "status": .string(status)])
        }
        func item(_ data: JSONValue, type: String = "tool_invocation", status: String = "completed",
                  function: String = "prepare_desk_item") -> MessageContentItem {
            MessageContentItem(type: type, text: nil, url: nil, functionName: function,
                               status: status, displayResult: data)
        }
        let ignored = UUID().uuidString
        let inputs = [
            item(result(ignored), type: "text"),
            item(result(ignored), type: "image"),
            item(result(ignored), function: "other"),
            item(result(ignored), status: "failed"),
            item(result(ignored, status: "completed")),
            item(result("invalid")),
            item(result(first)),
            item(result(first.lowercased())),
            item(.object(["value": result(second)]))
        ]
        XCTAssertEqual(DeskReviewLinks.reviewIDs(in: inputs), [first.lowercased(), second.lowercased()])
    }

    func testOnlySendingShowsTheFinalRecipientConfirmation() throws {
        let account = DeskAccount(provider: .google, accountId: "mailbox", label: "Work",
                                  grants: ["gmail.drafts", "gmail.send"])
        func confirmation(_ kind: DeskKind) throws -> DeskConfirmation {
            let fields: [String: Any] = [
                "kind": kind.rawValue, "title": "Plan", "body": "Discuss supplies.",
                "provider": "google", "providerAccountId": "mailbox",
                "to": ["owner@example.test"], "cc": ["team@example.test"], "bcc": ["reviewer@example.test"]
            ]
            let payload: [String: Any] = [
                "id": UUID().uuidString, "input": fields, "revision": 7, "status": "pending",
                "createdAt": "2026-01-01T00:00:00Z", "expiresAt": "2026-01-02T00:00:00Z",
                "details": ["Plan"], "digest": String(repeating: "a", count: 64)
            ]
            let data = try JSONSerialization.data(withJSONObject: payload)
            return DeskConfirmation(item: try JSONDecoder().decode(DeskItem.self, from: data), account: account)
        }
        let draft = try confirmation(.draft)
        XCTAssertEqual(draft.title, "Save this draft?")
        XCTAssertTrue(draft.message.contains("No email will be sent."))
        let send = try confirmation(.send)
        XCTAssertEqual(send.title, "Send this email now?")
        for expected in ["Work · Google", "Revision 7", "To · owner@example.test",
                         "Cc · team@example.test", "Bcc · reviewer@example.test"] {
            XCTAssertTrue(send.message.contains(expected))
        }
        XCTAssertFalse(send.message.contains("No email will be sent."))
    }

    func testReviewTimestampDistinguishesBothOccurrencesOfARepeatedHour() throws {
        let zone = try XCTUnwrap(TimeZone(identifier: "America/New_York"))
        let before = try XCTUnwrap(ISO8601DateFormatter().date(from: "2026-11-01T05:30:00Z"))
        let after = before.addingTimeInterval(3600)
        XCTAssertNotEqual(DeskItem.localTimestamp(before, zone: zone), DeskItem.localTimestamp(after, zone: zone))
    }
}

@MainActor final class LiveVoiceTaskTests: XCTestCase {
    func testScopedDecisionRecordsSeparateServersAccountsAndPreserveSameAccountUncertaintyAfterLogout() async throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: directory) }
        let first = try VoiceApprovalDecisionScope(server: "HTTPS://Example.invalid:443/api/v1", accountId: "account-a")
        let equivalent = try VoiceApprovalDecisionScope(server: "https://example.invalid/api/v1", accountId: "account-a")
        let otherAccount = try VoiceApprovalDecisionScope(server: first.server, accountId: "account-b")
        let otherServer = try VoiceApprovalDecisionScope(server: "https://other.invalid/api/v1", accountId: "account-a")
        XCTAssertEqual(first, equivalent)
        XCTAssertNotEqual(first.serverComponent, otherServer.serverComponent)
        XCTAssertNotEqual(first.accountComponent, otherAccount.accountComponent)
        let runs = VoiceReviewFixture()
        runs.scope = first
        let review = VoiceTaskReview(runs: runs, scopedDecisions: { VoiceApprovalDecisionStore(directory: directory, scope: $0) })
        await review.refresh(runIds: ["run"], conversationId: "conversation")
        await review.decide(runId: "run", approvalId: "approval", decision: .approving) // Uncertain response.
        XCTAssertEqual(runs.approvals, 1)
        runs.authorizationGeneration = UUID(); runs.scope = nil
        NotificationCenter.default.post(name: .gaiaSessionEnding, object: nil)
        for _ in 0..<200 where !review.items.isEmpty { try await Task.sleep(nanoseconds: 1_000_000) }
        XCTAssertTrue(review.items.isEmpty)
        for scope in [otherAccount, otherServer] {
            runs.authorizationGeneration = UUID(); runs.scope = scope
            review.clear()
            await review.refresh(runIds: ["run"], conversationId: "conversation")
            XCTAssertNil(review.items.first?.decision)
            XCTAssertNil(review.items.first?.acknowledgment)
            XCTAssertEqual(review.items.first?.approvalForReview?.approvalRequestId, "approval")
        }
        runs.authorizationGeneration = UUID(); runs.scope = equivalent
        review.clear()
        await review.refresh(runIds: ["run"], conversationId: "conversation")
        XCTAssertNotNil(review.items.first?.decision)
        await review.decide(runId: "run", approvalId: "approval", decision: .approving)
        XCTAssertEqual(runs.approvals, 1, "Logout must not erase an uncertain side-effect guard")
        XCTAssertNil(review.items.first?.acknowledgment)
    }

    func testLateAcknowledgmentStaysInItsCapturedScopeAcrossAccountSwitch() async throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: directory) }
        let first = try VoiceApprovalDecisionScope(server: "https://example.invalid/api/v1", accountId: "first")
        let second = try VoiceApprovalDecisionScope(server: first.server, accountId: "second")
        let runs = VoiceReviewFixture(); runs.scope = first; runs.decisionSucceeds = true
        let started = expectation(description: "Scoped decision request in flight")
        let (response, continuation) = AsyncStream<Void>.makeStream()
        runs.decisionWait = {
            started.fulfill(); var iterator = response.makeAsyncIterator(); _ = await iterator.next()
        }
        let review = VoiceTaskReview(runs: runs, scopedDecisions: { VoiceApprovalDecisionStore(directory: directory, scope: $0) })
        await review.refresh(runIds: ["run"], conversationId: "conversation")
        let pending = Task { await review.decide(runId: "run", approvalId: "approval", decision: .rejecting) }
        defer { continuation.finish(); pending.cancel() }
        await fulfillment(of: [started], timeout: 2)
        runs.authorizationGeneration = UUID(); runs.scope = second
        NotificationCenter.default.post(name: .gaiaAuthorizationChanged, object: nil)
        for _ in 0..<200 where !review.items.isEmpty { try await Task.sleep(nanoseconds: 1_000_000) }
        XCTAssertTrue(review.items.isEmpty)
        continuation.yield(())
        await pending.value
        await review.refresh(runIds: ["run"], conversationId: "conversation")
        XCTAssertNil(review.items.first?.acknowledgment)
        XCTAssertNotNil(review.items.first?.approvalForReview)
        XCTAssertNil(try VoiceApprovalDecisionStore(directory: directory, scope: second).pending(runId: "run"))
        runs.authorizationGeneration = UUID(); runs.scope = first
        review.clear()
        await review.refresh(runIds: ["run"], conversationId: "conversation")
        XCTAssertEqual(review.items.first?.displayStatus, "Confirming decision")
        XCTAssertEqual(review.items.first?.acknowledgment?.toolStatus, "rejected")
        XCTAssertEqual(runs.rejections, 1)
    }

    func testUnscopedLegacyReceiptIsReadOnlyUncertainGuardAndCannotMaskNewRequest() async throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: directory) }
        let legacy = VoiceApprovalDecisionStore(directory: directory)
        try legacy.put(runId: "run", marker: VoiceApprovalDecisionMarker(approvalId: "approval", decision: "approving"))
        try legacy.acknowledge(runId: "run", approvalId: "approval", tools: [])
        let scope = try VoiceApprovalDecisionScope(server: "https://example.invalid/api/v1", accountId: "account")
        let scoped = VoiceApprovalDecisionStore(directory: directory, scope: scope)
        XCTAssertNil(try scoped.pending(runId: "run")?.acknowledgment)
        XCTAssertThrowsError(try scoped.put(runId: "run", marker: VoiceApprovalDecisionMarker(approvalId: "approval", decision: "approving")))
        try scoped.remove(runId: "run", approvalId: "approval")
        XCTAssertEqual(try legacy.pending(runId: "run")?.acknowledgment?.toolStatus, "approved")
        let runs = VoiceReviewFixture(); runs.approvalId = "new-approval"; runs.decisionSucceeds = true
        let review = VoiceTaskReview(runs: runs, decisions: scoped)
        await review.refresh(runIds: ["run"], conversationId: "conversation")
        XCTAssertNotNil(review.items.first?.approvalForReview)
        await review.decide(runId: "run", approvalId: "new-approval", decision: .rejecting)
        XCTAssertEqual(runs.rejections, 1)
        XCTAssertEqual(review.items.first?.displayStatus, "Confirming decision")
        for invalid in ["https://user:secret@example.invalid/api/v1", "https://example.invalid/api/v1?token=secret", "file:///tmp/test"] {
            XCTAssertThrowsError(try VoiceApprovalDecisionScope(server: invalid, accountId: "account"))
        }
        XCTAssertThrowsError(try VoiceApprovalDecisionScope(server: scope.server, accountId: " "))
    }

    func testAcknowledgedDecisionsDoNotKeepAskingForApprovalThroughStaleRecoveryAndReopening() async throws {
        for decision in [RunApprovalDecisionInFlight.approving, .rejecting] {
            let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
            defer { try? FileManager.default.removeItem(at: directory) }
            let runs = VoiceReviewFixture()
            runs.decisionSucceeds = true
            let review = VoiceTaskReview(runs: runs, decisions: VoiceApprovalDecisionStore(directory: directory))
            await review.refresh(runIds: ["run"], conversationId: "conversation")
            await review.decide(runId: "run", approvalId: "approval", decision: decision)
            XCTAssertEqual(review.items.first?.displayStatus, "Confirming decision")
            XCTAssertFalse(review.needsAttention)
            XCTAssertNil(review.items.first?.approvalForReview)
            review.clear()
            let reopened = VoiceTaskReview(runs: runs, decisions: VoiceApprovalDecisionStore(directory: directory))
            await reopened.refresh(runIds: ["run"], conversationId: "conversation")
            XCTAssertEqual(reopened.items.first?.displayStatus, "Confirming decision")
            XCTAssertNil(reopened.items.first?.approvalForReview)
            await reopened.decide(runId: "run", approvalId: "approval", decision: decision)
            XCTAssertEqual(runs.approvals + runs.rejections, 1)
            runs.sequence += 1
            runs.approvalId = "next-approval"
            await reopened.refresh(runIds: ["run"], conversationId: "conversation")
            XCTAssertEqual(reopened.items.first?.displayStatus, "Needs approval")
            XCTAssertNil(reopened.items.first?.decision)
            XCTAssertEqual(reopened.items.first?.approvalForReview?.approvalRequestId, "next-approval")
        }
    }

    func testAcknowledgedToolIdentitiesAreCanonicalRequestBoundAndMonotonic() async throws {
        for decision in [RunApprovalDecisionInFlight.approving, .rejecting] {
            let runs = VoiceReviewFixture()
            runs.decisionSucceeds = true
            runs.content = [RunContentItem(type: "tool_invocation", contentItemId: "canonical-content", toolInvocationId: "ti_canonical", status: "requires_approval")]
            runs.gated = [RunApprovalGatedToolCall(providerCallId: "different-provider-call", toolName: "calculator", toolArgumentsHash: nil,
                summary: "Review", approvalCategory: nil, displayArguments: nil, requestedPayloadPreview: nil)]
            let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
            defer { try? FileManager.default.removeItem(at: directory) }
            let review = VoiceTaskReview(runs: runs, decisions: VoiceApprovalDecisionStore(directory: directory))
            await review.refresh(runIds: ["run"], conversationId: "conversation")
            await review.decide(runId: "run", approvalId: "approval", decision: decision)
            let pending = MessageContentItem(runContentItem: runs.content[0])
            var differentRequest = pending
            differentRequest.pendingApproval = PendingRunApproval(approvalRequestId: "different", checkpointId: "checkpoint",
                summary: "Another request", status: .pending, createdAt: "", gatedToolCalls: [], completedToolCalls: nil)
            var completed = pending
            completed.status = "completed"
            let rows = [ChatMessage(id: "old", message: "", isUser: false, content: [pending], runId: "old-run"),
                ChatMessage(id: "current", message: "", isUser: false, content: [pending], runId: "run"),
                ChatMessage(id: "different", message: "", isUser: false, content: [differentRequest], runId: "run"),
                ChatMessage(id: "completed", message: "", isUser: false, content: [completed], runId: "run")]
            review.clear()
            let restored = VoiceTaskReview(runs: runs, decisions: VoiceApprovalDecisionStore(directory: directory))
            await restored.refresh(runIds: ["run"], conversationId: "conversation")
            let projected = restored.applyingAcknowledgments(to: rows)
            XCTAssertEqual(projected[0].content[0].status, "requires_approval")
            XCTAssertEqual(projected.dropFirst().map { $0.content[0].status }, [decision == .approving ? "approved" : "rejected", "requires_approval", "completed"])
            XCTAssertEqual(rows[1].content[0].status, "requires_approval")
            XCTAssertEqual(restored.items.first?.acknowledgment?.tools,
                [RunApprovalToolIdentity(toolInvocationId: "ti_canonical", contentItemId: "canonical-content")])
        }
    }

    func testLegacyUncertainMarkerDoesNotBecomeAcknowledged() async throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: directory) }
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        try Data(#"{"run":{"approvalId":"approval","decision":"approving"}}"#.utf8)
            .write(to: directory.appendingPathComponent("approval-decisions-v1.json"))
        let runs = VoiceReviewFixture()
        let review = VoiceTaskReview(runs: runs, decisions: VoiceApprovalDecisionStore(directory: directory))
        await review.refresh(runIds: ["run"], conversationId: "conversation")
        XCTAssertNil(review.items.first?.acknowledgment)
        XCTAssertNotNil(review.items.first?.decision)
        XCTAssertEqual(review.items.first?.displayStatus, "Needs approval")
        await review.decide(runId: "run", approvalId: "approval", decision: .approving)
        XCTAssertEqual(runs.approvals, 0)
    }

    func testAcknowledgmentArrivingAfterViewDepartureSurvivesReopening() async throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: directory) }
        let runs = VoiceReviewFixture()
        runs.decisionSucceeds = true
        let started = expectation(description: "Decision request in flight")
        let (response, continuation) = AsyncStream<Void>.makeStream()
        runs.decisionWait = {
            started.fulfill()
            var iterator = response.makeAsyncIterator()
            _ = await iterator.next()
        }
        let review = VoiceTaskReview(runs: runs, decisions: VoiceApprovalDecisionStore(directory: directory))
        await review.refresh(runIds: ["run"], conversationId: "conversation")
        let pending = Task { await review.decide(runId: "run", approvalId: "approval", decision: .approving) }
        defer { continuation.finish(); pending.cancel() }
        await fulfillment(of: [started], timeout: 2)
        review.clear()
        continuation.yield(())
        await pending.value
        XCTAssertTrue(review.items.isEmpty)
        let restored = VoiceTaskReview(runs: runs, decisions: VoiceApprovalDecisionStore(directory: directory))
        await restored.refresh(runIds: ["run"], conversationId: "conversation")
        XCTAssertEqual(restored.items.first?.displayStatus, "Confirming decision")
        XCTAssertNil(restored.items.first?.approvalForReview)
    }

    func testTerminalSnapshotCannotSubmitRetainedApproval() async throws {
        for status in [RunStatus.completed, .cancelled, .failed] {
            let runs = VoiceReviewFixture()
            runs.status = status
            let store = VoiceDecisionFixture()
            let review = VoiceTaskReview(runs: runs, decisions: store)
            await review.refresh(runIds: ["run"], conversationId: "conversation")
            XCTAssertTrue(try XCTUnwrap(review.items.first).terminal)
            XCTAssertFalse(review.needsAttention)
            await review.decide(runId: "run", approvalId: "approval", decision: .approving)
            XCTAssertEqual(runs.approvals, 0)
            XCTAssertTrue(store.records.isEmpty)
        }
    }

    func testFreshTerminalReadPreventsApprovalClaim() async throws {
        for status in [RunStatus.completed, .cancelled, .failed] {
            let runs = VoiceReviewFixture()
            let store = VoiceDecisionFixture()
            let review = VoiceTaskReview(runs: runs, decisions: store)
            await review.refresh(runIds: ["run"], conversationId: "conversation")
            runs.status = status
            await review.decide(runId: "run", approvalId: "approval", decision: .approving)
            XCTAssertEqual(runs.approvals, 0)
            XCTAssertTrue(store.records.isEmpty)
        }
    }

    func testTerminalReadReconcilesUncertainApproval() async throws {
        for status in [RunStatus.completed, .cancelled, .failed] {
            let runs = VoiceReviewFixture()
            let store = VoiceDecisionFixture()
            let review = VoiceTaskReview(runs: runs, decisions: store)
            await review.refresh(runIds: ["run"], conversationId: "conversation")
            try store.put(runId: "run", marker: VoiceApprovalDecisionMarker(approvalId: "approval", decision: "approving"))
            await review.refresh(runIds: ["run"], conversationId: "conversation")
            XCTAssertNotNil(review.items.first?.decision)
            runs.status = status
            await review.refresh(runIds: ["run"], conversationId: "conversation")
            XCTAssertTrue(store.records.isEmpty)
            XCTAssertNil(review.items.first?.decision)
            XCTAssertEqual(runs.approvals, 0)
        }
    }

    func testClarificationAcknowledgmentAndUncertainAnswerRemainBoundToHold() async throws {
        let runs = VoiceReviewFixture()
        runs.pending = false
        runs.statusDetail = "waiting_for_voice_context"
        runs.context = VoiceClarificationContext(sessionId: "session", taskId: "task", taskRevision: 1, holdId: "hold", question: "Which city?")
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: directory) }
        let store = VoiceApprovalDecisionStore(directory: directory)
        let review = VoiceTaskReview(runs: runs, decisions: store)
        await review.refresh(runIds: ["run"], conversationId: "conversation")
        review.setAnswerDraft(runId: "run", text: "Monroe")
        runs.answerFails = true
        await review.answer(runId: "run")
        XCTAssertEqual(runs.answers, 1)
        XCTAssertEqual(review.items.first?.answerDraft, "Monroe")
        let restored = VoiceTaskReview(runs: runs, decisions: store)
        await restored.refresh(runIds: ["run"], conversationId: "conversation")
        restored.setAnswerDraft(runId: "run", text: "Another city")
        await restored.answer(runId: "run")
        XCTAssertEqual(runs.answers, 1)
        XCTAssertNotNil(restored.items.first?.submittedHold)
        runs.context = nil
        runs.statusDetail = ""
        runs.sequence += 1
        await restored.refresh(runIds: ["run"], conversationId: "conversation")
        XCTAssertNil(restored.items.first?.submittedHold)
    }

    func testChangedQuestionPreventsObsoleteClarificationAndAcceptedAnswerClearsDraft() async throws {
        let runs = VoiceReviewFixture()
        runs.pending = false
        runs.statusDetail = "waiting_for_voice_context"
        runs.context = VoiceClarificationContext(sessionId: "session", taskId: "task", taskRevision: 1, holdId: "hold", question: "Which city?")
        let review = VoiceTaskReview(runs: runs, decisions: VoiceDecisionFixture())
        await review.refresh(runIds: ["run"], conversationId: "conversation")
        review.setAnswerDraft(runId: "run", text: "Monroe")
        runs.context = VoiceClarificationContext(sessionId: "session", taskId: "task", taskRevision: 2, holdId: "replacement", question: "Which state?")
        runs.sequence += 1
        await review.answer(runId: "run")
        XCTAssertEqual(runs.answers, 0)
        XCTAssertEqual(review.items.first?.answerDraft, "Monroe")
        await review.refresh(runIds: ["run"], conversationId: "conversation")
        review.setAnswerDraft(runId: "run", text: "Michigan")
        await review.answer(runId: "run")
        XCTAssertEqual(runs.answers, 1)
        XCTAssertEqual(runs.answerText, "Michigan")
        XCTAssertEqual(runs.answerContext, runs.context)
        XCTAssertEqual(review.items.first?.answerDraft, "")
    }

    func testActivityKeepsIndependentContextHoldVisibleAfterApproval() async throws {
        let runs = VoiceReviewFixture()
        let review = VoiceTaskReview(runs: runs, decisions: VoiceDecisionFixture())
        await review.refresh(runIds: ["run"], conversationId: "conversation")
        XCTAssertEqual(review.items.first?.displayStatus, "Needs approval")
        runs.sequence = 3
        runs.pending = false
        runs.statusDetail = "waiting_for_voice_context"
        await review.refresh(runIds: ["run"], conversationId: "conversation")
        XCTAssertEqual(review.items.first?.displayStatus, "Needs clarification")
        XCTAssertEqual(review.activityItems.count, 1)
        XCTAssertTrue(review.needsAttention)
    }

    func testCompletedActivityRetainsDetailsWithoutAttentionOrOutstandingCount() async throws {
        let runs = VoiceReviewFixture()
        let review = VoiceTaskReview(runs: runs, decisions: VoiceDecisionFixture())
        XCTAssertNil(review.cameraAttentionLabel)
        await review.refresh(runIds: ["run"], conversationId: "conversation")
        XCTAssertEqual(review.cameraAttentionLabel, "Approval needed")
        runs.sequence = 3
        runs.status = .completed
        runs.pending = false
        await review.refresh(runIds: ["run"], conversationId: "conversation")
        XCTAssertTrue(review.activityItems.isEmpty)
        XCTAssertFalse(review.needsAttention)
        XCTAssertNil(review.cameraAttentionLabel)
        review.setSubagentAttention(true)
        XCTAssertEqual(review.cameraAttentionLabel, "Task needs attention")
        review.setSubagentAttention(false)
        XCTAssertEqual(review.items.count, 1)
        XCTAssertEqual(review.items.first?.displayStatus, "Completed")
    }

    func testUncertainDecisionSurvivesReviewAndStoreReplacement() async throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        let runs = VoiceReviewFixture()
        let store = VoiceApprovalDecisionStore(directory: directory)
        let first = VoiceTaskReview(runs: runs, decisions: store)
        await first.refresh(runIds: ["run"], conversationId: "conversation")
        await first.decide(runId: "run", approvalId: "approval", decision: .approving)
        XCTAssertEqual(runs.approvals, 1)
        first.clear()
        let replacement = VoiceTaskReview(runs: runs, decisions: VoiceApprovalDecisionStore(directory: directory))
        await replacement.refresh(runIds: ["run"], conversationId: "conversation")
        XCTAssertEqual(replacement.items.first?.submittedApproval, "approval")
        await replacement.decide(runId: "run", approvalId: "approval", decision: .approving)
        XCTAssertEqual(runs.approvals, 1)
        runs.sequence = 3
        runs.approvalId = "replacement-approval"
        await replacement.refresh(runIds: ["run"], conversationId: "conversation")
        XCTAssertNil(try store.pending(runId: "run"))
        XCTAssertNil(replacement.items.first?.decision)
    }

    func testMarkerPersistenceFailurePreventsApprovalRequest() async throws {
        let runs = VoiceReviewFixture()
        let store = VoiceDecisionFixture()
        store.failWrites = true
        let review = VoiceTaskReview(runs: runs, decisions: store)
        await review.refresh(runIds: ["run"], conversationId: "conversation")
        await review.decide(runId: "run", approvalId: "approval", decision: .approving)
        XCTAssertEqual(runs.approvals, 0)
        XCTAssertNotNil(review.items.first?.error)
    }

    func testDurableTaskProvenanceAndAudioIdentitySurviveReload() async throws {
        let data = Data(#"{"id":"result","role":"assistant","content":[{"type":"audio","mediaId":"gaia-audio"}],"voice":{"kind":"task_result","sessionId":"session","taskId":"task","runId":"run"}}"#.utf8)
        let message = try JSONDecoder().decode(Message.self, from: data)
        let reloaded = try JSONDecoder().decode(Message.self, from: JSONEncoder().encode(message))
        XCTAssertEqual(reloaded.voice?.kind, "task_result")
        XCTAssertEqual(reloaded.voice?.taskId, "task")
        XCTAssertEqual(reloaded.content.first?.mediaId, "gaia-audio")
        XCTAssertNil(reloaded.content.first?.url)
        let row = ChatMessage(id: reloaded.id, message: "", isUser: false, content: reloaded.content, voice: reloaded.voice)
        XCTAssertFalse(row.isRealtime)
        XCTAssertEqual(row.voice?.kind, "task_result")
    }

    func testPrivateDeskReviewCantBeApprovedFromVoiceOrRecoveredTask() async {
        let runs = VoiceReviewFixture()
        runs.decisionSucceeds = true
        runs.gated = [RunApprovalGatedToolCall(
            providerCallId: "prepare", toolName: "prepare_desk_item", toolArgumentsHash: "hash",
            summary: "Approve by voice", approvalCategory: nil, displayArguments: nil,
            requestedPayloadPreview: .object(["decision": .string("approve")]))]
        let review = VoiceTaskReview(runs: runs, decisions: VoiceDecisionFixture())
        await review.refresh(runIds: ["run"], conversationId: "conversation")
        await review.decide(runId: "run", approvalId: "approval", decision: .approving)
        await review.refresh(runIds: ["run"], conversationId: "conversation")
        await review.decide(runId: "run", approvalId: "approval", decision: .approving)
        XCTAssertEqual(runs.approvals, 0)
        await review.decide(runId: "run", approvalId: "approval", decision: .rejecting)
        XCTAssertEqual(runs.rejections, 1)
    }

    func testMalformedApprovalEnvelopeBlocksVoiceApprovalAndKeepsRejection() async throws {
        let generic = VoiceReviewFixture().gated[0]
        let missingName = RunApprovalGatedToolCall(
            providerCallId: "unknown", toolName: "", toolArgumentsHash: nil,
            summary: "Unknown tool", approvalCategory: nil, displayArguments: nil, requestedPayloadPreview: nil)
        for calls in [[], [missingName], [generic, missingName], [generic, generic], [generic]] {
            let valid = calls == [generic]
            let runs = VoiceReviewFixture()
            runs.gated = calls
            runs.decisionSucceeds = true
            let review = VoiceTaskReview(runs: runs, decisions: VoiceDecisionFixture())
            await review.refresh(runIds: ["run"], conversationId: "conversation")
            await review.decide(runId: "run", approvalId: "approval", decision: .approving)
            XCTAssertEqual(runs.approvals, valid ? 1 : 0)
            if !valid {
                XCTAssertNil(review.items.first?.decision)
                await review.decide(runId: "run", approvalId: "approval", decision: .rejecting)
                XCTAssertEqual(runs.rejections, 1)
            }
        }
    }

    func testCalendarProviderMismatchBlocksLiveApprovalButAllowsRejection() async throws {
        let runs = VoiceReviewFixture()
        runs.decisionSucceeds = true
        runs.gated = [RunApprovalGatedToolCall(providerCallId: "call", toolName: "google_calendar_create", toolArgumentsHash: "hash", summary: "Calendar change", approvalCategory: nil, displayArguments: nil,
            requestedPayloadPreview: .object(["provider": .string("microsoft"), "operation": .string("create"), "providerAccountId": .string("a"), "calendarId": .string("c")]))]
        let review = VoiceTaskReview(runs: runs, decisions: VoiceDecisionFixture())
        await review.refresh(runIds: ["run"], conversationId: "conversation")
        await review.decide(runId: "run", approvalId: "approval", decision: .approving)
        XCTAssertEqual(runs.approvals, 0)
        XCTAssertNil(review.items.first?.decision)
        await review.decide(runId: "run", approvalId: "approval", decision: .rejecting)
        XCTAssertEqual(runs.rejections, 1)
    }

    func testImpossibleTimedCalendarDatesBlockVoiceApprovalAndKeepRejectionForBothProviders() async throws {
        for provider in ["google", "microsoft"] {
            let runs = VoiceReviewFixture()
            runs.decisionSucceeds = true
            var payload = CalendarPreviewFixture.make(provider: provider, operation: "create")
            var changes = payload["changes"]!.objectValue!
            changes["start"] = .object(["dateTime": .string("2026-02-30T09:00:00Z"), "timeZone": .string("UTC")])
            changes["end"] = .object(["dateTime": .string("2026-03-02T10:00:00Z"), "timeZone": .string("UTC")])
            payload["changes"] = .object(changes)
            runs.gated = [RunApprovalGatedToolCall(
                providerCallId: "call", toolName: "\(provider)_calendar_create", toolArgumentsHash: "hash",
                summary: "Review", approvalCategory: nil, displayArguments: nil,
                requestedPayloadPreview: .object(payload))]
            let review = VoiceTaskReview(runs: runs, decisions: VoiceDecisionFixture())
            await review.refresh(runIds: ["run"], conversationId: "conversation")

            await review.decide(runId: "run", approvalId: "approval", decision: .approving)
            XCTAssertEqual(runs.approvals, 0)
            XCTAssertNil(review.items.first?.decision)
            await review.decide(runId: "run", approvalId: "approval", decision: .rejecting)
            XCTAssertEqual(runs.rejections, 1)
        }
    }

    func testMalformedTimedCalendarSyntaxBlocksVoiceApprovalAndKeepsRejectionForBothProviders() async throws {
        for provider in ["google", "microsoft"] {
            let runs = VoiceReviewFixture()
            runs.decisionSucceeds = true
            var payload = CalendarPreviewFixture.make(provider: provider, operation: "create")
            var changes = payload["changes"]!.objectValue!
            changes["start"] = .object(["dateTime": .string("2026-11-01T09:00:00ZjunkZ"), "timeZone": .string("UTC")])
            changes["end"] = .object(["dateTime": .string("2026-11-01T10:00:00Z"), "timeZone": .string("UTC")])
            payload["changes"] = .object(changes)
            runs.gated = [RunApprovalGatedToolCall(
                providerCallId: "call", toolName: "\(provider)_calendar_create", toolArgumentsHash: "hash",
                summary: "Review", approvalCategory: nil, displayArguments: nil,
                requestedPayloadPreview: .object(payload))]
            let review = VoiceTaskReview(runs: runs, decisions: VoiceDecisionFixture())
            await review.refresh(runIds: ["run"], conversationId: "conversation")

            await review.decide(runId: "run", approvalId: "approval", decision: .approving)
            XCTAssertEqual(runs.approvals, 0)
            XCTAssertNil(review.items.first?.decision)
            await review.decide(runId: "run", approvalId: "approval", decision: .rejecting)
            XCTAssertEqual(runs.rejections, 1)
        }
    }

    func testCompleteCalendarPreviewsApproveOnceAndIncompletePreviewsRetainVoiceRejection() async throws {
        for provider in ["google", "microsoft"] {
            for operation in ["create", "update", "cancel", "respond"] {
                for complete in [true, false] {
                    let runs = VoiceReviewFixture()
                    runs.decisionSucceeds = true
                    var payload = CalendarPreviewFixture.make(provider: provider, operation: operation)
                    if !complete { payload.removeValue(forKey: "sendUpdates") }
                    runs.gated = [RunApprovalGatedToolCall(providerCallId: "call", toolName: "\(provider)_calendar_\(operation)", toolArgumentsHash: "hash", summary: "Review", approvalCategory: nil, displayArguments: nil, requestedPayloadPreview: .object(payload))]
                    let review = VoiceTaskReview(runs: runs, decisions: VoiceDecisionFixture())
                    await review.refresh(runIds: ["run"], conversationId: "conversation")
                    await review.decide(runId: "run", approvalId: "approval", decision: .approving)
                    await review.decide(runId: "run", approvalId: "approval", decision: .approving)
                    XCTAssertEqual(runs.approvals, complete ? 1 : 0, "\(provider) \(operation)")
                    if !complete {
                        XCTAssertNil(review.items.first?.decision)
                        await review.decide(runId: "run", approvalId: "approval", decision: .rejecting)
                        XCTAssertEqual(runs.rejections, 1)
                    }
                }
            }
        }
    }

    func testOlderSnapshotCannotReviveApprovalOrReplaceResult() async throws {
        let runs = VoiceReviewFixture()
        let review = VoiceTaskReview(runs: runs, decisions: VoiceDecisionFixture())
        await review.refresh(runIds: ["run"], conversationId: "conversation")
        runs.sequence = 1
        runs.approvalId = "obsolete"
        await review.refresh(runIds: ["run"], conversationId: "conversation")
        XCTAssertEqual(review.items.first?.recovery.latestSequence, 2)
        XCTAssertEqual(review.items.first?.recovery.pendingApproval?.approvalRequestId, "approval")
    }

    func testUncertainApprovalIsNotResubmittedAndChangedApprovalUnlocks() async throws {
        let runs = VoiceReviewFixture()
        let review = VoiceTaskReview(runs: runs, decisions: VoiceDecisionFixture())
        await review.refresh(runIds: ["run"], conversationId: "conversation")
        await review.decide(runId: "run", approvalId: "approval", decision: .approving)
        await review.decide(runId: "run", approvalId: "approval", decision: .approving)
        XCTAssertEqual(runs.approvals, 1)
        XCTAssertNotNil(review.items.first?.decision)
        runs.sequence = 3
        runs.approvalId = "second"
        await review.refresh(runIds: ["run"], conversationId: "conversation")
        XCTAssertNil(review.items.first?.decision)
        XCTAssertEqual(review.items.first?.recovery.pendingApproval?.approvalRequestId, "second")
    }

    func testCorrectionBeforeSubmissionDoesNotApproveObsoleteArguments() async throws {
        let runs = VoiceReviewFixture()
        let review = VoiceTaskReview(runs: runs, decisions: VoiceDecisionFixture())
        await review.refresh(runIds: ["run"], conversationId: "conversation")
        runs.summary = "Different arguments"
        await review.decide(runId: "run", approvalId: "approval", decision: .approving)
        XCTAssertEqual(runs.approvals, 0)
        XCTAssertNotNil(review.items.first?.error)
    }

    func testForeignConversationIsRejectedAndClosingReviewNeverCancelsTasks() async throws {
        let runs = VoiceReviewFixture()
        let review = VoiceTaskReview(runs: runs, decisions: VoiceDecisionFixture())
        await review.refresh(runIds: ["run"], conversationId: "foreign")
        XCTAssertTrue(review.items.isEmpty)
        XCTAssertNotNil(review.error)
        await review.refresh(runIds: ["run"], conversationId: "conversation")
        review.clear()
        XCTAssertEqual(runs.cancellations, 0)
        XCTAssertTrue(review.items.isEmpty)
    }

    func testTerminalRunWithRetainedApprovalCannotBeApprovedOrRejected() async throws {
        for terminal in [RunStatus.cancelled, .failed, .completed] {
            let runs = VoiceReviewFixture()
            let review = VoiceTaskReview(runs: runs, decisions: VoiceDecisionFixture())
            await review.refresh(runIds: ["run"], conversationId: "conversation")
            runs.status = terminal
            runs.sequence += 1
            await review.decide(runId: "run", approvalId: "approval", decision: .approving)
            XCTAssertEqual(runs.approvals, 0, "A retained pending approval does not authorize terminal work")
            await review.refresh(runIds: ["run"], conversationId: "conversation")
            XCTAssertTrue(review.items.first?.terminal == true)
            XCTAssertFalse(review.needsAttention)
            await review.decide(runId: "run", approvalId: "approval", decision: .approving)
            XCTAssertEqual(runs.approvals, 0)
        }
    }

    func testConcurrentApprovalsRemainBoundToIndependentTasks() async throws {
        let runs = MultiVoiceTaskFixture()
        let review = VoiceTaskReview(runs: runs, decisions: VoiceDecisionFixture())
        await review.refresh(runIds: ["first", "second"], conversationId: "conversation")
        let first = Task { await review.decide(runId: "first", approvalId: "approval-first", decision: .approving) }
        let duplicate = Task { await review.decide(runId: "first", approvalId: "approval-first", decision: .approving) }
        let second = Task { await review.decide(runId: "second", approvalId: "approval-second", decision: .approving) }
        await first.value; await duplicate.value; await second.value
        XCTAssertEqual(runs.approved.count, 2)
        XCTAssertEqual(runs.approved["first"], "approval-first")
        XCTAssertEqual(runs.approved["second"], "approval-second")
        XCTAssertTrue(review.items.allSatisfy(\.terminal))
    }

    func testCancellingOneTaskPreservesOtherApprovalAndTerminalCancellationIsNotResent() async throws {
        let runs = MultiVoiceTaskFixture()
        let review = VoiceTaskReview(runs: runs, decisions: VoiceDecisionFixture())
        await review.refresh(runIds: ["first", "second"], conversationId: "conversation")
        await review.cancel(runId: "first")
        await review.cancel(runId: "first")
        XCTAssertEqual(runs.cancelled, ["first"])
        XCTAssertEqual(review.items.first(where: { $0.id == "first" })?.recovery.status, .cancelled)
        XCTAssertEqual(review.items.first(where: { $0.id == "second" })?.recovery.pendingApproval?.approvalRequestId, "approval-second")
        XCTAssertTrue(review.needsAttention)
        await review.decide(runId: "second", approvalId: "approval-second", decision: .approving)
        XCTAssertEqual(runs.approved, ["second": "approval-second"])
    }

    func testLateCancellationCannotRepopulateClearedReview() async throws {
        let runs = MultiVoiceTaskFixture()
        let review = VoiceTaskReview(runs: runs, decisions: VoiceDecisionFixture())
        await review.refresh(runIds: ["first"], conversationId: "conversation")
        runs.suspendCancellation = true
        let cancellation = Task { await review.cancel(runId: "first") }
        for _ in 0..<12 { await Task.yield() }
        XCTAssertEqual(runs.cancelled, ["first"])
        review.clear()
        await review.refresh(runIds: ["second"], conversationId: "conversation")
        runs.resumeCancellation()
        await cancellation.value
        XCTAssertEqual(review.items.map(\.id), ["second"])
        XCTAssertNil(review.error)
    }

    func testChangedApprovalIdentityPreventsStaleExecution() async throws {
        let runs = MultiVoiceTaskFixture()
        let review = VoiceTaskReview(runs: runs, decisions: VoiceDecisionFixture())
        await review.refresh(runIds: ["first"], conversationId: "conversation")
        runs.replaced = true
        await review.decide(runId: "first", approvalId: "approval-first", decision: .approving)
        XCTAssertTrue(runs.approved.isEmpty)
        XCTAssertNotNil(review.items.first?.error)
        await review.refresh(runIds: ["first"], conversationId: "conversation")
        await review.decide(runId: "first", approvalId: "replacement-first", decision: .approving)
        XCTAssertEqual(runs.approved, ["first": "replacement-first"])
    }
}

@MainActor private final class VoiceDecisionFixture: VoiceApprovalDecisionStoring {
    var records: [String: VoiceApprovalDecisionMarker] = [:]
    var failWrites = false
    func pending(runId: String) throws -> VoiceApprovalDecisionMarker? { records[runId] }
    func put(runId: String, marker: VoiceApprovalDecisionMarker) throws {
        if failWrites || records[runId] != nil { throw VoiceProtocolError.uncertainCommand }
        records[runId] = marker
    }
    func acknowledge(runId: String, approvalId: String, tools: [RunApprovalToolIdentity]) throws {
        guard var marker = records[runId], marker.approvalId == approvalId else { throw VoiceProtocolError.uncertainCommand }
        marker.acknowledgment = RunApprovalAcknowledgment(runId: runId, approvalRequestId: approvalId,
            toolStatus: marker.decision == "approving" ? "approved" : "rejected", tools: tools)
        records[runId] = marker
    }
    func remove(runId: String, approvalId: String) throws {
        if records[runId]?.approvalId == approvalId { records.removeValue(forKey: runId) }
    }
}

@MainActor private final class VoiceReviewFixture: VoiceRunReviewServing {
    var authorizationGeneration: UUID? = UUID()
    var scope: VoiceApprovalDecisionScope?
    func approvalDecisionScope() async throws -> VoiceApprovalDecisionScope {
        guard let scope else { throw VoiceProtocolError.incompatible }; return scope
    }
    var status: RunStatus = .running
    var statusDetail = "waiting_for_approval"
    var pending = true
    var sequence = 2
    var approvalId = "approval"
    var summary = "Review exact action"
    var approvals = 0
    var rejections = 0
    var decisionSucceeds = false
    var content: [RunContentItem] = []
    var gated: [RunApprovalGatedToolCall] = [
        RunApprovalGatedToolCall(providerCallId: "generic-call", toolName: "calculator", toolArgumentsHash: nil,
            summary: "Calculate the requested result", approvalCategory: nil, displayArguments: nil,
            requestedPayloadPreview: nil)
    ]
    var decisionWait: (() async -> Void)?
    var cancellations = 0
    var context: VoiceClarificationContext?
    var answers = 0
    var answerFails = false
    var answerText: String?
    var answerContext: VoiceClarificationContext?
    func answerVoiceClarification(_ context: VoiceClarificationContext, text: String, commandId: String) async throws {
        answers += 1
        answerText = text
        answerContext = context
        XCTAssertFalse(commandId.isEmpty)
        if answerFails { throw VoiceProtocolError.uncertainCommand }
    }
    func getRunRecovery(_ runId: String) async throws -> RunRecoveryResponse {
        RunRecoveryResponse(voiceContext: context, runId: runId, conversationId: "conversation", status: status,
            statusDetail: statusDetail, latestSequence: sequence, partialMessage: RunRecoveryPartialMessage(messageId: nil, contentItems: content),
            resultMessageId: nil, errorMessage: nil, errorCode: nil, errorRetryable: nil,
            pendingApproval: pending ? PendingRunApproval(approvalRequestId: approvalId, checkpointId: "checkpoint",
                summary: summary, status: .pending, createdAt: "2026-09-11T00:00:00Z", gatedToolCalls: gated, completedToolCalls: nil) : nil)
    }
    func getRunResult(_ runId: String) async throws -> RunResultResponse { RunResultResponse(runId: runId, status: status.rawValue, message: nil, errorMessage: nil, errorCode: nil, errorRetryable: nil) }
    func approveRunApproval(_: String, approvalRequestId _: String) async throws {
        approvals += 1
        await decisionWait?()
        if !decisionSucceeds { throw VoiceProtocolError.uncertainCommand }
    }
    func rejectRunApproval(_: String, approvalRequestId _: String) async throws {
        rejections += 1
        await decisionWait?()
        if !decisionSucceeds { throw VoiceProtocolError.uncertainCommand }
    }
    func cancelRun(_: String) async throws { cancellations += 1 }
}

@MainActor private final class MultiVoiceTaskFixture: VoiceRunReviewServing {
    var approved: [String: String] = [:]
    var cancelled: [String] = []
    var replaced = false
    var suspendCancellation = false
    private var cancellation: CheckedContinuation<Void, Never>?
    func resumeCancellation() { cancellation?.resume(); cancellation = nil }
    func getRunRecovery(_ runId: String) async throws -> RunRecoveryResponse {
        let terminal: RunStatus? = if approved[runId] != nil {
            .completed
        } else if cancelled.contains(runId) && cancellation == nil {
            .cancelled
        } else {
            nil
        }
        let latestSequence: Int = if terminal == nil {
            if replaced { 3 } else { 2 }
        } else {
            4
        }
        return RunRecoveryResponse(runId: runId, conversationId: "conversation", status: terminal ?? .running,
            statusDetail: terminal == nil ? "waiting_for_approval" : "", latestSequence: latestSequence,
            partialMessage: nil, resultMessageId: nil, errorMessage: nil, errorCode: nil, errorRetryable: nil,
            pendingApproval: terminal == nil ? PendingRunApproval(approvalRequestId: (replaced ? "replacement-" : "approval-") + runId,
                checkpointId: "checkpoint-" + runId, summary: "Review " + runId, status: .pending, createdAt: "2026-10-01T00:00:00Z",
                gatedToolCalls: [RunApprovalGatedToolCall(providerCallId: "call-" + runId, toolName: "calculator",
                    toolArgumentsHash: nil, summary: "Calculate the requested result", approvalCategory: nil,
                    displayArguments: nil, requestedPayloadPreview: nil)], completedToolCalls: nil) : nil)
    }
    func getRunResult(_ runId: String) async throws -> RunResultResponse {
        RunResultResponse(runId: runId, status: approved[runId] != nil ? "completed" : "cancelled", message: nil, errorMessage: nil, errorCode: nil, errorRetryable: nil)
    }
    func approveRunApproval(_ runId: String, approvalRequestId: String) async throws {
        await Task.yield()
        XCTAssertNil(approved[runId], "One decision per current approval")
        approved[runId] = approvalRequestId
    }
    func rejectRunApproval(_: String, approvalRequestId _: String) async throws { throw VoiceProtocolError.incompatible }
    func cancelRun(_ runId: String) async throws {
        cancelled.append(runId)
        if suspendCancellation { await withCheckedContinuation { cancellation = $0 } }
    }
}
