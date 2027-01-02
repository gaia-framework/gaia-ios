import Foundation
import XCTest
@testable import GaiaSDK

final class CodeFailureTests: XCTestCase {
    private func task(_ options: String = "", reason: String = "failure",
                      revision: String = "abc123", state: String = "failed") throws -> CodeSession {
        try JSONDecoder().decode(CodeSession.self, from: Data("""
        {"id":"task-1","version":4,"state":"\(state)","title":"Calendar","repository":"Calendar",
         "targetId":"calendar","host":"Local Agent","branch":"main","model":"fixture","updatedAt":"now",
         "attentionReason":"\(reason)","failure":{"id":"failure-a","phase":"verification",
         "outcome":"incomplete","retryCheck":true,"revision":"abc123"},
         "review":{"revision":"\(revision)","diff":"+example","truncated":false,"checks":[]}\(options)}
        """.utf8))
    }

    private func catalog(_ recovery: Bool) throws -> CodeCapabilities {
        try JSONDecoder().decode(CodeCapabilities.self, from: Data("""
        {"enabled":true,"version":1,"canCreate":true,"canReview":true,"failureRecovery":\(recovery),
         "actions":["rerun","commit","push","comment"],"targets":[{"id":"calendar","name":"Calendar",
         "branch":"main","host":"Local Agent","local":true}]}
        """.utf8))
    }

    func testOnlyCurrentFailureCanBeAcknowledgedAndBlockersAlwaysWin() throws {
        func mark(_ id: String) throws -> CodeProjects.Assignment {
            try JSONDecoder().decode(CodeProjects.Assignment.self, from: Data("""
            {"sessionId":"task-1","pinned":false,"acknowledgedFailureId":"\(id)"}
            """.utf8))
        }
        let session = try task()
        let current = try mark("failure-a")
        XCTAssertTrue(session.needsAttention)
        XCTAssertTrue(try session.needsAttention(in: mark("prior")))
        XCTAssertFalse(session.needsAttention(in: current))
        let question = #","question":{"id":"zone","text":"Which time zone?","options":["UTC","Local"]}"#
        XCTAssertTrue(try task(question, state: "review").needsAttention(in: current))
        XCTAssertFalse(try task(question, state: "stopped").needsAttention(in: current))
        XCTAssertFalse(try task(question, state: "stopping").needsAttention(in: current))
        for reason in ["question", "approval", "blocked"] {
            let waiting = try task(reason: reason)
            XCTAssertTrue(waiting.needsAttention(in: current))
            XCTAssertFalse(waiting.hasRetryEvidence)
        }
    }

    func testSummaryFailedChecksStayVisibleAfterAcknowledgment() throws {
        let summary = try JSONDecoder().decode(CodeSession.self, from: Data("""
        {"id":"task-1","version":4,"state":"review","title":"Calendar","repository":"Calendar",
         "branch":"main","host":"QA","model":"fixture","updatedAt":"now","attentionReason":"failure",
         "failure":{"id":"failure-a","phase":"verification","outcome":"failed","retryCheck":false}}
        """.utf8))
        let mark = try JSONDecoder().decode(CodeProjects.Assignment.self, from: Data("""
        {"sessionId":"task-1","pinned":true,"acknowledgedFailureId":"failure-a"}
        """.utf8))
        XCTAssertFalse(summary.needsAttention(in: mark))
        XCTAssertTrue(summary.hasFailedChecks)
        XCTAssertFalse(try task().hasFailedChecks)
    }

    func testRetryRequiresPermissionEvidenceAndExactRevision() throws {
        let session = try task()
        let permissions = try catalog(true)
        XCTAssertTrue(session.hasSavedChanges)
        XCTAssertTrue(session.canContinue)
        XCTAssertTrue(permissions.allows(.rerun, for: session))
        XCTAssertFalse(try catalog(false).allows(.rerun, for: session))
        XCTAssertFalse(try permissions.allows(.rerun, for: task(revision: "abc124")))
        XCTAssertFalse(try permissions.allows(.rerun, for: task(#","accessMode":"read""#)))
        XCTAssertFalse(try permissions.allows(.rerun, for: task(#","checkConfigured":false"#)))
        XCTAssertFalse(try task(#","canContinue":false"#).canContinue)
        for action in [CodeAction.commit, .push, .comment] {
            XCTAssertFalse(permissions.allows(action, for: session))
        }
    }

    func testAcknowledgeAndUndoSendOrganizationVersionWithoutOldPrompt() throws {
        for value in [true, false] {
            let change = CodeProjects.Change.acknowledgeFailure(session: "task-1", failureId: "failure-a",
                                                                  acknowledged: value)
            let payload = try JSONEncoder().encode(CodeProjects.Request(change: change, version: 7))
            let data = try XCTUnwrap(JSONSerialization.jsonObject(with: payload) as? [String: Any])
            XCTAssertEqual(data.count, 5)
            XCTAssertEqual(data["action"] as? String, "acknowledgeFailure")
            XCTAssertEqual(data["sessionId"] as? String, "task-1")
            XCTAssertEqual(data["failureId"] as? String, "failure-a")
            XCTAssertEqual(data["acknowledged"] as? Bool, value)
            XCTAssertEqual(data["version"] as? Int, 7)
        }
    }
}
