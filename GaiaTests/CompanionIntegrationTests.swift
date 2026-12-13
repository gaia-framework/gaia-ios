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
        let page = try XCTUnwrap(app.url(forResource: "index", withExtension: "html", subdirectory: "CompanionRenderer"))
        let html = try String(contentsOf: page, encoding: .utf8)
        XCTAssertTrue(html.contains("style-src 'sha256-"))
        XCTAssertFalse(html.contains("'unsafe-inline'"))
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

final class CompanionPolicyTests: XCTestCase {
    @MainActor
    private func makeCenter() -> CompanionCenter {
        CompanionCenter(client: GaiaClient(endpoint: URL(fileURLWithPath: "/"), apiKey: ""), persistent: false)
    }

    private func run(_ detail: String?, status: RunStatus = .running, conversation: String = "chat") -> RunDTO {
        RunDTO(id: "r", conversationId: conversation, triggerMessageId: nil, userId: "user",
               status: status, statusDetail: detail, phase: nil, engineType: nil, engineExecutionId: nil,
               resultMessageId: nil, errorMessage: nil, errorCode: nil, errorRetryable: nil,
               createdAt: nil, updatedAt: nil, completedAt: nil)
    }

    @MainActor func testDelayedAdmissionCannotUseNewConsent() async throws {
        let center = makeCenter()
        XCTAssertNil(center.chatConsent(reduceMotion: false))
        center.prefs.chat = .expressive
        XCTAssertNil(center.chatConsent(reduceMotion: true))
        let initial = try XCTUnwrap(center.chatConsent(reduceMotion: false))
        XCTAssertEqual(initial, center.chatConsent(reduceMotion: false))
        center.prefs.still = true
        XCTAssertNil(center.chatConsent(reduceMotion: false))
        center.prefs.still = false
        let resumed = try XCTUnwrap(center.chatConsent(reduceMotion: false))
        XCTAssertNotEqual(initial, resumed)
        center.prefs.personalize = true
        let personalized = try XCTUnwrap(center.chatConsent(reduceMotion: false))
        XCTAssertNotEqual(resumed, personalized)
        center.prefs.enabled = false
        center.prefs.enabled = true
        XCTAssertNotEqual(personalized, center.chatConsent(reduceMotion: false))
    }

    @MainActor func testAlreadyPausedAtDepartureResumesAndCompletes() async throws {
        for mode in [CompanionPreferences.Background.important, .all] {
            for detail in ["waiting_for_budget", "waiting_for_recovery"] {
                let center = makeCenter()
                center.prefs.background = mode
                let pause = RunExecutionPause(runId: "r", statusDetail: detail)
                center.follow(.background(id: "r", conversation: "chat", approval: false, pause: pause))
                XCTAssertEqual(center.visible.first?.title, pause.title)
                await center.pollWork { _ in self.run(detail) }
                XCTAssertEqual(center.visible.first?.needsAttention, true)
                await center.pollWork { _ in self.run(nil) }
                XCTAssertEqual(center.visible.isEmpty, mode == .important)
                XCTAssertEqual(center.tasks.first?.needsAttention, false)
                await center.pollWork { _ in self.run(nil, status: .completed) }
                XCTAssertEqual(center.visible.first?.activity, .completed)
                await center.pollWork { _ in XCTFail("No terminal poll"); throw URLError(.timedOut) }
            }
        }
    }

    @MainActor func testHideStaleApprovalThenRestoreOnlyVerifiedMetadata() async throws {
        let center = makeCenter()
        center.prefs.background = .all
        center.follow(.background(id: "r", conversation: "chat", approval: true, pause: nil))
        await center.pollWork { _ in throw URLError(.timedOut) }
        XCTAssertTrue(center.visible.isEmpty)
        XCTAssertEqual(center.tasks.count, 1)
        await center.pollWork { _ in throw NetworkError.httpError(statusCode: 503, message: nil) }
        XCTAssertTrue(center.visible.isEmpty)
        await center.pollWork { _ in self.run("waiting_for_approval") }
        XCTAssertEqual(center.visible.first?.activity, .approval)
        XCTAssertEqual(center.tasks.first?.refreshFailures, 0)
        await center.pollWork { _ in throw NetworkError.apiError(statusCode: 403, message: nil, code: nil) }
        XCTAssertTrue(center.tasks.isEmpty)
        center.follow(.background(id: "r", conversation: "chat", approval: true, pause: nil))
        await center.pollWork { _ in self.run("waiting_for_approval", conversation: "other") }
        XCTAssertTrue(center.tasks.isEmpty)
    }

    @MainActor func testConversationDeletionDuringRefreshOnlyRemovesMatchingWork() async throws {
        let center = makeCenter()
        center.prefs.background = .all
        center.follow(.background(id: "other", conversation: "elsewhere", approval: true, pause: nil))
        center.follow(.background(id: "r", conversation: "chat", approval: false, pause: nil))
        await center.pollWork { id in
            if id == "r" {
                center.conversationDeleted("chat")
                return self.run("waiting_for_approval")
            }
            throw URLError(.timedOut)
        }
        XCTAssertEqual(center.tasks.map(\.conversation), ["elsewhere"])
    }

    @MainActor func testRetriesAreBoundedAndDismissalWins() async throws {
        let center = makeCenter()
        center.prefs.background = .important
        let item = CompanionWork(id: "r", conversation: "chat", activity: .approval)
        center.follow(item)
        var requests = 0
        for _ in 1...6 {
            await center.pollWork { _ in
                requests += 1
                throw URLError(.networkConnectionLost)
            }
        }
        XCTAssertEqual(requests, 4)
        XCTAssertTrue(center.tasks.isEmpty)
        center.follow(item)
        await center.pollWork { _ in
            center.remove(conversation: "chat")
            return self.run("waiting_for_approval")
        }
        XCTAssertTrue(center.tasks.isEmpty)
        center.follow(item)
        await center.pollWork { _ in
            center.prefs.enabled = false
            throw URLError(.timedOut)
        }
        XCTAssertTrue(center.tasks.isEmpty)
    }
}
