import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif
import XCTest
@testable import GaiaSDK

final class CodeAutomationTests: XCTestCase {
    private let key = UUID(uuidString: "12345678-1234-1234-1234-123456789012")!

    private func client(_ host: String = "ok", paired: Bool = false) -> CodeSessionsClient {
        let config = URLSessionConfiguration.ephemeral
        config.protocolClasses = [AutomationPeer.self]
        let api = GaiaClient(endpoint: URL(string: "https://\(host).invalid/api/v1")!,
                             session: URLSession(configuration: config)) { _ in "synthetic" }
        return CodeSessionsClient(api: api, isPaired: paired)
    }

    func testScheduleLimitsAreInclusiveAndEnforced() {
        for (minutes, limit) in [(60, 1), (10080, 30)] {
            XCTAssertNotNil(CodeRoutine.Bounds(intervalMinutes: minutes, limit: limit))
        }
        for (minutes, limit) in [(59, 1), (10081, 2), (60, 0), (60, 31)] {
            XCTAssertNil(CodeRoutine.Bounds(intervalMinutes: minutes, limit: limit))
        }
    }

    func testPairedRunOnlySubmitsApprovedDefinition() async throws {
        let api = client(paired: true)
        let catalog = try await api.capabilities()
        XCTAssertTrue(catalog.supportsRoutines)
        let routines = try await api.routines()
        let checks = try XCTUnwrap(routines.first)
        XCTAssertFalse(checks.usesModel)
        XCTAssertTrue(checks.canStart)
        XCTAssertTrue(routines.last?.usesModel == true)
        let session = try await api.start(checks, requestId: key)
        XCTAssertEqual(session.routine?.kind, "checks")
        XCTAssertEqual(session.routine?.revision, checks.revision)
        XCTAssertTrue(catalog.supportsHostedChecks(session))
        let old = try await client("legacy").capabilities()
        XCTAssertFalse(old.supportsRoutines)
        XCTAssertFalse(old.supportsHostedChecks(session))
    }

    func testAssistantScheduleAndCancellationUseReturnedIdentity() async throws {
        let api = client()
        let routines = try await api.routines()
        let item = try XCTUnwrap(routines.last)
        let bounds = try XCTUnwrap(CodeRoutine.Bounds(intervalMinutes: 120, limit: 4))
        let updated = try await api.schedule(item, bounds: bounds, requestId: key)
        let scheduled = try XCTUnwrap(updated.last)
        XCTAssertEqual(scheduled.schedule?.remaining, 4)
        XCTAssertEqual(scheduled.schedule?.intervalMinutes, 120)
        XCTAssertNotNil(scheduled.schedule?.nextRun)
        let forbidden = client("forbidden", paired: true)
        await invalid { _ = try await forbidden.schedule(item, bounds: bounds, requestId: key) }
        await invalid { _ = try await forbidden.cancelSchedule(scheduled, requestId: key) }
        await invalid { _ = try await client("forbidden").schedule(scheduled, bounds: bounds, requestId: key) }
        await invalid { _ = try await client("forbidden").cancelSchedule(item, requestId: key) }
        let result = try await api.cancelSchedule(scheduled, requestId: key)
        XCTAssertNil(result.last?.schedule)
    }

    func testRecentRunsRequireNewReadAndMatchingRoutine() async throws {
        let api = client("history", paired: true)
        let list = try await api.routines()
        let routine = try XCTUnwrap(list.first)
        XCTAssertEqual(routine.recentRuns?.first?.savedChecks, "passed")
        XCTAssertNotNil(routine.recentRuns?.first?.updated)
        XCTAssertNil(list.last?.recentRuns)
        let result = try await api.openRun(id: "task", of: routine)
        XCTAssertEqual(result.id, "task")
        await invalid { _ = try await client("forbidden").openRun(id: "unlisted", of: routine) }
        await invalid { _ = try await client("other").openRun(id: "task", of: routine) }
        await invalid { _ = try await client("duplicateRuns").routines() }
    }

    func testUnexpectedTargetAndDuplicateDefinitionsAreRejected() async throws {
        await invalid { _ = try await client("duplicate").routines() }
        let routines = try await client().routines()
        let item = try XCTUnwrap(routines.first)
        await invalid { _ = try await client("wrong").start(item, requestId: key) }
        await invalid { _ = try await client("changed").start(item, requestId: key) }
    }

    func testHostedResultsAreBoundToLastPush() async throws {
        let api = client()
        let caps = try await api.capabilities()
        let session = try await api.detail(id: "task")
        let result = try await api.hostedChecks(for: session)
        XCTAssertEqual(result.sha, session.pushed)
        XCTAssertNotEqual(result.sha, session.commitSha)
        XCTAssertEqual(result.state, "pending")
        XCTAssertEqual(result.checks.map(\.status), ["passed", "pending", "skipped"])
        XCTAssertTrue(result.truncated)
        await invalid { _ = try await client("wrong").hostedChecks(for: session) }
        for host in ["private", "unpushed"] {
            let unsupported = try await client(host).detail(id: "task")
            XCTAssertFalse(caps.supportsHostedChecks(unsupported))
            await invalid { _ = try await client("forbidden").hostedChecks(for: unsupported) }
        }
    }

    func testWorkflowUsesApprovedRevisionsAndCancelsOnlyPendingWork() async throws {
        let api = client("workflow", paired: true)
        let catalog = try await api.capabilities()
        XCTAssertTrue(catalog.supportsWorkflows)
        let routines = try await api.routines()
        let entries = routines.map { CodeWorkflow.Selection($0) }
        XCTAssertEqual(entries[1].after, ["test"])
        XCTAssertFalse(routines[1].canStart)
        let active = try await api.startWorkflow(entries, catalog: catalog, requestId: key)
        XCTAssertEqual(active.state, .running)
        let restored = try await api.workflow(catalog: catalog)
        XCTAssertEqual(restored?.id, active.id)
        let task = try await api.openWorkflowTask(active.steps[0])
        XCTAssertEqual(task.id, "task")
        let cancelled = try await api.cancelWorkflow(active, catalog: catalog)
        XCTAssertEqual(cancelled.state, .cancelled)
        XCTAssertEqual(cancelled.steps.map(\.state), [.running, .blocked])
        await invalid { _ = try await api.cancelWorkflow(cancelled, catalog: catalog) }
        await invalid { _ = try await self.client("forbidden").workflow(catalog: catalog) }
        await invalid {
            _ = try await self.client("forbidden").startWorkflow(entries, catalog: catalog, requestId: self.key)
        }
    }

    func testWorkflowRejectsForwardDuplicateAndChangedPrerequisites() async throws {
        let api = client("workflow", paired: true)
        let catalog = try await api.capabilities()
        let routines = try await api.routines()
        let first = CodeWorkflow.Selection(routines[0])
        let second = CodeWorkflow.Selection(routines[1])
        let duplicate = CodeWorkflow.Selection(routines[1], after: ["test", "test"])
        let unknown = CodeWorkflow.Selection(routines[1], after: ["other"])
        for invalidPlan in [[first], [first, first], [second, first], [first, duplicate], [first, unknown]] {
            XCTAssertThrowsError(try CodeWorkflow.validate(invalidPlan, routines: routines, catalog: catalog))
        }
        let legacy = try await client("legacy").capabilities()
        await invalid { _ = try await api.startWorkflow([first, second], catalog: legacy, requestId: self.key) }
        let missingRequiredGate = try await client(paired: true).routines().map { CodeWorkflow.Selection($0) }
        await invalid { _ = try await api.startWorkflow(missingRequiredGate, catalog: catalog, requestId: self.key) }
        let revoked = client("legacy", paired: true)
        await invalid { _ = try await revoked.startWorkflow([first, second], catalog: catalog, requestId: self.key) }
    }

    private func invalid(_ operation: () async throws -> Void) async {
        await assertCodeFailure(.invalidResponse, "Invalid operation accepted", operation: operation)
    }
}

private final class AutomationPeer: URLProtocol {
    override class func canInit(with _: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
    override func stopLoading() { /* The fixture replies synchronously. */ }
    override func startLoading() {
        let url = request.url!
        XCTAssertNotEqual(url.host, "forbidden.invalid")
        XCTAssertEqual(request.value(forHTTPHeaderField: "Authorization"), "Bearer synthetic")
        let data = Data(responseText(url).utf8)
        let status = request.httpMethod == "POST" && url.lastPathComponent == "routines" ? 202 : 200
        let response = HTTPURLResponse(url: url, statusCode: status, httpVersion: nil, headerFields: nil)!
        client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
        client?.urlProtocol(self, didLoad: data)
        client?.urlProtocolDidFinishLoading(self)
    }

    private func responseText(_ url: URL) -> String {
        let checks = #"{"id":"test","name":"Smoke","kind":"checks","targetId":"calendar","model":"ignored","prompt":"Run checks","revision":"a"}"#
        let schedule = #"{"id":"job","intervalMinutes":120,"remaining":4,"nextAt":"2027-01-02T10:00:00.000Z"}"#
        func items(_ scheduled: Bool) -> String {
            let second = #"{"id":"review","name":"Audit","kind":"review","targetId":"calendar","model":"allowed","prompt":"Review changes","revision":"b","schedule":\#(scheduled ? schedule : "null")}"#
            return #"{"routines":[\#(checks),\#(url.host == "duplicate.invalid" ? checks : second)]}"#
        }
        let target = url.host == "wrong.invalid" ? "other" : "calendar"
        let pushed = url.host == "unpushed.invalid" ? "null" : #""abc""#
        let github = url.host != "private.invalid"
        let task = """
        {"id":"task","version":1,"title":"Smoke","repository":"Calendar","branch":"develop","host":"Remote",
        "updatedAt":"2027-01-02T08:00:00Z","model":"ignored","state":"review","targetId":"\(target)",
        "pushed":\(pushed),"github":\(github),"commitSha":"def","routine":\(checks)}
        """
        switch (request.httpMethod, url.path) {
        case ("GET", CodeTestServer.route("capabilities")):
            if url.host == "workflow.invalid" {
                return """
                {"enabled":true,"version":1,"canCreate":true,"canReview":true,"workflows":true,"routines":true,
                 "targets":[{"id":"calendar","name":"Calendar","host":"Remote","branch":"develop"}]}
                """
            }
            let features = url.host == "legacy.invalid" ? "" : #","ci":true,"routines":true"#
            return #"{"enabled":true,"version":1,"canCreate":true,"canReview":true,"targets":[]\#(features)}"#
        case ("GET", CodeTestServer.route("routines")):
            if url.host == "workflow.invalid" {
                return items(false).replacingOccurrences(of: #""schedule":null"#,
                    with: #""requiresPassing":"test","prerequisiteMet":false"#)
            }
            let run = #"{"id":"task","state":"review","updatedAt":"2027-01-01T01:00:00Z","savedChecks":"passed"}"#
            let entries = url.host?.lowercased() == "duplicateruns.invalid" ? "\(run),\(run)" : run
            let tagged = String(checks.dropLast()) + ",\"recentRuns\":[\(entries)]}"
            return items(false).replacingOccurrences(of: checks, with: tagged)
        case (_, CodeTestServer.route("workflow")):
            let id = "51515151-aaaa-4222-bbbb-cccccccccccc"
            var cancelled = false
            if request.httpMethod == "POST" {
                let body = jsonPayload()
                if let cancel = body["cancel"] as? String {
                    XCTAssertEqual(cancel, id)
                    XCTAssertEqual(body.count, 1)
                    cancelled = true
                } else {
                    XCTAssertEqual(Set(body.keys), ["requestId", "steps"])
                    XCTAssertEqual(body["requestId"] as? String, "12345678-1234-1234-1234-123456789012")
                    let steps = body["steps"] as? [[String: Any]] ?? []
                    XCTAssertEqual(steps.count, 2)
                    for entry in steps { XCTAssertEqual(Set(entry.keys), ["id", "revision", "after"]) }
                    XCTAssertEqual(steps.last?["after"] as? [String], ["test"])
                }
            }
            return """
            {"workflow":{"id":"\(id)","state":"\(cancelled ? "cancelled" : "running")","steps":[
             {"id":"test","revision":"a","state":"running","after":[],"taskId":"task"},
             {"id":"review","revision":"b","state":"\(cancelled ? "blocked" : "waiting")","after":["test"]}]}}
            """
        case ("GET", CodeTestServer.route("sessions/task")):
            if url.host == "other.invalid" {
                return task.replacingOccurrences(of: #""id":"test""#, with: #""id":"another""#)
            }
            return task
        case ("GET", CodeTestServer.route("sessions/task/ci")):
            let sha = url.host == "wrong.invalid" ? "def" : "abc"
            return """
            {"sha":"\(sha)","state":"pending","truncated":true,"checks":[
             {"name":"Tests","status":"passed"},{"name":"Build","status":"pending"},{"name":"Lint","status":"skipped"}]}
            """
        case ("POST", CodeTestServer.route("routines")):
            let data = payload(id: "test", revision: "a")
            XCTAssertEqual(Set(data.keys), ["id","revision","requestId"])
            if url.host == "changed.invalid" {
                return task.replacingOccurrences(of: #""revision":"a""#, with: #""revision":"b""#)
            }
            return task
        case ("POST", CodeTestServer.route("schedules")):
            let data = payload(id: "review", revision: "b")
            if let cancel = data["cancel"] as? String {
                XCTAssertEqual(cancel, "job")
                XCTAssertEqual(Set(data.keys), ["id","revision","requestId","cancel"])
                return items(false)
            }
            XCTAssertEqual(data["intervalMinutes"] as? Int, 120)
            XCTAssertEqual(data["limit"] as? Int, 4)
            XCTAssertEqual(Set(data.keys), ["id","revision","requestId","intervalMinutes","limit"])
            return items(true)
        default: XCTFail("Unexpected endpoint"); return "{}"
        }
    }

    private func jsonPayload() -> [String: Any] {
        var data = request.httpBody ?? Data()
        if data.isEmpty, let stream = request.httpBodyStream {
            stream.open()
            defer { stream.close() }
            var bytes = [UInt8](repeating: 0, count: 1024)
            let length = stream.read(&bytes, maxLength: 1024)
            if length > 0 { data = Data(bytes.prefix(length)) }
        }
        return (try? JSONSerialization.jsonObject(with: data)) as? [String: Any] ?? [:]
    }

    private func payload(id: String, revision: String) -> [String: Any] {
        let body = jsonPayload()
        XCTAssertEqual(body["requestId"] as? String, "12345678-1234-1234-1234-123456789012")
        XCTAssertEqual(body["id"] as? String, id)
        XCTAssertEqual(body["revision"] as? String, revision)
        return body
    }
}
