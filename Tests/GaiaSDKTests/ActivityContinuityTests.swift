import Foundation
import GaiaSDK
import XCTest

final class ActivityContinuityTests: XCTestCase {
    private func client() throws -> ActivityClient {
        let config = URLSessionConfiguration.ephemeral
        config.protocolClasses = [ContinuityTransport.self]
        let endpoint = try XCTUnwrap(URL(string: "https://continuity.test/api/v1"))
        return GaiaClient(endpoint: endpoint, apiKey: "test", session: URLSession(configuration: config)) { _ in
            "fixture"
        }.activity
    }

    func testActivityDestinationsDoNotDependOnInsightsGrants() async throws {
        let options = try await client().destinations()
        XCTAssertEqual(options.map(\.id), ["project:" + ContinuityTransport.project, "assistant:" + ContinuityTransport.assistant])
        XCTAssertEqual(options.map(\.label), ["Launch", "Coordinator"])
    }

    func testCheckpointPinnedToReviewedTimeAndExactDestination() async throws {
        XCTAssertEqual(GaiaOperation.getActivityContinuity.access, .bearer)
        XCTAssertEqual(GaiaOperation.updateActivityContinuity.access, .bearer)
        let api = try client()
        let scope = InsightScope(projectId: ContinuityTransport.project, assistantId: ContinuityTransport.assistant)
        let initial = try await api.continuity(in: scope)
        XCTAssertEqual(initial.scope, scope)
        XCTAssertNil(initial.briefing.since)
        XCTAssertEqual(initial.briefing.items.count, 3)
        XCTAssertEqual(initial.briefing.total, 7)
        let seen = try await api.updateContinuity(.seen, on: initial)
        XCTAssertEqual(seen.briefing.since, initial.briefing.asOf)
        XCTAssertNotEqual(seen.briefing.asOf, initial.briefing.asOf)
        let changed = try await api.updateContinuity(.settings(alerts: .important, learning: true), on: seen)
        XCTAssertEqual(changed.briefing.alerts, .important)
        XCTAssertTrue(changed.briefing.learning)
    }

    func testInvalidInputsAndPartialBriefingNeverSendChanges() async throws {
        let api = try client()
        do {
            _ = try await api.continuity(in: .init(projectId: "not-an-id"))
            XCTFail("Expected a validated scope")
        } catch NetworkError.invalidResponse {}
        let state = try await api.continuity()
        XCTAssertEqual(state.briefing.partial, ["task"])
        let invalid: [ActivityContinuityAction] = [
            .seen, .discard(planId: UUID().uuidString), .plan(.goal(id: "unknown")),
            .objective(title: "Review", milestones: []),
            .plan(.objective("Review", milestones: ["Check\nSchedule"])),
            .plan(.objective("Review", milestones: [String(repeating: "a", count: 301)])),
            .plan(.objective("Review", milestones: Array(repeating: "Check", count: 17))),
            .propose(planId: UUID().uuidString, title: "Other", steps: ["Confirm result"])
        ]
        for action in invalid {
            do {
                _ = try await api.updateContinuity(action, on: state)
                XCTFail("Invalid change was accepted")
            } catch NetworkError.invalidResponse {}
        }
    }

    func testNoReplayForUnsettledEffectsOrCrossDestinationWork() async throws {
        let api = try client()
        let initial = try await api.continuity()
        let id = UUID().uuidString
        func assignment(_ status: String, step: String, project: String? = nil) throws -> Delegation {
            let time = "2026-12-16T12:00:00.000Z"
            var object: [String: Any] = [
                "id": id, "source": "delegation", "sourceId": id, "title": "Check", "objective": "Check",
                "revision": 5, "status": status, "needsYou": false, "detail": "Review", "actions": [],
                "updatedAt": time, "expiresAt": time, "permission": "review", "events": [],
                "steps": [["kind": "remind", "label": "Example", "status": step, "authorizedAt": time,
                           "detail": "Check"]]
            ]
            object["projectId"] = project
            return try JSONDecoder().decode(Delegation.self, from: JSONSerialization.data(withJSONObject: object))
        }
        let failed = try assignment("failed", step: "pending")
        let uncertain = try assignment("uncertain", step: "running")
        let other = try assignment("completed", step: "verified", project: ContinuityTransport.project)
        XCTAssertFalse(failed.canPlanNextSteps)
        XCTAssertFalse(uncertain.canPlanNextSteps)
        XCTAssertTrue(other.canPlanNextSteps)
        XCTAssertTrue(other.canSaveRoutine)
        for value in [failed, uncertain, other] {
            do {
                _ = try await api.updateContinuity(.plan(.replan(value)), on: initial)
                XCTFail("The assignment was ineligible for this plan.")
            } catch NetworkError.invalidResponse {}
            do {
                _ = try await api.updateContinuity(.saveRoutine(from: value, title: "Check"), on: initial)
                XCTFail("The assignment was ineligible for this routine.")
            } catch NetworkError.invalidResponse {}
        }
    }

    func testPreviewProposalAndStaleRevision() async throws {
        let api = try client()
        let initial = try await api.continuity()
        let preview = try await api.updateContinuity(.plan(.objective("Review")), on: initial)
        let draft = try XCTUnwrap(preview.briefing.plan)
        XCTAssertEqual(draft.permission, .track)
        XCTAssertNil(preview.briefing.proposalId)
        let proposed = try await api.updateContinuity(.propose(planId: draft.id, title: "Edited",
                                                                steps: ["Check result"]), on: preview)
        XCTAssertEqual(proposed.briefing.proposalId, ContinuityTransport.proposal)
        XCTAssertNil(proposed.briefing.plan)
        do {
            _ = try await api.updateContinuity(.discard(planId: draft.id), on: preview)
            XCTFail("A stale draft was accepted")
        } catch NetworkError.httpError(statusCode: 409, message: _),
                NetworkError.apiError(statusCode: 409, message: _, code: _) {}
    }

    /// Mutate only a dedicated local owner. All steps are private manual confirmations.
    func testDisposableContinuityLifecycle() async throws {
        let env = ProcessInfo.processInfo.environment
        guard env["GAIA_CONTINUITY_SAVE"] == "1", let url = env["GAIA_INSIGHTS_FIXTURE_API"],
              let endpoint = URL(string: url), endpoint.scheme == "http", endpoint.host == "127.0.0.1",
              endpoint.path == "/api/v1", endpoint.port != nil, endpoint.user == nil, endpoint.password == nil,
              endpoint.query == nil, endpoint.fragment == nil, let bearer = env["GAIA_INSIGHTS_FIXTURE_TOKEN"] else {
            throw XCTSkip("Requires a new disposable local Activity owner.")
        }
        let api = GaiaClient(endpoint: endpoint) { _ in bearer }.activity
        let initial = try await api.continuity()
        try XCTSkipUnless(initial.briefing.plan == nil && initial.briefing.goals.isEmpty &&
                          initial.briefing.routines.isEmpty && !initial.briefing.learning && initial.briefing.alerts == .inbox)
        var snapshot = try await api.updateContinuity(.settings(alerts: .all, learning: true), on: initial)
        do {
            _ = try await api.updateContinuity(.settings(alerts: .inbox, learning: false), on: initial)
            XCTFail("Settings changed with a stale revision")
        } catch NetworkError.httpError(statusCode: 409, message: _),
                NetworkError.apiError(statusCode: 409, message: _, code: _) {}

        let serverTime = try Date.ISO8601FormatStyle(includingFractionalSeconds: true).parse(snapshot.briefing.asOf)
        let target = serverTime.addingTimeInterval(400 * 86_400)
        let steps = ["Review evidence", "Confirm readiness"]
        snapshot = try await api.updateContinuity(.objective(title: "Prepare for launch", milestones: steps,
                                                               targetAt: target), on: snapshot)
        let goal = try XCTUnwrap(snapshot.briefing.goals.first)
        XCTAssertEqual(goal.next, steps[0])
        snapshot = try await api.updateContinuity(.goal(.pause, id: goal.id), on: snapshot)
        XCTAssertEqual(snapshot.briefing.goals.first?.status, "paused")
        snapshot = try await api.updateContinuity(.goal(.resume, id: goal.id), on: snapshot)
        snapshot = try await api.updateContinuity(.plan(.goal(id: goal.id)), on: snapshot)
        let plan = try XCTUnwrap(snapshot.briefing.plan)
        XCTAssertEqual(plan.goalId, goal.id)
        XCTAssertEqual(plan.steps, steps)
        XCTAssertEqual(plan.permission, .track)
        snapshot = try await api.updateContinuity(.propose(planId: plan.id, title: "Launch readiness",
                                                           steps: steps), on: snapshot)
        let proposedID = try XCTUnwrap(snapshot.briefing.proposalId)
        XCTAssertEqual(snapshot.briefing.goals.first?.assignmentIds, [proposedID])
        let proposed = try await api.detail(proposedID)
        XCTAssertEqual(proposed.item.status, "proposed")
        let started = try await api.decide(.start, on: proposed, requestID: UUID())
        let first = try await api.decide(.confirm, on: started, requestID: UUID())
        let completed = try await api.decide(.confirm, on: first, requestID: UUID())
        XCTAssertEqual(completed.item.status, "completed")
        snapshot = try await api.updateContinuity(.goal(.advance, id: goal.id), on: snapshot)
        XCTAssertEqual(snapshot.briefing.goals.first?.next, steps[1])
        snapshot = try await api.updateContinuity(.goal(.finish, id: goal.id), on: snapshot)
        XCTAssertEqual(snapshot.briefing.goals.first?.status, "completed")
        snapshot = try await api.updateContinuity(.plan(.replan(completed)), on: snapshot)
        let followUp = try XCTUnwrap(snapshot.briefing.plan)
        XCTAssertEqual(followUp.preserved.count, 2)
        XCTAssertEqual(followUp.sourceId, completed.id)
        XCTAssertEqual(followUp.revision, completed.item.revision)
        snapshot = try await api.updateContinuity(.discard(planId: followUp.id), on: snapshot)
        XCTAssertNil(snapshot.briefing.plan)
        let another = try await api.propose(.init(objective: "Second review", steps: steps))
        var active = try await api.decide(.start, on: another, requestID: UUID())
        for _ in steps { active = try await api.decide(.confirm, on: active, requestID: UUID()) }
        XCTAssertEqual(active.item.status, "completed")
        snapshot = try await api.continuity()
        let suggestion = try XCTUnwrap(snapshot.briefing.suggestions.first)
        let latest = try await api.detail(suggestion.assignmentId)
        snapshot = try await api.updateContinuity(.saveRoutine(from: latest, title: "Readiness review"), on: snapshot)
        let routine = try XCTUnwrap(snapshot.briefing.routines.first)
        XCTAssertEqual(routine.steps, steps)
        snapshot = try await api.updateContinuity(.plan(.routine(id: routine.id)), on: snapshot)
        let reusable = try XCTUnwrap(snapshot.briefing.plan)
        XCTAssertEqual(reusable.steps, steps)
        snapshot = try await api.updateContinuity(.discard(planId: reusable.id), on: snapshot)
        let lesson = try XCTUnwrap(snapshot.briefing.lessons.first)
        snapshot = try await api.updateContinuity(.forget(lessonId: lesson.id), on: snapshot)
        XCTAssertFalse(snapshot.briefing.lessons.contains { $0.id == lesson.id })
        snapshot = try await api.updateContinuity(.settings(alerts: .inbox, learning: false), on: snapshot)
        XCTAssertTrue(snapshot.briefing.lessons.isEmpty)
        XCTAssertEqual(snapshot.briefing.routines.first?.id, routine.id)
        snapshot = try await api.updateContinuity(.deleteRoutine(id: routine.id), on: snapshot)
        snapshot = try await api.updateContinuity(.goal(.delete, id: goal.id), on: snapshot)
        XCTAssertTrue(snapshot.briefing.goals.isEmpty)
        XCTAssertTrue(snapshot.briefing.routines.isEmpty)
        XCTAssertTrue(snapshot.briefing.partial.isEmpty)
        let reviewed = try await api.updateContinuity(.seen, on: snapshot)
        XCTAssertEqual(reviewed.briefing.since, snapshot.briefing.asOf)
    }
}

private final class ContinuityTransport: URLProtocol {
    static let project = UUID().uuidString
    static let assistant = UUID().uuidString
    static let proposal = UUID().uuidString
    static let plan = UUID().uuidString
    override class func canInit(with request: URLRequest) -> Bool { request.url?.host == "continuity.test" }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
    override func stopLoading() {}

    override func startLoading() {
        guard let url = request.url else { return }
        XCTAssertEqual(request.value(forHTTPHeaderField: "Authorization"), "Bearer fixture")
        XCTAssertNil(request.value(forHTTPHeaderField: "x-api-key"))
        if url.path == "/api/v1/projects" {
            return respond(url, [["id": Self.project, "name": "Launch"], ["id": Self.project, "name": "Duplicate"],
                                 ["id": "../", "name": "Unavailable"]])
        }
        if url.path == "/api/v1/assistants" {
            return respond(url, ["assistants": [["id": Self.assistant, "name": "Coordinator"]]])
        }
        XCTAssertEqual(url.path, "/api/v1/me/activity/continuity")
        let time = "2026-12-31T23:59:59.900Z"
        let later = "2027-01-01T00:00:02.000Z"
        let items: [[String: Any]] = (1...3).map { n in
            ["id": "item\(n)", "source": "delegation", "sourceId": UUID().uuidString,
             "title": "Review \(n)", "status": "waiting", "detail": "Pending", "reason": "Decision",
             "updatedAt": time, "needsYou": true]
        }
        var response: [String: Any] = ["revision": 12, "asOf": time, "total": 7, "items": items, "partial": [],
                                       "alerts": "inbox", "learning": false, "goals": [], "routines": [],
                                       "lessons": [], "suggestions": []]
        var status = 200
        if request.httpMethod == "GET" {
            if let query = url.query {
                XCTAssertEqual(query, "projectId=\(Self.project)&assistantId=\(Self.assistant)")
            } else { response["partial"] = ["task"] }
        } else {
            XCTAssertEqual(request.httpMethod, "POST")
            let body = payload()
            let keys = Set(body.keys)
            let revision = body["revision"] as? Int
            response["revision"] = (revision ?? 0) + 1
            response["asOf"] = later
            if ["seen", "settings"].contains(body["action"] as? String ?? "") {
                XCTAssertEqual(body["projectId"] as? String, Self.project)
                XCTAssertEqual(body["assistantId"] as? String, Self.assistant)
            }
            switch body["action"] as? String {
            case "seen":
                XCTAssertEqual(keys, ["action", "revision", "asOf", "projectId", "assistantId"])
                XCTAssertEqual(revision, 12)
                XCTAssertEqual(body["asOf"] as? String, time)
                response["since"] = time
            case "settings":
                XCTAssertEqual(keys, ["action", "revision", "alerts", "learning", "projectId", "assistantId"])
                XCTAssertEqual(revision, 13)
                response["learning"] = body["learning"]
                response["alerts"] = body["alerts"]
            case "plan":
                XCTAssertEqual(keys, ["action", "revision", "objective"])
                XCTAssertEqual(body["objective"] as? String, "Review")
                response["plan"] = ["id": Self.plan, "permission": "track", "title": "Review", "steps": ["Check"],
                                    "preserved": [], "removed": [], "explanation": []] as [String: Any]
            case "propose":
                XCTAssertEqual(keys, ["action", "revision", "planId", "title", "steps"])
                XCTAssertEqual(body["planId"] as? String, Self.plan)
                XCTAssertEqual(body["steps"] as? [String], ["Check result"])
                XCTAssertEqual(body["title"] as? String, "Edited")
                response["proposalId"] = Self.proposal
            case "discard":
                XCTAssertEqual(keys, ["action", "revision", "planId"])
                status = 409
            default:
                XCTFail("Unexpected request")
            }
        }
        respond(url, response, status: status)
    }

    private func respond(_ url: URL, _ response: Any, status: Int = 200) {
        let http = HTTPURLResponse(url: url, statusCode: status, httpVersion: nil, headerFields: nil)!
        let data = (try? JSONSerialization.data(withJSONObject: response)) ?? Data()
        client?.urlProtocol(self, didReceive: http, cacheStoragePolicy: .notAllowed)
        client?.urlProtocol(self, didLoad: data)
        client?.urlProtocolDidFinishLoading(self)
    }

    private func payload() -> [String: Any] {
        if let stream = request.httpBodyStream {
            stream.open()
            defer { stream.close() }
            return (try? JSONSerialization.jsonObject(with: stream)) as? [String: Any] ?? [:]
        }
        return (try? JSONSerialization.jsonObject(with: request.httpBody ?? Data())) as? [String: Any] ?? [:]
    }
}
