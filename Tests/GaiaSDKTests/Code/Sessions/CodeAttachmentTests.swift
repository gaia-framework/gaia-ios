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
        await assertCodeFailure(.invalidResponse, "Unadvertised delegation mode should be blocked") {
            _ = try await api.create(
                targetId: "calendar", prompt: "Review",
                workspace: .init(delegation: .standard),
                capabilities: catalog, requestId: UUID()
            )
        }

        let voice = CodeSpeech.NewTask(
            targetId: "calendar", model: "camera",
            workspace: .init(delegation: .team)
        )
        let json = try JSONSerialization.jsonObject(with: JSONEncoder().encode(voice)) as? [String: Any]
        XCTAssertEqual(json?["delegation"] as? String, "team")

        let created = try await client("agents").create(
            targetId: "calendar", prompt: "Review",
            workspace: .init(delegation: .team),
            capabilities: catalog, requestId: UUID()
        )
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
            await assertCodeFailure(.unsupportedModel, "Unadvertised media must not be sent") {
                _ = try await api.create(
                    targetId: "calendar", prompt: "Describe",
                    options: .init(model: model),
                    capabilities: catalog, requestId: UUID(), attachments: [file]
                )
            }
        }
    }

    func testIsolatedEditsAreExplicitAndBoundToTargetCapabilities() async throws {
        let api = client("edits")
        let catalog = try await api.capabilities()
        XCTAssertTrue(catalog.allowsAgentEdits(targetID: "calendar", delegation: .team))
        XCTAssertFalse(catalog.allowsAgentEdits(targetID: "calendar", delegation: nil))
        XCTAssertFalse(catalog.allowsAgentEdits(targetID: "unknown", delegation: .team))
        XCTAssertFalse(catalog.allowsAgentEdits(targetID: "local", delegation: .team))
        for (host, enabled) in [("local-edits", true), ("local-only", false)] {
            let local = try await client(host).capabilities()
            XCTAssertEqual(local.allowsAgentEdits(targetID: "local", delegation: .team), enabled)
        }

        let created = try await api.create(
            targetId: "calendar", prompt: "Edit dates",
            workspace: .init(delegation: .team, agentWorkspace: .isolated),
            capabilities: catalog, requestId: UUID()
        )
        XCTAssertEqual(created.agentEdits, true)
        XCTAssertNil(catalog.defaultAgentWorkspace(targetID: "calendar", delegation: .team))
        let shared = try await client("shared").capabilities()
        XCTAssertEqual(shared.defaultAgentWorkspace(targetID: "calendar", delegation: .team), .shared)
        XCTAssertEqual(shared.agentWorkspaces(targetID: "calendar", delegation: .team), [.shared, .isolated])
        XCTAssertNil(shared.defaultAgentWorkspace(targetID: "local", delegation: .team))
        let common = try await client("shared").create(
            targetId: "calendar", prompt: "Edit dates",
            workspace: .init(delegation: .team, agentWorkspace: .shared),
            capabilities: shared, requestId: UUID()
        )
        XCTAssertEqual(common.agentWorkspace, "shared")
        let agent = try XCTUnwrap(created.history?.last?.activity?.agents?.last)
        XCTAssertEqual(agent.workspace, "isolated")
        XCTAssertEqual(agent.integration, "pending")
        XCTAssertEqual(agent.changes?.first?.path, "Calendar.swift")
        XCTAssertEqual(agent.changes?.first?.additions, 3)
        XCTAssertEqual(agent.changes?.first?.deletions, 2)

        let legacy = try await client().capabilities()
        for (target, mode, capabilities) in [
            ("local", CodeDelegation.team, catalog), ("calendar", nil, catalog), ("calendar", .team, legacy)
        ] as [(String, CodeDelegation?, CodeCapabilities)] {
            await assertCodeFailure(.invalidResponse, "Missing permission to edit in parallel.") {
                _ = try await client("no-upload").create(
                    targetId: target, prompt: "Edit dates",
                    workspace: .init(delegation: mode, agentWorkspace: .isolated),
                    capabilities: capabilities, requestId: UUID()
                )
            }
        }

        for mode in [CodeDelegation.team, nil] {
            let voice = CodeSpeech.NewTask(
                targetId: "calendar", model: "camera",
                workspace: .init(delegation: mode, agentWorkspace: .shared)
            )
            let json = try JSONSerialization.jsonObject(with: JSONEncoder().encode(voice)) as? [String: Any]
            XCTAssertEqual(json?["agentEdits"] as? Bool, mode == nil ? nil : true)
            XCTAssertEqual(json?["agentWorkspace"] as? String, mode == nil ? nil : "shared")
        }
    }

    func testTranscriptKeepsItsScopeAndOpaqueCursorForBothCredentials() async throws {
        for paired in [false, true] {
            let api = client("agents", paired: paired)
            let latest = try await api.agentTranscript(sessionID: "calendar", activityID: "turn+4", agentID: "a-1")
            XCTAssertEqual(latest.messages.map(\.role), [.tool, .assistant])
            XCTAssertEqual(latest.messages.map(\.id), ["3", "4"])
            XCTAssertNotNil(latest.messages.first?.timestamp)
            let earlier = try await api.agentTranscript(
                sessionID: "calendar", activityID: "turn+4", agentID: "a-1", before: latest.before)
            XCTAssertEqual(earlier.messages.map(\.role), [.lead, .status])
            XCTAssertNil(earlier.before)
        }
        for host in ["loop", "duplicate"] {
            await assertCodeFailure(.invalidResponse, "The server returned an invalid transcript page.") {
                _ = try await client(host).agentTranscript(
                    sessionID: "calendar", activityID: "turn+4", agentID: "a-1", before: "page+/one")
            }
        }
        await assertCodeFailure(.invalidURL, "Invalid agent ID.") {
            _ = try await client("no-upload").agentTranscript(sessionID: "calendar", activityID: "run", agentID: "../a")
        }
    }

    func testMissingAcknowledgementAndOffsetMismatchFailClosed() async throws {
        let file = try AttachmentProtocol.newFile()
        for scenario in ["offset", "receipt"] {
            let api = client(scenario)
            let catalog = try await api.capabilities()
            await assertCodeFailure(.uploadFailed, "The task must not start after a bad receipt") {
                _ = try await api.create(targetId: "calendar", prompt: "Describe", capabilities: catalog,
                                         requestId: UUID(), attachments: [file])
            }
        }

        await assertCodeFailure(.invalidResponse, "A bad segment should never become playable") {
            _ = try await client("bad-history").attachment(file.metadata, sessionID: "calendar")
        }
    }

    func testHistoryReadHandlesMediaPreparationWithoutResubmitting() async throws {
        let item = try AttachmentProtocol.newFile().metadata
        let file = try await client("preparing").attachment(item, sessionID: "calendar")
        XCTAssertEqual(try Data(contentsOf: file.previewURL), AttachmentProtocol.content)
    }

    func testQuickLookKeepsNamesInSeparatePrivateFoldersAndUsesTheMediaExtension() throws {
        func clip(_ name: String) throws -> CodeAttachmentFile {
            try CodeAttachmentFile(name: name, mimeType: "audio/wav", data: Data([7]))
        }

        var first: CodeAttachmentFile? = try clip("Demo clip.wav")
        let url = try XCTUnwrap(first?.previewURL)
        let second = try clip("Demo clip.wav")
        let folder = url.deletingLastPathComponent()
        let manager = FileManager.default
        XCTAssertEqual(url.lastPathComponent, "Demo clip.wav")
        XCTAssertNotEqual(url, second.previewURL)
        XCTAssertEqual(try manager.attributesOfItem(atPath: folder.path)[.posixPermissions] as? Int, 0o700)
        XCTAssertEqual(try clip("Demo clip.exe").previewURL.lastPathComponent, "Demo clip.wav")
        XCTAssertEqual(try clip(String(repeating: "🌼", count: 90)).previewURL.lastPathComponent, "Audio.wav")
        XCTAssertEqual(try clip(".hidden").previewURL.lastPathComponent, "Audio.wav")

        first = nil
        XCTAssertFalse(manager.fileExists(atPath: folder.path))
        XCTAssertEqual(try Data(contentsOf: second.previewURL), Data([7]))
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

    override class func canInit(with _: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
    override func stopLoading() { /* The fixture replies synchronously. */ }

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
                "enabled": true, "version": 1, "canCreate": true, "canReview": true,
                "targets": [
                    ["id": "calendar", "name": "Calendar", "branch": "main", "host": "Managed"],
                    ["id": "local", "name": "Checkout", "branch": "main", "host": "Local", "local": true]
                ] as [[String: Any]],
                "agentEdits": ["edits.invalid", "local-edits.invalid", "shared.invalid"].contains(url.host ?? ""),
                "sharedAgentEdits": url.host == "shared.invalid",
                "localAgentEdits": url.host == "local-edits.invalid" || url.host == "local-only.invalid",
                "model": "camera", "models": ["camera", "legacy"], "delegationModes": ["team", "future", "team"],
                "mediaInputs": ["camera": ["image", "audio", "video", "unknown"], "legacy": []]
            ]
        }
        XCTAssertNotEqual(url.host, "no-upload.invalid")
        if url.path == CodeTestServer.route("sessions/calendar/agents/a-1") {
            XCTAssertEqual(request.httpMethod, "GET")
            let query = URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems
            XCTAssertEqual(query?.first?.value, "turn+4")
            XCTAssertEqual(query?.first?.name, "activity")
            XCTAssertTrue(url.absoluteString.contains("turn%2B4"))
            let earlier = query?.count == 2
            if earlier {
                XCTAssertEqual(query?.last?.name, "before")
                XCTAssertEqual(query?.last?.value, "page+/one")
                XCTAssertTrue(url.absoluteString.contains("page%2B"))
            }
            let date = "2026-12-26T00:00:00Z"
            let ids = earlier ? ["1", url.host == "duplicate.invalid" ? "1" : "2"] : ["3", "4"]
            let roles = earlier ? ["lead", "status"] : ["tool", "assistant"]
            let messages = zip(ids, roles).map { ["id": $0, "role": $1, "text": "Calendar", "at": date] }
            var page: [String: Any] = ["messages": messages]
            if !earlier || url.host == "loop.invalid" { page["before"] = "page+/one" }
            return page
        }
        if request.httpMethod == "GET" {
            XCTAssertTrue(url.path.hasPrefix(CodeTestServer.route("sessions/calendar/attachments/")))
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
        if ["agents.invalid", "edits.invalid", "shared.invalid"].contains(url.host ?? "") {
            XCTAssertEqual(body["delegation"] as? String, "team")
            let edits = url.host != "agents.invalid"
            let workspace = url.host == "shared.invalid" ? "shared" : "isolated"
            XCTAssertEqual(body["agentEdits"] as? Bool, edits ? true : nil)
            XCTAssertEqual(body["agentWorkspace"] as? String, edits ? workspace : nil)
            XCTAssertNil(body["attachmentIds"])
            let date = "2026-12-26T00:00:00Z"
            let activity: [String: Any] = [
                "id": "run", "startedAt": date, "status": "running", "entries": [],
                "agents": [
                    ["id": "a", "name": "Audit", "task": "Check dates", "model": "camera", "status": "running",
                     "updatedAt": date, "context": ["windowTokens": 1200, "inputTokens": 250,
                        "usableTokens": 1000, "reservedOutputTokens": 200, "accuracy": "measured", "at": date]],
                    ["id": "b", "name": "Tests", "task": "Check coverage", "model": "camera",
                     "workspace": "isolated", "integration": "pending",
                     "changes": [["path": "Calendar.swift", "additions": 3, "deletions": 2]],
                     "status": "completed", "updatedAt": date, "summary": "Dates match"]
                ] as [[String: Any]]
            ]
            return [
                "id": "calendar", "title": "Review", "repository": "Calendar", "host": "QA", "branch": "main",
                "model": "camera", "updatedAt": date, "state": "running", "attempt": "active", "version": 1,
                "delegation": "team", "agentEdits": edits, "agentWorkspace": workspace, "history": [["activity": activity]]
            ]
        }
        if url.lastPathComponent == "attachments" {
            XCTAssertEqual(url.path, CodeTestServer.route("attachments"))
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
        XCTAssertNil(body["agentEdits"])
        XCTAssertNil(body["agentWorkspace"])
        let ids = try XCTUnwrap(body["attachmentIds"] as? [String])
        XCTAssertEqual(ids.count, 1)
        XCTAssertNil(body["data"])
        let media: [String: Any] = [
            "id": try XCTUnwrap(ids.first), "name": "Photo.png", "mimeType": "image/png", "size": bytes.count
        ]
        var result: [String: Any] = [
            "id": "calendar", "targetId": "calendar", "title": "Review",
            "repository": "Calendar", "host": "QA", "branch": "main",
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
