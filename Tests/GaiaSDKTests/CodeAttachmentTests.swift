import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif
import XCTest
@testable import GaiaSDK

final class CodeAttachmentTests: XCTestCase {
    private func client(_ route: String = "accept", paired: Bool = true) -> CodeSessionsClient {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.protocolClasses = [AttachmentProtocol.self]
        let api = GaiaClient(endpoint: URL(string: "https://\(route).invalid/api/v1")!,
                             session: URLSession(configuration: configuration)) { _ in "synthetic" }
        return CodeSessionsClient(api: api, isPaired: paired)
    }

    func testMediaRoutesAndAuthenticatedHistoryForBothGrants() async throws {
        for paired in [false, true] {
            let api = client(paired: paired)
            let catalog = try await api.capabilities()
            XCTAssertTrue(catalog.offersMedia)
            XCTAssertEqual(catalog.attachmentKinds(for: "camera"), [.image, .audio, .video])
            XCTAssertTrue(catalog.attachmentKinds(for: "unknown").isEmpty)

            let file = try AttachmentProtocol.newFile()
            let created = try await api.create(targetId: "calendar", prompt: "Describe", capabilities: catalog,
                                               requestId: UUID(), attachments: [file])
            let stored = try XCTUnwrap(created.history?.last?.attachments?.first)
            XCTAssertEqual(stored, file.metadata)
            let retrieved = try await api.attachment(stored, sessionID: created.id)
            XCTAssertEqual(try Data(contentsOf: retrieved.previewURL), AttachmentProtocol.content)

            let running = try await api.turn(created, prompt: "Compare", capabilities: catalog,
                                             requestId: UUID(), attachments: [file])
            XCTAssertEqual(running.history?.last?.attachments, [file.metadata])
            let queued = try await api.queue(running, prompt: "Describe later", capabilities: catalog,
                                             requestId: UUID(), attachments: [file])
            XCTAssertEqual(queued.queuedAttachments, [file.metadata])
        }
    }

    func testDelegationIsOptInAndRequiresACapability() async throws {
        let api = client("no-upload")
        let catalog = try await api.capabilities()
        XCTAssertEqual(catalog.supportedDelegation, [.team])
        do {
            _ = try await api.create(targetId: "calendar", prompt: "Review", capabilities: catalog,
                                     requestId: UUID(), delegation: .standard)
            XCTFail("Unadvertised delegation mode should be blocked")
        } catch NetworkError.invalidResponse {}

        let voice = CodeSpeech.NewTask(targetId: "calendar", model: "camera", delegation: .team)
        let json = try JSONSerialization.jsonObject(with: JSONEncoder().encode(voice)) as? [String: Any]
        XCTAssertEqual(json?["delegation"] as? String, "team")

        let created = try await client("agents").create(targetId: "calendar", prompt: "Review",
                                                        capabilities: catalog, requestId: UUID(), delegation: .team)
        XCTAssertEqual(created.delegation, "team")
        let activity = try XCTUnwrap(created.history?.last?.activity)
        let agents = try XCTUnwrap(activity.agents)
        XCTAssertEqual(agents.map(\.active), [true, false])
        XCTAssertEqual(agents.last?.summary, "Dates match")
        XCTAssertNotNil(agents.first?.timestamp)
        XCTAssertEqual(agents.first?.context?.percentage, "25%")
        XCTAssertNil(activity.latestContext)
    }

    func testUnsupportedInputsFailBeforeOpeningAnUpload() async throws {
        let api = client("no-upload")
        let catalog = try await api.capabilities()
        let file = try AttachmentProtocol.newFile()
        for model in ["legacy", "unknown"] {
            do {
                _ = try await api.create(targetId: "calendar", prompt: "Describe", model: model,
                                         capabilities: catalog, requestId: UUID(), attachments: [file])
                XCTFail("Unadvertised media must not be sent")
            } catch CodeAttachmentError.unsupportedModel {}
        }
    }

    func testMissingAcknowledgementAndOffsetMismatchFailClosed() async throws {
        let file = try AttachmentProtocol.newFile()
        for scenario in ["offset", "receipt"] {
            let api = client(scenario)
            let catalog = try await api.capabilities()
            do {
                _ = try await api.create(targetId: "calendar", prompt: "Describe", capabilities: catalog,
                                         requestId: UUID(), attachments: [file])
                XCTFail("The task must not start after a bad receipt")
            } catch CodeAttachmentError.uploadFailed {}
        }

        do {
            _ = try await client("bad-history").attachment(file.metadata, sessionID: "calendar")
            XCTFail("A bad segment should never become playable")
        } catch NetworkError.invalidResponse {}
    }

    func testHistoryReadHandlesMediaPreparationWithoutResubmitting() async throws {
        let item = try AttachmentProtocol.newFile().metadata
        let file = try await client("preparing").attachment(item, sessionID: "calendar")
        XCTAssertEqual(try Data(contentsOf: file.previewURL), AttachmentProtocol.content)
    }

    func testFilenamesByteCapsDuplicateIDsAndTemporaryFileOwnership() throws {
        for name in ["", "folder/image.png", "a\\b", "..", "x\ny", String(repeating: "🌼", count: 91)] {
            XCTAssertThrowsError(try CodeAttachmentFile(name: name, mimeType: "image/png", data: Data([7])))
        }
        XCTAssertThrowsError(try CodeAttachmentFile(name: "empty.png", mimeType: "image/png", data: Data()))
        XCTAssertThrowsError(try CodeAttachmentFile(name: "note.txt", mimeType: "text/plain", data: Data([1])))
        var file: CodeAttachmentFile? = try AttachmentProtocol.newFile()
        let url = try XCTUnwrap(file?.previewURL)
        let metadata = try XCTUnwrap(file?.metadata)
        XCTAssertThrowsError(try CodeAttachment.validate([metadata, metadata], supported: [.image]))
        XCTAssertThrowsError(try CodeAttachment.validate(Array(repeating: metadata, count: 21), supported: [.image]))
        let movie = CodeAttachment(id: UUID().uuidString.lowercased(), name: "camera.mp4", mimeType: "video/mp4",
                                   size: CodeAttachment.maximumTotalBytes)
        XCTAssertThrowsError(try CodeAttachment.validate([movie, metadata], supported: [.image, .video]))
        file = nil
        XCTAssertFalse(FileManager.default.fileExists(atPath: url.path))
    }
}

private final class AttachmentProtocol: URLProtocol {
    static let content = Data(repeating: 7, count: 196_608) + Data([1, 2, 3, 4])
    private static let lock = NSLock()
    private static var pending = Set<URL>()

    private static func firstRead(_ url: URL) -> Bool {
        lock.lock()
        defer { lock.unlock() }
        return pending.insert(url).inserted
    }

    static func newFile() throws -> CodeAttachmentFile {
        try CodeAttachmentFile(name: "Photo.png", mimeType: "image/png", data: content)
    }

    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
    override func stopLoading() {}

    override func startLoading() {
        do {
            let url = try XCTUnwrap(request.url)
            XCTAssertEqual(request.value(forHTTPHeaderField: "Authorization"), "Bearer synthetic")
            let preparing = url.host == "preparing.invalid" && url.query == "offset=0" && Self.firstRead(url)
            let result = preparing ? ["error": "Attachment is still being prepared."] : try reply(url)
            let data = try JSONSerialization.data(withJSONObject: result)
            let response = try XCTUnwrap(HTTPURLResponse(url: url, statusCode: preparing ? 409 : 200,
                                                         httpVersion: nil, headerFields: nil))
            client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
            client?.urlProtocol(self, didLoad: data)
            client?.urlProtocolDidFinishLoading(self)
        } catch {
            client?.urlProtocol(self, didFailWithError: error)
        }
    }

    private func body() throws -> [String: Any] {
        var data = request.httpBody ?? Data()
        if data.isEmpty, let stream = request.httpBodyStream {
            stream.open()
            defer { stream.close() }
            var buffer = [UInt8](repeating: 0, count: 8192)
            while true {
                let count = stream.read(&buffer, maxLength: 8192)
                guard count > 0 else { break }
                data.append(contentsOf: buffer.prefix(count))
            }
        }
        return try XCTUnwrap(try JSONSerialization.jsonObject(with: data) as? [String: Any])
    }

    private func reply(_ url: URL) throws -> [String: Any] {
        let bytes = Self.content
        if url.lastPathComponent == "capabilities" {
            return [
                "enabled": true, "version": 1, "canCreate": true, "canReview": true, "targets": [],
                "model": "camera", "models": ["camera", "legacy"], "delegationModes": ["team", "future", "team"],
                "mediaInputs": ["camera": ["image", "audio", "video", "unknown"], "legacy": []]
            ]
        }
        XCTAssertNotEqual(url.host, "no-upload.invalid")
        if request.httpMethod == "GET" {
            XCTAssertTrue(url.path.hasPrefix("/api/v1/code/sessions/calendar/attachments/"))
            let item = URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems?.first
            XCTAssertEqual(item?.name, "offset")
            let start = try XCTUnwrap(item?.value.flatMap(Int.init))
            let end = min(start + 196_608, bytes.count)
            return [
                "data": bytes[start..<end].base64EncodedString(), "done": end == bytes.count,
                "offset": url.host == "bad-history.invalid" ? start : end
            ]
        }

        let body = try body()
        if url.host == "agents.invalid" {
            XCTAssertEqual(body["delegation"] as? String, "team")
            XCTAssertNil(body["attachmentIds"])
            let date = "2026-12-26T00:00:00Z"
            let activity: [String: Any] = [
                "id": "run", "startedAt": date, "status": "running", "entries": [],
                "agents": [
                    ["id": "a", "name": "Audit", "task": "Check dates", "model": "camera", "status": "running",
                     "updatedAt": date, "context": ["windowTokens": 1200, "inputTokens": 250,
                        "usableTokens": 1000, "reservedOutputTokens": 200, "accuracy": "measured", "at": date]],
                    ["id": "b", "name": "Tests", "task": "Check coverage", "model": "camera",
                     "status": "completed", "updatedAt": date, "summary": "Dates match"]
                ] as [[String: Any]]
            ]
            return [
                "id": "calendar", "title": "Review", "repository": "Calendar", "host": "QA", "branch": "main",
                "model": "camera", "updatedAt": date, "state": "running", "attempt": "active", "version": 1,
                "delegation": "team", "history": [["activity": activity]]
            ]
        }
        if url.lastPathComponent == "attachments" {
            XCTAssertEqual(url.path, "/api/v1/code/attachments")
            let offset = try XCTUnwrap(body["offset"] as? Int)
            let chunk = try XCTUnwrap(Data(base64Encoded: try XCTUnwrap(body["data"] as? String)))
            let end = offset + chunk.count
            XCTAssertEqual(chunk.count, min(196_608, bytes.count - offset))
            XCTAssertEqual(chunk, bytes[offset..<end])
            var result: [String: Any] = ["offset": url.host == "offset.invalid" ? 0 : end]
            if end == bytes.count && url.host != "receipt.invalid" {
                result["attachment"] = body.filter { !["offset", "data"].contains($0.key) }
            }
            return result
        }

        XCTAssertEqual(url.host, "accept.invalid")
        XCTAssertNil(body["delegation"])
        let ids = try XCTUnwrap(body["attachmentIds"] as? [String])
        XCTAssertEqual(ids.count, 1)
        XCTAssertNil(body["data"])
        let media: [String: Any] = [
            "id": try XCTUnwrap(ids.first), "name": "Photo.png", "mimeType": "image/png", "size": bytes.count
        ]
        var result: [String: Any] = [
            "id": "calendar", "title": "Review", "repository": "Calendar", "host": "QA", "branch": "main",
            "model": "camera", "updatedAt": "2026-12-26T00:00:00Z", "state": "running", "attempt": "active",
            "version": (body["version"] as? Int ?? 0) + 1
        ]
        if url.lastPathComponent == "queue" {
            result["queuedPrompt"] = body["prompt"]
            result["queuedAttachments"] = [media]
        } else {
            if url.lastPathComponent == "sessions" { result["state"] = "review" }
            result["history"] = [["prompt": "Describe", "attachments": [media]]]
        }
        return result
    }
}
