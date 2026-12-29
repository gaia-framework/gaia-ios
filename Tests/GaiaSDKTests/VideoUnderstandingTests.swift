import Foundation
@testable import GaiaSDK
import XCTest

private final class VideoTransport: URLProtocol {
    override class func canInit(with _: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }

    override func startLoading() {
        guard let url = request.url else { return XCTFail("Missing upload URL") }
        XCTAssertEqual(url.path, "/api/v1/media/videos")
        XCTAssertEqual(request.httpMethod, "POST")
        XCTAssertEqual(request.value(forHTTPHeaderField: "Authorization"), "Bearer fixture")
        XCTAssertTrue(request.value(forHTTPHeaderField: "Content-Type")?.hasPrefix("multipart/form-data; boundary=") == true)
        let response = HTTPURLResponse(url: url, statusCode: 201, httpVersion: nil, headerFields: nil)!
        let kind = url.host == "wrong-type.test" ? "image" : "video"
        let result = #"{"id":"clip-id","type":"\#(kind)","origin":"uploaded","timestamp":"2026-01-01T00:00:00Z"}"#
        client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
        client?.urlProtocol(self, didLoad: Data(result.utf8))
        client?.urlProtocolDidFinishLoading(self)
    }

    override func stopLoading() { /* The fixture owns no transport to cancel. */ }
}

final class VideoUnderstandingTests: XCTestCase {
    func testVideoOptionsAreAtRunLevelAndOmittedForTextOnlyRuns() throws {
        func encode(_ options: VideoUnderstandingOptions?) throws -> [String: Any] {
            let input = options == nil ? RunContentItem(type: "text", text: "Hello")
                : RunContentItem(type: "video", mediaId: "clip-id")
            let request = CreateRunRequest(
                conversationId: "conversation", content: [input],
                model: "model", instructions: nil, tools: nil, providerStreamingEnabled: true,
                videoUnderstanding: options
            )
            let encoded = try JSONEncoder().encode(request)
            return try XCTUnwrap(JSONSerialization.jsonObject(with: encoded) as? [String: Any])
        }
        XCTAssertNil(try encode(nil)["videoUnderstanding"])
        let pinned = try encode(.init(execution: .client))
        XCTAssertEqual(pinned["videoUnderstanding"] as? [String: String], ["execution": "client"])
        let request = try encode(.init(execution: .server, review: .range, startSeconds: 0.5, endSeconds: 30.25))
        XCTAssertEqual(request["content"] as? [[String: String]], [["type": "video", "mediaId": "clip-id"]])
        let body = try XCTUnwrap(request["videoUnderstanding"] as? [String: Any])
        XCTAssertEqual(body["execution"] as? String, "server")
        XCTAssertEqual(body["review"] as? String, "range")
        XCTAssertEqual(body["startSeconds"] as? Double, 0.5)
        XCTAssertEqual(body["endSeconds"] as? Double, 30.25)
    }

    func testInvalidDefaultDoesNotEnableVideoOptionsOrHideTheModel() throws {
        let model = try JSONDecoder().decode(Model.self, from: Data(#"""
            {
              "id": "m", "provider": "p", "inputModalities": ["video"],
              "inputLimits": {"maxVideoUploadBytes": -1},
              "videoUnderstanding": {
                "defaultExecutionMode": "client", "allowedExecutionModes": ["server"], "reviewModes": ["auto"]
              }
            }
            """#.utf8))
        XCTAssertEqual(model.inputModalities, ["video"])
        XCTAssertNil(model.inputLimits?.maxVideoUploadBytes)
        XCTAssertNil(model.videoUnderstanding)
    }

    func testSingleFieldMultipartBodyIsBoundedAndRemoved() throws {
        let bytes = Data(repeating: 0xab, count: 256 * 1024 + 23)
        let file = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString + ".mp4")
        try bytes.write(to: file)
        defer { try? FileManager.default.removeItem(at: file) }
        XCTAssertThrowsError(try PreparedVideoUpload(file: file, maximumBytes: bytes.count - 1))
        XCTAssertThrowsError(try PreparedVideoUpload(name: "empty.mp4", data: Data(), maximumBytes: 20))

        let temporary: URL
        do {
            let upload = try PreparedVideoUpload(file: file, maximumBytes: bytes.count)
            temporary = upload.fileURL
            let body = try Data(contentsOf: temporary)
            let header = "--\(upload.boundary)\r\nContent-Disposition: form-data; name=\"video\"; filename=\"\(file.lastPathComponent)\"\r\n"
                + "Content-Type: video/mp4\r\n\r\n"
            XCTAssertEqual(upload.byteCount, bytes.count)
            XCTAssertEqual(body, Data(header.utf8) + bytes + Data("\r\n--\(upload.boundary)--\r\n".utf8))
        }
        XCTAssertFalse(FileManager.default.fileExists(atPath: temporary.path))
    }

    func testUploadValidatesTheReceiptAndUsesAuthenticatedTransport() async throws {
        let config = URLSessionConfiguration.ephemeral
        config.protocolClasses = [VideoTransport.self]
        let session = URLSession(configuration: config)
        let body = try PreparedVideoUpload(name: "bad\"\r\nname.mp4", data: Data([1]), maximumBytes: 1)
        let raw = try Data(contentsOf: body.fileURL)
        XCTAssertFalse(String(decoding: raw, as: UTF8.self).contains("bad\"\r\nname"))
        for host in ["video.test", "wrong-type.test"] {
            let client = GaiaClient(endpoint: URL(string: "https://\(host)/api/v1")!, session: session) { _ in "fixture" }
            do {
                let receipt = try await client.media.uploadVideo(body)
                XCTAssertEqual(host, "video.test")
                XCTAssertEqual(receipt.id, "clip-id")
            } catch NetworkError.invalidResponse {
                XCTAssertEqual(host, "wrong-type.test")
            }
        }
    }
}
