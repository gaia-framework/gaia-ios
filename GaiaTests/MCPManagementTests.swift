import Foundation
import GaiaSDK
import XCTest
@testable import Gaia

final class MCPManagementTests: XCTestCase {
    private func catalog(_ mode: String = "approved-origins", origins: [String] = ["https://docs.example.test"]) throws -> MCPEndpointCatalog {
        try decode(["mode": mode, "origins": origins, "servers": []])
    }

    private func decode<T: Decodable>(_ json: [String: Any]) throws -> T {
        try JSONDecoder().decode(T.self, from: JSONSerialization.data(withJSONObject: json))
    }

    func testOriginPolicyAndEditNeverChangeRecordAddress() throws {
        let policies = try catalog()
        var draft = MCPEndpointDraft(existing: nil, catalog: policies)
        draft.label = "Learn"
        draft.names = "search, docs.lookup"
        draft.path = "/api/mcp"
        XCTAssertEqual(try draft.input(policies).url, "https://docs.example.test/api/mcp")
        for path in ["//other.test/mcp", "/mcp?token=x", "/mcp#fragment", "/bad\\path"] {
            draft.path = path
            XCTAssertThrowsError(try draft.input(policies))
        }
        let saved: MCPEndpoint = try decode(["id": "one", "url": "https://docs.example.test/mcp", "label": "Learn", "tools": ["search"]])
        var edit = MCPEndpointDraft(existing: saved, catalog: policies)
        edit.address = "https://changed.example/"
        edit.path = "/other"
        XCTAssertEqual(try edit.input(policies).url, saved.url)
        XCTAssertNil(try edit.input(policies).token)
        for policy in [try catalog("unknown"), try catalog(origins: [])] {
            XCTAssertFalse(policy.canAdd)
            XCTAssertThrowsError(try edit.input(policy))
        }
    }

    func testPublicHTTPSAndCredentialValidation() throws {
        let policy = try catalog("any-public-https", origins: [])
        var draft = MCPEndpointDraft(existing: nil, catalog: policy)
        draft.label = "Public endpoint"
        draft.names = "search"
        for bad in ["http://docs.test", "https://user@docs.test", "https://docs.test/?value=1", "https://docs.test/#fragment"] {
            draft.address = bad
            XCTAssertThrowsError(try draft.input(policy))
        }
        draft.address = "https://docs.test/mcp"
        for names in ["", "has space", "bad, ", String(repeating: "a", count: 129)] {
            draft.names = names
            XCTAssertThrowsError(try draft.input(policy))
        }
        draft.names = "search"
        for token in ["with space", "unicode-é", "\n"] {
            draft.token = token
            XCTAssertThrowsError(try draft.input(policy))
        }
        draft.token = "fixture-replacement"
        XCTAssertEqual(try draft.input(policy).token, draft.token)
        draft.token = ""
        let body = try JSONSerialization.jsonObject(with: JSONEncoder().encode(draft.input(policy))) as? [String: Any]
        XCTAssertNil(body?["token"])
    }

    func testConsentBindsSelectedAPIAndAcceptsOnlyThePendingReceipt() throws {
        let api = URL(string: "https://qa.test:8443/custom/api")!
        let callback = api.appendingPathComponent("integrations/mcp/native/ios/callback").absoluteString
        func start(_ redirect: String, state: String = "abc") throws -> MCPAuthorization {
            var url = URLComponents(string: "https://provider.example.test/authorize")!
            url.queryItems = [.init(name: "state", value: state), .init(name: "redirect_uri", value: redirect)]
            return try decode(["state": "abc", "authorizationUrl": url.url!.absoluteString])
        }
        let consent = try MCPConsent(start(callback), api: api)
        XCTAssertThrowsError(try MCPConsent(start("https://other.test/return"), api: api))
        XCTAssertThrowsError(try MCPConsent(start(callback, state: "old"), api: api))
        let target = "com.gaiaframework.gaia:/mcp/callback"
        let receipt = String(repeating: "a", count: 43)
        let query = "?state=abc&receipt=" + receipt
        XCTAssertEqual(try consent.receipt(XCTUnwrap(URL(string: target + query))), receipt)
        for invalid in [target + query + "&code=other", target + query + "&state=abc", target + query + "#fragment",
                        callback + query, target + "/" + query, target + "?state=stale&receipt=" + receipt,
                        target + "?state=abc&receipt=short", "com.gaiaframework.gaia:/oauth/callback" + query] {
            XCTAssertThrowsError(try consent.receipt(XCTUnwrap(URL(string: invalid))))
        }
    }

    func testApprovalRequiresVisibleConnectionToolAndArgumentObject() {
        func call(_ fields: [String: JSONValue]) -> RunApprovalGatedToolCall {
            .init(providerCallId: "p", toolName: "user_mcp_call_tool", toolArgumentsHash: nil, summary: "Review", approvalCategory: nil,
                  displayArguments: .init(value: .object(fields), redactions: [], collapsed: []), requestedPayloadPreview: nil)
        }
        let fields: [String: JSONValue] = ["id": .string("connection"), "name": .string("search"), "arguments": .object(["query": .string("test")])]
        XCTAssertNil(call(fields).approvalPreviewError)
        for key in fields.keys { XCTAssertNotNil(call(fields.filter { $0.key != key }).approvalPreviewError) }
        XCTAssertEqual(JSONValue.number(1e30).inlineDescription, String(1e30))
    }
}


private final class MCPReloadTransport: URLProtocol {
    private static let lock = NSLock()
    private static var acceptsReads = true

    static func allowReads(_ enabled: Bool) {
        lock.lock(); defer { lock.unlock() }
        acceptsReads = enabled
    }

    override class func canInit(with _: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
    override func startLoading() {
        guard let url = request.url else { return XCTFail("Missing fixture URL") }
        let isRemove = request.httpMethod == "DELETE"
        if isRemove { Self.allowReads(false) }
        Self.lock.lock()
        let ok = isRemove || Self.acceptsReads
        Self.lock.unlock()
        let body = url.path.hasSuffix("/servers") ? #"{"servers":[]}"# : #"{"mode":"approved-origins","origins":[],"servers":[]}"#
        client?.urlProtocol(self, didReceive: HTTPURLResponse(url: url, statusCode: ok ? 200 : 503, httpVersion: nil, headerFields: nil)!, cacheStoragePolicy: .notAllowed)
        client?.urlProtocol(self, didLoad: Data(body.utf8))
        client?.urlProtocolDidFinishLoading(self)
    }
    override func stopLoading() { /* The fixture owns no transport to cancel. */ }
}

extension MCPManagementTests {
    @MainActor func testMutationFollowedByFailedReloadInvalidatesActionsUntilRecovery() async throws {
        MCPReloadTransport.allowReads(true)
        defer { MCPReloadTransport.allowReads(true) }
        let config = URLSessionConfiguration.ephemeral
        config.protocolClasses = [MCPReloadTransport.self]
        let api = GaiaClient(endpoint: URL(string: "https://local.example.test/api/v1")!, session: URLSession(configuration: config)) { _ in "fixture" }
        let model = MCPServersModel(client: api.mcp) { true }
        await model.refresh()
        XCTAssertNotNil(model.snapshot)
        try await model.change { try await $0.remove(id: "fixture") }
        XCTAssertTrue(model.readFailed)
        XCTAssertNil(model.snapshot)
        do { try await model.change { _ in XCTFail("Stale action was allowed") }; XCTFail("Expected stale action to fail") }
        catch is CancellationError { /* Cancellation is the expected outcome. */ }
        MCPReloadTransport.allowReads(true)
        await model.refresh()
        XCTAssertNotNil(model.snapshot)
        model.invalidate()
        await model.refresh()
        XCTAssertNil(model.snapshot)
        XCTAssertFalse(model.current)
    }
}
