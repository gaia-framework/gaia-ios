import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif
import XCTest
@testable import GaiaSDK

final class CodeSessionsTests: XCTestCase {
    func testConversationTasksBindEveryPageAndOnlyStartOncePerDraft() async throws {
        let api = client("chat-code").codeSessions
        let draft = String(repeating: "a", count: 64)
        let chat = try XCTUnwrap(CodeChatBinding(origin: "A & B", draftID: draft))
        let scoped = try await api.list(origin: chat.origin)
        XCTAssertEqual(scoped.map(\.id), ["calendar"])
        XCTAssertEqual(scoped.first?.draftId, draft)
        let catalog = try JSONDecoder().decode(CodeCapabilities.self, from: Data("""
        {"enabled":true,"version":1,"canCreate":true,"canReview":true,"chatDelegation":true,
         "targets":[{"id":"calendar","name":"Calendar","branch":"main","host":"QA"}],
         "model":"synthetic","models":["synthetic","alternate"]}
        """.utf8))
        for _ in 0..<2 {
            _ = try await api.create(targetId: "calendar", prompt: "Fix test",
                                     options: .init(model: "alternate", newTaskChat: chat),
                                     capabilities: catalog, requestId: UUID())
        }
        let paired = CodeSessionsClient(api: client("chat-code"), isPaired: true)
        await assertCodeFailure(.invalidResponse, "Paired devices cannot enumerate chat tasks") {
            _ = try await paired.list(origin: chat.origin)
        }
        await assertCodeFailure(.invalidResponse, "Paired devices cannot start chat tasks") {
            _ = try await paired.create(targetId: "calendar", prompt: "Fix test", options: .init(newTaskChat: chat),
                                        capabilities: catalog, requestId: UUID())
        }
        await assertCodeFailure(.invalidResponse, "An unlisted model must not be sent") {
            _ = try await api.create(targetId: "calendar", prompt: "Fix test",
                                     options: .init(model: "unknown", newTaskChat: chat),
                                     capabilities: catalog, requestId: UUID())
        }
        XCTAssertNil(CodeChatBinding(origin: " "))
        XCTAssertNil(CodeChatBinding(origin: "chat", draftID: draft.uppercased()))
        XCTAssertNil(CodeChatBinding(origin: "chat", draftID: draft + "\n"))
    }

    func testSessionPermissionsAreExplicitAndRevocationIsVersionBound() async throws {
        let catalog = try JSONDecoder().decode(CodeCapabilities.self, from: Data("""
        {"enabled":true,"version":1,"canCreate":true,"canReview":true,"sessionPermissions":true,
         "targets":[{"id":"calendar","host":"QA","name":"Calendar","branch":"develop","agentDebug":true,
                      "autoApproveTools":["code_workspace","code_workspace","workspace_debug_start"]},
                    {"id":"limited","host":"QA","name":"Docs","branch":"main"}]}
        """.utf8))
        let paired = CodeSessionsClient(api: client("policy"), isPaired: true)
        let assistant = CodeSessionsClient(api: client("policy"), isPaired: false)
        let all = CodeSession.Permissions(debug: true, autoApprove: true)
        XCTAssertEqual(catalog.approvalTools(for: "calendar"), ["code_workspace", "workspace_debug_start"])
        XCTAssertEqual(catalog.approvalTools(for: "limited"), [])
        for (api, target, once) in [(assistant, "calendar", false), (paired, "limited", false),
                                    (paired, "calendar", true), (paired, "unknown", false)] {
            await assertCodeFailure(.invalidResponse, "Invalid permissions must not reach the server") {
                _ = try await api.create(
                    targetId: target, prompt: "Unused",
                    options: .init(allowDebug: once, permissions: all),
                    capabilities: catalog, requestId: UUID()
                )
            }
        }
        let task = try await paired.create(
            targetId: "calendar", prompt: "Check",
            options: .init(permissions: all),
            capabilities: catalog, requestId: UUID()
        )
        XCTAssertEqual(task.permissions, all)
        let next = try await paired.turn(
            task, prompt: "Again",
            options: .init(permissions: all),
            capabilities: catalog, requestId: UUID()
        )
        let revoked = try await paired.revokePermissions(next, capabilities: catalog)
        XCTAssertNil(revoked.permissions)
        await assertCodeFailure(.invalidResponse, "Revocation is a single operation") {
            _ = try await paired.revokePermissions(revoked, capabilities: catalog)
        }
    }

    func testDecisionsRequireCurrentApprovalAndCapabilities() async throws {
        let decoder = JSONDecoder()
        func session(_ id: String) throws -> CodeSession {
            try decoder.decode(CodeSession.self, from: Data("""
            {"id":"calendar","title":"Review","repository":"Calendar","host":"QA","branch":"main",
             "model":"standard","version":4,"updatedAt":"2026-12-26T00:00:00Z","state":"running",
             "approval":{"id":"\(id)","summary":"Verify changes","createdAt":"2026-12-26T00:00:00Z",
             "tools":[{"name":"check","summary":"Test calendar","detail":"swift test"}]}}
            """.utf8))
        }
        func capabilities(_ enabled: Bool) throws -> CodeCapabilities {
            try decoder.decode(CodeCapabilities.self, from: Data("""
            {"enabled":true,"version":1,"canCreate":true,"canReview":true,"targets":[{"id":"calendar","host":"QA","name":"Calendar","branch":"develop"}],"toolApprovals":\(enabled)}
            """.utf8))
        }
        let task = try session("approval-1")
        let approval = try XCTUnwrap(task.approval)
        let allowed = try capabilities(true)
        for paired in [true, false] {
            let api = CodeSessionsClient(api: client("decision"), isPaired: paired)
            for decision in [CodeSession.ToolApproval.Decision.approve, .reject] {
                let updated = try await api.decide(task, approval: approval, decision: decision, capabilities: allowed)
                XCTAssertNil(updated.approval)
                XCTAssertEqual(updated.state, decision == .approve ? "running" : "stopped")
            }
            await assertCodeFailure(.invalidResponse, "An older proposal cannot approve the new one") {
                _ = try await api.decide(session("approval-2"), approval: approval, decision: .approve, capabilities: allowed)
            }
            await assertCodeFailure(.invalidResponse, "Decisions require enabled capabilities") {
                _ = try await api.decide(task, approval: approval, decision: .approve, capabilities: capabilities(false))
            }
        }
    }

    func testReasoningLevelValidationAndExplicitAutomatic() async throws {
        let catalog = try JSONDecoder().decode(CodeCapabilities.self, from: Data("""
        {"enabled":true,"version":1,"canCreate":true,"canReview":true,"targets":[{"id":"calendar","host":"QA","name":"Calendar","branch":"develop"}],"turnModels":true,
         "model":"synthetic","models":["synthetic","alternate","fixed"],
         "reasoningEfforts":{"synthetic":["none","low","low","high",""],"alternate":["xhigh","max"]}}
        """.utf8))
        XCTAssertEqual(catalog.reasoningLevels(for: "synthetic"), ["none", "low", "high"])
        XCTAssertEqual(catalog.reasoningLevels(for: "fixed"), [])
        XCTAssertFalse(catalog.supports(.level("xhigh"), for: "synthetic"))
        for paired in [false, true] {
            let api = CodeSessionsClient(api: client("effort"), isPaired: paired)
            let created = try await api.create(
                targetId: "calendar", prompt: "Fix test",
                options: .init(reasoningEffort: .level("high")),
                capabilities: catalog, requestId: UUID()
            )
            XCTAssertEqual(created.reasoningEffort, "high")
            XCTAssertEqual(created.history?.first?.reasoningEffort, "high")
            let automatic = try await api.turn(
                created, prompt: "Reset",
                options: .init(reasoningEffort: .automatic),
                capabilities: catalog, requestId: UUID()
            )
            XCTAssertNil(automatic.reasoningEffort)
            let queued = try await api.queue(automatic, prompt: "Queue", model: "alternate",
                                             reasoningEffort: .level("xhigh"), capabilities: catalog, requestId: UUID())
            XCTAssertEqual(queued.queuedModel, "alternate")
            XCTAssertEqual(queued.queuedReasoningEffort, "xhigh")
            await assertCodeFailure(.invalidResponse, "Sent an unavailable reasoning level") {
                _ = try await api.turn(
                    created, prompt: "Refuse",
                    options: .init(model: "fixed", reasoningEffort: .level("high")),
                    capabilities: catalog, requestId: UUID()
                )
            }
            await assertCodeFailure(.invalidResponse, "Sent an unsupported queued effort") {
                _ = try await api.queue(automatic, prompt: "Refuse", reasoningEffort: .level("xhigh"),
                                        capabilities: catalog, requestId: UUID())
            }
        }
    }

    func testNewestContextMustIncludeCompaction() throws {
        func sample(_ seconds: Int, accuracy: String = "estimated") throws -> CodeSession.Activity {
            try JSONDecoder().decode(CodeSession.Activity.self, from: Data("""
            {"id":"x","status":"running","startedAt":"2026-12-23T08:10:00Z",
             "context":{"inputTokens":80,"usableTokens":1000,"windowTokens":1200,"reservedOutputTokens":200,
                        "accuracy":"\(accuracy)","at":"2026-12-23T08:10:\(seconds)Z"},
             "entries":[{"kind":"compaction","at":"2026-12-23T08:10:20Z","text":"Compacted"}]}
            """.utf8))
        }
        XCTAssertNil(try sample(19).latestContext)
        XCTAssertNil(try sample(21, accuracy: "unavailable").latestContext)
        XCTAssertEqual(try sample(21).latestContext?.percentage, "≈8%")
        XCTAssertEqual(try sample(22, accuracy: "measured").latestContext?.percentage, "8%")
    }

    func testContextDisplaysPartialPercentAndRejectsInconsistentBudgets() throws {
        func percent(_ input: Int, _ reserve: Int = 128000) throws -> String? {
            try JSONDecoder().decode(CodeSession.Activity.Context.self, from: Data("""
            {"inputTokens":\(input),"usableTokens":922000,"windowTokens":1050000,
             "reservedOutputTokens":\(reserve),"accuracy":"measured","at":"2026-12-23T08:10:00Z"}
            """.utf8)).percentage
        }
        XCTAssertEqual(try percent(2739), "<1%")
        XCTAssertEqual(try percent(0), "0%")
        XCTAssertEqual(try percent(921999), "99%")
        XCTAssertEqual(try percent(922000), "100%")
        XCTAssertNil(try percent(922001))
        XCTAssertNil(try percent(1000, 129000))
    }

    func testInteractionRenewsBeforeSending() async throws {
        let config = URLSessionConfiguration.ephemeral
        config.protocolClasses = [CodeProtocol.self]
        let workspace = try CodeWorkspaceClient(
            endpoint: CodeTestServer.endpoint("resume"), codeToken: "synthetic",
            expiresAt: Date().addingTimeInterval(120).ISO8601Format(), session: URLSession(configuration: config),
            renewable: true, issuedAt: Date().addingTimeInterval(-3480))
        let reply = try await workspace.sessions.create(targetId: "calendar", prompt: "Fix test",
            requestId: UUID(uuidString: "12345678-1234-1234-1234-123456789012")!)
        XCTAssertEqual(reply.id, "calendar")
        XCTAssertEqual(workspace.expiresAt, "2099-01-01T00:00:00Z")
    }

    func testActivityContextAndScopedDetail() async throws {
        let turn = try JSONDecoder().decode(CodeSession.Turn.self, from: Data("""
        {"activity":{"id":"run","status":"completed","startedAt":"2026-12-25T12:20:00Z","inputTokens":84000,
        "context":{"inputTokens":1499,"windowTokens":5000,"usableTokens":4000,"reservedOutputTokens":1000,
        "accuracy":"estimated","at":"2026-12-25T12:20:00Z"},
        "entries":[{"kind":"tool","text":"Edited","at":"now","operation":"edit","path":"Example.swift",
        "id":"00000000-0000-4000-8000-000000000001","hasDetail":true,"additions":1,"deletions":1},
        {"kind":"tool","text":"Ran","at":"now","id":"00000000-0000-4000-8000-000000000002"},
        {"kind":"tool","text":"Ran","at":"now","id":"../bad","hasDetail":true}]}}
        """.utf8))
        let activity = try XCTUnwrap(turn.activity)
        XCTAssertEqual(activity.context?.percentage, "≈37%")
        XCTAssertEqual(activity.context?.timestamp, activity.start)
        XCTAssertEqual(activity.entries[0].additions, 1)
        for paired in [true, false] {
            let api = CodeSessionsClient(api: client("evidence"), isPaired: paired)
            let detail = try await api.activityDetail(sessionID: "calendar", entry: activity.entries[0])
            XCTAssertEqual(detail.files.first?.lines.last?.after, 3)
            XCTAssertEqual(detail.output, "12 tests passed")
            XCTAssertTrue(detail.truncated)
            for invalid in activity.entries.dropFirst() {
                await assertCodeFailure(.invalidResponse, "An entry without a valid detail reference must not trigger a request") {
                    _ = try await api.activityDetail(sessionID: "calendar", entry: invalid)
                }
            }
        }
    }

    func testRenewalUsesPairedCredentialAndUpdatesSharedDeadline() async throws {
        let config = URLSessionConfiguration.ephemeral
        config.protocolClasses = [CodeProtocol.self]
        let workspace = try CodeWorkspaceClient(
            endpoint: CodeTestServer.endpoint("renew"), codeToken: "synthetic",
            expiresAt: Date().addingTimeInterval(120).ISO8601Format(), session: URLSession(configuration: config),
            renewable: true, issuedAt: Date().addingTimeInterval(-3480))
        let copy = workspace
        let sessions = workspace.sessions
        XCTAssertLessThan(try XCTUnwrap(workspace.renewalDate), Date())
        try await workspace.renewIfDue()
        XCTAssertEqual(copy.expiresAt, "2099-01-01T00:00:00Z")
        XCTAssertNil(copy.renewalDate)
        try await copy.renewIfDue()
        let session = try await sessions.detail(id: "calendar")
        XCTAssertEqual(session.id, "calendar")
    }

    func testRenewalDenialInvalidatesPreviouslyCreatedHandles() async throws {
        let config = URLSessionConfiguration.ephemeral
        config.protocolClasses = [CodeProtocol.self]
        let workspace = try CodeWorkspaceClient(
            endpoint: CodeTestServer.endpoint("revoked"), codeToken: "synthetic",
            expiresAt: Date().addingTimeInterval(120).ISO8601Format(), session: URLSession(configuration: config),
            renewable: true, issuedAt: Date().addingTimeInterval(-3480))
        let sessions = workspace.sessions
        await assertCodeFailure(.missingBearerToken, "Access was revoked") {
            try await workspace.renewIfDue()
        }
        XCTAssertNil(workspace.renewalDate)
        XCTAssertLessThan(try XCTUnwrap(workspace.expiration), Date())
        await assertCodeFailure(.missingBearerToken, "An old handle must not send another request") {
            _ = try await sessions.detail(id: "calendar")
        }
    }

    func testConversationActivityGroupsPublicEventsAndPreservesCompaction() throws {
        let turn = try JSONDecoder().decode(CodeSession.Turn.self, from: Data("""
        {"activity":{"id":"run","status":"completed",
          "startedAt":"2026-12-23T08:10:00.000Z","finishedAt":"2026-12-23T08:11:01Z",
          "inputTokens":413,"outputTokens":0,"omitted":4,
          "entries":[
            {"kind":"progress","text":"Checking","at":"2026-12-23T08:10:01Z"},
            {"kind":"reasoning","text":"Public summary","at":"2026-12-23T08:10:10Z"},
            {"kind":"tool","text":"Tests passed","at":"2026-12-23T08:10:59Z"},
            {"kind":"compaction","text":"Context automatically compacted","at":"2026-12-23T08:11:00Z"},
            {"kind":"unknown","text":"Ignore","at":"2026-12-23T08:11:01Z"}]}}
        """.utf8))
        let run = try XCTUnwrap(turn.activity)
        XCTAssertEqual(run.duration(now: .distantFuture), 61)
        XCTAssertEqual(run.updates.map(\.text), ["Checking", "Tests passed"])
        XCTAssertEqual(run.reasoning.map(\.text), ["Public summary"])
        XCTAssertEqual(run.compactions.map(\.text), ["Context automatically compacted"])
        XCTAssertEqual(run.omitted, 4)
        XCTAssertEqual(run.inputTokens, 413)
        XCTAssertEqual(run.outputTokens, 0)
        let legacy = try JSONDecoder().decode(CodeSession.Turn.self, from: Data(#"{"prompt":"Update"}"#.utf8))
        XCTAssertNil(legacy.activity)
    }

    func testQueueIsAttemptScopedAndOnlyOneCanBePending() async throws {
        let api = CodeSessionsClient(api: client("queue"), isPaired: true)
        let session = try await api.detail(id: "calendar")
        let activity = try XCTUnwrap(session.history?.first?.activity)
        XCTAssertEqual(activity.duration(now: .distantPast), 0)
        XCTAssertNil(activity.finish)
        XCTAssertNil(activity.inputTokens)
        XCTAssertTrue(session.canQueue)
        let requestId = UUID(uuidString: "12345678-1234-1234-1234-123456789012")!
        let catalog = try JSONDecoder().decode(CodeCapabilities.self, from: Data("""
        {"enabled":true,"version":1,"canCreate":true,"canReview":true,"targets":[{"id":"calendar","host":"QA","name":"Calendar","branch":"develop"}]}
        """.utf8))
        let queued = try await api.queue(session, prompt: " Check DST ", capabilities: catalog, requestId: requestId)
        XCTAssertEqual(queued.queuedPrompt, "Check DST")
        XCTAssertFalse(queued.canQueue)
        await assertCodeFailure(.invalidResponse, "Unexpected second queued follow-up") {
            _ = try await api.queue(queued, prompt: "Replace", capabilities: catalog, requestId: UUID())
        }
    }

    func testSteerIsIndependentOfQueuedWorkAndChecksItsOwnReceipt() async throws {
        let client = CodeSessionsClient(api: client("steer"), isPaired: true)
        let session = try await client.detail(id: "calendar")
        let catalog = try JSONDecoder().decode(CodeCapabilities.self, from: Data("""
        {"enabled":true,"version":1,"canCreate":true,"canReview":true,"steering":true,
         "targets":[{"id":"calendar","host":"QA","name":"Calendar","branch":"develop"}]}
        """.utf8))
        XCTAssertFalse(catalog.allowsQueue(session))
        XCTAssertTrue(catalog.allowsSteer(session))
        let requestId = UUID(uuidString: "12345678-1234-1234-1234-123456789012")!
        for invalid in [" \n ", String(repeating: "🙂", count: 2001)] {
            await assertCodeFailure(.invalidResponse, "Unexpected guidance") {
                _ = try await client.steer(session, prompt: invalid, capabilities: catalog, requestId: requestId)
            }
        }
        let receipt = try await client.steer(session, prompt: " Check DST ", capabilities: catalog, requestId: requestId)
        XCTAssertEqual(receipt.steering?.first?.status, "pending")
        XCTAssertEqual(receipt.queuedPrompt, "Other work")
        XCTAssertEqual(receipt.history?.first?.steering?.first?.status, "undelivered")
        await assertCodeFailure(.invalidResponse, "Unrelated receipt accepted") {
            _ = try await client.steer(session, prompt: "Different guidance", capabilities: catalog, requestId: requestId)
        }
    }

    func testPairedAndAssistantCanAnswerSkipAndRenameDuringWork() async throws {
        for paired in [true, false] {
            let api = CodeSessionsClient(api: client("question"), isPaired: paired)
            let catalog = try await api.capabilities()
            let summary = try await api.page(after: nil).sessions.first
            let session = try await api.detail(id: "calendar")
            let question = try XCTUnwrap(session.question)
            XCTAssertEqual(summary?.question, question)
            XCTAssertEqual(question.options, ["UTC", "Local"])
            XCTAssertEqual(session.compaction?.state, "compacting")
            let renamed = try await api.rename(session, to: "  Calendar cleanup  ", capabilities: catalog)
            XCTAssertEqual(renamed.title, "Calendar cleanup")
            XCTAssertEqual(renamed.question, question)
            let result = try await api.answer(renamed, question: question, reply: .answer(" UTC "), capabilities: catalog)
            XCTAssertNil(result.question)
            XCTAssertEqual(result.compaction?.state, "compacted")
            XCTAssertEqual(result.compaction?.at, "2026-12-23T12:01:00Z")
            XCTAssertEqual(result.history?.first?.clarifications?.first?.answer, "UTC")
            let skippedEntry = try XCTUnwrap(result.history?.first?.clarifications?.last)
            XCTAssertEqual(skippedEntry.question, "Announce changes?")
            XCTAssertNil(skippedEntry.answer)
            let skipped = try await api.answer(session, question: question, reply: .skip, capabilities: catalog)
            XCTAssertNil(skipped.question)
            XCTAssertEqual(skipped.state, "review")
        }
    }

    func testGroupedRepliesAreCompleteAndSentInTheOriginalOrder() async throws {
        for paired in [true, false] {
            let api = CodeSessionsClient(api: client("grouped"), isPaired: paired)
            let capabilities = try await api.capabilities()
            let session = try await api.detail(id: "calendar")
            let group = try XCTUnwrap(session.question)
            XCTAssertTrue(group.validGroup)
            XCTAssertEqual(group.items?.first?.draft, "UTC")
            let result = try await api.answerAll(
                session, question: group,
                replies: ["style": .answer("  Short  "), "notify": .skip, "time": .answer("UTC")],
                capabilities: capabilities
            )
            XCTAssertNil(result.question)
        }
    }

    func testGroupRejectsMissingInvalidMismatchedAndLegacyReplies() async throws {
        let api = client("grouped").codeSessions
        let capabilities = try await api.capabilities()
        let session = try await api.detail(id: "calendar")
        let group = try XCTUnwrap(session.question)
        let legacy = try await client("question").codeSessions.capabilities()
        let old = try await client("question").codeSessions.detail(id: "calendar")
        let complete: [String: CodeSession.Question.Reply] = ["time": .skip, "style": .skip, "notify": .skip]
        let samples: [(CodeSession, CodeCapabilities, [String: CodeSession.Question.Reply])] = [
            (session, capabilities, ["time": .answer("UTC")]),
            (session, capabilities, ["time": .skip, "style": .skip, "other": .skip]),
            (session, capabilities, ["time": .skip, "style": .skip, "notify": .answer(" ")]),
            (old, capabilities, complete),
            (session, legacy, complete)
        ]
        for (snapshot, catalog, replies) in samples {
            await assertCodeFailure(.invalidResponse, "An incomplete or stale group was sent") {
                _ = try await api.answerAll(snapshot, question: group, replies: replies, capabilities: catalog)
            }
        }
        await assertCodeFailure(.invalidResponse, "Single-question submission must not skip a group") {
            _ = try await api.answer(session, question: group, reply: .skip, capabilities: capabilities)
        }
    }

    func testSessionQuestionsRejectStaleAndUnsupportedOperations() async throws {
        let api = client("question").codeSessions
        let catalog = try await api.capabilities()
        let legacy = try await client().codeSessions.capabilities()
        let session = try await api.detail(id: "calendar")
        let question = try XCTUnwrap(session.question)
        let old = try await client().codeSessions.detail(id: "calendar")
        XCTAssertNil(old.question)
        XCTAssertNil(old.compaction)
        await assertCodeFailure(.invalidResponse, "Unexpected answer without a matching active question") {
            _ = try await api.answer(old, question: question, reply: .skip, capabilities: catalog)
        }
        await assertCodeFailure(.invalidResponse, "Unexpected answer on a legacy server") {
            _ = try await api.answer(session, question: question, reply: .skip, capabilities: legacy)
        }
        await assertCodeFailure(.invalidResponse, "Unexpected rename on a legacy server") {
            _ = try await api.rename(session, to: "Title", capabilities: legacy)
        }
        XCTAssertFalse(CodeSession.acceptsTitle("Two\nlines"))
        XCTAssertFalse(CodeSession.acceptsTitle(String(repeating: "a", count: 121)))
        XCTAssertFalse(CodeSession.Question.accepts(" \n "))
        XCTAssertTrue(CodeSession.Question.accepts(String(repeating: "🧩", count: 2000)))
        XCTAssertFalse(CodeSession.Question.accepts(String(repeating: "🧩", count: 2001)))
    }

    func testInterruptedCheckoutNeedsTwoSeparateDecisions() async throws {
        let api = CodeSessionsClient(api: client("recovery"), isPaired: true)
        let initial = try await api.detail(id: "calendar")
        let caps = try await api.capabilities()
        XCTAssertTrue(caps.allows(.snapshot, for: initial))
        XCTAssertFalse(caps.allows(.recover, for: initial))
        XCTAssertFalse(initial.canContinue)
        let unauthorized = try JSONDecoder().decode(CodeCapabilities.self, from: Data(
            #"{"version":1,"enabled":true,"canReview":true,"canCreate":true,"targets":[],"interactive":false,"actions":["recover","snapshot"]}"#.utf8
        ))
        XCTAssertFalse(unauthorized.allows(.snapshot, for: initial))
        let key = UUID(uuidString: "12345678-1234-1234-1234-123456789012")!
        let inspected = try await api.act(.snapshot, on: initial, capabilities: caps, requestId: key)
        XCTAssertEqual(inspected.state, "blocked")
        XCTAssertFalse(caps.allows(.snapshot, for: inspected))
        XCTAssertTrue(caps.allows(.recover, for: inspected))
        XCTAssertFalse(unauthorized.allows(.recover, for: inspected))
        XCTAssertFalse(caps.allows(.commit, for: inspected))
        let second = UUID(uuidString: "12345678-1234-1234-1234-123456789013")!
        let verified = try await api.act(.recover, on: inspected, capabilities: caps, requestId: second)
        XCTAssertEqual(verified.state, "review")
        XCTAssertFalse(caps.allows(.recover, for: verified))
        XCTAssertTrue(caps.allows(.rerun, for: verified))
    }

    func testAssistantDraftApprovalSendsExactReviewedRevisionAndTitle() async throws {
        let api = client("publication").codeSessions
        let caps = try JSONDecoder().decode(CodeCapabilities.self, from: Data(
            #"{"version":1,"enabled":true,"canReview":true,"canCreate":true,"targets":[],"actions":["draft"]}"#.utf8
        ))
        let item = try await api.detail(id: "calendar")
        let request = UUID(uuidString: "12345678-1234-1234-1234-123456789012")!
        let result = try await api.act(.draft, on: item, capabilities: caps, body: "Update calendar", requestId: request)
        XCTAssertEqual(result.version, 5)
        let repository = "example/calendar"
        XCTAssertEqual(result.pullRequest, "https://github.com/\(repository)/pull/8")
    }

    func testFreshnessIncludesSessionVersionAndSupportsOlderServers() async throws {
        let api = client("local").codeSessions
        let current = try await api.detail(id: "calendar")
        let local = try await api.capabilities()
        XCTAssertTrue(local.verifiesWorktree(current))
        let managed = try await client().codeSessions.capabilities()
        XCTAssertFalse(managed.verifiesWorktree(current))
        let ok = try await api.freshness(of: current)
        let dirty = try await client("changed").codeSessions.freshness(of: current)
        let stale = try await client("newer").codeSessions.freshness(of: current)
        XCTAssertEqual(ok, .current)
        XCTAssertEqual(dirty, .changed)
        XCTAssertEqual(stale, .newerVersion)
    }

    func testReviewModelChangeOnlyWhenTurnSupportIsAdvertised() async throws {
        func catalog(_ choices: [String], enabled: Bool = true) throws -> CodeCapabilities {
            let value: [String: Any] = ["enabled":true, "version":1, "targets":[], "canCreate":true,
                                        "canReview":true, "turnModels":enabled, "models":choices]
            return try JSONDecoder().decode(CodeCapabilities.self, from: JSONSerialization.data(withJSONObject: value))
        }
        XCTAssertTrue(try catalog(["alpha", "alpha"]).selectableTurnModels.isEmpty)
        XCTAssertTrue(try catalog(["alpha", "beta"], enabled: false).selectableTurnModels.isEmpty)
        let catalogWithChoices = try catalog(["synthetic", "alternate"])
        XCTAssertEqual(catalogWithChoices.selectableTurnModels, ["synthetic", "alternate"])
        let api = client("pick").codeSessions
        let key = UUID(uuidString: "12345678-1234-1234-1234-123456789012")!
        let initial = try await api.create(
            targetId: "calendar", prompt: "Fix test",
            options: .init(model: "alternate"),
            requestId: key
        )
        let stopped = try await api.stop(initial, requestId: key)
        for caps in [nil, catalogWithChoices] {
            await assertCodeFailure(.invalidResponse, "Sent an unsupported model") {
                _ = try await api.turn(
                    stopped, prompt: "Rerun tests",
                    options: .init(model: caps == nil ? "alternate" : "unknown"),
                    capabilities: caps, requestId: key
                )
            }
        }
        let next = try await api.turn(
            stopped, prompt: "Rerun tests",
            options: .init(model: "alternate"),
            capabilities: catalogWithChoices, requestId: key
        )
        XCTAssertEqual(next.model, "alternate")
        XCTAssertEqual(next.history?.first?.model, "synthetic")
    }

    func testInspectionBindsApprovedBranchTipToCreate() async throws {
        let api = client("local").codeSessions
        let caps = try await api.capabilities()
        let target = try XCTUnwrap(caps.targets.first)
        let checkout = try await api.inspect(target)
        XCTAssertEqual(checkout.changed, 2)
        XCTAssertEqual(checkout.paths, ["docs/testing.md"])
        let key = UUID(uuidString: "12345678-1234-1234-1234-123456789012")!
        _ = try await api.create(
            targetId: target.id, prompt: "Fix test",
            workspace: .init(expectedBase: checkout.base),
            requestId: key
        )
    }

    func testDebugConsentRequiresPairedTargetAndNeverAppliesToQueue() async throws {
        let catalog = try JSONDecoder().decode(CodeCapabilities.self, from: Data("""
            {"enabled":true,"version":1,"canCreate":true,"canReview":true,
            "targets":[{"id":"calendar","name":"Calendar","host":"Docker","branch":"develop","agentDebug":true}]}
            """.utf8))
        let api = CodeSessionsClient(api: client("debug"), isPaired: true)
        let key = UUID(uuidString: "12345678-1234-1234-1234-123456789012")!
        for rejected in [client().codeSessions, api] {
            await assertCodeFailure(.invalidResponse, "Sent a debug grant without an eligible target and paired session") {
                _ = try await rejected.create(
                    targetId: rejected.isPaired ? "missing" : "calendar", prompt: "Fix test",
                    options: .init(allowDebug: true),
                    capabilities: catalog, requestId: key
                )
            }
        }
        let running = try await api.create(
            targetId: "calendar", prompt: "Fix test",
            options: .init(allowDebug: true),
            capabilities: catalog, requestId: key
        )
        XCTAssertFalse(catalog.allowsAgentDebug(targetId: "calendar", task: running))
        let stopped = try await api.stop(running, requestId: key)
        let queued = try await api.turn(
            stopped, prompt: "Rerun tests",
            options: .init(allowDebug: true),
            capabilities: catalog, requestId: key
        )
        XCTAssertFalse(catalog.allowsAgentDebug(targetId: "calendar", task: queued))
        await assertCodeFailure(.invalidResponse, "Sent debug consent after losing the grant") {
            _ = try await api.turn(
                stopped, prompt: "Rerun tests",
                options: .init(allowDebug: true),
                capabilities: nil, requestId: key
            )
        }
    }

    func testDebugEvidenceRejectsExternalAndOversizedImages() throws {
        let remoteImage = CodeTestServer.endpoint("example").appendingPathComponent("test.jpg")
        let signature = Data([0xff, 0xd8, 0xff]).base64EncodedString()
        for jpeg in [remoteImage.absoluteString, signature + String(repeating: "A", count: 500_000)] {
            let data = try JSONSerialization.data(withJSONObject: ["label": "Before", "revision": "abc", "jpeg": jpeg])
            let capture = try JSONDecoder().decode(CodeDebugEvidence.self, from: data)
            XCTAssertNil(capture.capture)
        }
    }

    func testDebugOnlyLeaseRejectsShellOperations() async throws {
        let config = URLSessionConfiguration.ephemeral
        config.protocolClasses = [CodeProtocol.self]
        let workspace = try CodeWorkspaceClient(
            endpoint: CodeTestServer.endpoint("debug"), codeToken: "synthetic",
            expiresAt: nil, session: URLSession(configuration: config))
        let shell = try JSONDecoder().decode(CodeShell.self, from: Data("""
            {"id":"debug","revision":"abc","output":"","sequence":1,"debugOnly":true}
            """.utf8))
        await assertCodeFailure(.invalidResponse, "Unexpected shell input") {
            _ = try await workspace.sendLine("pwd", to: shell, sessionID: "calendar")
        }
        await assertCodeFailure(.invalidResponse, "Unexpected shell interrupt") {
            _ = try await workspace.interrupt(shell, sessionID: "calendar")
        }
    }

    private func client(_ route: String = "pilot") -> GaiaClient {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.protocolClasses = [CodeProtocol.self]
        return GaiaClient(endpoint: URL(string: "https://\(route).invalid/api/v1")!,
                          session: URLSession(configuration: configuration)) { _ in "synthetic" }
    }

    func testNewTaskChoosesFromCatalogWithoutChangingExistingSession() async throws {
        let data = Data(#"{"enabled":true,"version":1,"canCreate":true,"canReview":true,"targets":[],"model":"recommended","models":["alternate","recommended","alternate",""]}"#.utf8)
        let caps = try JSONDecoder().decode(CodeCapabilities.self, from: data)
        XCTAssertEqual(caps.selectableModels, ["alternate","recommended"])
        let key = UUID(uuidString: "12345678-1234-1234-1234-123456789012")!
        _ = try await client("pick").codeSessions.create(
            targetId: "calendar", prompt: "Fix test",
            options: .init(model: "alternate"),
            requestId: key
        )
    }

    func testCreateRetryStopAndContinue() async throws {
        let api = client().codeSessions
        let catalog = try await api.capabilities()
        XCTAssertTrue(catalog.available)
        XCTAssertEqual(catalog.targets.first?.branch, "develop")
        let key = UUID(uuidString: "12345678-1234-1234-1234-123456789012")!
        let initial = try await api.create(targetId: "calendar", prompt: "Fix test", requestId: key)
        let retry = try await api.create(targetId: "calendar", prompt: "Fix test", requestId: key)
        XCTAssertEqual(initial.id, retry.id)
        XCTAssertFalse(retry.supersedes(initial))
        XCTAssertTrue(initial.canStop)
        let stopped = try await api.stop(initial, requestId: key)
        XCTAssertFalse(stopped.canStop)
        XCTAssertTrue(stopped.canContinue)
        let turn = try await api.turn(stopped, prompt: "Rerun tests", requestId: key)
        XCTAssertTrue(turn.supersedes(stopped))
        let detail = try await api.detail(id: initial.id)
        XCTAssertFalse(turn.supersedes(detail))
        XCTAssertTrue(detail.supersedes(initial))
        XCTAssertEqual(detail.review?.checks.first?.status, "passed")
        let page = try await api.list()
        XCTAssertEqual(page.first?.id, detail.id)
    }

    func testOlderSessionsDeduplicatesAndPreservesLatestVersion() async throws {
        let list: () async throws -> [CodeSession] = client("pages").codeSessions.list
        let sessions = try await list()
        XCTAssertEqual(sessions.map(\.id), ["calendar", "archive"])
        XCTAssertEqual(sessions.first?.version, 4)
    }

    func testAppendingOverlappingPagesUpdatesInPlaceAndPreservesOrder() async throws {
        let api = client("pages").codeSessions
        let first = try await api.page()
        let page: (String?) async throws -> CodeSessionsClient.Page = api.page(after:)
        let second = try await page(first.next)
        let merged = first.appending(to: second.sessions + second.sessions)
        XCTAssertEqual(merged.map(\.id), ["calendar", "archive"])
        XCTAssertEqual(merged.map(\.version), [4, 3])
        XCTAssertEqual(second.appending(to: merged).map(\.version), [4, 3])
    }

    func testUnknownStateAndVersionRemainReadOnly() async throws {
        let api = client("future").codeSessions
        let capabilities = try await api.capabilities()
        XCTAssertFalse(capabilities.available)
        let future = try await api.detail(id: "calendar")
        XCTAssertFalse(future.canStop || future.canContinue || future.isActive)
        await assertCodeFailure(.invalidResponse, "Attempted mutation for a future server state") {
            _ = try await api.stop(future, requestId: UUID())
        }
    }

    func testUnavailableDeniedAndConflict() async throws {
        await assertCodeFailure(.http(404), "Expected unavailable") {
            _ = try await client("old").codeSessions.capabilities()
        }
        await assertCodeFailure(.http(403), "Expected denied") {
            _ = try await client("revoked").codeSessions.detail(id: "calendar")
        }
        let stale = try await client().codeSessions.detail(id: "calendar")
        await assertCodeFailure(.http(409), "Expected conflict") {
            _ = try await client("conflict").codeSessions.turn(stale, prompt: "Rerun tests", requestId: UUID())
        }
    }

    func testSessionIdentityAndCancellation() async throws {
        let api = client().codeSessions
        await assertCodeFailure(.invalidURL, "Accepted a path") {
            _ = try await api.detail(id: "../other")
        }
        await assertCodeFailure(.invalidResponse, "Displayed another session") {
            _ = try await client("mismatch").codeSessions.detail(id: "calendar")
        }
        let revoked = GaiaClient(endpoint: CodeTestServer.endpoint("denied"),
                                 captureSession: { { throw CancellationError() } },
                                 bearerToken: nil)
        await assertCodeFailure(.cancelled, "Used a stale authority") {
            _ = try await revoked.codeSessions.list()
        }
    }

    func testCanonicalUnicodeEquivalenceDoesNotReplaceAnOpaqueSession() throws {
        func session(_ id: String, version: Int) throws -> CodeSession {
            try JSONDecoder().decode(CodeSession.self, from: Data("""
            {"id":"\(id)","title":"Fix","repository":"Calendar","branch":"main","host":"QA",
             "model":"fixture","state":"review","version":\(version),"updatedAt":"2026-01-01T00:00:00Z"}
            """.utf8))
        }
        let current = try session("caf\u{e9}", version: 1)
        let unrelated = try session("cafe\u{301}", version: 2)
        XCTAssertFalse(unrelated.supersedes(current))
        XCTAssertThrowsError(try client().codeSessions.checked(unrelated, id: current.id))
    }
}

private final class CodeProtocol: URLProtocol {
    override class func canInit(with _: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
    override func stopLoading() { /* The fixture replies synchronously. */ }
    override func startLoading() {
        let url = request.url!
        XCTAssertEqual(request.value(forHTTPHeaderField: "Authorization"), "Bearer synthetic")
        let status = ["old.invalid": 404, "revoked.invalid": 403, "conflict.invalid": 409][url.host ?? ""]
        let content = status == nil ? responseBody(url) : ""
        let response = HTTPURLResponse(url: url, statusCode: status ?? (request.httpMethod == "POST" ? 202 : 200),
                                       httpVersion: nil, headerFields: nil)!
        client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
        client?.urlProtocol(self, didLoad: Data(content.utf8))
        client?.urlProtocolDidFinishLoading(self)
    }

    private func responseBody(_ url: URL) -> String {
        let future = url.host == "future.invalid"
        let id = url.host == "mismatch.invalid" ? "other" : "calendar"
        func snapshot(_ state: String, _ version: Int) -> String {
            """
            {"id":"\(id)","title":"Fix test","repository":"Calendar","branch":"develop","host":"Local Docker",
            "model":"synthetic","state":"\(state)","version":\(version),"targetId":"calendar","updatedAt":"2026-12-23T12:00:00Z","future":1,
            "review":{"revision":"rev-1","diff":"-old\\n+new","truncated":false,
            "checks":[{"name":"Timezone","status":"passed","output":"1 passing"}]}}
            """
        }
        func question(_ version: Int = 4) -> String {
            snapshot("running", version).replacingOccurrences(
                of: #""future":1"#,
                with: """
                "question":{"id":"zone","text":"Which time zone?","options":["UTC","Local"]},
                "compaction":{"state":"compacting","at":"2026-12-23T12:00:00Z"}
                """
            )
        }
        if request.httpMethod == "POST" {
            var data = request.httpBody ?? Data()
            if data.isEmpty, let stream = request.httpBodyStream {
                stream.open()
                defer { stream.close() }
                var bytes = [UInt8](repeating: 0, count: 1024)
                let length = stream.read(&bytes, maxLength: 1024)
                if length > 0 { data = Data(bytes.prefix(length)) }
            }
            let body = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any]
            if url.host == "chat-code.invalid" {
                XCTAssertEqual(url.path, CodeTestServer.route("sessions"))
                XCTAssertEqual(body?["requestId"] as? String, "draft-" + String(repeating: "a", count: 64))
                XCTAssertEqual(body?["origin"] as? String, "A & B")
                XCTAssertEqual(body?["additionalTargetIds"] as? [String], [])
                XCTAssertEqual(body?["model"] as? String, "alternate")
                XCTAssertEqual(body?["targetId"] as? String, "calendar")
                XCTAssertNil(body?["draftId"])
                return snapshot("running", 1)
            }
            if url.host == "policy.invalid" {
                let revoke = url.lastPathComponent == "permissions"
                XCTAssertNil(body?["allowDebug"])
                XCTAssertEqual(body?["permissions"] as? [String: Bool], ["debug": !revoke, "autoApprove": !revoke])
                if revoke {
                    XCTAssertEqual(body?.count, 2)
                    XCTAssertEqual(body?["version"] as? Int, 3)
                    return snapshot("running", 4)
                }
                return (url.lastPathComponent == "turns" ? snapshot("running", 3) : snapshot("review", 2))
                    .replacingOccurrences(of: #""future":1"#, with: #""permissions":{"debug":true,"autoApprove":true}"#)
            }
            if url.host == "decision.invalid" {
                XCTAssertEqual(url.path, CodeTestServer.route("sessions/calendar/approval"))
                XCTAssertEqual(body?.count, 2)
                XCTAssertEqual(body?["approvalId"] as? String, "approval-1")
                return snapshot(body?["decision"] as? String == "approve" ? "running" : "stopped", 5)
            }
            if url.host == "effort.invalid" {
                switch url.lastPathComponent {
                case "sessions":
                    XCTAssertEqual(body?["reasoningEffort"] as? String, "high")
                    return snapshot("review", 2).replacingOccurrences(of: #""future":1"#,
                        with: #""reasoningEffort":"high","history":[{"reasoningEffort":"high"}]"#)
                case "turns":
                    XCTAssertTrue(body?["reasoningEffort"] is NSNull)
                    return snapshot("running", 3).replacingOccurrences(of: #""future":1"#, with: #""attempt":"lease""#)
                case "queue":
                    XCTAssertEqual(body?["model"] as? String, "alternate")
                    XCTAssertEqual(body?["reasoningEffort"] as? String, "xhigh")
                    return snapshot("running", 4).replacingOccurrences(of: #""future":1"#,
                        with: #""queuedModel":"alternate","queuedReasoningEffort":"xhigh","queuedPrompt":"Queue""#)
                default: XCTFail("Unexpected reasoning request")
                }
            }
            XCTAssertNil(body?["reasoningEffort"])
            if url.host == "renew.invalid" || (url.host == "resume.invalid" && url.lastPathComponent == "renew") {
                XCTAssertEqual(url.path, CodeTestServer.route("renew"))
                XCTAssertEqual(body?.count, 0)
                return #"{"expiresAt":"2099-01-01T00:00:00Z","renewable":false}"#
            }
            if url.host == "grouped.invalid" {
                XCTAssertEqual(url.path, CodeTestServer.route("sessions/calendar/answer"))
                XCTAssertEqual(body?.count, 2)
                XCTAssertEqual(body?["questionId"] as? String, "batch")
                let answers = body?["answers"] as? [[String: Any]]
                XCTAssertEqual(answers?.compactMap { $0["id"] as? String }, ["time", "style", "notify"])
                XCTAssertEqual(answers?.map(\.count), [2, 2, 2])
                XCTAssertEqual(answers?.compactMap { $0["answer"] as? String }, ["UTC", "Short"])
                XCTAssertEqual(answers?.last?["skip"] as? Bool, true)
                return snapshot("running", 5)
            }
            if url.host == "question.invalid" {
                XCTAssertEqual(body?.count, 2)
                if url.path == CodeTestServer.route("sessions/calendar/rename") {
                    XCTAssertEqual(body?["previousTitle"] as? String, "Fix test")
                    XCTAssertEqual(body?["title"] as? String, "Calendar cleanup")
                    return question(5).replacingOccurrences(of: "Fix test", with: "Calendar cleanup")
                }
                XCTAssertEqual(url.path, CodeTestServer.route("sessions/calendar/answer"))
                XCTAssertEqual(body?["questionId"] as? String, "zone")
                if body?["skip"] as? Bool == true {
                    XCTAssertNil(body?["answer"])
                    return snapshot("review", 6)
                }
                XCTAssertEqual(body?["answer"] as? String, "UTC")
                XCTAssertNil(body?["skip"])
                return snapshot("running", 6).replacingOccurrences(
                    of: #""future":1"#,
                    with: """
                    "compaction":{"state":"compacted","at":"2026-12-23T12:01:00Z"},
                    "history":[{"clarifications":[{"question":"Which time zone?","answer":"UTC"},{"question":"Announce changes?"}]}]
                    """
                )
            }
            if url.host == "debug.invalid", url.lastPathComponent != "stop" {
                XCTAssertEqual(body?["allowDebug"] as? Bool, true)
            } else {
                XCTAssertNil(body?["allowDebug"])
            }
            let recovery = body?["action"] as? String == "recover"
            XCTAssertEqual(body?["requestId"] as? String, recovery ? "12345678-1234-1234-1234-123456789013" : "12345678-1234-1234-1234-123456789012")
            switch url.path {
            case CodeTestServer.route("sessions/calendar/steer"):
                XCTAssertEqual(body?.count, 3)
                XCTAssertEqual(body?["attempt"] as? String, "lease")
                XCTAssertTrue(["Check DST", "Different guidance"].contains(body?["prompt"] as? String ?? ""))
                return snapshot("running", 5).replacingOccurrences(of: #""future":1"#, with: """
                    "attempt":"lease","queuedPrompt":"Other work","steerable":true,
                    "steering":[{"id":"12345678-1234-1234-1234-123456789012","prompt":"Check DST",
                                 "status":"pending","at":"2026-12-23T12:01:00Z"}],
                    "history":[{"steering":[{"id":"older","prompt":"Previous guidance",
                                             "status":"undelivered","at":"2026-12-23T11:23:00Z"}]}]
                    """)
            case CodeTestServer.route("sessions/calendar/queue"):
                XCTAssertEqual(body?["version"] as? Int, 4)
                XCTAssertEqual(body?["attempt"] as? String, "lease")
                XCTAssertEqual(body?["prompt"] as? String, "Check DST")
                return snapshot("running", 5).replacingOccurrences(
                    of: #""future":1"#, with: #""attempt":"lease","queuedPrompt":"Check DST""#
                )
            case CodeTestServer.route("sessions/calendar/actions"):
                if url.host == "publication.invalid" {
                    XCTAssertEqual(body?["action"] as? String, "draft")
                    XCTAssertEqual(body?["body"] as? String, "Update calendar")
                    XCTAssertEqual(body?["revision"] as? String, "rev-1")
                    XCTAssertEqual(body?["version"] as? Int, 4)
                    return snapshot("review", 5).replacingOccurrences(
                        of: #""future":1"#, with: #""pullRequest":"https://github.com/example/calendar/pull/8""#)
                }
                XCTAssertEqual(body?["version"] as? Int, recovery ? 5 : 4)
                XCTAssertEqual(body?["revision"] as? String, recovery ? "rev-1" : "base123")
                XCTAssertEqual(body?["action"] as? String, recovery ? "recover" : "snapshot")
                XCTAssertNil(body?["prompt"])
                return recovery ? snapshot("review", 6) : snapshot("blocked", 5)
            case CodeTestServer.route("sessions"):
                XCTAssertEqual(body?["expectedBase"] as? String, url.host == "local.invalid" ? String(repeating: "a", count: 40) : nil)
                XCTAssertEqual(body?["model"] as? String, url.host == "pick.invalid" ? "alternate" : nil)
                XCTAssertEqual(body?["targetId"] as? String, "calendar")
                XCTAssertEqual(body?["prompt"] as? String, "Fix test")
                return snapshot("running", 1)
            case CodeTestServer.route("sessions/calendar/stop"):
                XCTAssertEqual(body?["version"] as? Int, 1)
                XCTAssertNil(body?["prompt"])
                return snapshot("stopped", 2)
            case CodeTestServer.route("sessions/calendar/turns"):
                let alternate = url.host == "pick.invalid"
                XCTAssertEqual(body?["model"] as? String, alternate ? "alternate" : nil)
                XCTAssertEqual(body?["version"] as? Int, 2)
                XCTAssertEqual(body?["prompt"] as? String, "Rerun tests")
                if alternate {
                    return snapshot("queued", 3).replacingOccurrences(of: #""model":"synthetic""#,
                        with: #""model":"alternate","history":[{"model":"synthetic"}]"#)
                }
                return snapshot("queued", 3)
            default: XCTFail("Unknown POST")
            }
        }
        switch url.path {
        case CodeTestServer.route("sessions/calendar/activity/00000000-0000-4000-8000-000000000001"):
            XCTAssertEqual(request.httpMethod, "GET")
            return #"{"patch":"--- a/example\n+++ b/example\n@@ -3 +3 @@\n-old\n+new","output":"12 tests passed","truncated":true}"#
        case CodeTestServer.route("sessions/calendar/freshness"):
            return #"{"current":\#(url.host != "changed.invalid"),"version":\#(url.host == "newer.invalid" ? 5 : 4)}"#
        case CodeTestServer.route("repositories/status"):
            XCTAssertEqual(url.query, "target=calendar")
            return #"{"base":"\#(String(repeating: "a", count: 40))","changed":2,"paths":["docs/testing.md"],"check":true}"#
        case CodeTestServer.route("capabilities"):
            if url.host == "grouped.invalid" {
                return """
                {"enabled":true,"version":1,"canCreate":true,"canReview":true,"interactive":true,
                "targets":[],"questions":true,"groupedQuestions":true}
                """
            }
            if url.host == "question.invalid" {
                return """
                {"enabled":true,"version":1,"canCreate":true,"canReview":true,"interactive":true,
                "targets":[],"questions":true,"renameSessions":true}
                """
            }
            if url.host == "recovery.invalid" {
                return #"{"enabled":true,"version":1,"canCreate":true,"canReview":true,"interactive":true,"targets":[],"actions":["snapshot","recover","rerun","commit"]}"#
            }
            return """
            {"enabled":true,"version":\(future ? 2 : 1),"canCreate":true,"canReview":true,
            "worktreeStatus":\(url.host == "local.invalid"),
            "targets":[{"id":"calendar","name":"Calendar","branch":"develop","host":"Local Docker","local":\(url.host == "local.invalid")}]}
            """
        case CodeTestServer.route("sessions"):
            if url.host == "chat-code.invalid" {
                let query = URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems
                XCTAssertEqual(query?.first, URLQueryItem(name: "origin", value: "A & B"))
                let other = snapshot("review", 8).replacingOccurrences(of: #""future":1"#, with: #""origin":"Other""#)
                if query?.count == 1 { return #"{"sessions":[\#(other)],"next":"p2"}"# }
                XCTAssertEqual(query?.last, URLQueryItem(name: "cursor", value: "p2"))
                let row = snapshot("review", 4).replacingOccurrences(of: #""future":1"#,
                    with: #""origin":"A & B","draftId":"\#(String(repeating: "a", count: 64))""#)
                return #"{"sessions":[\#(snapshot("review", 9)),\#(row)]}"#
            }
            if url.host == "question.invalid" { return #"{"sessions":[\#(question())]}"# }
            if url.host == "pages.invalid" {
                if url.query == nil {
                    return #"{"sessions":[\#(snapshot("review",4))],"next":"old & 2"}"#
                }
                XCTAssertEqual(URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems,
                               [URLQueryItem(name:"cursor",value:"old & 2")])
                let other = snapshot("review", 3).replacingOccurrences(of:"calendar",with:"archive")
                return #"{"sessions":[\#(snapshot("review", 2)),\#(other)]}"#
            }
            return #"{"sessions":[\#(snapshot("review", 4))]}"#
        case CodeTestServer.route("sessions/calendar"):
            if url.host == "grouped.invalid" {
                return snapshot("running", 4).replacingOccurrences(of: #""future":1"#, with: """
                "question":{"id":"batch","text":"Calendar","options":[],"items":[
                  {"id":"time","text":"Time zone?","options":["UTC","Local"],"draft":"UTC"},
                  {"id":"style","text":"Format?","options":[]},
                  {"id":"notify","text":"Notify?","options":[],"skipped":true}
                ]}
                """)
            }
            if url.host == "question.invalid" { return question() }
            if url.host == "steer.invalid" {
                return snapshot("running", 4).replacingOccurrences(
                    of: #""future":1"#, with: #""attempt":"lease","queuedPrompt":"Other work","steerable":true"#)
            }
            if url.host == "queue.invalid" {
                return snapshot("running", 4).replacingOccurrences(
                    of: #""future":1"#, with: """
                    "attempt":"lease","history":[{"activity":{
                      "id":"sample","startedAt":"2026-12-23T08:11:40.100Z","status":"running","entries":[]
                    }}]
                    """
                )
            }
            if url.host == "publication.invalid" {
                return snapshot("review", 4).replacingOccurrences(
                    of: #""future":1"#, with: #""github":true,"destination":"example/calendar","commitSha":"a","pushed":"a","commitRevision":"rev-1""#)
            }
            if url.host == "recovery.invalid" {
                return #"{"id":"calendar","title":"Recovery","repository":"Test","branch":"develop","host":"Test","state":"blocked","model":"synthetic","version":4,"interruptedBase":"base123","updatedAt":"2026-12-23T12:00:00Z"}"#
            }
            return snapshot(future ? "newState" : "review", 4)
        default: XCTFail("Unknown GET"); return "{}"
        }
    }
}
