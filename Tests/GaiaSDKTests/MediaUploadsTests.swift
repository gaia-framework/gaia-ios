import Foundation
@testable import GaiaSDK
import os
import XCTest

private final class PartTransport: URLProtocol {
    static let missingParts = OSAllocatedUnfairLock(initialState: [Int]())

    override class func canInit(with _: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }

    override func startLoading() {
        guard let url = request.url else { return XCTFail("Missing URL") }
        XCTAssertEqual(request.value(forHTTPHeaderField: "Authorization"), "Bearer fixture")
        let host = url.host
        let requestData = requestBody()
        var status = 200
        var body = ""
        switch url.path {
        case "/api/v1/media/uploads":
            XCTAssertEqual(request.httpMethod, "POST")
            let manifest = try? JSONSerialization.jsonObject(with: requestData) as? [String: Any]
            XCTAssertEqual(manifest?["fileName"] as? String, "sample.wav")
            XCTAssertEqual(manifest?["size"] as? Int, 10)
            XCTAssertEqual(manifest?["mimeType"] as? String, "audio/wav")
            XCTAssertEqual(manifest?["partHashes"] as? [String], [
                "88d4266fd4e6338d13b845fcf289579d209c897823b9217da3e161936f031589",
                "e5e088a0b66163a0a26a5e053d2a4496dc16ab6e0e3dd1adf2d16aa84a078c9d",
                "c9df9c3f2963b19b9b95f58c4d33b053fa9f8586dd6ee04126e52a868f882108",
            ])
            switch host {
            case "unsafe.test": body = #"{"uploadId":"../escape","missingParts":[0]}"#
            case "newline.test": body = #"{"uploadId":"batch\n","missingParts":[0]}"#
            case "bad-index.test": body = #"{"uploadId":"batch","missingParts":[3]}"#
            case "duplicate.test": body = #"{"uploadId":"batch","missingParts":[2,2]}"#
            case "cancel.test": body = #"{"uploadId":"batch","missingParts":[2,0]}"#
            case "resume.test":
                let missing = Self.missingParts.withLock { $0 }
                body = #"{"uploadId":"batch","missingParts":\#(missing)}"#
            default: body = #"{"uploadId":"batch","missingParts":[]}"#
            }
        case "/api/v1/media/uploads/batch/parts/2", "/api/v1/media/uploads/batch/parts/1",
             "/api/v1/media/uploads/batch/parts/0":
            XCTAssertEqual(host, "resume.test")
            XCTAssertEqual(request.httpMethod, "PUT")
            XCTAssertEqual(request.value(forHTTPHeaderField: "Content-Type"), "application/octet-stream")
            Self.missingParts.withLock { missing in
                guard let index = missing.first else { return XCTFail("The part was already uploaded") }
                XCTAssertEqual(url.lastPathComponent, String(index))
                XCTAssertEqual(requestData, Data(["abcd", "efgh", "ij"][index].utf8))
                missing.removeFirst()
            }
            status = 204
        case "/api/v1/media/uploads/batch/complete":
            XCTAssertTrue(["resume.test", "wrong-kind.test"].contains(host ?? ""))
            if host == "resume.test" { XCTAssertTrue(Self.missingParts.withLock { $0.isEmpty }) }
            XCTAssertEqual(request.httpMethod, "POST")
            XCTAssertEqual(requestData, Data("{}".utf8))
            let type = host == "wrong-kind.test" ? "video" : "audio"
            body = #"{"id":"stable-id","type":"\#(type)","origin":"uploaded","timestamp":"2026-01-01T00:00:00Z"}"#
        default: XCTFail("Unexpected upload path \(url.path)")
        }
        let response = HTTPURLResponse(url: url, statusCode: status, httpVersion: nil, headerFields: nil)!
        client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
        if !body.isEmpty { client?.urlProtocol(self, didLoad: Data(body.utf8)) }
        client?.urlProtocolDidFinishLoading(self)
    }

    private func requestBody() -> Data {
        if let body = request.httpBody { return body }
        guard let stream = request.httpBodyStream else { return Data() }
        stream.open()
        defer { stream.close() }
        var bytes = [UInt8](repeating: 0, count: 1_024)
        var data = Data()
        while true {
            let count = stream.read(&bytes, maxLength: bytes.count)
            guard count > 0 else { return data }
            data.append(contentsOf: bytes.prefix(count))
        }
    }

    override func stopLoading() { /* The fixture owns no transport to cancel. */ }
}

private func cancelUploadTask() {
    withUnsafeCurrentTask { $0?.cancel() }
}

final class MediaUploadsTests: XCTestCase {
    private func client(_ host: String) -> MediaClient {
        let config = URLSessionConfiguration.ephemeral
        config.protocolClasses = [PartTransport.self]
        let api = GaiaClient(endpoint: URL(string: "https://\(host)/api/v1")!, session: URLSession(configuration: config)) { _ in
            "fixture"
        }
        return api.media
    }

    private func sample() throws -> PreparedMediaUpload {
        try PreparedMediaUpload(name: "sample.wav", mimeType: "audio/wav", data: Data("abcdefghij".utf8), maximumBytes: 10)
    }

    func testPlaybackCopiesUseTheMediaTypeAndLeaveTheStagedBytesIntact() throws {
        let types = [
            "video/mp4": "mp4", "audio/mp4": "m4a", "audio/mpeg": "mp3",
            "audio/webm": "webm", "audio/wav": "wav", "audio/ogg": "ogg",
        ]
        let data = Data("private recording".utf8)
        for (mimeType, ext) in types {
            let upload = try PreparedMediaUpload(name: "private.txt", mimeType: mimeType, data: data, maximumBytes: data.count)
            let first = try upload.makePlaybackCopy()
            defer { try? FileManager.default.removeItem(at: first) }
            let second = try upload.makePlaybackCopy()
            defer { try? FileManager.default.removeItem(at: second) }
            XCTAssertEqual(first.pathExtension, ext)
            XCTAssertFalse(first.lastPathComponent.contains("private"))
            XCTAssertNotEqual(first, upload.fileURL)
            XCTAssertNotEqual(first, second)
            XCTAssertEqual(try Data(contentsOf: first), data)
            try Data([0]).write(to: first)
            try FileManager.default.removeItem(at: first)
            XCTAssertEqual(try Data(contentsOf: second), data)
            try FileManager.default.removeItem(at: second)
            XCTAssertEqual(try Data(contentsOf: upload.fileURL), data)
        }
    }

    func testUnsupportedManifestIsRejectedBeforeHashingOrNetworking() async throws {
        let upload = try PreparedMediaUpload(name: "test.mp4", mimeType: "video/mp4",
                                             data: Data(repeating: 1, count: 129), maximumBytes: 129)
        for size in [0, 1, 8 * 1024 * 1024 + 1] {
            do {
                _ = try await client("cancel.test").uploadMedia(upload, partBytes: size) { _ in
                    XCTFail("Should reject the configuration before reading any parts")
                }
                XCTFail("Unsupported part size or part count succeeded")
            } catch PreparedMediaUpload.UploadError.partSize { /* This test expects the operation to fail. */ }
        }
    }

    func testResumeAfterReselectSendsOnlyMissingPartsIncludingLastShortChunk() async throws {
        actor Events {
            var steps: [PreparedMediaUpload.Progress] = []
            func record(_ progress: PreparedMediaUpload.Progress) { steps.append(progress) }
        }
        PartTransport.missingParts.withLock { $0 = [1, 2, 0] }
        let media = client("resume.test")
        let initial = try sample()
        let task = Task {
            try await media.uploadMedia(initial, partBytes: 4) { event in
                if case .uploading(completed: 1, total: _) = event { cancelUploadTask() }
            }
        }
        do {
            _ = try await task.value
            XCTFail("Expected to stop after confirming one part")
        } catch is CancellationError { /* Cancellation is the expected outcome. */ }
        XCTAssertEqual(PartTransport.missingParts.withLock { $0 }, [2, 0])

        let received = Events()
        let first = try await media.uploadMedia(sample(), partBytes: 4) { await received.record($0) }
        let steps = await received.steps
        XCTAssertEqual(steps.suffix(3), [.uploading(completed: 1, total: 3), .uploading(completed: 2, total: 3), .finishing])
        let confirmed = try await media.uploadMedia(sample(), partBytes: 4)
        XCTAssertEqual(first.id, "stable-id")
        XCTAssertEqual(first.id, confirmed.id)
    }

    func testCancellationStopsBeforeSendingAnyParts() async throws {
        let media = client("cancel.test")
        let upload = try sample()
        let task = Task {
            try await media.uploadMedia(upload, partBytes: 4) { event in
                if case .uploading = event { cancelUploadTask() }
            }
        }
        do {
            _ = try await task.value
            XCTFail("Canceled upload must stop")
        } catch is CancellationError { /* Cancellation is the expected outcome. */ }
    }

    func testAccountSwitchDuringCredentialLookupStopsBeforeSendingPart() async throws {
        let switched = OSAllocatedUnfairLock(initialState: false)
        let config = URLSessionConfiguration.ephemeral
        config.protocolClasses = [PartTransport.self]
        let api = GaiaClient(endpoint: URL(string: "https://cancel.test/api/v1")!, session: URLSession(configuration: config),
            captureSession: {
                @Sendable func isSwitched() -> Bool { switched.withLock { $0 } }
                let original = isSwitched()
                return {
                    if isSwitched() != original { throw CancellationError() }
                }
            }, bearerToken: { url in
                if url.path.contains("/parts/") { switched.withLock { $0 = true } }
                return switched.withLock { $0 } ? "replacement" : "fixture"
            })
        do {
            _ = try await api.media.uploadMedia(sample(), partBytes: 4)
            XCTFail("A replacement account must not receive the original upload")
        } catch is CancellationError { /* Cancellation is the expected outcome. */ }
        XCTAssertTrue(switched.withLock { $0 })
    }

    func testInvalidPartsAndReceiptsFailClosed() async throws {
        for host in ["unsafe.test", "newline.test", "bad-index.test", "duplicate.test", "wrong-kind.test"] {
            do {
                _ = try await client(host).uploadMedia(sample(), partBytes: 4)
                XCTFail("Unexpected upload success on \(host)")
            } catch NetworkError.invalidResponse { /* The malformed response must be rejected. */ }
        }
        XCTAssertThrowsError(try PreparedMediaUpload(name: "a.wav", mimeType: "audio/wav", data: Data(), maximumBytes: 1))
        XCTAssertThrowsError(try PreparedMediaUpload(name: "a.wav", mimeType: "audio/wav", data: Data([1, 2]), maximumBytes: 1))
    }

    func testExpandedCapabilitiesAndPerRunAudioRange() throws {
        let model = try JSONDecoder().decode(Model.self, from: Data(#"""
            {
              "id": "m", "provider": "p", "inputModalities": ["audio", "video"], "supportsFastMode": true,
              "inputLimits": {
                "maxAudioRecordingSeconds": 120, "maxAudioDurationSeconds": 7200, "audioSegmentSeconds": 900,
                "maxAudioUploadBytes": 268435456, "maxVideoUploadBytes": 1073741824, "uploadPartBytes": 8388608
              },
              "videoUnderstanding": {
                "defaultExecutionMode":"client", "allowedExecutionModes":["client","server"],
                "reviewModes":["auto","full","range"], "maxHostedVideoBytes": 500000000
              }
            }
            """#.utf8))
        XCTAssertEqual(model.supportsFastMode, true)
        XCTAssertEqual(model.inputLimits?.maxAudioRecordingSeconds, 120)
        XCTAssertEqual(model.inputLimits?.maxAudioDurationSeconds, 7_200)
        XCTAssertEqual(model.inputLimits?.audioSegmentSeconds, 900)
        XCTAssertEqual(model.inputLimits?.maxAudioUploadBytes, 268_435_456)
        XCTAssertEqual(model.inputLimits?.maxVideoUploadBytes, 1_073_741_824)
        XCTAssertEqual(model.inputLimits?.uploadPartBytes, 8_388_608)
        XCTAssertEqual(model.videoUnderstanding?.maxHostedVideoBytes, 500_000_000)

        func body(_ range: AudioUnderstandingOptions?, fast: Bool) throws -> [String: Any] {
            let request = CreateRunRequest(conversationId: "c", content: [.init(type: "audio", mediaId: "owned")],
                model: model.id, instructions: nil, tools: nil, providerStreamingEnabled: true,
                audioUnderstanding: range, fastMode: fast)
            let data = try JSONEncoder().encode(request)
            return try XCTUnwrap(JSONSerialization.jsonObject(with: data) as? [String: Any])
        }
        let ordinary = try body(nil, fast: false)
        XCTAssertNil(ordinary["fastMode"])
        XCTAssertNil(ordinary["audioUnderstanding"])
        let configured = try body(.init(startSeconds: 1.25, endSeconds: 14), fast: true)
        XCTAssertEqual(configured["fastMode"] as? Bool, true)
        XCTAssertEqual(configured["content"] as? [[String: String]], [["type": "audio", "mediaId": "owned"]])
        let audio = try XCTUnwrap(configured["audioUnderstanding"] as? [String: Any])
        XCTAssertEqual(audio["review"] as? String, "range")
        XCTAssertEqual(audio["startSeconds"] as? Double, 1.25)
        XCTAssertEqual(audio["endSeconds"] as? Double, 14)
    }
}
