import Foundation
import XCTest

@testable import GaiaSDK

final class CodeRebaseTests: XCTestCase {
    private func task(_ extra: String = "") throws -> CodeSession {
        try JSONDecoder().decode(
            CodeSession.self,
            from: Data(
                """
                {"id":"task","targetId":"app","title":"Review","repository":"Clock","branch":"gaia/task","host":"QA",
                 "state":"review","version":3,"model":"test","updatedAt":"2026-01-01T00:00:00Z",
                 "commitSha":"head","commitRevision":"tree",
                 "review":{"base":"original","revision":"tree","diff":"+A","truncated":false,"checks":[]}\(extra)}
                """.utf8))
    }

    private func preview(_ conflict: String? = nil, head: String = "head") throws -> CodeRebasePreview {
        let conflicts =
            conflict.map {
                """
                [{"id":"\($0)","kind":"binary","paths":["logo.png"]}]
                """
            } ?? "[]"
        return try JSONDecoder().decode(
            CodeRebasePreview.self,
            from: Data(
                """
                {"head":"\(head)","base":"original","target":"tip","commits":3,"ready":\(conflict == nil),"conflicts":\(conflicts)}
                """.utf8))
    }

    func testRequiresUnpublishedManagedBranch() throws {
        let catalog = try JSONDecoder().decode(
            CodeCapabilities.self,
            from: Data(
                """
                {"enabled":true,"version":1,"canCreate":true,"canReview":true,"rebase":true,"interactive":true,
                 "targets":[{"id":"app","name":"Clock","host":"Managed","branch":"main","interactive":true}]}
                """.utf8))
        XCTAssertTrue(try catalog.allowsRebase(task()))
        for extra in [#","pushed":"abc""#, #","pullRequest":"shared""#, #","queuedPrompt":"busy""#] {
            XCTAssertFalse(try catalog.allowsRebase(task(extra)))
        }
    }

    func testConflictsAccumulateAndOnlyApprovedPlanCanApply() throws {
        let first = try CodeRebasePlan(preview("one"), task: task())
        let key = UUID()
        XCTAssertThrowsError(try first.request(adding: [], apply: true, requestId: key))
        XCTAssertThrowsError(try first.request(adding: [], apply: false, requestId: key))
        let a = CodeRebasePreview.Choice(id: "one", side: .task)
        let b = CodeRebasePreview.Choice(id: "two", side: .target)
        let pending = try first.request(adding: [a], apply: false, requestId: key)
        let second = try CodeRebasePlan(preview("two"), task: task(), choices: pending.choices)
        XCTAssertThrowsError(try second.request(adding: [a], apply: false, requestId: key))
        let reviewed = try second.request(adding: [b], apply: false, requestId: key)
        let ready = try CodeRebasePlan(preview(), task: task(), choices: reviewed.choices)
        XCTAssertThrowsError(try ready.request(adding: [a], apply: true, requestId: key))
        let approval = try ready.request(adding: [], apply: true, requestId: key)
        XCTAssertEqual(approval.choices, [a, b])
        XCTAssertTrue(approval.apply)
        XCTAssertEqual(approval.head, "head")
        XCTAssertEqual(approval.base, "original")
        XCTAssertEqual(approval.target, "tip")
        XCTAssertEqual(approval.revision, "tree")
        XCTAssertEqual(approval.version, 3)
        XCTAssertEqual(approval.requestId, key)
        let json = try JSONSerialization.jsonObject(with: JSONEncoder().encode(approval)) as? [String: Any]
        XCTAssertEqual((json?["choices"] as? [[String: String]])?.map { $0["side"] }, ["task", "target"])
    }

    func testMismatchedAndRepeatedConflictsAreRejected() throws {
        XCTAssertThrowsError(try CodeRebasePlan(preview(head: "other"), task: task()))
        XCTAssertThrowsError(try CodeRebasePlan(preview("a"), task: task(), choices: [.init(id: "a", side: .target)]))
    }
}
