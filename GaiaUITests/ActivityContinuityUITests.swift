import XCTest

/// Requires a disposable owner on loopback. The only started assignment has one manual step.
final class ActivityContinuityUITests: XCTestCase {
    private let app = XCUIApplication()

    override func setUpWithError() throws {
        continueAfterFailure = false
        let env = ProcessInfo.processInfo.environment
        guard env["GAIA_CONTINUITY_UI"] == "1", let port = env["GAIA_ACTIVITY_UI_PORT"],
              UInt16(port) != nil else { throw XCTSkip("Requires an isolated local Activity fixture.") }
        app.launchArguments = ["--activity-acceptance"]
        if env["GAIA_UI_LARGE_TEXT"] == "1" {
            app.launchArguments += ["-UIPreferredContentSizeCategoryName", "UICTContentSizeCategoryAccessibilityXXXL"]
        }
        app.launchEnvironment["GAIA_ACTIVITY_UI_PORT"] = port
        app.launchEnvironment["GAIA_ACTIVITY_FIXTURE_TOKEN"] = env["GAIA_ACTIVITY_FIXTURE_TOKEN"]
        app.launch()
    }

    override func tearDownWithError() throws { app.terminate() }

    private func capture(_ name: String) {
        let attachment = XCTAttachment(screenshot: XCUIScreen.main.screenshot())
        attachment.name = name
        attachment.lifetime = .keepAlways
        add(attachment)
    }

    private func element(_ name: String) -> XCUIElement {
        app.descendants(matching: .any).matching(identifier: "activity." + name).firstMatch
    }

    /// SwiftUI creates the next rows lazily, especially at accessibility text sizes.
    private func reveal(_ target: XCUIElement, scrollDown: Bool = false, hittable: Bool = true) {
        _ = target.waitForExistence(timeout: 2)
        for _ in 0..<12 {
            if target.exists && (!hittable || target.isHittable) { return }
            if scrollDown { app.swipeDown() } else { app.swipeUp() }
        }
        XCTFail("Unable to reach " + target.description)
    }

    private func tap(_ name: String) {
        let target = element(name)
        reveal(target)
        target.tap()
    }

    private func enter(_ text: String, in field: String) {
        tap(field)
        element(field).typeText(text)
        let dismiss = app.buttons["activity.planning.dismissKeyboard"].firstMatch
        if dismiss.waitForExistence(timeout: 2) { dismiss.tap() }
    }

    private func confirm(_ name: String) {
        let button = app.alerts.buttons[name].firstMatch
        XCTAssertTrue(button.waitForExistence(timeout: 6), name)
        button.tap()
    }

    private func verifySheet(_ title: String) {
        XCTAssertTrue(app.navigationBars[title].firstMatch.waitForExistence(timeout: 10), title)
    }

    private func discard() {
        tap("planning.discard")
        confirm("Discard")
        XCTAssertTrue(app.navigationBars["Review draft"].waitForNonExistence(timeout: 8))
    }

    func testCombinedDestinationKeepsAssistantDeliveryInTheInbox() throws {
        guard ProcessInfo.processInfo.environment["GAIA_CONTINUITY_SCOPES_UI"] == "1" else {
            throw XCTSkip("Requires the Atlas launch project and Coordinator assistant.")
        }
        func choose(_ name: String) {
            tap("briefing.destination")
            let option = app.buttons[name].firstMatch
            XCTAssertTrue(option.waitForExistence(timeout: 5), name)
            option.tap()
        }
        choose("Atlas launch")
        XCTAssertTrue(app.buttons["Briefing for Atlas launch"].firstMatch.waitForExistence(timeout: 8))
        choose("Coordinator")
        let combined = "Atlas launch · Coordinator"
        XCTAssertTrue(app.buttons["Briefing for " + combined].firstMatch.waitForExistence(timeout: 8))
        capture("Activity combined briefing")
        tap("alerts")
        verifySheet("Assignment alerts")
        XCTAssertTrue(app.staticTexts[combined].firstMatch.waitForExistence(timeout: 5))
        let guidance = app.staticTexts.matching(NSPredicate(format: "label CONTAINS %@", "Named assistants keep")).firstMatch
        reveal(guidance)
        XCTAssertFalse(element("insights.delivery").exists)
        capture("Activity assistant delivery")
    }

    func testBriefingAndAssignmentPreferences() {
        reveal(app.staticTexts["Since your last check"].firstMatch)
        capture("Activity briefing")
        tap("alerts")
        verifySheet("Assignment alerts")
        capture("Activity alerts")
        let decisionAlerts = app.descendants(matching: .any)
            .matching(NSPredicate(format: "label == %@", "Decisions and problems")).firstMatch
        reveal(decisionAlerts)
        decisionAlerts.tap()
        let guidance = app.staticTexts.matching(NSPredicate(format: "label CONTAINS %@", "eligible personal calls")).firstMatch
        reveal(guidance)
        capture("Activity delivery guidance")
        let switchControl = app.switches["activity.learning"].firstMatch
        reveal(switchControl)
        if switchControl.value as? String == "0" {
            switchControl.switches.firstMatch.exists ? switchControl.switches.firstMatch.tap() : switchControl.tap()
        }
        reveal(element("settings.save"), hittable: false)
        if element("settings.save").isEnabled {
            tap("settings.save")
            reveal(element("saved"), scrollDown: true)
            capture("Activity preferences saved")
        }
    }

    func testDeliveryLinkUsesInsightsSettings() {
        tap("alerts")
        verifySheet("Assignment alerts")
        tap("insights.delivery")
        verifySheet("Proactive Intelligence")
        reveal(app.switches["insights.enabled"].firstMatch)
        capture("Activity Insights settings")
    }

    func testUnsavedPlanRequiresDiscardingEdits() {
        tap("plan")
        verifySheet("Plan next steps")
        enter("Check the agenda", in: "planning.title")
        tap("planning.done")
        let discard = app.buttons["Discard edits"].firstMatch
        XCTAssertTrue(discard.waitForExistence(timeout: 5))
        capture("Activity unsaved edits")
        discard.tap()
        XCTAssertTrue(app.navigationBars["Plan next steps"].waitForNonExistence(timeout: 5))
    }

    func testManualAssignmentAndReplanning() {
        tap("plan")
        verifySheet("Plan next steps")
        enter("Review the launch checklist", in: "planning.title")
        enter("Confirm all owners responded", in: "planning.lines")
        tap("previewSteps")
        verifySheet("Review draft")
        XCTAssertTrue(element("planning.lines").waitForExistence(timeout: 3))
        capture("Activity editable draft")
        tap("planning.propose")
        verifySheet("Assignment")
        XCTAssertTrue(app.staticTexts["Review the launch checklist"].firstMatch.waitForExistence(timeout: 6))
        capture("Activity proposal before start")
        tap("start")
        confirm("Start assignment")
        tap("confirm")
        confirm("Confirm step complete")
        tap("planAgain")
        verifySheet("Replan")
        tap("replan.preview")
        verifySheet("Review draft")
        XCTAssertTrue(app.staticTexts.containing(NSPredicate(format: "label CONTAINS %@", "confirmed"))
            .firstMatch.waitForExistence(timeout: 5))
        capture("Activity replan evidence")
        discard()
        tap("saveRoutine")
        verifySheet("Save a routine")
        enter(" revised", in: "planning.title")
        tap("planning.done")
        let discardName = app.buttons["Discard edits"].firstMatch
        XCTAssertTrue(discardName.waitForExistence(timeout: 5))
        capture("Activity routine edits")
        discardName.tap()
        XCTAssertTrue(app.navigationBars["Save a routine"].waitForNonExistence(timeout: 5))
        tap("saveRoutine")
        verifySheet("Save a routine")
        tap("routine.save")
        verifySheet("Routines & outcomes")
        capture("Activity routines")
        tap("routine.use")
        verifySheet("Review draft")
        capture("Activity routine preview")
        discard()
    }

    func testClosingObjectiveEditorRequiresDiscardingEdits() {
        tap("objectives")
        verifySheet("Ongoing objectives")
        tap("objective.add")
        enter("Review the agenda", in: "planning.title")
        XCTAssertFalse(element("goal.plan").exists)
        tap("objective.add")
        let discard = app.buttons["Discard edits"].firstMatch
        XCTAssertTrue(discard.waitForExistence(timeout: 5))
        capture("Activity objective edits")
        discard.tap()
        XCTAssertTrue(element("planning.title").waitForNonExistence(timeout: 5))
    }

    /// Simulate a second device advancing the displayed milestone while its confirmation is open.
    @MainActor func testStaleConfirmationCannotAdvanceTheNextMilestone() async throws {
        let env = ProcessInfo.processInfo.environment
        guard let port = env["GAIA_ACTIVITY_UI_PORT"].flatMap(UInt16.init),
              env["GAIA_CONTINUITY_CONFLICT_UI"] == "1", env["GAIA_ACTIVITY_FIXTURE_TOKEN"] == nil else {
            throw XCTSkip("Requires the disposable simulator relay on loopback.")
        }
        let endpoint = try XCTUnwrap(URL(string: "http://127.0.0.1:\(port)/api/v1/me/activity/continuity"))
        func snapshot(_ body: [String: Any]? = nil) async throws -> [String: Any] {
            var request = URLRequest(url: endpoint)
            request.setValue("Bearer simulator-fixture", forHTTPHeaderField: "Authorization")
            if let body {
                request.httpMethod = "POST"
                request.httpBody = try JSONSerialization.data(withJSONObject: body)
                request.setValue("application/json", forHTTPHeaderField: "Content-Type")
            }
            let (data, response) = try await URLSession.shared.data(for: request)
            XCTAssertEqual((response as? HTTPURLResponse)?.statusCode, 200)
            return try XCTUnwrap(JSONSerialization.jsonObject(with: data) as? [String: Any])
        }
        let title = "Review notes " + UUID().uuidString.prefix(6)
        tap("objectives")
        verifySheet("Ongoing objectives")
        tap("objective.add")
        enter(String(title), in: "planning.title")
        enter("Check the notes\nReview unanswered questions\nFile the summary", in: "planning.lines")
        tap("objective.save")
        XCTAssertTrue(element("saved").waitForExistence(timeout: 8))
        tap("goal.advance")
        let confirm = app.alerts.buttons["Mark complete"].firstMatch
        XCTAssertTrue(confirm.waitForExistence(timeout: 6))
        let before = try await snapshot()
        let first = try XCTUnwrap((before["goals"] as? [[String: Any]])?.first)
        guard first["title"] as? String == title, first["completed"] as? Int == 0 else {
            return XCTFail("Expected a new untouched objective")
        }
        let after = try await snapshot(["action": "advance", "goalId": try XCTUnwrap(first["id"] as? String),
                                        "revision": try XCTUnwrap(before["revision"] as? Int)])
        confirm.tap()
        let conflict = app.staticTexts["This work changed. Review the latest version before deciding."].firstMatch
        XCTAssertTrue(conflict.waitForExistence(timeout: 8))
        XCTAssertTrue(app.staticTexts["Next · Review unanswered questions"].firstMatch.waitForExistence(timeout: 5))
        let final = try await snapshot()
        XCTAssertEqual(final["revision"] as? Int, after["revision"] as? Int)
        XCTAssertEqual((final["goals"] as? [[String: Any]])?.first?["completed"] as? Int, 1)
        capture("Activity stale confirmation")
    }

    func testObjectiveAndNextAssignment() {
        tap("objectives")
        verifySheet("Ongoing objectives")
        tap("objective.add")
        enter("Prepare the next milestone", in: "planning.title")
        enter("Review the brief\nCheck dependencies\nRecord the result", in: "planning.lines")
        tap("objective.save")
        XCTAssertTrue(element("saved").waitForExistence(timeout: 8))
        capture("Activity objective")
        tap("goal.advance")
        confirm("Mark complete")
        XCTAssertTrue(app.staticTexts["Next · Check dependencies"].firstMatch.waitForExistence(timeout: 8))
        capture("Activity progress")
        tap("goal.plan")
        verifySheet("Review draft")
        capture("Activity next assignment")
        discard()
    }
}
