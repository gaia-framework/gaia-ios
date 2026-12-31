import Foundation
import GaiaSDK
import XCTest

private final class BackendFixture: URLProtocol {
    override class func canInit(with _: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }

    private func chatUpdateBody() throws -> [String: String] {
        XCTAssertEqual(request.value(forHTTPHeaderField: "Content-Type"), "application/json")
        var data = request.httpBody ?? Data()
        if let stream = request.httpBodyStream {
            stream.open()
            defer { stream.close() }
            var buffer = [UInt8](repeating: 0, count: 256)
            while true {
                let count = stream.read(&buffer, maxLength: buffer.count)
                if count <= 0 { break }
                data.append(contentsOf: buffer.prefix(count))
            }
        }
        return try JSONDecoder().decode([String: String].self, from: data)
    }

    override func startLoading() {
        guard let url = request.url else { return XCTFail("Missing fixture URL") }
        let status: Int
        let body: String
        let watcher = #"{"id":"watch-42","name":"Workbench","instruction":"Report a cold reading","status":"active","observe":{"kind":"device_event","eventType":"sensor.temperature.reading","streamKey":"bench"},"repeat":"ongoing"}"#
        switch (request.httpMethod, request.value(forHTTPHeaderField: "Authorization"), url.path) {
        case ("PATCH", "Bearer fixture", "/api/v1/conversations/model-fixture/model"):
            XCTAssertEqual(try chatUpdateBody(), ["model": "provider/chosen"])
            (status, body) = (200, #"{"message":"Conversation model updated successfully"}"#)
        case ("PUT", "Bearer fixture", _) where ["notes?#", "clear"].contains(url.lastPathComponent):
            XCTAssertEqual(url.pathComponents, ["/", "api", "v1", "conversations", url.lastPathComponent])
            XCTAssertNil(url.query)
            XCTAssertNil(url.fragment)
            XCTAssertEqual(request.value(forHTTPHeaderField: "Cache-Control"), "no-cache, no-store, max-age=0")
            XCTAssertEqual(request.value(forHTTPHeaderField: "Pragma"), "no-cache")
            let expected = url.lastPathComponent == "clear" ? "" : "Use short lines.\nKeep café."
            XCTAssertEqual(try chatUpdateBody(), ["instructions": expected])
            (status, body) = (200, #"{"message":"Conversation updated successfully"}"#)
        case ("POST", "Bearer fixture", "/api/v1/embeddings"):
            (status, body) = (201, #"{"embeddings":[{"id":"v","text":"hello","embedding":[0.1],"dimension":1.5,"createdAt":"2026-11-29T00:00:00Z","updatedAt":"2026-11-29T00:00:00Z"}]}"#)
        case ("POST", "Bearer fixture", "/api/v1/embeddings/search"):
            (status, body) = (200, #"[{"text":"hello","score":0.9,"embedding":[0.1,0.2]}]"#)
        case ("GET", "Bearer fixture", "/api/v1/embeddings/documents"):
            XCTAssertEqual(URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems?.last,
                           URLQueryItem(name: "projectId", value: "personal"))
            (status, body) = (200, #"{"items":[],"hasMore":false}"#)
        case ("POST", "Bearer fixture", "/api/v1/embeddings/documents"):
            XCTAssertTrue(request.value(forHTTPHeaderField: "Content-Type")?.hasPrefix("multipart/form-data; boundary=") == true)
            (status, body) = (202, #"{"id":"accepted"}"#)
        case ("GET", nil, "/api/v1/auth/capabilities"), ("POST", nil, "/api/v1/auth/google/challenges"),
             ("POST", nil, "/api/v1/oauth/token"):
            XCTAssertNil(request.value(forHTTPHeaderField: "x-api-key"))
            (status, body) = (200, "{}")
        case ("GET", nil, "/api/v1/projects"):
            XCTAssertEqual(request.value(forHTTPHeaderField: "x-api-key"), "fixture-key")
            (status, body) = (200, "[]")
        case ("GET", "Bearer fixture", "/api/v1/computers"):
            let query = URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems ?? []
            let cursor = query.first { $0.name == "cursor" }?.value
            switch query.first(where: { $0.name == "limit" })?.value {
            case "100":
                (status, body) = (200, cursor == nil ? #"{"computers":[],"nextCursor":"next"}"# : #"{"computers":[]}"#)
            case "1":
                (status, body) = (200, #"{"computers":[],"personalProfile":{"id":"profile","location":"eastus"}}"#)
            default:
                XCTAssertEqual(query, [URLQueryItem(name: "conversationId", value: "c"), URLQueryItem(name: "cursor", value: "next"), URLQueryItem(name: "limit", value: "2")])
                (status, body) = (200, #"{"computers":[],"nextCursor":"another"}"#)
            }
        case ("POST", "Bearer fixture", "/api/v1/computers"):
            (status, body) = (201, #"{"id":"new","userId":"owner","name":"QA","status":"ready","createdAt":"today","placement":{"profileId":"p","provider":"docker"}}"#)
        case ("GET", "Bearer fixture", "/api/v1/computers/new/workspaces"):
            (status, body) = (200, #"{"workspaces":[{"id":"w","status":"completed","startedAt":"then","finishedAt":"now","placement":{"profileId":"p","provider":"docker"}}]}"#)
        case ("GET", "Bearer fixture", "/api/v1/projects"):
            (status, body) = (200, "[]")
        case ("GET", "Bearer fixture", "/api/v1/runs/fixture/result"):
            (status, body) = (200, #"{"status":"failed","error":"stopped"}"#)
        case ("GET", "Bearer fixture", "/api/v1/voice/models"):
            (status, body) = (404, "{}")
        case ("GET", "Bearer fixture", "/api/v1/realtime/providers"):
            (status, body) = (200, #"{"providers":[]}"#)
        case ("GET", "Bearer fixture", "/api/v1/watchers"):
            (status, body) = (200, "{\"watchers\":[\(watcher)]}")
        case ("POST", "Bearer fixture", "/api/v1/watchers"), ("PATCH", "Bearer fixture", "/api/v1/watchers/watch-42"),
             ("GET", "Bearer fixture", "/api/v1/watchers/watch-42"):
            (status, body) = (200, "{\"watcher\":\(watcher)}")
        case ("GET", "Bearer fixture", "/api/v1/watchers/watch-42/checks"):
            (status, body) = (200, #"{"checks":[{"id":"check","status":"completed","scheduledAt":"2026-12-06T12:00:00Z","decision":"insufficient_evidence","gapStartedAt":"2026-12-06T11:55:00Z","gapEndedAt":"2026-12-06T12:00:00Z"}]}"#)
        case ("POST", "Bearer fixture", "/api/v1/watchers/watch-42/pause"), ("POST", "Bearer fixture", "/api/v1/watchers/watch-42/resume"),
             ("DELETE", "Bearer fixture", "/api/v1/watchers/watch-42"):
            (status, body) = (204, "")
        case ("GET", "Bearer fixture", "/api/v1/auth/totp/status"):
            (status, body) = (200, #"{"enabled":true,"enrolled":false,"backupCodesEnabled":true,"backupCodesRemaining":0}"#)
        case ("GET", "Bearer fixture", "/api/v1/voices"):
            (status, body) = (200, #"{"platforms":[{"name":"test","voices":[{"name":"voice"}]}]}"#)
        case ("GET", "Bearer fixture", "/api/v1/memories"):
            (status, body) = (200, #"{"memories":[],"nextCursor":"again"}"#)
        case ("GET", "Bearer fixture", "/api/v1/workspaces/runs/ws/gui/control"):
            let query = URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems
            XCTAssertEqual(query, [URLQueryItem(name: "viewId", value: "v"), URLQueryItem(name: "generation", value: "1"),
                                   URLQueryItem(name: "parentRunId", value: "parent")])
            (status, body) = (200, #"{"workspaceId":"ws","parentRunId":"parent","generation":1}"#)
        default:
            (status, body) = (403, "{}")
        }
        let response = HTTPURLResponse(url: url, statusCode: status, httpVersion: nil, headerFields: nil)!
        client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
        client?.urlProtocol(self, didLoad: Data(body.utf8))
        client?.urlProtocolDidFinishLoading(self)
    }
    override func stopLoading() { /* The fixture owns no transport to cancel. */ }
}

final class GaiaSDKTests: XCTestCase {
    private let endpoint = URL(string: "https://gaia.example/api/v1")!

    private func client(verify: @escaping @Sendable () throws -> Void = { /* This fixture does not observe the callback. */ }) -> GaiaClient {
        let config = URLSessionConfiguration.ephemeral
        config.protocolClasses = [BackendFixture.self]
        return GaiaClient(
            endpoint: endpoint, session: URLSession(configuration: config),
            captureSession: { verify }, bearerToken: { _ in "fixture" })
    }

    func testContractOperationsUseTheSelectedServerAndAuthentication() async throws {
        let gaia = client()
        let (_, response) = try await gaia.perform(.authGetCapabilities)
        XCTAssertEqual(response.statusCode, 200)
        let (data, _) = try await gaia.perform(.listProjects)
        XCTAssertEqual(try gaia.decode([GaiaProject].self, from: data).count, 0)
        let head = try GaiaOperation.headKnowledgeDocument(id: "a? b#c")
        XCTAssertEqual(head.method, .HEAD)
        XCTAssertEqual(head.path, "/embeddings/documents/a%3F%20b%23c/content")
        XCTAssertThrowsError(try GaiaOperation.headKnowledgeDocument(id: "../other"))
    }

    func testWatcherManagementAndExpiredEventReceipt() async throws {
        let service = WatchersService(apiClient: client())
        let items = try await service.list()
        XCTAssertEqual(items.first?.source, "sensor.temperature.reading · bench")
        let created = try await service.save(id: nil, body: ["instruction": .string("Report a cold reading")])
        _ = try await service.save(id: created.id, body: ["name": .string("Workbench")])
        let fetched = try await service.get(id: created.id)
        XCTAssertEqual(fetched.id, created.id)
        let checks = try await service.history(id: created.id)
        XCTAssertEqual(checks.first?.decision, "insufficient_evidence")
        XCTAssertNotNil(checks.first?.gapStartedAt)
        for operation in [WatchersService.Operation.pause, .resume, .delete] {
            try await service.operate(id: created.id, operation: operation)
        }
    }

    func testUpdatingChatModelPatchesOnlyTheModel() async throws {
        try await client().conversations.updateChatModel(chatId: "model-fixture", model: "provider/chosen")
    }

    func testUpdatingChatInstructionsOnlySendsInstructionsAndAllowsClearing() async throws {
        let chats = client().conversations
        try await chats.updateChatInstructions(chatId: "notes?#", instructions: "Use short lines.\nKeep café.")
        try await chats.updateChatInstructions(chatId: "clear", instructions: "")
    }

    func testUpdatingChatInstructionsRejectsPathSegments() async throws {
        do {
            try await client().conversations.updateChatInstructions(chatId: "first/second", instructions: "No change")
            XCTFail("An identifier must stay within the requested conversation.")
        } catch NetworkError.invalidURL { /* The SDK must reject a multi-segment ID before sending. */ }
    }

    func testContractCredentialAlternatives() async throws {
        let config = URLSessionConfiguration.ephemeral
        config.protocolClasses = [BackendFixture.self]
        let keyOnly = GaiaClient(endpoint: endpoint, apiKey: "fixture-key", session: URLSession(configuration: config))
        _ = try await keyOnly.perform(.listProjects)
        _ = try await keyOnly.perform(.authCreateGoogleChallenge)
        _ = try await keyOnly.perform(.oauthExchangeToken)
        _ = try await keyOnly.perform(.authGetCapabilities)
        do {
            _ = try await keyOnly.perform(.authCreateIdentityLinkToken)
            XCTFail("Hosted linking requires a human session")
        } catch NetworkError.missingBearerToken { /* Unauthenticated requests must fail. */ }
        let signedOut = GaiaClient(endpoint: endpoint, apiKey: "fixture-key", bearerToken: { _ in nil })
        do {
            _ = try await signedOut.perform(.listProjects)
            XCTFail("A signed-out user session must not fall back to a configured API key")
        } catch NetworkError.missingBearerToken { /* Unauthenticated requests must fail. */ }
    }

    func testAggregatedInventoryAndPersonalComputer() async throws {
        let computers = client().computers
        let inventory = try await computers.inventory()
        XCTAssertNil(inventory.nextCursor)
        let computer = try await computers.personal()
        XCTAssertEqual(computer.id, "new")
    }

    func testComputerResultsAndPagination() async throws {
        let computers = client().computers
        let page = try await computers.list(conversation: "c", cursor: "next", limit: 2)
        XCTAssertEqual(page.nextCursor, "another")
        let computer = try await computers.createComputer(name: "QA")
        XCTAssertEqual(computer.id, "new")
        XCTAssertEqual(computer.createdAt, "today")
        let workspaces = try await computers.workspaces(computerId: computer.id)
        let workspace = try XCTUnwrap(workspaces.workspaces.first)
        XCTAssertEqual(workspace.startedAt, "then")
        XCTAssertEqual(workspace.finishedAt, "now")
        XCTAssertEqual(workspace.placement?.provider, "docker")
    }

    func testEmbeddingSearchDocumentScopeAndDurableUploadID() async throws {
        let embeddings = client().embeddings
        let vectors = try await embeddings.create(text: "hello")
        XCTAssertEqual(vectors.first?.dimension, 1.5)
        let matches = try await embeddings.search(query: "hello", k: 1)
        XCTAssertEqual(matches.first?.embedding, [0.1, 0.2])
        let page = try await embeddings.documents(scope: .personal)
        XCTAssertFalse(page.hasMore)
        let accepted = try await embeddings.uploadDocument(Data("hello".utf8), fileName: "example.txt", requestId: "r")
        XCTAssertEqual(accepted, "accepted")
    }

    func testProjectsUseSelectedEndpointAndCredential() async throws {
        let projects = try await client().projects.list()
        XCTAssertTrue(projects.isEmpty)
    }

    func testLegacyRunResultKeepsRunIdentityAndError() async throws {
        let result = try await client().runs.getRunResult("fixture")
        XCTAssertEqual(result.runId, "fixture")
        XCTAssertEqual(result.status, "failed")
        XCTAssertEqual(result.errorMessage, "stopped")
    }

    func testVoiceCatalogFallsBackToLegacyProviders() async throws {
        let models = try await client().voice.models()
        XCTAssertTrue(models.isEmpty)
    }

    func testChangedSessionRejectsEvenSuccessfulResponse() async throws {
        struct Obsolete: Error {}
        do {
            _ = try await client(verify: { throw Obsolete() }).projects.list()
            XCTFail("Discard the previous session's data")
        } catch is Obsolete { /* This test expects the operation to fail. */ }
    }

    func testAccountAccessDesktopAndSpeechClientsUseSelectedDeployment() async throws {
        let api = client()
        let status = try await api.accountAccess.getTotpStatus()
        XCTAssertTrue(status.enabled)
        XCTAssertFalse(status.enrolled)
        let voices = try await api.speech.voices()
        XCTAssertEqual(voices.first?.provider, "test")
        let view = DesktopViewBinding(viewId: "v", generation: 1, parentRunId: "parent")
        let authority = try await api.computers.desktopControl("ws", view: view)
        XCTAssertEqual(authority.parentRunId, view.parentRunId)
    }

    func testProjectMemoriesRejectRepeatedCursor() async throws {
        let project = GaiaProject(id: "p", name: "Fixture", instructions: nil, revision: 1,
                                  pinned: false, memoryMode: "default", defaultAssistantId: nil)
        do {
            _ = try await client().projects.memories(project)
            XCTFail("Expected repeated cursor to end pagination")
        } catch NetworkError.invalidResponse { /* The malformed response must be rejected. */ }
    }

    func testInvalidRouteDoesNotAskForCredentials() {
        let api = GaiaClient(endpoint: endpoint) { _ in
            XCTFail("Unexpected token lookup")
            return nil
        }
        for path in ["https://other.example/private", "//other.example/private", "/../other-service", "/%2e%2e/other-service"] {
            XCTAssertThrowsError(
                try api.buildRequest(
                    path, method: .GET, queryItems: [], body: nil,
                    headers: [:], requiresAuth: true))
        }
    }

    func testComputerIDsAndJSONAreUsableOutsideAppModule() throws {
        let api = client()
        XCTAssertThrowsError(try api.computers.segment(".."))
        XCTAssertEqual(try api.computers.segment("desktop 1"), "desktop%201")
        let value = JSONValue.object(["enabled": .bool(true)])
        XCTAssertEqual(try api.decode(JSONValue.self, from: api.encode(value)), value)
    }
}
