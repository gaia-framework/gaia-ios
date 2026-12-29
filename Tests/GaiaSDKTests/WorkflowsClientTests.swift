import Foundation
import GaiaSDK
import XCTest

private final class WorkflowTransport: URLProtocol {
    override class func canInit(with _: URLRequest) -> Bool { true }

    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }

    override func startLoading() {
        guard let url = request.url else { return XCTFail("Missing workflow URL") }
        XCTAssertEqual(url.host, "workspace.test")
        let credential = request.value(forHTTPHeaderField: "Authorization")
        if credential != "Bearer cycle" && credential != "Bearer finished" {
            XCTAssertEqual(credential, "Bearer fixture")
        }
        let body: String
        var statusCode = 200
        let query = URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems ?? []
        switch (request.httpMethod, url.path) {
        case ("GET", "/api/v1/workflows") where credential == "Bearer cycle":
            body = #"{"workflows":[],"nextCursor":"again"}"#
        case ("GET", "/api/v1/workflow-executions") where credential == "Bearer cycle":
            body = #"{"executions":[],"nextCursor":"again"}"#
        case ("GET", "/api/v1/workflows"):
            if query.contains(URLQueryItem(name: "limit", value: "100")) {
                XCTAssertTrue(query.contains(URLQueryItem(name: "status", value: "active")))
                let scoped = query.contains(URLQueryItem(name: "projectId", value: "project-a"))
                let project = scoped ? #","projectId":"project-a""# : ""
                let foreign = scoped ? "" : #","projectId":"foreign""#
                if query.contains(URLQueryItem(name: "cursor", value: "next-child")) {
                    body = """
                    {"workflows":[{"id":"child","name":"Review","draft":{},"revision":3,"status":"active","publishedVersion":2\(project)}],"nextCursor":null}
                    """
                } else {
                    body = """
                    {"workflows":[
                    {"id":"parent","name":"Self","draft":{},"revision":1,"status":"active","publishedVersion":1\(project)},
                    {"id":"draft","name":"Draft","draft":{},"revision":1,"status":"active"\(project)},
                    {"id":"archived","name":"Old","draft":{},"revision":2,"status":"archived","publishedVersion":1\(project)},
                    {"id":"different-project","name":"Other","draft":{},"revision":1,"status":"active","publishedVersion":1\(foreign)}
                    ],"nextCursor":"next-child"}
                    """
                }
            } else if query.contains(URLQueryItem(name: "search", value: "A & B")) {
                body = #"{"workflows":[],"nextCursor":null}"#
            } else if query.contains(URLQueryItem(name: "cursor", value: "after/one")) {
                body =
                    #"{"workflows":[{"id":"second","name":"Second","draft":{},"revision":1,"status":"active"}],"nextCursor":null}"#
            } else {
                XCTAssertFalse(query.contains { $0.name == "cursor" || $0.name == "search" })
                body =
                    #"{"workflows":[{"id":"first","name":"First","draft":{},"revision":1,"status":"active"}],"nextCursor":"after/one"}"#
            }
        case ("GET", "/api/v1/workflow-executions") where query.contains(.init(name: "parentExecutionId", value: "paged-parent")):
            let cursor = query.first { $0.name == "cursor" }?.value
            let finished = credential == "Bearer finished"
            let next = finished ? "new-cursor" : "old-cursor"
            let fields = #""workflowId":"w","version":1,"runtimeProfile":"native","input":{},"createdAt":"today","sequence":1"#
            if let cursor {
                XCTAssertEqual(cursor, next)
                let status = finished ? "completed" : "running"
                body = """
                    {"executions":[{"id":"child-two","status":"\(status)",\(fields)}],"nextCursor":null}
                    """
            } else {
                body = """
                    {"executions":[{"id":"child-one","status":"completed",\(fields)}],"nextCursor":"\(next)"}
                    """
            }
        case ("GET", "/api/v1/workflows/child/versions"):
            body = #"{"versions":[{"id":"v2","version":2,"definition":{},"createdAt":"2026-12-05"},{"id":"v1","version":1,"definition":{},"createdAt":"2026-12-04"}]}"#
        case ("GET", "/api/v1/integrations/github/app/installations"):
            XCTAssertEqual(URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems, [.init(name: "scope", value: "linked")])
            body = #"{"installations":[{"id":42,"accountLogin":"Research"}]}"#
        case ("GET", "/api/v1/watchers/watcher/checks/old-check"):
            body = #"{"check":{"id":"old-check","scheduledAt":"2026-12-05","status":"completed","decision":"notify","summary":"Original evidence"}}"#
        case ("GET", "/api/v1/watchers/foreign/checks/old-check"):
            statusCode = 404
            body = #"{"error":{"message":"Check unavailable"}}"#
        case ("GET", "/api/v1/watchers"):
            body = """
                {"watchers":[
                  {"id":"a","name":"Old personal","instruction":"Check","status":"active","observe":{},"repeat":"always"},
                  {"id":"b","name":"Project","instruction":"Check","status":"active","observe":{},"repeat":"always","contextScope":{"projectId":"p"}},
                  {"id":"c","name":"Personal","instruction":"Check","status":"active","observe":{},"repeat":"always","contextScope":{"projectId":null}}]}
                """
        case ("GET", "/api/v1/connected-devices"):
            let metadata = #""runtimeKind":"local_agent","defaultPermissions":{},"firstSeenAt":"2026-12-06","createdAt":"2026-12-06","updatedAt":"2026-12-07""#
            body = """
                {"devices":[
                  {"id":"usable",\(metadata),"status":"offline","trusted":true},
                  {"id":"untrusted",\(metadata),"status":"offline","trusted":false},
                  {"id":"revoked",\(metadata),"status":"revoked","trusted":true},
                  {"id":"revoked-time",\(metadata),"status":"offline","trusted":true,"revokedAt":"2026-12-07"}]}
                """
        case ("GET", "/api/v1/integrations/github/app/installations/42/repositories"):
            body = #"{"repositories":[{"id":"99","fullName":"Research/examples"}]}"#
        case ("PUT", "/api/v1/workflows/w/draft"):
            XCTAssertEqual(request.value(forHTTPHeaderField: "If-Match"), "\"2\"")
            let submitted = try? JSONDecoder().decode([String: JSONValue].self, from: requestBody())
            if let definition = submitted?["definition"] {
                XCTAssertEqual(definition.objectValue?["groups"]?.arrayValue?.count, 1)
                XCTAssertEqual(
                    submitted?["resourceBindings"]?.objectValue?["screen"]?.objectValue?["resourceId"],
                    .string("device-1"))
            }
            body =
                #"{"workflow":{"id":"w","name":"Draft","draft":{"schemaVersion":1,"entry":"out","layout":{"out":{"x":35,"y":60}},"nodes":[],"edges":[]},"revision":3,"publishedVersion":1,"status":"active"}}"#
        case ("PUT", "/api/v1/workflows/typed/draft"):
            XCTAssertEqual(request.value(forHTTPHeaderField: "If-Match"), "\"4\"")
            guard let submitted = try? JSONDecoder().decode([String: JSONValue].self, from: requestBody()),
                let definition = submitted["definition"], let slots = submitted["resourceBindings"]
            else { return XCTFail("The SDK must save the definition and resource slots together.") }
            let response = JSONValue.object([
                "workflow": .object([
                    "id": .string("typed"), "name": .string("Typed fields"), "status": .string("active"),
                    "revision": .number(5), "draft": definition, "resourceBindings": slots,
                ])
            ])
            guard let encoded = try? JSONEncoder().encode(response) else { return XCTFail("Cannot encode fixture.") }
            body = String(decoding: encoded, as: UTF8.self)
        case ("PATCH", "/api/v1/workflows/publication"):
            let tag = request.value(forHTTPHeaderField: "If-Match")
            let value = try? JSONDecoder().decode([String: String].self, from: requestBody())
            XCTAssertEqual(value, ["status": "archived"])
            if tag == "\"3-2\"" {
                body = #"{"workflow":{"id":"publication","name":"Review","draft":{},"revision":4,"publishedVersion":2,"status":"archived"}}"#
            } else {
                XCTAssertTrue(["\"3-0\"", "\"3-1\""].contains(tag))
                statusCode = 412
                body = #"{"error":"Workflow publication changed"}"#
            }
        case ("PATCH", "/api/v1/workflows/w"):
            let value = try? JSONDecoder().decode([String: String].self, from: requestBody())
            XCTAssertEqual(value, ["status": "archived"])
            if request.value(forHTTPHeaderField: "If-Match") == "\"2\"" {
                statusCode = 412
                body = #"{"error":"The workflow revision changed"}"#
            } else {
                XCTAssertEqual(request.value(forHTTPHeaderField: "If-Match"), "\"3\"")
                body =
                    #"{"workflow":{"id":"w","name":"Draft","draft":{},"revision":4,"publishedVersion":1,"status":"archived"}}"#
            }
        case ("POST", "/api/v1/workflows/w/bindings"):
            XCTAssertEqual(request.value(forHTTPHeaderField: "Idempotency-Key"), "bind-once")
            XCTAssertEqual(try? JSONDecoder().decode([String: JSONValue].self, from: requestBody())["version"], .number(1))
            if request.value(forHTTPHeaderField: "X-Fixture-Timeout") == "1" {
                statusCode = 504
                body = #"{"error":"Response interrupted"}"#
            } else {
                body = #"{"binding":{"id":"same-binding","generation":1,"status":"active","version":1,"source":{"kind":"webhook","id":"hook"}}}"#
            }
        case ("POST", "/api/v1/workflows/w/executions"):
            XCTAssertEqual(request.value(forHTTPHeaderField: "Idempotency-Key"), "start-1")
            body =
                #"{"execution":{"id":"e","workflowId":"w","version":1,"runtimeProfile":"native","status":"waiting","input":{},"output":null,"createdAt":"2026-01-01T00:00:00Z","sequence":1}}"#
        case ("GET", "/api/v1/workflow-executions/e/events"):
            XCTAssertEqual(URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems?.first?.value, "9")
            body =
                #"{"events":[{"sequence":10,"type":"step.waiting","createdAt":"2026-01-01T00:00:01Z","payload":{}}],"nextCursor":10,"highWater":10}"#
        case ("POST", "/api/v1/workflow-executions/e/resolutions"):
            XCTAssertEqual(request.value(forHTTPHeaderField: "Idempotency-Key"), "repeat-1")
            let submitted = try? JSONDecoder().decode([String: JSONValue].self, from: requestBody())
            XCTAssertEqual(submitted?["outcome"], .string("repeat"))
            XCTAssertEqual(submitted?["stepId"], .string("occurrence-1"))
            XCTAssertEqual(submitted?["acknowledgeDuplicateRisk"], .bool(true))
            XCTAssertEqual(submitted?["evidence"], .string("checked"))
            body =
                #"{"execution":{"id":"e","workflowId":"w","version":1,"runtimeProfile":"native","status":"waiting","input":{},"createdAt":"2026-01-01T00:00:00Z","sequence":2}}"#
        case ("POST", "/api/v1/workflow-executions/e/reruns"):
            XCTAssertEqual(request.value(forHTTPHeaderField: "Idempotency-Key"), "rerun-1")
            body =
                #"{"execution":{"id":"child","rerunOfExecutionId":"e","workflowId":"w","version":1,"runtimeProfile":"native","status":"queued","input":{},"createdAt":"2026-01-01T00:00:00Z","sequence":1}}"#
        case ("GET", "/api/v1/workflow-capabilities"):
            XCTAssertTrue(query.contains(URLQueryItem(name: "projectId", value: "p")))
            let second = query.contains(URLQueryItem(name: "cursor", value: "opaque/next"))
            body =
                second
                ? #"{"schemaVersions":[1],"runtimeProfiles":[],"defaultProfile":"native","nodeKinds":[],"functions":[{"name":"two","registrationId":"google","outputSchema":{"type":"object"}}]}"#
                : #"{"schemaVersions":[1],"runtimeProfiles":[],"defaultProfile":"native","nodeKinds":[],"functions":[{"name":"one"}],"nextCursor":"opaque/next"}"#
        default: return XCTFail("Unexpected workflow operation")
        }
        client?.urlProtocol(
            self, didReceive: HTTPURLResponse(url: url, statusCode: statusCode, httpVersion: nil, headerFields: nil)!,
            cacheStoragePolicy: .notAllowed)
        client?.urlProtocol(self, didLoad: Data(body.utf8))
        client?.urlProtocolDidFinishLoading(self)
    }

    private func requestBody() -> Data {
        if let data = request.httpBody { return data }
        guard let stream = request.httpBodyStream else { return Data() }
        stream.open()
        defer { stream.close() }
        var data = Data()
        var buffer = [UInt8](repeating: 0, count: 256)
        while true {
            let count = stream.read(&buffer, maxLength: buffer.count)
            guard count > 0 else { return data }
            data.append(contentsOf: buffer.prefix(count))
        }
    }

    override func stopLoading() { /* The fixture owns no transport to cancel. */ }
}

final class WorkflowsClientTests: XCTestCase {
    func testOldAndRetainedWatcherOriginsUseOnlyTheScopedSource() throws {
        let decoder = JSONDecoder()
        func origin(_ retained: String? = nil) throws -> GaiaWorkflowExecution.BindingOrigin {
            var data: [String: Any] = ["id": "binding", "sourceId": "watcher", "generation": 2, "eventId": "event"]
            data["watcherCheckId"] = retained
            return try decoder.decode(GaiaWorkflowExecution.BindingOrigin.self, from: JSONSerialization.data(withJSONObject: data))
        }
        func binding(kind: String = "watcher", id: String = "watcher", mode: String? = nil) throws -> GaiaWorkflowBinding {
            var source = ["kind": kind, "id": id]
            source["mode"] = mode
            let row: [String: Any] = ["id": "binding", "generation": 4, "version": 1, "status": "retired", "source": source]
            return try decoder.decode(GaiaWorkflowBinding.self, from: JSONSerialization.data(withJSONObject: row))
        }
        XCTAssertEqual(try origin("old-check").watcherOrigin(bindings: []), .check(watcherId: "watcher", checkId: "old-check"))
        for mode in [nil, "per-match"] as [String?] {
            XCTAssertEqual(try origin().watcherOrigin(bindings: [binding(mode: mode)]), .check(watcherId: "watcher", checkId: "event"))
        }
        XCTAssertEqual(try origin().watcherOrigin(bindings: [binding(mode: "per-item")]), .history(watcherId: "watcher"))
        XCTAssertNil(try origin().watcherOrigin(bindings: [binding(kind: "device")]))
        XCTAssertNil(try origin().watcherOrigin(bindings: [binding(id: "different")]))
        XCTAssertNil(try origin().watcherOrigin(bindings: [binding(mode: "future")]))
        XCTAssertNil(try origin("../other").watcherOrigin(bindings: [binding()]))
    }

    func testExactWatcherCheckUsesTheOwnerScopedRouteAndPropagatesNotFound() async throws {
        let config = URLSessionConfiguration.ephemeral
        config.protocolClasses = [WorkflowTransport.self]
        let client = GaiaClient(endpoint: URL(string: "https://workspace.test/api/v1")!, apiKey: "",
            session: URLSession(configuration: config)) { _ in "fixture" }
        let check = try await client.watchers.check(id: "watcher", checkId: "old-check")
        XCTAssertEqual(check.summary, "Original evidence")
        do {
            _ = try await client.watchers.check(id: "foreign", checkId: "old-check")
            XCTFail("Expected a scoped 404")
        } catch NetworkError.httpError(let status, _) { XCTAssertEqual(status, 404) }
        catch NetworkError.apiError(let status, _, _) { XCTAssertEqual(status, 404) }
    }

    func testPinSurvivesNewPublicationAndOnlySelectsPublishedVersions() throws {
        let data = Data(#"[{"id":"v1","version":1,"createdAt":"today","definition":{}},{"id":"v2","version":2,"createdAt":"today","definition":{}}]"#.utf8)
        let versions = try JSONDecoder().decode([GaiaWorkflowVersion].self, from: data)
        XCTAssertEqual(GaiaWorkflowVersion.pinnedVersion(in: versions, preferred: 1, latest: 2), 1)
        XCTAssertEqual(GaiaWorkflowVersion.pinnedVersion(in: versions, preferred: 999, latest: 2), 2)
        XCTAssertEqual(GaiaWorkflowVersion.pinnedVersion(in: versions, preferred: nil, latest: 999), 2)
        XCTAssertNil(GaiaWorkflowVersion.pinnedVersion(in: [], preferred: 1, latest: 2))
        let row = try JSONDecoder().decode(GaiaWorkflow.self,
            from: Data(#"{"id":"w","name":"Draft","revision":7,"status":"active","projectId":"p","draft":{}}"#.utf8))
        let published = row.recordingPublication(versions[1]).recordingPublication(versions[0])
        XCTAssertEqual(published.publishedVersion, 2)
        XCTAssertEqual(published.revision, 7)
        XCTAssertEqual(published.projectId, "p")
    }

    private func service(fixture: String) -> WorkflowsService {
        let config = URLSessionConfiguration.ephemeral
        config.protocolClasses = [WorkflowTransport.self]
        return GaiaClient(endpoint: URL(string: "https://workspace.test/api/v1")!,
                          session: URLSession(configuration: config)) { _ in fixture }.workflows
    }

    func testWorkflowAndExecutionHistoryRejectRepeatedCursors() async {
        let workflows = service(fixture: "cycle")
        do {
            _ = try await workflows.list()
            XCTFail("Repeated workflow cursor was accepted")
        } catch NetworkError.invalidResponse { /* The malformed response must be rejected. */ } catch { XCTFail("Unexpected error: " + String(describing: error)) }
        do {
            _ = try await workflows.publishedChildren(parentId: "parent", projectId: nil)
            XCTFail("Repeated cursor returned an incomplete child workflow picker")
        } catch NetworkError.invalidResponse { /* The malformed response must be rejected. */ } catch { XCTFail("Unexpected error: " + String(describing: error)) }
        do {
            _ = try await workflows.executions()
            XCTFail("Repeated execution cursor was accepted")
        } catch NetworkError.invalidResponse { /* The malformed response must be rejected. */ } catch { XCTFail("Unexpected error: " + String(describing: error)) }
    }

    func testRefreshingVisibleChildPagesUsesFreshCursorAndLatestChildStatus() async throws {
        let active = service(fixture: "fixture")
        let initial = try await active.childExecutions(parentExecutionId: "paged-parent", pageCount: 1)
        XCTAssertEqual(initial.executions.map(\.id), ["child-one"])
        XCTAssertEqual(initial.nextCursor, "old-cursor")
        let expanded = try await active.childExecutions(parentExecutionId: "paged-parent", pageCount: 2)
        XCTAssertEqual(expanded.executions.map(\.status), ["completed", "running"])
        let refreshed = try await service(fixture: "finished").childExecutions(parentExecutionId: "paged-parent", pageCount: 2)
        XCTAssertEqual(refreshed.executions.map(\.id), ["child-one", "child-two"])
        XCTAssertEqual(refreshed.executions.map(\.status), ["completed", "completed"])
        XCTAssertNil(refreshed.nextCursor)
    }

    func testChildPickerUsesPublishedInScopeTargetsAcrossPagesAndReadsActualVersions() async throws {
        let config = URLSessionConfiguration.ephemeral
        config.protocolClasses = [WorkflowTransport.self]
        let client = GaiaClient(endpoint: URL(string: "https://workspace.test/api/v1")!, apiKey: "",
            session: URLSession(configuration: config)) { _ in "fixture" }
        for project in [nil, "project-a"] as [String?] {
            let choices = try await client.workflows.publishedChildren(parentId: "parent", projectId: project)
            XCTAssertEqual(choices.map(\.id), ["child"])
            XCTAssertEqual(choices.first?.name, "Review")
            XCTAssertEqual(choices.first?.latestVersion, 2)
        }
        let versions = try await client.workflows.versions("child")
        XCTAssertEqual(versions.map(\.version), [2, 1])
        let installations = try await client.workflows.availableAccounts(provider: "github-installation")
        XCTAssertEqual(installations.first?.id, "42")
        XCTAssertEqual(installations.first?.label, "Research")
        let repositories = try await client.workflows.availableRepositories(installationId: "42")
        XCTAssertEqual(repositories.first?.id, "99")
        XCTAssertEqual(repositories.first?.fullName, "Research/examples")
        let personal = try await client.workflows.availableWatchers()
        let scoped = try await client.workflows.availableWatchers(projectId: "p")
        let devices = try await client.workflows.availableDevices()
        XCTAssertEqual(personal.map(\.id), ["a", "c"])
        XCTAssertEqual(scoped.map(\.id), ["b"])
        XCTAssertEqual(devices.map(\.id), ["usable"])
    }

    func testTypedFieldsAndResourceSlotsRoundTripWithoutChangingGraphMetadata() async throws {
        let session = URLSessionConfiguration.ephemeral
        session.protocolClasses = [WorkflowTransport.self]
        let client = GaiaClient(
            endpoint: URL(string: "https://workspace.test/api/v1")!, apiKey: "",
            session: URLSession(configuration: session)
        ) { _ in "fixture" }
        let json = """
            {"schemaVersion":1,"entry":"test","nodes":[
              {"id":"test","kind":"condition","when":{"literal":false}},
              {"id":"out","kind":"output","value":{"literal":{"items":[3,null],"approved":false}}},
              {"id":"screen","kind":"device","deviceId":"slot:screen","action":"show","arguments":{}}],
             "edges":[{"id":"next","from":"test","outcome":"true","to":"screen","annotation":"keep"}],
             "groups":[{"id":"review","nodeIds":["test"],"label":"Review","collapsed":false}],
             "layout":{"test":{"x":30,"y":70}}}
            """
        let definition = try JSONDecoder().decode([String: JSONValue].self, from: Data(json.utf8))
        let slots: [String: JSONValue] = ["screen": .object(["kind": .string("device"), "resourceId": .string("owned")])]
        let result = try await client.workflows.save("typed", definition: definition, resourceBindings: slots, revision: 4)

        XCTAssertEqual(result.draft, definition)
        XCTAssertEqual(result.resourceBindings, slots)
        XCTAssertEqual(result.revision, 5)
    }

    func testAtomicSlotsScopedFunctionPagesRepeatAndRerunLineage() async throws {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.protocolClasses = [WorkflowTransport.self]
        let client = GaiaClient(
            endpoint: URL(string: "https://workspace.test/api/v1")!, apiKey: "",
            session: URLSession(configuration: configuration)
        ) { _ in "fixture" }
        let capabilities = try await client.workflows.capabilities(projectId: "p")
        XCTAssertEqual(capabilities.functions.map(\.name), ["one", "two"])
        XCTAssertNil(capabilities.nextCursor)
        XCTAssertEqual(capabilities.functions.last?.registrationId, "google")
        _ = try await client.workflows.save(
            "w", definition: ["groups": .array([.object(["id": .string("group")])])],
            resourceBindings: ["screen": .object(["kind": .string("device"), "resourceId": .string("device-1")])],
            revision: 2)
        let repeated = try await client.workflows.repeatStep(
            "e", stepId: "occurrence-1", evidence: "checked", key: "repeat-1")
        XCTAssertEqual(repeated.sequence, 2)
        let rerun = try await client.workflows.rerun("e", key: "rerun-1")
        XCTAssertEqual(rerun.rerunOfExecutionId, "e")
    }

    func testArchiveUsesTheSelectedRevisionAndPropagatesStaleWrites() async throws {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.protocolClasses = [WorkflowTransport.self]
        let client = GaiaClient(
            endpoint: URL(string: "https://workspace.test/api/v1")!, apiKey: "",
            session: URLSession(configuration: configuration)
        ) { _ in "fixture" }
        do {
            _ = try await client.workflows.archive("w", revision: 2)
            XCTFail("A stale archive should require a new confirmation")
        } catch let error as NetworkError {
            switch error {
            case .httpError(412, _), .apiError(412, _, _): break
            default: throw error
            }
        }

        let archived = try await client.workflows.archive("w", revision: 3)
        XCTAssertEqual(archived.status, "archived")
        XCTAssertEqual(archived.revision, 4)
        XCTAssertEqual(archived.publishedVersion, 1)
    }

    func testArchiveDetectsConcurrentPublicationEvenWhenDraftRevisionIsUnchanged() async throws {
        let config = URLSessionConfiguration.ephemeral
        config.protocolClasses = [WorkflowTransport.self]
        let client = GaiaClient(endpoint: URL(string: "https://workspace.test/api/v1")!,
                                session: URLSession(configuration: config)) { _ in "fixture" }
        func snapshot(_ publishedVersion: Int?) throws -> GaiaWorkflow {
            var record: [String: Any] = ["id": "publication", "name": "Review", "draft": [:], "revision": 3, "status": "active"]
            record["publishedVersion"] = publishedVersion
            return try JSONDecoder().decode(GaiaWorkflow.self, from: JSONSerialization.data(withJSONObject: record))
        }
        for stale in [nil, 1] as [Int?] {
            do {
                _ = try await client.workflows.archive(snapshot(stale))
                XCTFail("A stale publication should require reconfirmation")
            } catch let error as NetworkError {
                switch error {
                case .httpError(412, _), .apiError(412, _, _): break
                default: throw error
                }
            }
        }
        let archived = try await client.workflows.archive(snapshot(2))
        XCTAssertEqual(archived.publishedVersion, 2)
        XCTAssertEqual(archived.status, "archived")
    }

    func testRetryingTriggerCreationSendsTheOriginalIdempotencyKey() async throws {
        func client(simulateTimeout: Bool) -> GaiaClient {
            let config = URLSessionConfiguration.ephemeral
            config.protocolClasses = [WorkflowTransport.self]
            if simulateTimeout { config.httpAdditionalHeaders = ["X-Fixture-Timeout": "1"] }
            return GaiaClient(endpoint: URL(string: "https://workspace.test/api/v1")!,
                              session: URLSession(configuration: config)) { _ in "fixture" }
        }
        let body: [String: JSONValue] = ["version": .number(1), "source": .object(["kind": .string("webhook"), "id": .string("hook")])]
        do {
            _ = try await client(simulateTimeout: true).workflows.bind("w", body: body, key: "bind-once")
            XCTFail("The interrupted response should be reported")
        } catch let error as NetworkError {
            switch error {
            case .httpError(504, _), .apiError(504, _, _): break
            default: throw error
            }
        }
        let retry = try await client(simulateTimeout: false).workflows.bind("w", body: body, key: "bind-once")
        XCTAssertEqual(retry.id, "same-binding")
    }

    func testDraftPreconditionIdempotentStartAndTimelineCursor() async throws {
        let session = URLSessionConfiguration.ephemeral
        session.protocolClasses = [WorkflowTransport.self]
        let client = GaiaClient(
            endpoint: URL(string: "https://workspace.test/api/v1")!, apiKey: "",
            session: URLSession(configuration: session)
        ) { _ in "fixture" }
        let page = try await client.workflows.listPage(search: "A & B")
        XCTAssertTrue(page.workflows.isEmpty)
        let all = try await client.workflows.list()
        XCTAssertEqual(all.map(\.id), ["first", "second"])
        let saved = try await client.workflows.save("w", draft: ["schemaVersion": .number(1)], revision: 2)
        XCTAssertEqual(saved.revision, 3)
        XCTAssertNotNil(saved.draft["layout"])
        let run = try await client.workflows.start("w", input: .object([:]), version: 1, key: "start-1")
        XCTAssertEqual(run.id, "e")
        let history = try await client.workflows.events(run.id, after: 9)
        XCTAssertEqual(history.events.first?.sequence, 10)
        XCTAssertEqual(history.nextCursor, history.highWater)
        XCTAssertThrowsError(try GaiaOperation.getWorkflow(id: "../other"))
    }
}
