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

    private func teamReport(revision: String = "retry", workerHistory: Bool = true) throws -> TeamInspectionReport {
        let metadata = workerHistory ? #""worker":2,"role":"build","# : ""
        let data = """
        {"runId":"lead","createdAt":"start","status":"completed","context":{},"usage":{"inputTokens":5},"gaps":[],"timeline":[],
         "tree":{"partial":false,"usage":{"inputTokens":77},"nodes":[
            {"runId":"initial","parentRunId":"lead","model":"A","status":"completed","createdAt":"start",
             "usage":{"inputTokens":40,"reportedCostMicroUnits":0,"unpriced":1}},
            {"runId":"retry","parentRunId":"lead","model":"B","status":"completed","createdAt":"start",
             "usage":{"inputTokens":30,"estimatedCostMicroUnits":7,"missingTokenReports":1}},
            {"runId":"other","parentRunId":"lead","model":"C","status":"completed","createdAt":"start","usage":{"inputTokens":2}},
            {"runId":"nested","parentRunId":"retry","status":"completed","createdAt":"start","usage":{}}]},
         "team":{"status":"complete","tasks":2,"accepted":2,"attempts":3,"partial":false,
            "startedAt":"2026-10-01T00:00:00Z","finishedAt":"2026-10-01T00:00:09Z",
            "allowances":[],"messages":[],"assignments":[
              {"key":"test","role":"dev","state":"accepted","dependsOn":[],"attempts":[
                {"attempt":1,"childRunId":"initial",\(metadata)"status":"completed","revisionRequested":false,
                 "admittedAt":"2026-10-01T00:00:02Z","completedAt":"2026-10-01T00:00:05Z"},
                {"attempt":2,"childRunId":"\(revision)",\(metadata)"status":"completed","revisionRequested":true,
                 "admittedAt":"2026-10-01T00:00:06Z","completedAt":"2026-10-01T00:00:08Z"}]},
              {"key":"extra","role":"dev","state":"accepted","dependsOn":[],"attempts":[
                {"attempt":1,"childRunId":"other","status":"completed","revisionRequested":false,
                 "admittedAt":"2026-10-01T00:00:01Z","completedAt":"2026-10-01T00:00:04Z"}]}]}}
        """
        let run = try JSONDecoder().decode(RunInspection.self, from: Data(data.utf8))
        return TeamInspectionReport(team: try XCTUnwrap(run.team), run: run)
    }

    func testTeamTimelineJoinsExactRunsAndKeepsRevisionsSeparate() throws {
        let report = try teamReport()
        XCTAssertFalse(report.partial)
        XCTAssertEqual(report.timeline.map(\.task), ["extra", "test", "test"])
        XCTAssertEqual(report.span, 9_000)
        XCTAssertEqual(report.offset(report.timeline[1]), 2_000)
        XCTAssertEqual(report.timeline[1].duration, 3_000)
        XCTAssertEqual(report.timeline.map { report.child($0.attempt)?.model }, ["C", "A", "B"])
        XCTAssertEqual(report.participant("initial"), "test · Attempt 1")
        XCTAssertEqual(report.participant("retry"), "test · Attempt 2")
        XCTAssertEqual(report.participant("missing"), "Unknown attempt")
        XCTAssertEqual(report.assignment(for: "retry"), "test · Attempt 2")
        XCTAssertNil(report.assignment(for: "nested"))
        XCTAssertEqual(report.total?.inputTokens, 77)
        XCTAssertEqual(report.lead.inputTokens, 5)
        let builder = try XCTUnwrap(report.workers.first { $0.id == .worker(2) })
        XCTAssertEqual(builder.title, "Worker 2 · build")
        XCTAssertEqual(report.revisions.first?.workerLabel, "Worker 2 · build")
        XCTAssertTrue(report.workers.contains { $0.id == .task("extra") })
        XCTAssertNil(report.timeline.first?.attempt.workerLabel)
        let worker = report.usage(builder.attempts)
        XCTAssertEqual(worker.input, 70)
        XCTAssertNil(worker.output)
        XCTAssertEqual(worker.reported, 0)
        XCTAssertEqual(worker.estimated, 7)
        XCTAssertTrue(worker.incomplete)
        XCTAssertEqual(report.usage(report.revisions).input, 30)
        XCTAssertNil(report.usage(report.revisions).reported)
    }

    func testLegacyAttemptsStayWithTheirTaskEvenIfCurrentRolesMatch() throws {
        let report = try teamReport(workerHistory: false)
        XCTAssertEqual(report.workers.count, 2)
        let first = try XCTUnwrap(report.workers.first { $0.id == .task("test") })
        let second = try XCTUnwrap(report.workers.first { $0.id == .task("extra") })
        XCTAssertEqual(first.title, "Task test · Current role dev")
        XCTAssertEqual(second.title, "Task extra · Current role dev")
        XCTAssertEqual(report.usage(first.attempts).input, 70)
        XCTAssertEqual(report.usage(second.attempts).input, 2)
    }

    func testTeamReviewHistoryOrdersTaskAndAttemptDecisionsWithoutDeduplicating() throws {
        let data = """
        {"key":"A","state":"blocked","role":"reviewer","dependsOn":[],
         "attempts":[{"attempt":1,"childRunId":"old","status":"completed","revisionRequested":false,"decision":"revise"},
                     {"attempt":2,"childRunId":"new","status":"completed","revisionRequested":true,"decision":"block"}],
         "reviews":[{"actor":"owner","decision":"block","attempt":1,"decidedAt":"2026-10-01T00:00:04.200Z"},
                    {"actor":"owner","decision":"block","decidedAt":"2026-10-01T00:00:00Z"},
                    {"actor":"lead","decision":"revise","attempt":1,"decidedAt":"2026-10-01T00:00:04.200Z"}]}
        """
        let task = try JSONDecoder().decode(TeamInspection.Assignment.self, from: Data(data.utf8))
        XCTAssertEqual(task.reviewHistory.map(\.attempt), [nil, 1, 1])
        XCTAssertEqual(task.reviewHistory.map(\.decision), ["block", "block", "revise"])
        XCTAssertFalse(task.showsAttemptDecision(task.attempts[0]))
        XCTAssertTrue(task.showsAttemptDecision(task.attempts[1]))
    }

    func testTeamHistoryNeverGuessesMissingOrAmbiguousWorkers() throws {
        for id in ["unknown", "lead", "initial", "nested"] {
            let report = try teamReport(revision: id)
            XCTAssertTrue(report.partial)
            XCTAssertNil(report.child(report.revisions[0]))
            XCTAssertNil(report.assignment(for: id))
            XCTAssertNil(report.usage(report.revisions).input)
            XCTAssertTrue(report.usage(report.revisions).incomplete)
        }
    }

    func testTeamMessageStatusTracksOriginalRecipientAcrossRetries() throws {
        func statuses(_ status: String) throws -> [String] {
            let snapshot = """
            {"rootRunId":"lead","objective":"Test","status":"\(status)","sequence":1,"revision":1,"roles":[],
             "tasks":[{"key":"B","role":"qa","state":"assigned","revision":1,"dependsOn":[],"instructions":"","acceptance":"",
                "attempts":[{"attempt":1,"subagentId":"worker","childRunId":"old","status":"completed","inputs":[]},
                            {"attempt":2,"subagentId":"worker","childRunId":"new","status":"running","inputs":[]}]}],
             "notes":[{"id":"1","from":"A","to":"B","text":"","createdAt":"start","recipientRunId":"old"},
                      {"id":"2","from":"A","to":"B","text":"","createdAt":"start","recipientRunId":"new"},
                      {"id":"3","from":"A","to":"B","text":"","createdAt":"start"},
                      {"id":"4","from":"A","to":"B","text":"","createdAt":"start","deliveredAt":"end"}]}
            """
            let board = try JSONDecoder().decode(AgentTeam.self, from: Data(snapshot.utf8))
            return board.notes.map(board.deliveryStatus)
        }
        for state in ["active", "sealed"] {
            XCTAssertEqual(try statuses(state), ["Not retrieved", "Pending", "Unknown", "Retrieved"])
        }
        for state in ["complete", "partial", "failed", "cancelled"] {
            XCTAssertEqual(try statuses(state), ["Not retrieved", "Not retrieved", "Not retrieved", "Retrieved"])
        }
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

    func testPagingKeepsScopedCursorsAndRejectsCycles() throws {
        let first = InspectionPages()
        XCTAssertNil(first.target(.newer, next: nil))
        XCTAssertNil(first.target(.older, next: ""))
        let second = try XCTUnwrap(first.target(.older, next: "cursor-one"))
        let third = try XCTUnwrap(second.target(.older, next: "cursor-two"))
        XCTAssertEqual(third.number, 3)
        XCTAssertNil(third.target(.older, next: "cursor-one"))
        XCTAssertEqual(third.target(.refresh, next: nil)?.before, "cursor-two")
        XCTAssertEqual(third.target(.newer, next: nil)?.before, "cursor-one")
        XCTAssertNil(second.target(.newer, next: "cursor-two")?.before)
        XCTAssertNil(first.before)
    }

    private func experienceClient(host: String = "example.test") -> RunsClient {
        let config = URLSessionConfiguration.ephemeral
        config.protocolClasses = [ExperienceTransport.self]
        return GaiaClient(endpoint: URL(string: "https://\(host)/api/v1")!,
                          session: URLSession(configuration: config), bearerToken: { _ in "synthetic" }).runs
    }

    func testCoverageSeparatesSkippedSamplingFromLostIntervals() async throws {
        for host in ["disabled.test", "example.test"] {
            let runs = experienceClient(host: host)
            let reporter = RunExperienceReporter(client: runs)
            defer { reporter.reset() }
            _ = await reporter.discover()
            let observation = RunExperience()
            observation.attach(reporter)
            observation.showing(true)
            observation.beginSend()
            observation.attachRun("test")
            observation.rendered(.firstActivity, run: "test")
            observation.showing(false)
            XCTAssertTrue(reporter.bufferedCoverage.isEmpty)
            XCTAssertEqual(reporter.bufferedSamples.count, host == "disabled.test" ? 0 : 1)
            XCTAssertFalse(reporter.conversationInspectionEnabled)
        }
    }

    func testCoverageCountsAbandonmentOverflowAndInvalidIntervalsOnce() async throws {
        let runs = experienceClient(host: "coverage.test")
        let reporter = RunExperienceReporter(client: runs)
        defer { reporter.reset() }
        _ = await reporter.discover()
        XCTAssertTrue(reporter.conversationInspectionEnabled)
        let scope = try XCTUnwrap(reporter.sample())
        let observation = RunExperience()
        observation.attach(reporter)
        observation.showing(true)
        observation.beginSend()
        observation.attachRun("a")
        observation.rendered(.firstActivity, run: "a")
        observation.rendered(.firstActivity, run: "a")
        observation.receivedApproval("first", run: "a")
        observation.receivedApproval("second", run: "a")
        observation.showedApproval("second", run: "a")
        observation.deciding("second", run: "a")
        observation.showing(false)
        observation.showing(false)
        XCTAssertEqual(reporter.bufferedSamples.map(\.stage), [.firstActivity, .approvalVisible])

        func count(_ stage: RunExperienceSample.Stage, _ outcome: RunExperienceCoverage.Outcome) -> Int {
            reporter.bufferedCoverage.first { $0.stage == stage && $0.outcome == outcome }?.count ?? 0
        }
        XCTAssertEqual(count(.firstActivity, .started), 1)
        XCTAssertEqual(count(.firstActivity, .discarded), 0)
        XCTAssertEqual(count(.firstText, .discarded), 1)
        XCTAssertEqual(count(.finalRender, .discarded), 1)
        XCTAssertEqual(count(.approvalVisible, .started), 2)
        XCTAssertEqual(count(.approvalVisible, .discarded), 1)
        XCTAssertEqual(count(.approvalResume, .discarded), 1)

        for _ in 0..<25 {
            reporter.count(.voicePlayback, .started, scope: scope)
            reporter.record(.voicePlayback, since: 0, scope: scope, now: 0.3)
        }
        reporter.count(.caughtUp, .started, scope: scope)
        reporter.record(.caughtUp, since: 0, scope: scope, now: 3601)
        XCTAssertEqual(reporter.bufferedSamples.count, 24)
        XCTAssertEqual(count(.voicePlayback, .started), 25)
        XCTAssertEqual(count(.voicePlayback, .dropped), 3)
        XCTAssertEqual(count(.caughtUp, .discarded), 1)
        XCTAssertLessThanOrEqual(reporter.bufferedCoverage.count, 21)
        reporter.reset()
        reporter.count(.voicePlayback, .started, scope: scope)
        XCTAssertTrue(reporter.bufferedCoverage.isEmpty)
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
    override class func canInit(with _: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
    override func stopLoading() { /* The fixture owns no transport to cancel. */ }

    override func startLoading() {
        let url = request.url!
        XCTAssertEqual(url.path, "/api/v1/runs/experience/config")
        let response = HTTPURLResponse(url: url, statusCode: 200, httpVersion: nil, headerFields: nil)!
        client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
        let body: String
        switch url.host {
        case "coverage.test":
            body = #"{"inspectionEnabled":true,"sampleRate":1,"coverageEnabled":true,"conversationInspectionEnabled":true}"#
        case "disabled.test":
            body = #"{"inspectionEnabled":true,"sampleRate":0,"coverageEnabled":true}"#
        default:
            body = #"{"inspectionEnabled":true,"sampleRate":1}"#
        }
        client?.urlProtocol(self, didLoad: Data(body.utf8))
        client?.urlProtocolDidFinishLoading(self)
    }
}
