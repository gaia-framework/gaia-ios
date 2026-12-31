import Foundation
import XCTest
@testable import GaiaSDK

#if canImport(FoundationNetworking)
    import FoundationNetworking
#endif

final class CodePublicationTests: XCTestCase {
    private func pullRequest(_ number: Int, repository: String = "calendar", host: String = "github.com") -> String {
        "https://\(host)/example/\(repository)/pull/\(number)"
    }

    private let requestID = UUID(uuidString: "01020304-0102-0304-0506-123456789012")!

    private func client(_ scenario: String, paired: Bool = true) -> CodeSessionsClient {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.protocolClasses = [PublicationProtocol.self]
        let api = GaiaClient(endpoint: CodeTestServer.endpoint(scenario),
                             session: URLSession(configuration: configuration)) { _ in "fixture" }
        return CodeSessionsClient(api: api, isPaired: paired)
    }

    private func catalog(branches: Bool = true) throws -> CodeCapabilities {
        try JSONDecoder().decode(CodeCapabilities.self, from: Data("""
            {"enabled":true,"version":1,"canCreate":true,"canReview":true,"interactive":true,
             "actions":["push","draft","ready","merge"],"customBranches":\(branches),
             "targets":[{"id":"cloud","name":"Calendar","branch":"main","host":"Managed Docker"},
                        {"id":"local","name":"Calendar","branch":"main","host":"Local Agent","local":true}]}
            """.utf8))
    }

    private func task(_ fields: [String: Any] = [:]) throws -> CodeSession {
        try JSONDecoder().decode(CodeSession.self, from: PublicationProtocol.session(fields))
    }

    func testChatAndExplicitAttachmentHaveDistinctContracts() async throws {
        let caps = try JSONDecoder().decode(CodeCapabilities.self, from: Data("""
            {"enabled":true,"version":1,"canCreate":true,"canReview":true,"repositoryOptional":true,
             "targets":[{"id":"cloud","name":"Calendar","branch":"main","host":"Managed Docker","accessModes":["workspace","read"]},
                        {"id":"local","name":"Calendar","branch":"main","host":"Studio","local":true}]}
            """.utf8))
        XCTAssertTrue(caps.allowsChat)
        let create = client("chat-only")
        let chat = try await create.startChat(prompt: "Plan", capabilities: caps, requestId: requestID)
        XCTAssertTrue(chat.isChat)
        XCTAssertNil(chat.review)
        XCTAssertFalse(caps.allowsEditing(chat))
        let next = try await client("chat-follow").turn(chat, prompt: "Explain", capabilities: caps, requestId: requestID)
        XCTAssertTrue(next.isChat)
        XCTAssertEqual(next.suggestedTargetId, "cloud")
        let bound = try await client("chat-attach").attach(next, targetId: "cloud", prompt: "Implement",
            workspace: .init(accessMode: .read), capabilities: caps, requestId: requestID)
        XCTAssertFalse(bound.isChat)
        XCTAssertEqual(bound.targetId, "cloud")
        XCTAssertEqual(bound.id, chat.id)
        let blocked = client("unexpected")
        do {
            _ = try await blocked.startChat(prompt: "Plan", capabilities: catalog(), requestId: requestID)
            XCTFail("Older hosts require a repository")
        } catch NetworkError.invalidResponse { /* No network request. */ }
        for (item, target) in [(next, "unapproved"), (next, "local"), (bound, "cloud")] {
            do {
                _ = try await blocked.attach(item, targetId: target, prompt: "Implement", workspace: .init(),
                                             capabilities: caps, requestId: requestID)
                XCTFail("Never attach unapproved targets, skip local inspection or replace a binding")
            } catch NetworkError.invalidResponse { /* No network request. */ }
        }
    }

    func testBranchNameIsOptionalAndCannotBeARevisionOrTheBase() throws {
        XCTAssertNil(CodeTaskWorkspace(branchName: "").branchName)
        for name in ["gaia/user-42", "feature/calendar.2", "topic_1", String(repeating: "x", count: 128)] {
            XCTAssertTrue(CodeTaskBranch.accepts(name, base: "main"), name)
        }
        for name in ["", "main", "MAIN", "HEAD", "-o", "feature//day", "x/../y", ".x", "trailing.", "x.lock",
                     "PRN", "feature/CON.txt", "a/com1", "lpt0.notes",
                     "refs/heads/x", "hello world", "ø", String(repeating: "f", count: 40),
                     String(repeating: "x", count: 129)] {
            XCTAssertFalse(CodeTaskBranch.accepts(name, base: "main"), name)
        }
    }

    func testTextAndVoiceShareBranchSelectionAndPreserveLocalCheckoutGuard() async throws {
        for host in ["cloud", "local"] {
            let workspace = CodeTaskWorkspace(expectedBase: host == "local" ? "checked-base" : nil,
                                              branchName: "feature/calendar")
            let options = CodeSpeech.NewTask(targetId: host, model: "default", workspace: workspace)
            let wire = try JSONSerialization.jsonObject(with: JSONEncoder().encode(options)) as? [String: Any]
            XCTAssertEqual(wire?["branchName"] as? String, workspace.branchName)
            _ = try await client(host).create(targetId: host, prompt: "Fix dates", workspace: workspace,
                                               capabilities: catalog(), requestId: requestID)
        }
        do {
            _ = try await client("unexpected").create(
                targetId: "cloud", prompt: "Fix dates", workspace: .init(branchName: "feature/calendar"),
                capabilities: catalog(branches: false), requestId: requestID)
            XCTFail("Never silently replace a requested branch on older hosts")
        } catch NetworkError.invalidResponse { /* No network request. */ }
    }

    func testWorkspaceAccessIsBoundToTheApprovedTargetAndVoiceSettings() async throws {
        let catalog = try JSONDecoder().decode(CodeCapabilities.self, from: Data("""
            {"enabled":true,"version":1,"canCreate":true,"canReview":true,"customBranches":true,
             "targets":[{"id":"cloud","name":"Calendar","branch":"main","host":"Docker",
                         "accessModes":["read","workspace"],"baseBranches":["main","develop"],
                         "relatedTargetIds":["widget","unknown","cloud"]},
                        {"id":"widget","name":"Widget","branch":"main","host":"Docker"}]}
            """.utf8))
        let options = CodeTaskWorkspace(branchName: "feature/calendar", baseBranch: "develop", accessMode: .read,
                                        additionalTargetIds: ["widget"])
        XCTAssertTrue(catalog.permits(options, on: "cloud"))
        XCTAssertFalse(catalog.permits(.init(accessMode: .full), on: "cloud"))
        XCTAssertFalse(catalog.permits(.init(baseBranch: "release"), on: "cloud"))
        XCTAssertFalse(catalog.permits(.init(branchName: "develop", baseBranch: "develop"), on: "cloud"))
        for ids in [["widget", "widget"], ["unknown"], ["cloud"]] {
            XCTAssertFalse(catalog.permits(.init(additionalTargetIds: ids), on: "cloud"))
        }
        let voice = CodeSpeech.NewTask(targetId: "cloud", model: "default", workspace: options)
        let fields = try XCTUnwrap(JSONSerialization.jsonObject(with: JSONEncoder().encode(voice)) as? [String: Any])
        XCTAssertEqual(fields["baseBranch"] as? String, "develop")
        XCTAssertEqual(fields["accessMode"] as? String, "read")
        XCTAssertEqual(fields["additionalTargetIds"] as? [String], ["widget"])
        let api = client("scoped")
        _ = try await api.create(targetId: "cloud", prompt: "Inspect", workspace: options,
                                 capabilities: catalog, requestId: requestID)
        let link = try XCTUnwrap(api.githubSettingsURL)
        XCTAssertEqual(link.pathComponents, ["/", "integrations", "github"])
        XCTAssertNil(link.query)
        XCTAssertNil(link.fragment)
        XCTAssertNil(link.user)
    }

    func testGitHubSettingsRetainOnlyTrustedAssistantOrigin() throws {
        for (scheme, authority, trusted) in [
            ("https", "gaia.example.org:9443", true),
            ("http", "127.0.0.1:3030", true),
            ("http", "untrusted.example.org", false),
            ("https", "person@gaia.example.org", false)
        ] {
            let origin = "\(scheme)://\(authority)"
            let url = try XCTUnwrap(URL(string: "\(origin)/api/v1?from=qa#source"))
            let api = GaiaClient(endpoint: url, apiKey: "fixture")
            XCTAssertEqual(api.codeSessions.githubSettingsURL?.absoluteString,
                           trusted ? "\(origin)/integrations/github" : nil)
        }
    }

    func testDiscoveredBranchesAreScopedAndLocalCheckoutUsesTheSelectedBase() async throws {
        let capabilities = try catalog()
        for target in capabilities.targets {
            let api = client("branches-\(target.id)")
            let result = try await api.branches(for: target)
            XCTAssertEqual(result.branches, ["main", "release/calendar", "fix/agenda"])
            XCTAssertTrue(result.truncated)
            let base = "release/calendar"
            let expected: String?
            if target.local == true {
                let checkout = try await api.inspect(target, baseBranch: base)
                expected = checkout.base
                XCTAssertEqual(expected, String(repeating: "d", count: 40))
            } else {
                expected = nil
            }
            let workspace = CodeTaskWorkspace(expectedBase: expected, branchName: "feature/calendar",
                                              baseBranch: base).usingBranchCatalog(result)
            XCTAssertTrue(capabilities.permits(workspace, on: target.id))
            XCTAssertFalse(capabilities.permits(workspace, on: target.id == "cloud" ? "local" : "cloud"))
            let invalid = CodeTaskWorkspace(baseBranch: "Release/calendar").usingBranchCatalog(result)
            XCTAssertFalse(capabilities.permits(invalid, on: target.id))
            _ = try await api.create(targetId: target.id, prompt: "Fix dates", workspace: workspace,
                                     capabilities: capabilities, requestId: requestID)
        }
    }

    func testDiscoveredBranchesCannotReplaceConfiguredDefault() async throws {
        let cloud = try XCTUnwrap(catalog().target(id: "cloud"))
        do {
            _ = try await client("branches-stale").branches(for: cloud)
            XCTFail("A list from another checkout must not be offered.")
        } catch NetworkError.invalidResponse {
            XCTAssertEqual(cloud.startingBranches, ["main"])
        }
    }

    func testAdditionalRepositoryLimitAndExplicitPrimaryOnly() throws {
        let ids = (1...16).map { "repo\($0)" }
        let source = try JSONSerialization.data(withJSONObject: [
            "enabled": true, "version": 1, "canCreate": true, "canReview": true,
            "targets": (["primary"] + ids).map { name -> [String: Any] in
                ["id": name, "name": name, "branch": "main", "host": "Docker", "relatedTargetIds": ids]
            }
        ])
        let catalog = try JSONDecoder().decode(CodeCapabilities.self, from: source)
        XCTAssertTrue(catalog.permits(.init(), on: "primary"))
        for count in [0, 2, 7, 15] {
            let choices = CodeTaskWorkspace(additionalTargetIds: Array(ids.prefix(count)))
            XCTAssertTrue(catalog.permits(choices, on: "primary"))
            let speech = CodeSpeech.NewTask(targetId: "primary", model: "default", workspace: choices)
            let fields = try XCTUnwrap(JSONSerialization.jsonObject(with: JSONEncoder().encode(speech)) as? [String: Any])
            XCTAssertEqual(fields["additionalTargetIds"] as? [String], choices.additionalTargetIds)
        }
        XCTAssertFalse(catalog.permits(.init(additionalTargetIds: ids), on: "primary"))
    }

    func testBothHostsRequireExplicitPublicationGrantsAndAnExactReview() throws {
        let api = client("unexpected")
        let capabilities = try catalog()
        for host in ["cloud", "local"] {
            let session = try task(["targetId": host])
            XCTAssertTrue(api.allowsReview(.push, on: session, capabilities: capabilities))
            for action in [CodeAction.draft, .ready, .merge] {
                XCTAssertFalse(api.allowsReview(action, on: session, capabilities: capabilities))
            }
        }
        for invalid: [String: Any] in [
            ["githubActions": NSNull()], ["githubActions": []], ["githubActions": ["draft"]],
            ["commitRevision": "other"], ["queuedPrompt": "Later"], ["destination": ""],
            ["mergedSha": "already"], ["review": ["revision": "v1", "diff": "+A", "truncated": false, "checks": []]]
        ] {
            XCTAssertFalse(api.allowsReview(.push, on: try task(invalid), capabilities: capabilities))
        }
    }

    func testOnlyCanonicalGitHubPullRequestsBecomeLinks() throws {
        let link = pullRequest(42)
        XCTAssertEqual(try task(["pullRequest": link]).githubPullRequestURL?.absoluteString, link)
        let localDraft = FileManager.default.temporaryDirectory.appendingPathComponent("draft").absoluteString
        for value in [pullRequest(42, host: "github.com.invalid"), pullRequest(2, repository: ".."),
                      link + "?redirect=elsewhere", localDraft, link + "\n"] {
            XCTAssertNil(try task(["pullRequest": value]).githubPullRequestURL)
        }
    }

    func testRelatedRepositoriesRetainIndependentStatusAndOnlyLinkCanonicalPullRequests() throws {
        let draft: [String: Any] = [
            "id": "widget", "targetId": "local", "repository": "Widget", "host": "Studio Mac",
            "branch": "feature/agenda", "version": 3, "state": "review", "needsInput": false,
            "pullRequest": pullRequest(27, repository: "widget"), "pullRequestReady": false
        ]
        var blocked = draft
        blocked["id"] = "calendar"
        blocked["needsInput"] = true
        blocked["pullRequest"] = pullRequest(27, repository: "widget", host: "github.com.invalid")
        let parent = try task(["relatedTasks": [draft, blocked]])
        XCTAssertNil(parent.githubPullRequestURL)
        XCTAssertEqual(parent.relatedTasks?.first?.githubPullRequestURL?.lastPathComponent, "27")
        XCTAssertNil(parent.relatedTasks?.last?.githubPullRequestURL)
        XCTAssertEqual(parent.relatedTasks?.last?.needsInput, true)
        XCTAssertNil(try task([:]).relatedTasks)
        let refreshed = try task(["relatedTasks": [draft], "githubActions": ["merge"]])
        let updated = parent.updatingRelatedTasks(from: refreshed)
        XCTAssertEqual(updated.relatedTasks?.count, 1)
        XCTAssertEqual(updated.githubActions, parent.githubActions)
        XCTAssertNil(updated.updatingRelatedTasks(from: try task([:])).relatedTasks)
        XCTAssertEqual(parent.updatingRelatedTasks(from: try task(["targetId": "other"])).relatedTasks?.count, 2)
        let duplicate = try task(["relatedTasks": [draft, draft]])
        XCTAssertThrowsError(try client("unexpected").checked(duplicate))
    }

    func testOnlyDirectComposerTurnsIdentifyTheReviewedPushWithOrWithoutAPullRequest() async throws {
        let publication = ["pushed": "abc", "pullRequest": pullRequest(42)]
        let direct = CodeTurnOptions(directComposer: true)
        let session = try task(publication)
        let prompt = "How are the checks?"
        _ = try await client("composer").turn(session, prompt: prompt, options: direct, requestId: requestID)
        let branchOnly = try task(["pushed": "abc"])
        _ = try await client("composer").turn(branchOnly, prompt: prompt, options: direct, requestId: requestID)
        _ = try await client("ordinary").turn(branchOnly, prompt: prompt, requestId: requestID)
        _ = try await client("ordinary").turn(session, prompt: prompt, requestId: requestID)
        _ = try await client("ordinary", paired: false).turn(session, prompt: prompt, options: direct,
                                                            requestId: requestID)
        for invalid: [String: Any] in [
            ["github": false], ["state": "stopped"], ["mergedSha": "done"], ["pushed": NSNull()],
            ["pullRequest": "untrusted"], ["pushed": "old"], ["commitRevision": "other"], ["review": NSNull()],
            ["pushed": "", "commitSha": ""],
            ["routine": ["id": "auto", "name": "routine", "kind": "review", "revision": "v1"]]
        ] {
            let snapshot = try task(invalid.merging(publication) { original, _ in original })
            _ = try await client("ordinary").turn(snapshot, prompt: prompt, options: direct, requestId: requestID)
        }
        let running = try task(publication.merging(["state": "running", "attempt": "work"]) { _, new in new })
        _ = try await client("queue").queue(running, prompt: prompt, capabilities: catalog(), requestId: requestID)
    }

    func testActionsBindRevisionAndVersionWithIndependentConfirmation() async throws {
        let capabilities = try catalog()
        var changes: [String: Any] = [:]
        for action in [CodeAction.push, .draft, .ready, .merge] {
            let session = try task(changes)
            let body = PublicationProtocol.confirmation(action.rawValue)
            _ = try await client(action.rawValue).act(
                action, on: session, capabilities: capabilities, body: body, requestId: requestID)
            if action == .push { changes["pushed"] = "abc" }
            if action == .draft { changes["pullRequest"] = pullRequest(1) }
            if action == .ready { changes["pullRequestReady"] = true }
        }
        let ready = try task(changes)
        for text in [nil, "main", "feature/Calendar", "feature/calendar "] {
            XCTAssertFalse(CodeAction.merge.accepts(body: text, for: ready))
        }
        let malformed = try task(changes.merging(["pullRequest": "unexpected"]) { _, new in new })
        XCTAssertFalse(capabilities.allows(.merge, for: malformed))
        changes["pushed"] = "outdated"
        XCTAssertFalse(capabilities.allows(.merge, for: try task(changes)))
    }
}

private final class PublicationProtocol: URLProtocol {
    override class func canInit(with _: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
    override func stopLoading() { /* Synchronous fixture. */ }

    static func session(_ changes: [String: Any]) throws -> Data {
        let fields: [String: Any] = [
            "id": "task-7", "version": 7, "targetId": "cloud", "title": "Review", "state": "review",
            "branch": "feature/calendar", "repository": "Calendar", "host": "QA", "model": "default",
            "updatedAt": "2026-01-01T00:00:00Z", "destination": "example/calendar", "github": true,
            "commitSha": "abc", "commitRevision": "v1", "githubActions": ["push", "draft", "ready", "merge"],
            "review": ["revision": "v1", "diff": "+A", "truncated": false,
                       "checks": [["name": "suite", "status": "passed"]]]
        ]
        return try JSONSerialization.data(withJSONObject: fields.merging(changes) { _, new in new })
    }

    static func confirmation(_ action: String) -> String? {
        switch action {
        case "draft": "Fix dates"
        case "merge": "feature/calendar"
        default: nil
        }
    }

    override func startLoading() {
        do {
            let url = try XCTUnwrap(request.url)
            let scenario = try XCTUnwrap(url.host?.components(separatedBy: ".").first)
            XCTAssertNotEqual(scenario, "unexpected")
            if request.httpMethod == "GET" {
                try sendBranchFixture(url, scenario: scenario)
                return
            }
            XCTAssertEqual(request.httpMethod, "POST")
            if scenario.hasPrefix("chat-") {
                try sendChatFixture(url, scenario: scenario)
                return
            }
            var expected: [String: Any] = ["requestId": "01020304-0102-0304-0506-123456789012"]
            if scenario.hasPrefix("branches-") {
                XCTAssertEqual(url.path, CodeTestServer.route("sessions"))
                expected["targetId"] = String(scenario.dropFirst("branches-".count))
                expected["prompt"] = "Fix dates"
                expected["baseBranch"] = "release/calendar"
                expected["branchName"] = "feature/calendar"
                if scenario == "branches-local" { expected["expectedBase"] = String(repeating: "d", count: 40) }
            } else if scenario == "scoped" {
                XCTAssertEqual(url.path, CodeTestServer.route("sessions"))
                expected["targetId"] = "cloud"
                expected["prompt"] = "Inspect"
                expected["accessMode"] = "read"
                expected["baseBranch"] = "develop"
                expected["branchName"] = "feature/calendar"
                expected["additionalTargetIds"] = ["widget"]
            } else if scenario == "cloud" || scenario == "local" {
                XCTAssertEqual(url.path, CodeTestServer.route("sessions"))
                expected["targetId"] = scenario
                expected["prompt"] = "Fix dates"
                expected["branchName"] = "feature/calendar"
                if scenario == "local" { expected["expectedBase"] = "checked-base" }
            } else if ["composer", "ordinary", "queue"].contains(scenario) {
                let route = scenario == "queue" ? "queue" : "turns"
                XCTAssertEqual(url.path, CodeTestServer.route("sessions/task-7/\(route)"))
                expected["prompt"] = "How are the checks?"
                expected["version"] = 7
                if scenario == "composer" { expected["githubHead"] = "abc" }
                if scenario == "queue" { expected["attempt"] = "work" }
            } else {
                XCTAssertEqual(url.path, CodeTestServer.route("sessions/task-7/actions"))
                expected["action"] = scenario
                expected["body"] = Self.confirmation(scenario)
                expected["revision"] = "v1"
                expected["version"] = 7
            }
            XCTAssertEqual(try requestBody(), expected as NSDictionary)
            let response = try XCTUnwrap(HTTPURLResponse(url: url, statusCode: 200, httpVersion: nil, headerFields: nil))
            client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
            client?.urlProtocol(self, didLoad: try Self.session(["version": 8]))
            client?.urlProtocolDidFinishLoading(self)
        } catch {
            client?.urlProtocol(self, didFailWithError: error)
        }
    }

    private func sendChatFixture(_ url: URL, scenario: String) throws {
        let creating = scenario == "chat-only"
        XCTAssertEqual(url.path, CodeTestServer.route(creating ? "sessions" : "sessions/task-7/turns"))
        var expected: [String: Any] = ["requestId": "01020304-0102-0304-0506-123456789012"]
        var fields: [String: Any] = ["targetId": "@chat", "repository": "Chat", "branch": "", "host": "GAIA",
                                     "chatOnly": true, "review": NSNull(), "github": false]
        switch scenario {
        case "chat-only":
            expected["chatOnly"] = true
            expected["prompt"] = "Plan"
        case "chat-follow":
            expected["prompt"] = "Explain"
            expected["version"] = 7
            fields["version"] = 8
            fields["suggestedTargetId"] = "cloud"
        default:
            expected["targetId"] = "cloud"
            expected["prompt"] = "Implement"
            expected["version"] = 8
            expected["accessMode"] = "read"
            fields = ["version": 9, "chatOnly": false]
        }
        XCTAssertEqual(try requestBody(), expected as NSDictionary)
        let response = try XCTUnwrap(HTTPURLResponse(url: url, statusCode: 200, httpVersion: nil, headerFields: nil))
        client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
        client?.urlProtocol(self, didLoad: try Self.session(fields))
        client?.urlProtocolDidFinishLoading(self)
    }

    private func sendBranchFixture(_ url: URL, scenario: String) throws {
        let fields: [String: Any]
        if url.path == CodeTestServer.route("repositories/status") {
            XCTAssertEqual(scenario, "branches-local")
            let query = URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems
            XCTAssertEqual(query, [.init(name: "target", value: "local"),
                                   .init(name: "baseBranch", value: "release/calendar")])
            fields = ["base": String(repeating: "d", count: 40), "changed": 0, "paths": [], "check": false]
        } else {
            let host = scenario == "branches-local" ? "local" : "cloud"
            XCTAssertEqual(url.path, CodeTestServer.route("targets/\(host)/branches"))
            fields = ["defaultBranch": scenario == "branches-stale" ? "other" : "main", "truncated": true,
                      "branches": ["release/calendar", "", "main", "fix/agenda", "fix/agenda", "a\nb"]]
        }
        let response = try XCTUnwrap(HTTPURLResponse(url: url, statusCode: 200, httpVersion: nil, headerFields: nil))
        client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
        client?.urlProtocol(self, didLoad: try JSONSerialization.data(withJSONObject: fields))
        client?.urlProtocolDidFinishLoading(self)
    }

    private func requestBody() throws -> NSDictionary {
        var body = request.httpBody ?? Data()
        if body.isEmpty, let stream = request.httpBodyStream {
            stream.open()
            defer { stream.close() }
            var bytes = [UInt8](repeating: 0, count: 1024)
            while true {
                let length = stream.read(&bytes, maxLength: bytes.count)
                guard length > 0 else { break }
                body.append(contentsOf: bytes.prefix(length))
            }
        }
        return try XCTUnwrap(JSONSerialization.jsonObject(with: body) as? NSDictionary)
    }
}
