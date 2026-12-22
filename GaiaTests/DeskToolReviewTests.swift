import Foundation
import GaiaSDK
import XCTest
@testable import Gaia

@MainActor
final class DeskToolReviewTests: XCTestCase {
    private let id = "6dadc5d0-89fd-4378-9ad0-030cdafb1813"
    private let briefing: [String: JSONValue] = [
        "provider": .string("microsoft"), "providerAccountId": .string("work"),
        "timeZone": .string("America/New_York"), "localTime": .string("09:15"),
        "weekdaysOnly": .bool(true), "lookbackHours": .number(12)
    ]
    private let followUp: [String: JSONValue] = [
        "provider": .string("google"), "providerAccountId": .string("personal"),
        "timeZone": .string("UTC"), "expectedEmail": .string("alex@example.org"),
        "messageId": .string("sent-1"), "version": .string("v1"), "dueAt": .string("2030-02-28T15:00:00.123Z")
    ]

    private func item(_ tool: String, _ value: [String: JSONValue], status: String = "completed") -> MessageContentItem {
        MessageContentItem(type: "tool_invocation", text: nil, url: nil, functionName: tool,
                           status: status, displayResult: .object(["value": .object(value)]))
    }

    private func call(_ tool: String, _ value: [String: JSONValue], display: RunApprovalDisplayArguments? = nil) -> RunApprovalGatedToolCall {
        RunApprovalGatedToolCall(providerCallId: "call", toolName: tool, toolArgumentsHash: "hash",
                                  summary: "Mail", approvalCategory: "automation", displayArguments: display,
                                  requestedPayloadPreview: .object(value))
    }

    private func approval(_ call: RunApprovalGatedToolCall, status: RunApprovalStatus = .pending,
                          requestID: String = "approval") -> PendingRunApproval {
        PendingRunApproval(approvalRequestId: requestID, checkpointId: "checkpoint", summary: "Mail",
                           status: status, createdAt: "2030-01-01T00:00:00Z", gatedToolCalls: [call], completedToolCalls: nil)
    }

    func testLinkedContactLabelsUseTheReviewedRecipientField() throws {
        let entry = DeskEntry(id: id, title: "Sam", detail: "", email: "sam@example.test", version: "v1")
        let source = try XCTUnwrap(DeskRecipientSource(contact: entry, provider: .local, accountID: nil))
        var input = DeskInput(kind: .draft, provider: .local, title: "Plan")
        input.addRecipient(source)
        XCTAssertEqual(input.recipientLabel(for: source), "To")
        input.to = nil
        input.cc = [source.email]
        XCTAssertEqual(input.recipientLabel(for: source), "Cc")
        input.cc = nil
        input.bcc = [source.email]
        XCTAssertEqual(input.recipientLabel(for: source), "Bcc")
    }

    func testMailAndFileReviewLinksRemainVisibleWhenToolsAreHiddenInChatAndVoice() {
        let receipt: [String: JSONValue] = ["status": .string("pending"), "deskReviewId": .string(id), "deskRevision": .number(4)]
        let mail = item("prepare_desk_mail", receipt)
        let file = item("prepare_desk_action", receipt)
        XCTAssertEqual(DeskReviewLinks.reviewIDs(in: [mail, file]), [id])
        var summary = receipt
        summary["status"] = .string("completed")
        XCTAssertNil(DeskReceipt(item("prepare_desk_mail", summary)))
        XCTAssertEqual(DeskReceipt(item("prepare_desk_action", summary))?.title, "Open in Desk")
        for voice in [false, true] {
            let metadata = MessageVoiceMetadata(sessionId: "session", kind: "task_result", taskId: nil, runId: "run")
            let message = ChatMessage(message: "", isUser: false, content: [mail], runId: "run", voice: voice ? metadata : nil)
            XCTAssertTrue(ChatContentVisibility.isVisible(message, intermediate: false, reasoning: false, tools: false))
            XCTAssertFalse(ChatContentVisibility.collapsesVoiceTaskResult(message, enabled: true))
        }
    }

    func testIgnoreSpoofedFailedOrIncompleteReceipts() {
        var receipt: [String: JSONValue] = ["status": .string("pending"), "deskReviewId": .string(id), "deskRevision": .number(1)]
        XCTAssertNil(DeskReceipt(item("find_desk_items", receipt)))
        XCTAssertNil(DeskReceipt(item("prepare_desk_mail", receipt, status: "failed")))
        for revision in [JSONValue.null, .string("[REDACTED]"), .number(0), .number(0.5), .number(.infinity)] {
            receipt["deskRevision"] = revision
            XCTAssertNil(DeskReceipt(item("prepare_desk_action", receipt)))
        }
        receipt["deskRevision"] = .number(1)
        receipt["deskReviewId"] = .string("../other")
        XCTAssertNil(DeskReceipt(item("prepare_desk_mail", receipt)))
    }

    func testTrackingReceiptsOpenMailWithoutTreatingScheduleIDsAsDeskReviews() {
        let content = [
            item("list_mail_tracking", ["briefings": .array([]), "followUps": .array([])]),
            item("schedule_mail_briefing", ["id": .string(id), "status": .string("scheduled")]),
            item("track_mail_reply", ["id": .string(id), "status": .string("waiting")]),
            item("cancel_mail_tracking", ["cancelled": .bool(true)])
        ]
        for entry in content { XCTAssertEqual(DeskReceipt(entry)?.title, "Manage mail checks") }
        XCTAssertEqual(DeskReviewLinks.receipts(in: content).count, 1)
        XCTAssertTrue(DeskReviewLinks.reviewIDs(in: content).isEmpty)
        XCTAssertNil(DeskReceipt(item("cancel_mail_tracking", ["cancelled": .bool(false)])))
        for tool in ["prepare_desk_item", "prepare_desk_mail", "prepare_desk_action", "find_desk_items", "list_mail_tracking"] {
            XCTAssertNotNil(call(tool, [:]).approvalPreviewError)
        }
    }

    func testTrackingReviewsUseExactAccountTimeAndMessageVersion() {
        let schedule = call("schedule_mail_briefing", briefing)
        XCTAssertTrue(schedule.requiresFullIntegrationPreview)
        XCTAssertNil(schedule.approvalPreviewError)
        guard case .briefing(let account, let time, let weekdays, let hours) = schedule.mailTrackingReview else {
            return XCTFail("Missing briefing")
        }
        XCTAssertEqual(account.provider, .microsoft)
        XCTAssertEqual(account.accountID, "work")
        XCTAssertEqual(account.zoneName, "America/New_York")
        XCTAssertEqual(time, "09:15")
        XCTAssertTrue(weekdays)
        XCTAssertEqual(hours, 12)
        let watch = call("track_mail_reply", followUp)
        guard case .followUp(let sender, let email, _, let utc, let message, let version) = watch.mailTrackingReview else {
            return XCTFail("Missing reply follow-up")
        }
        XCTAssertEqual(sender.provider, .google)
        XCTAssertEqual(email, "alex@example.org")
        XCTAssertEqual(utc, "2030-02-28T15:00:00.123Z")
        XCTAssertEqual(message, "sent-1")
        XCTAssertEqual(version, "v1")
        XCTAssertTrue(approval(watch).canApprove(verified: [], service: nil))
        XCTAssertFalse(approval(watch, status: .expired).canApprove(verified: [], service: nil))
    }

    func testRejectIncorrectOrPartialSchedulesAndFollowUps() {
        for (field, value) in ["timeZone": JSONValue.string("EST"), "localTime": .string("24:10"),
                               "weekdaysOnly": .null, "lookbackHours": .number(18), "extra": .bool(true)] {
            var invalid = briefing
            invalid[field] = value
            XCTAssertNotNil(call("schedule_mail_briefing", invalid).approvalPreviewError, field)
        }
        for (field, value) in ["version": "[REDACTED]", "messageId": "../other", "expectedEmail": "alex",
                               "dueAt": "2030-02-30T12:00:00Z", "providerAccountId": "work\u{202E}x"] {
            var invalid = followUp
            invalid[field] = .string(value)
            XCTAssertNotNil(call("track_mail_reply", invalid).approvalPreviewError, field)
        }
        let redaction = RunApprovalArgumentRedaction(path: "localTime", reason: "partial")
        let collapse = RunApprovalCollapsedArgumentField(path: "localTime", label: nil, reason: "partial")
        for display in [RunApprovalDisplayArguments(value: .object(briefing), redactions: [redaction], collapsed: []),
                        .init(value: .object(briefing), redactions: [], collapsed: [collapse]),
                        .init(value: .object(followUp), redactions: [], collapsed: [])] {
            XCTAssertNotNil(call("schedule_mail_briefing", briefing, display: display).approvalPreviewError)
        }
    }

    func testStoppingRequiresTheMatchingOwnersVerifiedSchedule() {
        let client = APIClient(session: URLSession(configuration: .ephemeral),
                               configuration: APIClientConfiguration(baseURL: "https://example.invalid/api", apiVersion: "v1", apiKey: ""))
        let service = IntegrationService(apiClient: client)
        let other = IntegrationService(apiClient: client)
        let cancellation = call("cancel_mail_tracking", ["type": .string("briefing"), "id": .string(id)])
        let stop = approval(cancellation)
        let replacement = approval(cancellation, requestID: "replacement")
        let verified = VerifiedMailSchedule(service: service, approvalID: stop.approvalRequestId,
                                            callID: "call", type: .briefing, id: id)
        let wrongType = VerifiedMailSchedule(service: service, approvalID: stop.approvalRequestId,
                                             callID: "call", type: .followUp, id: id)
        let rechecked = VerifiedMailSchedule(service: service, approvalID: replacement.approvalRequestId,
                                             callID: "call", type: .briefing, id: id)
        XCTAssertFalse(stop.canApprove(verified: [], service: service))
        XCTAssertFalse(stop.canApprove(verified: [wrongType], service: service))
        XCTAssertFalse(stop.canApprove(verified: [verified], service: other))
        XCTAssertTrue(stop.canApprove(verified: [verified], service: service))
        XCTAssertFalse(replacement.canApprove(verified: [verified], service: service))
        XCTAssertTrue(replacement.canApprove(verified: [rechecked], service: service))
        XCTAssertEqual(stop.mailTrackingButtonTitle, "Stop briefing")
        XCTAssertNotNil(call("cancel_mail_tracking", ["type": .string("briefing"), "id": .string("fake")]).approvalPreviewError)
    }
}
