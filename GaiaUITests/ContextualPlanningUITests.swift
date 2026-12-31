import Network
import XCTest

/// Real SwiftUI and SDK traffic on a disposable loopback server. It has no route
/// that can save an assignment, start work, or change a goal.
@MainActor
final class ContextualPlanningUITests: XCTestCase {
    private let app = XCUIApplication()

    private func launch(_ fixture: ContextServer, activity: Bool = false, planning: Bool = false) throws {
        continueAfterFailure = false
        app.launchArguments = ["--activity-acceptance"]
        if !activity { app.launchArguments.append("--context-acceptance") }
        if planning { app.launchArguments.append("--context-planning") }
        app.launchEnvironment["GAIA_ACTIVITY_UI_PORT"] = String(try fixture.start())
        app.launch()
    }

    private func capture(_ name: String) {
        let attachment = XCTAttachment(screenshot: XCUIScreen.main.screenshot())
        attachment.name = name
        attachment.lifetime = .keepAlways
        add(attachment)
    }

    private func element(_ id: String) -> XCUIElement {
        app.descendants(matching: .any).matching(identifier: id).firstMatch
    }

    private func tap(_ target: XCUIElement) {
        reveal(target)
        target.tap()
    }

    private func reveal(_ target: XCUIElement, in container: XCUIElement? = nil) {
        _ = target.waitForExistence(timeout: 3)
        for _ in 0..<5 {
            if target.exists && target.isHittable { break }
            (container ?? app).swipeUp()
        }
        XCTAssertTrue(target.exists && target.isHittable, target.description)
    }

    func testOnlyUnfinishedGoalsAreOfferedAndEndTimeCanBeSelected() throws {
        let server = try ContextServer()
        defer { app.terminate(); server.stop() }
        try launch(server, planning: true)

        tap(element("insights.next"))
        tap(element("insights.planning.goal"))
        verifyEligibleGoals()
        tap(app.buttons["Orchid release"].firstMatch)
        tap(element("insights.planning.availability"))
        tap(app.buttons["Until a time"].firstMatch)
        XCTAssertTrue(app.staticTexts["Choose a time within the next 24 hours."].firstMatch.waitForExistence(timeout: 5))
        capture("Bounded finish time")
        tap(app.buttons["Done"].firstMatch)

        tap(element("insights.compare"))
        reveal(element("insights.planning.change"))
        capture("Scenario timing controls")
        tap(element("insights.planning.change"))
        XCTAssertTrue(app.buttons["Change priority"].firstMatch.waitForExistence(timeout: 4))
        XCTAssertFalse(app.buttons["Change dependency timing"].firstMatch.exists)
        tap(app.buttons["Change priority"].firstMatch)
        tap(element("insights.planning.other"))
        verifyEligibleGoals()
        tap(app.buttons["SDK testing"].firstMatch)
        let compare = element("insights.planning.evaluate")
        reveal(compare)
        XCTAssertTrue(compare.isEnabled)
        XCTAssertTrue(server.posts.isEmpty, "Opening a picker must not change the schedule.")
    }

    private func verifyEligibleGoals() {
        XCTAssertTrue(app.buttons["SDK testing"].firstMatch.waitForExistence(timeout: 4))
        XCTAssertFalse(app.buttons["Already done"].firstMatch.exists)
        XCTAssertFalse(app.buttons["Paused work"].firstMatch.exists)
    }

    func testQuietFreshAndForecastComparison() throws {
        let server = try ContextServer()
        defer { app.terminate(); server.stop() }
        try launch(server)
        let updates = element("chat.workUpdates")
        XCTAssertTrue(updates.waitForExistence(timeout: 8))
        XCTAssertFalse(updates.isEnabled, "The fixture account starts Fresh.")
        capture("Fresh work updates disabled")
        tap(element("chat.memory"))
        tap(app.buttons["Use memory"].firstMatch)
        XCTAssertTrue(updates.isEnabled)
        tap(updates)
        tap(app.buttons["Only when I ask"].firstMatch)
        capture("Memory with on-demand work updates")
        app.terminate()
        app.launchArguments.append("--context-planning")
        app.launch()
        tap(element("insights.next"))
        tap(element("insights.planning.evaluate"))
        XCTAssertTrue(element("insights.planning.choice").waitForExistence(timeout: 6))
        capture("Time budget recommendation")
        tap(app.buttons["Done"].firstMatch)
        tap(element("insights.compare"))
        tap(element("insights.planning.evaluate"))
        XCTAssertTrue(element("insights.planning.assumption").waitForExistence(timeout: 6))
        capture("Current and hypothetical forecasts")
        tap(app.staticTexts["What if"].firstMatch)
        tap(element("insights.outlook.evidence"))
        XCTAssertTrue(app.staticTexts["Release checks passed"].firstMatch.waitForExistence(timeout: 6))
        XCTAssertEqual(server.posts, ["/me/insights/planning/next", "/me/insights/planning/scenario"])
    }

    func testRetryRestoresActivityAndPlanningWithoutStartingWork() throws {
        let server = try ContextServer(failFirstActivity: true)
        defer { app.terminate(); server.stop() }
        try launch(server, activity: true)
        let retry = element("activity.retry")
        XCTAssertTrue(retry.waitForExistence(timeout: 8))
        retry.tap()
        let assignment = element("activity.assignment")
        XCTAssertTrue(assignment.waitForExistence(timeout: 6))
        XCTAssertTrue(assignment.label.contains("Review release notes"))
        let activity = app.collectionViews.firstMatch
        reveal(activity.buttons["activity.reviewDraft"].firstMatch, in: activity)
        capture("Activity after retry")
        XCTAssertFalse(retry.exists)

        // Bring the last planning row into view so Plan isn't at the bottom
        // edge. On iPad, scroll the Activity list, not the detail pane.
        let routines = activity.buttons["activity.routines"].firstMatch
        reveal(routines, in: activity)
        let plan = activity.buttons["activity.plan"].firstMatch
        XCTAssertTrue(plan.wait(for: \.isHittable, toEqual: true, timeout: 4))
        XCTAssertTrue(plan.isEnabled)
        plan.tap()

        let sheet = app.navigationBars["Plan next steps"].firstMatch
        XCTAssertTrue(sheet.waitForExistence(timeout: 4))
        XCTAssertTrue(app.textViews["activity.planning.lines"].firstMatch.waitForExistence(timeout: 4))
        tap(element("activity.planning.done"))
        XCTAssertTrue(sheet.waitForNonExistence(timeout: 4))
        XCTAssertTrue(routines.isHittable)
        XCTAssertTrue(server.posts.isEmpty)
    }

    func testPendingFreezeKeepsHistoryShortcutsFromLosingAnUnconfirmedChange() throws {
        let server = try ContextServer(delayPolicyFailure: true)
        defer { app.terminate(); server.stop() }
        try launch(server, activity: true)
        let tabs = app.segmentedControls.firstMatch
        XCTAssertTrue(tabs.waitForExistence(timeout: 6))
        XCTAssertTrue(element("activity.reviewDraft").waitForExistence(timeout: 6))
        tap(element("activity.options"))
        tap(app.buttons["Freeze changes"].firstMatch)
        let sent = XCTNSPredicateExpectation(predicate: NSPredicate { _, _ in
            server.posts == ["/me/delegations/policy"]
        }, object: nil)
        XCTAssertEqual(XCTWaiter().wait(for: [sent], timeout: 6), .completed)
        XCTAssertFalse(tabs.isEnabled)
        let shortcut = element("activity.recentWork")
        for _ in 0..<5 where !shortcut.exists { app.swipeUp() }
        XCTAssertTrue(shortcut.exists)
        XCTAssertFalse(shortcut.isEnabled)

        server.rejectPolicyChange()
        XCTAssertTrue(element("activity.retry").waitForExistence(timeout: 6))
        XCTAssertTrue(tabs.isEnabled)
        XCTAssertTrue(tabs.buttons["Now"].firstMatch.isSelected)
        XCTAssertEqual(server.posts, ["/me/delegations/policy"])
    }

    func testReviewEvidenceAndAddReadCheckWithoutCreatingAProposal() throws {
        let server = try ContextServer()
        defer { app.terminate(); server.stop() }
        try launch(server, activity: true)
        tap(element("activity.reviewDraft"))
        tap(element("activity.advice.check"))
        tap(element("activity.advice.evidence"))
        capture("Advice and supporting releases")
        tap(app.staticTexts["Orchid release 1.2"].firstMatch)
        XCTAssertTrue(app.staticTexts["Release verification completed"].firstMatch.waitForExistence(timeout: 6))
        capture("Verified assignment evidence")
        app.navigationBars["Outcome evidence"].buttons.firstMatch.tap()
        let target = app.buttons["activity.advice.target"].firstMatch
        reveal(target)
        // A partially visible disclosure can be hittable even when its center
        // falls below the iPad sheet. Bring the row inside the form before tapping.
        let form = app.collectionViews.containing(.button, identifier: "activity.advice.target").firstMatch
        if form.exists && target.frame.maxY > form.frame.maxY {
            form.swipeUp(velocity: .slow)
        }
        target.tap()
        XCTAssertTrue(app.staticTexts[ContextServer.check].firstMatch.waitForExistence(timeout: 6))
        tap(target)
        // Collapse the command before adding. On a small phone with large text a
        // full-page swipe can otherwise leave the button underneath the toolbar.
        capture("Proposed build target")
        tap(element("activity.advice.add"))
        let lines = element("activity.planning.lines")
        if !lines.exists || !lines.isHittable { app.swipeUp() }
        let expected = ContextServer.step + "\n" + ContextServer.check
        let changed = XCTNSPredicateExpectation(predicate: NSPredicate(format: "value == %@", expected), object: lines)
        XCTAssertEqual(XCTWaiter().wait(for: [changed], timeout: 5), .completed)
        XCTAssertEqual(lines.value as? String, expected)
        XCTAssertEqual(server.reviewedSteps, [ContextServer.step])
        XCTAssertEqual(server.reviewedPlan, ContextServer.planID)
        capture("Local draft with extra check")
        XCTAssertEqual(server.posts, ["/me/delegations/advice"])
    }
}

private final class ContextServer: @unchecked Sendable {
    private let listener: NWListener
    private let queue = DispatchQueue(label: "gaia.tests.context")
    private let ready = DispatchSemaphore(value: 0)
    private let lock = NSLock()
    static let planID = "6becf47c-f965-425a-bd21-e6598b1789bf"
    private var planIDInRequest: String?
    var reviewedPlan: String? { lock.withLock { planIDInRequest } }
    static let pin = "6a8fc508be7346e9227fbb34c6a0f4cc1da34209"
    static let step = "sync example/orchid " + pin + " main"
    static let check = "build example/orchid " + pin + " iOS"
    private var steps = [String]()
    var reviewedSteps: [String] { lock.withLock { steps } }
    private var writes = [String]()
    var posts: [String] { lock.withLock { writes } }

    private let failFirstActivity: Bool
    private var receivedActivity = false

    private let delayPolicyFailure: Bool
    private var pendingPolicy: NWConnection?

    init(failFirstActivity: Bool = false, delayPolicyFailure: Bool = false) throws {
        self.failFirstActivity = failFirstActivity
        self.delayPolicyFailure = delayPolicyFailure
        let options = NWParameters.tcp
        options.requiredInterfaceType = .loopback
        listener = try NWListener(using: options, on: .any)
    }

    func start() throws -> UInt16 {
        listener.stateUpdateHandler = { [weak self] state in
            if case .ready = state { self?.ready.signal() }
        }
        listener.newConnectionHandler = { [weak self] connection in
            guard let self else { connection.cancel(); return }
            connection.start(queue: queue)
            receive(connection, Data())
        }
        listener.start(queue: queue)
        guard ready.wait(timeout: .now() + 5) == .success, let port = listener.port else { throw URLError(.timedOut) }
        return port.rawValue
    }

    func stop() {
        listener.cancel()
        queue.async {
            self.pendingPolicy?.cancel()
            self.pendingPolicy = nil
        }
    }

    // Hold only the synthetic policy response. Other fixture reads can still complete.
    func rejectPolicyChange() {
        queue.async {
            guard let connection = self.pendingPolicy else { return }
            self.pendingPolicy = nil
            self.reply(connection, status: "409 Conflict", json: "{}")
        }
    }

    private func reply(_ connection: NWConnection, status: String, json: String) {
        let packet = "HTTP/1.1 \(status)\r\nConnection: close\r\nContent-Type: application/json\r\nContent-Length: \(json.utf8.count)\r\n\r\n" + json
        connection.send(content: Data(packet.utf8), completion: .contentProcessed { _ in connection.cancel() })
    }

    private func receive(_ connection: NWConnection, _ buffer: Data) {
        connection.receive(minimumIncompleteLength: 1, maximumLength: 16_384) { [weak self] bytes, _, _, error in
            guard let self, let bytes, error == nil, buffer.count < 32_768 else { connection.cancel(); return }
            let data = buffer + bytes
            let text = String(decoding: data, as: UTF8.self)
            guard let divider = text.range(of: "\r\n\r\n") else { receive(connection, data); return }
            let headers = text[..<divider.lowerBound].components(separatedBy: "\r\n")
            let length = headers.first { $0.lowercased().hasPrefix("content-length: ") }
                .flatMap { Int($0.dropFirst("content-length: ".count)) } ?? 0
            guard text[divider.upperBound...].utf8.count >= length else { receive(connection, data); return }
            let pieces = headers[0].split(separator: " ")
            guard pieces.count >= 2 else { connection.cancel(); return }
            let path = String(pieces[1].prefix { $0 != "?" }).replacingOccurrences(of: "/api/v1", with: "")
            if pieces[0] != "GET" {
                let payload = Data(text[divider.upperBound...].utf8)
                let body = try? JSONSerialization.jsonObject(with: payload) as? [String: Any]
                lock.withLock {
                    self.writes.append(path)
                    if let steps = body?["steps"] as? [String] {
                        self.steps = steps
                        self.planIDInRequest = body?["planId"] as? String
                    }
                }
            }
            if delayPolicyFailure && path == "/me/delegations/policy" {
                pendingPolicy = connection
                return
            }
            let body = response(path.removingPercentEncoding ?? path)
            reply(connection, status: body == nil ? "404 Not Found" : "200 OK", json: body ?? "{}")
        }
    }

    private func response(_ path: String) -> String? {
        let now = Date().ISO8601Format()
        let assignment = "32c259ed-e2e5-4e87-8d47-15cb357027da"
        let earlier = "6acf4701-cd5e-4ddf-9e82-827573931227"
        let routine = "9bd3802c-3be7-4ae8-9079-dbfd39fbfa81"
        switch path {
        case "/memories/chat-default": return #"{"fresh":true,"workUpdatesSupported":true}"#
        case "/me/insights/status":
            return #"{"available":true,"running":true,"shadow":false,"actionsEnabled":false,"modelEnabled":false,"continuityEnabled":true,"serverTime":"\#(now)"}"#
        case "/me/insights/preferences":
            return #"""
            {"revision":1,"enabled":true,"paused":false,"level":"balanced","categories":["dependency"],"sources":["memory"],
             "timeZone":"UTC","quietStart":"22:00","quietEnd":"08:00","dailyLimit":3,"voice":false,"personalize":false,
             "model":false,"investigate":false,"toast":false,"push":false}
            """#
        case "/me/insights/" + assignment:
            return #"""
            {"id":"\#(assignment)","revision":1,"kind":"dependency","title":"Build status","summary":"Release checks passed",
             "why":"Needed for release","classification":"verified","state":"active","urgent":false,"read":false,
             "createdAt":"\#(now)","verifiedAt":"\#(now)","expiresAt":"\#(Date().addingTimeInterval(600).ISO8601Format())",
             "evidence":[],"actions":[]}
            """#
        case "/me/insights/continuity":
            return #"""
            {"revision":12,"contextualPlanning":true,"timeZone":"UTC","smartCatchUp":true,"backgroundInvestigations":false,
             "reviewBehavior":false,"rememberFeedback":true,"signals":[],"groups":[],"reflections":[],
             "situations":[{"id":"release","title":"Orchid release","summary":"Build status","updatedAt":"\#(now)",
                            "history":[],"links":[{"itemId":"\#(assignment)","title":"Build status","reason":"Release gate","relationship":"verified"}]}],
             "goals":[{"id":"release","state":"active","title":"Orchid release","matches":["\#(assignment)"],
                       "steps":[{"label":"Review Android changes","done":false,"detail":"","minutes":12}]},
                      {"id":"sdk","state":"active","title":"SDK testing","matches":[],
                       "steps":[{"label":"Test new packages","done":false,"detail":""}]},
                      {"id":"checked","state":"active","title":"Already done","matches":[],
                       "steps":[{"label":"Check workflow","done":true,"detail":""}]},
                      {"id":"paused","state":"paused","title":"Paused work","matches":[],
                       "steps":[{"label":"Review release","done":false,"detail":""}]}]}
            """#
        case "/me/insights/planning/next":
            return #"""
            {"revision":12,"asOf":"\#(now)","status":"recommended","availableMinutes":15,"limitations":[],
             "recommendation":{"goalId":"release","title":"Review Android changes","estimatedMinutes":12,
             "estimateSource":"owner","reason":"Completing this review unblocks the Orchid release."}}
            """#
        case "/me/insights/planning/scenario":
            return #"""
            {"revision":12,"asOf":"\#(now)","assumption":"Move the Orchid target to the selected time.","affected":[],
             "current":{"status":"on_track","summary":"Two hours remain for testing.","milestones":[],"facts":[],"risks":[],"next":"","evidenceIds":[]},
             "proposed":{"status":"at_risk","summary":"Only 30 minutes remain for testing.","milestones":[],"facts":[],"risks":[],"next":"","evidenceIds":["\#(assignment)"]},
             "limitations":["The build finish time is an estimate."]}
            """#
        case "/me/delegations/capabilities" where delayPolicyFailure:
            return #"{"enabled":true,"mode":"execute","context":true,"maxSteps":16,"policyRevision":1,"frozen":false}"#
        case "/me/delegations/capabilities": return #"{"enabled":true,"mode":"prepare","context":true,"maxSteps":16}"#
        case "/me/activity" where failFirstActivity:
            // The loopback server handles responses serially. The first read fails, then a decision is available.
            if !receivedActivity { receivedActivity = true; return nil }
            return #"""
            {"items":[{"id":"\#(assignment)","source":"delegation","sourceId":"\#(assignment)",
              "title":"Review release notes","status":"proposed","needsYou":true,"done":1,"total":3,
              "actions":[],"detail":"Check the draft before publishing.","updatedAt":"\#(now)","revision":1}],
             "asOf":"\#(now)","needsYou":1,"active":1,"partial":[]}
            """#
        case "/me/activity": return #"{"items":[],"asOf":"\#(now)","needsYou":0,"active":0,"partial":[]}"#
        case "/assistants": return #"{"assistants":[]}"#
        case "/projects": return "[]"
        case "/me/activity/continuity":
            return #"""
            {"revision":6,"asOf":"\#(now)","partial":[],"total":0,"items":[],"alerts":"all","learning":true,
             "contextualAdvice":true,"goals":[],"lessons":[],"suggestions":[],
             "routines":[{"id":"\#(routine)","title":"Orchid release","uses":3,"steps":["Choose a current target for sync (step 1)"]}],
             "plan":{"id":"\#(Self.planID)","title":"Orchid release","steps":["\#(Self.step)"],
                     "sourceId":"\#(assignment)","explanation":[],"preserved":[],"removed":[],"permission":"prepare"}}
            """#
        case "/me/delegations/advice":
            return #"""
            {"revision":6,"advice":{"id":"de90f4b9-9ab7-4384-88b6-2dcc199bb312","title":"Consider an iOS build check",
             "detail":"Two previous releases verified this build. Review the check for the current commit.","check":"\#(Self.check)",
             "examples":[{"assignmentId":"\#(assignment)","title":"Orchid release 1.2"},
                         {"assignmentId":"\#(earlier)","title":"Orchid release 1.1"}]}}
            """#
        case "/me/delegations/" + assignment, "/me/delegations/" + earlier:
            let recent = path.hasSuffix(assignment)
            let id = recent ? assignment : earlier
            let version = recent ? "1.2" : "1.1"
            return #"""
            {"id":"\#(id)","source":"delegation","sourceId":"\#(id)","title":"Orchid release \#(version)",
             "revision":3,"status":"completed","actions":[],"updatedAt":"\#(now)","detail":"Reviewed","needsYou":false,
             "objective":"Orchid release \#(version)","permission":"prepare","events":[],"expiresAt":"\#(now)",
             "result":"Release verification completed","steps":[{"label":"build example/orchid d236921a33980c6252cf097e8f96325d8de758bf iOS","kind":"build",
             "status":"verified","verifiedAt":"\#(now)","detail":"iOS build passed"}]}
            """#
        default: return nil
        }
    }
}
