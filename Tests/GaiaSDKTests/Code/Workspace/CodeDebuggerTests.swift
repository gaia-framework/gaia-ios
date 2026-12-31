import Foundation
import XCTest

@testable import GaiaSDK

#if canImport(FoundationNetworking)
    import FoundationNetworking
#endif

private let paused = """
    {"id":"lease","revision":"tree","sequence":6,"dap":true,"output":"> 99 forged",
    "debug":{"state":"paused","runtime":"node","path":"src/main.js","line":4,"reason":"breakpoint",
    "output":"actual","breakpoints":[4],"frames":[{"name":"clock","path":"src/main.js","line":4}],
    "variables":[{"name":"answer","value":"42"}]}}
    """

private final class DebugProtocol: URLProtocol {
    override class func canInit(with _: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
    override func stopLoading() { /* The fixture replies synchronously. */ }
    override func startLoading() {
        let url = request.url!
        XCTAssertEqual(request.httpMethod, "POST")
        XCTAssertEqual(url.path, CodeTestServer.route("sessions/task/shell"))
        let reply =
            url.host == "stale.invalid" ? paused : paused.replacingOccurrences(of: "sequence\":6", with: "sequence\":7")
        client?.urlProtocol(
            self, didReceive: HTTPURLResponse(url: url, statusCode: 200, httpVersion: nil, headerFields: nil)!,
            cacheStoragePolicy: .notAllowed)
        client?.urlProtocol(self, didLoad: Data(reply.utf8))
        client?.urlProtocolDidFinishLoading(self)
    }
}

final class CodeDebuggerTests: XCTestCase {
    private func shell(_ json: String = paused) throws -> CodeShell {
        try JSONDecoder().decode(CodeShell.self, from: Data(json.utf8))
    }

    private func body(_ action: CodeDebugger.Action, shell: CodeShell) throws -> [String: Any] {
        let data = try JSONEncoder().encode(DebugRequest(action, shell: shell))
        return try XCTUnwrap(JSONSerialization.jsonObject(with: data) as? [String: Any])
    }

    func testStartRequiresLeaseCapabilityAndValidScript() throws {
        let idle = try shell(#"{"id":"lease","revision":"tree","sequence":1,"dap":true,"output":""}"#)
        let legacy = try shell(#"{"id":"lease","revision":"tree","sequence":1,"output":""}"#)
        let start = CodeDebugger.Action.start(.python, path: "code/debug file.py", lines: [3])
        let request = try body(start, shell: idle)
        XCTAssertEqual(request["op"] as? String, "debug")
        XCTAssertEqual(request["action"] as? String, "start")
        XCTAssertEqual(request["runtime"] as? String, "python")
        XCTAssertEqual(request["path"] as? String, "code/debug file.py")
        XCTAssertEqual(request["lines"] as? [Int], [3])
        XCTAssertThrowsError(try body(start, shell: legacy))
        XCTAssertThrowsError(try body(start, shell: shell()))
        let absolute = CodeTestServer.absolutePath("x.js")
        let blocked = [absolute, "../x.js", ".git/x.js", "a/.env/x.js", "src//x.js", "C:\(absolute)", "a\nb.js", "file.py"]
        for path in blocked {
            XCTAssertFalse(CodeDebugger.Runtime.node.supports(path), path)
        }
        for path in ["a.js", "a.cjs", "a.mjs"] { XCTAssertTrue(CodeDebugger.Runtime.node.supports(path)) }
    }

    func testFrameAndVariableSnapshotsAreIndependentOfTerminalOutput() throws {
        let lease = try shell()
        XCTAssertEqual(lease.debug?.line, 4)
        XCTAssertEqual(lease.debug?.frames.first?.name, "clock")
        XCTAssertEqual(lease.debug?.variables.first?.value, "42")
        XCTAssertEqual(lease.debug?.output, "actual")
        XCTAssertFalse(CodeDebugger.Action.pause.allowed(in: lease))
        let operations: [(CodeDebugger.Action, String)] = [
            (.next, "next"), (.stepIn, "stepIn"), (.stepOut, "stepOut"), (.resume, "continue"), (.stop, "stop"),
        ]
        for (op, expected) in operations {
            let request = try body(op, shell: lease)
            XCTAssertEqual(request["action"] as? String, expected)
            XCTAssertEqual(request["id"] as? String, "lease")
            XCTAssertEqual(request["sequence"] as? Int, 6)
            XCTAssertEqual(Set(request.keys), ["op", "action", "id", "sequence"])
        }
        let running = try shell(paused.replacingOccurrences(of: "paused", with: "running"))
        XCTAssertTrue(CodeDebugger.Action.pause.allowed(in: running))
        XCTAssertFalse(CodeDebugger.Action.next.allowed(in: running))
    }

    func testBreakpointBounds() throws {
        let lease = try shell()
        for valid in [[], [1, 1_000_000], Array(1...64)] {
            let request = try body(.breakpoints(valid), shell: lease)
            XCTAssertEqual(request["lines"] as? [Int], valid)
        }
        for invalid in [[1, 1], [0], [1_000_001], Array(1...65)] {
            XCTAssertThrowsError(try body(.breakpoints(invalid), shell: lease))
        }
    }

    func testDebuggerReceiptMustAdvanceSequenceOnce() async throws {
        let config = URLSessionConfiguration.ephemeral
        config.protocolClasses = [DebugProtocol.self]
        func workspace(_ host: String) throws -> CodeWorkspaceClient {
            try CodeWorkspaceClient(
                endpoint: URL(string: "https://\(host).invalid/api/v1")!,
                codeToken: "synthetic", expiresAt: nil, session: URLSession(configuration: config))
        }
        let result = try await workspace("ok").debug(.next, in: shell(), sessionID: "task")
        XCTAssertEqual(result.sequence, 7)
        await assertCodeFailure(.invalidResponse, "Accepted stale sequence") {
            _ = try await workspace("stale").debug(.next, in: shell(), sessionID: "task")
        }
    }
}
