import XCTest
@testable import GaiaSDK

#if canImport(FoundationNetworking)
    import FoundationNetworking
#endif

final class ManagedRepositoryTests: XCTestCase {
    private func client(_ scenario: String, paired: Bool = true) -> CodeSessionsClient {
        let session = URLSessionConfiguration.ephemeral
        session.protocolClasses = [ManagedRepositoryProtocol.self]
        let api = GaiaClient(endpoint: CodeTestServer.endpoint(scenario),
                             session: URLSession(configuration: session)) { _ in "fixture" }
        return CodeSessionsClient(api: api, isPaired: paired)
    }

    private func catalog(enabled: Bool = true) throws -> CodeCapabilities {
        try JSONDecoder().decode(CodeCapabilities.self, from: Data("""
            {"enabled":true,"version":1,"canCreate":true,"canReview":true,
             "targets":[],"managedRepositories":\(enabled)}
            """.utf8))
    }

    func testSearchAndRevisionBoundChanges() async throws {
        let caps = try catalog()
        XCTAssertTrue(caps.canStartSession)
        let paired = client("paired")
        let page = try await paired.githubRepositories(capabilities: caps, search: "  example/a & b  ", page: 2)
        XCTAssertTrue(page.hasMore)
        let source = try XCTUnwrap(page.available.first)
        XCTAssertTrue(source.isPrivate)
        let imported = try XCTUnwrap(page.imported.first)
        try await paired.manageGitHubRepository(.add, repository: source, in: page, capabilities: caps)
        try await paired.manageGitHubRepository(.refresh, repository: imported, in: page, capabilities: caps)
        try await paired.manageGitHubRepository(.remove, repository: imported, in: page, capabilities: caps)
        XCTAssertFalse(page.permits(.refresh, repository: source))
        XCTAssertFalse(page.permits(.remove, repository: source))
        XCTAssertFalse(page.permits(.add, repository: imported))
    }

    func testDisconnectedAssistantCanRemoveButCannotImportOrRefresh() async throws {
        let assistant = client("disconnected", paired: false)
        let caps = try catalog()
        let page = try await assistant.githubRepositories(capabilities: caps)
        let entry = try XCTUnwrap(page.imported.first)
        XCTAssertFalse(page.connected)
        XCTAssertFalse(page.permits(.add, repository: try XCTUnwrap(page.available.first)))
        XCTAssertFalse(page.permits(.refresh, repository: entry))
        try await assistant.manageGitHubRepository(.remove, repository: entry, in: page, capabilities: caps)
    }

    func testGuardsCapabilitySearchBoundsAndImportLimit() async throws {
        let disabled = try catalog(enabled: false)
        let caps = try catalog()
        XCTAssertFalse(disabled.canStartSession)
        for (catalog, page, text) in [(disabled, 1, ""), (caps, 0, ""), (caps, 1001, ""),
                                      (caps, 1, String(repeating: "z", count: 101))] {
            do {
                _ = try await client("unexpected").githubRepositories(capabilities: catalog, search: text, page: page)
                XCTFail("Invalid request")
            } catch NetworkError.invalidResponse { /* Refused before contacting the host. */ }
        }
        let full = try await client("full").githubRepositories(capabilities: caps)
        XCTAssertFalse(full.permits(.add, repository: try XCTUnwrap(full.available.first)))
        let imported = try XCTUnwrap(full.imported.first)
        do {
            try await client("unexpected").manageGitHubRepository(.remove, repository: imported, in: full, capabilities: disabled)
            XCTFail("Disabled capability")
        } catch NetworkError.invalidResponse { /* Refused before contacting the host. */ }
    }

    func testRefusesUnrelatedPagesAndMissingIdentity() async throws {
        let caps = try catalog()
        for scenario in ["wrong-page", "truncated", "missing-id"] {
            do {
                _ = try await client(scenario).githubRepositories(capabilities: caps)
                XCTFail("Invalid repository response")
            } catch NetworkError.invalidResponse { /* Fail closed. */ }
        }
    }
}

private final class ManagedRepositoryProtocol: URLProtocol {
    override class func canInit(with _: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
    override func stopLoading() { /* Synchronous test response. */ }
    private let revision = String(repeating: "a", count: 40)

    override func startLoading() {
        do {
            let url = try XCTUnwrap(request.url)
            let mode = try XCTUnwrap(url.host?.components(separatedBy: ".").first)
            XCTAssertNotEqual(mode, "unexpected")
            XCTAssertEqual(url.path, CodeTestServer.route("github/repositories"))
            let fields = request.httpMethod == "GET" ? try page(url, mode) : try mutation(url)
            let response = try XCTUnwrap(HTTPURLResponse(url: url, statusCode: 200, httpVersion: nil, headerFields: nil))
            client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
            client?.urlProtocol(self, didLoad: try JSONSerialization.data(withJSONObject: fields))
            client?.urlProtocolDidFinishLoading(self)
        } catch { client?.urlProtocol(self, didFailWithError: error) }
    }

    private func page(_ url: URL, _ mode: String) throws -> [String: Any] {
        let query = try XCTUnwrap(URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems)
        let number = mode == "paired" ? 2 : 1
        XCTAssertEqual(query.first { $0.name == "page" }?.value, String(number))
        XCTAssertEqual(query.first { $0.name == "q" }?.value, mode == "paired" ? "example/a & b" : nil)
        let entry: [String: Any] = [
            "targetId": "calendar", "repository": "example/calendar", "repositoryId": "12", "private": true,
            "branch": "main", "revision": mode == "truncated" ? "123" : revision, "updatedAt": "2026-06-12T12:00:00Z"
        ]
        let available: [String: Any] = ["repository": "example/widget", "repositoryId": mode == "missing-id" ? "" : "13",
                                         "private": true, "branch": "dev"]
        return ["connected": mode != "disconnected", "imported": [entry], "available": [available],
                "page": mode == "wrong-page" ? 7 : number, "hasMore": true, "limit": mode == "full" ? 1 : 12]
    }

    private func mutation(_ url: URL) throws -> [String: Any] {
        XCTAssertNil(url.query)
        XCTAssertEqual(request.httpMethod, "POST")
        let stream = try XCTUnwrap(request.httpBody.map(InputStream.init(data:)) ?? request.httpBodyStream)
        stream.open()
        defer { stream.close() }
        let body = try XCTUnwrap(JSONSerialization.jsonObject(with: stream) as? [String: String])
        let action = try XCTUnwrap(body["action"])
        if action == "import" {
            XCTAssertEqual(body, ["action": "import", "repository": "example/widget", "repositoryId": "13"])
        } else {
            XCTAssertTrue(["remove", "refresh"].contains(action))
            XCTAssertEqual(body, ["action": action, "targetId": "calendar", "revision": revision])
        }
        return ["ok": true]
    }
}
