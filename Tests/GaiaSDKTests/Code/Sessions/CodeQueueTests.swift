import Foundation
import XCTest
@testable import GaiaSDK

#if canImport(FoundationNetworking)
    import FoundationNetworking
#endif

final class CodeQueueTests: XCTestCase {
    private let key = UUID(uuidString: "12345678-1234-1234-1234-123456789012")!

    private func client(_ route: String, paired: Bool = true) -> CodeSessionsClient {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.protocolClasses = [QueueProtocol.self]
        let api = GaiaClient(endpoint: URL(string: "https://\(route).invalid/api/v1")!,
                             session: URLSession(configuration: configuration)) { _ in "fixture" }
        return CodeSessionsClient(api: api, isPaired: paired)
    }

    private func catalog(create: Bool = true, turnModels: Bool = true, target: String = "calendar") throws -> CodeCapabilities {
        try JSONDecoder().decode(CodeCapabilities.self, from: Data("""
            {"enabled":true,"version":1,"canCreate":\(create),"canReview":true,"interactive":false,
             "turnModels":\(turnModels),"models":["default","alternate"],
             "targets":[{"id":"\(target)","name":"Calendar","branch":"main","host":"QA","interactive":false}]}
            """.utf8))
    }

    private func running(_ changes: [String: Any] = [:]) throws -> CodeSession {
        try JSONDecoder().decode(CodeSession.self, from: QueueProtocol.session(changes))
    }

    func testRequiresCreationAccessAndASingleVacantRunningAttempt() throws {
        let access = try catalog()
        let current = try running()
        XCTAssertTrue(access.allowsQueue(current))
        XCTAssertFalse(try catalog(create: false).allowsQueue(current))
        XCTAssertFalse(try catalog(target: "other").allowsQueue(current))
        for state in ["review", "queued", "stopping", "failed", "stopped", "blocked", "future"] {
            XCTAssertFalse(try running(["state": state]).canQueue)
        }
        for attempt: Any in [NSNull(), "", "  "] {
            XCTAssertFalse(try running(["attempt": attempt]).canQueue)
        }
        XCTAssertFalse(try running(["version": 0]).canQueue)
        XCTAssertFalse(try running(["queuedPrompt": "Next"]).canQueue)
    }

    func testInvalidQueueInputsNeverReachTransport() async throws {
        let api = client("unexpected")
        let current = try running()
        let access = try catalog()
        let invalid: [(CodeSession, String, String?, CodeCapabilities)] = [
            (current, " \n", nil, access),
            (current, String(repeating: "🍎", count: 2000) + "a", nil, access),
            (current, "Check", "unknown", access),
            (current, "Check", "alternate", try catalog(turnModels: false)),
            (current, "Check", nil, try catalog(create: false)),
            (try running(["queuedPrompt": "Occupied"]), "Check", nil, access),
            (try running(["attempt": NSNull()]), "Check", nil, access),
        ]
        for (session, prompt, model, capabilities) in invalid {
            do {
                _ = try await api.queue(session, prompt: prompt, model: model, capabilities: capabilities, requestId: key)
                XCTFail("Accepted an invalid queued request")
            } catch NetworkError.invalidResponse {}
        }
    }

    func testDefaultAndModelOverrideUseSameAttemptAndStableBodyOnRetry() async throws {
        for paired in [true, false] {
            let model = paired ? "alternate" : nil
            let api = client(paired ? "override" : "standard", paired: paired)
            let original = try running()
            for _ in 0..<2 {
                let queued = try await api.queue(original, prompt: "  Verify dates\n", model: model,
                                                 capabilities: catalog(), requestId: key)
                XCTAssertTrue(queued.supersedes(original))
                XCTAssertEqual(queued.attempt, original.attempt)
                XCTAssertEqual(queued.queuedPrompt, "Verify dates")
                XCTAssertEqual(queued.queuedModel, model ?? original.model)
                XCTAssertFalse(queued.canQueue)
            }
        }
    }

    func testRetryMayReturnTheCurrentTaskAfterQueueWasConsumed() async throws {
        let current = try await client("consumed").queue(running(), prompt: "Verify dates",
                                                         capabilities: catalog(), requestId: key)
        XCTAssertEqual(current.attempt, "later-attempt")
        XCTAssertNil(current.queuedPrompt)
        XCTAssertTrue(current.canQueue)
    }

    func testRejectsStaleOrUnrelatedQueueReceiptsAndPropagatesConflict() async throws {
        for route in ["stale", "wrong-target", "wrong-task", "wrong-prompt", "wrong-model"] {
            do {
                _ = try await client(route).queue(running(), prompt: "Verify dates", capabilities: catalog(), requestId: key)
                XCTFail("Accepted unrelated receipt for \(route)")
            } catch NetworkError.invalidResponse {}
        }
        do {
            _ = try await client("conflict").queue(running(), prompt: "Verify dates", capabilities: catalog(), requestId: key)
            XCTFail("Lost a queue conflict")
        } catch NetworkError.httpError(409, _) {}
    }

    func testStopReceiptMustMatchTheConfirmedRun() throws {
        let original = try running()
        let receipt: [String: Any] = ["state": "stopped", "version": 8]
        XCTAssertTrue(try running(receipt).acknowledgesStop(of: original))
        for change: [String: Any] in [
            ["version": 7], ["version": 6], ["state": "running"], ["state": "review"],
            ["id": "other"], ["targetId": "other"], ["attempt": "Attempt-B"], ["attempt": NSNull()]
        ] {
            let changed = try running(receipt.merging(change) { _, new in new })
            XCTAssertFalse(changed.acknowledgesStop(of: original))
        }
        let legacy = try running(["attempt": NSNull()])
        XCTAssertTrue(try running(["attempt": NSNull(), "version": 8, "state": "stopping"])
            .acknowledgesStop(of: legacy))
    }

    func testStopBindsTheRunningAttemptWithoutRequiringItOnOlderHosts() async throws {
        for legacy in [false, true] {
            let item = try running(legacy ? ["attempt": NSNull()] : [:])
            let stopped = try await client(legacy ? "legacy" : "stop").stop(item, requestId: key)
            XCTAssertEqual(stopped.state, "stopping")
        }
    }
}

private final class QueueProtocol: URLProtocol {
    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
    override func stopLoading() {}

    static func session(_ changes: [String: Any]) throws -> Data {
        let fields: [String: Any] = [
            "id": "task-7", "version": 7, "targetId": "calendar", "title": "Review",
            "state": "running", "branch": "main", "repository": "Calendar", "host": "QA",
            "model": "default", "updatedAt": "2026-01-01T00:00:00Z", "attempt": "Attempt-A"
        ]
        return try JSONSerialization.data(withJSONObject: fields.merging(changes) { _, new in new })
    }

    override func startLoading() {
        do {
            let url = try XCTUnwrap(request.url)
            let route = url.host?.components(separatedBy: ".").first
            let stop = route == "stop" || route == "legacy"
            XCTAssertNotEqual(route, "unexpected")
            XCTAssertEqual(url.path, "/api/v1/code/sessions/task-7/" + (stop ? "stop" : "queue"))
            XCTAssertEqual(request.httpMethod, "POST")
            var expected: [String: Any] = ["requestId": "12345678-1234-1234-1234-123456789012", "version": 7]
            if route != "legacy" { expected["attempt"] = "Attempt-A" }
            if !stop { expected["prompt"] = "Verify dates" }
            if route == "override" { expected["model"] = "alternate" }
            var body = request.httpBody ?? Data()
            if body.isEmpty, let stream = request.httpBodyStream {
                stream.open()
                defer { stream.close() }
                var bytes = [UInt8](repeating: 0, count: 1024)
                while true {
                    let length = stream.read(&bytes, maxLength: bytes.count)
                    guard length > 0 else { break }
                    body.append(contentsOf: bytes.prefix(length))
                }
            }
            XCTAssertEqual(body, try JSONSerialization.data(withJSONObject: expected, options: .sortedKeys))
            var fields: [String: Any] = ["version": 8]
            if stop {
                fields["state"] = "stopping"
            } else if route == "consumed" {
                fields["attempt"] = "later-attempt"
            } else {
                fields["queuedPrompt"] = "Verify dates"
                fields["queuedModel"] = route == "override" ? "alternate" : "default"
            }
            switch route {
            case "stale": fields["version"] = 7
            case "wrong-target": fields["targetId"] = "other"
            case "wrong-task": fields["id"] = "other"
            case "wrong-prompt": fields["queuedPrompt"] = "Unexpected"
            case "wrong-model": fields["queuedModel"] = "alternate"
            default: break
            }
            let response = try XCTUnwrap(HTTPURLResponse(url: url, statusCode: route == "conflict" ? 409 : 200,
                                                         httpVersion: nil, headerFields: nil))
            client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
            client?.urlProtocol(self, didLoad: try Self.session(fields))
            client?.urlProtocolDidFinishLoading(self)
        } catch {
            client?.urlProtocol(self, didFailWithError: error)
        }
    }
}
