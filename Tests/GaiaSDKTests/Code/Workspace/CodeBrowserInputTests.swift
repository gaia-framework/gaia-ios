import Foundation
import XCTest
@testable import GaiaSDK

#if canImport(FoundationNetworking)
    import FoundationNetworking
#endif

final class CodeBrowserInputTests: XCTestCase {
    private func lease(
        state: String? = "running", width: Int? = 390, height: Int? = 844,
        features: [String] = ["browser", "browserInput", "browserViewport"],
        input: Bool? = true, runtime: String = "browser"
    ) throws -> CodeShell {
        var payload: [String: Any] = [
            "id": "lease", "sequence": 9, "revision": "tree", "output": "", "dap": true,
            "adapters": [["id": "browser", "label": "Browser", "modes": ["run"],
                          "extensions": [".html", ".js", ".tsx"], "features": features]]
        ]
        if let state {
            var debug: [String: Any] = [
                "state": state, "runtime": runtime, "path": "index.html",
                "output": "", "breakpoints": [], "frames": [], "variables": []
            ]
            debug["viewportWidth"] = width
            debug["viewportHeight"] = height
            debug["browserInput"] = input
            payload["debug"] = debug
        }
        return try JSONDecoder().decode(CodeShell.self, from: JSONSerialization.data(withJSONObject: payload))
    }

    private func body(_ action: CodeDebugger.Action, _ shell: CodeShell) throws -> [String: Any] {
        let data = try JSONEncoder().encode(DebugRequest(action, shell: shell))
        return try XCTUnwrap(JSONSerialization.jsonObject(with: data) as? [String: Any])
    }

    func testStartUsesLeaseAdapterAndNeverReplacesActiveDebugger() throws {
        let ready = try lease(state: nil)
        XCTAssertTrue(ready.supportsBrowserViewport)
        XCTAssertFalse(ready.supportsBrowserInput)
        let action = CodeDebugger.Action.startBrowser(path: "app/index.html", viewport: .init(width: 390, height: 844))
        let request = try body(action, ready)
        XCTAssertEqual(request as NSDictionary, [
            "op": "debug", "action": "start", "runtime": "browser", "id": "lease", "sequence": 9,
            "mode": "run", "lines": [Int](), "path": "app/index.html", "width": 390, "height": 844
        ] as NSDictionary)
        for state in ["starting", "paused", "running"] {
            XCTAssertThrowsError(try body(action, lease(state: state)))
        }
        for path in ["../index.html", CodeTestServer.absolutePath("site.html"), ".git/x.js", "app.py"] {
            XCTAssertThrowsError(try body(.startBrowser(path: path), ready))
        }
        let classic = try lease(state: nil, features: ["browser"])
        XCTAssertFalse(classic.supportsBrowserViewport)
        XCTAssertThrowsError(try body(action, classic))
        let legacy = try body(.startBrowser(path: "App.tsx"), classic)
        XCTAssertNil(legacy["width"])
        XCTAssertNil(legacy["height"])
    }

    func testViewportClampsAndScalesOnlyOutboundDimensions() throws {
        let extreme = CodeBrowserViewport(width: .min, height: .max)
        XCTAssertEqual(extreme.width, 160)
        XCTAssertEqual(extreme.height, 4096)
        let large = CodeBrowserViewport(width: 4096, height: 4096)
        XCTAssertEqual(large.width, 2896)
        XCTAssertEqual(large.height, 2896)
        let wide = CodeBrowserViewport(width: 4096, height: 3072)
        XCTAssertEqual(wide.width, 3344)
        XCTAssertEqual(wide.height, 2508)
        let tablet = try lease(width: 1366, height: 1024)
        XCTAssertTrue(CodeDebugger.Action.click(x: 1365, y: 1023).allowed(in: tablet))
        let phone = try lease()
        XCTAssertTrue(CodeDebugger.Action.click(x: 389, y: 843).allowed(in: phone))
        XCTAssertFalse(CodeDebugger.Action.click(x: 390, y: 0).allowed(in: phone))
        XCTAssertFalse(CodeDebugger.Action.click(x: 0, y: 844).allowed(in: phone))

        for shell in try [lease(width: nil), lease(height: nil), lease(width: 159),
                          lease(height: 4097), lease(width: 4096, height: 4096)] {
            XCTAssertNil(shell.debug?.viewport)
            XCTAssertThrowsError(try body(.click(x: 0, y: 0), shell))
            XCTAssertThrowsError(try body(.browserInput(.scroll(x: 0, y: 0, deltaX: 1, deltaY: 0)), shell))
            XCTAssertThrowsError(try body(.browserInput(.resize(.legacy)), shell))
        }
    }

    func testLegacyFallbackAndEnhancedInputGates() throws {
        let old = try lease(width: nil, height: nil, features: ["browser"], input: nil)
        XCTAssertNil(old.idleTimeoutSeconds)
        XCTAssertEqual(old.debug?.viewport, .legacy)
        XCTAssertTrue(CodeDebugger.Action.capture.allowed(in: old))
        XCTAssertTrue(CodeDebugger.Action.click(x: 1279, y: 719).allowed(in: old))
        XCTAssertFalse(CodeDebugger.Action.click(x: 1280, y: 0).allowed(in: old))
        for shell in try [old, lease(input: false), lease(input: nil), lease(features: ["browser"]),
                          lease(runtime: "node"), lease(state: "starting"), lease(state: "paused"),
                          lease(state: "ended"), lease(state: "error")] {
            XCTAssertThrowsError(try body(.browserInput(.reload), shell))
        }
        for shell in try [lease(width: nil, height: nil), lease(features: ["browser", "browserInput"])] {
            XCTAssertTrue(shell.supportsBrowserInput)
            XCTAssertThrowsError(try body(.browserInput(.resize(.legacy)), shell))
        }
    }

    func testInputEncodesOnlyFieldsForSelectedOperation() throws {
        let shell = try lease()
        let cases: [(CodeBrowserInput, [String: Any])] = [
            (.text("café"), ["operation": "text", "text": "café"]),
            (.key("Shift+Tab"), ["operation": "key", "key": "Shift+Tab"]),
            (.scroll(x: 389, y: 843, deltaX: -1200, deltaY: 1200),
             ["operation": "scroll", "x": 389, "y": 843, "deltaX": -1200, "deltaY": 1200]),
            (.back, ["operation": "back"]), (.forward, ["operation": "forward"]), (.reload, ["operation": "reload"]),
            (.resize(.init(width: 844, height: 390)), ["operation": "resize", "width": 844, "height": 390])
        ]
        for (input, fields) in cases {
            let expected: [String: Any] = ["op": "debug", "id": "lease", "sequence": 9, "action": "browserInput"]
            let request = try body(.browserInput(input), shell)
            XCTAssertEqual(request as NSDictionary, expected.merging(fields) { _, value in value } as NSDictionary)
        }
        for invalid: CodeBrowserInput in [
            .key("Ctrl+X"), .key("a"), .key("ArrowLeft "), .scroll(x: 390, y: 20, deltaX: 2, deltaY: 0),
            .scroll(x: 0, y: 0, deltaX: 0, deltaY: 0), .scroll(x: 0, y: 0, deltaX: -1201, deltaY: 0),
            .scroll(x: 0, y: 0, deltaX: 1, deltaY: 1201)
        ] {
            XCTAssertThrowsError(try body(.browserInput(invalid), shell))
        }
    }

    func testTextChunksPreserveGraphemesAndRejectControlsBeforeSending() throws {
        let shell = try lease()
        let first = String(repeating: "a", count: 1023)
        let cluster = "👩🏽‍💻"
        let text = first + cluster + String(repeating: "e\u{301}", count: 800) + "🇯🇵"
        let parts = try XCTUnwrap(CodeBrowserInput.textChunks(text))
        XCTAssertEqual(parts.first, first)
        XCTAssertTrue(parts[1].hasPrefix(cluster))
        XCTAssertTrue(parts.joined().utf8.elementsEqual(text.utf8))
        for part in parts {
            XCTAssertLessThanOrEqual(part.utf16.count, 1024)
            XCTAssertTrue(CodeDebugger.Action.browserInput(.text(part)).allowed(in: shell))
        }
        let limit = String(repeating: "🦊", count: 512)
        XCTAssertEqual(CodeBrowserInput.textChunks(limit), [limit])
        XCTAssertThrowsError(try body(.browserInput(.text(limit + "a")), shell))
        for invalid in ["", "abc\u{0}", "x\n", "x\t", "x\u{7f}", text + "\u{2028}",
                        "e" + String(repeating: "\u{301}", count: 1024)] {
            XCTAssertNil(CodeBrowserInput.textChunks(invalid))
            XCTAssertThrowsError(try body(.browserInput(.text(invalid)), shell))
        }
    }

    func testOpenPreservesSharedLeaseAndLostInputIsNotRetried() async throws {
        let config = URLSessionConfiguration.ephemeral
        config.protocolClasses = [BrowserShellProtocol.self]
        let client = try CodeWorkspaceClient(
            endpoint: CodeTestServer.endpoint("browser"), codeToken: "synthetic",
            expiresAt: nil, session: URLSession(configuration: config))
        let caps = try JSONDecoder().decode(CodeCapabilities.self, from: Data("""
        {"enabled":true,"version":1,"canCreate":true,"canReview":true,"interactive":true,
         "targets":[{"id":"repo","name":"Demo","host":"QA","branch":"main","shell":true}]}
        """.utf8))
        for mode in ["terminal", "dedicated", "shared"] {
            let task = try JSONDecoder().decode(CodeSession.self, from: Data("""
            {"id":"\(mode)","title":"Demo","state":"review","repository":"Demo","branch":"main","host":"QA",
             "targetId":"repo","version":5,"model":"example","updatedAt":"2026-01-01T00:00:00Z",
             "review":{"revision":"tree","diff":"","checks":[],"truncated":false}}
            """.utf8))
            let opened: CodeShell
            if mode == "terminal" {
                opened = try await client.openShell(in: task, capabilities: caps)
            } else {
                opened = try await client.openShell(in: task, capabilities: caps, debugOnly: true)
            }
            XCTAssertEqual(opened.debugOnly, mode == "dedicated")
            XCTAssertEqual(opened.idleTimeoutSeconds, 1800)
        }
        let before = BrowserShellProtocol.inputCount
        do {
            _ = try await client.debug(.browserInput(.text("demo")), in: lease(), sessionID: "lost")
            XCTFail("A timeout cannot confirm an input")
        } catch let error as URLError {
            XCTAssertEqual(error.code, .timedOut)
        }
        XCTAssertEqual(BrowserShellProtocol.inputCount, before + 1)
    }
}

private final class BrowserShellProtocol: URLProtocol {
    private static let lock = NSLock()
    private static var attempts = 0
    static var inputCount: Int { lock.withLock { attempts } }

    override class func canInit(with _: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
    override func stopLoading() { /* The fixture replies synchronously. */ }
    override func startLoading() {
        let url = request.url!
        XCTAssertEqual(request.httpMethod, "POST")
        XCTAssertEqual(url.lastPathComponent, "shell")
        let mode = url.deletingLastPathComponent().lastPathComponent
        if mode == "lost" {
            Self.lock.withLock { Self.attempts += 1 }
            client?.urlProtocol(self, didFailWithError: URLError(.timedOut))
            return
        }
        var data = request.httpBody ?? Data()
        if data.isEmpty, let stream = request.httpBodyStream {
            stream.open()
            defer { stream.close() }
            var bytes = [UInt8](repeating: 0, count: 512)
            while true {
                let count = stream.read(&bytes, maxLength: bytes.count)
                if count <= 0 { break }
                data.append(contentsOf: bytes.prefix(count))
            }
        }
        let body = try? JSONSerialization.jsonObject(with: data) as? [String: Any]
        var expected: [String: Any] = ["op": "open", "version": 5]
        if mode != "terminal" { expected["debugOnly"] = true }
        XCTAssertEqual(body as NSDictionary?, expected as NSDictionary)
        let result = """
        {"id":"lease","revision":"tree","sequence":9,"output":"","dap":true,
         "idleTimeoutSeconds":1800,"debugOnly":\(mode == "dedicated")}
        """
        client?.urlProtocol(self, didReceive: HTTPURLResponse(url: url, statusCode: 200, httpVersion: nil, headerFields: nil)!,
                            cacheStoragePolicy: .notAllowed)
        client?.urlProtocol(self, didLoad: Data(result.utf8))
        client?.urlProtocolDidFinishLoading(self)
    }
}
