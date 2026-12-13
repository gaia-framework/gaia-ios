import Foundation
import GaiaSDK
import XCTest
@testable import Gaia

final class CompanionIntegrationTests: XCTestCase {
    @MainActor
    private func makeCenter() -> CompanionCenter {
        CompanionCenter(client: GaiaClient(endpoint: URL(fileURLWithPath: "/"), apiKey: ""), persistent: false)
    }

    @MainActor func testDefaultsAndMasterSwitch() async {
        let center = makeCenter()
        XCTAssertFalse(center.prefs.auto)
        XCTAssertFalse(center.prefs.showsChat)
        XCTAssertFalse(center.prefs.tracksWork)
        XCTAssertFalse(center.prefs.personalize)
        center.prefs.chat = .expressive
        center.prefs.background = .important
        center.follow(CompanionWork(id: "run", conversation: "chat", activity: .approval))
        XCTAssertEqual(center.visible.count, 1)
        center.prefs.enabled = false
        XCTAssertFalse(center.prefs.showsChat)
        XCTAssertTrue(center.tasks.isEmpty)
        XCTAssertFalse(center.claimRunCue("run:working"))
        center.prefs.enabled = true
        XCTAssertTrue(center.prefs.canDirectChat)
        XCTAssertTrue(center.prefs.tracksWork)
        XCTAssertTrue(center.tasks.isEmpty)
    }

    @MainActor func testOneDecisionPerRunPhaseWithSpacingAndNoStillRequests() async {
        let center = makeCenter()
        let time = Date()
        center.prefs.chat = .activity
        XCTAssertFalse(center.claimRunCue("r:working", now: time))
        center.prefs.chat = .expressive
        XCTAssertTrue(center.claimRunCue("r:working", now: time))
        XCTAssertFalse(center.claimRunCue("r:tool", now: time.addingTimeInterval(0.2)))
        XCTAssertFalse(center.claimRunCue("r:working", now: time.addingTimeInterval(5)))
        XCTAssertTrue(center.claimRunCue("r:tool", now: time.addingTimeInterval(5)))
        center.prefs.still = true
        XCTAssertFalse(center.claimRunCue("r:approval", now: time.addingTimeInterval(10)))
    }

    @MainActor func testBackgroundTaskOwnershipAndKeyUpdates() async {
        let center = makeCenter()
        let item = CompanionWork(id: "task", conversation: "a", activity: .working)
        center.prefs.background = .important
        center.follow(item)
        XCTAssertTrue(center.visible.isEmpty)
        center.prefs.background = .all
        XCTAssertEqual(center.visible, [item])
        let response = RunRecoveryResponse(runId: "task", conversationId: "b", status: .completed,
            statusDetail: nil, latestSequence: 2, partialMessage: nil, resultMessageId: nil, errorMessage: nil,
            errorCode: nil, errorRetryable: nil, pendingApproval: nil)
        XCTAssertNil(item.updating(from: response))
        let run = RunDTO(id: "task", conversationId: "a", triggerMessageId: nil, userId: "user-1",
                         status: .running, statusDetail: "waiting_for_approval", phase: nil, engineType: nil,
                         engineExecutionId: nil, resultMessageId: nil, errorMessage: nil, errorCode: nil,
                         errorRetryable: nil, createdAt: nil, updatedAt: nil, completedAt: nil)
        XCTAssertNil(item.updating(from: run, owner: "user-2"))
        XCTAssertEqual(item.updating(from: run, owner: "user-1")?.activity, .approval)
        center.remove(conversation: "b")
        XCTAssertEqual(center.visible, [item])
        center.remove(conversation: "a")
        XCTAssertTrue(center.visible.isEmpty)
    }

    func testPackagedRendererAndPoster() throws {
        let app = Bundle.main
        XCTAssertNotNil(app.url(forResource: "index", withExtension: "html", subdirectory: "CompanionRenderer"))
        XCTAssertNotNil(app.url(forResource: "calm", withExtension: "webp", subdirectory: "CompanionRenderer/voice-companion"))
        let frame = CompanionFrame(phase: .attend, level: 0.8, style: .lively, interrupt: 1)
        let data = try JSONEncoder().encode(frame)
        let values = try XCTUnwrap(JSONSerialization.jsonObject(with: data) as? [String: Any])
        XCTAssertEqual(values["phase"] as? String, "attend")
        XCTAssertEqual(values["interrupt"] as? Int, 1)
        XCTAssertNil(values["captions"])
        XCTAssertNil(values["conversationId"])
    }
}
