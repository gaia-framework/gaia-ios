import XCTest
@testable import GaiaSDK

private final class LibraryTransport: URLProtocol {
    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
    override func stopLoading() {}
    override func startLoading() {
        do {
            let url = try XCTUnwrap(request.url)
            XCTAssertEqual(url.host, "example.test")
            XCTAssertEqual(request.value(forHTTPHeaderField: "Authorization"), "Bearer fixture")
            var body = request.httpBody ?? Data()
            if let stream = request.httpBodyStream {
                stream.open()
                defer { stream.close() }
                var buffer = [UInt8](repeating: 0, count: 2048)
                while true {
                    let count = stream.read(&buffer, maxLength: buffer.count)
                    if count <= 0 { break }
                    body.append(contentsOf: buffer.prefix(count))
                }
            }
            let record = #"{"id":"saved-clip","type":"video","origin":"generated","createdAt":"2026-12-01T12:00:00Z"}"#
            let json = try? JSONSerialization.jsonObject(with: body) as? [String: Any]
            var reply: String
            switch url.path {
            case "/api/models":
                XCTAssertEqual(url.query, "type=video")
                reply = #"{"models":[{"id":"video-one","provider":"fixture","displayName":"Video One","capabilities":{"durationControl":true,"automaticDuration":true,"imageToVideo":true,"durationSeconds":{"imageToVideo":{"min":3,"max":6,"default":3,"allowedValues":[3,6]}}}}]}"#
            case "/api/media/images":
                XCTAssertEqual(request.httpMethod, "POST")
                XCTAssertTrue(request.value(forHTTPHeaderField: "Content-Type")?.hasPrefix("multipart/form-data; boundary=") == true)
                let content = String(decoding: body, as: UTF8.self)
                XCTAssertTrue(content.contains("name=\"image\"; filename=\"My reference.png\"\r\nContent-Type: image/png\r\n\r\nbytes"))
                reply = #"{"id":"ref","type":"image","origin":"uploaded","createdAt":"2026-12-01T12:00:00Z"}"#
            case "/api/videos":
                XCTAssertEqual(json?["references"] as? [[String: String]], [["mediaId":"ref","role":"firstFrame"]])
                XCTAssertEqual(json?["duration"] as? Int, 3)
                XCTAssertGreaterThan(request.timeoutInterval, 600)
                XCTAssertNil(json?["sourceMediaId"])
                if url.query == nil {
                    reply = "{\"media\":[\(record)]}"
                } else {
                    XCTAssertEqual(url.query, "delivery=library")
                    reply = "{\"media\":[\(record)],\"completionNotified\":true}"
                }
            case "/api/images":
                XCTAssertEqual(json?["sourceMediaId"] as? String, "ref")
                XCTAssertEqual(json?["operation"] as? String, "upscale")
                XCTAssertNil(json?["references"])
                reply = #"{"media":[{"id":"large","type":"image","origin":"generated","createdAt":"2026-12-01T12:00:00Z"}]}"#
            case "/api/images/layer-documents":
                XCTAssertEqual(json as? [String: String], ["sourceMediaId":"large"])
                reply = #"{"svg":"<svg/>"}"#
            case "/api/notifications":
                XCTAssertEqual(json?["type"] as? String, "media.video_saved")
                XCTAssertEqual(json?["sourceId"] as? String, "saved-clip")
                XCTAssertEqual((json?["action"] as? [String: String])?["href"], "/library?video=saved-clip")
                reply = "{}"
            default: throw NSError(domain: "Unexpected route", code: 1)
            }
            client?.urlProtocol(self, didReceive: HTTPURLResponse(url: url, statusCode: 200, httpVersion: nil, headerFields: nil)!, cacheStoragePolicy: .notAllowed)
            client?.urlProtocol(self, didLoad: Data(reply.utf8))
            client?.urlProtocolDidFinishLoading(self)
        } catch { XCTFail(error.localizedDescription); client?.urlProtocol(self, didFailWithError: error) }
    }
}

final class MediaGenerationTests: XCTestCase {
    func testCatalogUploadReferencesSourceOperationsAndNotifications() async throws {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.protocolClasses = [LibraryTransport.self]
        let client = GaiaClient(endpoint: URL(string: "https://example.test/api")!, session: URLSession(configuration: configuration)) { _ in "fixture" }
        let catalog = try await client.media.generationModels(.video)
        let model = try XCTUnwrap(catalog.first)
        XCTAssertEqual(model.capabilities?.durations(hasReferences: true), [-1,3,6])
        XCTAssertEqual(model.capabilities?.singleFrame, true)
        let source = try await client.media.uploadImage(data: Data("bytes".utf8), mimeType: "image/png", fileName: "My reference.png")
        var video = MediaGenerationRequest(model: model.id, prompt: "Move the camera")
        video.references = [.init(mediaId: source.id, role: "firstFrame")]
        video.duration = 3
        let clip = try await client.media.generate(.video, request: video)
        try await client.notifications.notifyVideoResult(mediaId: clip.first?.id, preview: video.prompt)
        let delivery = try await client.media.generateLibraryVideo(video)
        XCTAssertEqual(delivery.media.first?.id, "saved-clip")
        XCTAssertEqual(delivery.completionNotified, true)
        var image = MediaGenerationRequest(model: "upscale-model", prompt: "Upscale image")
        image.sourceMediaId = source.id; image.operation = "upscale"; image.size = "2x"
        let saved = try await client.media.generate(.image, request: image)
        let svg = try await client.media.createLayerDocument(sourceMediaId: try XCTUnwrap(saved.first?.id))
        XCTAssertEqual(svg, "<svg/>")
    }

    func testVideoProjectionIgnoresUnfinishedDuplicateAndUnexpectedMedia() {
        let clip: JSONValue = .object(["type": .string("video"), "mediaId": .string("clip")])
        let image: JSONValue = .object(["type": .string("image"), "mediaId": .string("image")])
        var item = MessageContentItem(type: "tool_invocation", text: nil, url: nil, functionName: "generate_video",
                                      status: "completed", displayResult: .object(["value": .object(["videos": .array([clip, clip, image])])]))
        XCTAssertEqual(VideoResultProjection.videos(item).compactMap(\.mediaId), ["clip"])
        item.status = "running"
        XCTAssertTrue(VideoResultProjection.videos(item).isEmpty)
        item.status = "completed"; item.functionName = "other"
        XCTAssertTrue(VideoResultProjection.videos(item).isEmpty)
    }
}
