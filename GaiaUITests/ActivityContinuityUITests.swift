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

    private func tap(_ name: String) {
        let target = element(name)
        _ = target.waitForExistence(timeout: 3)
        for _ in 0..<7 {
            if target.exists && target.isHittable { target.tap(); return }
            app.swipeUp()
        }
        XCTFail("Unable to tap " + name)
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

    func testBriefingAndAssignmentPreferences() {
        XCTAssertTrue(element("briefing.assignment").waitForExistence(timeout: 5) || element("plan").exists)
        capture("Activity briefing")
        tap("alerts")
        verifySheet("Assignment alerts")
        let guidance = app.staticTexts.matching(NSPredicate(format: "label CONTAINS %@", "eligible personal calls")).firstMatch
        XCTAssertTrue(guidance.waitForExistence(timeout: 4))
        capture("Activity alerts")
        let decisionAlerts = app.descendants(matching: .any)
            .matching(NSPredicate(format: "label == %@", "Decisions and problems")).firstMatch
        XCTAssertTrue(decisionAlerts.waitForExistence(timeout: 4))
        decisionAlerts.tap()
        let switchControl = app.switches["activity.learning"].firstMatch
        if !switchControl.exists || !switchControl.isHittable { app.swipeUp() }
        XCTAssertTrue(switchControl.waitForExistence(timeout: 3))
        if switchControl.value as? String == "0" {
            switchControl.switches.firstMatch.exists ? switchControl.switches.firstMatch.tap() : switchControl.tap()
        }
        if !element("settings.save").exists { app.swipeUp() }
        XCTAssertTrue(element("settings.save").waitForExistence(timeout: 5))
        if element("settings.save").isEnabled {
            tap("settings.save")
            XCTAssertTrue(element("saved").waitForExistence(timeout: 8))
            capture("Activity preferences saved")
        }
    }

    func testDeliveryLinkUsesInsightsSettings() {
        tap("alerts")
        verifySheet("Assignment alerts")
        tap("insights.delivery")
        verifySheet("Proactive Intelligence")
        XCTAssertTrue(app.switches["insights.enabled"].firstMatch.waitForExistence(timeout: 8))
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
        tap("routine.save")
        verifySheet("Routines & outcomes")
        capture("Activity routines")
        tap("routine.use")
        verifySheet("Review draft")
        capture("Activity routine preview")
        discard()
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
