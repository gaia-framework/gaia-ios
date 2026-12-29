import XCTest
@testable import GaiaSDK

private final class PaintedEditTransport: URLProtocol {
    override class func canInit(with _: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
    override func startLoading() {
        guard let url = request.url else { return XCTFail("Missing URL") }
        XCTAssertEqual(url.host, "preview.example")
        XCTAssertEqual(request.value(forHTTPHeaderField: "Authorization"), "Bearer fixture")
        let json: String
        do {
            var data = request.httpBody ?? Data()
            if data.isEmpty, let stream = request.httpBodyStream {
                stream.open(); defer { stream.close() }
                var buffer = [UInt8](repeating: 0, count: 1024)
                while true {
                    let size = stream.read(&buffer, maxLength: buffer.count)
                    if size <= 0 { break }
                    data.append(contentsOf: buffer.prefix(size))
                }
            }
            let body = try XCTUnwrap(JSONSerialization.jsonObject(with: data) as? [String: Any])
            XCTAssertEqual(request.httpMethod, "POST")
            switch url.path {
            case "/api/v1/images/edits/masks":
                XCTAssertEqual(body as? [String: String], ["maskSourceMediaId":"source", "dataUrl":"data:image/png;base64,AQID"])
                json = #"{"mediaId":"owned-mask"}"#
            case "/api/v1/runs":
                XCTAssertEqual(body["imageEditSelection"] as? [String: String],
                               ["maskMediaId":"owned-mask","maskSourceMediaId":"source","model":"editor"])
                let content = try XCTUnwrap(body["content"] as? [[String: String]])
                XCTAssertEqual(content.filter { $0["type"] == "image" }.map { $0["mediaId"] }, ["source","reference"])
                json = #"{"runId":"run","conversationId":"chat","status":"queued"}"#
            default: throw NSError(domain: "Unexpected route", code: 1)
            }
        } catch { XCTFail(error.localizedDescription); client?.urlProtocol(self, didFailWithError: error); return }
        client?.urlProtocol(self, didReceive: HTTPURLResponse(url: url, statusCode: 200, httpVersion: nil, headerFields: nil)!, cacheStoragePolicy: .notAllowed)
        client?.urlProtocol(self, didLoad: Data(json.utf8))
        client?.urlProtocolDidFinishLoading(self)
    }
    override func stopLoading() { /* The fixture owns no transport to cancel. */ }
}

final class PaintedImageTests: XCTestCase {
    func testMaskUploadThenRunUseSelectedServerAndFirstSource() async throws {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.protocolClasses = [PaintedEditTransport.self]
        let client = GaiaClient(endpoint: try XCTUnwrap(URL(string: "https://preview.example/api/v1")),
                                session: URLSession(configuration: configuration)) { _ in "fixture" }
        let mask = try await MediaClient(apiClient: client).uploadEditMask(sourceMediaId: "source", png: Data([1,2,3]))
        let request = CreateRunRequest(conversationId: "chat", content: [.init(type: "text", text: "Edit the roof"),
            .init(type: "image", mediaId: "source"), .init(type: "image", mediaId: "reference")], model: "chat-model",
            instructions: nil, tools: nil, providerStreamingEnabled: nil,
            imageEditSelection: .init(model: "editor", maskMediaId: mask, maskSourceMediaId: "source"))
        let run = try await RunsClient(apiClient: client).createRun(request)
        XCTAssertEqual(run.runId, "run")
    }
    func testOldAndNewCapabilities() throws {
        let old = Data(#"{"enabled":true,"models":[{"id":"old"}]}"#.utf8)
        let new = Data(#"{"enabled":true,"models":[{"id":"editor","supportsMask":true,"maxInputImages":4}],"limits":{"maxInputPixels":1024,"maxInputBytes":4096}}"#.utf8)
        let decoder = JSONDecoder()
        XCTAssertNil(try decoder.decode(NativeImageEditingCapabilities.self, from: old).models?.first?.supportsMask)
        let caps = try decoder.decode(NativeImageEditingCapabilities.self, from: new)
        XCTAssertEqual(caps.models?.first?.supportsMask, true)
        XCTAssertEqual(caps.models?.first?.maxInputImages, 4)
        XCTAssertEqual(caps.limits?.maxInputPixels, 1024)
    }

    func testRunPayloadAndSentImageRoundTrip() throws {
        var run = CreateRunRequest(conversationId: "chat", content: [.init(type: "image", mediaId: "source")],
            model: "chat-model", instructions: nil, tools: nil, providerStreamingEnabled: nil)
        func body() throws -> [String: Any] {
            try XCTUnwrap(JSONSerialization.jsonObject(with: JSONEncoder().encode(run)) as? [String: Any])
        }
        XCTAssertNil(try body()["imageEditSelection"])
        run.imageEditSelection = .init(model: "editor", maskMediaId: "mask", maskSourceMediaId: "source")
        XCTAssertEqual(try body()["imageEditSelection"] as? [String: String], ["model":"editor","maskMediaId":"mask","maskSourceMediaId":"source"])
        let payload = Data(#"{"type":"image","mediaId":"source","editSelection":{"maskMediaId":"mask","maskUrl":"https://example.test/mask","maskUrlExpiresAt":"2030-01-01T00:00:00Z"}}"#.utf8)
        let message = try JSONDecoder().decode(MessageContentItem.self, from: payload)
        let reference = try XCTUnwrap(SavedImageReference(message))
        XCTAssertEqual(reference.messageContent.editSelection, message.editSelection)
        XCTAssertEqual(reference.editSelection?.maskMediaId, "mask")
        XCTAssertNil((try JSONSerialization.jsonObject(with: JSONEncoder().encode(reference.runContent)) as? [String: Any])?["editSelection"])
    }
}
