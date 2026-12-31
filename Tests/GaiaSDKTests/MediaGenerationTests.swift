import XCTest
@testable import GaiaSDK

private final class LibraryTransport: URLProtocol {
    override class func canInit(with _: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
    override func stopLoading() { /* The fixture owns no transport to cancel. */ }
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
            case "/api/music/models":
                XCTAssertEqual(request.httpMethod, "GET")
                XCTAssertNil(url.query)
                reply = #"""
                {"defaultModel":"fixture/song","models":[{"id":"fixture/song","provider":"fixture","displayName":"Song","type":"music",
                "capabilities":{"formats":["mp3","wav"],"audioReference":true,"editing":true,
                "minReferenceSeconds":3,"maxReferenceSeconds":307,"maxReferenceBytes":1024,"uploadPartBytes":512}}]}
                """#
            case "/api/music":
                XCTAssertEqual(request.httpMethod, "POST")
                XCTAssertEqual(url.query, "delivery=library")
                XCTAssertGreaterThanOrEqual(request.timeoutInterval, 360)
                XCTAssertEqual(json as? [String: String], ["model":"fixture/song", "prompt":"Waltz",
                                                          "format":"wav", "referenceMediaId":"riff"])
                reply = #"""
                {"media":[{"id":"saved-song","type":"audio","mimeType":"audio/wav","origin":"generated",
                "createdAt":"2026-12-14T12:00:00Z","generationModel":"fixture/song","duration":60,
                "metadata":{"music":true,"editable":true,"songTitle":"  Late summer  ","songText":"  Verse  "}}],"completionNotified":true}
                """#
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
                XCTAssertEqual(request.httpMethod, "POST")
                switch json?["sourceMediaId"] as? String {
                case "large":
                    XCTAssertEqual(json as? [String: String], ["sourceMediaId":"large"])
                case "automatic", "guided":
                    let guided = json?["sourceMediaId"] as? String == "guided"
                    XCTAssertEqual(json?["model"] as? String, "design")
                    XCTAssertEqual(json?["editableText"] as? Bool, !guided)
                    XCTAssertEqual(json?["prompt"] as? String, guided ? "Separate the boat" : nil)
                    XCTAssertEqual(json?.count, guided ? 4 : 3)
                case "text":
                    XCTAssertEqual(json as? [String: String], ["sourceMediaId":"text", "model":"legacy"])
                case "prepared":
                    XCTAssertEqual(json as? [String: String], ["sourceMediaId":"prepared", "layerDocumentId":"document"])
                default:
                    XCTFail("Unexpected layer preparation")
                }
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

    func testLayerRequestsKeepOriginalAndPreparedDocumentsSeparate() async throws {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.protocolClasses = [LibraryTransport.self]
        let client = GaiaClient(endpoint: URL(string: "https://example.test/api")!,
                                session: URLSession(configuration: configuration)) { _ in "fixture" }
        let inputs: [(String, ImageLayerRequest)] = [
            ("automatic", .design(model: "design", prompt: "   ")),
            ("guided", .design(model: "design", prompt: "  Separate the boat\n", editableText: false)),
            ("text", .text(model: "legacy")),
            ("prepared", .prepared(layerDocumentId: "document"))
        ]
        for (id, option) in inputs {
            let svg = try await client.media.createLayerDocument(sourceMediaId: id, request: option)
            XCTAssertEqual(svg, "<svg/>")
        }
        XCTAssertThrowsError(try ImageLayerRequest.prepared(layerDocumentId: " ").body(sourceMediaId: "image"))
        XCTAssertThrowsError(try ImageLayerRequest.text(model: "").body(sourceMediaId: "image"))
        let guidance = String(repeating: "a", count: ImageLayerRequest.promptLimit)
        XCTAssertNoThrow(try ImageLayerRequest.design(model: "m", prompt: guidance).body(sourceMediaId: "image"))
        XCTAssertThrowsError(try ImageLayerRequest.design(model: "m", prompt: guidance + "a").body(sourceMediaId: "image"))
    }

    func testLayerResultRequiresCompletedDocumentWithoutASecondGeneration() throws {
        let result = JSONValue.object(["images": .array([.object(["mediaId": .string("photo")])]),
                                       "layerDocumentId": .string("document")])
        var item = MessageContentItem(type: "tool_invocation", text: nil, url: nil, functionName: "layerize_image",
                                      status: "running", displayResult: result)
        XCTAssertNil(ImageResultProjection.layerDocumentId(item))
        XCTAssertNil(ImageResultProjection.heading(item))
        item.status = "completed"
        for payload in [result, .object(["value": result])] {
            item.displayResult = payload
            XCTAssertEqual(ImageResultProjection.layerDocumentId(item), "document")
            XCTAssertEqual(ImageResultProjection.heading(item), "Editable layers")
            XCTAssertEqual(ImageResultProjection.images(item).map(\.mediaId), ["photo"])
        }
        item.functionName = "generate_image"
        XCTAssertNil(ImageResultProjection.layerDocumentId(item))
        item.functionName = "layerize_image"
        item.displayResult = .object(["images": .array([.object(["mediaId": .string("photo")])])])
        XCTAssertNil(ImageResultProjection.heading(item))
    }

    func testMusicCatalogReferenceAndDelivery() async throws {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.protocolClasses = [LibraryTransport.self]
        let client = GaiaClient(endpoint: URL(string: "https://example.test/api")!,
                                session: URLSession(configuration: configuration)) { _ in "fixture" }
        let catalog = try await client.media.musicModels()
        let model = try XCTUnwrap(catalog.first)
        XCTAssertEqual(model.capabilities.formats, ["mp3", "wav"])
        XCTAssertEqual(model.capabilities.uploadPartBytes, 512)
        XCTAssertTrue(model.capabilities.accepts(duration: 3, byteCount: 1024))
        XCTAssertTrue(model.capabilities.accepts(duration: 307, byteCount: nil))
        XCTAssertFalse(model.capabilities.accepts(duration: 2.99, byteCount: nil))
        XCTAssertFalse(model.capabilities.accepts(duration: 307.1, byteCount: nil))
        XCTAssertFalse(model.capabilities.accepts(duration: nil, byteCount: 1025))
        let request = MusicGenerationRequest(model: model.id, prompt: "Waltz", format: "wav",
                                             source: .reference(mediaId: "riff"))
        let delivery = try await client.media.generateLibraryMusic(request)
        let song = try XCTUnwrap(delivery.media.first)
        XCTAssertTrue(song.isGeneratedMusic)
        XCTAssertTrue(model.canEdit(song))
        XCTAssertTrue(model.acceptsReference(song))
        XCTAssertEqual(song.songTitle, "Late summer")
        XCTAssertEqual(song.songText, "Verse")
        XCTAssertEqual(delivery.completionNotified, true)

        let other = #"{"id":"another","provider":"fixture","displayName":"Other","capabilities":{"formats":["mp3"],"audioReference":false,"editing":true}}"#
        let otherModel = try JSONDecoder().decode(MusicGenerationModel.self, from: Data(other.utf8))
        XCTAssertFalse(otherModel.canEdit(song))
        XCTAssertFalse(otherModel.acceptsReference(song))
    }

    func testMusicMetadataAndSourcesRespectGenerationOwnershipAndFormats() throws {
        func item(_ origin: String, music: Bool, mime: String = "audio/wav") throws -> MediaItem {
            let json = #"""
            {"id":"song","type":"audio","mimeType":"\#(mime)","origin":"\#(origin)",
             "createdAt":"2026-12-14T12:00:00Z","generationModel":"fixture/song",
             "metadata":{"music":\#(music),"editable":true,"songTitle":"Synthetic title","songText":"Instrumental"}}
            """#
            return try JSONDecoder().decode(MediaItem.self, from: Data(json.utf8))
        }
        let catalog = #"{"id":"fixture/song","provider":"fixture","displayName":"Song","capabilities":{"formats":["mp3"],"audioReference":true,"editing":true}}"#
        let model = try JSONDecoder().decode(MusicGenerationModel.self, from: Data(catalog.utf8))

        for media in [try item("uploaded", music: true), try item("generated", music: false)] {
            XCTAssertNil(media.songTitle)
            XCTAssertNil(media.songText)
            XCTAssertFalse(model.canEdit(media))
            XCTAssertTrue(model.acceptsReference(media))
        }
        for mime in ["audio/x-wav", "audio/mp3", "audio/webm"] {
            XCTAssertFalse(model.acceptsReference(try item("uploaded", music: false, mime: mime)))
        }
    }

    func testMusicRequestUsesOnlyOneSavedID() throws {
        var base = ["model": "fixture/song", "prompt": "Original", "format": "mp3"]
        func wire(_ source: MusicGenerationRequest.Source?) throws -> [String: String] {
            let request = MusicGenerationRequest(model: "fixture/song", prompt: "Original", format: "mp3", source: source)
            return try JSONDecoder().decode([String: String].self, from: JSONEncoder().encode(request))
        }
        XCTAssertEqual(try wire(nil), base)
        base["editMediaId"] = "song"
        XCTAssertEqual(try wire(.edit(mediaId: "song")), base)
    }

    func testMusicToolPlaysOnlyDistinctCompletedAudioIDs() {
        let audio: JSONValue = .object(["type": .string("audio"), "mediaId": .string("song")])
        let other: JSONValue = .object(["type": .string("video"), "mediaId": .string("clip")])
        let url: JSONValue = .object(["type": .string("audio"), "url": .string("https://example.test/file")])
        let badID: JSONValue = .object(["type": .string("audio"), "mediaId": .string("../profile")])
        let result: JSONValue = .object(["audio": .array([audio, audio, other, url, badID])])
        var item = MessageContentItem(type: "tool_invocation", text: nil, url: nil, functionName: "generate_music",
                                      status: "completed", displayResult: result)
        XCTAssertEqual(MusicResultProjection.tracks(item), ["song"])
        item.displayResult = .object(["value": result])
        XCTAssertEqual(MusicResultProjection.tracks(item), ["song"])
        item.status = "running"
        XCTAssertTrue(MusicResultProjection.tracks(item).isEmpty)
        item.status = "completed"
        item.functionName = "other"
        XCTAssertTrue(MusicResultProjection.tracks(item).isEmpty)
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
