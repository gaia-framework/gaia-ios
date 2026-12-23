import Foundation
import GaiaSDK
import XCTest

final class RunInspectionTests: XCTestCase {
    private func client() -> RunsClient {
        let config = URLSessionConfiguration.ephemeral
        config.protocolClasses = [InspectionTransport.self]
        return GaiaClient(endpoint: URL(string: "https://example.test/api/v1")!,
                          session: URLSession(configuration: config), bearerToken: { _ in "synthetic" }).runs
    }

    func testInspectionPreservesUnknownKindsAndZeroUsage() async throws {
        let runs = client()
        let config = try await runs.getExperienceConfiguration()
        XCTAssertTrue(config.inspectionEnabled)
        XCTAssertEqual(config.sampleRate, 0.5)
        XCTAssertFalse(config.coverageEnabled)
        XCTAssertFalse(config.conversationInspectionEnabled)

        let value = try await runs.getRunInspection("test")
        XCTAssertEqual(value.timeline.first?.kind, "future")
        XCTAssertEqual(value.usage.outputTokens, 0)
        XCTAssertNil(value.usage.inputTokens)
        XCTAssertEqual(value.gaps, ["records_limited"])
        XCTAssertEqual(value.diagnostics?.operations.first?.httpStatus, 429)
        XCTAssertEqual(value.diagnostics?.operations.first?.retries, 1)
        XCTAssertEqual(value.diagnostics?.operations.first?.waitMs, 5)
        XCTAssertEqual(value.diagnostics?.operations.first?.durationMs, 10.25)
        XCTAssertEqual(value.diagnostics?.context?["sources"], 0)
        XCTAssertEqual(value.tree?.usage.inputTokens, 9)
        XCTAssertEqual(value.tree?.nodes.first?.parentRunId, "test")
        XCTAssertTrue(value.tree?.partial == true)
        XCTAssertEqual(value.feedback, .init(rating: .negative, reason: .wrongTool))
        XCTAssertEqual(value.versions?.instructions, "inst-revision")

        let older = try await runs.getRunInspection("legacy")
        XCTAssertNil(older.diagnostics)
        XCTAssertNil(older.feedbackEnabled)
        XCTAssertNil(older.versions)
    }

    func testConversationInspectionPagesAndUsage() async throws {
        let runs = client()
        let page = try await runs.getConversationInspection("thread")
        XCTAssertEqual(page.nextBefore, "older")
        XCTAssertEqual(page.turns.map(\.runId), ["latest"])
        XCTAssertEqual(page.usage.inputTokens, 48)
        XCTAssertEqual(page.childUsage.inputTokens, 15)
        XCTAssertEqual(page.usage.reportedCostMicroUnits, 0)
        XCTAssertEqual(page.usage.estimatedCostMicroUnits, 17)
        XCTAssertEqual(page.turns.first?.inputContextTokens, 33)
        XCTAssertEqual(page.turns.first?.historyMessages, 0)
        XCTAssertEqual(page.turns.first?.versions?.settings, "settings-revision")
        XCTAssertEqual(page.models.first?.usage.unpriced, 1)
        XCTAssertNil(page.models.first?.model)

        let older = try await runs.getConversationInspection("thread", before: page.nextBefore)
        XCTAssertTrue(older.partial)
        XCTAssertTrue(older.turns.isEmpty)
        XCTAssertNil(older.nextBefore)
        XCTAssertNil(older.usage.inputTokens)

        do {
            _ = try await runs.getConversationInspection("different")
            XCTFail("Expected a mismatched conversation to fail")
        } catch NetworkError.invalidResponse {}
    }

    func testBoundedCoverageWithAndWithoutMeasurements() async throws {
        let runs = client()
        let item = try XCTUnwrap(RunExperienceCoverage(stage: .firstText, outcome: .started, count: 2))
        let measurement = try XCTUnwrap(RunExperienceSample(stage: .firstText, durationMs: 0))
        let delayed = try XCTUnwrap(RunExperienceSample(stage: .firstText, durationMs: 2001))
        try await runs.reportExperience([], coverage: [item])
        try await runs.reportExperience([measurement], coverage: [item])
        try await runs.reportExperience([delayed], coverage: [])
        XCTAssertNil(RunExperienceCoverage(stage: .caughtUp, outcome: .dropped, count: 0))
        XCTAssertNil(RunExperienceCoverage(stage: .approvalResume, outcome: .discarded, count: 1_000_001))
        for count in [2, 22] {
            do {
                try await runs.reportExperience([], coverage: Array(repeating: item, count: count))
                XCTFail("Expected duplicate or excessive counters to fail")
            } catch NetworkError.invalidResponse {}
        }
    }

    func testOnlyNegativeRatingsCanIncludeAReason() throws {
        let staleReason = RunFeedback(rating: .positive, reason: .slow)
        let value = try JSONDecoder().decode(RunFeedback.self, from: Data(#"{"rating":"positive","reason":"slow"}"#.utf8))
        for feedback in [staleReason, value, RunFeedback(rating: .negative)] {
            XCTAssertNil(feedback.reason)
            let body = try JSONEncoder().encode(feedback)
            let request = try JSONDecoder().decode([String: String].self, from: body)
            XCTAssertEqual(request, ["rating": feedback.rating.rawValue])
        }
    }

    func testTeamExportOnlyIncludesAggregateEvidence() throws {
        let response = """
        {"version":1,"status":"completed","partial":false,"prompt":"private","approvals":[],"children":[],
        "tools":[{"tool":"team_decide","status":"completed","input":"private"}],
        "team":{"status":"partial","tasks":3,"accepted":2,"abandoned":1,"attempts":4,"retries":1,
        "dependencies":2,"messages":3,"delivered":1,"taskDescriptions":["private"],"findings":["private"],
        "reasoning":"private","notes":["private"],"tree":{"partial":false,"runId":"private","inputTokens":82,"outputTokens":14,"reportedCostMicroUnits":0}}}
        """
        let sample = try JSONDecoder().decode(RunEvaluationSample.self, from: Data(response.utf8))
        let team = try XCTUnwrap(sample.team)
        XCTAssertEqual(team.status, "partial")
        XCTAssertEqual([team.tasks, team.accepted, team.abandoned, team.attempts, team.retries], [3, 2, 1, 4, 1])
        XCTAssertEqual([team.dependencies, team.messages, team.delivered], [2, 3, 1])
        XCTAssertEqual(team.tree.inputTokens, 82)
        XCTAssertEqual(team.tree.outputTokens, 14)
        XCTAssertEqual(team.tree.reportedCostMicroUnits, 0)
        XCTAssertEqual(sample.tools.first?.tool, "team_decide")
        let exported = String(decoding: try JSONEncoder().encode(sample), as: UTF8.self)
        XCTAssertFalse(exported.contains("private"))

        let usage = try JSONDecoder().decode(RunEvaluationSample.Team.TreeUsage.self, from: Data(#"{"partial":true}"#.utf8))
        XCTAssertTrue(usage.partial)
        XCTAssertNil(usage.inputTokens)
        XCTAssertNil(usage.reportedCostMicroUnits)
    }

    func testPrivatePayloadsAndExport() async throws {
        let runs = client()
        try await runs.submitRunFeedback("test", feedback: .init(rating: .negative, reason: .wrongTool))
        let sample = try await runs.getEvaluationSample("test")
        XCTAssertNil(sample.team)
        XCTAssertEqual(sample.tools.first?.tool, "custom_1")
        let exported = String(decoding: try JSONEncoder().encode(sample), as: UTF8.self)
        XCTAssertFalse(exported.contains("private-field"))

        XCTAssertNil(RunExperienceSample(stage: .firstActivity, durationMs: -1))
        XCTAssertNil(RunExperienceSample(stage: .firstText, durationMs: 3_600_001))
        let measurement = try XCTUnwrap(RunExperienceSample(stage: .firstText, durationMs: 0))
        try await runs.reportExperience([measurement])
        for count in [0, 25] {
            do {
                try await runs.reportExperience(Array(repeating: measurement, count: count))
                XCTFail("Expected invalid batch")
            } catch NetworkError.invalidResponse {}
        }
    }

    func testInvalidAndMismatchedIdentifiers() async throws {
        for id in ["", "..", "../other"] {
            do {
                _ = try await client().getRunInspection(id)
                XCTFail("Expected invalid identifier")
            } catch NetworkError.invalidURL {}
        }
        do {
            _ = try await client().getRunInspection("wrong")
            XCTFail("Expected a different run to be rejected")
        } catch NetworkError.invalidResponse {}
    }
}

private final class InspectionTransport: URLProtocol {
    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
    override func stopLoading() {}

    override func startLoading() {
        XCTAssertEqual(request.value(forHTTPHeaderField: "Authorization"), "Bearer synthetic")
        let url = request.url!
        let body: String
        switch (request.httpMethod, url.path) {
        case ("GET", "/api/v1/runs/experience/config"):
            body = #"{"inspectionEnabled":true,"sampleRate":0.5}"#
        case ("GET", "/api/v1/runs/conversations/thread/inspection"),
             ("GET", "/api/v1/runs/conversations/different/inspection"):
            if url.query == nil {
                body = """
                {
                    "conversationId":"thread","turns":[
                        {"runId":"latest","createdAt":"start","status":"completed","usage":{},
                         "inputContextTokens":33,"historyMessages":0,"toolCalls":1,"childRuns":1,
                         "versions":{"settings":"settings-revision"}}
                    ],
                    "usage":{"inputTokens":48,"reportedCostMicroUnits":0,"estimatedCostMicroUnits":17},
                    "childUsage":{"inputTokens":15},"models":[{"usage":{"unpriced":1}}],
                    "toolCalls":1,"childRuns":1,"modelSwitches":0,"partial":false,"nextBefore":"older"
                }
                """
            } else {
                XCTAssertEqual(url.query, "before=older")
                body = """
                {"conversationId":"thread","turns":[],"usage":{},"childUsage":{},"models":[],
                 "toolCalls":0,"childRuns":0,"modelSwitches":0,"partial":true}
                """
            }
        case ("GET", "/api/v1/runs/legacy/inspection"):
            body = #"{"runId":"legacy","createdAt":"start","status":"failed","context":{},"usage":{},"timeline":[],"gaps":[]}"#
        case ("GET", "/api/v1/runs/test/inspection"), ("GET", "/api/v1/runs/wrong/inspection"):
            body = """
            {
                "runId":"test", "createdAt":"start", "status":"completed", "context":{},
                "versions":{"instructions":"inst-revision"},
                "timeline":[{"kind":"future","at":"time"}], "gaps":["records_limited"], "usage":{"outputTokens":0},
                "diagnostics":{"truncated":true, "context":{"sources":0}, "warnings":["limited"],
                    "operations":[{"at":"start","kind":"model","status":"failed","durationMs":10.25,"httpStatus":429,"retries":1,"waitMs":5}]},
                "tree":{"partial":true,"usage":{"inputTokens":9},
                    "nodes":[{"runId":"child","parentRunId":"test","status":"completed","createdAt":"start","usage":{}}]},
                "feedbackEnabled":true, "feedback":{"rating":"negative","reason":"wrong_tool"}
            }
            """
        case ("GET", "/api/v1/runs/test/inspection/sample"):
            body = """
            {"version":1,"partial":false,"status":"completed","model":"private-field","approvals":[],"children":[],
             "tools":[{"tool":"custom_1","status":"completed","input":"private-field"}]}
            """
        case ("POST", "/api/v1/runs/test/feedback"):
            XCTAssertEqual(payload() as? [String: String], ["rating": "negative", "reason": "wrong_tool"])
            body = #"{"ok":true}"#
        case ("POST", "/api/v1/runs/experience"):
            let batch = payload()
            let samples = batch["samples"] as? [[String: Any]]
            let delayed = samples?.first?["durationMs"] as? Int == 2001
            if delayed {
                XCTAssertEqual((batch["coverage"] as? [[String: Any]])?.count, 0)
            } else if let coverage = batch["coverage"] as? [[String: Any]] {
                XCTAssertEqual(Set(batch.keys), ["platform", "samples", "coverage"])
                XCTAssertEqual(coverage.count, 1)
                XCTAssertEqual(coverage.first?.count, 3)
                XCTAssertEqual(coverage.first?["count"] as? Int, 2)
                XCTAssertEqual(coverage.first?["stage"] as? String, "first_text")
                XCTAssertEqual(coverage.first?["outcome"] as? String, "started")
            } else {
                XCTAssertEqual(Set(batch.keys), ["platform", "samples"])
            }
            XCTAssertEqual(batch["platform"] as? String, "ios")
            if samples?.isEmpty == true {
                XCTAssertNotNil(batch["coverage"])
            } else {
                XCTAssertEqual(samples?.count, 1)
                XCTAssertEqual(samples?.first?.count, 2)
                XCTAssertEqual(samples?.first?["stage"] as? String, "first_text")
                XCTAssertEqual(samples?.first?["durationMs"] as? Int, delayed ? 2001 : 0)
            }
            body = ""
        default:
            XCTFail("Unexpected inspection request")
            body = "{}"
        }
        let response = HTTPURLResponse(url: url, statusCode: body.isEmpty ? 204 : 200, httpVersion: nil, headerFields: nil)!
        client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
        client?.urlProtocol(self, didLoad: Data(body.utf8))
        client?.urlProtocolDidFinishLoading(self)
    }

    private func payload() -> [String: Any] {
        if let stream = request.httpBodyStream {
            stream.open()
            defer { stream.close() }
            return (try? JSONSerialization.jsonObject(with: stream)) as? [String: Any] ?? [:]
        }
        return (try? JSONSerialization.jsonObject(with: request.httpBody ?? Data())) as? [String: Any] ?? [:]
    }
}
