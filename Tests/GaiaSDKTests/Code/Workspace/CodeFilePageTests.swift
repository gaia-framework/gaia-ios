import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif
import XCTest
@testable import GaiaSDK

final class CodeFilePageTests: XCTestCase {
    private func peer(_ name: String = "pages") -> GaiaClient {
        let config = URLSessionConfiguration.ephemeral
        config.protocolClasses = [TreeProtocol.self]
        return GaiaClient(endpoint: URL(string: "https://\(name).invalid/api/v1")!,
                          session: URLSession(configuration: config)) { _ in "synthetic" }
    }

    private func load(_ host: String = "pages", _ direction: CodeFilePage.Direction = .first,
                      from previous: CodeFilePage? = nil, query: String = "", id: String = "task") async throws -> CodeFilePage {
        try await CodeFilePage.load(api: peer(host), id: id, query: query, moving: direction, from: previous)
    }

    func testForwardBackAndFirstPageOmitEmptyParameters() async throws {
        let first = try await load()
        XCTAssertEqual(first.number, 1)
        XCTAssertFalse(first.hasPrevious)
        XCTAssertTrue(first.hasNext)
        XCTAssertEqual(first.nodes.first?.name, "src")
        XCTAssertEqual(first.commonDirectory?.path, "src")
        let second = try await load("pages", .next, from: first)
        XCTAssertEqual(second.paths, ["src/page2.swift"])
        XCTAssertTrue(second.hasPrevious)
        let third = try await load("pages", .next, from: second)
        XCTAssertFalse(third.hasNext)
        let previous = try await load("pages", .previous, from: third)
        XCTAssertEqual(previous.paths, second.paths)
        let back = try await load("pages", .previous, from: previous)
        XCTAssertEqual(back.paths, first.paths)
    }

    func testServerSearchPreservesPlusUnicodeAndReservedCharacters() async throws {
        let first = try await load("search", query: TreeProtocol.query)
        let second = try await load("search", .next, from: first, query: TreeProtocol.query)
        XCTAssertEqual(second.paths, ["tests/\(TreeProtocol.query).swift"])
        XCTAssertTrue(second.nodes.isEmpty)
        let allowed = try await load("unicode", query: String(repeating: "😀", count: 256))
        XCTAssertTrue(allowed.paths.isEmpty)
        await assertCodeFailure(.invalidURL, "Expected length limit") {
            _ = try await load("blocked", query: String(repeating: "😀", count: 257))
        }
    }

    func testNoCursorReuseAcrossSessionsQueriesOrCycles() async throws {
        let first = try await load()
        for (host, id, query) in [("blocked","new",""), ("blocked","task","x"), ("cycle","task","")] {
            await assertCodeFailure(.invalidResponse, "Expected cursor rejection") {
                _ = try await load(host, .next, from: first, query: query, id: id)
            }
        }
        for host in ["duplicate", "empty", "oversize", "longcursor"] {
            await assertCodeFailure(.invalidResponse, "Expected page rejection") {
                _ = try await load(host)
            }
        }
        await assertCodeFailure(.http(409), "Stale window should be invalidated") {
            _ = try await load("changed", .next, from: first)
        }
    }

    func testCanonicalSiblingsSurviveTreeSearchAndExactRead() async throws {
        let workspace = try pathWorkspace()
        let expected = ExactPathProtocol.names.map { Data($0.utf8) }
        let all = try await workspace.files(id: "task")
        let page = try await workspace.filesPage(id: "task")
        let search = try await workspace.filesPage(id: "task", query: ".txt")
        XCTAssertEqual(all.map { Data($0.utf8) }, expected)
        XCTAssertEqual(page.paths.map { Data($0.utf8) }, expected)
        XCTAssertEqual(search.paths.map { Data($0.utf8) }, expected)
        XCTAssertNil(page.commonDirectory)
        XCTAssertEqual(page.nodes.count, 2)
        let leaves = page.nodes.flatMap { $0.children ?? [] }
        XCTAssertEqual(Set(leaves.map { Data($0.path.utf8) }), Set(expected))
        for path in all {
            let file = try await workspace.file(id: "task", path: path)
            XCTAssertTrue(file.path.utf8.elementsEqual(path.utf8))
        }
    }

    func testWorkspaceRejectsDuplicateBytesAndWrongUnicodeResponse() async throws {
        let workspace = try pathWorkspace()
        await assertCodeFailure(.invalidResponse, "Accepted a repeated path") {
            _ = try await workspace.files(id: "duplicate")
        }
        let requested = ExactPathProtocol.names[0]
        XCTAssertEqual(requested, ExactPathProtocol.names[1])
        XCTAssertFalse(requested.utf8.elementsEqual(ExactPathProtocol.names[1].utf8))
        await assertCodeFailure(.invalidResponse, "Accepted the wrong file with a canonically equivalent name") {
            _ = try await workspace.file(id: "mismatch", path: requested)
        }
    }

    private func pathWorkspace() throws -> CodeWorkspaceClient {
        let config = URLSessionConfiguration.ephemeral
        config.protocolClasses = [ExactPathProtocol.self]
        return try CodeWorkspaceClient(endpoint: CodeTestServer.endpoint("paths"),
                                       codeToken: "synthetic", expiresAt: nil,
                                       session: URLSession(configuration: config))
    }

    func testLargeRenameReviewPreservesOriginalIdentifiersAndPreviousPathSearch() throws {
        let files = (0..<3000).map { ["path": "src/v\($0)", "previous":"old/name\($0)", "status":"renamed"] }
        let patch = files.reversed().map { "diff --git a/\($0["previous"]!) b/\($0["path"]!)\n" }.joined()
        let data = try JSONSerialization.data(withJSONObject: [
            "revision":"example", "diff": patch, "truncated":false, "checks": [], "files":files
        ])
        let parsed = CodePatch(try JSONDecoder().decode(CodeSession.Review.self, from: data))
        XCTAssertEqual(parsed.files.count, files.count)
        XCTAssertTrue(parsed.files.allSatisfy(\.verifiedPath))
        XCTAssertEqual(parsed.matching("OLD/NAME2999").first?.id, 0)
        XCTAssertEqual(parsed.matching("SRC/v2989").first?.id, 10)
        XCTAssertEqual(parsed.matching("").count, files.count)
    }

    func testLegacySnapshotRemainsWindowedAndFiltersAcrossAllPaths() async throws {
        let first = try await load("legacy")
        XCTAssertEqual(first.paths.count, 250)
        XCTAssertEqual(first.commonDirectory?.children?.count, 250)
        let second = try await load("blocked", .next, from: first)
        XCTAssertEqual(second.paths.first, "src/f250.swift")
        let previous = try await load("blocked", .previous, from: second)
        XCTAssertEqual(previous.paths, first.paths)
        let end = try await load("legacy", query: "F49999.")
        XCTAssertEqual(end.paths, ["src/f49999.swift"])
        XCTAssertFalse(end.hasNext)
    }
}

private final class TreeProtocol: URLProtocol {
    static let query = "C++ & 你好#?"
    static let token = "a+b/c=&% d"
    override class func canInit(with _: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
    override func stopLoading() { /* The fixture replies synchronously. */ }
    override func startLoading() {
        let url = request.url!
        XCTAssertEqual(url.path, CodeTestServer.route("sessions/task/tree"))
        XCTAssertEqual(request.value(forHTTPHeaderField: "Authorization"), "Bearer synthetic")
        XCTAssertEqual(request.httpMethod, "GET")
        let components = URLComponents(url: url, resolvingAgainstBaseURL: false)!
        XCTAssertFalse(components.percentEncodedQuery?.contains("+") ?? true)
        let params = components.queryItems ?? []
        func value(_ name: String) -> String? { params.first { $0.name == name }?.value }
        XCTAssertEqual(value("limit"), "250")
        XCTAssertFalse(params.contains { $0.value?.isEmpty != false })
        let cursor = value("cursor")
        let host = url.host!
        var files = [String]()
        var next: String?
        switch host {
        case "pages.invalid":
            XCTAssertNil(value("q"))
            switch cursor {
            case nil: files = ["src/page1.swift"]; next = Self.token
            case Self.token: files = ["src/page2.swift"]; next = "second"
            case "second": files = ["src/page3.swift"]
            default: XCTFail("Unexpected cursor")
            }
        case "search.invalid":
            XCTAssertEqual(value("q"), Self.query)
            if cursor == nil { files = [Self.query]; next = Self.token }
            else { XCTAssertEqual(cursor, Self.token); files = ["tests/\(Self.query).swift"] }
        case "unicode.invalid": XCTAssertEqual(value("q")?.utf16.count, 512)
        case "cycle.invalid": files = ["other"]; next = Self.token
        case "longcursor.invalid": files = ["one"]; next = String(repeating: "a", count: 129)
        case "duplicate.invalid": files = ["same","same"]
        case "oversize.invalid": files = (0...250).map(String.init); next = "more"
        case "empty.invalid": next = "more"
        case "changed.invalid": break
        case "legacy.invalid": files = (0..<50000).map { "src/f\($0).swift" }
        default: XCTFail("Unexpected remote call")
        }
        var body: [String: Any] = ["files": files]
        if let next { body["next"] = next }
        let response = HTTPURLResponse(url: url, statusCode: host == "changed.invalid" ? 409 : 200,
                                       httpVersion: nil, headerFields: nil)!
        client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
        do {
            let data = try JSONSerialization.data(withJSONObject: body)
            client?.urlProtocol(self, didLoad: data)
            client?.urlProtocolDidFinishLoading(self)
        } catch {
            client?.urlProtocol(self, didFailWithError: error)
        }
    }
}

private final class ExactPathProtocol: URLProtocol {
    static let names = [
        "caf\u{E9}/r\u{E9}sum\u{E9}.txt", "caf\u{E9}/re\u{301}sume\u{301}.txt",
        "cafe\u{301}/r\u{E9}sum\u{E9}.txt", "cafe\u{301}/\u{301}note.txt"
    ]

    override class func canInit(with _: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
    override func stopLoading() { /* The fixture replies synchronously. */ }

    override func startLoading() {
        let url = request.url!
        XCTAssertEqual(request.httpMethod, "GET")
        let body: [String: Any]
        switch url.path {
        case CodeTestServer.route("sessions/task/tree"):
            body = ["files": Self.names]
        case CodeTestServer.route("sessions/duplicate/tree"):
            body = ["files": [Self.names[0], Self.names[0]]]
        case CodeTestServer.route("sessions/task/file"), CodeTestServer.route("sessions/mismatch/file"):
            let params = URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems
            let requested = params?.first(where: { $0.name == "path" })?.value ?? ""
            let returned = url.pathComponents.contains("mismatch") ? Self.names[1] : requested
            body = ["path": returned, "revision": "1", "content": "sample"]
        default:
            XCTFail("Unexpected request")
            body = [:]
        }
        let response = HTTPURLResponse(url: url, statusCode: 200, httpVersion: nil, headerFields: nil)!
        client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
        do {
            let data = try JSONSerialization.data(withJSONObject: body)
            client?.urlProtocol(self, didLoad: data)
            client?.urlProtocolDidFinishLoading(self)
        } catch {
            client?.urlProtocol(self, didFailWithError: error)
        }
    }
}
