import Foundation
import XCTest
@testable import GaiaCodeReview
@testable import GaiaSDK

final class WorkflowModelTests: XCTestCase {
    private func client(_ scenario: String = "current") -> CodeSessionsClient {
        let config = URLSessionConfiguration.ephemeral
        config.protocolClasses = [WorkflowPeer.self]
        let api = GaiaClient(endpoint: URL(string: "https://\(scenario).invalid/api/v1")!,
                             session: URLSession(configuration: config)) { _ in "synthetic" }
        return CodeSessionsClient(api: api, isPaired: true)
    }

    @MainActor
    private func preparedWorkflow() async throws -> (WorkflowModel, CodeCapabilities) {
        let api = client()
        let catalog = try await api.capabilities()
        let model = WorkflowModel()
        await model.perform(.refresh, api: api, catalog: catalog) { _ in XCTFail("Refresh opened a task") }
        XCTAssertTrue(model.ready)
        let checks = try XCTUnwrap(model.definitions.first { $0.id == "checks" })
        let review = try XCTUnwrap(model.definitions.first { $0.id == "review" })
        model.append(review)
        XCTAssertTrue(model.draft.isEmpty)
        model.append(checks)
        model.append(review)
        model.toggle(checks.id, for: review)
        XCTAssertEqual(model.draft.map(\.id), ["checks", "review"])
        XCTAssertEqual(model.draft.last?.after, ["checks"])
        return (model, catalog)
    }

    @MainActor
    func testTransientFailureKeepsSelectionsButRequiresRevalidationBeforeStart() async throws {
        let (model, catalog) = try await preparedWorkflow()
        let selected = model.draft
        await model.perform(.refresh, api: client("offline"), catalog: catalog) { _ in XCTFail() }
        XCTAssertFalse(model.ready)
        XCTAssertNotNil(model.failure)
        XCTAssertEqual(model.draft, selected)
        // The fixture rejects all writes. A start while unverified must stop in the model.
        await model.perform(.start(selected, UUID()), api: client(), catalog: catalog) { _ in XCTFail() }
        XCTAssertFalse(model.ready)
        await model.perform(.refresh, api: client(), catalog: catalog) { _ in XCTFail() }
        XCTAssertNil(model.failure)
        XCTAssertTrue(model.ready)
        XCTAssertEqual(model.draft, selected)
    }

    @MainActor
    func testRevalidationRejectsChangedOrMissingSelections() async throws {
        for scenario in ["changed", "missing"] {
            let (model, catalog) = try await preparedWorkflow()
            await model.perform(.refresh, api: client("offline"), catalog: catalog) { _ in XCTFail() }
            await model.perform(.refresh, api: client(scenario), catalog: catalog) { _ in XCTFail() }
            XCTAssertTrue(model.ready, scenario)
            XCTAssertTrue(model.draft.isEmpty, scenario)
        }
    }

    @MainActor
    func testRevocationClearsSelections() async throws {
        let (model, catalog) = try await preparedWorkflow()
        await model.perform(.refresh, api: client("denied"), catalog: catalog) { _ in XCTFail() }
        XCTAssertFalse(model.ready)
        XCTAssertTrue(model.draft.isEmpty)
        XCTAssertTrue(model.definitions.isEmpty)
        XCTAssertNil(model.plan)
    }

    @MainActor
    func testCancelledRefreshPreservesDraft() async throws {
        let (model, catalog) = try await preparedWorkflow()
        let selected = model.draft
        let api = client()
        let refresh = Task { @MainActor in
            await model.perform(.refresh, api: api, catalog: catalog) { _ in XCTFail() }
        }
        // Both tasks run on MainActor, so cancellation precedes the first suspension here.
        refresh.cancel()
        await refresh.value
        XCTAssertFalse(model.busy)
        XCTAssertEqual(model.draft, selected)
        await model.perform(.refresh, api: api, catalog: catalog) { _ in XCTFail() }
        XCTAssertTrue(model.ready)
        XCTAssertEqual(model.draft, selected)
    }

    @MainActor
    func testOpeningAnUnavailableTaskPreservesNewWorkflow() async throws {
        let (model, catalog) = try await preparedWorkflow()
        let selected = model.draft
        let step = try XCTUnwrap(model.plan?.steps.first)
        await model.perform(.open(step), api: client(), catalog: catalog) { _ in XCTFail("Opened missing task") }
        XCTAssertFalse(model.busy)
        XCTAssertEqual(model.draft, selected)
    }
}

/// Scoped to each ephemeral URLSession. No shared handler or external requests.
private final class WorkflowPeer: URLProtocol {
    override class func canInit(with _: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
    override func stopLoading() { /* The fixture replies synchronously. */ }

    override func startLoading() {
        let url = request.url!
        XCTAssertEqual(request.httpMethod, "GET")
        let (status, json) = response(for: url)
        let response = HTTPURLResponse(url: url, statusCode: status, httpVersion: nil, headerFields: nil)!
        client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
        client?.urlProtocol(self, didLoad: Data(json.utf8))
        client?.urlProtocolDidFinishLoading(self)
    }

    private func response(for url: URL) -> (Int, String) {
        let prefix = ["", "api", "v1", "code", ""].joined(separator: "/")
        guard url.path.hasPrefix(prefix) else {
            XCTFail("Unexpected route \(url.path)")
            return (404, "{}")
        }
        switch url.path.dropFirst(prefix.count) {
        case "capabilities":
            return (200, """
                {"enabled":true,"version":1,"canCreate":true,"canReview":true,"workflows":true,"routines":true,
                 "targets":[{"id":"calendar","name":"Calendar","host":"Remote","branch":"develop"}]}
                """)
        case "routines":
            let checks = """
                {"id":"checks","name":"Check","kind":"checks","targetId":"calendar",
                 "model":"ignored","prompt":"Run checks","revision":"a"}
                """
            let review = """
                {"id":"review","name":"Review","kind":"review","targetId":"calendar",
                 "model":"allowed","prompt":"Review changes","requiresPassing":"checks",
                 "revision":"\(url.host == "changed.invalid" ? "c" : "b")"}
                """
            let items = url.host == "missing.invalid" ? [checks] : [checks, review]
            return (200, #"{"routines":[\#(items.joined(separator: ","))]}"#)
        case "workflow":
            if url.host == "denied.invalid" { return (403, "{}") }
            if url.host == "offline.invalid" { return (503, "{}") }
            guard url.host == "current.invalid" else { return (200, #"{"workflow":null}"#) }
            return (200, """
                {"workflow":{"id":"51515151-aaaa-4222-bbbb-cccccccccccc","state":"complete","steps":[
                 {"id":"checks","revision":"a","state":"passed","after":[],"taskId":"task"},
                 {"id":"review","revision":"b","state":"passed","after":["checks"]}]}}
                """)
        case "sessions/task":
            return (404, "{}")
        default:
            XCTFail("Unexpected request \(url.path)")
            return (404, "{}")
        }
    }
}
