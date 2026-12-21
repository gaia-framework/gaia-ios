import GaiaSDK
import SwiftUI
import XCTest
@testable import Gaia

@MainActor
final class RunInspectorTests: XCTestCase {
    private func snapshot(gaps: String = "[]", decision: String = "2026-10-01T00:00:04Z") throws -> RunInspection {
        let raw = """
        {
            "runId":"run","status":"completed","createdAt":"2026-10-01T00:00:00Z",
            "completedAt":"2026-10-01T00:00:05Z","context":{},"usage":{},"gaps":\(gaps),
            "timeline":[
                {"kind":"approval","at":"2026-10-01T00:00:02Z","decidedAt":"\(decision)"},
                {"kind":"approval","at":"2026-10-01T00:00:01Z","decidedAt":"2026-10-01T00:00:03Z"}
            ],
            "tree":{"partial":true,"usage":{},"nodes":[
                {"runId":"child","parentRunId":"run","createdAt":"start","status":"failed","usage":{}},
                {"runId":"run","createdAt":"start","status":"completed","usage":{}},
                {"runId":"loop","parentRunId":"loop","createdAt":"start","status":"completed","usage":{}}
            ]},
            "diagnostics":{"truncated":false,"warnings":[],"operations":[
                {"at":"2026-10-01T00:00:00.250Z","kind":"model","status":"completed","durationMs":2000},
                {"at":"unknown","kind":"other","status":"unknown"}
            ]}
        }
        """
        return try JSONDecoder().decode(RunInspection.self, from: Data(raw.utf8))
    }

    func testWaitDoesNotDoubleCountOverlapsOrGuessMissingTime() throws {
        XCTAssertEqual(InspectionTime.approvalWait(try snapshot()), 3_000)
        XCTAssertNil(InspectionTime.approvalWait(try snapshot(gaps: #"["records_limited"]"#)))
        XCTAssertNil(InspectionTime.approvalWait(try snapshot(decision: "2026-10-01T00:00:06Z")))
        XCTAssertNil(InspectionTime.approvalWait(try snapshot(decision: "invalid")))
        XCTAssertNil(InspectionTime.between("2026-10-01T00:00:02Z", "2026-10-01T00:00:01Z"))
        XCTAssertEqual(countLabel(nil), "—")
        XCTAssertEqual(countLabel(0), 0.formatted())
    }

    func testTreeAndWaterfallAreSafeForIncompleteOrUnorderedData() throws {
        let run = try snapshot()
        let branches = InspectionBranch.ordered(try XCTUnwrap(run.tree?.nodes))
        XCTAssertEqual(branches.map(\.id), ["run", "child", "loop"])
        XCTAssertEqual(branches.map(\.depth), [0, 1, 0])
        let chart = OperationWaterfall(run: run, diagnostics: try XCTUnwrap(run.diagnostics))
        XCTAssertEqual(chart.scale, 5_000)
        XCTAssertEqual(chart.intervals.first?.start, 250)
        XCTAssertNil(chart.intervals.last?.start)
        XCTAssertEqual(inspectionLabel("historyMessages"), "History Messages")
    }

    func testFailedRunCanBeInspectedWithoutAnAssistantReply() throws {
        let data = Data(#"{"id":"run","triggerMessageId":"server-id","conversationId":"c","status":"failed"}"#.utf8)
        let run = try JSONDecoder().decode(RunDTO.self, from: data)
        let user = ChatMessage(id: "local", message: "Ask", isUser: true, backendMessageId: "server-id")
        let anchors = RunStatusAnchors(messages: [user], runs: [run], visible: { _ in true })
        XCTAssertEqual(anchors.withoutReply["server-id"]?.first?.id, "run")
        let assistant = ChatMessage(id: "reply", message: "Partial", isUser: false, runId: "run")
        let anchored = RunStatusAnchors(messages: [user, assistant], runs: [run], visible: { _ in true })
        XCTAssertTrue(anchored.withoutReply.isEmpty)
        XCTAssertEqual(anchored.rows["reply"]?.id, "run")

        let cancelled = Data(#"{"id":"cancelled","triggerMessageId":"server-id","conversationId":"c","status":"cancelled","resultMessageId":"hidden"}"#.utf8)
        let hidden = try JSONDecoder().decode(RunDTO.self, from: cancelled)
        let noReply = RunStatusAnchors(messages: [user], runs: [hidden], visible: { _ in true })
        XCTAssertEqual(noReply.withoutReply["server-id"]?.first?.status, .cancelled)
    }

    private func experienceClient() -> RunsClient {
        let config = URLSessionConfiguration.ephemeral
        config.protocolClasses = [ExperienceTransport.self]
        return GaiaClient(endpoint: URL(string: "https://example.test/api/v1")!,
                          session: URLSession(configuration: config), bearerToken: { _ in "synthetic" }).runs
    }

    func testApprovalResumeIgnoresReplaysAndStopsBeforeTheNextUserWait() async {
        let runs = experienceClient()
        let reporter = RunExperienceReporter(client: runs)
        defer { reporter.reset() }
        let enabled = await reporter.discover()
        XCTAssertTrue(enabled)

        var ticks = 0.0
        let observation = RunExperience(now: { ticks })
        observation.attach(reporter)
        observation.showing(true)
        observation.beginSend()
        observation.attachRun("a")
        observation.deciding("first", run: "a")
        ticks = 0.010
        observation.recovered("a", status: .running, pending: "first")
        for detail in ["waiting_for_approval", "waiting_for_budget", "waiting_for_recovery", "cancelling"] {
            observation.recovered("a", status: .running, statusDetail: detail, pending: nil)
        }
        observation.recovered("a", status: .queued, pending: nil)
        observation.resumed("other")
        XCTAssertTrue(reporter.bufferedSamples.isEmpty)

        ticks = 0.042
        observation.recovered("a", status: .running, statusDetail: "waiting_for_approval", pending: "second")
        ticks += 5
        observation.deciding("second", run: "a")
        ticks += 0.075
        observation.recovered("a", status: .running, pending: nil)
        observation.resumed("a")
        observation.deciding("third", run: "a")
        ticks += 0.015
        observation.recovered("a", status: .completed, pending: nil)
        observation.completed(run: "a", messageID: "result")
        XCTAssertTrue(observation.isResult(run: "a", messageID: "result"))
        XCTAssertEqual(reporter.bufferedSamples.map(\.stage), [.approvalResume, .approvalResume, .approvalResume])
        XCTAssertEqual(reporter.bufferedSamples.map(\.durationMs), [42, 75, 15])

        observation.recovering("b")
        observation.deciding("fourth", run: "b")
        ticks += 0.050
        observation.receivedApproval("fourth", run: "b")
        observation.resumed("b")
        observation.deciding("fifth", run: "b")
        ticks += 0.020
        observation.receivedApproval("sixth", run: "b")
        observation.deciding("sixth", run: "b")
        observation.recovered("b", status: .failed, pending: nil)
        XCTAssertEqual(reporter.bufferedSamples.filter { $0.stage == .approvalResume }.map(\.durationMs),
                       [42, 75, 15, 50, 20])
    }

    func testSamplingRequiresDiscoveryAndForegroundAndUsesOneEventPerStage() async throws {
        let runs = experienceClient()
        let reporter = RunExperienceReporter(client: runs)
        defer { reporter.reset() }
        var ticks = 1.0
        let observation = RunExperience(now: { ticks })
        observation.attach(reporter)
        observation.showing(true)
        observation.beginSend()
        observation.attachRun("a")
        XCTAssertFalse(observation.observing("a"))
        let enabled = await reporter.discover()
        XCTAssertTrue(enabled)
        observation.beginSend()
        observation.attachRun("a")
        XCTAssertTrue(observation.observing("a"))

        ticks = 1.5
        observation.rendered(.firstText, run: "other")
        observation.rendered(.firstText, run: "a")
        observation.receivedApproval("gate", run: "a")
        ticks = 2
        observation.rendered(.firstText, run: "a")
        observation.showedApproval("gate", run: "a")
        observation.receivedApproval("gate", run: "a")
        observation.showedApproval("gate", run: "a")
        observation.deciding("gate", run: "a")
        ticks = 2.25
        observation.recovered("a", status: .running, pending: nil)
        observation.completed(run: "a", messageID: "result")
        XCTAssertFalse(observation.isResult(run: "a", messageID: "intermediate"))
        XCTAssertTrue(observation.isResult(run: "a", messageID: "result"))
        observation.rendered(.finalRender, run: "a")
        observation.showing(false)
        observation.rendered(.firstActivity, run: "a")
        XCTAssertFalse(observation.observing("a"))
        XCTAssertEqual(reporter.bufferedSamples.map(\.stage), [.firstText, .approvalVisible, .approvalResume, .finalRender])
        XCTAssertEqual(reporter.bufferedSamples.map(\.durationMs), [500, 500, 250, 1250])

        observation.showing(true)
        observation.recovering("b")
        ticks = 3
        observation.recovered("b", status: .completed, pending: nil)
        observation.rendered(.firstText, run: "b")
        XCTAssertEqual(reporter.bufferedSamples.last?.stage, .caughtUp)
        XCTAssertEqual(reporter.bufferedSamples.last?.durationMs, 750)
        let owner = try XCTUnwrap(reporter.sample())
        for _ in 0..<50 { reporter.record(.voicePlayback, since: 1, scope: owner, now: 2) }
        XCTAssertEqual(reporter.bufferedSamples.count, 24)
        reporter.reset()
        reporter.record(.voicePlayback, since: 1, scope: owner, now: 2)
        XCTAssertTrue(reporter.bufferedSamples.isEmpty)
    }
}

private final class ExperienceTransport: URLProtocol {
    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
    override func stopLoading() {}

    override func startLoading() {
        let url = request.url!
        XCTAssertEqual(url.path, "/api/v1/runs/experience/config")
        let response = HTTPURLResponse(url: url, statusCode: 200, httpVersion: nil, headerFields: nil)!
        client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
        client?.urlProtocol(self, didLoad: Data(#"{"inspectionEnabled":true,"sampleRate":1}"#.utf8))
        client?.urlProtocolDidFinishLoading(self)
    }
}
