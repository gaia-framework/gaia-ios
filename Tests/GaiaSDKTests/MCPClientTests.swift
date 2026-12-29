import Foundation
import GaiaSDK
import XCTest

private final class MCPTransport: URLProtocol {
    override class func canInit(with _: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }

    override func startLoading() {
        guard let url = request.url else { return XCTFail("Missing URL") }
        XCTAssertEqual(url.host, "workspace.test")
        XCTAssertEqual(request.value(forHTTPHeaderField: "Authorization"), "Bearer test")
        XCTAssertNil(request.value(forHTTPHeaderField: "X-API-Key"))
        let response: String
        switch (request.httpMethod, url.path) {
        case ("GET", "/api/v1/integrations/mcp/servers"):
            response = #"{"servers":[{"id":"learn","connected":false}]}"#
        case ("GET", "/api/v1/integrations/mcp/endpoints"):
            response = #"{"mode":"approved-origins","origins":[],"servers":[]}"#
        case ("POST", "/api/v1/integrations/mcp/endpoints"):
            response = #"{"id":"saved"}"#
        case ("DELETE", "/api/v1/integrations/mcp/endpoints/saved"):
            response = "{}"
        case ("POST", "/api/v1/integrations/mcp/servers/learn/connect"):
            response = #"{"authorizationUrl":"https://provider.test/authorize","state":"pending"}"#
        case ("POST", "/api/v1/integrations/mcp/servers/learn/complete"):
            response = #"{"connected":true}"#
        case ("POST", "/api/v1/integrations/mcp/servers/learn/apple-receipt"):
            response = #"{"outcome":"denied"}"#
        case ("DELETE", "/api/v1/integrations/mcp/servers/learn"):
            response = #"{"connected":false}"#
        default: return XCTFail("Unexpected MCP operation")
        }
        client?.urlProtocol(self, didReceive: HTTPURLResponse(url: url, statusCode: 200, httpVersion: nil, headerFields: nil)!, cacheStoragePolicy: .notAllowed)
        client?.urlProtocol(self, didLoad: Data(response.utf8))
        client?.urlProtocolDidFinishLoading(self)
    }
    override func stopLoading() { /* The fixture owns no transport to cancel. */ }
}

final class MCPClientTests: XCTestCase {
    private let endpoint = URL(string: "https://workspace.test/api/v1")!

    func testPersonalOperationsUseSelectedDeploymentAndSession() async throws {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.protocolClasses = [MCPTransport.self]
        let api = GaiaClient(endpoint: endpoint, apiKey: "ignored", session: URLSession(configuration: configuration)) { _ in "test" }
        let accounts = try await api.mcp.accounts()
        XCTAssertEqual(accounts.first?.connected, false)
        let catalog = try await api.mcp.endpoints()
        XCTAssertFalse(catalog.canAdd)
        let id = try await api.mcp.save(.init(label: "Learn", url: "https://docs.test", tools: ["search"]))
        try await api.mcp.remove(id: id)
        let grant = try await api.mcp.start(id: "learn")
        try await api.mcp.complete(id: "learn", state: grant.state, code: "code", issuer: "https://provider.test")
        let outcome = try await api.mcp.redeemApple(id: "learn", state: grant.state, receipt: "receipt")
        XCTAssertEqual(outcome, .denied)
        try await api.mcp.disconnect(id: "learn")
    }

    func testManagementRejectsAPIKeyOnlyClientAndInvalidSegments() async throws {
        do {
            _ = try await GaiaClient(endpoint: endpoint, apiKey: "test").mcp.accounts()
            XCTFail("A personal endpoint needs a user session")
        } catch NetworkError.missingBearerToken { /* Unauthenticated requests must fail. */ }
        XCTAssertThrowsError(try GaiaOperation.integrationsCompletePersonalMcp(serverId: "../other"))
    }
}
