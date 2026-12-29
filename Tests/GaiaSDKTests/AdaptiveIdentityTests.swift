import Foundation
import GaiaSDK
import XCTest

final class AdaptiveIdentityTests: XCTestCase {
    private func client() -> GaiaClient {
        let config = URLSessionConfiguration.ephemeral
        config.protocolClasses = [IdentityTransport.self]
        return GaiaClient(endpoint: URL(string: "https://identity.test/api/v1")!,
                          session: URLSession(configuration: config)) { _ in "test-owner" }
    }

    func testBothOwnersJournalProfileAndRevisions() async throws {
        let service = client().adaptiveIdentity
        for owner: AdaptiveIdentityOwner in [.builtIn, .assistant("atlas")] {
            let settings = try await service.settings(for: owner)
            XCTAssertEqual(settings.mode, .use)
            XCTAssertEqual(settings.historyEnabled, true)
            XCTAssertEqual(settings.conversationLearningEnabled, false)
            XCTAssertEqual(settings.reflectionConfigured, true)
            XCTAssertEqual(settings.shadow, false)
            XCTAssertEqual(settings.worker?.status, .stale)
            XCTAssertEqual(settings.worker?.oldestPendingAgeMs, 120_000)
            XCTAssertNil(settings.worker?.lastSeenAt)
            XCTAssertEqual(settings.voiceRoutes?.managed.learnsFromFinalSpeech, true)
            XCTAssertEqual(settings.voiceRoutes?.gateway.selfMemoryTools, false)
            XCTAssertEqual(settings.voiceRoutes?.direct.learnsFromFinalSpeech, false)
            let changed = try await service.setMode(.learn, for: owner, revision: settings.revision)
            XCTAssertEqual(changed.mode, .learn)
            let page = try await service.journal(for: owner, query: "long pauses", kind: .reflection,
                                                 projectId: "voices", cursor: "page2", limit: 10,
                                                 author: .identity, from: Date(timeIntervalSince1970: 0),
                                                 to: Date(timeIntervalSince1970: 86_400), status: .active)
            let entry = try XCTUnwrap(page.entries.first)
            XCTAssertEqual(entry.kind, .reflection)
            XCTAssertEqual(entry.projectId, "voices")
            let profile = try await service.profile(for: owner, projectId: "voices")
            XCTAssertEqual(profile.first?.id, entry.id)
            let detail = try await service.detail(for: owner, entryId: entry.id)
            XCTAssertEqual(detail.actions.first?.functionName, "tune_voice")
            XCTAssertEqual(detail.related.first?.entry.id, entry.id)
            let history = try await service.changes(for: owner, projectId: "voices", cursor: "after")
            XCTAssertEqual(history.entries.first?.id, entry.id)
            XCTAssertEqual(history.entries.first?.previousContent, "Short pauses.")
            XCTAssertEqual(history.entries.first?.causeEntryId, "source")
            if case .assistant(let id) = owner {
                let copy = try await service.shareLesson(entry, fromAssistant: id)
                XCTAssertEqual(copy.kind, .lesson)
            }
            let revisions = try await service.revisions(for: owner, entryId: entry.id)
            XCTAssertEqual(revisions.first?.revision, 2)
            let resetImpact = try await service.removalImpact(for: owner)
            XCTAssertEqual(resetImpact.entries, 4)
            let impact = try await service.removalImpact(for: owner, entryId: entry.id)
            XCTAssertEqual(impact.derivedEntries, 1)
            XCTAssertEqual(impact.sharedLessons, 2)
            XCTAssertEqual(impact.affectedTendenciesTruncated, true)
            XCTAssertEqual(impact.affectedTendencies?.first?.id, "pref")
            XCTAssertEqual(impact.affectedTendencies?.first?.content, "I pause for feedback.")
            let updated = try await service.update(entry, for: owner, pinned: true)
            XCTAssertTrue(updated.pinned)
            try await service.forget(updated, for: owner)
            let queued = try await service.reflect(for: owner, projectId: nil)
            XCTAssertEqual(queued, 1)
            try await service.resetJournal(for: owner)
        }
    }

    func testWithdrawConsentWhenDeploymentIsUnavailable() throws {
        for available in [true, false] {
            for learning in [true, false] {
                let data = Data("""
                {"mode":"learn","available":\(available),"learningAvailable":\(learning),"revision":4}
                """.utf8)
                let settings = try JSONDecoder().decode(AdaptiveIdentitySettings.self, from: data)
                XCTAssertTrue(settings.allows(.off))
                XCTAssertEqual(settings.allows(.use), available)
                XCTAssertEqual(settings.allows(.learn), available && learning)
            }
        }
    }

    func testStaleRevisionRejected() async throws {
        do {
            _ = try await client().adaptiveIdentity.setMode(.off, for: .builtIn, revision: 0)
            XCTFail("A stale edit must not succeed")
        } catch NetworkError.httpError(let status, _) {
            XCTAssertEqual(status, 409)
        }
    }

    func testTightensProjectScopeAgainstDisposableBackend() async throws {
        let env = ProcessInfo.processInfo.environment
        guard let id = env["GAIA_IDENTITY_TIGHTEN_PROJECT"], let raw = env["GAIA_IDENTITY_FIXTURE_API"] else {
            throw XCTSkip("Requires a disposable Default project")
        }
        let api = try XCTUnwrap(URL(string: raw))
        guard api.host == "127.0.0.1" else { return XCTFail("Requires a loopback fixture") }
        let token = try XCTUnwrap(env["GAIA_IDENTITY_FIXTURE_TOKEN"])
        let client = ProjectsClient(api: GaiaClient(endpoint: api) { _ in token })
        let projects = try await client.list()
        let project = try XCTUnwrap(projects.first { $0.id == id })
        XCTAssertEqual(project.memoryMode, "default")
        let privateProject = try await client.save(project, name: project.name, instructions: project.instructions ?? "",
                                                   mode: "project-only", assistant: project.defaultAssistantId)
        XCTAssertEqual(privateProject.memoryMode, "project-only")
        XCTAssertGreaterThan(privateProject.revision, project.revision)
        let reloaded = try await client.list()
        XCTAssertEqual(reloaded.first { $0.id == id }?.memoryMode, "project-only")
    }

    func testDisposableBackend() async throws {
        let env = ProcessInfo.processInfo.environment
        guard let raw = env["GAIA_IDENTITY_FIXTURE_API"] else {
            throw XCTSkip("Requires the disposable Adaptive Identity backend")
        }
        let endpoint = try XCTUnwrap(URL(string: raw))
        XCTAssertEqual(endpoint.host, "127.0.0.1")
        guard endpoint.host == "127.0.0.1" else { return }
        let token = try XCTUnwrap(env["GAIA_IDENTITY_FIXTURE_TOKEN"])
        let service = GaiaClient(endpoint: endpoint) { _ in token }.adaptiveIdentity
        var owners: [AdaptiveIdentityOwner] = [.builtIn]
        if let id = env["GAIA_IDENTITY_FIXTURE_ASSISTANT"] { owners.append(.assistant(id)) }
        for owner in owners {
            let settings = try await service.settings(for: owner)
            XCTAssertTrue(settings.available)
            let page = try await service.journal(for: owner)
            for entry in page.entries {
                XCTAssertFalse(entry.evidence.isEmpty)
            }
            guard case .assistant = owner else { continue }
            let temporaryMode: AdaptiveIdentityMode = settings.mode == .use ? .off : .use
            let changed = try await service.setMode(temporaryMode, for: owner, revision: settings.revision)
            let readback = try await service.settings(for: owner)
            XCTAssertEqual(readback.mode, temporaryMode)
            _ = try await service.setMode(settings.mode, for: owner, revision: changed.revision)
        }
    }
}


private final class IdentityTransport: URLProtocol {
    override class func canInit(with _: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }

    override func startLoading() {
        guard let url = request.url else { return XCTFail("No request URL") }
        XCTAssertEqual(request.value(forHTTPHeaderField: "Authorization"), "Bearer test-owner")
        let roots = ["/api/v1/me/identity", "/api/v1/assistants/atlas/identity"]
        guard let root = roots.first(where: { url.path.hasPrefix($0) }) else { return XCTFail("Unexpected identity root") }
        let path = String(url.path.dropFirst(root.count))
        let query = URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems ?? []
        let body = (try? JSONSerialization.jsonObject(with: requestBody())) as? [String: Any] ?? [:]
        let entry = #"{"id":"r","kind":"reflection","content":"I leave longer pauses.","projectId":"voices","messageId":"m","conversationId":"c","evidence":"Keep the pauses.","occurredAt":"2026-12-01T00:00:00.000Z","recordedAt":"2026-12-02T00:00:00.000Z","revision":2,"pinned":false,"retired":false,"author":"identity"}"#
        let result: String
        var status = 200
        switch (request.httpMethod, path) {
        case ("GET", ""):
            result = """
            {"mode":"use","available":true,"learningAvailable":true,"revision":1,
             "historyEnabled":true,"conversationLearningEnabled":false,"reflectionConfigured":true,"shadow":false,
             "worker":{"status":"stale","lastSeenAt":null,"oldestPendingAgeMs":120000},
             "voiceRoutes":{"managed":{"profile":true,"selfMemoryTools":true,"learnsFromFinalSpeech":true},
                            "gateway":{"profile":true,"selfMemoryTools":false,"learnsFromFinalSpeech":true},
                            "direct":{"profile":false,"selfMemoryTools":false,"learnsFromFinalSpeech":false}}}
            """
        case ("PUT", "") where body["revision"] as? Int == 0:
            status = 409
            result = ""
        case ("PUT", ""):
            XCTAssertEqual(body["revision"] as? Int, 1)
            XCTAssertEqual(body["mode"] as? String, "learn")
            result = #"{"mode":"learn","available":true,"learningAvailable":true,"revision":2}"#
        case ("GET", "/journal"):
            XCTAssertEqual(Dictionary(uniqueKeysWithValues: query.map { ($0.name, $0.value ?? "") }),
                           ["query": "long pauses", "kind": "reflection", "projectId": "voices", "cursor": "page2", "limit": "10",
                            "author": "identity", "status": "active", "from": "1970-01-01T00:00:00Z", "to": "1970-01-02T00:00:00Z"])
            result = "{\"entries\":[\(entry)],\"nextCursor\":\"page3\"}"
        case ("GET", "/profile"):
            XCTAssertEqual(query, [.init(name: "projectId", value: "voices")])
            result = "{\"entries\":[\(entry)]}"
        case ("GET", "/changes"):
            XCTAssertEqual(query, [.init(name: "projectId", value: "voices"), .init(name: "cursor", value: "after")])
            let change = entry.dropLast() + #","previousContent":"Short pauses.","causeEntryId":"source"}"#
            result = "{\"entries\":[\(change)]}"
        case ("POST", "/journal/r/share"):
            XCTAssertEqual(root, roots[1])
            XCTAssertEqual(body["revision"] as? Int, 2)
            result = entry.replacingOccurrences(of: "\"reflection\"", with: "\"lesson\"")
        case ("GET", "/journal/r"):
            result = """
            {"entry":\(entry),"related":[{"relation":"supports","entry":\(entry)}],"actions":[{"functionName":"tune_voice","status":"complete"}]}
            """
        case ("GET", "/journal/impact"):
            result = #"{"entries":4,"derivedEntries":1,"sharedLessons":0}"#
        case ("GET", "/journal/r/impact"):
            result = #"{"entries":1,"derivedEntries":1,"sharedLessons":2,"affectedTendencies":[{"id":"pref","content":"I pause for feedback."}],"affectedTendenciesTruncated":true}"#
        case ("GET", "/journal/r/revisions"):
            result = "{\"entries\":[\(entry)]}"
        case ("PATCH", "/journal/r"):
            XCTAssertEqual(body["revision"] as? Int, 2)
            XCTAssertEqual(body["pinned"] as? Bool, true)
            XCTAssertNil(body["content"])
            result = entry.replacingOccurrences(of: "\"pinned\":false", with: "\"pinned\":true")
        case ("DELETE", "/journal/r"):
            XCTAssertEqual(query, [.init(name: "revision", value: "2")])
            status = 204
            result = ""
        case ("POST", "/reflect"):
            XCTAssertTrue(body["projectId"] is NSNull)
            status = 202
            result = #"{"queued":1}"#
        case ("DELETE", "/journal"):
            status = 204
            result = ""
        default:
            status = 404
            result = ""
            XCTFail("Unexpected \(request.httpMethod ?? "") \(path)")
        }
        client?.urlProtocol(self, didReceive: HTTPURLResponse(url: url, statusCode: status, httpVersion: nil, headerFields: nil)!,
                            cacheStoragePolicy: .notAllowed)
        client?.urlProtocol(self, didLoad: Data(result.utf8))
        client?.urlProtocolDidFinishLoading(self)
    }

    private func requestBody() -> Data {
        if let data = request.httpBody { return data }
        guard let stream = request.httpBodyStream else { return Data() }
        stream.open()
        defer { stream.close() }
        var data = Data()
        var buffer = [UInt8](repeating: 0, count: 1024)
        while true {
            let count = stream.read(&buffer, maxLength: buffer.count)
            guard count > 0 else { return data }
            data.append(contentsOf: buffer.prefix(count))
        }
    }

    override func stopLoading() { /* The fixture owns no transport to cancel. */ }
}
