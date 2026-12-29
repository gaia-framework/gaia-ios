import GaiaSDK
import XCTest
@testable import Gaia

final class CodeSessionFilterTests: XCTestCase {
    private func session(_ state: String, pending: Bool = false) throws -> CodeSession {
        var fields: [String: Any] = [
            "id": state, "state": state, "title": "Fix the calendar", "repository": "Agenda",
            "branch": "develop", "model": "Test", "host": "Desktop", "version": 1,
            "updatedAt": "2026-01-01T12:00:00Z"
        ]
        if pending {
            fields["approval"] = [
                "id": "step", "summary": "Read a file", "createdAt": "2026-01-01T12:00:00Z", "tools": []
            ]
        }
        let data = try JSONSerialization.data(withJSONObject: fields)
        return try JSONDecoder().decode(CodeSession.self, from: data)
    }

    func testStatusAndSearchPreserveServerOrder() throws {
        let items = try ["queued", "review", "running", "stopped"].map { try session($0) }
        XCTAssertEqual(CodeSessionFilter.all.apply(to: items, search: "  ").map(\.id), items.map(\.id))
        for term in ["calendar", "AGENDA ", " develop", "desktop", "test"] {
            XCTAssertEqual(CodeSessionFilter.active.apply(to: items, search: term).map(\.id), ["queued", "running"])
        }
        XCTAssertTrue(CodeSessionFilter.active.apply(to: items, search: "missing").isEmpty)
        XCTAssertEqual(CodeSessionFilter.review.apply(to: items, search: "").map(\.id), ["review"])
    }

    func testAttentionIncludesWaitingDecisionsAndFailuresButNotStoppedTasks() throws {
        let items = try [session("running", pending: true), session("queued"), session("blocked"),
                         session("stopping", pending: true), session("failed"), session("stopped", pending: true)]
        let matches = CodeSessionFilter.attention.apply(to: items, search: "")
        XCTAssertEqual(matches.map(\.id), ["running", "blocked", "failed"])
    }
}
