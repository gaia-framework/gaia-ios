import Foundation
import GaiaSDK
import XCTest

private final class CatalogTransport: URLProtocol {
    override class func canInit(with _: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }

    override func startLoading() {
        guard let url = request.url else { return XCTFail("Missing catalog URL") }
        XCTAssertEqual(url.path, "/api/v1/models")
        XCTAssertEqual(request.value(forHTTPHeaderField: "Accept"),
                       "application/vnd.gaia.model-catalog+json, application/json;q=0.9")
        let legacy = url.host == "legacy.test"
        let row = legacy ? #"{"id":"old","name":"Old","provider":"fixture"}"#
            : #"""
              {
                "id": "new",
                "name": "New",
                "provider": "fixture",
                "inputModalities": ["text", "video", "future"],
                "inputLimits": {
                  "maxAttachments": 10, "maxImages": 8, "maxVideos": 6, "maxAudioFiles": 3,
                  "maxInlineBytes": 25165824, "maxAudioDurationSeconds": 1200, "maxDecodedAudioBytes": 67108864,
                  "maxVideoUploadBytes": 104857600, "future": 9
                },
                "videoUnderstanding": {
                  "allowedExecutionModes": ["server", "client", "future", "server"], "defaultExecutionMode": "client",
                  "reviewModes": ["auto", "full", "range", "future", "full"], "hostedFileExpirySeconds": 3600
                }
              }
              """#
        let response = HTTPURLResponse(url: url, statusCode: 200, httpVersion: nil,
                                       headerFields: ["Content-Type": legacy ? "application/json" : "application/vnd.gaia.model-catalog+json"])!
        client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
        client?.urlProtocol(self, didLoad: Data("{\"models\":[\(row)]}".utf8))
        client?.urlProtocolDidFinishLoading(self)
    }

    override func stopLoading() { /* The fixture owns no transport to cancel. */ }
}

final class ModelCatalogNegotiationTests: XCTestCase {
    func testInvalidOrUnknownLimitsDoNotHideAValidModel() throws {
        let data = Data(#"""
            {
              "id": "m", "provider": "p",
              "inputLimits": {
                "maxAttachments": 0, "maxImages": -1, "maxVideos": 7, "maxAudioFiles": "many", "unknown": 1
              }
            }
            """#.utf8)
        let model = try JSONDecoder().decode(Model.self, from: data)

        XCTAssertEqual(model.inputLimits, ModelInputLimits(maxVideos: 7))
    }

    func testDiscoversVideoOnExpandedCatalogAndAcceptsLegacyCatalog() async throws {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.protocolClasses = [CatalogTransport.self]
        let session = URLSession(configuration: configuration)
        for host in ["legacy.test", "expanded.test"] {
            let api = GaiaClient(endpoint: URL(string: "https://\(host)/api/v1")!, apiKey: "ignored", session: session) { _ in "test" }
            let models = try await api.models.list()
            XCTAssertEqual(models.count, 1)
            XCTAssertEqual(models.first?.inputModalities?.contains("video") == true, host == "expanded.test")
            let limits = ModelInputLimits(
                maxAttachments: 10, maxImages: 8, maxVideos: 6, maxAudioFiles: 3,
                maxInlineBytes: 25_165_824, maxVideoUploadBytes: 104_857_600,
                maxAudioDurationSeconds: 1200, maxDecodedAudioBytes: 67_108_864
            )
            XCTAssertEqual(models.first?.inputLimits, host == "expanded.test" ? limits : nil)
            let video = ModelVideoUnderstanding(
                allowedExecutionModes: [.server, .client], defaultExecutionMode: .client,
                reviewModes: [.auto, .full, .range], hostedFileExpirySeconds: 3600
            )
            XCTAssertEqual(models.first?.videoUnderstanding, host == "expanded.test" ? video : nil)
        }
    }
}
