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

        let older = try await runs.getRunInspection("legacy")
        XCTAssertNil(older.diagnostics)
        XCTAssertNil(older.feedbackEnabled)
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

    func testPrivatePayloadsAndExport() async throws {
        let runs = client()
        try await runs.submitRunFeedback("test", feedback: .init(rating: .negative, reason: .wrongTool))
        let sample = try await runs.getEvaluationSample("test")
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
        case ("GET", "/api/v1/runs/legacy/inspection"):
            body = #"{"runId":"legacy","createdAt":"start","status":"failed","context":{},"usage":{},"timeline":[],"gaps":[]}"#
        case ("GET", "/api/v1/runs/test/inspection"), ("GET", "/api/v1/runs/wrong/inspection"):
            body = """
            {
                "runId":"test", "createdAt":"start", "status":"completed", "context":{},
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
            XCTAssertEqual(Set(batch.keys), ["platform", "samples"])
            XCTAssertEqual(batch["platform"] as? String, "ios")
            let samples = batch["samples"] as? [[String: Any]]
            XCTAssertEqual(samples?.count, 1)
            XCTAssertEqual(samples?.first?.count, 2)
            XCTAssertEqual(samples?.first?["stage"] as? String, "first_text")
            XCTAssertEqual(samples?.first?["durationMs"] as? Int, 0)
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
