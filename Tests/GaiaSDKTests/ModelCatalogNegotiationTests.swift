import Foundation
import GaiaSDK
import XCTest

private final class CatalogTransport: URLProtocol {
    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }

    override func startLoading() {
        guard let url = request.url else { return XCTFail("Missing catalog URL") }
        XCTAssertEqual(url.path, "/api/v1/models")
        XCTAssertEqual(request.value(forHTTPHeaderField: "Accept"),
                       "application/vnd.gaia.model-catalog+json, application/json;q=0.9")
        let legacy = url.host == "legacy.test"
        let row = legacy ? #"{"id":"old","name":"Old","provider":"fixture"}"#
            : #"{"id":"new","name":"New","provider":"fixture","inputModalities":["text","video","future"]}"#
        let response = HTTPURLResponse(url: url, statusCode: 200, httpVersion: nil,
                                       headerFields: ["Content-Type": legacy ? "application/json" : "application/vnd.gaia.model-catalog+json"])!
        client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
        client?.urlProtocol(self, didLoad: Data("{\"models\":[\(row)]}".utf8))
        client?.urlProtocolDidFinishLoading(self)
    }

    override func stopLoading() {}
}

final class ModelCatalogNegotiationTests: XCTestCase {
    func testDiscoversVideoOnExpandedCatalogAndAcceptsLegacyCatalog() async throws {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.protocolClasses = [CatalogTransport.self]
        let session = URLSession(configuration: configuration)
        for host in ["legacy.test", "expanded.test"] {
            let api = GaiaClient(endpoint: URL(string: "https://\(host)/api/v1")!, apiKey: "ignored", session: session) { _ in "test" }
            let models = try await api.models.list()
            XCTAssertEqual(models.count, 1)
            XCTAssertEqual(models.first?.inputModalities?.contains("video") == true, host == "expanded.test")
        }
    }
}
