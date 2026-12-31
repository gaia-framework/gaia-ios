import Foundation
import GaiaSDK
import XCTest
@testable import GaiaCodeReview

@MainActor
final class AgentTranscriptTests: XCTestCase {
    private func page(_ ids: [Int], before: String? = nil, prefix: String = "Message") throws -> CodeAgentTranscript {
        let messages = ids.map {
            ["id": String($0), "role": "assistant", "text": "\(prefix) \($0)", "at": "2026-12-26T00:00:00Z"]
        }
        var data: [String: Any] = ["messages": messages]
        data["before"] = before
        return try JSONDecoder().decode(CodeAgentTranscript.self, from: JSONSerialization.data(withJSONObject: data))
    }

    func testPagesAndRefreshKeepEarlierMessagesAndBridgeAnInterruptedUpdate() async throws {
        let model = AgentTranscriptModel()
        await model.fetch(.latest, agentID: "one") { agent, cursor in
            XCTAssertEqual(agent, "one")
            XCTAssertNil(cursor)
            return try self.page([3, 4], before: "third")
        }
        await model.fetch(.earlier, agentID: "one") { _, cursor in
            XCTAssertEqual(cursor, "third")
            return try self.page([1, 2, 3])
        }
        XCTAssertEqual(model.messages.map(\.id), ["1", "2", "3", "4"])

        let reload: AgentTranscriptLoader = { _, cursor in
            if cursor == "sixth" { return try self.page([4, 5], before: "fourth") }
            XCTAssertNil(cursor)
            return try self.page([6, 7], before: "sixth")
        }
        await model.fetch(.latest, agentID: "one", load: reload)
        await model.fetch(.latest, agentID: "one", load: reload)
        XCTAssertEqual(model.messages.map(\.id), (1...7).map(String.init))
        XCTAssertNil(model.failed)
        XCTAssertNil(model.before)
    }

    func testFailurePreservesCursorAndRetryReplacesNothing() async throws {
        let model = AgentTranscriptModel()
        await model.fetch(.latest, agentID: "one") { _, _ in try self.page([3, 4], before: "third") }
        await model.fetch(.earlier, agentID: "one") { _, _ in throw URLError(.timedOut) }
        XCTAssertEqual(model.failed, .earlier)
        XCTAssertEqual(model.before, "third")
        XCTAssertEqual(model.messages.map(\.id), ["3", "4"])

        await model.fetch(.earlier, agentID: "one") { _, _ in try self.page([1, 2], before: "third") }
        XCTAssertEqual(model.failed, .earlier)
        XCTAssertEqual(model.before, "third")
        await model.fetch(.earlier, agentID: "one") { _, _ in try self.page([1, 2]) }
        XCTAssertEqual(model.messages.map(\.id), ["1", "2", "3", "4"])
        XCTAssertNil(model.failed)
        XCTAssertNil(model.before)
    }

    func testMissingOlderPageOffersRetryWithoutHidingLoadedMessages() async throws {
        let model = AgentTranscriptModel()
        await model.fetch(.latest, agentID: "one") { _, _ in try self.page([3], before: "third") }
        await model.fetch(.earlier, agentID: "one") { _, _ in
            throw NetworkError.httpError(statusCode: 404, message: nil)
        }
        XCTAssertEqual(model.failed, .earlier)
        XCTAssertFalse(model.unavailable)
        XCTAssertEqual(model.before, "third")
        XCTAssertEqual(model.messages.map(\.id), ["3"])

        await model.fetch(.earlier, agentID: "one") { _, _ in try self.page([1, 2]) }
        XCTAssertNil(model.failed)
        XCTAssertEqual(model.messages.map(\.id), ["1", "2", "3"])
    }

    func testRefreshPrefersNewestMessageAtOverlappingPageBoundary() async throws {
        let model = AgentTranscriptModel()
        await model.fetch(.latest, agentID: "one") { _, _ in try self.page([1, 2]) }
        await model.fetch(.latest, agentID: "one") { _, cursor in
            if cursor == "fourth" { return try self.page([2, 3, 4]) }
            return try self.page([4, 5], before: "fourth", prefix: "Updated")
        }
        XCTAssertEqual(model.messages.map(\.id), ["1", "2", "3", "4", "5"])
        XCTAssertEqual(model.messages.first(where: { $0.id == "4" })?.text, "Updated 4")
    }

    func testFilteredPagesAndPersistingALiveMessagePreserveHistory() async throws {
        let model = AgentTranscriptModel()
        await model.fetch(.latest, agentID: "one", active: true) { _, _ in
            throw NetworkError.httpError(statusCode: 404, message: nil)
        }
        XCTAssertFalse(model.unavailable)
        await model.fetch(.latest, agentID: "one") { _, _ in try self.page([3, 999], before: "third") }
        await model.fetch(.earlier, agentID: "one") { _, cursor in
            if cursor == "third" { return try self.page([], before: "filtered") }
            XCTAssertEqual(cursor, "filtered")
            return try self.page([1, 2])
        }
        await model.fetch(.latest, agentID: "one") { _, cursor in
            XCTAssertNil(cursor)
            return try self.page([3, 4], before: "third")
        }
        XCTAssertEqual(model.messages.map(\.id), ["1", "2", "3", "4"])
        XCTAssertNil(model.before)
    }

    func testOldSessionAndCancellationDoNotLoopOrReportAFakeFailure() async throws {
        let model = AgentTranscriptModel()
        await model.fetch(.latest, agentID: "one") { _, _ in throw CancellationError() }
        XCTAssertNil(model.failed)
        XCTAssertFalse(model.unavailable)
        await model.fetch(.latest, agentID: "one") { _, _ in
            throw NetworkError.httpError(statusCode: 404, message: nil)
        }
        XCTAssertTrue(model.unavailable)
        await model.fetch(.latest, agentID: "one") { _, _ in
            XCTFail("An archived conversation should not be repeatedly requested.")
            throw CancellationError()
        }
        XCTAssertNil(model.failed)
        XCTAssertNil(model.loading)
    }

    func testReplacingTheFirstEventOfANewPageKeepsTheLoadedBacklog() async throws {
        let model = AgentTranscriptModel()
        await model.fetch(.latest, agentID: "one") { _, _ in try self.page([2, 999, 4], before: "second") }
        await model.fetch(.earlier, agentID: "one") { _, _ in try self.page([1]) }

        await model.fetch(.latest, agentID: "one") { _, before in
            if before == "third" { return try self.page([2], before: "second") }
            return try self.page([3, 4, 5], before: "third")
        }

        XCTAssertEqual(model.messages.map(\.id), ["1", "2", "3", "4", "5"])
        XCTAssertNil(model.before)
    }

    func testAnAgentFinishingDoesNotImplyItsEditsWereApplied() throws {
        func state(_ workspace: String, _ integration: String) throws -> AgentEditState? {
            let row = [
                "id": "one", "name": "Calendar", "task": "Compare dates", "model": "code",
                "status": "completed", "updatedAt": "2026-12-26T00:00:00Z",
                "workspace": workspace, "integration": integration
            ]
            let data = try JSONSerialization.data(withJSONObject: row)
            return AgentEditState(try JSONDecoder().decode(Specialist.self, from: data))
        }

        XCTAssertEqual(try state("shared", "applied"), .applied)
        XCTAssertEqual(try state("isolated", "applied"), .imported)
        XCTAssertEqual(try state("isolated", "pending"), .pending)
        XCTAssertEqual(try state("shared", "conflict"), .conflict)
        XCTAssertEqual(try state("shared", "discarded"), .discarded)
        XCTAssertNil(try state("future", "applied"))
    }
}
