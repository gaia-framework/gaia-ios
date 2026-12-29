import Foundation
import XCTest
@testable import GaiaSDK

final class ContextualPlanningTests: XCTestCase {
    /// An opt-in, seeded Framework owner. Never use a real account or a hosted service.
    func testDisposablePlanningFixture() async throws {
        let environment = ProcessInfo.processInfo.environment
        let readOnly = environment["GAIA_CONTEXT_FIXTURE"] == "read-only"
        guard readOnly || environment["GAIA_CONTEXT_FIXTURE"] == "1" else {
            throw XCTSkip("Requires a disposable, seeded Framework planning fixture.")
        }
        let endpoint = try XCTUnwrap(environment["GAIA_INSIGHTS_FIXTURE_API"].flatMap(URL.init(string:)))
        guard endpoint.scheme == "http", endpoint.host == "127.0.0.1", endpoint.port != nil,
              endpoint.path == "/api/v1", endpoint.user == nil, endpoint.password == nil,
              endpoint.query == nil, endpoint.fragment == nil else { throw NetworkError.invalidURL }
        let token = try XCTUnwrap(environment["GAIA_INSIGHTS_FIXTURE_TOKEN"])
        let api = GaiaClient(endpoint: endpoint) { _ in token }
        let original = try await api.insights.continuity()
        let goal = try XCTUnwrap(original.goals.first { $0.title == "Android release" })
        let recommendation = try await api.insights.nextAction(on: original, availability: .minutes(20))
        XCTAssertEqual(recommendation.recommendation?.goalId, goal.id)
        XCTAssertEqual(recommendation.recommendation?.estimatedMinutes, 12)
        let tooShort = try await api.insights.nextAction(on: original, availability: .minutes(5), goalId: goal.id)
        XCTAssertNil(tooShort.recommendation)
        let comparison = try await api.insights.compare(.effort(step: 1, minutes: 35), goalId: goal.id, on: original)
        XCTAssertEqual(comparison.current?.milestones.first?.minutes, 12)
        XCTAssertEqual(comparison.proposed?.milestones.first?.minutes, 35)
        XCTAssertNotEqual(comparison.current?.startBy, comparison.proposed?.startBy)
        let reloaded = try await api.insights.continuity()
        XCTAssertEqual(reloaded.revision, original.revision)
        XCTAssertEqual(reloaded.goals.first { $0.id == goal.id }?.steps.first?.minutes, 12)

        let current = try await api.activity.continuity()
        let draft = ActivityAdviceSource.draft(steps: ["release example/orchid v1.3"])
        if readOnly && (!current.briefing.learning || current.briefing.contextualAdvice != true) {
            do {
                _ = try await api.activity.advice(for: draft, on: current)
                XCTFail("Advice requires both the capability and permission to learn.")
            } catch NetworkError.invalidResponse { /* The malformed response must be rejected. */ }
        } else {
            let advice = try await api.activity.advice(for: draft, on: current)
            XCTAssertNil(advice, "This fixture has no comparable completed work.")
        }
        let reread = try await api.activity.continuity()
        XCTAssertEqual(reread.briefing.revision, current.briefing.revision)
        guard !readOnly else { return }

        let chats = ConversationsClient(apiClient: api)
        let models = try await api.models.list()
        let model = try XCTUnwrap(models.first?.id)
        let chat = try await chats.createConversation(title: "Disposable policy test", model: model,
                                                       fresh: false, workUpdates: .onRequest)
        addTeardownBlock { _ = try await api.perform(.deleteConversation(conversationId: chat.id)) }
        XCTAssertEqual(chat.workUpdates, .onRequest)
        XCTAssertFalse(chat.allowsWorkOffers)
        try await chats.updateWorkUpdates(chatId: chat.id, workUpdates: .inherit)
        let inherited = try await chats.fetchChat(chatId: chat.id)
        XCTAssertTrue(inherited.allowsWorkOffers)
        try await chats.updateFresh(chatId: chat.id, fresh: true)
        let fresh = try await chats.fetchChat(chatId: chat.id)
        XCTAssertTrue(fresh.fresh == true)
        XCTAssertFalse(fresh.allowsWorkOffers)
    }

    private func client(_ host: String = "context") -> GaiaClient {
        let config = URLSessionConfiguration.ephemeral
        config.protocolClasses = [ContextTransport.self]
        return GaiaClient(endpoint: URL(string: "https://\(host).example/api/v1")!,
                          session: URLSession(configuration: config)) { _ in "owner" }
    }

    func testPlanningHorizonUsesElapsedTimeAndChecksBothBusyEndpoints() {
        let now = Date(timeIntervalSince1970: 1_800_000_000)
        let last = now.addingTimeInterval(42 * 86_400)
        XCTAssertTrue(InsightScenario.target(now).timingIsValid(at: now))
        XCTAssertTrue(InsightScenario.busy(start: now, end: last).timingIsValid(at: now))
        XCTAssertTrue(InsightScenario.dependency(availableAt: last).timingIsValid(at: now))
        XCTAssertFalse(InsightScenario.target(last.addingTimeInterval(1)).timingIsValid(at: now))
        XCTAssertFalse(InsightScenario.delayStart(now.addingTimeInterval(-1)).timingIsValid(at: now))
        XCTAssertFalse(InsightScenario.dependency(availableAt: last.addingTimeInterval(1)).timingIsValid(at: now))
        XCTAssertFalse(InsightScenario.busy(start: now.addingTimeInterval(-1), end: last).timingIsValid(at: now))
        XCTAssertFalse(InsightScenario.busy(start: now, end: last.addingTimeInterval(1)).timingIsValid(at: now))
        XCTAssertFalse(InsightScenario.busy(start: now, end: now.addingTimeInterval(0.1)).timingIsValid(at: now))
    }

    func testPlanningLowerBoundsUseTheTimeSentToTheServer() {
        let second = Date(timeIntervalSince1970: 1_800_000_000)
        let now = second.addingTimeInterval(0.25)
        let earlierOnWire = second.addingTimeInterval(0.75)
        let next = second.addingTimeInterval(1)
        XCTAssertFalse(InsightScenario.target(earlierOnWire).timingIsValid(at: now))
        XCTAssertFalse(InsightScenario.busy(start: earlierOnWire, end: next).timingIsValid(at: now))
        XCTAssertFalse(InsightAvailability.endTimes(from: now).contains(earlierOnWire))
        XCTAssertFalse(InsightAvailability.endTimes(from: second).contains(second))
        XCTAssertTrue(InsightAvailability.endTimes(from: now).contains(next))
        XCTAssertTrue(InsightScenario.target(next).timingIsValid(at: now))
    }

    func testPlanningExcludesPausedAndFullyCheckedOffGoals() async throws {
        let api = client().insights
        let page = try await api.continuity(scope: ContextTransport.scope)
        XCTAssertEqual(page.goals.filter(\.isPlannable).map(\.id), ["release", "second"])
        for excluded in ["checked", "paused"] {
            do {
                _ = try await api.nextAction(on: page, availability: .minutes(15), goalId: excluded)
                XCTFail("Next action requested for an ineligible goal")
            } catch NetworkError.invalidResponse { /* The malformed response must be rejected. */ }
            do {
                _ = try await api.compare(.target(Date()), goalId: excluded, on: page)
                XCTFail("Forecast requested for an ineligible goal")
            } catch NetworkError.invalidResponse { /* The malformed response must be rejected. */ }
            do {
                _ = try await api.compare(.prioritize(beforeGoalId: excluded), goalId: "release", on: page)
                XCTFail("Priority comparison included an ineligible goal")
            } catch NetworkError.invalidResponse { /* The malformed response must be rejected. */ }
        }
    }

    func testPlanningDependencyTimingRequiresBothAPendingCheckAndWorkAfterward() async throws {
        let api = client().insights
        let scenario = InsightScenario.dependency(availableAt: ContextTransport.instant)
        let mixed = try await client("mixed").insights.continuity(scope: ContextTransport.scope)
        let result = try await api.compare(scenario, goalId: "release", on: mixed)
        XCTAssertEqual(result.revision, mixed.revision)
        for host in ["context", "checks-only"] {
            let page = try await client(host).insights.continuity(scope: ContextTransport.scope)
            do {
                _ = try await api.compare(scenario, goalId: "release", on: page)
                XCTFail("Dependency timing requires both a pending check and unfinished manual work")
            } catch NetworkError.invalidResponse { /* The malformed response must be rejected. */ }
        }
    }

    func testQuietAndFreshAreIndependentAndOldServersCanOmitThePreference() async throws {
        let api = ConversationsClient(apiClient: client())
        let legacy = try await api.createConversation(title: "Legacy", model: "model")
        XCTAssertNil(legacy.workUpdates)
        XCTAssertTrue(legacy.allowsWorkOffers)
        let quiet = try await api.createConversation(title: "Quiet", model: "model", fresh: false, workUpdates: .onRequest)
        XCTAssertEqual(quiet.workUpdates, .onRequest)
        XCTAssertEqual(quiet.fresh, false)
        XCTAssertFalse(quiet.allowsWorkOffers)
        let copy = try JSONDecoder().decode(Chat.self, from: JSONEncoder().encode(quiet))
        XCTAssertEqual(copy.workUpdates, .onRequest)
        try await api.updateWorkUpdates(chatId: quiet.id, workUpdates: .inherit)
        for value in [nil, true] as [Bool?] {
            XCTAssertFalse(Chat(id: "c", title: "Fresh", model: "model", fresh: value, workUpdates: .inherit).allowsWorkOffers)
        }
    }

    func testScopedReadOnlyPlanningRequiresOwnerAndRejectsInvalidOrStaleAnswers() async throws {
        for operation in [GaiaOperation.recommendNextAction, .comparePlanningScenario, .getDelegationAdvice] {
            XCTAssertEqual(operation.access, .bearer)
            XCTAssertEqual(operation.method, .POST)
        }
        let api = client().insights
        let current = try await api.continuity(scope: ContextTransport.scope)
        XCTAssertTrue(current.contextualPlanning == true)
        let recommendation = try await api.nextAction(on: current, availability: .minutes(15), goalId: "release")
        XCTAssertEqual(recommendation.recommendation?.estimatedMinutes, 12)
        let instant = ContextTransport.instant
        let end = Date().addingTimeInterval(1800)
        let byDate = try await api.nextAction(on: current, availability: .until(end))
        XCTAssertEqual(byDate.status, .noFit)
        for invalid in [Date().addingTimeInterval(-1), Date().addingTimeInterval(86_460)] {
            do {
                _ = try await api.nextAction(on: current, availability: .until(invalid))
                XCTFail("Past and more distant end times must be rejected before transport")
            } catch NetworkError.invalidResponse { /* The malformed response must be rejected. */ }
        }
        do {
            _ = try await client("overrun").insights.nextAction(on: current, availability: .until(end))
            XCTFail("Server window cannot extend past the requested end")
        } catch NetworkError.invalidResponse { /* The malformed response must be rejected. */ }
        for scenario in [InsightScenario.target(instant), .delayStart(instant), .busy(start: instant, end: instant.addingTimeInterval(60)),
                         .effort(step: 2, minutes: 15), .prioritize(beforeGoalId: "second")] {
            let estimate = try await api.compare(scenario, goalId: "release", on: current)
            XCTAssertEqual(estimate.affected.first?.goalId, "second")
            XCTAssertEqual(estimate.revision, current.revision)
        }
        for scenario in [InsightScenario.target(Date().addingTimeInterval(43 * 86_400)), .delayStart(Date.distantPast),
                         .busy(start: instant, end: instant), .effort(step: 1, minutes: 10),
                         .effort(step: 2, minutes: 1441), .prioritize(beforeGoalId: "release"), .prioritize(beforeGoalId: "foreign")] {
            do {
                _ = try await api.compare(scenario, goalId: "release", on: current)
                XCTFail("Invalid scenario sent")
            } catch NetworkError.invalidResponse { /* The malformed response must be rejected. */ }
        }
        for host in ["stale", "overrun"] {
            do {
                _ = try await client(host).insights.nextAction(on: current, availability: .minutes(15))
                XCTFail("Invalid recommendation displayed")
            } catch NetworkError.invalidResponse { /* The malformed response must be rejected. */ }
        }
        do {
            _ = try await api.nextAction(on: current, availability: .minutes(0))
            XCTFail("Invalid duration accepted")
        } catch NetworkError.invalidResponse { /* The malformed response must be rejected. */ }
    }

    func testScopedAdviceIsReadOnlyUntilExplicitDismissal() async throws {
        let api = client().activity
        let current = try await api.continuity(in: ContextTransport.scope)
        for input in [ActivityAdviceSource.assignment(id: ContextTransport.assignment), .routine(id: "routine"),
                      .draft(steps: ["npm example@1.0.0"]),
                      .draft(steps: ["npm example@2.0.0"], planId: ContextTransport.planID)] {
            let result = try await api.advice(for: input, on: current)
            XCTAssertEqual(result?.id, "de90f4b9-9ab7-4384-88b6-2dcc199bb312")
            XCTAssertEqual(result?.examples.first?.id, ContextTransport.assignment)
        }
        do {
            _ = try await api.advice(for: .draft(steps: ["Check"], planId: UUID().uuidString), on: current)
            XCTFail("Cannot reuse an unrelated or stale plan")
        } catch NetworkError.invalidResponse { /* The malformed response must be rejected. */ }
        let updated = try await api.updateContinuity(.dismissAdvice(adviceId: "de90f4b9-9ab7-4384-88b6-2dcc199bb312"), on: current)
        XCTAssertEqual(updated.briefing.revision, 13)
        do {
            _ = try await api.advice(for: .routine(id: "other"), on: current)
            XCTFail("Unknown routine")
        } catch NetworkError.invalidResponse { /* The malformed response must be rejected. */ }
        let legacy = try await api.continuity()
        XCTAssertNil(legacy.briefing.contextualAdvice)
        do {
            _ = try await api.advice(for: .draft(steps: ["Check"]), on: legacy)
            XCTFail("Unsupported advice request")
        } catch NetworkError.invalidResponse { /* The malformed response must be rejected. */ }
    }
}

private final class ContextTransport: URLProtocol {
    static let instant = Date().addingTimeInterval(3600)
    static let scope = InsightScope(projectId: "9be71ff0-0c83-4f90-bb92-eee207b9ad39", assistantId: "9c32b27f-ee64-4742-af1a-4ba3d3b72a86")
    static let planID = "6becf47c-f965-425a-bd21-e6598b1789bf"
    static let assignment = "fb4f0a8c-9f39-4503-a268-e0c671736401"
    override class func canInit(with _: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
    override func stopLoading() { /* The fixture owns no transport to cancel. */ }

    private var body: [String: Any] {
        if let input = request.httpBodyStream {
            input.open()
            defer { input.close() }
            return (try? JSONSerialization.jsonObject(with: input)) as? [String: Any] ?? [:]
        }
        return (try? JSONSerialization.jsonObject(with: request.httpBody ?? Data())) as? [String: Any] ?? [:]
    }

    override func startLoading() {
        guard let url = request.url else { return }
        let raw = response(url, body)
        client?.urlProtocol(self, didReceive: HTTPURLResponse(url: url, statusCode: 200, httpVersion: nil,
                                                           headerFields: nil)!, cacheStoragePolicy: .notAllowed)
        client?.urlProtocol(self, didLoad: Data(raw.utf8))
        client?.urlProtocolDidFinishLoading(self)
    }

    private func response(_ url: URL, _ values: [String: Any]) -> String {
        if url.path.hasSuffix("/conversations") {
            if values["title"] as? String == "Legacy" {
                XCTAssertNil(values["workUpdates"])
                XCTAssertNil(values["fresh"])
                return #"{"id":"old","model":"model","title":"Legacy","fresh":false}"#
            }
            XCTAssertEqual(values["fresh"] as? Bool, false)
            XCTAssertEqual(values["workUpdates"] as? String, "on_request")
            return #"{"id":"quiet","model":"model","title":"Quiet","fresh":false,"workUpdates":"on_request"}"#
        }
        if url.path.hasSuffix("/conversations/quiet") {
            XCTAssertEqual(request.httpMethod, "PUT")
            XCTAssertEqual(values as? [String: String], ["workUpdates": "inherit"])
            return "{}"
        }
        XCTAssertEqual(request.value(forHTTPHeaderField: "Authorization"), "Bearer owner")
        if request.httpMethod == "POST" {
            XCTAssertNil(url.query)
            XCTAssertEqual(values["revision"] as? Int, 12)
            XCTAssertEqual(values["projectId"] as? String, Self.scope.projectId)
            XCTAssertEqual(values["assistantId"] as? String, Self.scope.assistantId)
        }
        let revision = url.host == "stale.example" ? 13 : 12
        let instant = Self.instant.ISO8601Format()
        switch url.path {
        case "/api/v1/me/insights/continuity":
            let tracked = url.host == "mixed.example" || url.host == "checks-only.example"
            let first = tracked ? "pr owner/repo#42" : "SDK"
            return #"""
            {"revision":12,"contextualPlanning":true,"rememberFeedback":true,"smartCatchUp":false,"backgroundInvestigations":false,
             "reviewBehavior":false,"signals":[],"groups":[],"reflections":[],
             "goals":[{"id":"release","title":"Release","state":"active","matches":[],"steps":[
                {"label":"\#(first)","done":\#(!tracked),"detail":""},
                {"label":"Android","done":\#(url.host == "checks-only.example"),"detail":""}]},
                {"id":"second","title":"Second","state":"active","matches":[],"steps":[{"label":"Test","done":false,"detail":""}]},
                {"id":"checked","title":"Checked off","state":"active","matches":[],"steps":[{"label":"Test","done":true,"detail":""}]},
                {"id":"paused","title":"Paused","state":"paused","matches":[],"steps":[{"label":"Test","done":false,"detail":""}]}]}
            """#
        case "/api/v1/me/insights/planning/next":
            if let until = values["availableUntil"] as? String {
                XCTAssertNil(values["availableMinutes"])
                let finish = InsightGoalDraft.date(until)
                XCTAssertNotNil(finish)
                XCTAssertEqual(finish?.timeIntervalSinceNow ?? 0, 1800, accuracy: 10)
                let window = url.host == "overrun.example" ? 31 : 5
                return #"{"revision":12,"asOf":"\#(Date().ISO8601Format())","availableMinutes":\#(window),"status":"no_fit","limitations":[]}"#
            }
            if url.host == "context.example" { XCTAssertEqual(values["goalId"] as? String, "release") }
            XCTAssertEqual(values["availableMinutes"] as? Int, 15)
            XCTAssertNil(values["availableUntil"])
            let duration = url.host == "overrun.example" ? 16 : 12
            return #"""
            {"revision":\#(revision),"asOf":"\#(instant)","availableMinutes":15,"status":"recommended","limitations":[],
             "recommendation":{"title":"Release","goalId":"release","step":"Android","reason":"Unblocks delivery.",
                               "estimatedMinutes":\#(duration),"estimateSource":"history"}}
            """#
        case "/api/v1/me/insights/planning/scenario":
            XCTAssertEqual(values["goalId"] as? String, "release")
            let scenario = values["scenario"] as? [String: Any] ?? [:]
            switch scenario["type"] as? String {
            case "delay_start": XCTAssertEqual(scenario["startAt"] as? String, instant)
            case "target": XCTAssertEqual(scenario["targetAt"] as? String, instant)
            case "busy":
                XCTAssertEqual(scenario["startAt"] as? String, instant)
                XCTAssertEqual(scenario["endAt"] as? String, Self.instant.addingTimeInterval(60).ISO8601Format())
            case "dependency": XCTAssertEqual(scenario["availableAt"] as? String, instant)
            case "effort":
                XCTAssertEqual(scenario["step"] as? Int, 2)
                XCTAssertEqual(scenario["minutes"] as? Int, 15)
            case "prioritize": XCTAssertEqual(scenario["beforeGoalId"] as? String, "second")
            default: XCTFail("Unexpected change")
            }
            return #"""
            {"revision":12,"asOf":"\#(instant)","assumption":"Temporary change","limitations":[],
             "affected":[{"goalId":"second","title":"Second","before":"on_track","after":"at_risk"}]}
            """#
        case "/api/v1/me/activity/continuity":
            if request.httpMethod == "POST" {
                XCTAssertEqual(values["action"] as? String, "dismissAdvice")
                XCTAssertEqual(values["adviceId"] as? String, "de90f4b9-9ab7-4384-88b6-2dcc199bb312")
            }
            let support = url.query == nil ? "" : #""contextualAdvice":true,"#
            return #"""
            {"revision":\#(request.httpMethod == "POST" ? 13 : 12),"asOf":"\#(instant)","partial":[],"total":0,"items":[],
             "alerts":"all","learning":true,\#(support)"goals":[],"lessons":[],"suggestions":[],
             "plan":{"id":"\#(Self.planID)","title":"Check","steps":["npm example@1.0.0"],
                     "explanation":[],"preserved":[],"removed":[],"permission":"prepare"},
             "routines":[{"id":"routine","title":"Check","steps":["Check"],"uses":2}]}
            """#
        case "/api/v1/me/delegations/advice":
            XCTAssertEqual(Set(values.keys).intersection(["steps", "routineId", "assignmentId"]).count, 1)
            let isEditedDraft = values["steps"] as? [String] == ["npm example@2.0.0"]
            XCTAssertEqual(values["planId"] as? String, isEditedDraft ? Self.planID : nil)
            return #"""
            {"revision":12,"advice":{"id":"de90f4b9-9ab7-4384-88b6-2dcc199bb312","title":"Check","detail":"Review past outcomes.",
             "examples":[{"assignmentId":"\#(Self.assignment)","title":"Example"}]}}
            """#
        default: XCTFail("Unexpected endpoint \(url.path)"); return "{}"
        }
    }
}
