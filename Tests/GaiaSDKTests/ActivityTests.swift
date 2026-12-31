import Foundation
import GaiaSDK
import XCTest

final class ActivityTests: XCTestCase {
    func testAssignmentLimitStaysSeparateFromOwnerMetricsAndApproval() throws {
        let raw = ActivityTransport.payload(status: "review", revision: 2, actions: ["approve", "stop"])
        var plan = try XCTUnwrap(JSONSerialization.jsonObject(with: raw) as? [String: Any])
        plan["steps"] = [releaseStep("tag")]
        plan["permission"] = "review"
        plan["changesUsed"] = 1
        plan["changeLimit"] = 1
        let assignment = try JSONDecoder().decode(Delegation.self, from: JSONSerialization.data(withJSONObject: plan))
        XCTAssertEqual(assignment.changeLimit, 1)
        XCTAssertEqual(assignment.changesUsed, 1)
        XCTAssertTrue(assignment.changeLimitReached)
        XCTAssertEqual(assignment.commands, [.stop])

        let source = DelegationDraft(objective: "Review release", permission: .release, changeLimit: 0)
        let encoded = try XCTUnwrap(JSONSerialization.jsonObject(with: JSONEncoder().encode(source)) as? [String: Any])
        XCTAssertEqual(encoded["changeLimit"] as? Int, 0)
        XCTAssertNil(encoded["changesUsed"])

        let metrics: [String: Int] = [
            "pendingNotifications": 2, "oldestPendingSeconds": 120, "retries": 3,
            "duplicateChangesBlocked": 4, "completed": 12, "failed": 1, "uncertain": 2
        ]
        let state: [String: Any] = ["mode": "execute", "enabled": true, "context": true, "maxSteps": 16,
                                    "metrics": metrics, "ownerDailyLimit": 3, "dailyChangeLimit": 7]
        let result = try JSONDecoder().decode(DelegationCapabilities.self, from: JSONSerialization.data(withJSONObject: state))
        XCTAssertEqual(result.effectiveDailyLimit, 3)
        XCTAssertEqual(result.metrics?.oldestPendingSeconds, 120)
        XCTAssertEqual(result.metrics?.duplicateChangesBlocked, 4)
        XCTAssertEqual(result.metrics?.uncertain, 2)
    }

    func testReleaseCoordinationRequiresEveryRepositoryAction() throws {
        let actions = ["merge", "tag", "draft-release", "dispatch", "publish"]
        let steps = (actions + ["provenance"]).map(releaseStep)
        let plan = try release(status: "proposed", permission: "release", steps: steps)
        XCTAssertEqual(plan.commands, [.authorize, .stop])
        XCTAssertTrue(try policy(actions).permitsRelease(plan))
        for kind in actions {
            XCTAssertFalse(try policy(actions.filter { $0 != kind }).permitsRelease(plan))
        }
    }

    func testOwnerOperationsUseBearerWithoutKey() async throws {
        let config = URLSessionConfiguration.ephemeral
        config.protocolClasses = [ActivityTransport.self]
        let session = URLSession(configuration: config)
        let endpoint = try XCTUnwrap(URL(string: "https://activity.test/api/v1"))
        let anonymous = GaiaClient(endpoint: endpoint, apiKey: "test", session: session)
        do {
            _ = try await anonymous.activity.summary()
            XCTFail("Expected an owner session")
        } catch NetworkError.missingBearerToken { /* Unauthenticated requests must fail. */ }
        XCTAssertThrowsError(try GaiaOperation.getDelegation(id: "../users"))
        XCTAssertEqual(try GaiaOperation.commandDelegation(id: "1").access, .bearer)
        let api = GaiaClient(endpoint: endpoint, apiKey: "test", session: session) { _ in "fixture" }.activity
        let capabilities = try await api.capabilities()
        XCTAssertEqual(capabilities.permissions, [.track, .prepare, .review])
        XCTAssertTrue(capabilities.permitsApproval("remind"))
        XCTAssertFalse(capabilities.permitsApproval("draft-pr"))
        XCTAssertFalse(capabilities.permitsApproval("future"))
        let frozen = try await api.setFrozen(true, policy: capabilities)
        XCTAssertTrue(frozen.canManagePolicy)
        XCTAssertFalse(frozen.permitsApproval("workflow"))
        XCTAssertFalse(frozen.permitsApproval("remind"))
        let page = try await api.list(.history, after: "a&b")
        XCTAssertEqual(page.partial, ["workflow"])
        let draft = DelegationDraft(objective: "Follow the release", steps: ["Check release"])
        let proposed = try await api.propose(draft)
        XCTAssertEqual(proposed.commands, [.start, .stop])
        let started = try await api.decide(.start, on: proposed, requestID: ActivityTransport.requestID)
        XCTAssertEqual(started.commands, [.check, .stop])
        do {
            _ = try await api.decide(.approve, on: started, requestID: UUID())
            XCTFail("A server without an approval offer must not receive an approval")
        } catch NetworkError.invalidResponse { /* The malformed response must be rejected. */ }
        do {
            _ = try await api.decide(.check, on: started, requestID: ActivityTransport.requestID)
            XCTFail("A revision conflict requires revalidation")
        } catch NetworkError.httpError(statusCode: 409, message: _),
                NetworkError.apiError(statusCode: 409, message: _, code: _) { /* The server must reject the conflicting change. */ }
        do {
            _ = try await api.detail("wrong")
            XCTFail("Expected response ID validation")
        } catch NetworkError.invalidResponse { /* The malformed response must be rejected. */ }
    }

    func testUnknownCapabilitiesAndFutureStatesAreReadOnly() throws {
        let data = Data(#"{"enabled":true,"mode":"future","context":true,"maxSteps":12}"#.utf8)
        XCTAssertTrue(try JSONDecoder().decode(DelegationCapabilities.self, from: data).permissions.isEmpty)
        let future = ActivityTransport.payload(status: "unknown", revision: 5, actions: ["approve", "pause"])
        let value = try JSONDecoder().decode(Delegation.self, from: future)
        XCTAssertTrue(value.commands.isEmpty)
    }

    func testCalendarReferencesAndOwnerLimits() async throws {
        let config = URLSessionConfiguration.ephemeral
        config.protocolClasses = [ActivityTransport.self]
        let endpoint = try XCTUnwrap(URL(string: "https://activity.test/api/v1"))
        let api = GaiaClient(endpoint: endpoint, session: URLSession(configuration: config)) { _ in "fixture" }.activity
        XCTAssertEqual(GaiaOperation.listDelegationAppointments.access, .bearer)
        let appointments = try await api.appointments()
        XCTAssertTrue(appointments.incomplete)
        let event = try XCTUnwrap(appointments.items.first)
        XCTAssertEqual(event.title, "Synthetic visit")
        XCTAssertFalse(event.label.contains(event.title))
        let access = try await api.capabilities()
        XCTAssertEqual(access.effectiveDailyLimit, 20)
        do {
            _ = try await api.setLimits(ownerDailyLimit: 21, contextAllowed: true, policy: access)
            XCTFail("The deployment ceiling cannot be raised.")
        } catch NetworkError.invalidResponse { /* The malformed response must be rejected. */ }
        let lowered = try await api.setLimits(ownerDailyLimit: 0, contextAllowed: false, policy: access)
        XCTAssertEqual(lowered.effectiveDailyLimit, 0)
        XCTAssertFalse(lowered.context)
        let reset = try await api.setLimits(ownerDailyLimit: nil, contextAllowed: true, policy: lowered)
        XCTAssertEqual(reset.effectiveDailyLimit, 20)
        XCTAssertTrue(reset.context)
    }

    func testCalendarSelectionRejectsExtraStepsAndMismatchedTimes() throws {
        let at = "2026-12-16T12:00:00Z"
        let reference = "appointment " + String(repeating: "a", count: 43) + " 1 "
        for bad in [reference + at + "\nremind now", reference + "2026-12-16T14:00:00Z", "workflow " + at] {
            let data = try JSONSerialization.data(withJSONObject: ["label": bad, "title": "Visit", "startsAt": at])
            let event = try JSONDecoder().decode(DelegationAppointments.Item.self, from: data)
            XCTAssertFalse(event.validReference)
        }
    }

    func testPrivateDiffRequiresVerifiedPatchAndAdvertisedCommands() throws {
        let actions = ["audit", "bad_timing", "already_resolved", "wrong_result", "wrong_context", "future"]
        let raw = ActivityTransport.payload(status: "completed", revision: 4, actions: actions)
        var value = try XCTUnwrap(JSONSerialization.jsonObject(with: raw) as? [String: Any])
        let diff = "--- a/package.json\n+++ b/package.json\n"
        func step(_ kind: String, _ state: String, _ patch: String) -> [String: Any] {
            ["label": "after 1: patch", "kind": kind, "status": state, "dependsOn": [1],
             "detail": "test", "patch": patch]
        }
        value["steps"] = [step("patch", "verified", diff), step("patch", "blocked", diff),
                          step("manual", "verified", diff), step("patch", "verified", String(repeating: "x", count: 131_073))]
        let data = try JSONSerialization.data(withJSONObject: value)
        let assignment = try JSONDecoder().decode(Delegation.self, from: data)
        XCTAssertEqual(assignment.steps.compactMap(\.verifiedPatch), [diff])
        XCTAssertEqual(assignment.steps.first?.dependsOn, [1])
        XCTAssertEqual(assignment.commands, [.audit, .badTiming, .alreadyResolved, .wrongResult, .wrongContext])
        let waiting = ActivityTransport.payload(status: "waiting", revision: 1, actions: actions)
        XCTAssertTrue(try JSONDecoder().decode(Delegation.self, from: waiting).commands.isEmpty)
    }

    func testReleasePermissionRequiresOwnerConsentAndEachCapability() throws {
        let plan = try release(status: "proposed", permission: "release", steps: [
            releaseStep("ready"), releaseStep("merge"), releaseStep("dispatch"), releaseStep("publish")
        ])
        XCTAssertEqual(plan.commands, [.authorize, .stop])
        let actions = ["merge", "dispatch", "publish"]
        XCTAssertTrue(try policy(actions).permitsRelease(plan))
        XCTAssertFalse(try policy(["merge", "publish"]).permitsRelease(plan))
        XCTAssertFalse(try policy(actions, frozen: true).permitsRelease(plan))
        XCTAssertFalse(try policy(actions, releases: false).permitsRelease(plan))
        XCTAssertTrue(try policy(actions, releases: false).permitsApproval("publish"))
        XCTAssertFalse(try policy(["unknown"]).permitsApproval("unknown"))
        XCTAssertFalse(try policy(["unknown"]).permissions.contains(.release))
        for kind in ["manual", "remind", "workflow", "appointment", "future"] {
            let unsafe = try release(status: "proposed", permission: "release",
                                     steps: [releaseStep(kind), releaseStep("merge")])
            XCTAssertEqual(unsafe.commands, [.stop])
        }
    }

    func testPatchApprovalRequiresAvailableDiffAndUnexecutedStep() throws {
        let wide = String(repeating: "+safe\n", count: 10_000)
        for permission in ["review", "release"] {
            var step = releaseStep("apply-patch")
            func commands() throws -> [DelegationCommand] {
                try release(status: "review", permission: permission, steps: [step]).commands
            }
            XCTAssertEqual(try commands(), [.stop])
            step["patch"] = String(repeating: "x", count: 131_073)
            XCTAssertEqual(try commands(), [.stop])
            step["patch"] = wide
            XCTAssertEqual(try commands(), [.approve, .stop])
            step["authorizedAt"] = "2026-12-15T12:00:00Z"
            XCTAssertEqual(try commands(), [.stop])
        }
        var step = releaseStep("apply-patch")
        step["patch"] = wide
        let plan = try release(status: "proposed", permission: "release", steps: [step])
        XCTAssertEqual(plan.steps.first?.proposedPatch, wide)
        XCTAssertNil(plan.steps.first?.verifiedPatch)
        XCTAssertTrue(try policy(["apply-patch"]).permitsRelease(plan))
    }

    func testReleaseCommandsRemainBoundToTheShownStepAndRevision() throws {
        for kind in Delegation.releaseOperations {
            var step = releaseStep(kind)
            if kind == "apply-patch" { step["patch"] = "+change" }
            let review = try release(status: "review", permission: "review", steps: [step])
            XCTAssertEqual(review.commands, [.approve, .stop])
            step["label"] = "manual Other operation"
            let changed = try release(status: "proposed", permission: "release", steps: [step])
            XCTAssertEqual(changed.commands, [.stop])
        }
    }

    private func releaseStep(_ kind: String) -> [String: String] {
        ["label": "\(kind) org/repo target", "kind": kind, "status": "pending", "detail": "Reviewed operation"]
    }

    private func policy(_ actions: [String], frozen: Bool = false, releases: Bool = true) throws -> DelegationCapabilities {
        let value: [String: Any] = ["enabled": true, "mode": "execute", "context": true, "maxSteps": 16,
            "policyRevision": 4, "frozen": frozen, "releases": releases, "releaseActions": actions]
        return try JSONDecoder().decode(DelegationCapabilities.self, from: JSONSerialization.data(withJSONObject: value))
    }

    private func release(status: String, permission: String, steps: [[String: String]]) throws -> Delegation {
        let raw = ActivityTransport.payload(status: status, revision: 4, actions: ["start", "authorize", "approve", "stop"])
        var value = try XCTUnwrap(JSONSerialization.jsonObject(with: raw) as? [String: Any])
        value["permission"] = permission
        value["steps"] = steps
        return try JSONDecoder().decode(Delegation.self, from: JSONSerialization.data(withJSONObject: value))
    }

    func testDisposablePrivatePatchReadback() async throws {
        guard let id = ProcessInfo.processInfo.environment["GAIA_ACTIVITY_PATCH_ID"] else {
            throw XCTSkip("Requires a completed synthetic dependency patch.")
        }
        let api = try disposableClient().activity
        let plan = try await api.detail(id)
        let diff = try XCTUnwrap(plan.steps.compactMap(\.verifiedPatch).first)
        XCTAssertTrue(diff.contains("--- a/package.json"))
        XCTAssertTrue(diff.contains("--- a/package-lock.json"))
        let events = try await api.appointments()
        XCTAssertTrue(events.items.allSatisfy(\.validReference))
    }

    func testAcknowledgementRequiresCompletedReminderAndLiveOffer() throws {
        func commands(_ state: String, _ actions: [String], _ kind: String) throws -> [DelegationCommand] {
            let raw = ActivityTransport.payload(status: state, revision: 4, actions: actions)
            var value = try XCTUnwrap(JSONSerialization.jsonObject(with: raw) as? [String: Any])
            value["steps"] = [["label": "private", "kind": kind, "status": "verified", "detail": "Verified"]]
            let data = try JSONSerialization.data(withJSONObject: value)
            return try JSONDecoder().decode(Delegation.self, from: data).commands
        }
        XCTAssertEqual(try commands("completed", ["acknowledge"], "remind"), [.acknowledge])
        XCTAssertTrue(try commands("completed", [], "remind").isEmpty)
        XCTAssertTrue(try commands("waiting", ["acknowledge"], "remind").isEmpty)
        XCTAssertTrue(try commands("completed", ["acknowledge"], "patch").isEmpty)
    }

    func testSelectedReminderRequiresOneBoundedPersonalEffectAndExplicitAuthorization() throws {
        let raw = ActivityTransport.payload(status: "proposed", revision: 2,
                                            actions: ["authorize", "start", "approve", "stop"])
        var object = try XCTUnwrap(JSONSerialization.jsonObject(with: raw) as? [String: Any])
        object["permission"] = "selected"
        let reminder = ["kind": "remind", "status": "pending", "detail": "Schedule one reminder",
                        "label": "remind 2027-01-01T09:00:00Z Review the plan"]
        let waiting = ["kind": "wait", "status": "pending", "detail": "Wait", "label": "wait 2027-01-01T08:00:00Z"]
        let unknown = ["kind": "other-effect", "status": "pending", "detail": "Unknown", "label": "Unrecognized"]
        func parsed(_ steps: [[String: String]]) throws -> Delegation {
            object["steps"] = steps
            let data = try JSONSerialization.data(withJSONObject: object)
            return try JSONDecoder().decode(Delegation.self, from: data)
        }
        XCTAssertEqual(try parsed([waiting, reminder]).commands, [.authorize, .stop])
        let artifact = ["kind": "artifact", "status": "pending", "detail": "Verify digest",
                        "label": "artifact name@1.2.3 sha512-" + String(repeating: "A", count: 86) + "=="]
        XCTAssertEqual(try parsed([artifact, reminder]).commands, [.authorize, .stop])
        for invalid in [[reminder, reminder], [unknown, reminder], [reminder, waiting], []] {
            XCTAssertEqual(try parsed(invalid).commands, [.stop])
        }
        object["projectId"] = "other"
        XCTAssertEqual(try parsed([waiting, reminder]).commands, [.stop])
    }

    func testOnlyCanonicalGitHubReferencesAreSent() {
        let link = "https://github.com/owner/repo/pull/123"
        XCTAssertEqual(ActivityClient.githubLink(link + "?token=private#part"), link)
        XCTAssertEqual(ActivityClient.githubLink("https://github.com/o/r/releases/tag/v1.0.0?x=1"),
                       "https://github.com/o/r/releases/tag/v1.0.0")
        for url in ["http://github.com/o/r/pull/1", "https://github.com.evil/o/r/pull/1",
                    "https://name@github.com/o/r/pull/1", "https://github.com/o/../pull/1",
                    "https://github.com/o/r/pull/42%2F", "https://github.com/o/r/issues/1"] {
            XCTAssertNil(ActivityClient.githubLink(url))
        }
    }

    private func disposableClient() throws -> GaiaClient {
        let env = ProcessInfo.processInfo.environment
        guard let base = env["GAIA_ACTIVITY_FIXTURE_API"], let token = env["GAIA_ACTIVITY_FIXTURE_TOKEN"],
              let endpoint = URL(string: base), endpoint.scheme == "http", endpoint.host == "127.0.0.1",
              endpoint.path == "/api/v1", endpoint.port != nil, endpoint.user == nil, endpoint.password == nil,
              endpoint.query == nil, endpoint.fragment == nil else {
            throw XCTSkip("Requires an isolated local GAIA owner.")
        }
        return GaiaClient(endpoint: endpoint) { _ in token }
    }

    func testDisposableApprovedReminder() async throws {
        try XCTSkipUnless(ProcessInfo.processInfo.environment["GAIA_ACTIVITY_REMINDER"] == "1")
        let client = try disposableClient()
        let api = client.activity
        let capability = try await api.capabilities()
        XCTAssertTrue(capability.permitsApproval("remind"))
        let message = "iOS reminder " + UUID().uuidString
        let due = Date().addingTimeInterval(86_400).ISO8601Format()
        let proposed = try await api.propose(.init(objective: message, permission: .review,
                                                   steps: ["remind \(due) \(message)"]))
        let review = try await api.decide(.start, on: proposed, requestID: UUID())
        XCTAssertEqual(review.item.status, "review")
        XCTAssertEqual(review.steps.first?.kind, "remind")
        XCTAssertTrue(review.commands.contains(.approve))
        let request = UUID()
        let scheduled = try await api.decide(.approve, on: review, requestID: request)
        let taskID = try XCTUnwrap(scheduled.steps.first?.executionId)
        let replay = try await api.decide(.approve, on: review, requestID: request)
        XCTAssertEqual(replay.steps.first?.executionId, taskID)
        let tasks = try await client.tasks.list()
        let task = try XCTUnwrap(tasks.first { $0.id == taskID })
        XCTAssertEqual(task.status, "active")
        XCTAssertEqual(task.text, message)
        XCTAssertEqual(task.conversationRoutingPolicy, "dedicated_conversation")
        XCTAssertEqual(tasks.filter { $0.text == message }.count, 1)
        let latest = try await api.detail(review.id)
        let final = latest.item.status == "completed" ? latest : try await api.decide(.check, on: latest, requestID: UUID())
        XCTAssertEqual(final.item.status, "completed")
        XCTAssertEqual(final.steps.first?.status, "verified")
        try await client.tasks.operate(id: taskID, action: .cancel)
    }

    func testDisposableSelectedReminder() async throws {
        try XCTSkipUnless(ProcessInfo.processInfo.environment["GAIA_ACTIVITY_SELECTED"] == "1")
        let client = try disposableClient()
        let api = client.activity
        let capability = try await api.capabilities()
        XCTAssertTrue(capability.permissions.contains(.selected))
        for shouldPause in [false, true] {
            let message = "iOS conditional reminder " + UUID().uuidString
            let due = Date().addingTimeInterval(86_400).ISO8601Format()
            let draft = DelegationDraft(objective: message, permission: .selected,
                                        steps: ["Confirm release", "remind \(due) \(message)"])
            let proposed = try await api.propose(draft)
            XCTAssertEqual(proposed.commands, [.authorize, .stop])
            XCTAssertTrue(proposed.selectedReminder?.detail.contains(message) == true)
            var waiting = try await api.decide(.authorize, on: proposed, requestID: UUID())
            XCTAssertEqual(waiting.item.status, "waiting")
            let before = try await client.tasks.list()
            XCTAssertFalse(before.contains { $0.text == message })
            if shouldPause {
                let paused = try await api.decide(.pause, on: waiting, requestID: UUID())
                waiting = try await api.decide(.resume, on: paused, requestID: UUID())
            }
            let checked = try await api.decide(.confirm, on: waiting, requestID: UUID())
            if shouldPause {
                XCTAssertEqual(checked.item.status, "review")
                XCTAssertTrue(checked.commands.contains(.approve))
                _ = try await api.decide(.reject, on: checked, requestID: UUID())
                let after = try await client.tasks.list()
                XCTAssertFalse(after.contains { $0.text == message })
            } else {
                let taskID = try XCTUnwrap(checked.steps.last?.executionId)
                let tasks = try await client.tasks.list()
                XCTAssertEqual(tasks.filter { $0.text == message }.map(\.id), [taskID])
                let final = try await api.decide(.check, on: checked, requestID: UUID())
                XCTAssertEqual(final.item.status, "completed")
                try await client.tasks.operate(id: taskID, action: .cancel)
            }
        }
    }

    func testDisposableDiscussionReadsOnlyTheReferencedPlan() async throws {
        guard let model = ProcessInfo.processInfo.environment["GAIA_ACTIVITY_DISCUSSION_MODEL"],
              !model.isEmpty else { throw XCTSkip("Requires a synthetic owner and configured model.") }
        let client = try disposableClient()
        let api = client.activity
        let marker = "ORCHID-" + UUID().uuidString.prefix(8)
        let draft = try await api.propose(.init(objective: "Review the rehearsal plan",
                                                 steps: ["Review " + marker]))
        let active = try await api.decide(.start, on: draft, requestID: UUID())
        let review = try await api.prepareDiscussion(active, preferredModel: model)
        XCTAssertFalse(review.reference.contains(marker))
        do {
            _ = try await api.discuss(review, question: "What is waiting?", regularChatConfirmed: false, streaming: false)
            XCTFail("Starting a regular chat requires explicit consent")
        } catch NetworkError.invalidResponse { /* The malformed response must be rejected. */ }
        let question = "Use get_delegation for this assignment ID. Reply with just its first step verbatim."
        let run = try await api.discuss(review, question: question, regularChatConfirmed: true, streaming: false)
        let deadline = Date().addingTimeInterval(75)
        var status = try await client.runs.getRun(run.runId)
        while (status.status == .queued || status.status == .running), Date() < deadline {
            try await Task.sleep(for: .seconds(1))
            status = try await client.runs.getRun(run.runId)
        }
        XCTAssertEqual(status.status, .completed)
        let result = try await client.runs.getRunResult(run.runId)
        let text = result.message?.content.compactMap(\.text).joined() ?? ""
        XCTAssertTrue(text.contains(marker), "The first step is available through the referenced assignment only")
        let current = try await api.detail(active.id)
        XCTAssertEqual(current.item.status, "waiting")
        _ = try await api.decide(.stop, on: current, requestID: UUID())
    }

    func testDisposableLiveOwnerLifecycle() async throws {
        let env = ProcessInfo.processInfo.environment
        let api = try disposableClient().activity
        let capability = try await api.capabilities()
        XCTAssertTrue(capability.enabled)
        let scope = "iOS SDK " + UUID().uuidString
        let proposed = try await api.propose(.init(objective: scope, steps: ["Review evidence", "Check notes"]))
        XCTAssertEqual(proposed.item.status, "proposed")
        let request = UUID()
        let started = try await api.decide(.start, on: proposed, requestID: request)
        let replay = try await api.decide(.start, on: proposed, requestID: request)
        XCTAssertEqual(replay.item.revision, started.item.revision)
        XCTAssertEqual(started.item.status, "waiting")
        if env["GAIA_ACTIVITY_CONTEXT"] == "1" {
            let session = UUID()
            let preview = try await api.select(.assignment(started), session: session, sequence: 1)
            let copy = try await api.resolve(preview)
            XCTAssertEqual(copy.objective, started.objective)
            XCTAssertEqual(copy.steps, started.steps.map(\.label))
            let removed = try await api.clear(preview)
            XCTAssertFalse(removed)
            let another = try await api.select(.assignment(started), session: session, sequence: 2)
            let cleared = try await api.clear(another)
            XCTAssertTrue(cleared)
        }
        let paused = try await api.decide(.pause, on: started, requestID: UUID())
        XCTAssertEqual(paused.item.status, "paused")
        do {
            _ = try await api.decide(.confirm, on: started, requestID: UUID())
            XCTFail("Concurrent change should invalidate stale decisions")
        } catch NetworkError.httpError(statusCode: 409, message: _),
                NetworkError.apiError(statusCode: 409, message: _, code: _) { /* The server must reject the conflicting change. */ }
        let resumed = try await api.decide(.resume, on: paused, requestID: UUID())
        let list = try await api.list()
        XCTAssertTrue(list.items.contains { $0.sourceId == resumed.id && $0.needsYou })
        if capability.context {
            let first = try await api.handoff(resumed)
            let claim = try await api.claim(code: first.code)
            XCTAssertEqual(claim.id, resumed.id)
            let revoked = try await api.revoke(code: first.code)
            XCTAssertFalse(revoked)
            let second = try await api.handoff(resumed)
            let success = try await api.revoke(code: second.code)
            XCTAssertTrue(success)
            for code in [first.code, second.code] {
                do {
                    _ = try await api.claim(code: code)
                    XCTFail("A consumed or revoked handoff must fail")
                } catch NetworkError.httpError(statusCode: 404, message: _),
                        NetworkError.apiError(statusCode: 404, message: _, code: _) { /* A missing resource is expected here. */ }
            }
        }
        let progress = try await api.decide(.confirm, on: resumed, requestID: UUID())
        XCTAssertEqual(progress.item.done, 1)
        let complete = try await api.decide(.confirm, on: progress, requestID: UUID())
        XCTAssertEqual(complete.item.status, "completed")
        let history = try await api.list(.history)
        XCTAssertTrue(history.items.contains { $0.sourceId == resumed.id })
        let second = try await api.propose(.init(objective: "Independent stop test"))
        let stopped = try await api.decide(.stop, on: second, requestID: UUID())
        XCTAssertEqual(stopped.item.status, "stopped")
        XCTAssertTrue(stopped.commands.isEmpty)
        if env["GAIA_ACTIVITY_CONTEXT"] == "1" {
            let old = try await api.propose(.init(objective: "Original deliverable"))
            let active = try await api.decide(.start, on: old, requestID: UUID())
            let held = try await api.decide(.pause, on: active, requestID: UUID())
            XCTAssertTrue(held.canReplan)
            var draft = DelegationDraft(objective: "Revised deliverable")
            draft.replaces = DelegationRevision(held)
            let revised = try await api.propose(draft)
            let running = try await api.decide(.start, on: revised, requestID: UUID())
            let original = try await api.detail(old.id)
            XCTAssertEqual(original.item.status, "stopped")
            _ = try await api.decide(.stop, on: running, requestID: UUID())
        }
    }
}

private final class ActivityTransport: URLProtocol {
    static let requestID = UUID()
    override class func canInit(with request: URLRequest) -> Bool { request.url?.host == "activity.test" }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
    override func stopLoading() { /* The fixture owns no transport to cancel. */ }

    static func payload(status: String, revision: Int, actions: [String]) -> Data {
        let value: [String: Any] = [
            "id": "plan", "source": "delegation", "sourceId": "plan", "revision": revision, "actions": actions,
            "updatedAt": "2026-12-15T10:00:00Z", "title": "Release", "status": status, "detail": "Test",
            "needsYou": true, "objective": "Follow the release", "permission": "track",
            "expiresAt": "2026-12-22T10:00:00Z", "steps": [], "events": []
        ]
        return (try? JSONSerialization.data(withJSONObject: value)) ?? Data()
    }

    override func startLoading() {
        guard let url = request.url else { return }
        XCTAssertEqual(request.value(forHTTPHeaderField: "Authorization"), "Bearer fixture")
        XCTAssertNil(request.value(forHTTPHeaderField: "x-api-key"))
        var status = 200
        let data: Data
        switch url.path {
        case "/api/v1/me/delegations/capabilities":
            data = Data(#"{"enabled":true,"mode":"execute","context":true,"contextAvailable":true,"contextAllowed":true,"dailyChangeLimit":20,"dailyChangesUsed":0,"maxSteps":16,"policyRevision":1,"frozen":false,"workflows":true,"drafts":false,"reminders":true}"#.utf8)
        case "/api/v1/me/delegations/appointments":
            XCTAssertEqual(request.httpMethod, "GET")
            data = Data(#"{"items":[{"title":"Synthetic visit","startsAt":"2026-12-16T13:00:00.000Z","label":"appointment abcdefghijklmnopqrstuvwxyz0123456789abcdXYZ 1 2026-12-16T13:00:00.000Z"}],"incomplete":true}"#.utf8)
        case "/api/v1/me/delegations/policy":
            XCTAssertEqual(request.httpMethod, "POST")
            let request = body()
            if let allowed = request?["contextAllowed"] as? Bool {
                XCTAssertEqual(request?["frozen"] as? Bool, false)
                if allowed {
                    XCTAssertTrue(request?["ownerDailyLimit"] is NSNull)
                    data = Data(#"{"enabled":true,"mode":"execute","context":true,"contextAllowed":true,"dailyChangeLimit":20,"ownerDailyLimit":null,"maxSteps":16,"policyRevision":3,"frozen":false}"#.utf8)
                } else {
                    XCTAssertEqual(request?["ownerDailyLimit"] as? Int, 0)
                    data = Data(#"{"enabled":true,"mode":"execute","context":false,"contextAllowed":false,"dailyChangeLimit":20,"ownerDailyLimit":0,"maxSteps":16,"policyRevision":2,"frozen":false}"#.utf8)
                }
            } else {
                XCTAssertNil(request?["ownerDailyLimit"])
                data = Data(#"{"enabled":true,"mode":"execute","context":true,"maxSteps":16,"policyRevision":2,"frozen":true,"workflows":true,"drafts":false,"reminders":true}"#.utf8)
            }
        case "/api/v1/me/activity":
            XCTAssertTrue(url.query?.contains("section=history") == true)
            XCTAssertTrue(url.query?.contains("cursor=a%26b") == true)
            data = Data(#"{"items":[],"asOf":"2026-12-15T10:00:00Z","active":3,"needsYou":0,"partial":["workflow"]}"#.utf8)
        case "/api/v1/me/delegations/proposals", "/api/v1/me/delegations/wrong":
            data = Self.payload(status: "proposed", revision: 1, actions: ["start", "stop"])
        case "/api/v1/me/delegations":
            checkBody(command: false)
            data = Self.payload(status: "uncertain", revision: 2, actions: ["check", "unknown", "stop", "check"])
        case "/api/v1/me/delegations/plan/commands":
            checkBody(command: true)
            status = 409
            data = Data(#"{"error":"Conflict"}"#.utf8)
        default:
            XCTFail("Unexpected activity request")
            data = Data()
        }
        let response = HTTPURLResponse(url: url, statusCode: status, httpVersion: nil, headerFields: nil)!
        client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
        client?.urlProtocol(self, didLoad: data)
        client?.urlProtocolDidFinishLoading(self)
    }

    private func body() -> [String: Any]? {
        let value: Any?
        if let stream = request.httpBodyStream {
            stream.open()
            defer { stream.close() }
            value = try? JSONSerialization.jsonObject(with: stream)
        } else {
            value = try? JSONSerialization.jsonObject(with: request.httpBody ?? Data())
        }
        return value as? [String: Any]
    }

    private func checkBody(command: Bool) {
        XCTAssertEqual(request.httpMethod, "POST")
        let body = body()
        XCTAssertEqual(body?["revision"] as? Int, command ? 2 : 1)
        XCTAssertEqual(body?["requestId"] as? String, Self.requestID.uuidString)
        XCTAssertEqual(body?["proposalId"] as? String, command ? nil : "plan")
        XCTAssertEqual(body?["command"] as? String, command ? "check" : nil)
    }
}
