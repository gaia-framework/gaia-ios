import Foundation
import XCTest
@testable import GaiaSDK

final class CodeWorkspaceTests: XCTestCase {
    func testTransientRenewalRetriesWithinCurrentGrantAndNeverAfterLogout() throws {
        let start = Date(timeIntervalSince1970: 1_800_000_000)
        let expiry = start.addingTimeInterval(3600)
        let lease = try CodeAccessLease(expiresAt: expiry.ISO8601Format(), renewable: true, now: start)
        let near = expiry.addingTimeInterval(-200)
        let prior = try XCTUnwrap(lease.beginRenewal(now: near))
        // A foreground timer starting during a write's renewal must still
        // see it as due, without claiming a second network request.
        XCTAssertEqual(lease.current.renewal, expiry.addingTimeInterval(-300))
        XCTAssertNil(lease.beginRenewal(now: near))
        lease.retry(previous: prior, now: near)
        XCTAssertEqual(lease.current.renewal, near.addingTimeInterval(15))
        XCTAssertEqual(lease.current.expiration, expiry)
        XCTAssertNil(lease.beginRenewal(now: near))
        XCTAssertEqual(lease.beginRenewal(now: near.addingTimeInterval(15)), expiry)
        lease.invalidate()
        lease.retry(previous: prior, now: near)
        XCTAssertNil(lease.current.renewal)
    }

    func testRenewalOnlyOnceWithinActiveDeadlineAndCannotUndoLogout() throws {
        let now = Date(timeIntervalSince1970: 1_800_000_000)
        let expiry = now.addingTimeInterval(3600)
        let fixed = try CodeAccessLease(expiresAt: expiry.ISO8601Format(), renewable: false, now: now)
        XCTAssertNil(fixed.current.renewal)
        XCTAssertNil(fixed.beginRenewal(now: expiry.addingTimeInterval(-1)))
        let lease = try CodeAccessLease(expiresAt: expiry.ISO8601Format(), renewable: true, now: now)
        XCTAssertNil(lease.beginRenewal(now: now))
        XCTAssertEqual(lease.current.renewal, expiry.addingTimeInterval(-300))
        XCTAssertEqual(lease.beginRenewal(now: expiry.addingTimeInterval(-300)), expiry)
        XCTAssertNil(lease.beginRenewal(now: expiry.addingTimeInterval(-30)))
        lease.invalidate()
        XCTAssertThrowsError(try lease.accept(expiry.addingTimeInterval(300).ISO8601Format(),
                                               renewable: true, replacing: expiry, now: now))
        let short = try CodeAccessLease(expiresAt: now.addingTimeInterval(100).ISO8601Format(),
                                        renewable: true, now: now)
        XCTAssertEqual(short.current.renewal, now.addingTimeInterval(50))
        XCTAssertNil(short.beginRenewal(now: now.addingTimeInterval(100)))
    }

    func testExpiredPairingNeverSendsBearerToken() throws {
        let target = URL(string: "https://example.invalid/api/v1")!
        XCTAssertThrowsError(try CodeWorkspaceClient(endpoint: target, codeToken: "sample", expiresAt: "not a date"))
        let expired = try CodeWorkspaceClient(endpoint: target, codeToken: "old", expiresAt: "2000-01-01T00:00:00.000Z")
        XCTAssertThrowsError(try expired.api.buildRequest("/code/sessions", method: .GET,
            queryItems: [], body: nil, headers: [:], requiresAuth: true)) { error in
            guard case NetworkError.missingBearerToken = error else { return XCTFail("Unexpected error") }
        }
        let live = try CodeWorkspaceClient(endpoint: target, codeToken: "new", expiresAt: "2099-01-01T00:00:00Z")
        let request = try live.api.buildRequest("/code/sessions", method: .GET,
            queryItems: [], body: nil, headers: [:], requiresAuth: true)
        XCTAssertEqual(request.value(forHTTPHeaderField: "Authorization"), "Bearer new")
    }

    func testLiteralUUIDSegments() throws {
        let id = UUID().uuidString.lowercased()
        XCTAssertEqual(try codeSessionSegment(id), id)
        XCTAssertThrowsError(try codeSessionSegment("../other"))
        XCTAssertEqual(try codeSessionSegment("test?x"), "test%3Fx")
    }

    func testShellRequiresExplicitMatchingTargetAndInteractiveGrant() throws {
        let permissions = """
        {"enabled":true,"version":1,"canCreate":true,"canReview":true,"interactive":true,
         "targets":[{"id":"allowed","name":"Example","branch":"develop","host":"Managed","shell":true}]}
        """
        let catalog: CodeCapabilities = try decode(permissions)
        let known = review.replacingOccurrences(of: #""id":"a""#, with: #""id":"a","targetId":"allowed""#)
        let current: CodeSession = try decode(known)
        XCTAssertTrue(catalog.allowsShell(current))
        XCTAssertFalse(catalog.allowsEditing(try decode(review)))
        XCTAssertFalse(catalog.allowsEditing(try decode(known.replacingOccurrences(of: "allowed", with: "other"))))
        let duplicate: CodeCapabilities = try decode(permissions.replacingOccurrences(
            of: #""targets":["#, with: #""targets":[{"id":"allowed","name":"Repo","branch":"main","host":"Old"},"#))
        XCTAssertFalse(duplicate.allowsEditing(current))
        XCTAssertFalse(duplicate.allowsShell(current))
        XCTAssertFalse(catalog.allowsShell(try decode(review)))
        XCTAssertFalse(catalog.allowsShell(try decode(known.replacingOccurrences(of: "allowed", with: "other"))))
        let legacy: CodeCapabilities = try decode(permissions.replacingOccurrences(of: #","shell":true"#, with: ""))
        XCTAssertTrue(legacy.allowsEditing(current))
        XCTAssertTrue(legacy.allowsCommand(current))
        XCTAssertFalse(legacy.allowsCommand(try decode(review)))
        XCTAssertFalse(legacy.allowsShell(current))
        XCTAssertTrue(CodeShell.accepts("echo $NUM"))
        XCTAssertFalse(CodeShell.accepts("pwd\nls"))
        XCTAssertFalse(CodeShell.accepts("\u{03}"))
    }

    func testTargetGrantsRequireTheOriginalBytesAcrossWorkspaceTools() throws {
        let catalog: CodeCapabilities = try decode("""
            {"enabled":true,"version":1,"canCreate":true,"canReview":true,"interactive":true,
             "actions":["rerun"],"checkBatches":true,"browserSessions":true,
             "targets":[{"id":"café","name":"Example","host":"Managed","branch":"develop",
                         "interactive":true,"shell":true,"agentDebug":true}]}
            """)
        func task(_ target: String) throws -> CodeSession {
            try decode(review.replacingOccurrences(of: #""id":"a""#, with: "\"id\":\"a\",\"targetId\":\"\(target)\""))
        }
        let granted = try task("café")
        let different = try task("cafe\u{301}")
        XCTAssertEqual(granted.targetId, different.targetId) // Swift normalizes String comparisons.
        XCTAssertTrue(catalog.allowsManagedReview(granted))
        XCTAssertTrue(catalog.allowsShell(granted))
        XCTAssertTrue(catalog.allowsBrowser(granted))
        XCTAssertTrue(catalog.allowsAgentDebug(targetId: granted.targetId, task: granted))
        XCTAssertNotNil(CodeProjects.CheckReview(granted, capabilities: catalog))
        XCTAssertNil(catalog.target(id: different.targetId))
        XCTAssertFalse(catalog.allowsEditing(different))
        XCTAssertFalse(catalog.allowsCommand(different))
        XCTAssertFalse(catalog.allowsManagedReview(different))
        XCTAssertFalse(catalog.allowsShell(different))
        XCTAssertFalse(catalog.allowsBrowser(different))
        XCTAssertFalse(catalog.allowsAgentDebug(targetId: different.targetId))
        XCTAssertFalse(catalog.allowsAgentDebug(targetId: granted.targetId, task: different))
        XCTAssertNil(CodeProjects.CheckReview(different, capabilities: catalog))
    }

    func testLocalSnapshotShellRequiresExplicitTargetOptInAndNeverEnablesCommand() throws {
        let catalog: CodeCapabilities = try decode("""
            {"enabled":true,"version":1,"canCreate":true,"canReview":true,"interactive":true,
             "targets":[{"id":"local","name":"Example","host":"Local Agent","branch":"develop",
                         "local":true,"shell":true,"interactive":true}]}
            """)
        let current: CodeSession = try decode(
            review.replacingOccurrences(of: #""id":"a""#, with: #""id":"a","targetId":"local""#))
        XCTAssertTrue(catalog.allowsShell(current))
        XCTAssertFalse(catalog.allowsCommand(current))
        XCTAssertFalse(catalog.allowsManagedReview(current))
    }

    func testLocalCheckoutAllowsChecksAndFilesButNeverArbitraryCommandsOrRestore() async throws {
        let catalog: CodeCapabilities = try decode("""
        {"enabled":true,"version":1,"canCreate":true,"canReview":true,"interactive":true,
         "actions":["restore","comment","rerun"],
         "targets":[{"id":"local","name":"Example","host":"Local Agent · Studio Mac","branch":"develop","local":true,"shell":true}]}
        """)
        let current: CodeSession = try decode(review.replacingOccurrences(of: #""id":"a""#, with: #""id":"a","targetId":"local""#))
        XCTAssertTrue(catalog.allowsEditing(current))
        XCTAssertTrue(catalog.allows(.comment, for: current))
        XCTAssertTrue(catalog.allows(.rerun, for: current))
        XCTAssertFalse(catalog.allowsShell(current))
        XCTAssertFalse(catalog.allowsCommand(current))
        XCTAssertNil(CodeAction(rawValue: "restore"))
        let client = try CodeWorkspaceClient(endpoint: URL(string: "https://agent.invalid/api/v1")!, codeToken: "synthetic")
        do {
            _ = try await client.openShell(in: current, capabilities: catalog)
            XCTFail("Local shell should have been refused")
        } catch NetworkError.invalidResponse {}
        do {
            _ = try await client.run("pwd", in: current, capabilities: catalog, requestId: UUID())
            XCTFail("Local command should have been refused")
        } catch NetworkError.invalidResponse {}
    }

    func testEndpointRestrictionBeforePairing() throws {
        for address in ["http://127.0.0.1:1234/api/v1", "https://server.example/api/v1", "http://localhost/api/v1"] {
            let endpoint = try XCTUnwrap(URL(string: address))
            XCTAssertEqual(try CodeWorkspaceClient.checkedEndpoint(endpoint), endpoint)
        }
        for address in ["http://server.example/api/v1", "https://a:b@server.example/api/v1",
                        "http://127.0.0.1.example/api/v1", "https://host/api/v1?code=x",
                        "https://host/api/v1#fragment", "https://host/other", "file:///api/v1"] {
            let endpoint = try XCTUnwrap(URL(string: address))
            XCTAssertThrowsError(try CodeWorkspaceClient.checkedEndpoint(endpoint))
        }
        XCTAssertThrowsError(try CodeWorkspaceClient(endpoint: URL(string:"https://host/api/v1")!, codeToken: ""))
    }

    private func decode<T: Decodable>(_ json: String) throws -> T {
        try JSONDecoder().decode(T.self, from: Data(json.utf8))
    }

    private var review: String {
        """
        {"id":"a","title":"Review","repository":"Project","branch":"develop","host":"Managed",
         "state":"review","version":2,"model":"synthetic","updatedAt":"2026-01-01T00:00:00Z",
         "comments":[{"body":"Fix","revision":"abc","path":"a.swift","line":2}],
         "review":{"revision":"abc","diff":"+A","truncated":false,
          "files":[{"path":"a.swift","status":"M"}],"checks":[{"name":"suite","status":"passed"}]}}
        """
    }

    func testCapabilitiesProtectUnknownStatesAndDestinations() throws {
        let available: CodeCapabilities = try decode("""
            {"enabled":true,"version":1,"canCreate":true,"canReview":true,"targets":[],
             "actions":["comment","push","commit","rerun","future"],"interactive":true}
            """)
        let original: CodeSession = try decode(review)
        XCTAssertEqual(original.comments?.first?.line, 2)
        XCTAssertEqual(original.review?.files?.first?.path, "a.swift")
        XCTAssertTrue(available.allows(.commit, for: original))
        XCTAssertFalse(available.allows(.push, for: original))
        XCTAssertTrue(available.allowsEditing(original))
        let committed: CodeSession = try decode(review.replacingOccurrences(of: #""id":"a""#,
            with: #""id":"a","commitSha":"deadbeef","commitRevision":"abc","destination":"origin/feature""#))
        XCTAssertTrue(available.allows(.push, for: committed))
        let unknown: CodeSession = try decode(review.replacingOccurrences(of: #""state":"review""#, with: #""state":"future""#))
        XCTAssertFalse(available.allowsEditing(unknown))
        XCTAssertFalse(CodeAction.allCases.contains { available.allows($0, for: unknown) })
        let truncated: CodeSession = try decode(review.replacingOccurrences(of: "false", with: "true"))
        XCTAssertFalse(available.allows(.commit, for: truncated))
        let legacy: CodeCapabilities = try decode(#"{"enabled":true,"version":1,"canCreate":true,"canReview":true,"targets":[]}"#)
        XCTAssertFalse(legacy.allowsEditing(original))
        XCTAssertFalse(CodeAction.allCases.contains { legacy.allows($0, for: committed) })
    }

    func testPublicationRequiresCurrentRevisionAndSeparateAssistantAuthority() throws {
        let permissions = """
            {"enabled":true,"version":1,"canCreate":true,"canReview":true,"targets":[],
             "actions":["push","commit","draft"],"interactive":false}
            """
        let catalog: CodeCapabilities = try decode(permissions)
        let mixed: CodeCapabilities = try decode(permissions.replacingOccurrences(of: "false", with: "true"))
        let committed = review.replacingOccurrences(of: #""id":"a""#, with:
            #""id":"a","github":true,"commitSha":"def","commitRevision":"abc","destination":"org/repo""#)
        let task: CodeSession = try decode(committed)
        XCTAssertTrue(catalog.allows(.push, for: task))
        XCTAssertFalse(catalog.allows(.commit, for: task))
        XCTAssertFalse(catalog.allows(.draft, for: task))
        XCTAssertFalse(mixed.allows(.push, for: task))
        let paired = try CodeWorkspaceClient(endpoint: URL(string: "https://example.invalid/api/v1")!, codeToken: "test")
        XCTAssertFalse(paired.sessions.allowsReview(.push, on: task, capabilities: catalog))

        let pushed = committed.replacingOccurrences(of: #""id":"a""#, with: #""id":"a","pushed":"def""#)
        let ready: CodeSession = try decode(pushed)
        XCTAssertFalse(catalog.allows(.push, for: ready))
        XCTAssertTrue(catalog.allows(.draft, for: ready))
        XCTAssertFalse(paired.sessions.allowsReview(.draft, on: ready, capabilities: catalog))
        for invalid in [
            committed.replacingOccurrences(of: #""commitRevision":"abc""#, with: #""commitRevision":"old""#),
            committed.replacingOccurrences(of: "passed", with: "failed"),
            pushed.replacingOccurrences(of: #""id":"a""#, with: #""id":"a","pullRequest":"existing""#),
            pushed.replacingOccurrences(of: #""github":true"#, with: #""github":false"#)
        ] {
            let snapshot: CodeSession = try decode(invalid)
            XCTAssertFalse(catalog.allows(.draft, for: snapshot))
            XCTAssertFalse(catalog.allows(.push, for: snapshot))
        }
        XCTAssertTrue(CodeAction.draft.accepts(body: "A reviewed change"))
        XCTAssertFalse(CodeAction.draft.accepts(body: "two\nlines"))
        XCTAssertFalse(CodeAction.draft.accepts(body: String(repeating: "a", count: 201)))
        XCTAssertFalse(CodeAction.push.accepts(body: "unexpected"))
    }

    func testNoRequestsWithoutAnInteractiveGrant() async throws {
        let original: CodeSession = try decode(review)
        let permissions: CodeCapabilities = try decode(#"{"enabled":true,"version":1,"canCreate":true,"canReview":true,"targets":[]}"#)
        let client = try CodeWorkspaceClient(endpoint: URL(string:"https://example.invalid/api/v1")!, codeToken:"synthetic")
        do {
            _ = try await client.run("test", in:original, capabilities:permissions, requestId:UUID())
            XCTFail("Sent command")
        } catch NetworkError.invalidResponse {}
        do {
            _ = try await client.sessions.act(.push, on:original, capabilities:permissions, requestId:UUID())
            XCTFail("Sent push")
        } catch NetworkError.invalidResponse {}
    }
}
