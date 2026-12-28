import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif
import XCTest
@testable import GaiaSDK

final class CodeSharedBrowserTests: XCTestCase {
    private func fixture(
        enabled: Bool = true, interactive: Bool = true
    ) throws -> (CodeWorkspaceClient, CodeCapabilities, CodeSession) {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.protocolClasses = [BrowserProtocol.self]
        let workspace = try CodeWorkspaceClient(endpoint: URL(string: "https://lab.invalid/api/v1")!,
                                                codeToken: "test-only", expiresAt: nil,
                                                session: URLSession(configuration: configuration))
        let catalog = try JSONDecoder().decode(CodeCapabilities.self, from: Data("""
        {"version":1,"enabled":true,"canCreate":true,"canReview":true,"interactive":true,
         "browserSessions":\(enabled),
         "targets":[{"id":"demo","name":"Demo","branch":"main","host":"QA","interactive":\(interactive)}]}
        """.utf8))
        let task = try JSONDecoder().decode(CodeSession.self, from: Data("""
        {"id":"demo-run","title":"Pilot","repository":"Demo","targetId":"demo","branch":"work","host":"QA",
         "model":"test","state":"running","version":2,"updatedAt":"2026-12-26T00:00:00Z"}
        """.utf8))
        return (workspace, catalog, task)
    }

    func testRequiresBothBrowserAndInteractiveTargetGrants() throws {
        for (enabled, interactive) in [(true, false), (false, true), (false, false)] {
            let (workspace, catalog, task) = try fixture(enabled: enabled, interactive: interactive)
            XCTAssertFalse(catalog.allowsBrowser(task))
            XCTAssertThrowsError(try workspace.sharedBrowser(session: task, catalog: catalog))
        }
    }

    func testSharedDisplayKeepsHostScaleAndNeverOffersUnapprovedActions() throws {
        let snapshot = try JSONDecoder().decode(CodeBrowserSession.self, from: Data("""
        {"id":"host","version":9,"targetId":"lab","kind":"computer","label":"Shared display",
         "address":"","agentAllowed":false,"width":5760,"height":2160,"controller":"human",
         "actions":["click","release","close"],"tabs":[],"events":[]}
        """.utf8))
        try snapshot.validate()
        XCTAssertEqual(snapshot.viewport.width, 5760)
        XCTAssertEqual(snapshot.viewport.height, 2160)
        XCTAssertTrue(snapshot.allows("click"))
        XCTAssertTrue(snapshot.allows("close"))
        XCTAssertFalse(snapshot.allows("release"))
        XCTAssertFalse(snapshot.allows("newTab"))
        XCTAssertFalse(snapshot.allows("text"))
        XCTAssertFalse(snapshot.allows("resize"))
    }

    func testAddressValidationAndPairedCommandContract() async throws {
        let (workspace, catalog, task) = try fixture()
        let api = try workspace.sharedBrowser(session: task, catalog: catalog)
        let targets = try await api.list().targets
        let local = try XCTUnwrap(targets.first)
        let site = try XCTUnwrap(targets.last)
        XCTAssertTrue(local.accepts("docs/index.html"))
        for invalid in ["", "/index.html", "../index.html", "https://lab.invalid", "a\\b", "%2findex.html"] {
            XCTAssertFalse(local.accepts(invalid))
        }
        XCTAssertTrue(site.accepts("https://lab.invalid:443/view?q=hello"))
        XCTAssertFalse(site.accepts("http://lab.invalid/view"))
        XCTAssertFalse(site.accepts("https://lab.invalid:8888/"))
        XCTAssertFalse(site.accepts("https://elsewhere.invalid/"))

        let opened = try await api.open(target: local, address: "index.html", viewport: .init(width: 560, height: 360))
        let read = try await api.read(opened)
        let controlled = try await api.perform(.click(x: 40, y: 80), in: read, target: local)
        let delegated = try await api.perform(.release, in: controlled, target: local)
        XCTAssertFalse(delegated.human)
        XCTAssertTrue(delegated.allows("takeover"))
        XCTAssertFalse(delegated.allows("click"))
        XCTAssertEqual(CodeBrowserActivity(delegated).controller, "agent")

        for (action, source) in [(CodeBrowserAction.click(x: 560, y: 1), controlled),
                                 (.input(.text("hello")), delegated), (.takeover, controlled),
                                 (.input(.key("unknown")), controlled), (.selectTab("missing"), controlled)] {
            do {
                _ = try await api.perform(action, in: source, target: local)
                XCTFail("Invalid action should not reach the transport.")
            } catch NetworkError.invalidResponse {}
        }
        let returned = try await api.perform(.takeover, in: delegated, target: local)
        XCTAssertTrue(returned.human)
        try await api.close(returned)
    }
}

private final class BrowserProtocol: URLProtocol {
    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
    override func stopLoading() {}

    override func startLoading() {
        do {
            let url = try XCTUnwrap(request.url)
            XCTAssertEqual(request.httpMethod, "POST")
            XCTAssertEqual(url.path, "/api/v1/code/sessions/demo-run/browser")
            XCTAssertEqual(request.value(forHTTPHeaderField: "Authorization"), "Bearer test-only")
            let input: InputStream
            if let stream = request.httpBodyStream {
                input = stream
            } else {
                input = try InputStream(data: XCTUnwrap(request.httpBody))
            }
            input.open()
            defer { input.close() }
            let body = try XCTUnwrap(try JSONSerialization.jsonObject(with: input) as? [String: Any])
            let reply = try respond(body)
            let data = try JSONSerialization.data(withJSONObject: reply)
            let response = try XCTUnwrap(HTTPURLResponse(url: url, statusCode: 200,
                                                         httpVersion: nil, headerFields: nil))
            client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
            client?.urlProtocol(self, didLoad: data)
            client?.urlProtocolDidFinishLoading(self)
        } catch {
            client?.urlProtocol(self, didFailWithError: error)
        }
    }

    private func respond(_ body: [String: Any]) throws -> [String: Any] {
        let op = try XCTUnwrap(body["op"] as? String)
        if op == "list" {
            XCTAssertEqual(body.count, 1)
            return ["targets": [
                ["id": "local", "kind": "workspace", "label": "Files"],
                ["id": "private", "kind": "private", "label": "Lab", "origins": ["https://lab.invalid"]]
            ]]
        }
        if op == "open" {
            XCTAssertEqual(body["targetId"] as? String, "local")
            XCTAssertEqual(body["address"] as? String, "index.html")
            XCTAssertEqual(body["width"] as? Int, 560)
            XCTAssertEqual(body["height"] as? Int, 360)
        } else {
            XCTAssertEqual(body["id"] as? String, "display")
            if op == "close" {
                XCTAssertEqual(body["version"] as? Int, 3)
                return ["closed": true]
            }
            if op != "read" {
                XCTAssertEqual(body["version"] as? Int, op == "takeover" ? 2 : 1)
            }
            if op == "click" {
                XCTAssertEqual(body["x"] as? Int, 40)
                XCTAssertEqual(body["y"] as? Int, 80)
            } else {
                XCTAssertTrue(["read", "release", "takeover"].contains(op))
            }
        }
        return [
            "id": "display", "version": op == "takeover" ? 3 : op == "release" ? 2 : 1,
            "targetId": "local", "kind": "workspace", "label": "Files", "address": "index.html",
            "controller": op == "release" ? "agent" : "human", "width": 560, "height": 360,
            "agentAllowed": true, "tabs": [], "events": [], "actions": ["click", "release", "takeover", "close"]
        ]
    }
}
