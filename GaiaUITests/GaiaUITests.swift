//
//  GaiaUITests.swift
//  GaiaUITests
//
//  Created by GAIA Framework on 5/18/24.
//

import GaiaSDK
import XCTest

final class GaiaUITests: XCTestCase {

    override func setUpWithError() throws {
        // Put setup code here. This method is called before the invocation of each test method in the class.

        // In UI tests it is usually best to stop immediately when a failure occurs.
        continueAfterFailure = false

        // In UI tests it’s important to set the initial state - such as interface orientation - required for your tests before they run. The setUp method is a good place to do this.
    }

    override func tearDownWithError() throws {
        // Put teardown code here. This method is called after the invocation of each test method in the class.
    }

    func testExample() throws {
        // UI tests must launch the application that they test.
        let app = XCUIApplication()
        app.launch()

        // Use XCTAssert and related functions to verify your tests produce the correct results.
    }

    private func codeFixturePort() throws -> String {
        guard let port = ProcessInfo.processInfo.environment["GAIA_CHAT_CODE_UI_PORT"],
              let number = UInt16(port), number > 0 else {
            throw XCTSkip("Start scripts/continuity-fixture.py --chat-code on loopback.")
        }
        return port
    }

    @MainActor
    func testCodeOverview() throws {
        let port = try codeFixturePort()
        let app = XCUIApplication()
        app.launchArguments = ["--continuity-acceptance", "--code-overview"]
        app.launchEnvironment["GAIA_CONTINUITY_UI_PORT"] = port
        app.launch()
        defer { app.terminate() }
        XCTAssertTrue(app.buttons["code.create"].waitForExistence(timeout: 12))
        for id in ["code.create", "code.repositories", "code.routines", "code.pair"] {
            let action = app.buttons[id]
            XCTAssertGreaterThanOrEqual(action.frame.height, 44, id)
            XCTAssertFalse(action.label.isEmpty, id)
        }
        let image = XCTAttachment(screenshot: XCUIScreen.main.screenshot())
        image.name = "13-overview"
        image.lifetime = .keepAlways
        add(image)
        let filter = app.buttons["code.filter"]
        filter.tap()
        app.buttons.matching(NSPredicate(format: "label BEGINSWITH %@", "In progress")).firstMatch.tap()
        XCTAssertTrue(app.buttons["code.clearFilter"].waitForExistence(timeout: 5))
        let task = app.buttons.matching(NSPredicate(format: "label CONTAINS %@", "Update calendar previews")).firstMatch
        XCTAssertTrue(task.waitForExistence(timeout: 5))
        XCTAssertTrue(task.label.contains("Running"))
        XCTAssertFalse(app.buttons["code.attention"].exists)
        app.buttons["code.clearFilter"].tap()
        XCTAssertTrue(app.buttons["code.create"].waitForExistence(timeout: 5))
    }

    @MainActor
    func testCodeArchiveFilters() throws {
        guard let port = ProcessInfo.processInfo.environment["GAIA_CODE_FILTER_UI_PORT"],
              let number = UInt16(port), number > 0 else {
            throw XCTSkip("Start scripts/continuity-fixture.py --code-filters on loopback.")
        }
        let app = XCUIApplication()
        app.launchArguments = ["--continuity-acceptance", "--code-overview"]
        app.launchEnvironment["GAIA_CONTINUITY_UI_PORT"] = port
        app.launch()
        defer { app.terminate() }

        let filter = app.buttons["code.filter"]
        let attention = app.buttons["code.attention"]
        let clear = app.buttons["code.clearFilter"]
        let archive = app.buttons["Archived (1)"]
        func choose(_ option: String, all: Int, waiting: Int, review: Int) {
            filter.tap()
            XCTAssertTrue(app.buttons[option].waitForExistence(timeout: 5))
            for label in ["All sessions (\(all))", "Needs attention (\(waiting))",
                          "In progress (1)", "Ready for review (\(review))"] {
                XCTAssertTrue(app.buttons[label].exists, label)
            }
            app.buttons[option].tap()
        }
        func change(_ title: String, action: String) {
            let manage = app.buttons["Manage \(title)"]
            XCTAssertTrue(manage.waitForExistence(timeout: 5))
            if !manage.isHittable { app.swipeUp() }
            manage.tap()
            app.buttons[action].tap()
        }
        func restore(_ title: String) {
            app.swipeUp()
            XCTAssertTrue(archive.waitForExistence(timeout: 5))
            if !app.buttons["Manage \(title)"].exists {
                archive.tap()
                app.swipeUp()
            }
            change(title, action: "Restore to Recent")
            XCTAssertTrue(archive.waitForNonExistence(timeout: 5))
            app.swipeDown()
        }

        XCTAssertTrue(attention.waitForExistence(timeout: 12))
        choose("Needs attention (1)", all: 3, waiting: 1, review: 1)
        change("Refresh setup guide", action: "Archive")
        XCTAssertTrue(app.staticTexts["No matching sessions"].waitForExistence(timeout: 5))
        XCTAssertEqual(clear.value as? String, "0 matching sessions")
        clear.tap()
        XCTAssertTrue(app.buttons["code.create"].waitForExistence(timeout: 5))
        XCTAssertFalse(attention.exists)
        app.terminate()
        app.launch()
        let retry = app.buttons["Reload projects"]
        XCTAssertTrue(retry.waitForExistence(timeout: 12))
        XCTAssertFalse(filter.exists)
        XCTAssertFalse(attention.exists)
        XCTAssertFalse(app.buttons["Manage Refresh setup guide"].exists)
        retry.tap()
        XCTAssertTrue(filter.waitForExistence(timeout: 12))
        XCTAssertFalse(attention.exists)
        choose("Ready for review (1)", all: 2, waiting: 0, review: 1)
        XCTAssertTrue(app.buttons["Manage Fix midnight events"].waitForExistence(timeout: 5))
        clear.tap()
        restore("Refresh setup guide")
        XCTAssertTrue(attention.waitForExistence(timeout: 5))
        choose("Ready for review (1)", all: 3, waiting: 1, review: 1)
        change("Fix midnight events", action: "Archive")
        XCTAssertTrue(app.staticTexts["No matching sessions"].waitForExistence(timeout: 5))
        choose("In progress (1)", all: 2, waiting: 1, review: 0)
        XCTAssertTrue(app.buttons["Manage Update calendar previews"].waitForExistence(timeout: 5))
        clear.tap()
        restore("Fix midnight events")
        choose("Needs attention (1)", all: 3, waiting: 1, review: 1)
        XCTAssertTrue(app.buttons["Manage Refresh setup guide"].waitForExistence(timeout: 5))
    }

    @MainActor
    func testChatCodeHandoff() throws {
        let port = try codeFixturePort()
        let app = XCUIApplication()
        app.launchArguments = ["--continuity-acceptance", "-showToolInvocations", "NO"]
        app.launchEnvironment["GAIA_CONTINUITY_UI_PORT"] = port
        app.launch()
        defer { app.terminate() }
        func capture(_ name: String) {
            let image = XCTAttachment(screenshot: XCUIScreen.main.screenshot())
            image.name = name
            image.lifetime = .keepAlways
            add(image)
        }
        func button(_ part: String) -> XCUIElement {
            app.buttons.matching(NSPredicate(format: "label CONTAINS[c] %@", part)).firstMatch
        }
        func tap(_ button: XCUIElement) {
            XCTAssertTrue(button.waitForExistence(timeout: 10))
            if !button.isHittable { app.swipeUp() }
            button.tap()
        }
        func waitForCard(_ label: String) {
            let card = app.buttons["chat.code.card"]
            let condition = NSPredicate(format: "label CONTAINS[c] %@", label)
            let result = XCTWaiter().wait(for: [XCTNSPredicateExpectation(predicate: condition, object: card)], timeout: 18)
            XCTAssertEqual(result, .completed, "Unexpected card \(card.debugDescription)")
            XCTAssertFalse(card.label.contains("Other private chat"))
        }
        tap(app.buttons["New chat"])
        waitForCard("Use GAIA Code")
        tap(app.buttons["chat.code.card"])
        let control = app.switches["chat.code.manage"].firstMatch
        XCTAssertTrue(control.waitForExistence(timeout: 6))
        let example = app.descendants(matching: .any)["chat.code.example"].firstMatch
        XCTAssertFalse(example.exists)
        // SwiftUI exposes the entire form row as a switch. Tap the actual control.
        control.coordinate(withNormalizedOffset: CGVector(dx: 1, dy: 0.5))
            .withOffset(CGVector(dx: -29, dy: 0)).tap()
        XCTAssertTrue(example.waitForExistence(timeout: 5))
        XCTAssertTrue(example.label.contains("run the tests"))
        capture("09-opt-in")
        tap(app.buttons["Done"])
        waitForCard("GAIA Code tasks enabled")
        let assistant = app.buttons["Choose Assistant"].firstMatch
        func checkRowAlignment() {
            XCTAssertTrue(assistant.waitForExistence(timeout: 5))
            let card = app.buttons["chat.code.card"].frame
            XCTAssertEqual(assistant.frame.minX, card.minX, accuracy: 1)
            XCTAssertEqual(assistant.frame.maxX, card.maxX, accuracy: 1)
        }
        checkRowAlignment()
        capture("10-first-message")
        let composer = app.descendants(matching: .any)["chat.composer"].firstMatch
        tap(composer)
        composer.typeText("Use GAIA Code in Calendar.\nSet Monday as the week start.\nRun the tests.")
        let expand = app.buttons["Expand composer"]
        XCTAssertTrue(expand.waitForExistence(timeout: 5))
        checkRowAlignment()
        capture("10-multiline")
        tap(expand)
        tap(app.navigationBars["Compose"].buttons["Done"])
        checkRowAlignment()
        XCTAssertTrue((composer.value as? String)?.contains("Run the tests.") == true)
        app.terminate()
        app.launch()
        tap(button("Calendar filters"))
        waitForCard("Review coding task")
        capture("01-draft")
        tap(app.buttons["chat.code.card"])
        let start = app.buttons["chat.code.start"]
        XCTAssertTrue(start.waitForExistence(timeout: 5))
        XCTAssertFalse(start.isEnabled)
        tap(app.buttons["code.repository"])
        tap(button("Atlas Calendar"))
        XCTAssertTrue(start.isEnabled)
        capture("02-review")
        tap(start)
        waitForCard("Running")
        XCTAssertTrue(app.buttons["chat.code.card"].label.contains("Atlas Calendar"))
        XCTAssertGreaterThanOrEqual(app.buttons["chat.code.settings"].frame.width, 44)
        capture("03-running")
        waitForCard("Completed")
        capture("04-completed")
        tap(app.buttons["chat.code.card"])
        XCTAssertTrue(app.staticTexts.matching(NSPredicate(format: "label CONTAINS %@", "Midnight events now"))
            .firstMatch.waitForExistence(timeout: 8))
        capture("05-results")
        let startPoint = app.coordinate(withNormalizedOffset: CGVector(dx: 0.55, dy: 0.60))
        startPoint.press(forDuration: 0.05, thenDragTo: startPoint.withOffset(CGVector(dx: 0, dy: -190)),
                         withVelocity: .slow, thenHoldForDuration: 0.2)
        capture("05-diff")
        app.terminate()
        app.launch()
        tap(button("Calendar filters"))
        waitForCard("Completed")
        tap(app.buttons["chat.code.settings"])
        XCTAssertTrue(app.switches["chat.code.suggest"].waitForExistence(timeout: 5))
        XCTAssertTrue(app.switches["chat.code.manage"].exists)
        XCTAssertFalse(example.exists)
        capture("06-tools")
        tap(app.buttons["chat.code.github"])
        XCTAssertTrue(app.staticTexts["1 linked"].waitForExistence(timeout: 8))
        tap(app.navigationBars["GitHub"].buttons.firstMatch)
        tap(app.buttons["chat.code.open"])
        XCTAssertTrue(app.buttons["code.create"].waitForExistence(timeout: 8))
        XCTAssertTrue(app.buttons["code.routines"].exists)
        XCTAssertTrue(app.buttons["code.repositories"].exists)
        XCTAssertTrue(app.buttons["code.pair"].exists)
        let attention = app.buttons["code.attention"]
        XCTAssertTrue(attention.waitForExistence(timeout: 5))
        capture("08-code")
        tap(attention)
        XCTAssertTrue(app.buttons["code.clearFilter"].waitForExistence(timeout: 5))
        XCTAssertTrue(button("Refresh setup guide").waitForExistence(timeout: 5))
        // The conversation's completed task remains in the chat behind the sheet.
        // Scope this assertion to a session exclusive to the Code page.
        XCTAssertFalse(button("Update calendar previews").exists)
        capture("11-attention")
        tap(app.buttons["code.clearFilter"])
        XCTAssertTrue(attention.waitForExistence(timeout: 5))
        let preview = button("Update calendar previews")
        if !preview.isHittable {
            // The iPad form sheet loads only the first few rows of a long list.
            attention.swipeUp()
            XCTAssertTrue(preview.waitForExistence(timeout: 5))
            preview.swipeDown()
        }
        XCTAssertTrue(app.buttons["code.create"].waitForExistence(timeout: 5))
        tap(app.buttons["code.create"])
        XCTAssertTrue(app.buttons["code.repository"].waitForExistence(timeout: 5))
        capture("12-new-task")
    }

    @MainActor
    func testCodeFollowUp() throws {
        guard let port = ProcessInfo.processInfo.environment["GAIA_CODE_FOLLOW_UP_UI_PORT"],
              let number = UInt16(port), number > 0 else {
            throw XCTSkip("Start scripts/continuity-fixture.py --follow-up on loopback.")
        }
        let app = XCUIApplication()
        app.launchArguments = ["--continuity-acceptance", "-showToolInvocations", "NO"]
        app.launchEnvironment["GAIA_CONTINUITY_UI_PORT"] = port
        app.launch()
        defer { app.terminate() }
        func capture(_ name: String) {
            let image = XCTAttachment(screenshot: app.screenshot())
            image.name = name
            image.lifetime = .keepAlways
            add(image)
        }
        func tap(_ element: XCUIElement) {
            XCTAssertTrue(element.waitForExistence(timeout: 10))
            if !element.isHittable { app.swipeUp() }
            element.tap()
        }
        func containing(_ label: String) -> XCUIElement {
            app.buttons.matching(NSPredicate(format: "label CONTAINS[c] %@", label)).firstMatch
        }
        func control(_ name: String) -> XCUIElement { app.buttons["code.followup.\(name)"].firstMatch }
        let field = app.descendants(matching: .any)["code.followup.draft"].firstMatch
        let send = control("send")
        tap(containing("Calendar filters"))
        tap(app.buttons["chat.code.card"])
        XCTAssertTrue(field.waitForExistence(timeout: 10))
        for action in [control("model"), control("expand"), send] {
            XCTAssertGreaterThanOrEqual(action.frame.height, 44)
            XCTAssertGreaterThanOrEqual(action.frame.width, 44)
        }
        XCTAssertFalse(send.isEnabled)
        capture("14-ready")
        let checks = containing("Calendar tests")
        // SwiftUI can expose the disclosure as hittable underneath a safe-area inset.
        if checks.frame.maxY > field.frame.minY - 44 {
            let start = app.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.57))
            start.press(forDuration: 0.05, thenDragTo: start.withOffset(CGVector(dx: 0, dy: -220)),
                        withVelocity: .slow, thenHoldForDuration: 0.2)
        }
        tap(checks)
        XCTAssertTrue(app.staticTexts["4 passed"].waitForExistence(timeout: 6))
        capture("15-checks")
        tap(control("model"))
        tap(containing("Code Pro"))
        tap(app.buttons["High"].firstMatch)
        capture("16-model")
        tap(app.buttons["code.model.done"].firstMatch)
        tap(field)
        field.typeText("Check the edge cases.")
        XCTAssertTrue(send.isEnabled)
        capture("17-typing")
        tap(control("expand"))
        let editor = app.descendants(matching: .any)["code.followup.editor"].firstMatch
        XCTAssertTrue(editor.waitForExistence(timeout: 6))
        XCTAssertEqual(editor.value as? String, "Check the edge cases.")
        editor.coordinate(withNormalizedOffset: CGVector(dx: 0.98, dy: 0.96)).tap()
        capture("18-keyboard")
        editor.typeText("\nRun tests.")
        capture("18-expanded")
        tap(control("collapse"))
        XCTAssertTrue(field.waitForExistence(timeout: 6))
        XCTAssertEqual(field.value as? String, "Check the edge cases.\nRun tests.")
        capture("19-draft")
        tap(send)
        let stop = control("stop")
        XCTAssertTrue(stop.waitForExistence(timeout: 8))
        XCTAssertFalse(send.isEnabled)
        tap(field)
        field.typeText("Review the test names.")
        capture("20-queue")
        tap(send)
        XCTAssertTrue(app.staticTexts["Review the test names."].waitForExistence(timeout: 8))
        capture("21-queued")
        tap(stop)
        let alert = app.alerts.firstMatch
        tap(alert.buttons["Cancel"])
        XCTAssertTrue(stop.isHittable)
        tap(stop)
        tap(alert.buttons["Stop both"])
        XCTAssertTrue(field.waitForExistence(timeout: 8))
        XCTAssertFalse(stop.exists)
        XCTAssertFalse(send.isEnabled)
        capture("22-stopped")
    }

    @MainActor
    func testInspectTeamAttempt() throws {
        try inspectTeam(portKey: "GAIA_TEAM_INSPECTION_PORT", dependency: false)
    }

    @MainActor
    func testInspectTeamDependency() throws {
        try inspectTeam(portKey: "GAIA_TEAM_DEPENDENCY_PORT", dependency: true)
    }

    @MainActor
    private func inspectTeam(portKey: String, dependency: Bool) throws {
        guard let port = ProcessInfo.processInfo.environment[portKey],
              let number = UInt16(port), number > 0 else {
            throw XCTSkip("Requires the loopback team inspection fixture.")
        }
        let app = XCUIApplication()
        app.launchArguments = ["--continuity-acceptance"]
        app.launchEnvironment["GAIA_CONTINUITY_UI_PORT"] = port
        app.launch()
        defer { app.terminate() }
        func capture(_ name: String) {
            let image = XCTAttachment(screenshot: XCUIScreen.main.screenshot())
            image.name = name
            image.lifetime = .keepAlways
            add(image)
        }
        func scrollDetail(by distance: CGFloat = 0.30) {
            let start = app.coordinate(withNormalizedOffset: CGVector(dx: 0.62, dy: 0.74))
            let end = app.coordinate(withNormalizedOffset: CGVector(dx: 0.62, dy: 0.74 - distance))
            start.press(forDuration: 0.05, thenDragTo: end, withVelocity: .slow, thenHoldForDuration: 0.15)
        }
        func tap(_ title: String, revealDetails: Bool = false) {
            let target = app.buttons.matching(NSPredicate(format: "label CONTAINS[c] %@", title)).firstMatch
            for _ in 0..<4 {
                if target.waitForExistence(timeout: 2), target.isHittable { break }
                scrollDetail()
            }
            XCTAssertTrue(target.isHittable, "Missing \(title)")
            let offset = target.frame.midY / app.frame.height
            target.tap()
            if revealDetails, offset > 0.36 {
                scrollDetail(by: min(0.44, offset - 0.31))
            }
        }
        tap("Team inspection")
        tap("Conversation options")
        tap("Inspect conversation")
        tap("Team turns")
        capture("Team turns")
        tap("Agent team · Complete")
        XCTAssertTrue(app.navigationBars["Inspect run"].waitForExistence(timeout: 5))
        capture("Lead run")
        tap("Worker timeline", revealDetails: true)
        let last = app.buttons["inspection.team.timeline.\(dependency ? 1 : 2)"]
        XCTAssertTrue(last.waitForExistence(timeout: 5))
        XCTAssertTrue(last.label.contains(dependency ? "B · Attempt 1" : "costs · Attempt 2"))
        capture("Worker timeline")
        tap("Worker timeline")
        tap("Usage by worker", revealDetails: true)
        let evidence = dependency ? "Unpriced reservations" : "Included revisions"
        XCTAssertTrue(app.staticTexts.matching(NSPredicate(format: "label CONTAINS %@", evidence))
            .firstMatch.waitForExistence(timeout: 4))
        capture("Worker usage")
        tap("Usage by worker")
        if dependency {
            tap("rev · Accepted", revealDetails: true)
            XCTAssertTrue(app.staticTexts["Requires A · Accepted"].waitForExistence(timeout: 5))
            XCTAssertTrue(app.staticTexts["Prerequisite wait"].waitForExistence(timeout: 5))
        } else {
            tap("Budget and allowances", revealDetails: true)
            capture("Team budget")
            tap("Budget and allowances")
            tap("Peer messages", revealDetails: true)
            XCTAssertTrue(app.staticTexts.matching(NSPredicate(format: "label CONTAINS %@", "Inbox delay"))
                .firstMatch.waitForExistence(timeout: 4))
            capture("Peer history")
            tap("Peer messages")
            tap("analyst · Accepted", revealDetails: true)
            XCTAssertTrue(app.staticTexts["Review history"].waitForExistence(timeout: 5))
            let history = ["Attempt 1 · Blocked", "Attempt 1 · Changes requested", "Attempt 2 · Accepted"]
            var previous = CGFloat.zero
            for label in history {
                let row = app.staticTexts.matching(NSPredicate(format: "label BEGINSWITH %@", label)).firstMatch
                XCTAssertTrue(row.waitForExistence(timeout: 4))
                XCTAssertGreaterThan(row.frame.midY, previous)
                previous = row.frame.midY
            }
            capture("Review history")
            tap("analyst · Accepted")
            tap("planner · Accepted", revealDetails: true)
        }
        capture("Task details")
        tap("Inspect attempt 1")
        XCTAssertTrue(app.navigationBars["Inspect subagent"].waitForExistence(timeout: 10))
        XCTAssertTrue(app.staticTexts["google/gemini-3.5-flash"].waitForExistence(timeout: 8))
        capture("Child run")
    }

    @MainActor
    func testContinuityAcrossChats() throws {
        guard let port = ProcessInfo.processInfo.environment["GAIA_CONTINUITY_UI_PORT"], UInt16(port) != nil else {
            throw XCTSkip("Requires the loopback conversation continuity fixture.")
        }
        let app = XCUIApplication()
        app.launchArguments = ["--continuity-acceptance"]
        app.launchEnvironment["GAIA_CONTINUITY_UI_PORT"] = port
        app.launch()
        defer { app.terminate() }
        func capture(_ name: String) {
            let image = XCTAttachment(screenshot: XCUIScreen.main.screenshot())
            image.name = name
            image.lifetime = .keepAlways
            add(image)
        }
        let release = app.buttons.matching(NSPredicate(format: "label CONTAINS %@", "Android release")).firstMatch
        XCTAssertTrue(release.waitForExistence(timeout: 15))
        capture("01-chats")
        let header = app.buttons["chats.togglePins"].firstMatch
        XCTAssertTrue(header.waitForExistence(timeout: 6))
        header.tap()
        XCTAssertTrue(release.waitForNonExistence(timeout: 5))
        capture("01-collapsed")
        header.tap()
        XCTAssertTrue(release.waitForExistence(timeout: 5))
        release.press(forDuration: 1)
        let unpin = app.buttons["Unpin chat"].firstMatch
        XCTAssertTrue(unpin.waitForExistence(timeout: 5))
        capture("02-unpin")
        unpin.tap()
        XCTAssertTrue(header.waitForNonExistence(timeout: 6))
        release.press(forDuration: 1)
        let pin = app.buttons["Pin chat"].firstMatch
        XCTAssertTrue(pin.waitForExistence(timeout: 5))
        pin.tap()
        XCTAssertTrue(header.waitForExistence(timeout: 6))
        app.terminate()
        app.launch()
        XCTAssertTrue(release.waitForExistence(timeout: 15))
        let answer = app.buttons.matching(NSPredicate(format: "label CONTAINS %@", "Release follow-up")).firstMatch
        answer.tap()
        let reference = app.buttons["conversation.source.0"].firstMatch
        XCTAssertTrue(reference.waitForExistence(timeout: 15))
        let composer = app.descendants(matching: .any)["chat.composer"].firstMatch
        XCTAssertTrue(composer.waitForExistence(timeout: 8))
        composer.tap()
        composer.typeText("Keep this draft")
        XCTAssertTrue(reference.isHittable)
        capture("03-answer")
        reference.tap()
        let source = app.buttons["conversation.source.open"].firstMatch
        XCTAssertTrue(source.waitForExistence(timeout: 10))
        capture("04-preview")
        source.tap()
        let focused = app.descendants(matching: .any)["identity.source.android-2317"].firstMatch
        XCTAssertTrue(focused.waitForExistence(timeout: 12))
        sleep(1)
        XCTAssertTrue(focused.isHittable)
        let latest = app.buttons["chat.history.latest"].firstMatch
        XCTAssertTrue(latest.waitForExistence(timeout: 5))
        XCTAssertTrue(latest.isHittable)
        XCTAssertLessThanOrEqual(latest.frame.maxY, composer.frame.minY)
        capture("05-source")
        app.navigationBars["Android release"].buttons["BackButton"].firstMatch.tap()
        let back = app.buttons["Back to answer"].firstMatch
        XCTAssertTrue(back.waitForExistence(timeout: 8))
        back.tap()
        XCTAssertTrue(composer.waitForExistence(timeout: 10))
        XCTAssertEqual(composer.value as? String, "Keep this draft")
        capture("06-draft")
    }

    @MainActor
    func testPinnedDeletionRequiresConfirmation() throws {
        guard let port = ProcessInfo.processInfo.environment["GAIA_CONTINUITY_DELETE_FIXTURE_PORT"],
              let value = UInt16(port), value > 0 else {
            throw XCTSkip("Requires a dedicated in-memory continuity fixture.")
        }
        let app = XCUIApplication()
        app.launchArguments = ["--continuity-acceptance"]
        app.launchEnvironment["GAIA_CONTINUITY_UI_PORT"] = port
        app.launch()
        defer { app.terminate() }
        let pin = app.buttons["chats.row.android"].firstMatch
        let other = app.buttons["chats.row.answer"].firstMatch
        XCTAssertTrue(pin.waitForExistence(timeout: 12))
        XCTAssertTrue(other.exists)
        app.buttons["Edit"].firstMatch.tap()
        app.buttons["Select Chats"].firstMatch.tap()
        let selected = app.buttons.matching(NSPredicate(format: "label CONTAINS %@", "Android release")).firstMatch
        XCTAssertTrue(selected.waitForExistence(timeout: 5))
        selected.tap()
        let remove = app.buttons["Delete"].firstMatch
        remove.tap()
        let confirmation = app.alerts["Delete this chat?"].firstMatch
        XCTAssertTrue(confirmation.waitForExistence(timeout: 5))
        confirmation.buttons["Cancel"].tap()
        XCTAssertTrue(confirmation.waitForNonExistence(timeout: 5))
        XCTAssertTrue(selected.exists)
        remove.tap()
        XCTAssertTrue(confirmation.waitForExistence(timeout: 5))
        confirmation.buttons["Delete"].tap()
        XCTAssertTrue(other.waitForExistence(timeout: 8))
        XCTAssertFalse(pin.exists)
        XCTAssertFalse(app.buttons["chats.togglePins"].exists)
    }

    @MainActor
    func testContinuitySharedSandbox() throws {
        let environment = ProcessInfo.processInfo.environment
        guard let port = environment["GAIA_CONTINUITY_SANDBOX_PORT"], UInt16(port) != nil,
              let atlas = environment["GAIA_CONTINUITY_CHAT"], let anchor = environment["GAIA_CONTINUITY_MESSAGE"] else {
            throw XCTSkip("Requires the shared, disposable, local multi-client sandbox.")
        }
        let app = XCUIApplication()
        app.launchArguments = ["--continuity-acceptance"]
        app.launchEnvironment["GAIA_CONTINUITY_UI_PORT"] = port
        defer { app.terminate() }
        func capture(_ name: String) {
            let image = XCTAttachment(screenshot: XCUIScreen.main.screenshot())
            image.name = name
            image.lifetime = .keepAlways
            add(image)
        }
        app.launch()
        let ios = app.buttons.matching(NSPredicate(format: "label CONTAINS %@", "iOS testing")).firstMatch
        let journal = app.buttons.matching(NSPredicate(format: "label CONTAINS %@", "Atlas release journal")).firstMatch
        XCTAssertTrue(journal.waitForExistence(timeout: 12))
        capture("11-shared")
        if !ios.isHittable { app.swipeUp() }
        XCTAssertTrue(ios.waitForExistence(timeout: 10))
        ios.press(forDuration: 1)
        let pin = app.buttons["Pin chat"].firstMatch
        if pin.waitForExistence(timeout: 3) {
            pin.tap()
            sleep(1)
            app.terminate()
            app.launch()
            XCTAssertTrue(ios.waitForExistence(timeout: 12))
            capture("12-pinned")
            ios.press(forDuration: 1)
        }
        let unpin = app.buttons["Unpin chat"].firstMatch
        XCTAssertTrue(unpin.waitForExistence(timeout: 5))
        unpin.tap()
        sleep(1)
        capture("13-unpinned")
        journal.tap()
        XCTAssertTrue(app.descendants(matching: .any)["chat.composer"].firstMatch.waitForExistence(timeout: 12))
        sleep(2)
        capture("14-latest")
        app.terminate()
        app.launchEnvironment["GAIA_CONTINUITY_CHAT"] = atlas
        app.launchEnvironment["GAIA_CONTINUITY_MESSAGE"] = anchor
        app.launch()
        let focus = app.descendants(matching: .any)["identity.source." + anchor].firstMatch
        XCTAssertTrue(focus.waitForExistence(timeout: 14))
        sleep(1)
        XCTAssertTrue(focus.isHittable)
        capture("15-anchor")
        let latest = app.buttons.matching(NSPredicate(format: "label CONTAINS 'New messages' OR label CONTAINS 'Jump to latest'")).firstMatch
        XCTAssertTrue(latest.waitForExistence(timeout: 5))
        latest.tap()
        XCTAssertTrue(focus.waitForNonExistence(timeout: 10))
        sleep(1)
        capture("16-jump")
    }

    @MainActor
    private func handoffApplication() throws -> XCUIApplication {
        let environment = ProcessInfo.processInfo.environment
        guard let port = environment["GAIA_HANDOFF_PORT"], UInt16(port) != nil else {
            throw XCTSkip("Requires an isolated multi-device conversation sandbox.")
        }
        let app = XCUIApplication()
        app.launchArguments = ["--continuity-acceptance"]
        app.launchEnvironment["GAIA_CONTINUITY_UI_PORT"] = port
        return app
    }

    @MainActor
    private func keepScreen(_ name: String) {
        let image = XCTAttachment(screenshot: XCUIScreen.main.screenshot())
        image.name = name
        image.lifetime = .keepAlways
        add(image)
    }

    @MainActor
    func testHandoffRevokedSourceAfterBackground() throws {
        let app = try handoffApplication()
        guard ProcessInfo.processInfo.environment["GAIA_HANDOFF_REVOKE"] == "1" else {
            throw XCTSkip("Requires the loopback fixture with --revoke-after-open.")
        }
        app.launch()
        defer { app.terminate() }
        let row = app.buttons["chats.row.answer"].firstMatch
        XCTAssertTrue(row.waitForExistence(timeout: 15))
        row.tap()
        let source = app.buttons["conversation.source.0"].firstMatch
        XCTAssertTrue(source.waitForExistence(timeout: 8))
        source.tap()
        let open = app.buttons["conversation.source.open"].firstMatch
        XCTAssertTrue(open.waitForExistence(timeout: 8))
        open.tap()
        let focus = app.descendants(matching: .any)["identity.source.android-2317"].firstMatch
        XCTAssertTrue(focus.waitForExistence(timeout: 10))
        XCUIDevice.shared.press(.home)
        app.activate()
        XCTAssertTrue(app.staticTexts["Source unavailable"].firstMatch.waitForExistence(timeout: 10))
        XCTAssertTrue(focus.waitForNonExistence(timeout: 6))
        XCTAssertFalse(open.exists)
        keepScreen("handoff-revoked")
    }

    @MainActor
    func testHandoffAnchor() throws {
        let app = try handoffApplication()
        let env = ProcessInfo.processInfo.environment
        let id = try XCTUnwrap(env["GAIA_HANDOFF_CHAT"])
        let anchor = try XCTUnwrap(env["GAIA_HANDOFF_MESSAGE"])
        app.launchEnvironment["GAIA_CONTINUITY_CHAT"] = id
        app.launchEnvironment["GAIA_CONTINUITY_MESSAGE"] = anchor
        defer { app.terminate() }
        let focus = app.descendants(matching: .any)["identity.source." + anchor].firstMatch
        for mode in ["opened", "reopened"] {
            app.launch()
            XCTAssertTrue(focus.waitForExistence(timeout: 18))
            sleep(1)
            XCTAssertTrue(focus.isHittable)
            keepScreen("handoff-\(mode)")
            app.terminate()
        }
    }

    @MainActor
    func testHandoffRestoredPinAndDecision() throws {
        let app = try handoffApplication()
        let env = ProcessInfo.processInfo.environment
        guard let id = env["GAIA_HANDOFF_CHAT"], let pinned = env["GAIA_HANDOFF_EXPECT_PIN"],
              ["0", "1"].contains(pinned) else {
            throw XCTSkip("Requires a target conversation and its expected server pin state.")
        }
        app.launch()
        defer { app.terminate() }
        let rows = app.buttons.matching(identifier: "chats.row." + id)
        let row = rows.firstMatch
        XCTAssertTrue(row.waitForExistence(timeout: 15))
        XCTAssertEqual(rows.count, 1)
        keepScreen(pinned == "1" ? "handoff-origin-pin" : "handoff-restored-recent")
        row.press(forDuration: 1)
        let action = pinned == "1" ? "Unpin chat" : "Pin chat"
        XCTAssertTrue(app.buttons[action].firstMatch.waitForExistence(timeout: 6))
        app.terminate()
        app.launch()
        XCTAssertTrue(row.waitForExistence(timeout: 15))
        let start = ContinuousClock.now
        row.tap()
        let decision = app.staticTexts.matching(NSPredicate(format: "label CONTAINS %@", "verify the TestFlight invitation")).firstMatch
        XCTAssertTrue(decision.waitForExistence(timeout: 12))
        print("iOS decision tap to visible \(start.duration(to: .now))")
        XCTAssertTrue(decision.isHittable)
        keepScreen("handoff-origin-decision")
    }

    @MainActor
    func testHandoffUnpin() throws {
        try verifyPinChange(pinned: false)
    }

    @MainActor
    func testHandoffPin() throws {
        try verifyPinChange(pinned: true)
    }

    @MainActor
    private func verifyPinChange(pinned: Bool) throws {
        let app = try handoffApplication()
        let key = pinned ? "GAIA_HANDOFF_PIN" : "GAIA_HANDOFF_UNPIN"
        guard let id = ProcessInfo.processInfo.environment[key] else {
            throw XCTSkip("Requires a disposable target chat ID.")
        }
        app.launch()
        defer { app.terminate() }
        let rows = app.buttons.matching(identifier: "chats.row." + id)
        let row = rows.firstMatch
        XCTAssertTrue(row.waitForExistence(timeout: 15))
        XCTAssertEqual(rows.count, 1)
        keepScreen(pinned ? "handoff-unpinned" : "handoff-pinned")
        row.press(forDuration: 1)
        let action = app.buttons[pinned ? "Pin chat" : "Unpin chat"].firstMatch
        XCTAssertTrue(action.waitForExistence(timeout: 6))
        action.tap()
        sleep(1)
        app.terminate()
        app.launch()
        XCTAssertTrue(row.waitForExistence(timeout: 15))
        XCTAssertEqual(rows.count, 1)
        keepScreen(pinned ? "handoff-pinned" : "handoff-unpinned")
        row.press(forDuration: 1)
        let inverse = app.buttons[pinned ? "Unpin chat" : "Pin chat"].firstMatch
        XCTAssertTrue(inverse.waitForExistence(timeout: 6))
    }

    @MainActor
    func testHandoffSourceAndReturn() throws {
        let app = try handoffApplication()
        let env = ProcessInfo.processInfo.environment
        guard let answerID = env["GAIA_HANDOFF_ANSWER_CHAT"], let messageID = env["GAIA_HANDOFF_SOURCE"] else {
            throw XCTSkip("Requires a completed handoff answer with a verified source.")
        }
        app.launch()
        defer { app.terminate() }
        let rows = app.buttons.matching(NSPredicate(format: "identifier BEGINSWITH %@", "chats.row."))
        guard rows.firstMatch.waitForExistence(timeout: 18) else {
            return XCTFail("The chat list did not load.")
        }
        // Other devices may have added chats ahead of this answer in the lazy list.
        let row = app.buttons["chats.row." + answerID].firstMatch
        let start = app.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.82))
        let end = app.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.38))
        for _ in 0..<8 {
            if row.exists && row.isHittable { break }
            start.press(forDuration: 0.05, thenDragTo: end, withVelocity: .slow, thenHoldForDuration: 0.1)
        }
        guard row.exists && row.isHittable else {
            return XCTFail("Could not reach the requested answer in the chat list.")
        }
        row.tap()
        let draft = "Check this before sharing"
        let composer = app.descendants(matching: .any)["chat.composer"].firstMatch
        if env["GAIA_HANDOFF_DRAFT"] == "1" {
            XCTAssertTrue(composer.waitForExistence(timeout: 10))
            composer.tap()
            composer.typeText(draft)
        }
        let index = env["GAIA_HANDOFF_INDEX"] ?? "0"
        let primary = app.buttons["conversation.source.0"].firstMatch
        XCTAssertTrue(primary.waitForExistence(timeout: 14))
        if index != "0" {
            let expand = app.buttons["conversation.source.toggle"].firstMatch
            XCTAssertTrue(expand.waitForExistence(timeout: 6))
            expand.tap()
        }
        let source = app.buttons["conversation.source." + index].firstMatch
        XCTAssertTrue(source.waitForExistence(timeout: 6))
        if index != "0" { XCTAssertNotEqual(primary.label, source.label) }
        keepScreen("handoff-answer")
        source.tap()
        let original = app.buttons["conversation.source.open"].firstMatch
        XCTAssertTrue(original.waitForExistence(timeout: 10))
        keepScreen("handoff-preview")
        original.tap()
        let message = app.descendants(matching: .any)["identity.source." + messageID].firstMatch
        XCTAssertTrue(message.waitForExistence(timeout: 15))
        sleep(1)
        XCTAssertTrue(message.isHittable)
        keepScreen("handoff-source")
        app.navigationBars.buttons["BackButton"].firstMatch.tap()
        let back = app.buttons["Back to answer"].firstMatch
        XCTAssertTrue(back.waitForExistence(timeout: 8))
        back.tap()
        XCTAssertTrue(primary.waitForExistence(timeout: 10))
        if env["GAIA_HANDOFF_DRAFT"] == "1" {
            XCTAssertTrue(composer.waitForExistence(timeout: 10))
            XCTAssertEqual(composer.value as? String, draft)
        }
        keepScreen("handoff-return")
    }

    @MainActor
    private func answerApp(_ fixture: String) throws -> XCUIApplication {
        let environment = ProcessInfo.processInfo.environment
        guard let port = environment["GAIA_ANSWER_UI_PORT"], let id = environment["GAIA_ANSWER_\(fixture)"] else {
            throw XCTSkip("Requires the disposable loopback answer fixtures.")
        }
        let app = XCUIApplication()
        app.launchArguments = ["--answer-acceptance"]
        app.launchEnvironment["GAIA_ANSWER_UI_PORT"] = port
        app.launchEnvironment["GAIA_ANSWER_CHAT"] = id
        app.launch()
        XCTAssertTrue(app.buttons["answer.expand"].firstMatch.waitForExistence(timeout: 10))
        return app
    }

    @MainActor
    func testAnswerPlannerChoiceSurvivesRelaunch() throws {
        let app = try answerApp("PLANNER")
        defer { app.terminate() }
        XCTAssertTrue(app.descendants(matching: .any).matching(NSPredicate(format: "label CONTAINS %@", "440"))
            .firstMatch.waitForExistence(timeout: 6))
        app.buttons["answer.option.2"].firstMatch.tap()
        XCTAssertTrue(app.descendants(matching: .any).matching(NSPredicate(format: "label CONTAINS %@", "720"))
            .firstMatch.waitForExistence(timeout: 5))
        sleep(1)
        app.terminate()
        app.launch()
        XCTAssertTrue(app.descendants(matching: .any).matching(NSPredicate(format: "label CONTAINS %@", "720"))
            .firstMatch.waitForExistence(timeout: 8))
        app.buttons["answer.option.1"].firstMatch.tap()
        XCTAssertTrue(app.descendants(matching: .any).matching(NSPredicate(format: "label CONTAINS %@", "440"))
            .firstMatch.waitForExistence(timeout: 5))
        sleep(1)
        app.buttons["answer.text"].firstMatch.tap()
        XCTAssertTrue(app.buttons["answer.text"].firstMatch.label.contains("Interactive"))
        app.buttons["answer.text"].firstMatch.tap()
        app.buttons.matching(NSPredicate(format: "label CONTAINS %@", "Updated version")).firstMatch.tap()
        let previous = app.buttons.matching(NSPredicate(format: "label CONTAINS %@", "Previous version")).firstMatch
        XCTAssertTrue(previous.waitForExistence(timeout: 5))
        XCTAssertTrue(previous.isHittable)
    }

    @MainActor
    func testAnswerTabAndQuiz() throws {
        let app = try answerApp("TABS")
        defer { app.terminate() }
        XCTAssertTrue(app.textFields.firstMatch.waitForExistence(timeout: 5))
        app.buttons["Star Catalog & Flashcards"].firstMatch.tap()
        XCTAssertTrue(app.descendants(matching: .any).matching(NSPredicate(format: "label CONTAINS %@", "Sirius"))
            .firstMatch.waitForExistence(timeout: 5))
        let reveal = app.buttons["Reveal answer"].firstMatch
        if !reveal.isHittable { app.swipeUp() }
        reveal.tap()
        XCTAssertTrue(app.buttons["Hide answer"].firstMatch.waitForExistence(timeout: 5))
        app.buttons["Next card"].firstMatch.tap()
        XCTAssertTrue(app.buttons["Reveal answer"].firstMatch.exists)
    }

    @MainActor
    func testAnswerConnectedPanelsRequireGesture() throws {
        let app = try answerApp("DASHBOARD")
        defer { app.terminate() }
        for title in ["tasks", "pending approvals", "workflows", "media", "devices"] {
            let show = app.buttons["Show my \(title)"].firstMatch
            if !show.isHittable { app.swipeUp() }
            show.tap()
            let hide = app.buttons["Hide my \(title)"].firstMatch
            XCTAssertTrue(hide.waitForExistence(timeout: 5))
            XCTAssertTrue(app.progressIndicators.firstMatch.waitForNonExistence(timeout: 8))
            XCTAssertFalse(app.staticTexts["Couldn’t load these items."].firstMatch.exists)
            hide.tap()
        }
    }

    func testActivityShareExtension() throws {
        let environment = ProcessInfo.processInfo.environment
        try XCTSkipUnless(environment["GAIA_ACTIVITY_SHARE_TEST"] == "1",
                          "Requires a disposable simulator and local Activity account")
        let app = XCUIApplication()
        app.launchArguments = ["--activity-acceptance", "--share-activity-link"]
        app.launchEnvironment["GAIA_ACTIVITY_UI_PORT"] = environment["GAIA_ACTIVITY_UI_PORT"]
        app.launchEnvironment["GAIA_ACTIVITY_FIXTURE_TOKEN"] = environment["GAIA_ACTIVITY_FIXTURE_TOKEN"]
        app.launch()
        continueAfterFailure = false
        let share = app.buttons["activity.shareFixture"].firstMatch
        XCTAssertTrue(share.waitForExistence(timeout: 10))
        share.tap()
        let names = NSPredicate(format: "label IN %@", ["GAIA", "GAIA Activity"])
        let target = app.descendants(matching: .any).matching(names).firstMatch
        if !target.waitForExistence(timeout: 4) {
            let more = app.buttons["More"].firstMatch
            if more.exists { more.tap() }
        }
        XCTAssertTrue(target.waitForExistence(timeout: 5))
        target.tap()
        let copy = app.buttons["Copy for one minute"].firstMatch
        XCTAssertTrue(copy.waitForExistence(timeout: 8))
        XCTAssertTrue(app.staticTexts["https://github.com/example/app/pull/7"].exists)
        let preview = XCTAttachment(screenshot: XCUIScreen.main.screenshot())
        preview.name = "Review sanitized link"
        preview.lifetime = .keepAlways
        add(preview)
        copy.tap()
        let create = app.buttons["activity.delegate"].firstMatch
        XCTAssertTrue(create.waitForExistence(timeout: 5))
        create.tap()
        let chooser = app.buttons["Add a GitHub link"].firstMatch
        XCTAssertTrue(chooser.waitForExistence(timeout: 10))
        chooser.tap()
        let paste = app.buttons["activity.paste"].firstMatch
        XCTAssertTrue(paste.waitForExistence(timeout: 5))
        paste.tap()
        let field = app.textFields["activity.link"].firstMatch
        XCTAssertTrue(field.waitForExistence(timeout: 5))
        XCTAssertEqual(field.value as? String, "https://github.com/example/app/pull/7")
        app.terminate()
    }

    func testReviewedAssignmentLifecycle() throws {
        try exerciseActivity(selected: false)
    }

    func testActivityPreauthorizationCanBeRevoked() throws {
        try XCTSkipUnless(ProcessInfo.processInfo.environment["GAIA_ACTIVITY_SELECTED"] == "1")
        try exerciseActivity(selected: true)
    }

    private func coordinationApp() throws -> XCUIApplication {
        guard let port = ProcessInfo.processInfo.environment["GAIA_COORDINATION_PORT"], UInt16(port) != nil else {
            throw XCTSkip("Requires an isolated Activity test relay on the simulator loopback.")
        }
        let app = XCUIApplication()
        app.launchArguments = ["--activity-acceptance"]
        app.launchEnvironment["GAIA_ACTIVITY_UI_PORT"] = port
        app.launch()
        return app
    }

    private func coordinationTap(_ app: XCUIApplication, _ name: String) {
        let button = app.buttons["activity." + name].firstMatch
        if !button.waitForExistence(timeout: 2) { app.swipeUp() }
        for _ in 0..<5 where !button.exists || !button.isHittable { app.swipeUp() }
        XCTAssertTrue(button.waitForExistence(timeout: 4), name)
        button.tap()
    }

    private func captureActivity(_ name: String) {
        let photo = XCTAttachment(screenshot: XCUIScreen.main.screenshot())
        photo.name = name
        photo.lifetime = .keepAlways
        add(photo)
    }

    /// The relay accepts only a disposable, Personal, read-only assignment with the configured title.
    func testActivityHandoffAcrossClients() throws {
        let env = ProcessInfo.processInfo.environment
        guard let claim = env["GAIA_COORDINATION_CLAIM"], !claim.isEmpty,
              let title = env["GAIA_COORDINATION_TITLE"], !title.isEmpty else {
            throw XCTSkip("Requires one fresh handoff from the preceding client.")
        }
        let app = try coordinationApp()
        defer { app.terminate() }
        coordinationTap(app, "claim")
        let code = app.textFields["activity.code"].firstMatch
        XCTAssertTrue(code.waitForExistence(timeout: 5))
        code.tap()
        code.typeText(claim)
        coordinationTap(app, "continue")
        XCTAssertTrue(app.staticTexts[title].firstMatch.waitForExistence(timeout: 8))
        XCTAssertTrue(app.staticTexts.matching(NSPredicate(format: "label ==[c] %@", "Personal")).firstMatch.exists)
        XCTAssertTrue(app.staticTexts["Monitoring"].firstMatch.exists || app.staticTexts["Waiting"].firstMatch.exists)
        captureActivity("Coordination incoming")
        coordinationTap(app, "pause")
        let confirm = app.alerts.buttons["Pause"].firstMatch
        XCTAssertTrue(confirm.waitForExistence(timeout: 4))
        confirm.tap()
        XCTAssertTrue(app.buttons["activity.resume"].firstMatch.waitForExistence(timeout: 8))
        app.swipeDown()
        XCTAssertTrue(app.staticTexts["Paused"].firstMatch.waitForExistence(timeout: 5))
        captureActivity("Coordination paused")
        coordinationTap(app, "share")
        coordinationTap(app, "generate")
        XCTAssertTrue(app.staticTexts["activity.handoff.code"].firstMatch.waitForExistence(timeout: 5))
        // The receiving test client claims the code while this sheet is still open.
        XCTAssertTrue(app.staticTexts["Code expired."].firstMatch.waitForExistence(timeout: 68))
    }

    func testActivityHealthAndPagedHistory() throws {
        try XCTSkipUnless(ProcessInfo.processInfo.environment["GAIA_COORDINATION_FIXTURE"] == "1")
        let app = try coordinationApp()
        defer { app.terminate() }
        coordinationTap(app, "controls")
        let pending = app.staticTexts["Pending notifications"].firstMatch
        if !pending.waitForExistence(timeout: 3) || !pending.isHittable { app.swipeUp() }
        XCTAssertTrue(pending.waitForExistence(timeout: 3))
        captureActivity("Coordination outcomes")
        app.buttons["Cancel"].firstMatch.tap()
        app.segmentedControls.buttons["History"].firstMatch.tap()
        coordinationTap(app, "loadMore")
        XCTAssertTrue(app.buttons["Retry this page"].firstMatch.waitForExistence(timeout: 5))
        coordinationTap(app, "loadMore")
        let older = app.buttons.matching(NSPredicate(format: "label CONTAINS %@", "Earlier release")).firstMatch
        XCTAssertTrue(older.waitForExistence(timeout: 4))
        XCTAssertFalse(app.buttons["activity.loadMore"].firstMatch.exists)
        captureActivity("Coordination history")
    }

    func testActivityCoordinatedRelease() throws {
        try XCTSkipUnless(ProcessInfo.processInfo.environment["GAIA_COORDINATION_FIXTURE"] == "1")
        let app = try coordinationApp()
        defer { app.terminate() }
        coordinationTap(app, "assignment")
        coordinationTap(app, "authorize")
        XCTAssertTrue(app.navigationBars["Review release"].waitForExistence(timeout: 5))
        captureActivity("Coordination budget")
        for _ in 0..<10 {
            let item = app.staticTexts.matching(NSPredicate(format: "label CONTAINS %@", "Verify npm provenance")).firstMatch
            if item.exists && item.isHittable { break }
            app.swipeUp()
        }
        let grant = app.buttons["activity.commitDecision"].firstMatch
        if !grant.exists || !grant.isHittable { app.swipeUp() }
        XCTAssertTrue(grant.waitForExistence(timeout: 5))
        XCTAssertFalse(grant.isEnabled)
        captureActivity("Coordination provenance")
        app.buttons["Cancel"].firstMatch.tap()
    }

    /// The GET-only fixture isolates one known test plan and cannot submit decisions.
    func testActivityInspectCoordinatedRelease() throws {
        let env = ProcessInfo.processInfo.environment
        guard let title = env["GAIA_COORDINATION_READ_ONLY_TITLE"], !title.isEmpty else {
            throw XCTSkip("Requires a read-only relay with a two-repository release.")
        }
        let app = try coordinationApp()
        defer { app.terminate() }
        if let section = env["GAIA_COORDINATION_SECTION"], section != "Now" {
            app.segmentedControls.buttons[section].firstMatch.tap()
        }
        coordinationTap(app, "assignment")
        XCTAssertTrue(app.staticTexts[title].firstMatch.waitForExistence(timeout: 8))
        captureActivity("Coordination live assignment")
        for number in [1, 8, 13] {
            let prefix = "\(number). " + (number == 13 ? "Publish GitHub release" : "Merge pull request")
            let row = app.staticTexts.matching(NSPredicate(format: "label BEGINSWITH %@", prefix)).firstMatch
            for _ in 0..<16 where !row.exists || !row.isHittable {
                let start = app.coordinate(withNormalizedOffset: CGVector(dx: 0.7, dy: 0.76))
                let end = app.coordinate(withNormalizedOffset: CGVector(dx: 0.7, dy: 0.25))
                start.press(forDuration: 0.05, thenDragTo: end, withVelocity: .slow, thenHoldForDuration: 0.18)
            }
            XCTAssertTrue(row.waitForExistence(timeout: 4), prefix)
            if row.frame.midY > app.frame.height * 0.68 {
                let start = app.coordinate(withNormalizedOffset: CGVector(dx: 0.7, dy: 0.69))
                let end = app.coordinate(withNormalizedOffset: CGVector(dx: 0.7, dy: 0.34))
                start.press(forDuration: 0.05, thenDragTo: end, withVelocity: .slow, thenHoldForDuration: 0.18)
            }
            captureActivity("Coordination live step \(number)")
        }
    }

    func testActivityLinkOutputAndSetAssignmentLimit() throws {
        try XCTSkipUnless(ProcessInfo.processInfo.environment["GAIA_COORDINATION_FIXTURE"] == "1")
        let app = try coordinationApp()
        defer { app.terminate() }
        coordinationTap(app, "delegate")
        coordinationTap(app, "permission")
        app.buttons["Authorize this release plan"].firstMatch.tap()
        let input = app.descendants(matching: .any).matching(identifier: "activity.steps").firstMatch
        XCTAssertTrue(input.waitForExistence(timeout: 5))
        input.tap()
        let head = String(repeating: "a", count: 40)
        let base = String(repeating: "b", count: 40)
        let line = "merge mobile/demo#42 \(head) main \(base)"
        input.typeText(line)
        app.buttons["activity.dismissKeyboard"].firstMatch.tap()
        let picker = app.buttons["Add a repository step"].firstMatch
        if !picker.exists || !picker.isHittable { app.swipeUp() }
        picker.tap()
        coordinationTap(app, "operation.tag")
        coordinationTap(app, "linkOutput")
        let link = app.buttons.matching(NSPredicate(format: "label CONTAINS %@", "mobile/demo#42")).firstMatch
        XCTAssertTrue(link.waitForExistence(timeout: 4))
        link.tap()
        let tag = app.descendants(matching: .any).matching(identifier: "activity.repository.Tag").firstMatch
        XCTAssertTrue(tag.waitForExistence(timeout: 4))
        tag.tap()
        tag.typeText("v2.0.0")
        coordinationTap(app, "repository.dismissKeyboard")
        captureActivity("Coordination link")
        coordinationTap(app, "repository.add")
        if !input.exists { app.swipeDown() }
        XCTAssertEqual(input.value as? String, line + "\ntag mobile/demo v2.0.0 @1")
        let limit = app.switches["activity.limitAssignment"].firstMatch
        for _ in 0..<5 where !limit.exists || !limit.isHittable { app.swipeUp() }
        XCTAssertTrue(limit.waitForExistence(timeout: 5))
        limit.coordinate(withNormalizedOffset: CGVector(dx: 0.93, dy: 0.5)).tap()
        let cap = app.steppers["activity.changeLimit"].firstMatch
        if !cap.exists || !cap.isHittable { app.swipeUp() }
        XCTAssertTrue(cap.waitForExistence(timeout: 4))
        cap.coordinate(withNormalizedOffset: CGVector(dx: 1, dy: 0.5))
            .withOffset(CGVector(dx: -72, dy: 0)).tap()
        let updated = NSPredicate(format: "label CONTAINS %@ OR value CONTAINS %@", "Maximum changes · 1", "Maximum changes · 1")
        XCTAssertTrue(app.descendants(matching: .any).matching(updated).firstMatch.waitForExistence(timeout: 3))
        captureActivity("Coordination assignment limit")
    }

    /// Loopback only. The fixture must use a synthetic proposal and a simulated connector.
    func testActivityReleaseReview() throws {
        let env = ProcessInfo.processInfo.environment
        guard let port = env["GAIA_RELEASE_FIXTURE_PORT"], UInt16(port) != nil else {
            throw XCTSkip("Requires a disposable release review fixture.")
        }
        let app = XCUIApplication()
        app.launchArguments = ["--activity-acceptance"]
        app.launchEnvironment["GAIA_ACTIVITY_UI_PORT"] = port
        app.launch()
        defer { app.terminate() }

        func reveal(_ element: XCUIElement) {
            if !element.waitForExistence(timeout: 2) { app.swipeUp() }
            for _ in 0..<5 {
                if element.exists && element.isHittable { return }
                app.swipeUp()
            }
            XCTAssertTrue(element.exists && element.isHittable)
        }
        func capture(_ name: String) {
            let photo = XCTAttachment(screenshot: XCUIScreen.main.screenshot())
            photo.name = name
            photo.lifetime = .keepAlways
            add(photo)
        }

        let assignment = app.buttons["activity.assignment"].firstMatch
        reveal(assignment)
        assignment.tap()
        XCTAssertTrue(app.navigationBars["Assignment"].waitForExistence(timeout: 5))
        capture("Release assignment")
        let authorize = app.buttons["activity.authorize"].firstMatch
        reveal(authorize)
        if env["GAIA_RELEASE_FIXTURE_DISABLED"] == "1" {
            XCTAssertFalse(authorize.isEnabled)
            capture("Release authorization disabled")
            return
        }
        authorize.tap()
        XCTAssertTrue(app.navigationBars["Review release"].waitForExistence(timeout: 5))
        capture("Release targets")
        let patch = app.buttons["Review proposed patch"].firstMatch
        reveal(patch)
        patch.tap()
        let export = app.buttons["Export patch"].firstMatch
        reveal(export)
        if export.frame.midY > app.frame.height * 0.55 {
            let start = app.coordinate(withNormalizedOffset: CGVector(dx: 0.8, dy: 0.8))
            let end = app.coordinate(withNormalizedOffset: CGVector(dx: 0.8, dy: 0.37))
            start.press(forDuration: 0.05, thenDragTo: end, withVelocity: .slow, thenHoldForDuration: 0.3)
        }
        capture("Release patch")
        let choice = app.switches["activity.reviewedTargets"].firstMatch
        reveal(choice)
        let grant = app.buttons["activity.commitDecision"].firstMatch
        reveal(grant)
        XCTAssertFalse(grant.isEnabled)
        choice.coordinate(withNormalizedOffset: CGVector(dx: 0.93, dy: 0.5)).tap()
        XCTAssertTrue(grant.wait(for: \.isEnabled, toEqual: true, timeout: 4))
        capture("Release confirmation")
        grant.tap()
        let paused = app.buttons["activity.pause"].firstMatch
        // The owner may still be at the end of a long proposal when the running controls move above the steps.
        if !paused.waitForExistence(timeout: 8) || !paused.isHittable {
            app.swipeDown()
            app.swipeDown()
        }
        reveal(paused)
        XCTAssertFalse(authorize.exists)
        capture("Release controls")
    }

    func testActivityDependencyEditor() throws {
        guard let port = ProcessInfo.processInfo.environment["GAIA_RELEASE_FIXTURE_PORT"], UInt16(port) != nil else {
            throw XCTSkip("Requires a disposable release review fixture.")
        }
        let app = XCUIApplication()
        app.launchArguments = ["--activity-acceptance"]
        app.launchEnvironment["GAIA_ACTIVITY_UI_PORT"] = port
        app.launch()
        defer { app.terminate() }

        func reveal(_ element: XCUIElement) {
            if !element.waitForExistence(timeout: 2) { app.swipeUp() }
            for _ in 0..<5 {
                if element.exists && element.isHittable { return }
                app.swipeUp()
            }
            XCTAssertTrue(element.exists && element.isHittable)
        }
        func button(_ name: String) {
            let element = app.buttons[name].firstMatch
            reveal(element)
            element.tap()
        }
        func enter(_ name: String, _ value: String) {
            let id = "activity.repository." + name
            let input = app.descendants(matching: .any).matching(identifier: id).firstMatch
            reveal(input)
            input.tap()
            input.typeText(value)
        }

        button("activity.delegate")
        button("activity.permission")
        button("Prepare privately")
        button("Add a repository step")
        button("activity.preparePatch")
        XCTAssertTrue(app.navigationBars["Prepare dependencies"].waitForExistence(timeout: 4))
        XCTAssertFalse(app.buttons["activity.repository.add"].firstMatch.isEnabled)
        let sha = String(repeating: "abcde12345", count: 4)
        enter("Repository", "mobile/demo")
        enter("Commit SHA", sha)
        enter("Workspace path", "packages/app")
        enter("Packages", "ui-kit@2.1.0 tools@1.2.0")
        let addStep = app.buttons["activity.repository.add"].firstMatch
        reveal(addStep)
        XCTAssertTrue(addStep.isEnabled)
        let image = XCTAttachment(screenshot: XCUIScreen.main.screenshot())
        image.name = "Dependency editor"
        image.lifetime = .keepAlways
        add(image)
        addStep.tap()
        let field = app.descendants(matching: .any).matching(identifier: "activity.steps").firstMatch
        XCTAssertTrue(field.waitForExistence(timeout: 4))
        XCTAssertEqual(field.value as? String, "patch mobile/demo \(sha) packages/app ui-kit@2.1.0 tools@1.2.0")
    }

    func testActivityPrepareBranchFromVerifiedPatch() throws {
        guard let port = ProcessInfo.processInfo.environment["GAIA_RELEASE_PATCH_FIXTURE_PORT"],
              UInt16(port) != nil else {
            throw XCTSkip("Requires an isolated synthetic patch fixture with no GitHub connection.")
        }
        let app = XCUIApplication()
        app.launchArguments = ["--activity-acceptance"]
        app.launchEnvironment["GAIA_ACTIVITY_UI_PORT"] = port
        app.launch()
        defer { app.terminate() }
        func tap(_ id: String) {
            let element = app.buttons["activity." + id].firstMatch
            if !element.waitForExistence(timeout: 3) { app.swipeUp() }
            for _ in 0..<5 {
                if element.exists && element.isHittable { element.tap(); return }
                app.swipeUp()
            }
            XCTFail(id + " unavailable")
        }
        func capture(_ name: String) {
            let photo = XCTAttachment(screenshot: XCUIScreen.main.screenshot())
            photo.name = name
            photo.lifetime = .keepAlways
            add(photo)
        }
        app.segmentedControls.buttons["History"].firstMatch.tap()
        tap("assignment")
        tap("applyPatch")
        let field = app.descendants(matching: .any).matching(identifier: "activity.patchBranch").firstMatch
        XCTAssertTrue(field.waitForExistence(timeout: 5))
        let env = ProcessInfo.processInfo.environment
        let source = env["GAIA_RELEASE_PATCH_ID"] ?? "6d0f800d-9220-44f9-8065-76448b219ee0"
        let number = env["GAIA_RELEASE_PATCH_NUMBER"] ?? "2"
        let branch = "deps-\(source.prefix(8))-\(number)"
        XCTAssertEqual(field.value as? String, branch)
        let permission = NSPredicate(format: "label CONTAINS %@ OR value == %@", "Ask before changes", "Ask before changes")
        XCTAssertTrue(app.descendants(matching: .any).matching(permission).firstMatch.exists)
        capture("Dependency branch plan")
        tap("clearBranch")
        XCTAssertNotEqual(field.value as? String, branch)
        field.tap()
        field.typeText(branch + "-review\n")
        XCTAssertEqual(field.value as? String, branch + "-review")
        if env["GAIA_RELEASE_DRAFT"] == "1" {
            let include = app.switches["activity.linkDraft"].firstMatch
            if !include.exists || !include.isHittable { app.swipeUp() }
            XCTAssertTrue(include.waitForExistence(timeout: 5))
            XCTAssertEqual(include.value as? String, "0")
            include.coordinate(withNormalizedOffset: CGVector(dx: 0.93, dy: 0.5)).tap()
            let target = app.textFields["activity.targetBranch"].firstMatch
            if !target.exists || !target.isHittable { app.swipeUp() }
            XCTAssertTrue(target.waitForExistence(timeout: 5))
            target.tap()
            target.typeText((env["GAIA_RELEASE_TARGET"] ?? "develop") + "\n")
            capture("Dependency linked draft")
        }
        tap("propose")
        tap("start")
        app.alerts.buttons["Start assignment"].firstMatch.tap()
        tap("approve")
        XCTAssertTrue(app.navigationBars["Review release"].waitForExistence(timeout: 5))
        capture("Dependency write approval")
        let commit = app.buttons["activity.commitDecision"].firstMatch
        for _ in 0..<5 where !commit.exists || !commit.isHittable { app.swipeUp() }
        XCTAssertTrue(commit.waitForExistence(timeout: 4))
        XCTAssertFalse(commit.isEnabled)
        app.buttons["Cancel"].firstMatch.tap()
        XCTAssertTrue(app.buttons["activity.approve"].firstMatch.waitForExistence(timeout: 4))
    }

    func testActivityPrivatePreparation() throws {
        let env = ProcessInfo.processInfo.environment
        guard env["GAIA_ACTIVITY_PRIVATE_REVIEW"] == "1",
              let port = env["GAIA_ACTIVITY_UI_PORT"], UInt16(port) != nil else {
            throw XCTSkip("Requires an isolated synthetic account with a single completed patch in History.")
        }
        let app = XCUIApplication()
        app.launchArguments = ["--activity-acceptance"]
        app.launchEnvironment["GAIA_ACTIVITY_UI_PORT"] = port
        app.launchEnvironment["GAIA_ACTIVITY_FIXTURE_TOKEN"] = env["GAIA_ACTIVITY_FIXTURE_TOKEN"]
        app.launch()
        defer { app.terminate() }

        func tap(_ id: String) {
            let element = app.descendants(matching: .any).matching(identifier: "activity." + id).firstMatch
            if !element.waitForExistence(timeout: 5) { app.swipeUp() }
            for _ in 0..<4 where !element.exists || !element.isHittable { app.swipeUp() }
            XCTAssertTrue(element.waitForExistence(timeout: 5), id)
            XCTAssertTrue(element.isHittable, id)
            element.tap()
        }

        tap("controls")
        XCTAssertTrue(app.navigationBars["Activity controls"].waitForExistence(timeout: 5))
        XCTAssertTrue(app.switches["activity.contextAllowed"].firstMatch.waitForExistence(timeout: 3))
        app.buttons["Cancel"].firstMatch.tap()
        tap("delegate")
        let calendar = app.buttons["Check a personal appointment"].firstMatch
        if !calendar.waitForExistence(timeout: 4) || !calendar.isHittable { app.swipeUp() }
        calendar.tap()
        app.swipeUp()
        if env["GAIA_ACTIVITY_PICK_APPOINTMENT"] == "1" {
            tap("appointment")
            app.swipeDown()
            let field = app.descendants(matching: .any).matching(identifier: "activity.steps").firstMatch
            XCTAssertTrue((field.value as? String)?.contains("appointment ") == true)
        } else {
            XCTAssertTrue(app.buttons["Refresh events"].firstMatch.waitForExistence(timeout: 15))
        }
        app.buttons["Cancel"].firstMatch.tap()
        app.segmentedControls.buttons["History"].firstMatch.tap()
        tap("assignment")
        let patch = app.buttons["Review private changes"].firstMatch
        for _ in 0..<4 where !patch.waitForExistence(timeout: 2) || !patch.isHittable { app.swipeUp() }
        patch.tap()
        let export = app.buttons["Export patch"].firstMatch
        if !export.waitForExistence(timeout: 2) { app.swipeUp() }
        XCTAssertTrue(export.waitForExistence(timeout: 8))
        if export.frame.midY > app.frame.height * 0.55 {
            let start = app.coordinate(withNormalizedOffset: CGVector(dx: 0.75, dy: 0.8))
            let end = app.coordinate(withNormalizedOffset: CGVector(dx: 0.75, dy: 0.28))
            start.press(forDuration: 0.05, thenDragTo: end, withVelocity: .slow, thenHoldForDuration: 0.3)
        }
        XCTAssertTrue(export.isHittable)
        let screenshot = XCTAttachment(screenshot: XCUIScreen.main.screenshot())
        screenshot.name = "Private patch review"
        screenshot.lifetime = .keepAlways
        add(screenshot)
    }

    private func exerciseActivity(selected: Bool) throws {
        let environment = ProcessInfo.processInfo.environment
        guard let port = environment["GAIA_ACTIVITY_UI_PORT"], UInt16(port) != nil else {
            throw XCTSkip("Requires a disposable, local Activity fixture")
        }
        let app = XCUIApplication()
        app.launchArguments = ["--activity-acceptance"]
        app.launchEnvironment["GAIA_ACTIVITY_UI_PORT"] = port
        app.launchEnvironment["GAIA_ACTIVITY_FIXTURE_TOKEN"] = environment["GAIA_ACTIVITY_FIXTURE_TOKEN"]
        app.launch()

        func capture(_ name: String) {
            let image = XCTAttachment(screenshot: XCUIScreen.main.screenshot())
            image.name = name
            image.lifetime = .keepAlways
            add(image)
        }

        func tap(_ id: String) {
            let element = app.descendants(matching: .any).matching(identifier: "activity." + id).firstMatch
            if !element.waitForExistence(timeout: 2) { app.swipeUp() }
            for _ in 0..<5 where !element.exists || !element.isHittable { app.swipeUp() }
            if !element.exists { app.swipeDown() }
            XCTAssertTrue(element.waitForExistence(timeout: 5), id)
            XCTAssertTrue(element.isHittable, id)
            element.tap()
        }

        func decide(_ id: String, title: String) {
            tap(id)
            let choice = app.alerts.buttons[title].firstMatch
            XCTAssertTrue(choice.waitForExistence(timeout: 5), title)
            choice.tap()
        }

        func dismissKeyboard() {
            let dismiss = app.buttons["activity.dismissKeyboard"].firstMatch
            if dismiss.waitForExistence(timeout: 2), dismiss.isHittable { dismiss.tap() }
        }

        tap("delegate")
        let objective = app.descendants(matching: .any).matching(identifier: "activity.objective").firstMatch
        XCTAssertTrue(objective.waitForExistence(timeout: 5))
        objective.tap()
        objective.typeText("Review the mobile release notes")
        dismissKeyboard()
        capture("Activity editor")
        if selected {
            tap("permission")
            let option = app.buttons["Allow one reminder"].firstMatch
            XCTAssertTrue(option.waitForExistence(timeout: 5))
            option.tap()
            tap("steps")
            let steps = app.descendants(matching: .any).matching(identifier: "activity.steps").firstMatch
            steps.typeText("Confirm the mobile release")
            dismissKeyboard()
            let add = app.buttons["Add a personal reminder"].firstMatch
            if !add.isHittable { app.swipeUp() }
            XCTAssertTrue(add.waitForExistence(timeout: 5))
            add.tap()
            tap("reminder")
            app.textFields["activity.reminder"].firstMatch.typeText("Review release notes")
            dismissKeyboard()
            tap("addReminder")
        }
        tap("propose")
        XCTAssertTrue(app.navigationBars["Assignment"].waitForExistence(timeout: 12))
        capture("Review before starting")
        if selected {
            decide("authorize", title: "Start and authorize reminder")
            decide("pause", title: "Pause")
            decide("resume", title: "Resume")
            decide("confirm", title: "Confirm step complete")
            XCTAssertTrue(app.buttons["activity.approve"].firstMatch.waitForExistence(timeout: 8))
            capture("Reapproval required after pause")
            decide("reject", title: "Reject and stop")
            app.terminate()
            return
        }
        decide("start", title: "Start assignment")
        decide("pause", title: "Pause")
        decide("resume", title: "Resume")
        tap("share")
        tap("generate")
        XCTAssertTrue(app.staticTexts["activity.handoff.code"].waitForExistence(timeout: 5))
        tap("revoke")
        XCTAssertTrue(app.staticTexts["Code revoked."].waitForExistence(timeout: 5))
        app.buttons["Close"].firstMatch.tap()
        decide("confirm", title: "Confirm step complete")
        app.swipeDown()
        let result = app.descendants(matching: .any).matching(NSPredicate(format: "label CONTAINS %@", "All planned checks")).firstMatch
        XCTAssertTrue(result.waitForExistence(timeout: 10))
        XCTAssertFalse(app.buttons["activity.confirm"].exists)
        capture("Verified outcome")
        app.terminate()
    }

    func testWithdrawAdaptiveIdentityConsentWhileUnavailable() throws {
        guard let port = ProcessInfo.processInfo.environment["GAIA_IDENTITY_DISABLED_UI_PORT"], UInt16(port) != nil else {
            throw XCTSkip("Requires a disabled, disposable deployment with previously active identity consent")
        }
        let app = XCUIApplication()
        app.launchArguments = ["--identity-acceptance"]
        app.launchEnvironment["GAIA_IDENTITY_UI_PORT"] = port
        app.launch()
        let mode = app.buttons["identity.mode"]
        XCTAssertTrue(mode.waitForExistence(timeout: 15))
        let active = NSPredicate(format: "enabled == true AND value != %@", "Off")
        XCTAssertEqual(XCTWaiter.wait(for: [XCTNSPredicateExpectation(predicate: active, object: mode)], timeout: 10), .completed)
        mode.tap()
        XCTAssertFalse(app.buttons["Recall only"].firstMatch.isEnabled)
        XCTAssertFalse(app.buttons["Recall and form new memories"].firstMatch.isEnabled)
        app.buttons["Off"].firstMatch.tap()
        let disabled = NSPredicate(format: "enabled == false AND value == %@", "Off")
        XCTAssertEqual(XCTWaiter.wait(for: [XCTNSPredicateExpectation(predicate: disabled, object: mode)], timeout: 10), .completed)
        app.terminate()
        app.launch()
        XCTAssertTrue(mode.waitForExistence(timeout: 15))
        XCTAssertEqual(mode.value as? String, "Off")
    }

    func testAdaptiveIdentityJournalOnSimulator() throws {
        let environment = ProcessInfo.processInfo.environment
        guard let port = environment["GAIA_IDENTITY_UI_PORT"] else {
            throw XCTSkip("Requires the disposable loopback identity fixture")
        }
        guard UInt16(port) != nil else { return XCTFail("Invalid loopback fixture port") }
        let app = XCUIApplication()
        app.launchArguments = ["--identity-acceptance"]
        app.launchEnvironment["GAIA_IDENTITY_UI_PORT"] = port
        if let id = environment["GAIA_IDENTITY_UI_ASSISTANT"] { app.launchEnvironment["GAIA_IDENTITY_UI_ASSISTANT"] = id }
        app.launch()
        XCTAssertTrue(app.buttons["identity.mode"].waitForExistence(timeout: 15))
        if environment["GAIA_IDENTITY_UI_REFLECT"] == "1" {
            let reflect = app.buttons["Reflect now"]
            for _ in 0..<6 where !reflect.isHittable { app.swipeUp() }
            reflect.tap()
            let receipt = app.staticTexts.containing(NSPredicate(format: "label BEGINSWITH %@ OR label BEGINSWITH %@",
                                                               "Queued", "No pending experiences")).firstMatch
            XCTAssertTrue(receipt.waitForExistence(timeout: 10))
            for _ in 0..<6 where !app.buttons["Journal"].isHittable { app.swipeDown() }
        }
        app.buttons["Journal"].tap()
        let source = app.buttons.containing(NSPredicate(format: "label CONTAINS[c] %@", "pauses")).firstMatch
        XCTAssertTrue(source.waitForExistence(timeout: 15))
        let journal = XCTAttachment(screenshot: XCUIScreen.main.screenshot())
        journal.name = "Identity journal"
        journal.lifetime = .keepAlways
        add(journal)
        source.tap()
        XCTAssertTrue(app.staticTexts["Supporting evidence"].firstMatch.waitForExistence(timeout: 8) ||
                      app.staticTexts["SUPPORTING EVIDENCE"].firstMatch.exists)
        let detail = XCTAttachment(screenshot: XCUIScreen.main.screenshot())
        detail.name = "Identity journal evidence"
        detail.lifetime = .keepAlways
        add(detail)
        // Real evidence can span several screens before the edit controls.
        let pin = app.buttons["Pin"]
        let unpin = app.buttons["Unpin"]
        for _ in 0..<8 where !pin.isHittable && !unpin.isHittable { app.swipeUp() }
        if unpin.isHittable { unpin.tap() }
        XCTAssertTrue(pin.waitForExistence(timeout: 8))
        pin.tap()
        XCTAssertTrue(unpin.waitForExistence(timeout: 8))
        app.buttons["Correct wording…"].tap()
        let editor = app.textViews.firstMatch
        XCTAssertTrue(editor.waitForExistence(timeout: 8))
        editor.tap()
        editor.typeKey("a", modifierFlags: .command)
        let correction = "I leave a pause after each rehearsal step so there is time for feedback."
        editor.typeText(correction)
        XCTAssertEqual(editor.value as? String, correction)
        app.buttons["Save"].tap()
        XCTAssertTrue(app.buttons["Correct wording…"].waitForExistence(timeout: 8))
        let image = XCTAttachment(screenshot: XCUIScreen.main.screenshot())
        image.name = "Identity journal management"
        image.lifetime = .keepAlways
        add(image)
        app.navigationBars.buttons.element(boundBy: 0).tap()
        let updated = app.buttons.containing(NSPredicate(format: "label CONTAINS %@", correction)).firstMatch
        XCTAssertTrue(updated.waitForExistence(timeout: 8))
        updated.tap()
        XCTAssertTrue(app.staticTexts[correction].firstMatch.waitForExistence(timeout: 8))
    }

    func testShareNamedIdentityLessonWithGAIA() throws {
        let env = ProcessInfo.processInfo.environment
        guard let port = env["GAIA_IDENTITY_UI_PORT"], UInt16(port) != nil,
              let assistant = env["GAIA_IDENTITY_UI_ASSISTANT"],
              let lesson = env["GAIA_IDENTITY_UI_LESSON"] else {
            throw XCTSkip("Requires a named lesson in a disposable journal and an enabled built-in identity")
        }
        let app = XCUIApplication()
        app.launchArguments = ["--identity-acceptance"]
        app.launchEnvironment = ["GAIA_IDENTITY_UI_PORT": port, "GAIA_IDENTITY_UI_ASSISTANT": assistant]
        app.launch()
        app.buttons["Journal"].tap()
        let predicate = NSPredicate(format: "label CONTAINS[c] %@", lesson)
        let entry = app.buttons.containing(predicate).firstMatch
        let search = app.textFields["Search journal"]
        XCTAssertTrue(search.waitForExistence(timeout: 15))
        search.tap()
        search.typeText(lesson + "\n")
        XCTAssertTrue(entry.waitForExistence(timeout: 10))
        entry.tap()
        let share = app.buttons["Share lesson with GAIA…"]
        for _ in 0..<8 where !share.isHittable { app.swipeUp() }
        share.tap()
        let confirm = app.buttons["Share with GAIA"]
        XCTAssertTrue(confirm.waitForExistence(timeout: 8))
        confirm.tap()
        XCTAssertTrue(app.buttons["Shared with GAIA"].waitForExistence(timeout: 10))
        app.terminate()
        app.launchEnvironment = ["GAIA_IDENTITY_UI_PORT": port]
        app.launch()
        app.buttons["Journal"].tap()
        XCTAssertTrue(search.waitForExistence(timeout: 15))
        search.tap()
        search.typeText(lesson + "\n")
        XCTAssertTrue(app.buttons.containing(NSPredicate(format: "label CONTAINS[c] %@ AND label CONTAINS[c] %@",
                                                         "Shared lesson from", lesson)).firstMatch.waitForExistence(timeout: 10))
    }

    func testMemorySettingsPersistOnSimulator() throws {
        let environment = ProcessInfo.processInfo.environment
        guard let port = environment["GAIA_MEMORY_UI_PORT"], UInt16(port) != nil else {
            throw XCTSkip("Requires the loopback memory acceptance fixture")
        }
        let app = XCUIApplication()
        app.launchArguments = ["--memory-settings-acceptance"]
        app.launchEnvironment["GAIA_MEMORY_UI_PORT"] = port
        app.launch()

        let fresh = app.switches["Start new chats Fresh by default"]
        let learning = app.switches["Learn from future conversations"]
        func waitFor(_ element: XCUIElement, value: String) {
            let condition = NSPredicate(format: "exists == true AND enabled == true AND value == %@", value)
            XCTAssertEqual(XCTWaiter.wait(for: [XCTNSPredicateExpectation(predicate: condition, object: element)], timeout: 12), .completed)
        }
        waitFor(fresh, value: "0")
        waitFor(learning, value: "1")
        let organize = app.buttons["Organize now"]
        XCTAssertTrue(organize.waitForExistence(timeout: 12))
        organize.tap()
        XCTAssertTrue(app.staticTexts["Personal · Nothing pending."].waitForExistence(timeout: 12))
        app.buttons["organizeScope"].tap()
        app.buttons["Calendar fixture"].firstMatch.tap()
        organize.tap()
        XCTAssertTrue(app.staticTexts["Calendar fixture · Nothing pending."].waitForExistence(timeout: 12))
        func tapSwitch(_ element: XCUIElement) {
            // SwiftUI exposes the whole labelled row as a switch. Tap the trailing native control.
            element.coordinate(withNormalizedOffset: CGVector(dx: 0.94, dy: 0.5)).tap()
        }
        tapSwitch(fresh)
        waitFor(fresh, value: "1")
        tapSwitch(learning)
        waitFor(learning, value: "0")
        app.terminate()
        app.launch()
        waitFor(fresh, value: "1")
        waitFor(learning, value: "0")
        tapSwitch(learning)
        waitFor(learning, value: "1")
        let review = app.buttons["Review learned memories"].firstMatch
        XCTAssertTrue(review.waitForExistence(timeout: 8))
        review.tap()
        XCTAssertTrue(app.buttons["Show pinned memories"].waitForExistence(timeout: 8))
        app.buttons["memory.learned.actions"].firstMatch.tap()
        let pin = app.buttons["Pin"].firstMatch
        XCTAssertTrue(pin.waitForExistence(timeout: 8))
        pin.tap()
        app.buttons["Show pinned memories"].tap()
        XCTAssertTrue(app.buttons["Show all memories"].waitForExistence(timeout: 8))
        XCTAssertTrue(app.buttons["memory.learned.actions"].firstMatch.waitForExistence(timeout: 8))
        app.buttons["memory.learned.actions"].firstMatch.tap()
        XCTAssertTrue(app.buttons["Unpin"].firstMatch.waitForExistence(timeout: 8))
    }

    func testSubagentCandidateLaunch() throws {
        try XCTSkipUnless(ProcessInfo.processInfo.environment["GAIA_SUBAGENT_LAUNCH"] == "1")
        XCUIDevice.shared.orientation = .portrait
        let app = XCUIApplication()
        app.launch()
        let system = XCUIApplication(bundleIdentifier: "com.apple.springboard")
        let otherAppPrompt = system.alerts.containing(.staticText, identifier: "Open in “GaiaAI”?").firstMatch
        if otherAppPrompt.waitForExistence(timeout: 2) {
            otherAppPrompt.buttons["Cancel"].tap()
            app.activate()
        }
        if system.alerts.buttons["Not Now"].waitForExistence(timeout: 3) {
            system.alerts.buttons["Not Now"].tap()
        }
        let ready = NSPredicate { _, _ in
            app.buttons["More"].exists || app.buttons["Sign in to GAIA"].exists
        }
        XCTAssertEqual(XCTWaiter.wait(for: [XCTNSPredicateExpectation(predicate: ready, object: nil)], timeout: 20), .completed)
        let screenshot = XCTAttachment(screenshot: XCUIScreen.main.screenshot())
        screenshot.name = "Subagent-candidate-launch"
        screenshot.lifetime = .keepAlways
        add(screenshot)
    }

    func testLaunchPerformance() throws {
        if #available(macOS 10.15, iOS 13.0, tvOS 13.0, watchOS 7.0, *) {
            // This measures how long it takes to launch your application.
            measure(metrics: [XCTApplicationLaunchMetric()]) {
                XCUIApplication().launch()
            }
        }
    }
}

final class TextDraftNativeUITests: XCTestCase {
    private let app = XCUIApplication()

    override func setUpWithError() throws {
        try XCTSkipUnless(UIDevice.current.userInterfaceIdiom == .phone)
        continueAfterFailure = false
        XCUIDevice.shared.orientation = .portrait
        app.launchArguments = ["--text-draft-acceptance"]
        app.launch()
        XCTAssertTrue(app.navigationBars["Draft text message"].waitForExistence(timeout: 5))
    }

    func testCancelContactPickerReturnsToDraft() {
        let chooseContact = app.buttons["Choose from Contacts"]
        chooseContact.tap()

        // Contacts loads in a system sheet. The draft has its own Cancel button underneath.
        let pickerBar = app.navigationBars.matching(NSPredicate(format: "identifier != %@", "Draft text message"))
        let cancel = pickerBar.buttons["Cancel"].firstMatch
        XCTAssertTrue(cancel.waitForExistence(timeout: 30), "The Contacts picker should offer Cancel")
        cancel.tap()

        XCTAssertTrue(cancel.waitForNonExistence(timeout: 5))
        XCTAssertTrue(chooseContact.isHittable)
        XCTAssertEqual(app.descendants(matching: .any)["Message body"].value as? String, "Draft for review")
    }

    func testPickSimulatorContactAddress() throws {
        #if targetEnvironment(simulator)
        app.buttons["Choose from Contacts"].tap()
        let sample = app.staticTexts["John Appleseed"].firstMatch
        try XCTSkipUnless(sample.waitForExistence(timeout: 5), "Requires the sample simulator contacts")
        sample.tap()
        let email = app.staticTexts.matching(NSPredicate(format: "label CONTAINS '@'")).firstMatch
        for _ in 0..<3 where !email.isHittable {
            app.swipeUp()
        }
        XCTAssertTrue(email.waitForExistence(timeout: 5))
        let address = email.label
        email.tap()
        let recipient = app.textFields["Recipient phone number or email"]
        XCTAssertTrue(recipient.waitForExistence(timeout: 5))
        XCTAssertEqual(recipient.value as? String, address)
        XCTAssertTrue(app.staticTexts["John Appleseed"].exists)
        #else
        throw XCTSkip("Uses Xcode’s sample contact on the simulator")
        #endif
    }

    func testSystemTextComposerCanCancel() throws {
        let review = app.buttons["Review"]
        try XCTSkipUnless(review.waitForExistence(timeout: 3), "Requires an iPhone configured for Messages")
        let recipient = app.textFields["Recipient phone number or email"]
        recipient.tap()
        recipient.typeText("qa@example.invalid")
        XCTAssertTrue(review.isEnabled)
        review.tap()
        XCTAssertTrue(app.navigationBars["New Message"].waitForExistence(timeout: 10))
        app.buttons["Cancel"].firstMatch.tap()
        if app.buttons["Delete Draft"].waitForExistence(timeout: 2) {
            app.buttons["Delete Draft"].tap()
        }
        XCTAssertTrue(review.waitForExistence(timeout: 5))
        XCTAssertEqual(recipient.value as? String, "qa@example.invalid")
    }
}

/// Actual production ChatRow/sheet input on a disposable simulator. Does not qualify auth or VoiceOver.
final class WebSourcesNativeUITests: XCTestCase {
    private var app: XCUIApplication!

    override func setUpWithError() throws {
        continueAfterFailure = false
        #if compiler(>=6.4)
        if #available(iOS 27.0, *), ProcessInfo.processInfo.environment["GAIA_WEB_EXTENDED_UI"] == "1" {
            try XCUIDevice.shared.voiceOverService.disable()
        }
        #endif
        XCUIDevice.shared.orientation = .portrait
        app = XCUIApplication()
        app.launchArguments = ["--web-sources-acceptance", "-showToolInvocations", "NO"]
        app.launch()

        XCTAssertTrue(app.buttons["sources-fixture-selector"].waitForExistence(timeout: 10))
    }

    override func tearDownWithError() throws {
        #if compiler(>=6.4)
        if #available(iOS 27.0, *), ProcessInfo.processInfo.environment["GAIA_WEB_EXTENDED_UI"] == "1" {
            try XCUIDevice.shared.voiceOverService.disable()
        }
        #endif
        XCUIDevice.shared.orientation = .portrait
        app.terminate()
    }

    func testReplyMenuSharesMessage() throws {
        try XCTSkipUnless(UIDevice.current.userInterfaceIdiom == .phone)
        app.buttons["chat.message.more"].tap()
        let share = app.buttons["Share message"]
        XCTAssertTrue(share.waitForExistence(timeout: 5))
        XCTAssertFalse(app.buttons["Draft text message"].exists)
        share.tap()
        let sheet = app.otherElements["ActivityListView"]
        XCTAssertTrue(sheet.waitForExistence(timeout: 15))
        // The system share extension loads its preview separately on a cold simulator.
        let preview = sheet.descendants(matching: .any).matching(NSPredicate(format: "label CONTAINS %@", "remains unchanged.")).firstMatch
        XCTAssertTrue(preview.waitForExistence(timeout: 15))
    }

    private func openSources() {
        app.buttons["chat.message.more"].tap()
        app.buttons["View sources"].tap()

        XCTAssertTrue(app.navigationBars["Sources"].waitForExistence(timeout: 5))
    }

    private func choose(_ scenario: String) {
        let selector = app.buttons["sources-fixture-selector"]
        selector.tap()
        let option = app.buttons["sources-fixture-option-\(scenario)"]
        XCTAssertTrue(option.waitForExistence(timeout: 5))
        option.tap()
        XCTAssertTrue(option.waitForNonExistence(timeout: 5))
        XCTAssertEqual(selector.label, "Fixture: \(scenario)")
    }

    private func capture(_ name: String) {
        let attachment = XCTAttachment(screenshot: XCUIScreen.main.screenshot())
        attachment.name = name
        attachment.lifetime = .keepAlways
        add(attachment)
    }

    private var sourceLinks: [XCUIElement] {
        // SwiftUI can expose a Link as Button, Link or Other across accessibility layouts.
        app.descendants(matching: .any).matching(identifier: "saved-source-link").allElementsBoundByIndex
    }

    func testActualSheetFiltersOrdersGroupsCapturesAndReopens() {
        openSources()
        let links = sourceLinks
        if links.count != 2 { print(app.debugDescription) }

        XCTAssertEqual(links.count, 2)
        XCTAssertTrue(links[0].label.contains("[Literal title](javascript:bad) <b>saved evidence</b>"))
        XCTAssertTrue(links[0].label.contains("Opened"))
        XCTAssertTrue(links[1].label.contains("Other retrieved source"))
        XCTAssertFalse(links.contains { $0.label.contains("Distinct capture of same URL") })
        XCTAssertFalse(app.staticTexts.matching(NSPredicate(format: "label CONTAINS 'UNSAFE'")).firstMatch.exists)
        capture("sources-cited-first-safe-links-literal-title")
        app.buttons["Close"].tap()

        XCTAssertTrue(app.buttons["chat.message.more"].waitForExistence(timeout: 5))
        openSources()
        app.buttons["Close"].tap()
        XCTAssertTrue(app.buttons["chat.message.copy"].exists)
        app.buttons["chat.message.audio"].tap()

        XCTAssertTrue(app.staticTexts["Read Aloud requests: 1"].exists)
    }

    func testSourceButtonAndAnswerContextMenu() {
        XCTAssertEqual(app.buttons["chat.message.sources"].value as? String, "2")
        app.buttons["chat.message.sources"].tap()
        XCTAssertEqual(sourceLinks.count, 2)
        app.buttons["Close"].tap()
        app.staticTexts.matching(NSPredicate(format: "label CONTAINS %@", "Markdown answer")).firstMatch.press(forDuration: 1)
        app.buttons["View sources"].tap()
        XCTAssertEqual(sourceLinks.count, 2)
        app.buttons["Close"].tap()
        XCTAssertTrue(app.navigationBars["Sources"].waitForNonExistence(timeout: 5))

        let copy = app.buttons["chat.message.copy"]
        XCTAssertTrue(copy.wait(for: \.isHittable, toEqual: true, timeout: 5))
        copy.tap()
        XCTAssertTrue(copy.wait(for: \.label, toEqual: "Copied", timeout: 5))
    }

    func testSourceOnlyAndAbsentMetadataMenus() {
        choose("Source only")
        XCTAssertTrue(app.buttons["chat.message.sources"].isHittable)
        openSources()

        XCTAssertEqual(sourceLinks.count, 2)
        capture("source-only-tools-hidden")
        app.buttons["Close"].tap()
        for scenario in ["Legacy", "Unsafe only", "Explicit clear"] {
            choose(scenario)
            XCTAssertFalse(app.buttons["chat.message.sources"].exists)

            app.buttons["chat.message.more"].tap()
            XCTAssertFalse(app.buttons["View sources"].exists, scenario)
            app.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.9)).tap()
        }
        choose("Saved answer")
        openSources()
    }

    func testUntitledPagesOnSameSite() {
        choose("Untitled pages")
        app.buttons["chat.message.sources"].tap()
        XCTAssertEqual(sourceLinks.map(\.label), [
            "example.com, Search result",
            "example.com, /guide/start, Search result"
        ])
        sourceLinks[1].press(forDuration: 1)
        app.buttons["Copy link"].tap()
        XCTAssertTrue(app.buttons["Close"].isHittable)
    }

    func testVoiceTaskResultAndEmptySheet() {
        choose("Voice task result")
        XCTAssertFalse(app.buttons["chat.message.sources"].exists)
        app.buttons["chat.voice.taskResult"].tap()
        XCTAssertTrue(app.buttons["chat.message.sources"].isHittable)
        XCTAssertFalse(app.buttons["chat.message.audio"].exists)
        app.buttons["chat.message.sources"].tap()
        XCTAssertEqual(sourceLinks.count, 2)
        capture("sources-from-expanded-voice-task-result")
        app.buttons["Close"].tap()
        XCTAssertTrue(app.buttons["chat.message.sources"].isHittable)
        choose("Empty sheet")
        app.buttons["View empty Sources"].tap()
        XCTAssertTrue(app.staticTexts["No sources available"].waitForExistence(timeout: 5))
        XCTAssertTrue(sourceLinks.isEmpty)
        capture("sources-empty-sheet")
        app.buttons["Close"].tap()
    }

    func testRecordedIconAndGlobeFallbacksInActualSheet() {
        choose("Icons")
        let expected = [
            "Recorded site icon, example.com, Opened",
            "Missing icon uses globe, example.com, Search result",
            "Invalid icon uses globe, example.com, Search result",
            "Failed icon uses globe, example.com, Search result"
        ]
        openSources()
        XCTAssertEqual(iconSourceLabels(), expected)
        capture("sources-recorded-icon-missing-invalid-failed-globes")
        app.buttons["Close"].tap()
        openSources()
        XCTAssertEqual(iconSourceLabels(), expected)
    }

    private func iconSourceLabels() -> [String] {
        // On short displays the medium sheet's List creates the last row only after expansion.
        let bar = app.navigationBars["Sources"]
        if sourceLinks.count < 4, bar.frame.midY > app.frame.midY {
            let start = bar.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5))
            let end = app.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.12))
            start.press(forDuration: 0.15, thenDragTo: end)
        }
        return sourceLinks.map(\.label)
    }

    func testGestureDismissAndSafeExternalLink() throws {
        try XCTSkipUnless(ProcessInfo.processInfo.environment["GAIA_WEB_EXTENDED_UI"] == "1")
        openSources()
        let start = app.navigationBars["Sources"].coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.1))
        start.press(forDuration: 0.15, thenDragTo: app.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.96)))
        XCTAssertTrue(app.buttons["Close"].waitForNonExistence(timeout: 5))
        XCTAssertTrue(app.buttons["chat.message.more"].waitForExistence(timeout: 5))
        openSources()
        let link = try XCTUnwrap(sourceLinks.first)
        XCTAssertTrue(link.label.contains("example.com"))
        link.tap()
        let safari = XCUIApplication(bundleIdentifier: "com.apple.mobilesafari")
        XCTAssertTrue(safari.wait(for: .runningForeground, timeout: 10))
        let domain = safari.descendants(matching: .any).matching(NSPredicate(format: "value CONTAINS[c] %@ OR label CONTAINS[c] %@", "example.com", "example.com")).firstMatch
        XCTAssertTrue(domain.waitForExistence(timeout: 10))
        app.activate()
        XCTAssertTrue(app.buttons["Close"].waitForExistence(timeout: 5))
        app.buttons["Close"].tap()
    }

    func testVoiceOverNamesSourceLinks() throws {
        try XCTSkipUnless(ProcessInfo.processInfo.environment["GAIA_WEB_EXTENDED_UI"] == "1")
        #if compiler(>=6.4)
        guard #available(iOS 27.0, *) else { throw XCTSkip("Requires VoiceOver automation on iOS 27") }
        choose("Icons")
        let service = XCUIDevice.shared.voiceOverService
        try service.enable()
        defer { try? service.disable() }
        let shortcut = app.buttons["chat.message.sources"]
        let close = app.buttons["Close"]
        shortcut.tap()
        if !close.waitForExistence(timeout: 2) {
            shortcut.doubleTap()
        }
        XCTAssertTrue(close.waitForExistence(timeout: 5))
        var spoken: [String] = []
        if let initial = try? service.currentSpeech().utterance { spoken.append(initial) }
        for _ in 0..<9 {
            if let utterance = try? service.moveForward().utterance { spoken.append(utterance) }
            if spoken.last?.contains("Missing icon uses globe") == true { break }
        }
        let report = XCTAttachment(string: spoken.joined(separator: "\n"))
        report.name = "Sources VoiceOver traversal"
        report.lifetime = .keepAlways
        add(report)
        let first = try XCTUnwrap(spoken.firstIndex { $0.contains("Recorded site icon, example.com, Opened") })
        let second = try XCTUnwrap(spoken.firstIndex { $0.contains("Missing icon uses globe, example.com, Search result") })
        XCTAssertLessThan(first, second)
        XCTAssertFalse(spoken.contains { $0.lowercased().hasPrefix("globe") })
        close.tap()
        if !close.waitForNonExistence(timeout: 2) {
            close.doubleTap()
        }
        XCTAssertTrue(close.waitForNonExistence(timeout: 5))
        let focusReturned = NSPredicate { _, _ in
            (try? service.currentSpeech().utterance.contains("Sources")) == true
        }
        XCTAssertEqual(XCTWaiter.wait(for: [expectation(for: focusReturned, evaluatedWith: nil)], timeout: 5), .completed,
                       "Focus returned to: \((try? service.currentSpeech().utterance) ?? "No speech")")
        #else
        throw XCTSkip("Requires VoiceOver automation")
        #endif
    }

    func testLandscapeLargeDynamicTypeAndDarkSheet() {
        app.terminate()
        app.launchArguments += ["-UIPreferredContentSizeCategoryName", "UICTContentSizeCategoryAccessibilityXXXL", "--sources-dark"]
        app.launch()

        XCTAssertTrue(app.buttons["chat.message.more"].waitForExistence(timeout: 10))
        let sources = app.buttons["chat.message.sources"]
        // Accessibility text can push the entire action row below the fold.
        if !sources.isHittable { app.swipeUp() }
        XCTAssertTrue(sources.isHittable)
        XCTAssertGreaterThanOrEqual(sources.frame.minY, app.buttons["chat.message.more"].frame.maxY - 1)
        sources.tap()
        capture("sources-largest-dynamic-type-dark-portrait")
        XCUIDevice.shared.orientation = .landscapeLeft

        XCTAssertTrue(app.buttons["Close"].waitForExistence(timeout: 5))
        let landscape = NSPredicate { _, _ in self.app.frame.width > self.app.frame.height }
        XCTAssertEqual(XCTWaiter.wait(for: [expectation(for: landscape, evaluatedWith: nil)], timeout: 5), .completed)
        XCTAssertTrue(app.buttons["Close"].isHittable)
        capture("sources-largest-dynamic-type-dark-landscape")
        app.buttons["Close"].tap()

        XCTAssertTrue(app.buttons["chat.message.more"].waitForExistence(timeout: 5))
    }
}

/// Presentation review of the signed-in app. Provider workflows require an additional
/// explicit opt-in and create test conversations on the selected candidate account.
final class GaiaPresentationReviewTests: XCTestCase {
    private var app: XCUIApplication!

    override func setUpWithError() throws {
        try XCTSkipUnless(ProcessInfo.processInfo.environment["GAIA_UI_REVIEW"] == "1", "Manual signed-in presentation review")
        continueAfterFailure = false
        // Adaptive-layout checks rotate after navigating; compact landscape can hide root tabs.
        let startsInLandscape = ProcessInfo.processInfo.environment["GAIA_UI_LANDSCAPE"] == "1" && !name.contains("testSubagentAdaptiveLayout") && !name.contains("testStandaloneSubagentSetupLayout")
        XCUIDevice.shared.orientation = startsInLandscape ? .landscapeLeft : .portrait
        app = XCUIApplication()
        if ProcessInfo.processInfo.environment["GAIA_LOCAL_MCP_UI"] == "1" {
            // The local fixture implements the streaming provider protocol.
            app.launchArguments += ["-providerStreamingEnabled", "YES"]
        }
        if ProcessInfo.processInfo.environment["GAIA_UI_LARGE_TEXT"] == "1" {
            app.launchArguments += ["-UIPreferredContentSizeCategoryName", "UICTContentSizeCategoryAccessibilityXXXL"]
        }
        if ProcessInfo.processInfo.environment["GAIA_SHOW_SUBAGENT_EXAMPLE"] != "1" {
            app.launch()
        }
        let system = XCUIApplication(bundleIdentifier: "com.apple.springboard")
        if system.alerts.buttons["Not Now"].waitForExistence(timeout: 2) {
            system.alerts.buttons["Not Now"].tap()
        }
        XCTAssertTrue(waitForRootNavigation(), "Signed-in root navigation did not appear")
    }

    override func tearDown() {
        if ProcessInfo.processInfo.environment["GAIA_UI_LANDSCAPE"] == "1" {
            XCUIDevice.shared.orientation = .portrait
        }
        super.tearDown()
    }

    private func snapshot(_ name: String) {
        Thread.sleep(forTimeInterval: 0.8)
        let shot = XCTAttachment(screenshot: XCUIScreen.main.screenshot())
        shot.name = name
        shot.lifetime = .keepAlways
        add(shot)
        let tree = XCTAttachment(string: app.debugDescription)
        tree.name = name + "-hierarchy"
        tree.lifetime = .keepAlways
        add(tree)
    }

    private var rootNavigationIsHittable: Bool {
        let more = NSPredicate(format: "label == %@", "More")
        return (app.buttons.matching(more).allElementsBoundByIndex + app.cells.matching(more).allElementsBoundByIndex + app.descendants(matching: .any).matching(identifier: "navigation.more").allElementsBoundByIndex)
            .contains { $0.isHittable }
    }

    private func waitForRootNavigation() -> Bool {
        let ready = NSPredicate { [self] _, _ in
            app.buttons["More"].exists || app.descendants(matching: .any)["navigation.more"].exists || app.cells.matching(NSPredicate(format: "label == %@", "More")).firstMatch.exists
        }
        return XCTWaiter.wait(for: [XCTNSPredicateExpectation(predicate: ready, object: nil)], timeout: 20) == .completed
    }

    private func tap(_ title: String) {
        let sidebarItem = app.descendants(matching: .any).matching(identifier: "navigation.\(title.lowercased())").firstMatch
        if sidebarItem.exists && sidebarItem.isHittable {
            sidebarItem.tap()
            return
        }
        if ["Home", "Chats", "Voice", "Create", "More"].contains(title),
           let tab = app.cells.matching(NSPredicate(format: "label == %@", title)).allElementsBoundByIndex.first(where: { $0.isHittable }) {
            tab.tap()
            return
        }

        let candidates = app.buttons.matching(NSPredicate(format: "identifier == %@ OR label == %@ OR label BEGINSWITH %@", title, title, title))
        let exact = app.buttons.matching(NSPredicate(format: "identifier == %@ OR label == %@", title, title))
        for _ in 0..<10 {
            if let target = exact.allElementsBoundByIndex.first(where: { $0.isHittable }) {
                target.tap()
                return
            }
            if let target = candidates.allElementsBoundByIndex.first(where: { $0.isHittable }) {
                target.tap()
                return
            }
            app.swipeUp()
        }
        snapshot("Missing-button-" + title)
        XCTFail("No reachable button: \(title)")
    }

    private func expandedWorkflowCanvas() throws -> XCUIElement {
        let canvases = app.scrollViews.matching(identifier: "workflow-canvas")
        return try XCTUnwrap(canvases.allElementsBoundByIndex.filter(\.isHittable).max { $0.frame.height < $1.frame.height })
    }

    private func searchWorkflows(_ text: String) {
        let field = app.searchFields.firstMatch
        if !field.exists, app.buttons["Search"].exists { app.buttons["Search"].tap() }
        XCTAssertTrue(field.waitForExistence(timeout: 8))
        field.tap()
        field.typeText(text + "\n")
    }

    private func tapWorkflow(_ title: String) {
        if title == "More" || title == "Workflows" { tap(title); return }
        let query = app.buttons.matching(NSPredicate(format: "identifier == %@ OR label == %@ OR label BEGINSWITH %@", title, title, title))
        func visible() -> XCUIElement? {
            query.allElementsBoundByIndex.first { $0.isHittable }
        }
        if let target = visible() { target.tap(); return }
        if query.firstMatch.waitForExistence(timeout: 2), let target = visible() { target.tap(); return }
        // Search both directions. The inspector can close with the editor scrolled past Save.
        for direction in [true, false] {
            for _ in 0..<5 {
                let list = app.collectionViews.allElementsBoundByIndex.last(where: { $0.isHittable }) ?? app!
                let top = list.coordinate(withNormalizedOffset: CGVector(dx: 0.96, dy: 0.23))
                let bottom = list.coordinate(withNormalizedOffset: CGVector(dx: 0.96, dy: 0.78))
                (direction ? top : bottom).press(forDuration: 0.05, thenDragTo: direction ? bottom : top)
                if let target = visible() { target.tap(); return }
            }
        }
        snapshot("Missing-workflow-control-" + title)
        XCTFail("No reachable workflow control: " + title)
    }

    func testFirstInsightsSetupAsksForAccessBeforeSaving() throws {
        try XCTSkipUnless(ProcessInfo.processInfo.environment["GAIA_INSIGHTS_SETUP_UI"] == "1",
                          "Requires a disposable owner with Insights off and no source grants")
        tap("More")
        tap("navigation.insights")
        let setup = app.buttons["insights.controls"].firstMatch
        XCTAssertTrue(setup.waitForExistence(timeout: 12))
        snapshot("Insights-welcome")
        for _ in 0..<5 where !setup.isHittable { app.swipeUp() }
        setup.tap()
        let enabled = app.switches["insights.enabled"].firstMatch
        let save = app.buttons["insights.save"].firstMatch
        XCTAssertTrue(enabled.waitForExistence(timeout: 12))
        XCTAssertFalse(save.isEnabled)
        let control = CGVector(dx: 0.91, dy: 0.5)
        enabled.coordinate(withNormalizedOffset: control).tap()
        let memory = app.switches.matching(NSPredicate(format: "label BEGINSWITH 'Saved memory'")).firstMatch
        for _ in 0..<6 where !memory.isHittable { app.swipeUp(velocity: .slow) }
        XCTAssertTrue(memory.isHittable)
        XCTAssertEqual(memory.value as? String, "0")
        snapshot("Insights-source-consent")
        memory.coordinate(withNormalizedOffset: control).tap()
        XCTAssertEqual(memory.value as? String, "1")
        XCTAssertTrue(save.isEnabled)
        // Leave all changes in the draft so this test never grants access.
    }

    func testPrivateInsightsInSignedInApp() throws {
        try XCTSkipUnless(ProcessInfo.processInfo.environment["GAIA_INSIGHTS_UI"] == "1",
                          "Requires a disposable owner with an enabled personal inbox and a current card")
        tap("More")
        tap("navigation.insights")
        let card = app.buttons["insights.card"].firstMatch
        XCTAssertTrue(card.waitForExistence(timeout: 15))
        for _ in 0..<4 where !card.isHittable { app.swipeUp() }
        snapshot("Insights-inbox")
        card.tap()
        let detail = app.staticTexts["insights.detail.title"].firstMatch
        XCTAssertTrue(detail.waitForExistence(timeout: 15))
        XCTAssertFalse(detail.label.isEmpty)
        let evidence = app.staticTexts.matching(NSPredicate(format: "label ==[c] 'Evidence'")).firstMatch
        for _ in 0..<5 where !evidence.isHittable { app.swipeUp() }
        XCTAssertTrue(evidence.exists)
        snapshot("Insights-detail")
        let draft = app.buttons["Prepare a draft…"].firstMatch
        if draft.exists {
            for _ in 0..<3 where !draft.isHittable { app.swipeUp() }
            draft.tap()
            XCTAssertTrue(app.buttons["Confirm action"].waitForExistence(timeout: 12))
            app.buttons["Cancel"].tap()
            XCTAssertTrue(app.buttons["Confirm action"].waitForNonExistence(timeout: 4))
        }
        let options = app.buttons["insights.options"]
        if !options.isHittable {
            // iPad's first toolbar item can be Show/Hide Sidebar instead of Back.
            let back = app.navigationBars["Insight"].buttons["BackButton"]
            XCTAssertTrue(back.waitForExistence(timeout: 4))
            back.tap()
        }
        XCTAssertTrue(options.waitForExistence(timeout: 5))
        options.tap()
        app.buttons["Proactive Intelligence"].firstMatch.tap()
        XCTAssertTrue(app.switches["insights.enabled"].firstMatch.waitForExistence(timeout: 12))
        snapshot("Insights-settings")
    }

    func testDiscussInsightRequiresReviewAndCancelsWithoutSending() throws {
        try XCTSkipUnless(ProcessInfo.processInfo.environment["GAIA_INSIGHTS_UI"] == "1",
                          "Requires an active personal insight on the disposable owner")
        tap("More")
        tap("navigation.insights")
        let card = app.buttons["insights.card"].firstMatch
        for _ in 0..<5 where !card.waitForExistence(timeout: 2) || !card.isHittable { app.swipeUp() }
        card.tap()
        let discuss = app.buttons["insights.discuss"].firstMatch
        XCTAssertTrue(discuss.waitForExistence(timeout: 10))
        for _ in 0..<4 where !discuss.isHittable { app.swipeUp() }
        snapshot("Insights-discuss-action")
        discuss.tap()
        let editor = app.textViews["insights.discussion.message"].firstMatch
        let consent = app.switches["insights.discussion.consent"].firstMatch
        let send = app.buttons["insights.discussion.send"].firstMatch
        XCTAssertTrue(editor.waitForExistence(timeout: 12))
        let original = try XCTUnwrap(editor.value as? String)
        XCTAssertTrue(original.contains("What should I check next?"))
        XCTAssertTrue(original.contains("observatory briefing"))
        XCTAssertFalse(original.contains("Saved memory"))
        XCTAssertTrue(send.waitForExistence(timeout: 4))
        XCTAssertFalse(send.isEnabled)
        snapshot("Insights-review-discussion")
        for _ in 0..<5 where !consent.isHittable { app.swipeUp() }
        consent.coordinate(withNormalizedOffset: CGVector(dx: 0.91, dy: 0.5)).tap()
        XCTAssertTrue(send.isEnabled)
        for _ in 0..<4 where !editor.isHittable { app.swipeDown() }
        editor.tap()
        editor.typeText(" Please explain.")
        XCTAssertNotEqual(editor.value as? String, original)
        app.buttons["Cancel"].firstMatch.tap()
        XCTAssertTrue(editor.waitForNonExistence(timeout: 5))
        XCTAssertTrue(discuss.exists)
    }

    func testWorkingHoursEditor() throws {
        try XCTSkipUnless(ProcessInfo.processInfo.environment["GAIA_INSIGHTS_HORIZON_UI"] == "1",
                          "Requires a disposable account with default working hours")
        tap("More")
        tap("navigation.insights")
        let continuity = app.buttons["insights.continuity"].firstMatch
        XCTAssertTrue(continuity.waitForExistence(timeout: 15))
        continuity.tap()
        let hours = app.buttons["insights.hours"].firstMatch
        for _ in 0..<8 where !hours.isHittable { app.swipeUp(velocity: .slow) }
        XCTAssertTrue(hours.waitForExistence(timeout: 8))
        hours.tap()
        let save = app.buttons["insights.hours.save"].firstMatch
        XCTAssertTrue(save.waitForExistence(timeout: 8))
        XCTAssertFalse(save.isEnabled)
        snapshot("Insights-horizon-hours")
        let verifyZone = ProcessInfo.processInfo.environment["GAIA_INSIGHTS_ZONE_SAVE"] == "1"
        if verifyZone {
            app.buttons["insights.zone.choose"].firstMatch.tap()
            let device = app.buttons["insights.zone.device"].firstMatch
            XCTAssertTrue(device.waitForExistence(timeout: 6))
            device.tap()
            XCTAssertTrue(save.waitForExistence(timeout: 6))
        }
        let toggle = app.switches["insights.hours.day.1"].firstMatch
        toggle.coordinate(withNormalizedOffset: CGVector(dx: 0.91, dy: 0.5)).tap()
        XCTAssertTrue(save.isEnabled)
        snapshot("Insights-horizon-hours-draft")
        app.buttons["Cancel"].firstMatch.tap()
        hours.tap()
        XCTAssertTrue(save.waitForExistence(timeout: 8))
        XCTAssertFalse(save.isEnabled)
        guard ProcessInfo.processInfo.environment["GAIA_INSIGHTS_HOURS_SAVE"] == "1" else { return }
        for count in [4, 5] {
            let identifier = count == 4 ? "Asia/Tokyo" : "UTC"
            if verifyZone {
                selectInsightsZone(identifier, capture: count == 4)
            }
            toggle.coordinate(withNormalizedOffset: CGVector(dx: 0.91, dy: 0.5)).tap()
            XCTAssertTrue(save.isEnabled)
            save.tap()
            let changed = app.buttons.matching(identifier: "insights.hours")
                .matching(NSPredicate(format: "label CONTAINS %@", "\(count) days")).firstMatch
            XCTAssertTrue(changed.waitForExistence(timeout: 10))
            if verifyZone { XCTAssertTrue(changed.label.contains(identifier)) }
            if count == 4 {
                changed.tap()
                XCTAssertTrue(save.waitForExistence(timeout: 8))
                XCTAssertFalse(save.isEnabled)
            }
        }
    }

    private func selectInsightsZone(_ identifier: String, capture: Bool) {
        app.buttons["insights.zone.choose"].firstMatch.tap()
        let search = app.searchFields.firstMatch
        XCTAssertTrue(search.waitForExistence(timeout: 6))
        search.tap()
        search.typeText(identifier == "Asia/Tokyo" ? "Tokyo" : identifier)
        let zone = app.buttons["insights.zone.\(identifier)"].firstMatch
        XCTAssertTrue(zone.waitForExistence(timeout: 6))
        if capture { snapshot("Insights-horizon-zone-search") }
        zone.tap()
        XCTAssertTrue(app.buttons["insights.hours.save"].firstMatch.waitForExistence(timeout: 6))
        if capture { snapshot("Insights-horizon-zone-draft") }
    }

    func testInsightsSettingsTimeZone() throws {
        try XCTSkipUnless(ProcessInfo.processInfo.environment["GAIA_INSIGHTS_ZONE_SAVE"] == "1",
                          "Requires an enabled disposable Insights account")
        tap("More")
        tap("navigation.insights")
        let controls = app.buttons["insights.controls"].firstMatch
        XCTAssertTrue(controls.waitForExistence(timeout: 15))
        controls.tap()
        let zone = app.buttons["insights.zone.choose"].firstMatch
        for _ in 0..<13 where !zone.isHittable { app.swipeUp(velocity: .slow) }
        XCTAssertTrue(zone.isHittable)
        if zone.frame.midY > app.frame.height * 0.60 {
            let from = app.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.80))
            let to = app.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.40))
            from.press(forDuration: 0.15, thenDragTo: to)
        }
        snapshot("Insights-horizon-zone-settings")
        zone.tap()
        let search = app.searchFields.firstMatch
        XCTAssertTrue(search.waitForExistence(timeout: 8))
        search.tap()
        search.typeText("-04:00")
        XCTAssertFalse(app.buttons["insights.zone.-04:00"].exists)
        XCTAssertFalse(app.buttons["insights.zone.GMT-04:00"].exists)
    }

    func testInsightOutlookAndFeedback() throws {
        try XCTSkipUnless(ProcessInfo.processInfo.environment["GAIA_INSIGHTS_HORIZON_UI"] == "1",
                          "Requires an isolated Personal goal with a forecast, linked evidence, opt-in voice and outcome learning")
        tap("More")
        tap("navigation.insights")
        let continuity = app.buttons["insights.continuity"].firstMatch
        XCTAssertTrue(continuity.waitForExistence(timeout: 15))
        continuity.tap()
        let row = app.descendants(matching: .any).matching(identifier: "insights.situation").firstMatch
        XCTAssertTrue(row.waitForExistence(timeout: 15))
        snapshot("Insights-horizon")
        row.tap()
        let schedule = app.descendants(matching: .any).matching(identifier: "insights.outlook.schedule").firstMatch
        XCTAssertTrue(schedule.waitForExistence(timeout: 15))
        schedule.tap()
        snapshot("Insights-horizon-plan")
        let link = app.buttons["insights.outlook.evidence"].firstMatch
        for _ in 0..<6 where !link.isHittable { app.swipeUp(velocity: .slow) }
        XCTAssertTrue(link.isHittable)
        snapshot("Insights-horizon-evidence")
        link.tap()
        XCTAssertTrue(app.staticTexts["insights.detail.title"].firstMatch.waitForExistence(timeout: 12))
        app.navigationBars["Insight"].buttons.firstMatch.tap()
        let back = app.navigationBars["Situation"].buttons.firstMatch
        XCTAssertTrue(back.waitForExistence(timeout: 8))
        back.tap()
        let add = app.buttons["insights.goal.add"].firstMatch
        XCTAssertTrue(add.waitForExistence(timeout: 8))
        if !add.isHittable { app.swipeUp(velocity: .slow) }
        add.tap()
        let target = app.switches["insights.goal.target"].firstMatch
        XCTAssertTrue(target.waitForExistence(timeout: 8))
        target.coordinate(withNormalizedOffset: CGVector(dx: 0.91, dy: 0.5)).tap()
        XCTAssertTrue(app.descendants(matching: .any).matching(identifier: "insights.goal.finishBy").firstMatch.waitForExistence(timeout: 6))
        snapshot("Insights-horizon-target-zone")
        let input = app.textFields["insights.goal.minutes"].firstMatch
        XCTAssertTrue(input.waitForExistence(timeout: 6))
        input.tap()
        input.typeText("960")
        app.buttons["Done"].firstMatch.tap()
        XCTAssertFalse(app.buttons["insights.goal.save"].firstMatch.isEnabled)
        snapshot("Insights-horizon-effort")
        app.buttons["Cancel"].firstMatch.tap()
        let spoken = app.switches["insights.learning.spoken"].firstMatch
        for _ in 0..<8 where !spoken.isHittable { app.swipeUp(velocity: .slow) }
        XCTAssertTrue(spoken.isHittable)
        snapshot("Insights-horizon-voice")
        let ratings = app.descendants(matching: .any).matching(identifier: "insights.evaluation").firstMatch
        for _ in 0..<6 where !ratings.isHittable { app.swipeUp(velocity: .slow) }
        XCTAssertTrue(ratings.isHittable)
        ratings.tap()
        app.swipeUp(velocity: .slow)
        XCTAssertTrue(app.staticTexts["Rated updates"].firstMatch.exists)
        snapshot("Insights-horizon-feedback")
    }

    func testSituationEvidenceReview() throws {
        try XCTSkipUnless(ProcessInfo.processInfo.environment["GAIA_INSIGHTS_SITUATIONS_UI"] == "1",
                          "Requires a disposable Personal goal with one suggested link and history")
        tap("More")
        tap("navigation.insights")
        let continuity = app.buttons["insights.continuity"].firstMatch
        XCTAssertTrue(continuity.waitForExistence(timeout: 15))
        continuity.tap()
        let situations = app.descendants(matching: .any).matching(identifier: "insights.situation")
        let row = situations.firstMatch
        XCTAssertTrue(row.waitForExistence(timeout: 12))
        snapshot("Insights-situations")
        row.tap()
        let link = app.buttons["insights.situation.evidence"].firstMatch
        XCTAssertTrue(link.waitForExistence(timeout: 8))
        XCUIDevice.shared.press(.home)
        XCTAssertTrue(app.wait(for: .runningBackground, timeout: 5) || app.state == .runningBackgroundSuspended)
        app.activate()
        XCTAssertTrue(link.waitForExistence(timeout: 15), "Returning to a situation should reverify access and reload the evidence.")
        let confirm = app.buttons["insights.situation.confirm"].firstMatch
        XCTAssertTrue(confirm.exists)
        snapshot("Insights-possible-link")
        let exclude = app.buttons["insights.situation.exclude"].firstMatch
        for _ in 0..<3 where !exclude.isHittable { app.swipeUp(velocity: .slow) }
        exclude.tap()
        let dialog = app.alerts["Exclude this update?"]
        XCTAssertTrue(dialog.waitForExistence(timeout: 4))
        dialog.buttons["Cancel"].tap()
        XCTAssertTrue(dialog.waitForNonExistence(timeout: 4))
        XCTAssertTrue(confirm.exists)
        let history = app.descendants(matching: .any).matching(identifier: "insights.situation.history").firstMatch
        for _ in 0..<4 where !history.isHittable { app.swipeUp(velocity: .slow) }
        history.tap()
        snapshot("Insights-situation-history")
        for _ in 0..<4 where !link.isHittable { app.swipeDown(velocity: .slow) }
        link.tap()
        XCTAssertTrue(app.staticTexts["insights.detail.title"].firstMatch.waitForExistence(timeout: 12))
        snapshot("Insights-linked-evidence")
    }

    func testGoalDraftRequiresExplicitRegistryConsent() throws {
        try XCTSkipUnless(ProcessInfo.processInfo.environment["GAIA_INSIGHTS_CONTINUITY_UI"] == "1",
                          "Requires a disposable owner with Goals, situations & learning and an empty personal inbox")
        tap("More")
        tap("navigation.insights")
        let continuity = app.buttons["insights.continuity"].firstMatch
        XCTAssertTrue(continuity.waitForExistence(timeout: 15))
        tap("insights.continuity")
        let add = app.buttons["insights.goal.add"].firstMatch
        XCTAssertTrue(add.waitForExistence(timeout: 12))
        snapshot("Insights-goals-learning")
        tap("insights.goal.add")
        let save = app.buttons["insights.goal.save"].firstMatch
        XCTAssertTrue(save.waitForExistence(timeout: 5))
        XCTAssertFalse(save.isEnabled)
        let title = app.descendants(matching: .any).matching(identifier: "insights.goal.title").firstMatch
        title.tap()
        title.typeText("Track a release")
        let step = app.descendants(matching: .any).matching(identifier: "insights.goal.step").firstMatch
        step.tap()
        step.typeText("npm example@1.")
        XCTAssertFalse(save.isEnabled)
        step.typeText("2.3")
        XCTAssertTrue(save.isEnabled)
        save.tap()
        let warning = app.alerts["Check the public npm registry?"].firstMatch
        XCTAssertTrue(warning.waitForExistence(timeout: 5))
        snapshot("Insights-npm-consent")
        warning.buttons["Cancel"].tap()
        XCTAssertTrue(warning.waitForNonExistence(timeout: 5))
        app.buttons["Cancel"].firstMatch.tap()
        XCTAssertTrue(save.waitForNonExistence(timeout: 5))
        XCTAssertTrue(add.waitForExistence(timeout: 5))
    }

    func testInsightReliabilityPreferencesRequireSave() throws {
        try XCTSkipUnless(ProcessInfo.processInfo.environment["GAIA_INSIGHTS_RELIABILITY"] == "1",
                          "Requires a disposable owner with reliability available and automatic reminders off")
        tap("More")
        tap("navigation.insights")
        let settings = app.buttons["insights.controls"].firstMatch
        XCTAssertTrue(settings.waitForExistence(timeout: 12))
        settings.tap()
        let save = app.buttons["insights.save"].firstMatch
        XCTAssertTrue(save.waitForExistence(timeout: 12))
        let timing = app.descendants(matching: .any).matching(identifier: "insights.interruptions").firstMatch
        for _ in 0..<10 where !timing.isHittable { app.swipeUp() }
        XCTAssertTrue(timing.isHittable)
        timing.tap()
        let quiet = app.switches["insights.critical.quiet"].firstMatch
        for _ in 0..<3 where !quiet.isHittable { app.swipeUp() }
        XCTAssertTrue(quiet.isHittable)
        let control = CGVector(dx: 0.91, dy: 0.5)
        quiet.coordinate(withNormalizedOffset: control).tap()
        XCTAssertTrue(save.isEnabled)
        snapshot("Insights-critical-alerts")
        quiet.coordinate(withNormalizedOffset: control).tap()
        XCTAssertFalse(save.isEnabled)
        let reminders = app.descendants(matching: .any).matching(identifier: "insights.personal.commitments").firstMatch
        for _ in 0..<4 where !reminders.isHittable { app.swipeUp() }
        XCTAssertTrue(reminders.isHittable)
        reminders.tap()
        let automatic = app.switches["insights.auto.reminders"].firstMatch
        for _ in 0..<3 where !automatic.isHittable { app.swipeUp() }
        XCTAssertTrue(automatic.isHittable)
        automatic.coordinate(withNormalizedOffset: control).tap()
        let consent = app.alerts["Allow automatic reminders?"].firstMatch
        XCTAssertTrue(consent.waitForExistence(timeout: 5))
        snapshot("Insights-automatic-reminder-consent")
        consent.buttons["Cancel"].tap()
        XCTAssertFalse(save.isEnabled)
    }

    func testInsightAlertPreferencesAreDrafts() throws {
        try XCTSkipUnless(ProcessInfo.processInfo.environment["GAIA_INSIGHTS_ALERTS"] == "1",
                          "Requires a disposable owner with preview mode and availability off")
        tap("More")
        tap("navigation.insights")
        let controls = app.buttons["insights.controls"].firstMatch
        XCTAssertTrue(controls.waitForExistence(timeout: 12))
        controls.tap()
        let save = app.buttons["insights.save"].firstMatch
        let shadow = app.switches["insights.shadow"].firstMatch
        XCTAssertTrue(shadow.waitForExistence(timeout: 12))
        XCTAssertFalse(save.isEnabled)
        snapshot("Insights-preview-and-pause")
        let control = CGVector(dx: 0.91, dy: 0.5)
        shadow.coordinate(withNormalizedOffset: control).tap()
        XCTAssertTrue(save.isEnabled)
        shadow.coordinate(withNormalizedOffset: control).tap()
        XCTAssertFalse(save.isEnabled)
        let wait = app.switches["insights.availability"].firstMatch
        for _ in 0..<5 where !wait.isHittable { app.swipeUp() }
        XCTAssertTrue(wait.isHittable)
        wait.coordinate(withNormalizedOffset: control).tap()
        XCTAssertTrue(save.isEnabled)
        let pause = app.buttons["insights.focus"].firstMatch
        XCTAssertTrue(pause.isHittable)
        pause.tap()
        app.buttons["For 4 hours"].firstMatch.tap()
        snapshot("Insights-availability")
        pause.tap()
        app.buttons["Off"].firstMatch.tap()
        wait.coordinate(withNormalizedOffset: control).tap()
        XCTAssertFalse(save.isEnabled)
        let limit = app.steppers["insights.alert.limit"].firstMatch
        for _ in 0..<6 where !limit.isHittable { app.swipeUp() }
        XCTAssertTrue(limit.isHittable)
        snapshot("Insights-alert-limit")
    }

    func testInsightReminderRequiresSeparateApproval() throws {
        try XCTSkipUnless(ProcessInfo.processInfo.environment["GAIA_INSIGHTS_ALERTS"] == "1",
                          "Requires a disposable owner with a confirmed future deadline on the first insight")
        tap("More")
        tap("navigation.insights")
        let card = app.buttons["insights.card"].firstMatch
        XCTAssertTrue(card.waitForExistence(timeout: 12))
        for _ in 0..<4 where !card.isHittable { app.swipeUp() }
        card.tap()
        XCTAssertTrue(app.staticTexts["insights.detail.title"].firstMatch.waitForExistence(timeout: 12))
        let reminder = app.buttons["Request a reminder"].firstMatch
        for _ in 0..<5 where !reminder.isHittable { app.swipeUp() }
        XCTAssertTrue(reminder.isHittable)
        reminder.tap()
        let timing = app.buttons["insights.reminder.before_15m"].firstMatch
        let preview = app.buttons["insights.reminder.preview"].firstMatch
        for _ in 0..<4 where !timing.isHittable { app.swipeUp() }
        XCTAssertTrue(timing.isHittable)
        XCTAssertFalse(preview.isEnabled)
        timing.tap()
        for _ in 0..<3 where !preview.isHittable { app.swipeUp() }
        XCTAssertTrue(preview.isEnabled)
        if preview.frame.midY < app.frame.height * 0.6 {
            app.coordinate(withNormalizedOffset: CGVector(dx: 0.45, dy: 0.31))
                .press(forDuration: 0.1, thenDragTo: app.coordinate(withNormalizedOffset: CGVector(dx: 0.45, dy: 0.68)),
                       withVelocity: .slow, thenHoldForDuration: 0.3)
        }
        snapshot("Insights-reminder-timing")
        preview.tap()
        let approval = app.buttons["Create approval chat"].firstMatch
        XCTAssertTrue(app.navigationBars["Review action"].waitForExistence(timeout: 12))
        snapshot("Insights-reminder-review")
        for _ in 0..<3 where !approval.isHittable { app.swipeUp() }
        XCTAssertTrue(approval.isHittable)
        app.buttons["Cancel"].firstMatch.tap()
        XCTAssertTrue(approval.waitForNonExistence(timeout: 5))
    }

    func testInsightDateQuestionsRequireSeparateConsent() throws {
        try XCTSkipUnless(ProcessInfo.processInfo.environment["GAIA_INSIGHTS_DATES"] == "1",
                          "Requires a disposable owner with Learned memory and Commitments selected")
        tap("More")
        tap("navigation.insights")
        let controls = app.buttons["insights.controls"].firstMatch
        XCTAssertTrue(controls.waitForExistence(timeout: 12))
        controls.tap()
        let save = app.buttons["insights.save"].firstMatch
        let dates = app.switches["insights.clarifyDates"].firstMatch
        XCTAssertTrue(dates.waitForExistence(timeout: 12))
        for _ in 0..<3 where !dates.isHittable { app.swipeUp() }
        if dates.frame.midY > app.frame.height * 0.64 {
            app.coordinate(withNormalizedOffset: CGVector(dx: 0.42, dy: 0.71))
                .press(forDuration: 0.1, thenDragTo: app.coordinate(withNormalizedOffset: CGVector(dx: 0.42, dy: 0.40)),
                       withVelocity: .slow, thenHoldForDuration: 0.3)
        }
        XCTAssertTrue(dates.isEnabled)
        XCTAssertFalse(save.isEnabled)
        snapshot("Insights-date-questions-off")
        let control = CGVector(dx: 0.91, dy: 0.5)
        dates.coordinate(withNormalizedOffset: control).tap()
        XCTAssertTrue(save.isEnabled)
        snapshot("Insights-date-questions-on")
        dates.coordinate(withNormalizedOffset: control).tap()
        XCTAssertFalse(save.isEnabled)
        dates.coordinate(withNormalizedOffset: control).tap()
        let sources = app.descendants(matching: .any).matching(identifier: "insights.sources").firstMatch
        for _ in 0..<3 where !sources.isHittable { app.swipeDown() }
        sources.tap()
        let learned = app.switches.matching(NSPredicate(format: "label CONTAINS 'Learned memory'")).firstMatch
        XCTAssertTrue(learned.waitForExistence(timeout: 6))
        learned.coordinate(withNormalizedOffset: control).tap()
        for _ in 0..<3 where !dates.isHittable { app.swipeUp() }
        XCTAssertTrue(dates.exists)
        XCTAssertFalse(dates.isEnabled)
        XCTAssertTrue(app.staticTexts.matching(NSPredicate(format: "label CONTAINS 'will turn off date questions'"))
            .firstMatch.waitForExistence(timeout: 5))
        snapshot("Insights-date-questions-withdrawn")
        // Never save a source withdrawal in a UI review.
    }

    func testInsightDailyModelLimitDraft() throws {
        try XCTSkipUnless(ProcessInfo.processInfo.environment["GAIA_INSIGHTS_BUDGET"] == "1",
                          "Requires an optional, positive Insights budget in a disposable signed-in account")
        tap("More")
        tap("navigation.insights")
        let controls = app.buttons["insights.controls"].firstMatch
        XCTAssertTrue(controls.waitForExistence(timeout: 12))
        controls.tap()
        let save = app.buttons["insights.save"].firstMatch
        XCTAssertTrue(app.switches["insights.pause"].firstMatch.waitForExistence(timeout: 12))
        let preset = app.buttons["insights.model.preset"].firstMatch
        for _ in 0..<7 where !preset.isHittable { app.swipeUp() }
        XCTAssertTrue(preset.isHittable)
        XCTAssertFalse(save.isEnabled)
        snapshot("Insights-daily-budget")
        preset.tap()
        XCTAssertTrue(save.isEnabled)
        XCTAssertTrue(preset.label.contains("Use server maximum"))
        snapshot("Insights-model-requests-off")
        // No Save. The owner's preferences must be unchanged after this review.
    }

    func testInsightDeliveryAndPauseControls() throws {
        try XCTSkipUnless(ProcessInfo.processInfo.environment["GAIA_INSIGHTS_UI"] == "1",
                          "Requires a disposable owner with Insights enabled")
        tap("More")
        tap("navigation.insights")
        let controls = app.buttons["insights.controls"].firstMatch
        XCTAssertTrue(controls.waitForExistence(timeout: 12))
        let card = app.buttons["insights.card"].firstMatch
        XCTAssertTrue(card.waitForExistence(timeout: 12))
        snapshot("Insights-private-inbox")
        controls.tap()
        let enabled = app.switches["insights.enabled"].firstMatch
        let pause = app.switches["insights.pause"].firstMatch
        let save = app.buttons["insights.save"].firstMatch
        XCTAssertTrue(pause.waitForExistence(timeout: 12))
        XCTAssertFalse(save.isEnabled)
        snapshot("Insights-control-center")
        let control = CGVector(dx: 0.91, dy: 0.5)
        pause.coordinate(withNormalizedOffset: control).tap()
        XCTAssertTrue(save.isEnabled)
        pause.coordinate(withNormalizedOffset: control).tap()
        XCTAssertFalse(save.isEnabled)
        enabled.coordinate(withNormalizedOffset: control).tap()
        XCTAssertTrue(save.isEnabled)
        save.tap()
        let confirm = app.buttons["Turn off and remove insights"].firstMatch
        XCTAssertTrue(confirm.waitForExistence(timeout: 5))
        snapshot("Insights-disable-review")
        let cancel = app.alerts.buttons["Cancel"].firstMatch
        XCTAssertTrue(cancel.waitForExistence(timeout: 4))
        cancel.tap()
        XCTAssertTrue(confirm.waitForNonExistence(timeout: 5))
        XCTAssertFalse(save.isEnabled)
        XCTAssertTrue(pause.waitForExistence(timeout: 5))
        let sources = app.descendants(matching: .any).matching(identifier: "insights.sources").firstMatch
        XCTAssertTrue(sources.waitForExistence(timeout: 5))
        sources.tap()
        let memory = app.switches.matching(NSPredicate(format: "label CONTAINS 'Saved memory'")).firstMatch
        XCTAssertTrue(memory.waitForExistence(timeout: 5))
        snapshot("Insights-source-access")
        let voice = app.switches["Offer updates during voice calls"].firstMatch
        for _ in 0..<5 where !voice.isHittable { app.swipeUp() }
        XCTAssertTrue(voice.isHittable)
        snapshot("Insights-delivery")
    }

    func testInsightQuietPreview() throws {
        try XCTSkipUnless(ProcessInfo.processInfo.environment["GAIA_INSIGHTS_UI"] == "1",
                          "Requires a disposable owner on a server that supports review")
        tap("More")
        tap("navigation.insights")
        let quiet = app.buttons["insights.quiet"].firstMatch
        XCTAssertTrue(quiet.waitForExistence(timeout: 12))
        for _ in 0..<5 where !quiet.isHittable { app.swipeUp() }
        quiet.tap()
        let preset = app.buttons["insights.quiet.preset"].firstMatch
        let compare = app.buttons["insights.quiet.compare"].firstMatch
        let current = app.staticTexts["Current reasons"].firstMatch
        for _ in 0..<6 where !current.isHittable { app.swipeUp() }
        XCTAssertTrue(current.exists)
        snapshot("Insights-quiet")
        for _ in 0..<6 where !preset.isHittable { app.swipeUp() }
        XCTAssertTrue(preset.waitForExistence(timeout: 8))
        preset.tap()
        for _ in 0..<6 where !compare.isHittable { app.swipeUp() }
        XCTAssertTrue(compare.isEnabled)
        compare.tap()
        let explanation = app.staticTexts["insights.quiet.explanation"].firstMatch
        for _ in 0..<4 where !explanation.waitForExistence(timeout: 2) { app.swipeUp() }
        XCTAssertTrue(explanation.exists)
        snapshot("Insights-quiet-preview")
    }

    func testInsightCatchUp() throws {
        let env = ProcessInfo.processInfo.environment
        try XCTSkipUnless(env["GAIA_INSIGHTS_UI"] == "1", "Requires an unreviewed disposable inbox")
        tap("More")
        tap("navigation.insights")
        let updates = app.buttons["insights.catchUp"].firstMatch
        XCTAssertTrue(updates.waitForExistence(timeout: 12))
        for _ in 0..<5 where !updates.isHittable { app.swipeUp() }
        updates.tap()
        let card = app.buttons["insights.card"].firstMatch
        // Accessibility-sized rows below the initial viewport are created lazily.
        for _ in 0..<5 where !card.waitForExistence(timeout: 2) || !card.isHittable { app.swipeUp() }
        XCTAssertTrue(card.isHittable)
        snapshot("Insights-catch-up")
        card.tap()
        let detail = app.staticTexts["insights.detail.title"].firstMatch
        XCTAssertTrue(detail.waitForExistence(timeout: 12))
        let evidence = app.staticTexts.matching(NSPredicate(format: "label ==[c] 'Evidence'")).firstMatch
        for _ in 0..<6 where !evidence.isHittable { app.swipeUp() }
        XCTAssertTrue(evidence.exists)
        snapshot("Insights-catch-up-evidence")
        if env["GAIA_INSIGHTS_HISTORY"] == "1" {
            let history = app.descendants(matching: .any).matching(identifier: "insights.detail.revisions").firstMatch
            for _ in 0..<5 where !history.isHittable { app.swipeUp() }
            XCTAssertTrue(history.isHittable)
            history.tap()
            let change = app.descendants(matching: .any).matching(NSPredicate(format: "label CONTAINS 'Revision 3'")).firstMatch
            XCTAssertTrue(change.waitForExistence(timeout: 5))
            snapshot("Insights-change-history")
        }
        if env["GAIA_INSIGHTS_ACK"] == "1" || env["GAIA_INSIGHTS_WATCH_ACK"] == "1" {
            let back = app.navigationBars["Insight"].buttons["BackButton"]
            if back.exists { back.tap() }
            let mark = app.buttons["insights.catchUp.review"].firstMatch
            XCTAssertTrue(mark.waitForExistence(timeout: 8))
            if env["GAIA_INSIGHTS_ACK"] == "1" { mark.tap() }
            let empty = app.descendants(matching: .any).matching(identifier: "insights.catchUp.empty").firstMatch
            XCTAssertTrue(empty.waitForExistence(timeout: 22))
            XCTAssertTrue(app.staticTexts["Choose an insight"].waitForNonExistence(timeout: 3))
            snapshot("Insights-catch-up-reviewed")
        }
    }

    func testWorkflowArchiveRequiresConfirmationAndPreservesReadOnlyHistory() throws {
        try XCTSkipUnless(ProcessInfo.processInfo.environment["GAIA_UI_WORKFLOW_ARCHIVE"] == "1", "Creates a disposable workflow on the signed-in test account")
        let name = "Archive test " + String(UUID().uuidString.prefix(8))
        tapWorkflow("More")
        tapWorkflow("Workflows")
        tapWorkflow("New workflow")
        let field = app.textFields["Workflow name"]
        XCTAssertTrue(field.waitForExistence(timeout: 10))
        field.tap()
        field.typeText(name + "\n")
        tapWorkflow("Create workflow")
        XCTAssertTrue(app.navigationBars[name].waitForExistence(timeout: 15))
        tapWorkflow("Versions")
        XCTAssertTrue(app.staticTexts["No published versions yet."].waitForExistence(timeout: 8))
        tapWorkflow("Publish first version")
        XCTAssertTrue(app.staticTexts["Published version 1."].waitForExistence(timeout: 10))
        XCTAssertTrue(app.staticTexts["New runs and new triggers use version 1."].exists)
        tapWorkflow("Design")
        tapWorkflow("Configure selected step")
        tapWorkflow("Remove step")
        let removal = app.alerts["Remove Output?"]
        XCTAssertTrue(removal.waitForExistence(timeout: 5))
        snapshot("Step-removal-confirmation")
        let window = app.frame
        if UIDevice.current.userInterfaceIdiom == .pad, min(window.width, window.height) >= 700 {
            let inspector = app.collectionViews.containing(.textField, identifier: "Step label").firstMatch
            for surface in [inspector, removal] {
                XCTAssertTrue(surface.exists)
                XCTAssertEqual(surface.frame.midX, window.midX, accuracy: 24)
                XCTAssertEqual(surface.frame.midY, window.midY, accuracy: 24)
            }
        }
        removal.buttons["Cancel"].tap()
        XCTAssertTrue(removal.waitForNonExistence(timeout: 5))
        XCTAssertTrue(app.textFields["Step label"].exists)
        tapWorkflow("Done")
        XCTAssertTrue(app.navigationBars["Workflow steps"].waitForNonExistence(timeout: 5))
        tapWorkflow("Archive workflow")
        let archive = app.alerts["Archive workflow?"]
        archive.buttons["Cancel"].tap()
        XCTAssertTrue(archive.waitForNonExistence(timeout: 5))
        XCTAssertTrue(app.buttons["Archive workflow"].exists)
        tapWorkflow("Archive workflow")
        XCTAssertTrue(archive.waitForExistence(timeout: 5))
        archive.buttons["Archive"].tap()
        XCTAssertTrue(app.buttons["Export saved draft as template"].waitForExistence(timeout: 10))
        XCTAssertTrue(app.buttons["Archive workflow"].waitForNonExistence(timeout: 5))
        let status = app.descendants(matching: .any)["workflow-archived-status"].firstMatch
        XCTAssertTrue(status.waitForExistence(timeout: 5))
        XCTAssertTrue(status.label.contains("Archived"))
        XCTAssertTrue(app.buttons["Read-only definition"].exists)
        snapshot("Archived-workflow-overview")
        tapWorkflow("workflow-readonly-step")
        XCTAssertTrue(app.staticTexts["workflow-inspected-definition"].waitForExistence(timeout: 5))
        tapWorkflow("Done")
        XCTAssertFalse(app.buttons["Save draft"].exists)
        tapWorkflow("Expand designer")
        let canvas = try expandedWorkflowCanvas()
        let node = canvas.buttons.matching(NSPredicate(format: "identifier BEGINSWITH %@", "workflow-node-")).firstMatch
        XCTAssertTrue(node.waitForExistence(timeout: 5))
        let nodeID = String(node.identifier.dropFirst("workflow-node-".count))
        node.tap()
        tapWorkflow("Inspect step")
        let inspected = app.staticTexts["workflow-inspected-definition"]
        XCTAssertTrue(inspected.waitForExistence(timeout: 5))
        XCTAssertTrue(inspected.label.contains(nodeID))
        XCTAssertFalse(app.buttons["workflow-picker-Step"].exists)
        let step = app.descendants(matching: .any)["workflow-inspected-step"].firstMatch
        XCTAssertTrue(step.exists)
        XCTAssertTrue(step.label.contains("Output") || (step.value as? String) == "Output")
        snapshot("Archived-selected-step")
        tapWorkflow("Done")
        tapWorkflow("Done")
        tapWorkflow("Versions")
        tapWorkflow("Version 1")
        XCTAssertTrue(app.buttons["Export version as template"].exists)
        XCTAssertFalse(app.buttons["Use this version as draft"].exists)
        tapWorkflow("Runs")
        XCTAssertFalse(app.buttons["Start execution"].exists)
        XCTAssertTrue(app.staticTexts["No executions yet"].exists)
        tapWorkflow("Triggers")
        XCTAssertTrue(app.staticTexts["No triggers configured"].waitForExistence(timeout: 5))
        XCTAssertFalse(app.buttons["Add trigger"].exists)
    }

    func testWorkflowCanvasInspectorAndSavedNodeLabel() throws {
        try XCTSkipUnless(ProcessInfo.processInfo.environment["GAIA_UI_WORKFLOW_DESIGNER"] == "1",
                          "Creates a workflow on the signed-in qualification account")
        let name = "Canvas review " + String(UUID().uuidString.prefix(8))
        tapWorkflow("More")
        tapWorkflow("Workflows")
        tapWorkflow("New workflow")
        let field = app.textFields["Workflow name"]
        XCTAssertTrue(field.waitForExistence(timeout: 10))
        field.tap()
        field.typeText(name + "\n")
        tapWorkflow("Create workflow")
        XCTAssertTrue(app.navigationBars[name].waitForExistence(timeout: 15))
        tapWorkflow("Expand designer")
        let node = app.buttons.matching(NSPredicate(format: "identifier BEGINSWITH %@", "workflow-node-")).firstMatch
        XCTAssertTrue(node.waitForExistence(timeout: 8))
        node.tap()
        tapWorkflow("Zoom in")
        tapWorkflow("Fit all")
        tapWorkflow("Step actions")
        tapWorkflow("Inspect step")
        let label = app.textFields["Step label"]
        XCTAssertTrue(label.waitForExistence(timeout: 5))
        label.tap()
        label.typeText("Reviewed output")
        XCTAssertEqual(label.value as? String, "Reviewed output")
        label.typeKey(.return, modifierFlags: [])
        tapWorkflow("Done")
        XCTAssertTrue(app.buttons.matching(NSPredicate(format: "label CONTAINS %@", "Reviewed output")).firstMatch.waitForExistence(timeout: 5))
        snapshot("Native-workflow-focused-designer")
        tapWorkflow("Done")
        tapWorkflow("Save draft")
        XCTAssertTrue(app.staticTexts["Draft saved."].waitForExistence(timeout: 15))
        tapWorkflow("Publish first version")
        XCTAssertTrue(app.staticTexts["Published version 1."].waitForExistence(timeout: 12))
        app.navigationBars[name].buttons.element(boundBy: 0).tap()
        let row = app.buttons.matching(NSPredicate(format: "label CONTAINS %@", name)).firstMatch
        XCTAssertTrue(row.waitForExistence(timeout: 8))
        XCTAssertTrue(row.label.contains("Published v1"))
        row.tap()
        tapWorkflow("Versions")
        tapWorkflow("Version 1")
        XCTAssertTrue(app.staticTexts["Selected version"].exists)
    }

    func testPublishedChildCanBeChosenAndItsVersionReopened() throws {
        try XCTSkipUnless(ProcessInfo.processInfo.environment["GAIA_UI_WORKFLOW_DESIGNER"] == "1",
                          "Creates two workflows in the signed-in qualification account")
        let suffix = String(UUID().uuidString.prefix(8))
        let child = "Picker child " + suffix
        let parent = "Picker parent " + suffix
        tapWorkflow("More")
        tapWorkflow("Workflows")
        createTestWorkflow(child)
        tapWorkflow("Publish first version")
        XCTAssertTrue(app.staticTexts["Published version 1."].waitForExistence(timeout: 15))
        app.navigationBars[child].buttons.element(boundBy: 0).tap()
        createTestWorkflow(parent)
        tapWorkflow("Step type")
        tapWorkflow("Subworkflow")
        tapWorkflow("Add step")
        tapWorkflow("workflow-picker-Child workflow")
        searchWorkflows(child)
        tapWorkflow(child)
        tapWorkflow("workflow-picker-Pinned version")
        tapWorkflow("Version 1")
        tapWorkflow("Done")
        tapWorkflow("Save draft")
        XCTAssertTrue(app.staticTexts["Draft saved."].waitForExistence(timeout: 15))
        app.swipeDown()
        app.swipeDown()
        if UIDevice.current.userInterfaceIdiom == .phone {
            tapWorkflow("Expand designer")
            tapWorkflow("Layout")
            tapWorkflow("Top to bottom")
            tapWorkflow("Zoom in")
            let canvas = try expandedWorkflowCanvas()
            let source = canvas.buttons.matching(NSPredicate(format: "identifier BEGINSWITH %@", "workflow-node-subworkflow-")).firstMatch
            XCTAssertTrue(canvas.waitForExistence(timeout: 8))
            let startX = source.frame.midX
            let from = canvas.coordinate(withNormalizedOffset: CGVector(dx: 0.85, dy: 0.8))
            let to = canvas.coordinate(withNormalizedOffset: CGVector(dx: 0.2, dy: 0.8))
            from.press(forDuration: 0.1, thenDragTo: to)
            XCTAssertLessThan(source.frame.midX, startX - 10)
            tapWorkflow("Fit all")
            snapshot("Child-to-output-edge")
            tapWorkflow("Done")
        }
        tapWorkflow("Configure selected step")
        let selected = app.buttons["workflow-picker-Child workflow"]
        let resolved = XCTNSPredicateExpectation(predicate: NSPredicate(format: "value == %@", child), object: selected)
        XCTAssertEqual(XCTWaiter.wait(for: [resolved], timeout: 15), .completed,
                      "Reopening the inspector should resolve the saved child to its published name.")
        tapWorkflow("workflow-picker-Pinned version")
        XCTAssertTrue(app.buttons.matching(NSPredicate(format: "label BEGINSWITH %@", "Version 1")).firstMatch
            .waitForExistence(timeout: 8))
        snapshot("Published-child-version")
    }

    func testSearchAndRevealStepInLargeWorkflow() throws {
        guard let name = ProcessInfo.processInfo.environment["GAIA_UI_WORKFLOW_COMPLEX_NAME"], !name.isEmpty
        else { throw XCTSkip("Set the name of the disposable release-readiness fixture") }
        tapWorkflow("More")
        tapWorkflow("Workflows")
        searchWorkflows(name)
        tapWorkflow(name)
        tapWorkflow("Expand designer")
        XCTAssertTrue(app.staticTexts["16 steps · 18 connections"].waitForExistence(timeout: 10))
        let zoom = app.staticTexts.matching(identifier: "workflow-zoom").allElementsBoundByIndex.last(where: { $0.isHittable })
        let openingZoom = try XCTUnwrap(zoom).label
        tapWorkflow("Fit all")
        XCTAssertEqual(zoom?.label, openingZoom, "The overview should already fit when it opens.")
        tapWorkflow("Layout")
        tapWorkflow("Collapse Manual review")
        XCTAssertTrue(app.staticTexts["16 steps · 4 hidden · 18 connections"].exists)
        tapWorkflow("Find step")
        searchWorkflows("Owner approval")
        tapWorkflow("Owner approval")
        XCTAssertTrue(app.buttons["workflow-node-owner"].waitForExistence(timeout: 5))
        XCTAssertTrue(app.staticTexts["16 steps · 18 connections"].exists)
        tapWorkflow("Fit all")
        snapshot("Complex-workflow-overview")
        tapWorkflow("Focus")
        XCTAssertTrue(app.staticTexts["100%"].exists)
        let canvas = try expandedWorkflowCanvas()
        let owner = canvas.buttons["workflow-node-owner"]
        XCTAssertTrue(canvas.frame.contains(CGPoint(x: owner.frame.midX, y: owner.frame.midY)),
                      "Focus should bring the selected step into the visible canvas.")
        snapshot("Complex-workflow-focused-step")
        tapWorkflow("Step actions")
        tapWorkflow("Inspect step")
        XCTAssertTrue(app.navigationBars["Workflow steps"].waitForExistence(timeout: 5))
    }

    func testOpenExactCheckFromWatcherTriggeredExecution() throws {
        let env = ProcessInfo.processInfo.environment
        guard let name = env["GAIA_UI_WATCHER_WORKFLOW"], let run = env["GAIA_UI_WATCHER_EXECUTION"],
              let check = env["GAIA_UI_WATCHER_CHECK"], let summary = env["GAIA_UI_WATCHER_SUMMARY"]
        else { throw XCTSkip("Set the saved workflow, execution ID, check ID and summary from the signed-in owner's fixture") }
        tapWorkflow("More")
        tapWorkflow("Workflows")
        searchWorkflows(name)
        tapWorkflow(name)
        tapWorkflow("Runs")
        let execution = app.buttons["workflow-run-\(run)"]
        XCTAssertTrue(execution.waitForExistence(timeout: 10))
        execution.tap()
        tapWorkflow("Open originating Watcher check")
        XCTAssertTrue(app.navigationBars["Watcher check"].waitForExistence(timeout: 10))
        for value in [check, summary] {
            XCTAssertTrue(app.descendants(matching: .any).matching(NSPredicate(format: "label CONTAINS %@", value)).firstMatch.waitForExistence(timeout: 10))
        }
        snapshot("Originating-Watcher-check")
        back()
        XCTAssertTrue(app.buttons["Open originating Watcher check"].waitForExistence(timeout: 10))
    }

    func testReopenAndApprovePendingWorkflowExecutions() throws {
        let env = ProcessInfo.processInfo.environment
        guard let workflow = env["GAIA_UI_DECISION_WORKFLOW"], let ids = env["GAIA_UI_DECISION_EXECUTIONS"],
              let output = env["GAIA_UI_DECISION_EXPECTED_OUTPUT"] else {
            throw XCTSkip("Supply disposable pending decision executions and their expected output")
        }
        for id in ids.split(separator: ",") {
            app.terminate()
            app.launch()
            XCTAssertTrue(waitForRootNavigation())
            tapWorkflow("More")
            tapWorkflow("Workflows")
            searchWorkflows(workflow)
            tapWorkflow(workflow)
            tapWorkflow("Runs")
            tapWorkflow("workflow-run-" + id)
            tapWorkflow("Approve")
            tapWorkflow("Output")
            XCTAssertTrue(app.staticTexts.matching(NSPredicate(format: "label CONTAINS %@", output)).firstMatch.waitForExistence(timeout: 8))
        }
    }

    func testRegionalGroupSearchKeepsMembersAcrossFilters() throws {
        guard let name = ProcessInfo.processInfo.environment["GAIA_UI_WORKFLOW_REGIONAL_NAME"], !name.isEmpty
        else { throw XCTSkip("Set the title of the published 256-step regional-delivery fixture") }
        tapWorkflow("More")
        tapWorkflow("Workflows")
        searchWorkflows(name)
        tapWorkflow(name)
        tapWorkflow("Expand designer")
        XCTAssertTrue(app.staticTexts["256 steps · 255 connections"].waitForExistence(timeout: 20))
        tapWorkflow("Layout")
        tapWorkflow("Manage groups")
        tapWorkflow("Add group")

        let search = app.textFields["Find steps by name or ID"]
        search.tap()
        let displayName = "North · East · Coastal · Rural · Express · Signed handoff · Weekend"
        search.typeText(displayName)
        let route = app.buttons["workflow-group-member-route-127"]
        XCTAssertTrue(route.waitForExistence(timeout: 5))
        route.tap()
        XCTAssertTrue(route.isSelected)
        let clear = app.buttons["Clear step search"]
        clear.tap()
        search.tap()
        search.typeText("ROUTE-127")
        XCTAssertTrue(route.waitForExistence(timeout: 5))
        XCTAssertTrue(route.isSelected, "Filtering by ID should keep the step selected by name.")
        clear.tap()
        search.tap()
        search.typeText("gate-90")
        let gate = app.buttons["workflow-group-member-gate-90"]
        XCTAssertTrue(gate.waitForExistence(timeout: 5))
        gate.tap()
        XCTAssertTrue(app.staticTexts.matching(NSPredicate(format: "label CONTAINS[c] %@", "2 selected")).firstMatch.exists)
        tapWorkflow("Cancel edit")
        tapWorkflow("Done")
    }

    func testRegionalCanvasFitFocusZoomAndPanPerformance() throws {
        guard let name = ProcessInfo.processInfo.environment["GAIA_UI_WORKFLOW_REGIONAL_NAME"], !name.isEmpty
        else { throw XCTSkip("Set the title of the published 256-step regional-delivery fixture") }
        tapWorkflow("More")
        tapWorkflow("Workflows")
        searchWorkflows(name)
        tapWorkflow(name)
        tapWorkflow("Expand designer")
        XCTAssertTrue(app.staticTexts["256 steps · 255 connections"].waitForExistence(timeout: 20))
        let canvas = try expandedWorkflowCanvas()
        // An interior step can be centered on both phone and tablet without hitting a scroll boundary.
        tapWorkflow("Find step")
        searchWorkflows("gate-5")
        let interior = app.buttons.matching(NSPredicate(format: "label BEGINSWITH %@", "South · East · Deliver on the coast?")).firstMatch
        XCTAssertTrue(interior.waitForExistence(timeout: 10))
        interior.tap()
        tapWorkflow("Focus")
        let selected = canvas.buttons["workflow-node-gate-5"]
        tapWorkflow("Zoom in")
        XCTAssertTrue(selected.isHittable, "Zooming around the center should keep the focused step visible.")
        canvas.pinch(withScale: 1.25, velocity: 1)
        XCTAssertTrue(selected.isHittable, "Pinching the center of the canvas should preserve the centered step.")
        tapWorkflow("Find step")
        searchWorkflows("route-127")
        let match = app.buttons.matching(NSPredicate(format: "label CONTAINS %@", "Weekend")).firstMatch
        XCTAssertTrue(match.waitForExistence(timeout: 10))
        match.tap()
        tapWorkflow("Fit all")
        snapshot("Regional-workflow-fit")
        tapWorkflow("Focus")
        tapWorkflow("Zoom out")
        tapWorkflow("Zoom out")
        snapshot("Regional-workflow-medium")
        let options = XCTMeasureOptions()
        options.iterationCount = 3
        measure(metrics: [XCTClockMetric(), XCTOSSignpostMetric.scrollingAndDecelerationMetric], options: options) {
            tapWorkflow("Fit all")
            tapWorkflow("Focus")
            XCTAssertTrue(app.staticTexts["100%"].exists)
            tapWorkflow("Zoom in")
            tapWorkflow("Zoom out")
            canvas.pinch(withScale: 1.3, velocity: 1)
            canvas.pinch(withScale: 1 / 1.3, velocity: -1)
            canvas.swipeDown()
            canvas.swipeUp()
        }
        snapshot("Regional-workflow-focus")
    }

    private func createTestWorkflow(_ name: String) {
        tapWorkflow("New workflow")
        let field = app.textFields["Workflow name"]
        XCTAssertTrue(field.waitForExistence(timeout: 8))
        field.tap()
        field.typeText(name + "\n")
        tapWorkflow("Create workflow")
        XCTAssertTrue(app.navigationBars[name].waitForExistence(timeout: 15))
    }

    // Servers without Agent Teams retain the switch. On newer servers exercise
    // standard Subagents explicitly so these tests never opt into team work.
    private func delegationControl(_ identifier: String = "chat.delegation") -> XCUIElement {
        app.descendants(matching: .any).matching(identifier: identifier).firstMatch
    }

    private func standardDelegation(_ control: XCUIElement) -> Bool? {
        guard control.exists else { return nil }
        switch control.value as? String {
        case "1", "Subagents": return true
        case "0", "Off": return false
        default: return nil
        }
    }

    private func setStandardDelegation(_ control: XCUIElement, enabled: Bool = true) {
        XCTAssertTrue(control.waitForExistence(timeout: 10))
        guard standardDelegation(control) != enabled else { return }
        if control.elementType == .switch {
            control.coordinate(withNormalizedOffset: CGVector(dx: 0.93, dy: 0.5)).tap()
        } else {
            control.tap()
            tap(enabled ? "Subagents" : "Off")
        }
        let saved = NSPredicate { _, _ in
            self.standardDelegation(control) == enabled && control.isEnabled
        }
        XCTAssertEqual(XCTWaiter.wait(for: [XCTNSPredicateExpectation(predicate: saved, object: nil)], timeout: 20), .completed)
    }

    private func openConversationSubagents() {
        tap("Conversation options")
        let entry = app.buttons["subagents.open.conversation"]
        XCTAssertTrue(entry.waitForExistence(timeout: 5))
        // A menu can still be animating after XCTest reports its entry hittable.
        for _ in 0..<3 {
            guard entry.exists else { return }
            entry.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5)).tap()
            let dismissed = NSPredicate { _, _ in !entry.exists }
            if XCTWaiter.wait(for: [XCTNSPredicateExpectation(predicate: dismissed, object: nil)], timeout: 3) == .completed { return }
        }
        XCTFail("Subagents menu did not dismiss after selection")
    }

    private func openRunHistory(expectStatus: Bool = true) {
        tap("Chats")
        let target = app.buttons.matching(NSPredicate(format: "label BEGINSWITH 'Conversation from slack'")).firstMatch
        for _ in 0..<12 {
            if target.exists && target.isHittable && target.frame.midY < app.frame.maxY - 150 { break }
            app.swipeUp()
        }
        XCTAssertTrue(target.isHittable)
        target.tap()
        XCTAssertTrue(app.textFields["Ask GAIA"].firstMatch.waitForExistence(timeout: 10), "History must actually open")
        if expectStatus {
            XCTAssertTrue(app.staticTexts.matching(NSPredicate(format: "label BEGINSWITH 'Run status:'")).firstMatch.waitForExistence(timeout: 20))
        }
    }

    private func back() {
        let namedBack = app.buttons["BackButton"].firstMatch
        if namedBack.waitForExistence(timeout: 3), namedBack.isHittable {
            namedBack.tap()
            return
        }
        let button = app.navigationBars.buttons.allElementsBoundByIndex.first { $0.isHittable }
        XCTAssertNotNil(button)
        button?.tap()
    }

    private func scrollSnapshot(_ name: String) {
        snapshot(name + "-top")
        app.swipeUp()
        snapshot(name + "-lower")
    }

    func testSubagentRetainedWorkerLive() throws {
        try XCTSkipUnless(ProcessInfo.processInfo.environment["GAIA_SUBAGENT_LIVE"] == "1", "Opt-in signed-in subagent acceptance")
        tap("More"); tap("Settings"); tap("settings.default.model")
        let sol = app.buttons.matching(NSPredicate(format: "label CONTAINS[c] '6.1' AND label CONTAINS[c] 'sol'")).firstMatch
        XCTAssertTrue(sol.waitForExistence(timeout: 20))
        for _ in 0..<15 where !sol.isHittable { app.swipeUp() }
        snapshot("Subagent-model")
        sol.tap()
        Thread.sleep(forTimeInterval: 1)
        if app.buttons["Done"].exists { app.buttons["Done"].tap() }
        var original: [(String, Bool)] = []
        for title in ["Show Intermediate Messages", "Show Reasoning Summaries"] {
            let control = app.switches[title].firstMatch
            for _ in 0..<8 where !control.isHittable { app.swipeUp() }
            XCTAssertTrue(control.isHittable)
            let originalKey = title == "Show Reasoning Summaries" ? "GAIA_SUBAGENT_ORIGINAL_REASONING" : "GAIA_SUBAGENT_ORIGINAL_INTERMEDIATE"
            let originalValue = ProcessInfo.processInfo.environment[originalKey].map { $0 == "1" }
                ?? (control.value as? String == "1")
            original.append((title, originalValue))
            if control.value as? String == "1" { control.coordinate(withNormalizedOffset: CGVector(dx: 0.93, dy: 0.5)).tap() }
        }
        let resumeIndex = Int(ProcessInfo.processInfo.environment["GAIA_SUBAGENT_RESUME_INDEX"] ?? "0") ?? 0
        tap("Home")
        if resumeIndex > 0 { tap("Continue,") }
        else { tap("New chat") }
        tap("Conversation options"); tap("Chat settings")
        setStandardDelegation(delegationControl())
        if app.buttons["Done"].exists { tap("Done") } else { tap("Close") }
        let composer = app.textFields["Ask GAIA"].firstMatch
        let marker = ProcessInfo.processInfo.environment["GAIA_SUBAGENT_MARKER"] ?? "M" + String(UUID().uuidString.prefix(8))
        let prompts = [
            "Spawn one worker: remember \(marker); subagent_report then 17*23. You subagent_update, wait for its result and retain it.",
            "Reuse same worker, no spawn: recall marker from history; subagent_report, calculate 18*23. You subagent_update then wait. Retain.",
            "Reuse same worker again: recall marker from history; subagent_report, calculate 19*23. You subagent_update then wait. Retain."
        ]
        var workerID = ProcessInfo.processInfo.environment["GAIA_SUBAGENT_WORKER_ID"]
        for (index, prompt) in prompts.enumerated().dropFirst(resumeIndex) {
            XCTAssertTrue(composer.waitForExistence(timeout: 10))
            composer.tap()
            composer.typeText(prompt)
            tap("chat.composer.send")
            let stop = app.buttons["chat.composer.stop"].firstMatch
            XCTAssertTrue(stop.waitForExistence(timeout: 20), "Sending must start a new parent Run")
            let finished = NSPredicate { _, _ in !stop.exists }
            XCTAssertEqual(XCTWaiter.wait(for: [XCTNSPredicateExpectation(predicate: finished, object: nil)], timeout: 240), .completed)
            let links = app.buttons.matching(NSPredicate(format: "identifier BEGINSWITH 'subagents.open.'"))
            XCTAssertTrue(links.firstMatch.waitForExistence(timeout: 30))
            let link = links.allElementsBoundByIndex.last!
            for _ in 0..<12 where !link.isHittable { app.swipeUp() }
            snapshot("Subagent-parent-\(index + 1)-completed")
            link.tap()
            let workers = app.buttons.matching(NSPredicate(format: "identifier BEGINSWITH 'subagents.worker.'"))
            XCTAssertTrue(workers.firstMatch.waitForExistence(timeout: 20))
            XCTAssertEqual(workers.count, 1, "Retained tasks should reuse one worker")
            let worker = workers.firstMatch
            if let workerID { XCTAssertEqual(worker.identifier, workerID) } else { workerID = worker.identifier }
            snapshot("Subagent-overview-\(index + 1)")
            worker.tap()
            XCTAssertTrue(waitForSubagentStatus("Completed", timeout: 20))
            snapshot("Subagent-activity-\(index + 1)")
            tap("Details"); tap("Full assignment")
            XCTAssertTrue(app.staticTexts.matching(NSPredicate(format: "label CONTAINS %@", marker)).firstMatch.exists)
            tap("Technical details")
            snapshot("Subagent-context-\(index + 1)")
            selectSubagentPane("Assignments")
            XCTAssertTrue(app.staticTexts["\(index + 1) assignment\(index == 0 ? "" : "s")"].waitForExistence(timeout: 10), "Each parent should admit one child turn")
            snapshot("Subagent-runs-\(index + 1)")
            back(); worker.tap()
            let activitySelected = NSPredicate { _, _ in self.app.buttons["All activity"].firstMatch.isSelected }
            XCTAssertEqual(XCTWaiter.wait(for: [XCTNSPredicateExpectation(predicate: activitySelected, object: nil)], timeout: 15), .completed,
                "A fresh message entry focuses its instruction after loading its owned assignment")
            back(); back()
        }
        snapshot("Subagent-three-parent-finished")
        back(); tap("More"); tap("Settings")
        for (title, enabled) in original {
            let control = app.switches[title].firstMatch
            for _ in 0..<8 where !control.isHittable { app.swipeUp() }
            if (control.value as? String == "1") != enabled {
                control.coordinate(withNormalizedOffset: CGVector(dx: 0.93, dy: 0.5)).tap()
            }
        }
        back(); tap("Home"); tap("Continue,")
    }

    private func waitForSubagentStatus(_ status: String, timeout: TimeInterval) -> Bool {
        let control = app.buttons["subagents.worker.status"]
        guard control.waitForExistence(timeout: timeout) else { return false }
        let matches = NSPredicate(format: "value == %@", status)
        return XCTWaiter.wait(for: [XCTNSPredicateExpectation(predicate: matches, object: control)], timeout: timeout) == .completed
    }

    private func selectSubagentPane(_ requestedTitle: String) {
        let title = ["Activity": "All activity", "Chat": "All activity", "Runs": "Assignments"][requestedTitle] ?? requestedTitle
        let segments = app.segmentedControls["subagents.pages"]
        if segments.exists {
            let item = segments.buttons[title]
            item.press(forDuration: 0.15)
            if !item.isSelected { item.press(forDuration: 0.15) }
            XCTAssertTrue(item.isSelected)
        } else {
            tap("subagents.pages"); tap(title)
        }
    }

    /// Opt-in layout review against an existing multi-turn worker; sends no instructions.
    func testSubagentAdaptiveLayout() throws {
        try XCTSkipUnless(ProcessInfo.processInfo.environment["GAIA_SUBAGENT_LAYOUT"] == "1")
        let title = try XCTUnwrap(ProcessInfo.processInfo.environment["GAIA_SUBAGENT_CHAT_TITLE"])
        let workerID = try XCTUnwrap(ProcessInfo.processInfo.environment["GAIA_SUBAGENT_WORKER_ID"])
        tap("Chats")
        for _ in 0..<5 where !app.buttons["Conversation options"].exists && !app.buttons.matching(NSPredicate(format: "label BEGINSWITH %@", title)).firstMatch.exists {
            let backButton = app.buttons["BackButton"].firstMatch
            guard backButton.exists && backButton.isHittable else { break }
            backButton.tap()
        }
        if app.buttons["Conversation options"].exists { back() }
        let search = app.searchFields.firstMatch
        if !search.exists { app.swipeDown() }
        if search.exists { search.tap(); search.typeText(title) }
        tap(title)
        tap("Conversation options"); tap("Chat settings")
        snapshot("Adaptive-settings-entry")
        tap("chat.subagents")
        let worker = app.buttons[workerID]
        for _ in 0..<12 where !worker.exists || !worker.isHittable { app.swipeUp() }
        XCTAssertTrue(worker.waitForExistence(timeout: 20))
        snapshot("Adaptive-overview")
        worker.tap()
        let orientations: [UIDeviceOrientation] = ProcessInfo.processInfo.environment["GAIA_UI_LANDSCAPE"] == "1"
            ? [.portrait, .landscapeLeft] : [.portrait]
        for orientation in orientations {
            XCUIDevice.shared.orientation = orientation
            if orientation == .landscapeLeft {
                let rotated = NSPredicate { _, _ in
                    let size = XCUIScreen.main.screenshot().image.size
                    return size.width > size.height
                }
                for _ in 0..<3 {
                    let size = XCUIScreen.main.screenshot().image.size
                    if size.width > size.height { break }
                    XCUIDevice.shared.orientation = .portrait
                    XCUIDevice.shared.orientation = .landscapeLeft
                    Thread.sleep(forTimeInterval: 1)
                }
                XCTAssertEqual(XCTWaiter.wait(for: [XCTNSPredicateExpectation(predicate: rotated, object: nil)], timeout: 10), .completed,
                    "Simulator must actually rotate before counting landscape coverage")
            }
            let prefix = orientation == .portrait ? "Portrait" : "Landscape"
            selectSubagentPane("Activity")
            snapshot(prefix + "-activity")
            app.swipeUp(); snapshot(prefix + "-reports")
            selectSubagentPane("Chat")
            snapshot(prefix + "-chat-start")
            tap("Latest message"); snapshot(prefix + "-chat-end")
            XCTAssertTrue(app.buttons["subagents.followup.open"].isHittable)
            tap("subagents.followup.open")
            let draft = app.textFields["subagents.followup.text"]
            XCTAssertTrue(draft.waitForExistence(timeout: 5))
            draft.tap()
            snapshot(prefix + "-followup-keyboard")
            let send = app.buttons["Send follow-up"]
            for _ in 0..<12 where !send.exists { app.swipeUp() }
            XCTAssertTrue(send.exists)
            XCTAssertFalse(send.isEnabled)
            tap("Done")
            selectSubagentPane("Details")
            let detailsList = app.collectionViews.firstMatch
            for _ in 0..<6 where !app.staticTexts["Worker"].isHittable { detailsList.swipeDown() }
            for label in ["Full assignment", "Technical details"] {
                let control = app.buttons[label].firstMatch
                for _ in 0..<24 {
                    let segmented = app.segmentedControls["subagents.pages"]
                    let picker = segmented.exists ? segmented : app.buttons["subagents.pages"]
                    if control.isHittable && control.frame.minY > picker.frame.maxY && control.frame.maxY < app.frame.maxY - 20 { break }
                    // Small drags avoid jumping past a single row in a short landscape viewport.
                    detailsList.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.82))
                        .press(forDuration: 0.05, thenDragTo: detailsList.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.67)))
                }
                snapshot(prefix + "-before-" + label.lowercased().replacingOccurrences(of: " ", with: "-"))
                tap(label)
                snapshot(prefix + "-" + label.lowercased().replacingOccurrences(of: " ", with: "-"))
            }
            selectSubagentPane("Runs")
            XCTAssertTrue(app.staticTexts["3 assignments"].waitForExistence(timeout: 10))
            let cards = app.buttons.matching(NSPredicate(format: "identifier BEGINSWITH 'subagents.assignment.'"))
            XCTAssertTrue(cards.firstMatch.exists)
            snapshot(prefix + "-assignments")
            XCTAssertFalse(app.buttons["subagents.followup.open"].exists)
            selectSubagentPane("All activity")
            tap("Worker actions"); snapshot(prefix + "-actions")
            XCTAssertFalse(app.buttons["subagents.stop"].isEnabled)
            tap("subagents.close"); tap("Cancel")
        }
        XCUIDevice.shared.orientation = .portrait
        selectSubagentPane("Activity")
        snapshot("Adaptive-ready")
    }

    /// Exercises the conversation shortcut independently of response-level launchers.
    func testSubagentConversationAccess() throws {
        try XCTSkipUnless(ProcessInfo.processInfo.environment["GAIA_SUBAGENT_ACCESS"] == "1")
        let title = try XCTUnwrap(ProcessInfo.processInfo.environment["GAIA_SUBAGENT_CHAT_TITLE"])
        let workerID = try XCTUnwrap(ProcessInfo.processInfo.environment["GAIA_SUBAGENT_WORKER_ID"])
        tap("Chats"); tap(title)
        let composer = app.textFields.firstMatch
        XCTAssertTrue(composer.waitForExistence(timeout: 10))
        let draft = "Unsent navigation check"
        composer.tap(); composer.typeText(draft)
        openConversationSubagents()
        let workers = app.buttons.matching(NSPredicate(format: "identifier BEGINSWITH 'subagents.worker.'"))
        XCTAssertTrue(app.buttons[workerID].waitForExistence(timeout: 20))
        XCTAssertEqual(workers.count, 1, "Repeated assignments should remain one retained worker")
        snapshot("Conversation-shortcut-retained-worker")
        app.buttons[workerID].tap()
        XCTAssertTrue(waitForSubagentStatus("Completed", timeout: 20))
        XCTAssertTrue(app.buttons["subagents.worker.status"].exists)
        selectSubagentPane("Runs")
        XCTAssertTrue(app.staticTexts["3 assignments"].waitForExistence(timeout: 10))
        back(); back()
        XCTAssertEqual(composer.value as? String, draft)
        composer.tap(); composer.typeText(String(repeating: XCUIKeyboardKey.delete.rawValue, count: draft.count))
        app.terminate(); app.launch()
        XCTAssertTrue(waitForRootNavigation())
        tap("Chats"); tap(title)
        openConversationSubagents()
        XCTAssertTrue(app.buttons[workerID].waitForExistence(timeout: 20))
        snapshot("Conversation-shortcut-after-relaunch")
        back(); back(); tap("Home"); tap("New chat")
        // Save an ordinary conversation without delegating any work.
        XCTAssertTrue(composer.waitForExistence(timeout: 10))
        composer.tap(); composer.typeText("Do not call tools or delegate. Reply exactly EMPTY_WORKER_CHECK.")
        tap("chat.composer.send")
        XCTAssertTrue(app.staticTexts["EMPTY_WORKER_CHECK"].firstMatch.waitForExistence(timeout: 120))
        openConversationSubagents()
        XCTAssertTrue(app.staticTexts["No subagents yet"].waitForExistence(timeout: 20))
        XCTAssertEqual(workers.count, 0, "Another conversation cannot inherit the previous worker")
        snapshot("Conversation-shortcut-empty")
    }

    func testSubagentNamedConcurrentIntegration() throws {
        try XCTSkipUnless(ProcessInfo.processInfo.environment["GAIA_SUBAGENT_CONCURRENT"] == "1")
        let resuming = ProcessInfo.processInfo.environment["GAIA_SUBAGENT_CONCURRENT_RESUME"] == "1"
        let strictConcurrency = ProcessInfo.processInfo.environment["GAIA_SUBAGENT_REQUIRE_CONCURRENT"] == "1"
        let composer = app.textFields.firstMatch
        tap("Home")
        if resuming { tap("Continue,") } else {
            tap("New chat")
            tap("Conversation options"); tap("Chat settings")
            setStandardDelegation(delegationControl())
            if app.buttons["Close"].isHittable { tap("Close") } else { tap("Done") }
            let prompt = strictConcurrency
                ? "Spawn Atlas, Birch, Cedar together. Each: subagent_report START; write 400 ocean words; report DONE. Summarize all; retain."
                : "Spawn Atlas, Birch, Cedar concurrently. Each: subagent_report START; write 40 words on oceans; subagent_report DONE. Summarize all; retain."
            composer.tap(); composer.typeText(prompt)
            XCTAssertEqual(composer.value as? String, prompt, "Verify the entire test instruction before submitting")
            tap("chat.composer.send")
            XCTAssertTrue(app.buttons["chat.composer.stop"].firstMatch.waitForExistence(timeout: 20))
        }
        let shortcut = app.buttons["Conversation options"]
        XCTAssertTrue(shortcut.waitForExistence(timeout: 10))
        openConversationSubagents()
        let workers = app.buttons.matching(NSPredicate(format: "identifier BEGINSWITH 'subagents.worker.'"))
        let three = NSPredicate { _, _ in workers.count == 3 }
        XCTAssertEqual(XCTWaiter.wait(for: [XCTNSPredicateExpectation(predicate: three, object: nil)], timeout: 120), .completed)
        if strictConcurrency {
            let allActive = NSPredicate { _, _ in
                let visible = workers.allElementsBoundByIndex
                return visible.count == 3 && visible.allSatisfy {
                    $0.label.contains("Status: Working") || $0.label.contains("Status: Queued")
                }
            }
            XCTAssertEqual(XCTWaiter.wait(for: [XCTNSPredicateExpectation(predicate: allActive, object: nil)], timeout: 30), .completed,
                "Capture all three accepted children while nonterminal; three completed cards are insufficient")
        }
        let originalIDs = Set(workers.allElementsBoundByIndex.map(\.identifier))
        snapshot("Concurrent-three-workers-during-run")
        for name in ["Atlas", "Birch", "Cedar"] {
            let worker = workers.matching(NSPredicate(format: "label CONTAINS %@", name)).firstMatch
            XCTAssertTrue(worker.waitForExistence(timeout: 10)); worker.tap()
            snapshot("Concurrent-\(name)-activity")
            selectSubagentPane("Details"); tap("Full assignment")
            snapshot("Concurrent-\(name)-assignment")
            back()
        }
        back()
        let finished = NSPredicate { _, _ in !self.app.buttons["chat.composer.stop"].firstMatch.exists }
        XCTAssertEqual(XCTWaiter.wait(for: [XCTNSPredicateExpectation(predicate: finished, object: nil)], timeout: 240), .completed)
        snapshot("Concurrent-parent-completed")
        XCTAssertFalse(app.alerts["Chat Error"].exists, "The parent must finish successfully before reuse")
        let reuse = "Reuse Atlas, Birch, Cedar; no spawn. Each: recall topic, subagent_report REUSE_OK, finish. Publish updates, wait for all; retain."
        composer.tap(); composer.typeText(reuse)
        XCTAssertEqual((composer.value as? String)?.trimmingCharacters(in: .whitespacesAndNewlines), reuse)
        tap("chat.composer.send")
        XCTAssertTrue(app.buttons["chat.composer.stop"].firstMatch.waitForExistence(timeout: 20))
        XCTAssertEqual(XCTWaiter.wait(for: [XCTNSPredicateExpectation(predicate: finished, object: nil)], timeout: 240), .completed)
        snapshot("Concurrent-reuse-parent-completed")
        XCTAssertFalse(app.alerts["Chat Error"].exists)
        openConversationSubagents()
        XCTAssertTrue(workers.firstMatch.waitForExistence(timeout: 20))
        XCTAssertEqual(Set(workers.allElementsBoundByIndex.map(\.identifier)), originalIDs)
        for id in originalIDs.sorted() {
            tap(id)
            selectSubagentPane("Activity")
            XCTAssertTrue(waitForSubagentStatus("Completed", timeout: 20))
            selectSubagentPane("Runs")
            XCTAssertTrue(app.staticTexts["2 assignments"].waitForExistence(timeout: 10))
            snapshot("Concurrent-reused-runs-\(id)")
            back()
        }
        snapshot("Concurrent-retained-final")
        app.terminate(); app.launch()
        tap("Home"); tap("Continue,")
        openConversationSubagents()
        XCTAssertTrue(workers.firstMatch.waitForExistence(timeout: 20))
        XCTAssertEqual(Set(workers.allElementsBoundByIndex.map(\.identifier)), originalIDs,
                       "Relaunch must restore the same retained workers")
        snapshot("Concurrent-restored-after-relaunch")
    }

    /// Read-only navigation to a retained approval example for local inspection.
    func testShowSavedSubagentExample() throws {
        try XCTSkipUnless(ProcessInfo.processInfo.environment["GAIA_SHOW_SUBAGENT_EXAMPLE"] == "1")
        let title = try XCTUnwrap(ProcessInfo.processInfo.environment["GAIA_SUBAGENT_CHAT_TITLE"])
        tap("Chats")
        if app.buttons["Conversation options"].exists { back() }
        let search = app.searchFields.firstMatch
        if !search.exists { app.swipeDown() }
        if search.exists { search.tap(); search.typeText(title) }
        tap(title)
        if ProcessInfo.processInfo.environment["GAIA_SHOW_VOICE_TASK_RESULT"] == "1" {
            let parentID = try XCTUnwrap(ProcessInfo.processInfo.environment["GAIA_SUBAGENT_PARENT_ID"])
            let link = app.buttons["subagents.open.\(parentID)"]
            for _ in 0..<12 where !link.isHittable { app.swipeUp() }
            XCTAssertTrue(link.isHittable, "Workers remain accessible while the voice result is collapsed")
            XCTAssertEqual(app.buttons.matching(identifier: link.identifier).count, 1)
            snapshot("Voice-task-collapsed-workers-visible")
            tap("chat.voice.taskResult")
            for _ in 0..<12 where !link.isHittable { app.swipeUp() }
            XCTAssertTrue(link.isHittable)
            XCTAssertEqual(app.buttons.matching(identifier: link.identifier).count, 1)
            snapshot("Voice-task-expanded-workers-visible")
            let header = app.buttons["chat.voice.taskResult"]
            for _ in 0..<12 where !header.isHittable { app.swipeDown() }
            tap("chat.voice.taskResult")
            for _ in 0..<12 where !link.isHittable { app.swipeUp() }
            link.tap()
            XCTAssertTrue(app.buttons.matching(NSPredicate(format: "identifier BEGINSWITH 'subagents.worker.'")).firstMatch.waitForExistence(timeout: 20))
            back()
            snapshot("Voice-task-cleanup-final")
            return
        }
        if let parentID = ProcessInfo.processInfo.environment["GAIA_SUBAGENT_PARENT_ID"] {
            let link = app.buttons["subagents.open.\(parentID)"]
            for _ in 0..<12 where !link.isHittable { app.swipeUp() }
            XCTAssertTrue(link.isHittable)
            link.tap()
            XCTAssertFalse(app.staticTexts["From selected message"].exists)
        } else {
            openConversationSubagents()
        }
        let workers = app.buttons.matching(NSPredicate(format: "identifier BEGINSWITH 'subagents.worker.'"))
        XCTAssertTrue(workers.firstMatch.waitForExistence(timeout: 20))
        if ProcessInfo.processInfo.environment["GAIA_SHOW_WORKER_DETAILS"] == "1" {
            workers.firstMatch.tap()
            selectSubagentPane("Details")
            tap("Worker instructions")
            snapshot("Worker-instructions-expanded")
            tap("Worker instructions")
            tap("Technical details")
            let identity = app.staticTexts.matching(NSPredicate(format: "label CONTAINS 'Subagent ID'")).firstMatch
            for _ in 0..<4 where !identity.exists { app.swipeUp() }
            XCTAssertTrue(identity.waitForExistence(timeout: 10))
            XCTAssertFalse(app.staticTexts["Context mode"].exists)
            snapshot("Worker-technical-details")
            tap("Technical details")
            snapshot("Worker-details-ready")
            return
        }
        if ProcessInfo.processInfo.environment["GAIA_SHOW_WORKER_ACTIVITY"] == "1" {
            workers.firstMatch.tap()
            selectSubagentPane("All activity")
            let messages = app.descendants(matching: .any).matching(NSPredicate(format:
                "identifier BEGINSWITH 'subagents.message.'"))
            XCTAssertTrue(messages.firstMatch.waitForExistence(timeout: 20))
            XCTAssertFalse(app.staticTexts["subagents.activity.empty"].exists)
            XCTAssertFalse(app.otherElements["subagents.activity.loading"].exists)
            tap("Refresh")
            XCTAssertTrue(messages.firstMatch.exists)
            XCTAssertFalse(app.staticTexts["subagents.activity.empty"].exists)
            snapshot("Worker-activity-loaded-and-refreshed")
            return
        }
        snapshot("Saved-child-approval-example")
    }

    func testSubagentSavedInspector() throws {
        try XCTSkipUnless(ProcessInfo.processInfo.environment["GAIA_SUBAGENT_INSPECT"] == "1")
        if let title = ProcessInfo.processInfo.environment["GAIA_SUBAGENT_CHAT_TITLE"] {
            tap("Chats"); tap(title)
        } else {
            tap("Home"); tap("Continue,")
        }
        let parentID = try XCTUnwrap(ProcessInfo.processInfo.environment["GAIA_SUBAGENT_PARENT_ID"])
        let workerID = try XCTUnwrap(ProcessInfo.processInfo.environment["GAIA_SUBAGENT_WORKER_ID"])
        let link = app.buttons["subagents.open.\(parentID)"]
        XCTAssertTrue(link.waitForExistence(timeout: 30))
        for _ in 0..<12 where !link.isHittable { app.swipeUp() }
        snapshot("Subagent-saved-parent")
        link.tap()
        let worker = app.buttons[workerID]
        XCTAssertTrue(worker.waitForExistence(timeout: 20))
        snapshot("Subagent-saved-overview")
        worker.tap()
        selectSubagentPane("Activity")
        snapshot("Subagent-saved-activity")
        app.swipeUp(); snapshot("Subagent-saved-reports")
        XCTAssertTrue(app.buttons["Details"].isHittable || app.buttons["subagents.pages"].isHittable)
        selectSubagentPane("Details"); tap("Full assignment"); tap("Technical details")
        snapshot("Subagent-saved-context")
        selectSubagentPane("Runs")
        XCTAssertTrue(app.staticTexts["subagents.assignments.count"].waitForExistence(timeout: 10))
        XCTAssertTrue(app.buttons.matching(NSPredicate(format: "identifier BEGINSWITH 'subagents.assignment.'")).firstMatch.exists)
        XCTAssertFalse(app.buttons["subagents.followup.open"].exists)
        selectSubagentPane("All activity")
        tap("subagents.followup.open")
        XCTAssertFalse(app.buttons["Send follow-up"].isEnabled)
        snapshot("Subagent-idle-followup")
        tap("Done"); tap("Worker actions")
        XCTAssertFalse(app.buttons["subagents.stop"].isEnabled)
        snapshot("Subagent-idle-controls")
        tap("subagents.close"); tap("Cancel")
        back(); worker.tap()
        XCTAssertTrue((app.buttons["All activity"].exists && app.buttons["All activity"].isSelected) || app.buttons["subagents.pages"].label.contains("All activity"))
        selectSubagentPane("Activity")
        snapshot("Subagent-returned-activity")
        back(); back()
    }

    /// Existing multi-turn history: filtering, scroll target and unsent draft stay independent.
    func testSubagentContinuousActivityInteractions() throws {
        try XCTSkipUnless(ProcessInfo.processInfo.environment["GAIA_SUBAGENT_INTERACTIONS"] == "1")
        let environment = ProcessInfo.processInfo.environment
        let title = try XCTUnwrap(environment["GAIA_SUBAGENT_CHAT_TITLE"])
        let workerID = try XCTUnwrap(environment["GAIA_SUBAGENT_WORKER_ID"])
        tap("Chats"); tap(title)
        openConversationSubagents()
        XCTAssertTrue(app.buttons[workerID].waitForExistence(timeout: 20))
        XCTAssertEqual(app.buttons.matching(identifier: workerID).count, 1, "The retained worker has one stable entry")
        tap(workerID)
        selectSubagentPane("All activity")
        tap("subagents.followup.open")
        let draft = app.textFields["subagents.followup.text"]
        XCTAssertTrue(draft.waitForExistence(timeout: 5))
        let text = "Unsent inspector draft"
        draft.tap(); draft.typeText(text)
        tap("Done")
        selectSubagentPane("Assignments")
        XCTAssertFalse(app.buttons["subagents.followup.open"].exists)
        let oldest = app.buttons.matching(NSPredicate(format:
            "identifier BEGINSWITH 'subagents.assignment.' AND label CONTAINS 'exactly two'")).firstMatch
        for _ in 0..<12 where !oldest.isHittable { app.swipeUp() }
        XCTAssertTrue(oldest.isHittable)
        oldest.tap()
        XCTAssertTrue(app.buttons["← Back to all activity"].waitForExistence(timeout: 10))
        XCTAssertFalse(app.buttons["subagents.followup.open"].exists)
        snapshot("Continuous-old-assignment-start")
        let highlighted = app.descendants(matching: .any).matching(NSPredicate(format:
            "identifier BEGINSWITH 'subagents.message.' AND value == 'Highlighted assignment'"))
        let cueFinished = NSPredicate { _, _ in highlighted.count == 0 }
        XCTAssertEqual(XCTWaiter.wait(for: [XCTNSPredicateExpectation(predicate: cueFinished, object: nil)], timeout: 5), .completed)
        snapshot("Continuous-old-assignment-highlight-finished")
        // Selecting the same message again must start and finish a fresh navigation cue.
        selectSubagentPane("Assignments")
        for _ in 0..<12 where !oldest.isHittable { app.swipeUp() }
        oldest.tap()
        XCTAssertTrue(app.buttons["← Back to all activity"].waitForExistence(timeout: 10))
        XCTAssertEqual(XCTWaiter.wait(for: [XCTNSPredicateExpectation(predicate: cueFinished, object: nil)], timeout: 5), .completed)
        snapshot("Continuous-repeated-assignment-highlight-finished")
        tap("Latest message")
        let oldResult = app.staticTexts.matching(NSPredicate(format: "label CONTAINS 'recovery time objective'")).firstMatch
        let atOldResult = NSPredicate { _, _ in oldResult.isHittable && oldResult.frame.maxY < self.app.frame.maxY - 30 }
        XCTAssertEqual(XCTWaiter.wait(for: [XCTNSPredicateExpectation(predicate: atOldResult, object: nil)], timeout: 5), .completed,
            "Latest message must target the selected assignment, not a different run")
        snapshot("Continuous-old-assignment-latest")
        XCTAssertFalse(app.staticTexts.matching(NSPredicate(format: "label CONTAINS 'Verify that backup retention settings'")).firstMatch.exists)
        tap("← Back to all activity")
        XCTAssertTrue(app.buttons["subagents.followup.open"].exists)
        tap("subagents.followup.open")
        XCTAssertEqual(draft.value as? String, text)
        draft.tap(); draft.typeText(String(repeating: XCUIKeyboardKey.delete.rawValue, count: text.count))
        tap("Done")
        tap("Latest message")
        let latest = app.staticTexts.matching(NSPredicate(format: "label CONTAINS 'Verify that backup retention settings'")).firstMatch
        XCTAssertTrue(latest.waitForExistence(timeout: 5))
        snapshot("Continuous-all-activity-latest")
        selectSubagentPane("Details")
        tap("Full assignment"); tap("Technical details")
        snapshot("Continuous-worker-details")
        selectSubagentPane("All activity")
        snapshot("Continuous-ready")
        let assignments = [
            ("exactly two database backup checks", "recovery time objective"),
            ("exactly one database restore check", "recent backup"),
            ("exactly one database backup retention check", "Verify that backup retention settings")
        ]
        var assignmentIDs = Set<String>()
        for (index, fixture) in assignments.enumerated() {
            selectSubagentPane("Assignments")
            XCTAssertTrue(app.staticTexts["3 assignments"].waitForExistence(timeout: 10))
            let card = app.buttons.matching(NSPredicate(format:
                "identifier BEGINSWITH 'subagents.assignment.' AND label CONTAINS %@", fixture.0)).firstMatch
            for _ in 0..<12 where !card.isHittable { app.swipeUp() }
            XCTAssertTrue(card.isHittable)
            assignmentIDs.insert(card.identifier)
            card.tap()
            XCTAssertTrue(app.buttons["← Back to all activity"].waitForExistence(timeout: 10))
            XCTAssertFalse(app.buttons["subagents.followup.open"].exists)
            tap("Latest message")
            let result = app.staticTexts.matching(NSPredicate(format: "label CONTAINS %@", fixture.1)).firstMatch
            XCTAssertTrue(result.waitForExistence(timeout: 10))
            XCTAssertEqual(XCTWaiter.wait(for: [XCTNSPredicateExpectation(predicate: cueFinished, object: nil)], timeout: 5), .completed)
            snapshot("Retained-worker-assignment-\(index + 1)")
            tap("← Back to all activity")
            XCTAssertTrue(app.buttons["subagents.followup.open"].exists)
        }
        XCTAssertEqual(assignmentIDs.count, 3, "Each assignment retains its own Run identity")
        back()
        XCTAssertEqual(app.buttons.matching(identifier: workerID).count, 1)
        tap(workerID)
        selectSubagentPane("Assignments")
        XCTAssertTrue(app.staticTexts["3 assignments"].waitForExistence(timeout: 10))
        snapshot("Retained-worker-three-assignments-ready")
    }

    /// Read-only saved-history check; the Mac operator supplies a retained worker fixture.
    func testSubagentConversationWorkerAssignmentHistory() throws {
        try XCTSkipUnless(ProcessInfo.processInfo.environment["GAIA_SUBAGENT_OVERVIEW"] == "1")
        let environment = ProcessInfo.processInfo.environment
        let title = try XCTUnwrap(environment["GAIA_SUBAGENT_CHAT_TITLE"])
        let workerID = try XCTUnwrap(environment["GAIA_SUBAGENT_WORKER_ID"])
        let oldRunID = try XCTUnwrap(environment["GAIA_SUBAGENT_OLD_RUN_ID"])
        tap("Chats"); tap(title)
        tap("Conversation options"); tap("Subagents")
        let identifier = workerID.hasPrefix("subagents.worker.") ? workerID : "subagents.worker.\(workerID)"
        let workers = app.buttons.matching(identifier: identifier)
        XCTAssertTrue(workers.firstMatch.waitForExistence(timeout: 20))
        XCTAssertEqual(workers.count, 1, "One conversation card per stable worker")
        snapshot("Subagent-conversation-single-worker")
        workers.firstMatch.tap()
        selectSubagentPane("Runs")
        let assignment = app.buttons["subagents.assignment.\(oldRunID)"]
        for _ in 0..<12 where !assignment.isHittable { app.swipeUp() }
        XCTAssertTrue(assignment.exists, "Historical assignment keeps its exact child Run identity")
        assignment.tap()
        XCTAssertTrue(app.buttons["← Back to all activity"].waitForExistence(timeout: 10))
        XCTAssertFalse(app.buttons["subagents.followup.open"].exists)
        if let expected = environment["GAIA_SUBAGENT_OLD_INSTRUCTION"] {
            XCTAssertTrue(app.staticTexts.matching(NSPredicate(format: "label CONTAINS %@", expected)).firstMatch.exists)
        }
        if let expected = environment["GAIA_SUBAGENT_OLD_RESULT"] {
            let result = app.staticTexts.matching(NSPredicate(format: "label CONTAINS %@", expected)).firstMatch
            for _ in 0..<12 where !result.isHittable { app.swipeUp() }
            XCTAssertTrue(result.exists)
        }
        snapshot("Subagent-selected-assignment")
        tap("← Back to all activity")
        XCTAssertFalse(app.buttons["← Back to all activity"].exists)
        snapshot("Subagent-returned-all-activity")
        back(); back()
    }

    /// The signed-in review library must include the named image on its first page.
    /// Opening a draft must never submit a render.
    func testLibraryImageOpensVideoDraft() throws {
        guard let title = ProcessInfo.processInfo.environment["GAIA_UI_VIDEO_SEED"], !title.isEmpty else {
            throw XCTSkip("Set a saved QA image title to check the video shortcut")
        }
        tap("Create")
        tap("Media Library")
        let image = app.buttons.matching(NSPredicate(format: "identifier BEGINSWITH 'media.item.' AND label BEGINSWITH %@", title)).firstMatch
        XCTAssertTrue(image.waitForExistence(timeout: 15))
        image.tap()
        let shortcut = app.buttons["Use in video"]
        XCTAssertTrue(shortcut.waitForExistence(timeout: 8))
        shortcut.tap()
        let remove = app.buttons["Remove " + title]
        XCTAssertTrue(remove.waitForExistence(timeout: 8), "The selected reference must survive presentation of the new sheet.")
        XCTAssertFalse(app.buttons["Generate"].firstMatch.isEnabled, "Wait for the user's prompt")
        #if compiler(>=6.4)
        if #available(iOS 27.0, *) {
            let service = XCUIDevice.shared.voiceOverService
            try service.enable()
            defer { try? service.disable() }
            remove.tap()
            let speech = try service.currentSpeech().utterance
            XCTAssertTrue(speech.contains("Remove") && speech.contains(title), "Speak the action and the reference name")
        }
        #endif
        tap("Close")
    }

    func testSubagentVoiceOverNavigation() throws {
        try XCTSkipUnless(ProcessInfo.processInfo.environment["GAIA_SUBAGENT_VOICEOVER"] == "1")
        #if compiler(>=6.4)
        guard #available(iOS 27.0, *) else { throw XCTSkip("Requires iOS 27 VoiceOver automation") }
        let title = try XCTUnwrap(ProcessInfo.processInfo.environment["GAIA_SUBAGENT_CHAT_TITLE"])
        let workerID = try XCTUnwrap(ProcessInfo.processInfo.environment["GAIA_SUBAGENT_WORKER_ID"])
        tap("Chats"); tap(title); openConversationSubagents()
        let worker = app.buttons[workerID]
        XCTAssertTrue(worker.waitForExistence(timeout: 20)); worker.tap()
        let status = app.buttons["subagents.worker.status"]
        XCTAssertTrue(status.waitForExistence(timeout: 20))
        let service = XCUIDevice.shared.voiceOverService
        try service.enable()
        addTeardownBlock { try? service.disable() }
        status.tap()
        var speech = [try service.currentSpeech().utterance]
        XCTAssertTrue(speech[0].contains("Completed"), "Worker state must be spoken")
        for _ in 0..<12 { speech.append(try service.moveForward().utterance) }
        let report = XCTAttachment(string: speech.joined(separator: "\n"))
        report.name = "Subagent-VoiceOver-navigation"; report.lifetime = .keepAlways; add(report)
        XCTAssertTrue(speech.contains { $0.contains("Latest message") })
        XCTAssertTrue(speech.contains { $0.contains("Review 1023") || $0.contains("backup") }, "VoiceOver must reach transcript content")
        snapshot("Subagent-VoiceOver-focus")
        try service.disable()
        selectSubagentPane("Assignments")
        XCTAssertTrue(app.staticTexts["3 assignments"].waitForExistence(timeout: 15))
        try service.enable()
        let card = app.buttons.matching(NSPredicate(format: "identifier BEGINSWITH 'subagents.assignment.'")).firstMatch
        card.tap()
        let assignment = try service.currentSpeech().utterance
        let evidence = XCTAttachment(string: assignment)
        evidence.name = "Subagent-VoiceOver-assignment"; evidence.lifetime = .keepAlways; add(evidence)
        XCTAssertTrue(assignment.contains("Review 1023"), "Assignment must announce its instruction, which identifies this card")
        try service.disable()
        #else
        throw XCTSkip("Requires Xcode 27")
        #endif
    }

    func testStandaloneSubagentSetupLayout() throws {
        try XCTSkipUnless(ProcessInfo.processInfo.environment["GAIA_VOICE_SETUP"] == "1")
        tap("Voice"); tap("Voice Call")
        tap("Model")
        let live = app.buttons.matching(NSPredicate(format: "label CONTAINS[c] 'GPT-Live'")).firstMatch
        for _ in 0..<8 where !live.exists || !live.isHittable { app.swipeUp() }
        snapshot("Standalone-setup-model-menu")
        XCTAssertTrue(live.waitForExistence(timeout: 10)); live.tap()
        if ProcessInfo.processInfo.environment["GAIA_UI_LANDSCAPE"] == "1" {
            XCUIDevice.shared.orientation = .landscapeLeft
            let landscape = NSPredicate { _, _ in self.app.frame.width > self.app.frame.height }
            XCTAssertEqual(XCTWaiter.wait(for: [XCTNSPredicateExpectation(predicate: landscape, object: nil)], timeout: 10), .completed)
        }
        let start = app.buttons["Start conversation"]
        XCTAssertTrue(start.isHittable)
        XCTAssertLessThan(start.frame.maxY, app.frame.maxY)
        let delegation = delegationControl("voice.call.delegation")
        XCTAssertTrue(delegation.waitForExistence(timeout: 10))
        XCTAssertEqual(standardDelegation(delegation), false)
        for _ in 0..<10 where !delegation.isHittable || delegation.frame.maxY > start.frame.minY {
            app.scrollViews.firstMatch.swipeUp()
        }
        setStandardDelegation(delegation)
        snapshot("Standalone-setup-enabled")
        for _ in 0..<6 where !app.buttons["Start conversation"].isHittable { app.swipeUp() }
        XCTAssertTrue(app.buttons["Start conversation"].isEnabled)
        snapshot("Standalone-setup-start-visible")
        for _ in 0..<10 where !app.buttons.matching(NSPredicate(format: "label BEGINSWITH 'Model'")).firstMatch.isHittable {
            let scroll = app.scrollViews.firstMatch
            scroll.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.25))
                .press(forDuration: 0.1, thenDragTo: scroll.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.85)))
        }
        snapshot("Standalone-setup-return-to-model")
        tap("Model")
        let realtime = app.buttons.matching(NSPredicate(format: "label CONTAINS[c] 'Realtime-2.1'")).firstMatch
        for _ in 0..<8 where !realtime.exists || !realtime.isHittable { app.swipeUp() }
        XCTAssertTrue(realtime.waitForExistence(timeout: 10)); realtime.tap()
        XCTAssertFalse(delegation.exists, "Legacy Realtime must keep its existing setup")
        snapshot("Standalone-setup-realtime")
        tap("Model")
        for _ in 0..<8 where !live.exists || !live.isHittable { app.swipeUp() }
        XCTAssertTrue(live.waitForExistence(timeout: 10)); live.tap()
        XCTAssertTrue(delegation.waitForExistence(timeout: 10))
        XCTAssertEqual(standardDelegation(delegation), true, "Switching models should preserve the draft choice")
        snapshot("Standalone-setup-choice-retained")
    }

    func testSubagentLiveCallInspection() throws {
        try XCTSkipUnless(ProcessInfo.processInfo.environment["GAIA_SUBAGENT_CALL"] == "1")
        let endWhileWorking = ProcessInfo.processInfo.environment["GAIA_SUBAGENT_END_PENDING"] == "1"
        let standalone = ProcessInfo.processInfo.environment["GAIA_SUBAGENT_CALL_STANDALONE"] == "1"
        if standalone {
            tap("Voice"); tap("Voice Call")
        } else if let title = ProcessInfo.processInfo.environment["GAIA_SUBAGENT_CALL_CHAT_TITLE"] {
            tap("Chats"); tap(title)
        } else {
            tap("Home"); tap("Continue,")
        }
        if !standalone { tap("Voice options") }
        snapshot("Subagent-voice-options")
        tap("Model")
        snapshot("Subagent-voice-models")
        let live = app.buttons.matching(NSPredicate(format: "label CONTAINS[c] 'GPT-Live'")).firstMatch
        XCTAssertTrue(live.waitForExistence(timeout: 10))
        live.tap()
        if standalone {
            let delegation = delegationControl("voice.call.delegation")
            XCTAssertTrue(delegation.waitForExistence(timeout: 10))
            XCTAssertEqual(standardDelegation(delegation), false, "New calls must not silently opt into delegation")
            for _ in 0..<4 where !delegation.isHittable { app.swipeUp() }
            setStandardDelegation(delegation)
            snapshot("Standalone-subagents-enabled")
            tap("voice.call.taskModel")
            let taskModel = app.buttons.matching(NSPredicate(format: "identifier BEGINSWITH 'voice.call.taskModel.choice.' AND identifier CONTAINS[c] 'gpt-6.1-sol'")).firstMatch
            XCTAssertTrue(taskModel.waitForExistence(timeout: 20))
            taskModel.tap()
            XCTAssertEqual(standardDelegation(delegation), true)
            for _ in 0..<5 where !app.buttons["Start conversation"].isHittable { app.swipeUp() }
        }
        tap("Start conversation")
        let entry = app.buttons["voice.call.details"]
        XCTAssertTrue(entry.waitForExistence(timeout: 60))
        entry.tap()
        let end = app.buttons["voice.details.end"]
        // XCTest aborts on an assertion without unwinding Swift defer blocks.
        // Register cleanup before any call assertions so a failed test releases its connection.
        let callApp = app!
        addTeardownBlock { callApp.terminate() }
        let mic = app.buttons["voice.details.microphone"]
        XCTAssertTrue(mic.waitForExistence(timeout: 60))
        let active = NSPredicate { _, _ in mic.isEnabled }
        XCTAssertEqual(XCTWaiter.wait(for: [XCTNSPredicateExpectation(predicate: active, object: nil)], timeout: 60), .completed)
        if mic.value as? String != "Muted" { mic.tap() }
        let output = app.buttons["voice.details.output"]
        if output.value as? String != "Muted" { output.tap() }
        snapshot("Subagent-live-active-muted")
        if ProcessInfo.processInfo.environment["GAIA_SUBAGENT_CALL_EXISTING"] == "1" {
            tap("Done")
            if let parent = ProcessInfo.processInfo.environment["GAIA_SUBAGENT_CALL_PARENT"] {
                tap("subagents.open.\(parent)")
            } else {
                openConversationSubagents()
            }
            let saved = app.buttons.matching(NSPredicate(format: "identifier BEGINSWITH 'subagents.worker.'")).firstMatch
            XCTAssertTrue(saved.waitForExistence(timeout: 20)); saved.tap()
            selectSubagentPane("All activity")
            let latest = app.buttons["Latest message"]
            XCTAssertTrue(latest.waitForExistence(timeout: 15))
            let loaded = NSPredicate { _, _ in latest.isEnabled }
            XCTAssertEqual(XCTWaiter.wait(for: [XCTNSPredicateExpectation(predicate: loaded, object: nil)], timeout: 20), .completed)
            latest.tap()
            // SwiftUI propagates the transcript-row identifier to its child controls.
            let audio = app.buttons.matching(NSPredicate(format: "label == 'Read Aloud'")).firstMatch
            XCTAssertTrue(audio.waitForExistence(timeout: 10))
            XCTAssertFalse(audio.isEnabled, "Transcript playback must not take audio ownership from a live call")
            snapshot("Subagent-live-transcript-audio-guard")
            selectSubagentPane("Details")
            snapshot("Subagent-live-menu-inspection")
            back(); back()
            tap("voice.call.details")
            XCTAssertTrue(end.waitForExistence(timeout: 10)); XCTAssertTrue(end.isEnabled)
            XCTAssertTrue(app.staticTexts["Microphone muted"].exists)
            snapshot("Subagent-live-menu-returned-active")
            end.tap()
            XCTAssertTrue(app.staticTexts["Call ended"].waitForExistence(timeout: 20))
            tap("Done")
            return
        }
        tap("Conversation"); tap("Send text or images")
        let message = app.textFields["voice.details.message"]
        XCTAssertTrue(message.waitForExistence(timeout: 10))
        let prompt = endWhileWorking
            ? "Spawn one subagent named Ocean writer. It must subagent_report START, write 1500 words about oceans, then subagent_report DONE. Publish subagent_update, wait for its result, and retain it. Do not write the essay yourself."
            : "Delegate Calculator to find 21*23. Have it subagent_report; publish subagent_update and wait for its result. Retain it."
        message.tap(); message.typeText(prompt)
        XCTAssertEqual(message.value as? String, prompt)
        if app.buttons["voice.keyboard.hide"].exists { tap("voice.keyboard.hide") }
        let send = app.buttons["voice.details.send"]
        for _ in 0..<5 where !send.isHittable || send.frame.maxY > app.buttons["voice.details.end"].frame.minY { app.swipeUp() }
        XCTAssertTrue(send.isEnabled)
        send.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5)).tap()
        let delivered = NSPredicate { _, _ in (message.value as? String) != prompt }
        XCTAssertEqual(XCTWaiter.wait(for: [XCTNSPredicateExpectation(predicate: delivered, object: nil)], timeout: 30), .completed, "Typed input must be acknowledged before waiting for a delegated task")
        snapshot("Subagent-live-text-delivered")
        if app.buttons["voice.keyboard.hide"].exists { tap("voice.keyboard.hide") }
        let activityPane = app.segmentedControls["voice.details.pages"].buttons["Run activity"]
        activityPane.press(forDuration: 0.15)
        if !activityPane.isSelected { activityPane.press(forDuration: 0.15) }
        XCTAssertTrue(activityPane.isSelected)
        snapshot("Subagent-live-activity-selected")
        let links = app.buttons.matching(NSPredicate(format: "identifier BEGINSWITH 'subagents.open.'"))
        let hasVisibleWorker = NSPredicate { _, _ in links.allElementsBoundByIndex.contains { $0.isHittable } }
        let workerAppeared = XCTWaiter.wait(for: [XCTNSPredicateExpectation(predicate: hasVisibleWorker, object: nil)], timeout: 180)
        if workerAppeared != .completed {
            let task = app.buttons.matching(NSPredicate(format: "identifier BEGINSWITH 'voice.activity.task.'")).firstMatch
            if task.exists { task.tap(); snapshot("Subagent-live-task-without-worker") }
        }
        XCTAssertEqual(workerAppeared, .completed)
        snapshot("Subagent-live-task")
        try XCTUnwrap(links.allElementsBoundByIndex.first { $0.isHittable }).tap()
        let worker = app.buttons.matching(NSPredicate(format: "identifier BEGINSWITH 'subagents.worker.'")).firstMatch
        XCTAssertTrue(worker.waitForExistence(timeout: 30))
        let workerID = worker.identifier
        worker.tap()
        if endWhileWorking {
            let activeStatus = app.buttons["subagents.worker.status"]
            let isActive = NSPredicate(format: "value IN %@", ["Working", "Queued"])
            XCTAssertEqual(XCTWaiter.wait(for: [XCTNSPredicateExpectation(predicate: isActive, object: activeStatus)], timeout: 10), .completed, "Need unfinished work to qualify End Call recovery")
            snapshot("Subagent-live-unfinished-worker")
            back(); back()
            let workingTask = app.buttons.matching(NSPredicate(format:
                "identifier BEGINSWITH 'voice.activity.task.' AND label CONTAINS 'Working'")).firstMatch
            XCTAssertTrue(workingTask.exists, "The accepted parent task must still be working immediately before End Call")
            snapshot("Subagent-live-working-before-end")
            end.tap()
            XCTAssertTrue(app.staticTexts["Call ended"].waitForExistence(timeout: 30))
            try XCTUnwrap(links.allElementsBoundByIndex.first { $0.isHittable }).tap()
            XCTAssertTrue(worker.waitForExistence(timeout: 30)); worker.tap()
        }
        XCTAssertTrue(waitForSubagentStatus("Completed", timeout: 120))
        selectSubagentPane("Details")
        snapshot("Subagent-live-context-selected")
        tap("Technical details")
        snapshot("Subagent-live-inspection")
        back(); back()
        if !endWhileWorking {
            XCTAssertTrue(end.isEnabled)
            XCTAssertTrue(app.staticTexts["Microphone muted"].exists)
            snapshot("Subagent-live-returned-active")
            end.tap()
        }
        XCTAssertTrue(app.staticTexts["Call ended"].waitForExistence(timeout: 30))
        snapshot("Subagent-live-ended")
        tap("Done")
        snapshot("Subagent-live-saved-chat")
        if standalone {
            app.terminate(); app.launch()
            tap("Home"); tap("Continue,")
            openConversationSubagents()
            XCTAssertTrue(app.buttons[workerID].waitForExistence(timeout: 30), "The standalone worker must survive reopening the saved conversation")
            app.buttons[workerID].tap()
            XCTAssertTrue(waitForSubagentStatus("Completed", timeout: 30))
            snapshot("Standalone-worker-restored-from-chat")
            back(); back()
            tap("Conversation options"); tap("Chat settings")
            let savedPolicy = delegationControl()
            for _ in 0..<5 where !savedPolicy.isHittable { app.swipeUp() }
            XCTAssertEqual(standardDelegation(savedPolicy), true, "The standalone opt-in belongs to the saved conversation")
            snapshot("Standalone-delegation-persisted")
            tap("Close")
        }
    }

    func testStandaloneSavedDelegation() throws {
        try XCTSkipUnless(ProcessInfo.processInfo.environment["GAIA_STANDALONE_SAVED"] == "1")
        let workerID = try XCTUnwrap(ProcessInfo.processInfo.environment["GAIA_SUBAGENT_WORKER_ID"])
        tap("Home"); tap("Continue,")
        openConversationSubagents()
        XCTAssertTrue(app.buttons[workerID].waitForExistence(timeout: 30))
        app.buttons[workerID].tap()
        XCTAssertTrue(waitForSubagentStatus("Completed", timeout: 30))
        snapshot("Standalone-saved-worker-confirmed")
        back(); back()
        tap("Conversation options"); tap("Chat settings")
        let policy = delegationControl()
        XCTAssertTrue(policy.waitForExistence(timeout: 15))
        XCTAssertEqual(standardDelegation(policy), true)
        snapshot("Standalone-saved-policy-confirmed")
        tap("Close")
        XCTAssertTrue(app.buttons["Conversation options"].waitForExistence(timeout: 10))
    }

    func testSubagentSavedCallInspector() throws {
        try XCTSkipUnless(ProcessInfo.processInfo.environment["GAIA_SUBAGENT_SAVED_CALL"] == "1")
        let title = try XCTUnwrap(ProcessInfo.processInfo.environment["GAIA_SUBAGENT_CHAT_TITLE"])
        let parent = try XCTUnwrap(ProcessInfo.processInfo.environment["GAIA_SUBAGENT_PARENT_ID"])
        let worker = try XCTUnwrap(ProcessInfo.processInfo.environment["GAIA_SUBAGENT_WORKER_ID"])
        tap("Chats"); tap(title); tap("Call history")
        let call = app.buttons.matching(NSPredicate(format: "identifier BEGINSWITH 'voice.history.session.'")).firstMatch
        XCTAssertTrue(call.waitForExistence(timeout: 30)); call.tap()
        XCTAssertTrue(app.staticTexts["Call ended"].waitForExistence(timeout: 30))
        tap("Activity")
        let link = app.buttons.matching(identifier: "subagents.open.\(parent)").firstMatch
        XCTAssertTrue(link.waitForExistence(timeout: 30))
        snapshot("Subagent-saved-call-activity")
        tap("subagents.open.\(parent)")
        XCTAssertTrue(app.buttons[worker].waitForExistence(timeout: 20)); app.buttons[worker].tap()
        selectSubagentPane("Activity"); snapshot("Subagent-saved-call-worker")
        selectSubagentPane("Details"); tap("Technical details"); snapshot("Subagent-saved-call-context")
        back(); back()
        XCTAssertTrue(app.staticTexts["Call ended"].exists)
        snapshot("Subagent-saved-call-returned")
        tap("Done"); tap("Done")
    }

    func testSubagentAssistantPolicy() throws {
        try XCTSkipUnless(ProcessInfo.processInfo.environment["GAIA_SUBAGENT_ASSISTANT_POLICY"] == "1")
        let expectsNullRejection = ProcessInfo.processInfo.environment["GAIA_SUBAGENT_EXPECT_NULL_REJECTION"] == "1"
        let existingName = ProcessInfo.processInfo.environment["GAIA_SUBAGENT_ASSISTANT_NAME"]
        let name = existingName ?? "Subagent policy " + String(UUID().uuidString.prefix(6))
        let assistantAllow = delegationControl("assistant.delegation")
        let allow = delegationControl()
        if existingName == nil {
            tap("Create"); tap("Assistants"); tap("Create assistant")
            app.textFields["Name"].tap(); app.textFields["Name"].typeText(name + "\n")
            XCTAssertFalse(app.navigationBars["Create Assistant"].buttons["Create"].isEnabled)
            let instructions = app.textFields["What should this assistant optimize for?"].firstMatch
            instructions.tap(); instructions.typeText("Follow the user request. Keep replies brief.")
            app.collectionViews.firstMatch.swipeUp()
            for _ in 0..<8 {
                let keyboardTop = app.keyboards.firstMatch.exists ? app.keyboards.firstMatch.frame.minY : app.frame.maxY
                if assistantAllow.exists && assistantAllow.frame.maxY < keyboardTop && assistantAllow.isHittable { break }
                app.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5)).press(forDuration: 0.1, thenDragTo: app.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.25)))
            }
            snapshot("Subagent-assistant-create")
            XCTAssertTrue(assistantAllow.exists)
            setStandardDelegation(assistantAllow)
            app.navigationBars["Create Assistant"].buttons["Create"].press(forDuration: 0.15)
            XCTAssertTrue(app.buttons.matching(NSPredicate(format: "label CONTAINS %@", name)).firstMatch.waitForExistence(timeout: 20))
        } else {
            tap("Create"); tap("Assistants")
        }
        tap(name)
        snapshot("Policy-assistant-detail")
        for inherited in [true, false] {
            for _ in 0..<8 where !assistantAllow.exists { app.swipeUp() }
            XCTAssertTrue(assistantAllow.waitForExistence(timeout: 10))
            setStandardDelegation(assistantAllow, enabled: inherited)
            snapshot("Subagent-assistant-saved-\(inherited)")
            tap("Start Chat"); tap("Conversation options"); tap("Chat settings")
            XCTAssertTrue(app.staticTexts["New assistant chats use the assistant’s saved delegation setting."].exists)
            tap("Done")
            let composer = app.textFields["Ask GAIA"].firstMatch
            composer.tap(); composer.typeText("Do not use any tools. Reply exactly POLICY_OK.")
            tap("chat.composer.send")
            XCTAssertTrue(app.staticTexts["POLICY_OK"].firstMatch.waitForExistence(timeout: 120))
            let finished = NSPredicate { _, _ in !self.app.buttons["chat.composer.stop"].firstMatch.exists }
            XCTAssertEqual(XCTWaiter.wait(for: [XCTNSPredicateExpectation(predicate: finished, object: nil)], timeout: 120), .completed)
            tap("Conversation options"); tap("Chat settings")
            XCTAssertTrue(allow.waitForExistence(timeout: 15))
            for _ in 0..<8 {
                if allow.isHittable && allow.frame.maxY < app.frame.maxY - 180 { break }
                app.swipeUp()
            }
            XCTAssertEqual(standardDelegation(allow), inherited)
            // Creation snapshots the assistant policy on the backend; explicitly clear it to inherit.
            XCTAssertTrue(app.staticTexts["Overrides the assistant setting."].waitForExistence(timeout: 15))
            tap("Use assistant setting")
            if expectsNullRejection {
                XCTAssertTrue(app.staticTexts["Save was not confirmed. The displayed current value was recovered from GAIA."].waitForExistence(timeout: 15))
                XCTAssertEqual(standardDelegation(allow), inherited)
                snapshot("Subagent-policy-null-rejected-\(inherited)")
            } else {
                XCTAssertTrue(app.staticTexts["Inherits the assistant setting."].waitForExistence(timeout: 15))
                snapshot("Subagent-policy-inherited-\(inherited)")
                tap("Close"); tap("Conversation options"); tap("Chat settings")
                for _ in 0..<8 {
                    if allow.isHittable && allow.frame.maxY < app.frame.maxY - 180 { break }
                    app.swipeUp()
                }
                XCTAssertTrue(app.staticTexts["Inherits the assistant setting."].waitForExistence(timeout: 15))
                XCTAssertEqual(standardDelegation(allow), inherited)
                XCTAssertFalse(app.buttons["Use assistant setting"].exists)
                snapshot("Subagent-policy-inherited-reopened-\(inherited)")
            }
            if inherited {
                setStandardDelegation(allow, enabled: false)
                XCTAssertTrue(app.buttons["Use assistant setting"].waitForExistence(timeout: 15))
                tap("Close"); tap("Conversation options"); tap("Chat settings")
                for _ in 0..<8 where !allow.isHittable { app.swipeUp() }
                XCTAssertEqual(standardDelegation(allow), false)
                for _ in 0..<8 where !app.buttons["Use assistant setting"].exists { app.swipeUp() }
                XCTAssertTrue(app.buttons["Use assistant setting"].waitForExistence(timeout: 10))
                snapshot("Subagent-policy-override-reopened")
                if !expectsNullRejection {
                    tap("Use assistant setting")
                    XCTAssertTrue(app.staticTexts["Inherits the assistant setting."].waitForExistence(timeout: 15))
                    XCTAssertEqual(standardDelegation(allow), true)
                }
            }
            tap("Close"); back(); tap(name)
        }
        // Leave the dedicated test assistant with delegation enabled for manual review.
        setStandardDelegation(assistantAllow)
        snapshot("Subagent-assistant-policy-restored")
        back(); tap("Home")
    }

    func testSubagentChildApprovals() throws {
        try XCTSkipUnless(ProcessInfo.processInfo.environment["GAIA_SUBAGENT_APPROVAL"] == "1")
        let search = app.searchFields.firstMatch
        let calculator = app.switches.matching(NSPredicate(format: "label CONTAINS[c] 'calculator'")).firstMatch
        let resumeParent = ProcessInfo.processInfo.environment["GAIA_SUBAGENT_APPROVAL_RESUME_PARENT"]
        var wasEnabled = false
        if resumeParent == nil {
            tap("More"); tap("Settings"); tap("settings.default.model")
            let sol = app.buttons.matching(NSPredicate(format: "label CONTAINS[c] '6.1' AND label CONTAINS[c] 'sol'")).firstMatch
            XCTAssertTrue(sol.waitForExistence(timeout: 20))
            for _ in 0..<15 where !sol.isHittable { app.swipeUp() }
            sol.tap(); Thread.sleep(forTimeInterval: 1)
            if app.buttons["Done"].exists { tap("Done") }
            tap("Enabled Tools")
            if !search.waitForExistence(timeout: 3) { app.swipeDown() }
            snapshot("Subagent-tools-search")
            XCTAssertTrue(search.waitForExistence(timeout: 10))
            search.tap(); search.typeText("approval")
            snapshot("Subagent-approval-tools")
            try XCTSkipUnless(calculator.waitForExistence(timeout: 10), "Candidate needs a harmless approval calculator")
            let toolName = calculator.label
            wasEnabled = ProcessInfo.processInfo.environment["GAIA_SUBAGENT_CALCULATOR_ORIGINAL"]
                .map { $0 == "1" } ?? (calculator.value as? String == "1")
            if calculator.value as? String != "1" { calculator.coordinate(withNormalizedOffset: CGVector(dx: 0.93, dy: 0.5)).tap() }
            if app.buttons["close"].firstMatch.isHittable { app.buttons["close"].firstMatch.tap() }
            else if app.buttons["Cancel"].isHittable { tap("Cancel") }
            tap("Done"); tap("Home"); tap("New chat"); tap("Conversation options"); tap("Chat settings")
            setStandardDelegation(delegationControl())
            tap("Done")
            let composer = app.textFields["Ask GAIA"].firstMatch
            composer.tap()
            composer.typeText("Spawn two workers. Each must call \(toolName): A 2+3, B 7+8. Wait for approvals. Retain both; publish subagent_update.")
            tap("chat.composer.send")
        } else {
            // Resume the same two pending requests after a transport/decoding repair.
            // The acceptance run enabled the calculator from its original disabled state.
            tap("Home"); tap("Continue,")
        }
        openConversationSubagents()
        let workers = app.buttons.matching(NSPredicate(
            format: "identifier BEGINSWITH 'subagents.worker.' AND label CONTAINS[c] 'approval_required_calculator'"))
        let both = NSPredicate { _, _ in workers.count == 2 }
        XCTAssertEqual(XCTWaiter.wait(for: [XCTNSPredicateExpectation(predicate: both, object: nil)], timeout: 120), .completed)
        snapshot("Subagent-two-workers")
        let ids = workers.allElementsBoundByIndex.map(\.identifier)
        for (index, id) in ids.enumerated() {
            app.buttons[id].tap(); selectSubagentPane("Activity")
            let decisionTitle = index == 0 ? "Approve" : "Reject"
            let decision = app.buttons[decisionTitle].firstMatch
            XCTAssertTrue(decision.waitForExistence(timeout: 120))
            for _ in 0..<8 where !decision.isHittable { app.swipeUp() }
            // Parent/worker polling must not replace the retained approval observer.
            Thread.sleep(forTimeInterval: 4)
            XCTAssertTrue(decision.exists)
            snapshot("Subagent-child-approval-\(index)")
            if index == 0, ProcessInfo.processInfo.environment["GAIA_SUBAGENT_QUEUE_STOP"] == "1" {
                selectSubagentPane("All activity")
                tap("subagents.followup.open")
                let instruction = app.textFields["subagents.followup.text"]
                XCTAssertTrue(instruction.exists)
                instruction.tap(); instruction.typeText("Do not call tools. Report FOLLOWUP_OK, then finish.")
                tap("Send follow-up")
                XCTAssertTrue(app.buttons["subagents.followup.open"].waitForExistence(timeout: 30))
                selectSubagentPane("Runs")
                let queued = NSPredicate { _, _ in self.app.staticTexts["2 assignments"].exists }
                XCTAssertEqual(XCTWaiter.wait(for: [XCTNSPredicateExpectation(predicate: queued, object: nil)], timeout: 30), .completed)
                snapshot("Subagent-queued-followup")
                selectSubagentPane("All activity")
                tap("Worker actions"); tap("subagents.stop")
                selectSubagentPane("Assignments")
                let cancelled = app.buttons.matching(NSPredicate(format:
                    "identifier BEGINSWITH 'subagents.assignment.' AND label CONTAINS 'Cancelled'")).firstMatch
                XCTAssertTrue(cancelled.waitForExistence(timeout: 30))
                snapshot("Subagent-current-turn-cancelled")
                selectSubagentPane("All activity")
                back()
                continue
            }
            decision.tap()
            back(); app.buttons[id].tap()
            XCTAssertFalse(app.buttons[decisionTitle].isHittable, "Acknowledged decision must not be offered again")
            snapshot("Subagent-child-decided-\(index)")
            back()
        }
        back()
        let finished = NSPredicate { _, _ in !self.app.buttons["chat.composer.stop"].firstMatch.exists }
        XCTAssertEqual(XCTWaiter.wait(for: [XCTNSPredicateExpectation(predicate: finished, object: nil)], timeout: 120), .completed)
        snapshot("Subagent-approval-parent-finished")
        openConversationSubagents()
        for id in ids {
            app.buttons[id].tap()
            tap("Worker actions")
            let close = app.buttons["subagents.close"]
            XCTAssertTrue(close.isEnabled)
            close.tap()
            app.buttons.matching(NSPredicate(format: "label == 'Close subagent' AND identifier != 'subagents.close'")).firstMatch.tap()
            XCTAssertTrue(waitForSubagentStatus("Closed", timeout: 30))
            snapshot("Subagent-closed-\(id)")
            back()
        }
        app.terminate(); app.launch()
        tap("More"); tap("Settings"); tap("Enabled Tools")
        search.tap(); search.typeText("approval")
        if !wasEnabled && calculator.value as? String == "1" { calculator.coordinate(withNormalizedOffset: CGVector(dx: 0.93, dy: 0.5)).tap() }
        if app.buttons["close"].firstMatch.isHittable { app.buttons["close"].firstMatch.tap() }
        else if app.buttons["Cancel"].isHittable { tap("Cancel") }
        tap("Done"); tap("Home")
    }

    func testSubagentRestoreApprovalPreference() throws {
        try XCTSkipUnless(ProcessInfo.processInfo.environment["GAIA_SUBAGENT_RESTORE_CALCULATOR"] == "1")
        // Only opt in after a run that enabled this dedicated fixture from its disabled state.
        tap("More"); tap("Settings"); tap("Enabled Tools")
        let search = app.searchFields.firstMatch
        XCTAssertTrue(search.waitForExistence(timeout: 10))
        search.tap(); search.typeText("approval")
        let calculator = app.switches.matching(NSPredicate(format: "label CONTAINS[c] 'calculator'")).firstMatch
        XCTAssertTrue(calculator.waitForExistence(timeout: 10))
        if calculator.value as? String == "1" {
            calculator.coordinate(withNormalizedOffset: CGVector(dx: 0.93, dy: 0.5)).tap()
        }
        XCTAssertEqual(calculator.value as? String, "0")
        snapshot("Subagent-calculator-restored")
        if app.buttons["close"].firstMatch.isHittable { app.buttons["close"].firstMatch.tap() }
        tap("Done"); tap("Home")
    }

    func testSavedSourceHistoryAcrossRelaunch() throws {
        guard let key = ProcessInfo.processInfo.environment["GAIA_SOURCE_CHAT"] else { throw XCTSkip("Requires a saved Sources conversation") }
        let link = try XCTUnwrap(URL(string: "gaiaai://app/conversations/\(key)"))
        func openAndRead() throws -> [String] {
            app.open(link)
            let more = app.buttons.matching(identifier: "chat.message.more")
            XCTAssertTrue(more.firstMatch.waitForExistence(timeout: 20))
            for menu in more.allElementsBoundByIndex.reversed() where menu.isHittable {
                menu.tap()
                if app.buttons["View sources"].waitForExistence(timeout: 2) {
                    app.buttons["View sources"].tap()
                    XCTAssertTrue(app.navigationBars["Sources"].waitForExistence(timeout: 5))
                    let rows = app.descendants(matching: .any).matching(identifier: "saved-source-link")
                    XCTAssertTrue(rows.firstMatch.waitForExistence(timeout: 5))
                    let labels = rows.allElementsBoundByIndex.map(\.label)
                    XCTAssertFalse(labels.isEmpty)
                    XCTAssertEqual(Set(labels).count, labels.count)
                    return labels
                }
                app.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.9)).tap()
            }
            XCTFail("No visible saved response offers its sources")
            return []
        }
        let before = try openAndRead()
        app.buttons["Close"].tap()
        XCTAssertTrue(app.buttons["chat.message.more"].firstMatch.exists)
        app.terminate()
        app.launch()
        XCTAssertTrue(waitForRootNavigation())
        XCTAssertEqual(try openAndRead(), before)
        let shot = XCTAttachment(screenshot: XCUIScreen.main.screenshot())
        shot.name = "Saved sources after relaunch"
        shot.lifetime = .keepAlways
        add(shot)
        app.buttons["Close"].tap()
    }

    func testRunStatusLiveLifecycle() throws {
        try XCTSkipUnless(ProcessInfo.processInfo.environment["GAIA_RUN_STATUS_LIVE"] == "1", "Opt-in authenticated Run acceptance")
        tap("More"); tap("Settings")
        tap("settings.default.model")
        Thread.sleep(forTimeInterval: 4)
        snapshot("Run-model-catalog")
        let sol = app.buttons.matching(NSPredicate(format: "label CONTAINS[c] '6.1' AND label CONTAINS[c] 'sol'")).firstMatch
        XCTAssertTrue(sol.waitForExistence(timeout: 10), "GPT 6.1 Sol must be returned by the backend")
        for _ in 0..<15 where !sol.isHittable { app.swipeUp() }
        XCTAssertTrue(sol.isHittable, "GPT 6.1 Sol must be available in the model catalog")
        sol.tap()
        snapshot("Run-model-selected")
        let streaming = app.switches["Provider Streaming"].firstMatch
        let wasStreaming = streaming.value as? String == "1"
        if !wasStreaming { streaming.coordinate(withNormalizedOffset: CGVector(dx: 0.93, dy: 0.5)).tap() }
        let preference = app.switches["Show run status and duration"].firstMatch
        for _ in 0..<6 where !preference.isHittable { app.swipeUp() }
        XCTAssertTrue(preference.exists)
        if preference.value as? String != "1" { preference.coordinate(withNormalizedOffset: CGVector(dx: 0.93, dy: 0.5)).tap() }
        snapshot("Run-preference-on")
        back(); tap("Home"); tap("New chat")
        let composer = app.textFields["Ask GAIA"].firstMatch
        XCTAssertTrue(composer.waitForExistence(timeout: 5))
        composer.tap(); composer.typeText("UI acceptance check. Do not use any tools. Reply exactly RUN_STATUS_ACCEPTANCE_OK.")
        tap("chat.composer.send")
        let status = app.descendants(matching: .any).matching(NSPredicate(format: "label BEGINSWITH 'Run status: Completed,'")).firstMatch
        XCTAssertTrue(status.waitForExistence(timeout: 120), "Run must complete with persisted status")
        snapshot("Run-completed")
        let completedLabel = status.label
        XCTAssertFalse(completedLabel.contains("unavailable"))
        Thread.sleep(forTimeInterval: 3)
        XCTAssertEqual(status.label, completedLabel, "Terminal duration must freeze")
        back(); tap("Continue,")
        XCTAssertTrue(status.waitForExistence(timeout: 20))
        XCTAssertEqual(status.label, completedLabel)
        snapshot("Run-completed-reloaded")
        composer.tap(); composer.typeText("UI acceptance long-running cancellation check. Do not use tools. Write 200 numbered astronomy facts, with three sentences for each fact.")
        tap("chat.composer.send")
        let running = app.descendants(matching: .any).matching(NSPredicate(format: "label BEGINSWITH 'Run status: Running,'")).firstMatch
        XCTAssertTrue(running.waitForExistence(timeout: 60))
        snapshot("Run-running")
        XCUIDevice.shared.press(.home)
        Thread.sleep(forTimeInterval: 3)
        app.activate()
        XCTAssertTrue(app.buttons["chat.composer.stop"].firstMatch.waitForExistence(timeout: 10))
        snapshot("Run-foreground")
        back(); tap("Continue,")
        XCTAssertTrue(app.buttons["chat.composer.stop"].firstMatch.waitForExistence(timeout: 20))
        snapshot("Run-active-reopened")
        tap("chat.composer.stop")
        let cancelled = app.descendants(matching: .any).matching(NSPredicate(format: "label BEGINSWITH 'Run status: Cancelled,'")).firstMatch
        XCTAssertTrue(cancelled.waitForExistence(timeout: 30))
        Thread.sleep(forTimeInterval: 3)
        snapshot("Run-cancelled")
        back(); tap("More"); tap("Settings")
        for _ in 0..<6 where !preference.isHittable { app.swipeUp() }
        preference.coordinate(withNormalizedOffset: CGVector(dx: 0.93, dy: 0.5)).tap()
        XCTAssertEqual(preference.value as? String, "0")
        back(); tap("Home"); tap("Continue,")
        Thread.sleep(forTimeInterval: 2)
        XCTAssertFalse(status.exists)
        XCTAssertFalse(cancelled.exists)
        snapshot("Run-preference-off")
        back(); tap("More"); tap("Settings")
        for _ in 0..<6 where !preference.isHittable { app.swipeUp() }
        preference.coordinate(withNormalizedOffset: CGVector(dx: 0.93, dy: 0.5)).tap()
        XCTAssertEqual(preference.value as? String, "1")
        back(); tap("Home"); tap("Continue,")
        XCTAssertTrue(cancelled.waitForExistence(timeout: 20))
        snapshot("Run-preference-restored")
        if !wasStreaming {
            back(); tap("More"); tap("Settings")
            for _ in 0..<6 where !streaming.isHittable { app.swipeDown() }
            if streaming.value as? String == "1" { streaming.coordinate(withNormalizedOffset: CGVector(dx: 0.93, dy: 0.5)).tap() }
            back(); tap("Home"); tap("Continue,")
        }
    }

    func testRunStatusSavedHistoryReview() throws {
        try XCTSkipUnless(ProcessInfo.processInfo.environment["GAIA_RUN_STATUS_LIVE"] == "1", "Opt-in signed-in history review")
        openRunHistory()
        Thread.sleep(forTimeInterval: 3)
        snapshot("Run-history-bottom")
        if ProcessInfo.processInfo.environment["GAIA_RUN_STATUS_AUDIT"] == "1" {
            try app.performAccessibilityAudit(for: [.contrast, .textClipped]) { issue in
                // This review is scoped to the new rows; unrelated existing content is recorded separately.
                let report = XCTAttachment(string: issue.detailedDescription)
                report.name = "Run-history-accessibility-issue"
                report.lifetime = .keepAlways
                self.add(report)
                return !(issue.element?.label.hasPrefix("Run status:") ?? false)
            }
        }
        for index in 0..<3 {
            app.swipeDown()
            snapshot("Run-history-previous-\(index)")
        }
    }

    func testRunStatusHistoryPreferenceAndReload() throws {
        try XCTSkipUnless(ProcessInfo.processInfo.environment["GAIA_RUN_STATUS_LIVE"] == "1", "Opt-in signed-in history review")
        openRunHistory()
        let rows = app.staticTexts.matching(NSPredicate(format: "label BEGINSWITH 'Run status:'"))
        let originalLabels = rows.allElementsBoundByIndex.map(\.label)
        XCTAssertFalse(originalLabels.isEmpty)
        Thread.sleep(forTimeInterval: 3)
        XCTAssertEqual(rows.allElementsBoundByIndex.map(\.label), originalLabels, "Historical duration must remain fixed")
        back(); tap("More"); tap("Settings")
        let preference = app.switches["Show run status and duration"].firstMatch
        for _ in 0..<6 where !preference.isHittable { app.swipeUp() }
        XCTAssertEqual(preference.value as? String, "1")
        preference.coordinate(withNormalizedOffset: CGVector(dx: 0.93, dy: 0.5)).tap()
        back(); openRunHistory(expectStatus: false)
        XCTAssertTrue(app.textFields["Ask GAIA"].firstMatch.waitForExistence(timeout: 10))
        Thread.sleep(forTimeInterval: 2)
        XCTAssertEqual(rows.count, 0)
        XCTAssertTrue(app.buttons["chat.message.copy"].firstMatch.exists, "Message actions must remain available")
        snapshot("Run-history-preference-off")
        back(); tap("More"); tap("Settings")
        for _ in 0..<6 where !preference.isHittable { app.swipeUp() }
        preference.coordinate(withNormalizedOffset: CGVector(dx: 0.93, dy: 0.5)).tap()
        back(); openRunHistory()
        XCTAssertTrue(rows.firstMatch.waitForExistence(timeout: 20))
        XCTAssertEqual(rows.allElementsBoundByIndex.map(\.label), originalLabels)
        snapshot("Run-history-preference-restored")
    }

    func testRunStatusLiveApproval() throws {
        try XCTSkipUnless(ProcessInfo.processInfo.environment["GAIA_RUN_STATUS_LIVE"] == "1", "Opt-in harmless approval acceptance")
        tap("More"); tap("Settings")
        let streaming = app.switches["Provider Streaming"].firstMatch
        let wasStreaming = ProcessInfo.processInfo.environment["GAIA_RESTORE_REVIEW_DEFAULTS"] != "1" && streaming.value as? String == "1"
        if streaming.value as? String != "1" { streaming.coordinate(withNormalizedOffset: CGVector(dx: 0.93, dy: 0.5)).tap() }
        tap("Enabled Tools")
        let search = app.searchFields.firstMatch
        XCTAssertTrue(search.waitForExistence(timeout: 5))
        search.tap(); search.typeText("approval")
        let calculator = app.switches.matching(NSPredicate(format: "label CONTAINS[c] 'calculator'")).firstMatch
        XCTAssertTrue(calculator.waitForExistence(timeout: 10), "A harmless approval calculator is required")
        let tool = calculator.label
        let wasEnabled = ProcessInfo.processInfo.environment["GAIA_RESTORE_REVIEW_DEFAULTS"] != "1" && calculator.value as? String == "1"
        if calculator.value as? String != "1" { calculator.coordinate(withNormalizedOffset: CGVector(dx: 0.93, dy: 0.5)).tap() }
        snapshot("Run-approval-tool-enabled")
        if app.buttons["close"].firstMatch.isHittable { app.buttons["close"].firstMatch.tap() }
        else if app.buttons["Cancel"].firstMatch.isHittable { app.buttons["Cancel"].firstMatch.tap() }
        tap("Done"); back(); tap("Home"); tap("New chat")
        let composer = app.textFields["Ask GAIA"].firstMatch
        composer.tap(); composer.typeText("Harmless UI acceptance test. Call the \(tool) tool once to calculate 17 + 26. Wait for my approval, then give a one-sentence answer. Do not call any other tools.")
        tap("chat.composer.send")
        let approve = app.buttons["Approve"].firstMatch
        XCTAssertTrue(approve.waitForExistence(timeout: 120))
        let waiting = app.staticTexts.matching(NSPredicate(format: "label BEGINSWITH 'Run status: Waiting for approval,'")).firstMatch
        XCTAssertTrue(waiting.waitForExistence(timeout: 10))
        let initial = waiting.label
        Thread.sleep(forTimeInterval: 3)
        XCTAssertNotEqual(waiting.label, initial, "Approval wait must count toward elapsed time")
        snapshot("Run-waiting-for-approval")
        back(); tap("More"); tap("Settings")
        let preference = app.switches["Show run status and duration"].firstMatch
        for _ in 0..<6 where !preference.isHittable { app.swipeUp() }
        preference.coordinate(withNormalizedOffset: CGVector(dx: 0.93, dy: 0.5)).tap()
        XCTAssertEqual(preference.value as? String, "0")
        back(); tap("Home"); tap("Continue,")
        XCTAssertTrue(approve.waitForExistence(timeout: 20), "Preference-off must retain approval controls")
        XCTAssertFalse(waiting.exists)
        snapshot("Run-approval-with-status-off")
        approve.tap()
        let stop = app.buttons["chat.composer.stop"].firstMatch
        let done = NSPredicate { _, _ in !stop.exists && !approve.exists && self.app.buttons["chat.message.copy"].firstMatch.exists }
        XCTAssertEqual(XCTWaiter.wait(for: [expectation(for: done, evaluatedWith: nil)], timeout: 120), .completed)
        snapshot("Run-approved-result")
        back(); tap("More"); tap("Settings")
        for _ in 0..<6 where !preference.isHittable { app.swipeUp() }
        preference.coordinate(withNormalizedOffset: CGVector(dx: 0.93, dy: 0.5)).tap()
        if !wasStreaming && streaming.value as? String == "1" { streaming.coordinate(withNormalizedOffset: CGVector(dx: 0.93, dy: 0.5)).tap() }
        tap("Enabled Tools")
        search.tap(); search.typeText("approval")
        if !wasEnabled && calculator.value as? String == "1" { calculator.coordinate(withNormalizedOffset: CGVector(dx: 0.93, dy: 0.5)).tap() }
        if app.buttons["close"].firstMatch.isHittable { app.buttons["close"].firstMatch.tap() }
        else if app.buttons["Cancel"].firstMatch.isHittable { app.buttons["Cancel"].firstMatch.tap() }
        tap("Done"); back(); tap("Home"); tap("Continue,")
        let completed = app.staticTexts.matching(NSPredicate(format: "label BEGINSWITH 'Run status: Completed,'"))
        XCTAssertTrue(completed.firstMatch.waitForExistence(timeout: 20))
        XCTAssertEqual(completed.count, 1, "Multiple tool/assistant segments must share one Run row")
        snapshot("Run-approval-completed-one-row")
    }

    func testRunStatusShortViewport() throws {
        try XCTSkipUnless(ProcessInfo.processInfo.environment["GAIA_RUN_STATUS_LIVE"] == "1", "Opt-in short viewport review")
        openRunHistory()
        XCUIDevice.shared.orientation = .landscapeRight
        defer { XCUIDevice.shared.orientation = .portrait }
        snapshot("Run-history-rotation-attempt")
        let landscape = NSPredicate { _, _ in XCUIScreen.main.screenshot().image.size.width > XCUIScreen.main.screenshot().image.size.height }
        XCTAssertEqual(XCTWaiter.wait(for: [expectation(for: landscape, evaluatedWith: nil)], timeout: 10), .completed)
        snapshot("Run-history-short-landscape")
        app.swipeDown()
        snapshot("Run-history-short-landscape-previous")
    }

    func testRunStatusVoiceOverHistory() throws {
        try XCTSkipUnless(ProcessInfo.processInfo.environment["GAIA_RUN_STATUS_LIVE"] == "1", "Opt-in VoiceOver acceptance")
        #if compiler(>=6.4)
        guard #available(iOS 27.0, *) else { throw XCTSkip("Requires iOS 27 VoiceOver automation") }
        openRunHistory()
        Thread.sleep(forTimeInterval: 3)
        let rows = app.staticTexts.matching(NSPredicate(format: "label BEGINSWITH 'Run status:'"))
        let row = try XCTUnwrap(rows.allElementsBoundByIndex.first(where: { $0.isHittable }))
        let voiceOver = XCUIDevice.shared.voiceOverService
        try voiceOver.enable()
        defer { try? voiceOver.disable() }
        row.tap()
        let spoken = try voiceOver.currentSpeech().utterance
        let report = XCTAttachment(string: spoken)
        report.name = "Run-status-VoiceOver-speech"
        report.lifetime = .keepAlways
        add(report)
        XCTAssertTrue(spoken.contains("Run status"), "VoiceOver must announce the semantic status label")
        XCTAssertTrue(spoken.contains("Completed") || spoken.contains("Cancelled"))
        snapshot("Run-status-VoiceOver-focus")
        let next = try voiceOver.moveForward().utterance
        XCTAssertFalse(next.hasPrefix("Run status"), "Next focus should reach message content, not the decorative dot")
        #else
        throw XCTSkip("Requires the Xcode 27 VoiceOver automation SDK")
        #endif
    }

    /// A signed-in catalog with an audio and video model. No recording, upload or run is started.
    func testMediaComposerControlsAndVoiceOver() throws {
        guard let model = ProcessInfo.processInfo.environment["GAIA_UI_MEDIA_MODEL"], !model.isEmpty else {
            throw XCTSkip("Choose an advertised audio and video model for the signed-in review")
        }
        tap("New chat")
        let menu = app.descendants(matching: .any).matching(identifier: "chat.composer.actions").firstMatch
        XCTAssertTrue(menu.waitForExistence(timeout: 8))
        menu.tap()
        tap("Choose model")
        let choice = app.buttons["chat.model." + model]
        XCTAssertTrue(choice.waitForExistence(timeout: 10))
        choice.tap()
        XCTAssertTrue(choice.waitForNonExistence(timeout: 5))
        let text = app.textFields["chat.composer"]
        let prompt = "What changed?"
        text.tap()
        text.typeText(prompt)
        menu.tap()
        for title in ["Attach audio file", "Attach MP4", "Record audio"] {
            let action = app.buttons.matching(NSPredicate(format: "label BEGINSWITH %@", title)).firstMatch
            XCTAssertTrue(action.waitForExistence(timeout: 5))
            XCTAssertTrue(action.isEnabled)
        }
        tap("Expand composer")
        let expanded = app.buttons["chat.expanded.model"]
        XCTAssertTrue(expanded.waitForExistence(timeout: 5))
        XCTAssertTrue(expanded.label.hasPrefix("Choose model, ") && expanded.label.count > "Choose model, ".count)
        let editor = app.textViews["chat.expanded.message"]
        XCTAssertEqual(editor.value as? String, prompt)

        // The software keyboard must leave actions reachable in both composers.
        let edited = "Describe the second scene and compare it with the first."
        editor.tap()
        editor.typeKey("a", modifierFlags: .command)
        editor.typeText(edited)
        XCTAssertEqual(editor.value as? String, edited)
        app.buttons["chat.composer.actions"].firstMatch.tap()
        tap("Choose model")
        XCTAssertTrue(app.navigationBars["Choose model"].waitForExistence(timeout: 5))
        tap("Close")
        XCTAssertTrue(expanded.waitForExistence(timeout: 5))
        XCTAssertEqual(editor.value as? String, edited)
        #if compiler(>=6.4)
        if #available(iOS 27.0, *) {
            let service = XCUIDevice.shared.voiceOverService
            try service.enable()
            defer { try? service.disable() }
            expanded.tap()
            let speech = try service.currentSpeech().utterance
            XCTAssertTrue(speech.contains("Choose model"), "VoiceOver should announce the model chooser")
        }
        #endif
        tap("Done")
        XCTAssertEqual(text.value as? String, edited)
    }

    func testPlusMenuOpensDraftWithLiteralChatInput() throws {
        try XCTSkipUnless(UIDevice.current.userInterfaceIdiom == .phone)
        tap("New chat")
        let composer = app.textFields["chat.composer"]
        XCTAssertTrue(composer.waitForExistence(timeout: 5))
        composer.tap()
        let prompt = "Text Alex that I am running late."
        composer.typeText(prompt)
        app.buttons["chat.composer.actions"].tap()
        app.buttons["Draft text message"].tap()
        XCTAssertTrue(app.navigationBars["Draft text message"].waitForExistence(timeout: 5))
        let body = app.descendants(matching: .any)["Message body"]
        XCTAssertEqual(body.value as? String, prompt)
        let recipient = app.textFields["Recipient phone number or email"]
        XCTAssertEqual(recipient.value as? String ?? "", recipient.placeholderValue ?? "")
        app.buttons["Cancel"].tap()
        XCTAssertEqual(composer.value as? String, prompt)
    }

    func testAdaptiveNavigationPreservesDraftAndSearch() {
        tap("Chats")
        let search = app.searchFields.firstMatch
        XCTAssertTrue(search.waitForExistence(timeout: 5))
        search.tap()
        search.typeText("UI acceptance")
        XCUIDevice.shared.orientation = .landscapeLeft
        XCTAssertEqual(search.value as? String, "UI acceptance")
        snapshot("Adaptive-search-landscape")
        XCUIDevice.shared.orientation = .portrait
        XCTAssertEqual(search.value as? String, "UI acceptance")
        if app.buttons["Cancel"].exists {
            app.buttons["Cancel"].tap()
        } else if app.buttons["Close"].exists {
            app.buttons["Close"].tap()
        }
        tap("New chat")
        let composer = app.textFields["chat.composer"].firstMatch
        XCTAssertTrue(composer.waitForExistence(timeout: 5))
        let draft = "Unsent adaptive layout check"
        composer.tap()
        composer.typeText(draft)
        for orientation in [UIDeviceOrientation.landscapeLeft, .portrait] {
            XCUIDevice.shared.orientation = orientation
            XCTAssertEqual(composer.value as? String, draft)
            XCTAssertTrue(app.buttons["Conversation options"].exists)
            snapshot("Adaptive-draft-\(orientation.rawValue)")
        }
        composer.tap()
        composer.typeText(String(repeating: XCUIKeyboardKey.delete.rawValue, count: draft.count))
        back()
    }

    // Device Hub changes the physical pose while this test observes the app.
    // Opt in separately: ordinary iPhones and CI cannot fold their display.
    func testDuoFoldPreservesDraftAndSearch() throws {
        try XCTSkipUnless(ProcessInfo.processInfo.environment["GAIA_UI_DUO_FOLD"] == "1")
        tap("Chats")
        let search = app.searchFields.firstMatch
        XCTAssertTrue(search.waitForExistence(timeout: 5))
        search.tap()
        search.typeText("UI acceptance")
        for pose in ["closed", "open"] {
            waitForDuoDisplayChange("search-" + pose)
            XCTAssertTrue(search.waitForExistence(timeout: 5))
            XCTAssertEqual(search.value as? String, "UI acceptance")
            snapshot("Duo-search-" + pose)
        }
        if app.buttons["Cancel"].exists {
            app.buttons["Cancel"].tap()
        } else if app.buttons["Close"].exists {
            app.buttons["Close"].tap()
        }
        tap("New chat")
        let composer = app.textFields["chat.composer"].firstMatch
        XCTAssertTrue(composer.waitForExistence(timeout: 5))
        let draft = "Unsent Duo fold check"
        composer.tap()
        composer.typeText(draft)
        for pose in ["closed", "open"] {
            waitForDuoDisplayChange("draft-" + pose)
            XCTAssertTrue(composer.waitForExistence(timeout: 5))
            XCTAssertEqual(composer.value as? String, draft)
            XCTAssertTrue(app.buttons["Conversation options"].exists)
            snapshot("Duo-draft-" + pose)
        }
        composer.tap()
        composer.typeText(String(repeating: XCUIKeyboardKey.delete.rawValue, count: draft.count))
        back()
    }

    private func waitForDuoDisplayChange(_ stage: String) {
        let originalSize = app.frame.size
        FileHandle.standardOutput.write(Data("Duo transition ready: \(stage)\n".utf8))
        let resized = NSPredicate { [self] _, _ in
            let current = app.frame.size
            return abs(current.width - originalSize.width) > 30
                || abs(current.height - originalSize.height) > 30
        }
        XCTAssertEqual(
            XCTWaiter.wait(for: [XCTNSPredicateExpectation(predicate: resized, object: nil)], timeout: 90),
            .completed,
            "Device Hub must change the Duo pose for \(stage)"
        )
    }

    func testSidebarPreservesChatDraftAndSearch() throws {
        try XCTSkipUnless(UIDevice.current.userInterfaceIdiom == .pad)
        tap("Chats")
        let search = app.searchFields.firstMatch
        XCTAssertTrue(search.waitForExistence(timeout: 5))
        search.tap()
        search.typeText("UI acceptance")
        snapshot("Sidebar-chat-search")
        if app.buttons["Cancel"].exists { app.buttons["Cancel"].tap() }
        tap("New chat")
        let composer = app.textFields["chat.composer"].firstMatch
        XCTAssertTrue(composer.waitForExistence(timeout: 5))
        let draft = "Unsent sidebar navigation check"
        composer.tap()
        composer.typeText(draft)
        for _ in 0..<3 {
            let hide = app.buttons["Hide Sidebar"]
            XCTAssertTrue(hide.waitForExistence(timeout: 5))
            hide.tap()
            XCTAssertTrue(app.buttons["Show Sidebar"].waitForExistence(timeout: 5))
            XCTAssertEqual(composer.value as? String, draft)
            app.buttons["Show Sidebar"].tap()
        }
        tap("Home")
        tap("Chats")
        XCTAssertEqual(composer.value as? String, draft)
        XCTAssertTrue(app.buttons["Conversation options"].exists)
        snapshot("Sidebar-chat-draft-retained")
        // Do not send the draft or leave it in the user's composer.
        composer.tap()
        composer.typeText(String(repeating: XCUIKeyboardKey.delete.rawValue, count: draft.count))
        back()
    }

    private func dismissTaskEditorTabletKeyboard() {
        guard UIDevice.current.userInterfaceIdiom == .pad else { return }
        // The floating editor moves when the software keyboard docks on iPad.
        let hide = app.keyboards.buttons["Hide keyboard"].firstMatch
        if hide.waitForExistence(timeout: 5), hide.isHittable {
            hide.tap()
            XCTAssertTrue(hide.waitForNonExistence(timeout: 5))
        }
    }

    func testScheduledEditorChoices() throws {
        tap("More")
        tap("Tasks")
        tap("New task")
        tap("Time zone")
        let search = app.searchFields["Search time zones"]
        XCTAssertTrue(search.waitForExistence(timeout: 5))
        search.tap()
        search.typeText("New York")
        dismissTaskEditorTabletKeyboard()
        tap("America/New York")
        XCTAssertTrue(app.buttons.matching(NSPredicate(format: "label BEGINSWITH 'Time zone' AND label CONTAINS 'America/New York'")).firstMatch.waitForExistence(timeout: 5))
        tap("Schedule")
        tap("Weekdays")
        tap("Task type")
        tap("AI task")
        tap("Deliver results to")
        tap("Existing conversation")
        tap("Conversation,")
        XCTAssertTrue(app.navigationBars["Conversation"].waitForExistence(timeout: 10))
        snapshot("Tasks-existing-conversation-picker")
    }

    func testProjectCreationAndPinSurviveRelaunch() throws {
        guard ProcessInfo.processInfo.environment["GAIA_PROJECTS_LIVE"] == "1" else { throw XCTSkip() }
        let name = "PR72 QA folder " + UUID().uuidString.prefix(6)
        tap("More")
        tap("Projects")
        tap("New project")
        let field = app.textFields["Project name"]
        XCTAssertTrue(field.waitForExistence(timeout: 12))
        field.tap()
        field.typeText(name)
        tap("project.form.submit")
        XCTAssertTrue(app.buttons["project.createChat"].waitForExistence(timeout: 12))
        tap("Project actions")
        tap("Pin")
        back()
        let pinned = app.buttons.matching(NSPredicate(format: "label CONTAINS %@ AND label CONTAINS[c] 'Pinned'", String(name))).firstMatch
        XCTAssertTrue(pinned.waitForExistence(timeout: 12))
        app.terminate()
        app.launch()
        XCTAssertTrue(waitForRootNavigation())
        tap("More")
        tap("Projects")
        XCTAssertTrue(pinned.waitForExistence(timeout: 12))
        pinned.tap()
        tap("Project actions")
        tap("Delete project")
        let confirm = app.buttons["Delete project"].firstMatch
        XCTAssertTrue(confirm.waitForExistence(timeout: 8))
        confirm.tap()
        XCTAssertTrue(app.buttons["New project"].waitForExistence(timeout: 12))
        XCTAssertFalse(pinned.exists)
        tap("Chats")
        tap("New chat")
        XCTAssertTrue(app.staticTexts["Ask GAIA anything"].waitForExistence(timeout: 10))
    }

    private func dismissProjectConfirmation() {
        let cancel = app.buttons["Cancel"].firstMatch
        if cancel.exists && cancel.isHittable {
            cancel.tap()
        } else {
            // Native popover confirmations dismiss when tapping outside their anchor.
            app.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.82)).tap()
        }
    }

    func testProjectFilePickerRoundTrip() throws {
        let env = ProcessInfo.processInfo.environment
        guard let folder = env["GAIA_PROJECT_FIXTURE"], let filename = env["GAIA_PROJECT_INPUT_FILE"], folder.hasPrefix("PR72 QA "), filename.hasPrefix("PR72-") else {
            throw XCTSkip("Requires a QA project and a disposable file in On My iPhone.")
        }
        tap("More")
        tap("Projects")
        tap(folder)
        tap("Knowledge")
        tap("Upload reference")
        let browse = app.buttons["Browse"].firstMatch
        if browse.waitForExistence(timeout: 3), browse.isHittable { browse.tap() }
        let location = app.staticTexts["On My iPhone"].firstMatch
        if location.waitForExistence(timeout: 3), location.isHittable { location.tap() }
        let stem = (filename as NSString).deletingPathExtension
        let file = app.descendants(matching: .any).matching(NSPredicate(format: "label BEGINSWITH %@", stem)).firstMatch
        if !file.waitForExistence(timeout: 5) { snapshot("Projects-import-picker") }
        XCTAssertTrue(file.exists)
        file.tap()
        let item = app.buttons.matching(NSPredicate(format: "label BEGINSWITH %@", filename)).firstMatch
        XCTAssertTrue(item.waitForExistence(timeout: 15))
        let ready = app.buttons.matching(NSPredicate(format: "label BEGINSWITH %@ AND label ENDSWITH[c] 'Ready'", filename)).firstMatch
        XCTAssertTrue(ready.waitForExistence(timeout: 80), "The reference should become ready without a manual refresh.")
        snapshot("Projects-ready-reference")
        ready.tap()
        snapshot("Projects-reference-actions")
        tap("Move to")
        snapshot("Projects-reference-destinations")
        tap("Personal")
        snapshot("Projects-reference-move-confirmation")
        dismissProjectConfirmation()
        ready.tap()
        tap("Delete")
        snapshot("Projects-reference-delete-confirmation")
        dismissProjectConfirmation()
        ready.tap()
        tap("Save original")
        let save = app.buttons["Save"].firstMatch
        XCTAssertTrue(save.waitForExistence(timeout: 10))
        let name = app.textFields["DOCPicker.filenameTextField"]
        XCTAssertTrue(name.exists)
        name.tap()
        name.typeKey("a", modifierFlags: .command)
        name.typeText(stem + "-export")
        snapshot("Projects-export-picker")
        save.tap()
        let closed = XCTNSPredicateExpectation(predicate: NSPredicate(format: "exists == false"), object: name)
        XCTAssertEqual(XCTWaiter.wait(for: [closed], timeout: 10), .completed)
        XCTAssertTrue(item.waitForExistence(timeout: 10))
    }

    func testProjectsPresentation() throws {
        guard let fixture = ProcessInfo.processInfo.environment["GAIA_PROJECT_FIXTURE"], fixture.hasPrefix("PR72 QA ") else {
            throw XCTSkip("Requires an explicitly selected disposable QA project.")
        }
        tap("More")
        tap("Projects")
        tap("New project")
        let submit = app.buttons["project.form.submit"]
        XCTAssertTrue(submit.waitForExistence(timeout: 12))
        XCTAssertFalse(submit.isEnabled)
        snapshot("Projects-editor")
        tap("Cancel")
        snapshot("Projects-folder-list")
        tap(fixture)
        XCTAssertTrue(app.buttons["project.createChat"].waitForExistence(timeout: 10))
        snapshot("Projects-chat-sections")
        tap("Project actions")
        snapshot("Projects-actions")
        tap("Settings")
        XCTAssertTrue(submit.waitForExistence(timeout: 12))
        snapshot("Projects-settings")
        tap("Cancel")
        tap("Move a chat here")
        XCTAssertTrue(submit.waitForExistence(timeout: 10))
        XCTAssertFalse(submit.isEnabled)
        if let candidate = app.buttons.matching(NSPredicate(format: "label BEGINSWITH 'Conversation'")).allElementsBoundByIndex.first(where: { $0.isHittable }) {
            snapshot("Projects-move-sheet")
            candidate.tap()
            snapshot("Projects-conversation-picker")
            let search = app.searchFields["Search conversations"]
            XCTAssertTrue(search.waitForExistence(timeout: 5))
            search.tap()
            search.typeText("no-matching-conversation-" + UUID().uuidString.prefix(8))
            XCTAssertTrue(app.staticTexts.matching(NSPredicate(format: "label CONTAINS[c] 'No Results'")).firstMatch.waitForExistence(timeout: 5))
            let clear = search.buttons.firstMatch
            XCTAssertTrue(clear.waitForExistence(timeout: 5))
            clear.tap()
            let row = app.descendants(matching: .any).matching(NSPredicate(format: "identifier BEGINSWITH 'project.move.chat.'")).firstMatch
            if !row.waitForExistence(timeout: 5) { snapshot("Projects-search-results") }
            XCTAssertTrue(row.exists)
            row.tap()
            XCTAssertTrue(submit.waitForExistence(timeout: 5))
            XCTAssertTrue(submit.isEnabled)
        }
        tap("Cancel")
        tap("project.createChat")
        XCTAssertTrue(app.buttons["Start chat"].waitForExistence(timeout: 12))
        snapshot("Projects-chat-options")
        if ProcessInfo.processInfo.environment["GAIA_PROJECT_CREATE_CHAT"] == "1" {
            tap("Start chat")
            XCTAssertTrue(app.staticTexts["Ask GAIA anything"].waitForExistence(timeout: 12))
            back()
            let member = app.buttons.matching(NSPredicate(format: "identifier BEGINSWITH %@", "project.chat.")).firstMatch
            XCTAssertTrue(member.waitForExistence(timeout: 10))
            member.tap()
            XCTAssertTrue(app.staticTexts["Ask GAIA anything"].waitForExistence(timeout: 12))
            back()
        } else {
            tap("Cancel")
        }
        func selectSection(_ title: String) {
            let menu = app.buttons.matching(NSPredicate(format: "label BEGINSWITH %@", "Project section")).firstMatch
            if menu.exists && menu.isHittable { menu.tap() }
            tap(title)
        }
        selectSection("Knowledge")
        snapshot("Projects-knowledge")
        tap("Upload reference")
        let cancel = app.buttons.matching(NSPredicate(format: "label == 'Cancel' OR label == 'Close'")).firstMatch
        XCTAssertTrue(cancel.waitForExistence(timeout: 10))
        snapshot("Projects-import-sheet")
        cancel.tap()
        XCTAssertTrue(app.buttons["Upload reference"].waitForExistence(timeout: 6))
        XCTAssertFalse(app.alerts.firstMatch.exists)
        selectSection("Memories")
        tap("Add memory")
        XCTAssertFalse(app.buttons["Save"].isEnabled)
        snapshot("Projects-memory-sheet")
        if ProcessInfo.processInfo.environment["GAIA_PROJECT_UI_ITEMS"] == "1" {
            let memory = "PR72 QA memory " + UUID().uuidString.prefix(8)
            let field = app.textFields["Memory"]
            field.tap()
            field.typeText(memory)
            tap("Save")
            let item = app.buttons[String(memory)].firstMatch
            XCTAssertTrue(item.waitForExistence(timeout: 12))
            snapshot("Projects-saved-memory")
            item.tap()
            snapshot("Projects-memory-actions")
            tap("Delete")
            snapshot("Projects-memory-delete-confirmation")
            tap("Delete")
            XCTAssertTrue(item.waitForNonExistence(timeout: 12))
        } else {
            tap("Cancel")
        }
        snapshot("Projects-memories")
        back()
        XCTAssertTrue(app.buttons["New project"].waitForExistence(timeout: 8))
        back()
        tap("Tasks")
        XCTAssertTrue(app.buttons["New task"].waitForExistence(timeout: 10))
    }

    func testScheduledTasksPresentation() throws {
        tap("More")
        tap("Tasks")
        XCTAssertTrue(app.buttons["New task"].waitForExistence(timeout: 10))
        snapshot("Tasks-list")
        tap("New task")
        XCTAssertTrue(app.buttons["Cancel"].isHittable)
        XCTAssertFalse(app.buttons["Save"].isEnabled)
        let message = app.descendants(matching: .any)["task.editor.message"].firstMatch
        XCTAssertTrue(message.waitForExistence(timeout: 5))
        message.tap()
        message.typeText("Draft for layout review")
        XCTAssertTrue(app.buttons["Save"].isEnabled)
        snapshot("Tasks-editor-keyboard")
        XCUIDevice.shared.orientation = .landscapeLeft
        XCTAssertTrue(app.buttons["Cancel"].waitForExistence(timeout: 5))
        snapshot("Tasks-editor-landscape")
        XCUIDevice.shared.orientation = .portrait
        app.buttons["Cancel"].tap()
        XCTAssertTrue(app.buttons["New task"].waitForExistence(timeout: 5))
        #if compiler(>=6.4)
        if #available(iOS 27.0, *) {
            let service = XCUIDevice.shared.voiceOverService
            try service.enable()
            defer { try? service.disable() }
            var utterances: [String] = []
            for _ in 0..<25 {
                utterances.append(try service.moveForward().utterance)
                if utterances.contains(where: { $0.localizedCaseInsensitiveContains("New task") }) { break }
            }
            XCTAssertTrue(utterances.contains(where: { $0.localizedCaseInsensitiveContains("New task") }))
        }
        #endif
    }

    func testReminderFiresWhileDetailsAreOpen() throws {
        let env = ProcessInfo.processInfo.environment
        guard let id = env["GAIA_TASK_UI_ID"], let label = env["GAIA_TASK_FIXTURE_LABEL"] else { throw XCTSkip() }
        tap("More")
        tap("Tasks")
        let row = app.buttons["scheduledTask." + id]
        XCTAssertTrue(row.waitForExistence(timeout: 12))
        row.tap()
        XCTAssertTrue(app.staticTexts["No executions yet."].waitForExistence(timeout: 10))
        let open = app.buttons["Open conversation"]
        XCTAssertTrue(open.waitForExistence(timeout: 160), "The open sheet must follow delivery")
        XCTAssertTrue(app.staticTexts["No executions yet."].waitForNonExistence(timeout: 10))
        snapshot("Tasks-delivered-in-open-details")
        open.tap()
        XCTAssertTrue(app.staticTexts.matching(NSPredicate(format: "label CONTAINS %@", label)).firstMatch.waitForExistence(timeout: 20))
        snapshot("Tasks-delivered-chat")
        app.terminate()
        app.launch()
        tap("More")
        tap("Tasks")
        tap("History")
        XCTAssertTrue(row.waitForExistence(timeout: 10))
        row.tap()
        XCTAssertTrue(open.waitForExistence(timeout: 10))
        XCTAssertTrue(app.staticTexts["Completed"].firstMatch.waitForExistence(timeout: 10))
    }

    func testScheduledRunConversationFromHistory() throws {
        let env = ProcessInfo.processInfo.environment
        guard let id = env["GAIA_TASK_UI_ID"] else { throw XCTSkip("Requires a test-owned scheduled Run") }
        tap("More")
        tap("Tasks")
        tap("History")
        let row = app.buttons["scheduledTask." + id]
        XCTAssertTrue(row.waitForExistence(timeout: 10))
        row.tap()
        XCTAssertTrue(app.staticTexts["Waiting for AI run"].waitForExistence(timeout: 10))
        snapshot("Tasks-awaiting-run")
        tap("Open conversation")
        let approval = app.buttons["Approve"].firstMatch
        XCTAssertTrue(approval.waitForExistence(timeout: 25))
        snapshot("Tasks-approval-in-conversation")
        if env["GAIA_TASK_UI_DECIDE"] == "approve" {
            approval.tap()
            XCTAssertTrue(approval.waitForNonExistence(timeout: 20))
        }
    }

    func testScheduledTaskNativeSaveAndHistory() throws {
        try XCTSkipUnless(ProcessInfo.processInfo.environment["GAIA_TASKS_LIVE"] == "1")
        let label = "UI reminder " + String(UUID().uuidString.prefix(8))
        tap("More")
        tap("Tasks")
        tap("New task")
        let message = app.descendants(matching: .any)["task.editor.message"].firstMatch
        message.tap()
        message.typeText(label)
        dismissTaskEditorTabletKeyboard()
        tap("Save")
        let details = app.buttons.matching(NSPredicate(format: "label BEGINSWITH %@", label)).firstMatch
        XCTAssertTrue(details.waitForExistence(timeout: 15), "Saved reminder should appear in Upcoming")
        details.tap()
        XCTAssertTrue(app.staticTexts["No executions yet."].waitForExistence(timeout: 10))
        snapshot("Tasks-reminder-details")
        tap("Done")
        let actions = app.buttons["Actions for " + label]
        actions.tap()
        tap("Pause")
        tap("Paused")
        XCTAssertTrue(details.waitForExistence(timeout: 10))
        actions.tap()
        tap("Resume")
        tap("Upcoming")
        XCTAssertTrue(details.waitForExistence(timeout: 10))
        app.terminate()
        app.launch()
        tap("More")
        tap("Tasks")
        XCTAssertTrue(details.waitForExistence(timeout: 10))
        actions.tap()
        tap("Delete")
        tap("Delete task")
        XCTAssertTrue(details.waitForNonExistence(timeout: 10))
    }

    func testHomeChatsAndComposer() {
        tap("Home"); scrollSnapshot("Home")
        tap("Chats"); snapshot("Chats")
        let tabBar = app.tabBars.firstMatch
        let usesBottomTabs = tabBar.exists && tabBar.frame.midY > app.frame.midY
        let navigationReturned = NSPredicate { [self] _, _ in
            rootNavigationIsHittable && (!usesBottomTabs || tabBar.isHittable)
        }
        tap("Edit"); tap("Select Chats"); snapshot("Chats-selection-toolbar"); tap("Done")
        tap("New chat"); snapshot("New-chat")
        if usesBottomTabs { XCTAssertFalse(tabBar.exists && tabBar.isHittable) }
        let composer = app.textFields["Ask GAIA"].firstMatch
        if composer.exists {
            composer.tap()
            composer.typeText("Layout review only — this draft will not be sent.")
            snapshot("Composer-keyboard")
        }
        back()
        XCTAssertEqual(XCTWaiter.wait(for: [XCTNSPredicateExpectation(predicate: navigationReturned, object: nil)], timeout: 5), .completed)
        snapshot("Chats-tabs-restored")
        tap("Home"); tap("Continue,"); snapshot("Saved-chat-navigation")
        if usesBottomTabs { XCTAssertFalse(tabBar.exists && tabBar.isHittable) }
        back()
        XCTAssertEqual(XCTWaiter.wait(for: [XCTNSPredicateExpectation(predicate: navigationReturned, object: nil)], timeout: 5), .completed)
        snapshot("Home-tabs-restored")
    }

    func testCreateAndSpeech() {
        tap("Create"); snapshot("Create")
        tap("Assistants"); snapshot("Assistants")
        tap("Edit"); tap("Select Assistants"); snapshot("Assistants-selection-toolbar"); tap("Done")
        tap("Create assistant"); scrollSnapshot("Assistant-editor")
        tap("Cancel"); back()
        tap("Prompts"); snapshot("Prompts")
        tap("Create prompt"); scrollSnapshot("Prompt-editor")
        tap("Cancel"); back()
        tap("Speech"); snapshot("Speech-hub")
        tap("Create Speech"); scrollSnapshot("Create-speech")
        // A selection is deliberately not made; global voice preferences stay intact.
        tap("speech.voicePicker"); snapshot("Speech-voices"); tap("Done")
        tap("Delivery"); scrollSnapshot("Speech-delivery"); back()
        tap("Recent Clips"); snapshot("Speech-history"); back(); back()
        tap("Transcribe"); snapshot("Transcribe-file")
        tap("Live"); scrollSnapshot("Transcribe-live"); back()
        tap("Translate"); scrollSnapshot("Translate"); back(); back()
        tap("Media Library"); scrollSnapshot("Media-library")
    }

    func testSettingsSheets() {
        tap("More"); snapshot("More")
        tap("Settings"); snapshot("Settings")
        XCTAssertTrue(app.buttons["settings.default.model"].waitForExistence(timeout: 8))
        XCTAssertTrue(app.buttons["settings.default.voice"].exists)
        tap("settings.default.model"); snapshot("Model-picker"); tap("Done")
        tap("settings.default.voice"); snapshot("Voice-picker"); tap("Done")
        tap("Edit Instructions"); snapshot("Instructions-editor"); tap("Cancel")
        tap("Enabled Tools"); XCTAssertTrue(app.navigationBars["Tools"].waitForExistence(timeout: 5)); scrollSnapshot("Enabled-tools"); tap("Done")
        tap("Realtime Voice"); scrollSnapshot("Realtime-settings")
        tap("Voice Style Override"); snapshot("Voice-instructions"); tap("Cancel"); tap("Done")
        tap("Push Notifications")
        XCTAssertTrue(app.navigationBars["Push Notifications"].waitForExistence(timeout: 5))
        scrollSnapshot("Notification-preferences"); tap("Done")
    }

    /// Uses a disposable GAIA deployment pre-seeded through the React UI.
    func testMCPManagementOnLocalFixture() throws {
        try XCTSkipUnless(ProcessInfo.processInfo.environment["GAIA_LOCAL_MCP_UI"] == "1")
        tap("More"); tap("Integrations"); tap("MCP servers")
        let options = app.buttons["Options for Apple QA Learn"]
        let label = app.textFields["Connection name"]
        if options.waitForExistence(timeout: 3) {
            options.tap(); tap("Edit")
            label.tap()
            label.typeText(" iOS")
            tap("Save")
            tap("Save without token")
        }
        XCTAssertTrue(app.buttons["Options for Apple QA Learn iOS"].waitForExistence(timeout: 10))
        tap("Add remote server")
        label.tap(); label.typeText("Apple disposable")
        let path = app.textFields["Endpoint path"]
        path.tap(); path.typeText("test")
        let tools = app.descendants(matching: .any).matching(identifier: "mcp.editor.tools").firstMatch
        for _ in 0..<4 where !tools.isHittable { app.swipeUp() }
        XCTAssertTrue(tools.isHittable)
        tools.tap(); tools.typeText("demo")
        let failedWrite = ProcessInfo.processInfo.environment["GAIA_MCP_FAULTS"] == "1"
        let secret = app.secureTextFields["Bearer token (optional)"]
        if failedWrite {
            for _ in 0..<4 where !secret.isHittable { app.swipeUp() }
            secret.tap(); secret.typeText("qa-placeholder")
        }
        let editorBar = app.navigationBars["Add remote server"]
        XCUIDevice.shared.orientation = .landscapeLeft
        XCTAssertTrue(editorBar.wait(for: \.exists, toEqual: true, timeout: 5))
        XCUIDevice.shared.orientation = .portrait
        let save = editorBar.buttons["Save"]
        XCTAssertTrue(save.wait(for: \.isHittable, toEqual: true, timeout: 8))
        save.tap()
        if failedWrite {
            XCTAssertTrue(app.alerts["Couldn’t save remote server"].waitForExistence(timeout: 10))
            app.alerts.buttons["OK"].tap()
            // A large-text Form can discard off-screen accessibility elements on rotation.
            for _ in 0..<4 where !tools.exists { app.swipeDown() }
            XCTAssertEqual(tools.value as? String, "demo")
            for _ in 0..<4 where !secret.exists { app.swipeUp() }
            XCTAssertEqual((secret.value as? String)?.count, "qa-placeholder".count)
            tap("Save")
        }
        tap("Options for Apple disposable"); tap("Edit")
        label.tap(); label.typeText(" edited")
        tap("Save")
        tap("Keep editing")
        XCTAssertTrue(label.exists)
        tap("Save")
        tap("Save without token")
        tap("Options for Apple disposable edited"); tap("Remove"); app.alerts.buttons["Remove"].tap()
        XCTAssertTrue(app.buttons["Options for Apple disposable edited"].waitForNonExistence(timeout: 10))
        if failedWrite {
            XCTAssertTrue(app.buttons["Try again"].waitForExistence(timeout: 10))
            XCTAssertFalse(app.buttons["Options for Apple QA Learn iOS"].exists)
            tap("Try again")
        }
        XCTAssertTrue(app.buttons["Options for Apple QA Learn iOS"].waitForExistence(timeout: 10))
        tap("Add remote server")
        XCTAssertTrue(app.textFields["Connection name"].waitForExistence(timeout: 5))
        for _ in 0..<5 where !secret.exists { app.swipeUp() }
        XCTAssertTrue(secret.exists)
        let newToken = secret.value as? String ?? ""
        XCTAssertTrue(newToken.isEmpty || newToken == secret.placeholderValue)
        for _ in 0..<5 where !label.isHittable { app.swipeDown() }
        label.tap(); label.typeText("Unfinished")
        tap("Cancel"); tap("Discard changes")
        XCTAssertTrue(app.buttons["Options for Apple QA Learn iOS"].exists)
    }

    /// Use CenterAuth's disposable profile with its form credentials populated by the local fixture.
    func testMCPConsentReturnsToSelectedServer() throws {
        try XCTSkipUnless(ProcessInfo.processInfo.environment["GAIA_LOCAL_MCP_CONSENT"] == "1")
        func openAccounts() {
            tap("More"); tap("Integrations"); tap("MCP servers")
        }
        func connect(choosing decision: String) {
            tap("Connect profiles")
            let system = XCUIApplication(bundleIdentifier: "com.apple.springboard")
            let prompt = system.alerts.buttons["Continue"].firstMatch
            if prompt.waitForExistence(timeout: 5) { prompt.tap() }
            let safari = XCUIApplication(bundleIdentifier: "com.apple.SafariViewService")
            let embedded = app.webViews.buttons[decision].firstMatch
            let button = embedded.waitForExistence(timeout: 5) ? embedded : safari.webViews.buttons[decision].firstMatch
            XCTAssertTrue(button.waitForExistence(timeout: 15))
            button.tap()
        }
        openAccounts()
        connect(choosing: "Sign in and allow profile access")
        let disconnect = app.buttons["Disconnect profiles"]
        XCTAssertTrue(disconnect.waitForExistence(timeout: 30))
        app.terminate(); app.launch()
        openAccounts()
        XCTAssertTrue(disconnect.waitForExistence(timeout: 10))
        disconnect.tap()
        app.alerts.buttons["Disconnect"].tap()
        XCTAssertTrue(app.buttons["Connect profiles"].waitForExistence(timeout: 10))
        connect(choosing: "Cancel")
        let denial = app.alerts["Connection update"]
        XCTAssertTrue(denial.waitForExistence(timeout: 30))
        XCTAssertTrue(denial.staticTexts["Permission wasn’t granted. You can connect again at any time."].exists)
        denial.buttons["OK"].tap()
        app.terminate(); app.launch()
        openAccounts()
        XCTAssertTrue(app.buttons["Connect profiles"].waitForExistence(timeout: 10))
    }

    func testMCPLearnDecisionsOnLocalFixture() throws {
        try XCTSkipUnless(ProcessInfo.processInfo.environment["GAIA_LOCAL_MCP_UI"] == "1")
        tap("Home"); tap("New chat")
        let marker = String(UUID().uuidString.prefix(8))
        for (index, decision) in ["Approve", "Reject"].enumerated() {
            let composer = app.textFields["Ask GAIA"].firstMatch
            XCTAssertTrue(composer.waitForExistence(timeout: 15))
            composer.tap()
            composer.typeText("Azure Functions HTTP triggers Apple QA " + marker + "-" + String(index))
            tap("chat.composer.send")
            let button = app.buttons[decision].firstMatch
            XCTAssertTrue(button.waitForExistence(timeout: 40), "Expected a fresh native MCP approval")
            if decision == "Reject" {
                app.terminate(); app.launch()
                tap("Home"); tap("Continue,")
                XCTAssertTrue(button.waitForExistence(timeout: 20))
            }
            XCTAssertTrue(app.staticTexts["user_mcp_call_tool"].exists)
            XCTAssertTrue(app.staticTexts["microsoft_docs_search"].exists)
            XCTAssertTrue(button.isEnabled)
            tap(decision)
            XCTAssertTrue(button.waitForNonExistence(timeout: 25))
        }
    }

    func testIntegrationProviderDetailNavigation() {
        tap("More")
        tap("Integrations")
        XCTAssertTrue(app.navigationBars["Integrations"].waitForExistence(timeout: 5))
        snapshot("Integrations-provider-overview")

        for (provider, title) in [("google", "Google"), ("microsoft", "Microsoft")] {
            tap("integrations.\(provider).manage")
            XCTAssertTrue(app.navigationBars[title].waitForExistence(timeout: 5))
            snapshot("Integrations-\(provider)-detail")
            back()
            XCTAssertTrue(app.navigationBars["Integrations"].waitForExistence(timeout: 5))
            XCTAssertTrue(app.buttons["integrations.\(provider).manage"].exists)
        }
    }

    /// Requires an already linked QA account with Calendar read access.
    func testLinkedCalendarPickerLoadsOnExpansion() throws {
        let provider = ProcessInfo.processInfo.environment["GAIA_UI_LINKED_PROVIDER"]
        try XCTSkipUnless(provider == "google" || provider == "microsoft", "Choose a linked calendar provider")
        let selected = try XCTUnwrap(provider)

        let integrations = app.buttons.matching(NSPredicate(format: "label BEGINSWITH 'Integrations,'")).firstMatch
        for _ in 0..<3 {
            if integrations.isHittable { break }
            tap("More")
            if integrations.waitForExistence(timeout: 3) && integrations.isHittable { break }
        }
        XCTAssertTrue(integrations.isHittable, "Open Integrations from the More tab")
        integrations.tap()
        tap("integrations.\(selected).manage")
        let defaults = app.buttons.matching(NSPredicate(
            format: "label BEGINSWITH %@", "Defaults,"
        )).firstMatch
        for _ in 0..<6 {
            if defaults.exists && defaults.isHittable { break }
            app.swipeUp()
        }
        XCTAssertTrue(defaults.isHittable)
        defaults.tap()

        let picker = app.buttons["integrations.calendar.picker"]
        for _ in 0..<6 {
            if picker.exists && picker.isHittable { break }
            app.swipeUp()
        }
        XCTAssertTrue(picker.waitForExistence(timeout: 10), "Expanding Defaults must expose the calendar picker")
        picker.tap()
        let choices = app.buttons.matching(identifier: "integrations.calendar.option")
        XCTAssertTrue(choices.firstMatch.waitForExistence(timeout: 5))
        let previous = choices.allElementsBoundByIndex.first(where: { $0.isSelected })?.label
        guard let alternative = choices.allElementsBoundByIndex.first(where: { !$0.isSelected }) else {
            throw XCTSkip("Changing and discarding a selection needs a different calendar")
        }
        alternative.tap()
        let discard = app.buttons["Discard calendar change"]
        for _ in 0..<4 {
            if discard.isHittable { break }
            app.swipeUp()
        }
        XCTAssertTrue(discard.isHittable)
        discard.tap()
        XCTAssertFalse(app.buttons["Save preferred calendar"].exists)
        picker.tap()
        XCTAssertTrue(choices.firstMatch.waitForExistence(timeout: 10))
        XCTAssertEqual(choices.allElementsBoundByIndex.first(where: { $0.isSelected })?.label, previous)
    }

    func testAccountDevicesAndStatus() {
        tap("More")
        tap("Integrations"); scrollSnapshot("Integrations"); back()
        tap("Account Access"); scrollSnapshot("Account-access"); back()
        tap("System Status"); scrollSnapshot("System-status"); back()
        tap("Memory"); scrollSnapshot("Memory"); back()
        // More preserves its scroll position; Connected Devices is above Memory.
        app.swipeDown()
        app.swipeDown()
        tap("Connected Devices"); snapshot("Devices-overview")
        for title in ["Devices", "Live", "Rules", "Events", "Commands", "Overview"] {
            // Reopen the overview so each tab starts at the top independently.
            back(); tap("Connected Devices")
            tap(title); scrollSnapshot("Devices-" + title)
        }
        tap("Enroll device"); scrollSnapshot("Device-enrollment"); tap("Close")
    }

    func testDetailSheetsAndEditors() {
        tap("Chats"); tap("New chat")
        tap("Conversation options"); tap("Chat settings"); snapshot("New-chat-settings")
        XCTAssertTrue(app.navigationBars["New chat settings"].exists)
        tap("Done"); back()
        tap("Home"); tap("Continue,")
        tap("Conversation options"); tap("Chat settings"); snapshot("Chat-settings")
        tap("Edit Instructions"); snapshot("Chat-instructions"); tap("Cancel"); tap("Close")
        tap("Voice options"); snapshot("Inline-voice-options"); tap("Done"); back()
        tap("Chats"); tap("New chat")
        tap("Choose Assistant"); snapshot("Assistant-picker"); tap("Close"); back()
        tap("Create"); tap("Media Library")
        let tile = app.buttons.matching(NSPredicate(format: "identifier BEGINSWITH %@", "media.item.")).firstMatch
        XCTAssertTrue(tile.waitForExistence(timeout: 12))
        tile.tap(); scrollSnapshot("Media-detail"); tap("Close"); back()
        tap("Speech"); tap("Transcribe"); tap("Options & Accuracy")
        scrollSnapshot("Transcription-options"); back(); back()
        tap("More"); tap("Account Access")
        tap("Change Account Email"); snapshot("Change-email"); tap("Cancel")
        tap("Add Another Passkey"); snapshot("Add-passkey"); tap("Cancel"); back()
        tap("System Status"); tap("Technical Details"); scrollSnapshot("System-diagnostics")
    }

    func testAdaptiveLayouts() {
        // Text size is supplied through simctl for the accessibility run.
        tap("Home"); scrollSnapshot("Adaptive-Home")
        tap("More"); scrollSnapshot("Adaptive-More")
        tap("Settings"); scrollSnapshot("Adaptive-Settings"); back()
        tap("Create"); snapshot("Adaptive-Create")
        tap("Prompts"); scrollSnapshot("Adaptive-Prompts"); back()
        tap("Speech"); tap("Transcribe"); scrollSnapshot("Adaptive-Transcribe"); back(); back()
        tap("Voice"); tap("Voice Call"); snapshot("Adaptive-Call-setup"); back()
        tap("Chats"); snapshot("Adaptive-Chats")
    }

    func testSecondaryAdaptiveControls() {
        tap("Create"); tap("Prompts")
        let delete = app.buttons["Delete"].firstMatch
        for _ in 0..<12 {
            if delete.exists && delete.isHittable { break }
            app.swipeUp()
        }
        XCTAssertTrue(delete.isHittable)
        snapshot("Prompt-card-actions")
        back(); tap("Speech"); snapshot("Speech-adaptive-labels"); back()
        tap("More"); tap("Connected Devices"); tap("Rules"); tap("Create Rule")
        snapshot("Rule-editor-top")
        let limit = app.textFields["Hourly Attempt Limit value"].firstMatch
        for _ in 0..<14 {
            if limit.exists && limit.isHittable { break }
            app.swipeUp()
        }
        XCTAssertTrue(limit.isHittable)
        snapshot("Rule-safety-controls")
        tap("Cancel")
    }

    func testAdditionalSheets() {
        tap("Chats"); tap("New chat")
        let composer = app.textFields["Ask GAIA"].firstMatch
        XCTAssertTrue(composer.waitForExistence(timeout: 5))
        composer.tap()
        composer.typeText("Unsent layout review.\nSecond line.\nThird line.")
        if !app.navigationBars["Compose"].exists { tap("Expand composer") }
        XCTAssertTrue(app.navigationBars["Compose"].waitForExistence(timeout: 5))
        let sendButtons = app.buttons.matching(identifier: "chat.composer.send").allElementsBoundByIndex
        XCTAssertEqual(sendButtons.last(where: { $0.isHittable })?.label, "Send message")
        XCTAssertTrue(app.buttons.matching(identifier: "chat.composer.actions").allElementsBoundByIndex.contains(where: { $0.isHittable }))
        snapshot("Expanded-composer")
        tap("Done")
        back()
        tap("Create"); tap("Prompts")
        tap("View prompt:")
        snapshot("Prompt-detail-top")
        app.scrollViews["prompt.detail.scroll"].swipeUp()
        snapshot("Prompt-detail-lower")
        tap("Open Full"); snapshot("Prompt-full-text"); tap("Close")
        tap("Close"); back()
        tap("More"); tap("Connected Devices"); tap("Rules"); tap("Create Rule")
        for _ in 0..<8 {
            if app.buttons["Remove effect"].firstMatch.isHittable { break }
            app.swipeUp()
        }
        XCTAssertTrue(app.buttons["Remove effect"].firstMatch.isHittable)
        snapshot("Rule-effect-controls")
        tap("Cancel"); app.scrollViews.firstMatch.swipeUp(); snapshot("Rule-metrics")
        back(); tap("Connected Devices"); tap("Live")
        let history = app.buttons.matching(NSPredicate(format: "label CONTAINS %@", "Recordings & Analyses")).firstMatch
        for _ in 0..<8 {
            if history.exists && history.isHittable { break }
            app.swipeUp()
        }
        XCTAssertTrue(history.isHittable)
        history.tap(); scrollSnapshot("Camera-history"); tap("Done")
    }

    func testVoiceSetupAndNotifications() {
        tap("Voice"); snapshot("Voice-hub")
        tap("Voice Call"); snapshot("Call-setup"); back()
        tap("Live Translation"); scrollSnapshot("Voice-translation"); back()
        tap("More"); tap("Notifications"); scrollSnapshot("Notifications")
    }
}

final class SelfHostedSignInTests: XCTestCase {
    func testSignedInActivityNavigation() throws {
        let env = ProcessInfo.processInfo.environment
        try XCTSkipUnless(env["GAIA_ACTIVITY_NAVIGATION"] == "1" && env["GAIA_QA_APPROVED_ORIGIN"] != nil,
                          "Requires a disposable signed-in Activity account")
        let app = XCUIApplication()
        app.launch()
        continueAfterFailure = false
        let more = app.buttons["More"].firstMatch
        XCTAssertTrue(more.waitForExistence(timeout: 15))
        more.tap()
        let link = app.descendants(matching: .any).matching(identifier: "navigation.activity").firstMatch
        XCTAssertTrue(link.waitForExistence(timeout: 15))
        link.tap()
        XCTAssertTrue(app.navigationBars["Activity"].waitForExistence(timeout: 10))
        for title in ["Monitoring", "History", "Now"] {
            let filter = app.segmentedControls.buttons[title].firstMatch
            XCTAssertTrue(filter.waitForExistence(timeout: 10))
            filter.tap()
            let image = XCTAttachment(screenshot: XCUIScreen.main.screenshot())
            image.name = "Activity " + title
            image.lifetime = .keepAlways
            add(image)
        }
        let delegate = app.buttons["activity.delegate"]
        XCTAssertTrue(delegate.waitForExistence(timeout: 10))
        delegate.tap()
        XCTAssertTrue(app.navigationBars["Delegate work"].waitForExistence(timeout: 10))
        app.buttons["Cancel"].firstMatch.tap()
        app.buttons["Home"].firstMatch.tap()
    }

    func testAccountAccessOnSignedInLocalServer() throws {
        let server = ProcessInfo.processInfo.environment["GAIA_QA_SERVER"].flatMap(URL.init(string:))
        try XCTSkipUnless(server?.scheme == "https" && server?.host == "localhost")
        let app = XCUIApplication()
        app.launch()
        let more = app.buttons["More"].firstMatch
        try XCTSkipUnless(more.waitForExistence(timeout: 10), "Requires a signed-in local test account")
        more.tap()
        let access = app.buttons.matching(NSPredicate(format: "label BEGINSWITH %@", "Account Access")).firstMatch
        XCTAssertTrue(access.waitForExistence(timeout: 8))
        access.tap()
        XCTAssertTrue(app.navigationBars["Account Access"].firstMatch.waitForExistence(timeout: 12))
    }

    func testSignedInIdentityWorkerImpactAndSource() throws {
        let env = ProcessInfo.processInfo.environment
        guard let origin = env["GAIA_QA_APPROVED_ORIGIN"], origin == env["GAIA_QA_SERVER"],
              let id = env["GAIA_QA_PARITY_ENTRY"], let query = env["GAIA_QA_PARITY_SEARCH"],
              let related = env["GAIA_QA_PARITY_RELATED"], let message = env["GAIA_QA_PARITY_MESSAGE"],
              let impacted = env["GAIA_QA_PARITY_TENDENCY"] else {
            throw XCTSkip("Requires an approved signed-in preview with linked journal entries")
        }
        continueAfterFailure = false
        let app = XCUIApplication()
        app.launch()
        try openPreviewIdentity(app, origin: origin)
        func capture(_ title: String) {
            let shot = XCTAttachment(screenshot: XCUIScreen.main.screenshot())
            shot.name = title
            shot.lifetime = .keepAlways
            add(shot)
        }
        let worker = app.descendants(matching: .any).matching(identifier: "identity.worker").firstMatch
        for _ in 0..<10 where !worker.isHittable { app.swipeUp() }
        XCTAssertTrue(worker.exists)
        capture("Identity reflection worker")
        for _ in 0..<10 where !app.buttons["Journal"].isHittable { app.swipeDown() }
        app.buttons["Journal"].tap()
        let search = app.textFields["Search journal"]
        XCTAssertTrue(search.waitForExistence(timeout: 15))
        search.tap()
        search.typeText(query + "\n")
        let entry = app.buttons["identity.entry." + id].firstMatch
        XCTAssertTrue(entry.waitForExistence(timeout: 25))
        let reset = app.buttons["Reset identity journal…"]
        for _ in 0..<7 where !reset.isHittable { app.swipeUp() }
        reset.tap()
        let tendency = app.descendants(matching: .any).matching(identifier: "identity.impact." + impacted).firstMatch
        XCTAssertTrue(tendency.waitForExistence(timeout: 20))
        capture("Identity affected tendencies")
        app.buttons["Cancel"].tap()
        for _ in 0..<8 where !entry.isHittable { app.swipeDown() }
        entry.tap()
        let link = app.buttons["identity.related." + related].firstMatch
        for _ in 0..<10 where !link.isHittable { app.swipeUp() }
        XCTAssertTrue(link.exists)
        link.tap()
        let source = app.buttons["Open source conversation"].firstMatch
        for _ in 0..<7 where !source.isHittable { app.swipeUp() }
        XCTAssertTrue(source.exists)
        source.tap()
        let marker = app.descendants(matching: .any).matching(identifier: "identity.source." + message).firstMatch
        XCTAssertTrue(marker.waitForExistence(timeout: 25))
        XCTAssertTrue(marker.isHittable)
        capture("Identity exact source message")
    }

    func testSignedInNamedIdentityImpact() throws {
        let env = ProcessInfo.processInfo.environment
        guard let origin = env["GAIA_QA_APPROVED_ORIGIN"], origin == env["GAIA_QA_SERVER"],
              let name = env["GAIA_QA_PARITY_ASSISTANT_NAME"],
              let tendency = env["GAIA_QA_PARITY_ASSISTANT_TENDENCY"] else { throw XCTSkip("Requires an approved named preview identity") }
        continueAfterFailure = false
        let app = XCUIApplication()
        app.launch()
        try openPreviewIdentity(app, origin: origin)
        app.buttons["Create"].firstMatch.tap()
        let gallery = app.buttons.matching(NSPredicate(format: "label BEGINSWITH %@", "Assistants")).firstMatch
        for _ in 0..<5 where !gallery.isHittable { app.swipeDown() }
        gallery.tap()
        let assistant = app.buttons.matching(NSPredicate(format: "label CONTAINS[c] %@", name)).firstMatch
        XCTAssertTrue(assistant.waitForExistence(timeout: 15))
        assistant.tap()
        let identity = app.buttons["View identity"].firstMatch
        XCTAssertTrue(identity.waitForExistence(timeout: 10))
        identity.tap()
        XCTAssertTrue(app.buttons["identity.mode"].waitForExistence(timeout: 20))
        app.buttons["Journal"].tap()
        let search = app.textFields["Search journal"]
        XCTAssertTrue(search.waitForExistence(timeout: 12))
        search.tap()
        search.typeText("private QA unmatched preview filter\n")
        let reset = app.buttons["Reset identity journal…"]
        for _ in 0..<8 where !reset.isHittable { app.swipeUp() }
        reset.tap()
        let impacted = app.descendants(matching: .any).matching(identifier: "identity.impact." + tendency).firstMatch
        XCTAssertTrue(impacted.waitForExistence(timeout: 20))
        let shot = XCTAttachment(screenshot: XCUIScreen.main.screenshot())
        shot.name = "Identity named assistant impact"
        shot.lifetime = .keepAlways
        add(shot)
        app.buttons["Cancel"].tap()
    }

    func testSignedInIdentityMenus() throws {
        let env = ProcessInfo.processInfo.environment
        guard let origin = env["GAIA_QA_APPROVED_ORIGIN"], origin == env["GAIA_QA_SERVER"],
              let appearance = env["GAIA_QA_IDENTITY_APPEARANCE"], ["light", "dark"].contains(appearance) else {
            throw XCTSkip("Requires an approved, signed-in preview and explicit simulator appearance")
        }
        continueAfterFailure = false
        let app = XCUIApplication()
        app.launch()
        try openPreviewIdentity(app, origin: origin)
        let mode = app.buttons["identity.mode"]
        let destination = app.buttons["identity.destination"]
        func capture(_ name: String) {
            let image = XCTAttachment(screenshot: XCUIScreen.main.screenshot())
            image.name = "Adaptive Identity " + appearance.capitalized + " " + name
            image.lifetime = .keepAlways
            add(image)
        }
        XCTAssertTrue(mode.waitForExistence(timeout: 25))
        XCTAssertGreaterThanOrEqual(mode.frame.height, 44)
        XCTAssertGreaterThanOrEqual(destination.frame.height, 44)
        mode.tap()
        let current = app.buttons["Recall and form new memories"].firstMatch
        XCTAssertTrue(current.waitForExistence(timeout: 8))
        XCTAssertTrue(app.buttons["Recall only"].firstMatch.exists)
        XCTAssertTrue(app.buttons["Off"].firstMatch.exists)
        capture("Mode Menu")
        // Leave the shared account's consent unchanged.
        app.coordinate(withNormalizedOffset: CGVector(dx: 0.05, dy: 0.85)).tap()
        destination.tap()
        let project = app.buttons["Private archive"].firstMatch
        XCTAssertTrue(app.buttons["General profile"].firstMatch.waitForExistence(timeout: 8))
        capture("Destination Menu")
        // At larger text sizes the system menu materializes only visible projects.
        for _ in 0..<10 where !project.isHittable { app.swipeUp() }
        XCTAssertTrue(project.isHittable)
        project.tap()
        XCTAssertTrue(destination.label.contains("Private archive") || (destination.value as? String) == "Private archive")
        destination.tap()
        XCTAssertTrue(app.buttons["General profile"].waitForExistence(timeout: 8))
        capture("Selected Project")
        app.buttons["General profile"].tap()
        XCTAssertTrue(destination.label.contains("General profile") || (destination.value as? String) == "General profile")
    }

    func testSignedInIdentityPreviews() throws {
        let env = ProcessInfo.processInfo.environment
        guard let origin = env["GAIA_QA_APPROVED_ORIGIN"], origin == env["GAIA_QA_SERVER"],
              let id = env["GAIA_QA_IDENTITY_ENTRY_ID"], let query = env["GAIA_QA_IDENTITY_SEARCH"] else {
            throw XCTSkip("Requires an explicitly approved, signed-in preview account")
        }
        continueAfterFailure = false
        let app = XCUIApplication()
        app.launch()
        try openPreviewIdentity(app, origin: origin)
        XCTAssertTrue(app.buttons["identity.mode"].waitForExistence(timeout: 15))
        func capture(_ title: String) {
            let attachment = XCTAttachment(screenshot: XCUIScreen.main.screenshot())
            attachment.name = title
            attachment.lifetime = .keepAlways
            add(attachment)
        }
        capture("Adaptive Identity Overview")
        app.buttons["Journal"].tap()
        let search = app.textFields["Search journal"]
        XCTAssertTrue(search.waitForExistence(timeout: 12))
        let first = app.buttons.matching(NSPredicate(format: "identifier BEGINSWITH %@", "identity.entry.")).firstMatch
        XCTAssertTrue(first.waitForExistence(timeout: 15))
        capture("Adaptive Identity Journal")
        search.tap()
        search.typeText(query + "\n")
        let entry = app.buttons["identity.entry." + id].firstMatch
        XCTAssertTrue(entry.waitForExistence(timeout: 30))
        let reset = app.buttons["Reset identity journal…"].firstMatch
        for _ in 0..<6 where !reset.isHittable { app.swipeUp() }
        reset.tap()
        XCTAssertTrue(app.buttons["Reset all destinations"].waitForExistence(timeout: 60))
        XCTAssertTrue(app.staticTexts.containing(NSPredicate(format: "label CONTAINS %@", "Shared lessons affected")).firstMatch.exists)
        capture("Adaptive Identity Reset Preview")
        app.buttons["Cancel"].tap()
        for _ in 0..<6 where !entry.isHittable { app.swipeDown() }
        entry.tap()
        XCTAssertTrue(app.buttons["Open source conversation"].waitForExistence(timeout: 10))
        capture("Adaptive Identity Evidence")
        let forget = app.buttons["Forget entry…"].firstMatch
        for _ in 0..<8 where !forget.isHittable { app.swipeUp() }
        forget.tap()
        XCTAssertTrue(app.buttons["Forget entry"].waitForExistence(timeout: 60))
        XCTAssertTrue(app.staticTexts.containing(NSPredicate(format: "label CONTAINS %@", "Dependent entries affected")).firstMatch.exists)
        capture("Adaptive Identity Forget Preview")
        app.buttons["Cancel"].tap()
        XCTAssertTrue(forget.exists)

        if env["GAIA_QA_IDENTITY_VOICE_ROUTES"] == "1" {
            app.navigationBars.buttons.element(boundBy: 0).tap()
            for _ in 0..<6 where !app.buttons["Overview"].isHittable { app.swipeDown() }
            app.buttons["Overview"].tap()
            let disclosure = app.buttons["Voice and Fresh chats"]
            for _ in 0..<8 where !disclosure.isHittable { app.swipeUp() }
            disclosure.tap()
            for route in ["Live Voice", "Realtime gateway", "Provider-direct"] {
                let label = app.descendants(matching: .any).matching(NSPredicate(format: "label BEGINSWITH %@", route)).firstMatch
                for _ in 0..<5 where !label.isHittable { app.swipeUp() }
                XCTAssertTrue(label.exists)
            }
            capture("Adaptive Identity Voice Routes")
        }
    }

    private func openPreviewIdentity(_ app: XCUIApplication, origin: String) throws {
        let more = app.buttons["More"].firstMatch
        XCTAssertTrue(more.waitForExistence(timeout: 15))
        more.tap()
        let settings = app.buttons.matching(NSPredicate(format: "label BEGINSWITH %@", "Settings")).firstMatch
        for _ in 0..<6 where !settings.isHittable { app.swipeUp() }
        settings.tap()
        let website = app.descendants(matching: .any).matching(identifier: "server.website").firstMatch
        XCTAssertTrue(website.waitForExistence(timeout: 10))
        XCTAssertEqual(website.value as? String, origin)
        let identity = app.buttons["GAIA Identity"].firstMatch
        for _ in 0..<6 where !identity.isHittable { app.swipeUp() }
        identity.tap()
    }

    func testLocalBrowserRoundTrip() throws {
        let environment = ProcessInfo.processInfo.environment
        try XCTSkipIf(environment["GAIA_QA_SERVER"] == nil, "Requires an isolated local deployment")
        let server = try XCTUnwrap(environment["GAIA_QA_SERVER"].flatMap(URL.init(string:)))
        // Sending fixture credentials outside loopback requires an explicit matching HTTPS origin.
        let approvedOrigin = environment["GAIA_QA_APPROVED_ORIGIN"]
        try XCTSkipUnless(server.scheme == "https" && server.host != nil && server.user == nil &&
                          server.password == nil && server.query == nil && server.fragment == nil &&
                          (server.path.isEmpty || server.path == "/") &&
                          (server.host == "localhost" || server.absoluteString == approvedOrigin))
        let account = try XCTUnwrap(environment["GAIA_QA_EMAIL"])
        let password = try XCTUnwrap(environment["GAIA_QA_PASSWORD"])
        addUIInterruptionMonitor(withDescription: "Dismiss an optional save-password prompt") { alert in
            let later = alert.buttons["Not Now"].firstMatch
            guard later.exists else { return false }
            later.tap()
            return true
        }
        continueAfterFailure = false

        let app = XCUIApplication()
        let system = XCUIApplication(bundleIdentifier: "com.apple.springboard")
        app.launch()
        if system.alerts.buttons["Not Now"].waitForExistence(timeout: 2) { system.alerts.buttons["Not Now"].tap() }
        let pick = app.buttons["login.server"]
        if pick.waitForExistence(timeout: 5) {
            pick.tap()
        } else {
            let more = app.buttons["More"].firstMatch
            XCTAssertTrue(more.waitForExistence(timeout: 15), "Expected either sign-in or a restored local QA session")
            more.tap()
            let settings = app.buttons.matching(NSPredicate(format: "label BEGINSWITH %@", "Settings")).firstMatch
            if !settings.isHittable { app.swipeUp() }
            XCTAssertTrue(settings.waitForExistence(timeout: 5))
            settings.tap()
            let website = app.descendants(matching: .any).matching(identifier: "server.website").firstMatch
            XCTAssertTrue(website.waitForExistence(timeout: 5))
            let current = try XCTUnwrap(website.value as? String)
            let prior = environment["GAIA_QA_PREVIOUS_ORIGIN"]
            try XCTSkipUnless(current == server.absoluteString || current == prior, "Use a dedicated test installation with an explicitly approved existing server")
            app.buttons["Change server"].tap()
            app.buttons["Sign out and change server"].tap()
        }
        let field = app.textFields["Server address"]
        XCTAssertTrue(field.waitForExistence(timeout: 8))
        field.tap()
        field.typeText(server.absoluteString + "\n")
        let confirm = app.buttons["Connect"]
        XCTAssertTrue(confirm.waitForExistence(timeout: 14))
        let website = app.descendants(matching: .any).matching(identifier: "server.website").firstMatch
        let confirmed = try XCTUnwrap((website.value as? String).flatMap(URL.init(string:)))
        XCTAssertEqual(confirmed.scheme, server.scheme)
        XCTAssertEqual(confirmed.host, server.host)
        XCTAssertEqual(confirmed.port, server.port)
        XCTAssertTrue(app.staticTexts["server.sharedSignIn"].exists)
        XCTAssertFalse(app.descendants(matching: .any).matching(identifier: "server.issuer").firstMatch.exists)
        confirm.tap()
        let signIn = app.buttons["Sign in to GAIA"]
        XCTAssertTrue(signIn.waitForExistence(timeout: 10))
        signIn.tap()
        if system.alerts.buttons["Continue"].waitForExistence(timeout: 4) { system.alerts.buttons["Continue"].tap() }

        // Safari can expose a toolbar WebView before the actual login document. Query the
        // remote sheet by its actionable controls instead of binding to that first WebView.
        let browser = XCUIApplication(bundleIdentifier: "com.apple.SafariViewService")
        let label = "Sign In with Email"
        let choices = [app, browser]
        let deadline = Date().addingTimeInterval(35)
        while Date() < deadline && !app.buttons["Chats"].firstMatch.exists {
            if let host = choices.first(where: { $0.secureTextFields.firstMatch.exists }) {
                let secure = host.secureTextFields.firstMatch
                let labeledEmail = host.textFields["Email"].firstMatch
                let email = labeledEmail.exists ? labeledEmail : host.textFields.firstMatch
                XCTAssertTrue(email.waitForExistence(timeout: 5))
                email.tap()
                email.typeText(account)
                // The hosted sheet can resize for the iPad keyboard while the field gains focus.
                if (email.value as? String) != account {
                    email.tap()
                    email.typeKey("a", modifierFlags: .command)
                    email.typeText(account)
                }
                XCTAssertTrue((email.value as? String) == account, "Expected the complete QA email in the hosted form")
                // Return to the original form layout before tapping the password field.
                let heading = host.staticTexts.matching(NSPredicate(format: "label ==[c] %@", "Sign in with email")).firstMatch
                if heading.exists && heading.isHittable { heading.tap() }
                secure.tap()
                secure.typeText(password)
                // Move focus off the form so the keyboard does not cover the submit control.
                if heading.exists && heading.isHittable { heading.tap() }
                host.buttons["Sign in"].firstMatch.tap()
                break
            }
            if let host = choices.first(where: { $0.buttons["Visit Site"].firstMatch.exists }) {
                host.buttons["Visit Site"].firstMatch.tap()
            } else if let host = choices.first(where: { $0.buttons[label].firstMatch.exists }) {
                host.buttons[label].firstMatch.tap()
            } else {
                RunLoop.current.run(until: Date().addingTimeInterval(0.5))
            }
        }
        let chats = app.buttons["Chats"].firstMatch
        let returnDeadline = Date().addingTimeInterval(25)
        while !chats.exists && Date() < returnDeadline {
            if let host = ([system] + choices).first(where: { $0.alerts.buttons["Not Now"].firstMatch.exists }) {
                let later = host.alerts.buttons["Not Now"].firstMatch
                if later.exists && later.isHittable { later.tap() }
            } else {
                RunLoop.current.run(until: Date().addingTimeInterval(0.3))
            }
        }
        XCTAssertTrue(chats.exists, "The browser must return to the signed-in app")

        if let wording = environment["GAIA_QA_IDENTITY_SEARCH"],
           let correction = environment["GAIA_QA_IDENTITY_CORRECTION"] {
            app.buttons["More"].firstMatch.tap()
            let settings = app.buttons.matching(NSPredicate(format: "label BEGINSWITH %@", "Settings")).firstMatch
            for _ in 0..<6 where !settings.isHittable { app.swipeUp() }
            settings.tap()
            let identity = app.buttons["GAIA Identity"].firstMatch
            for _ in 0..<6 where !identity.isHittable { app.swipeUp() }
            identity.tap()
            XCTAssertTrue(app.buttons["Journal"].waitForExistence(timeout: 15))
            app.buttons["Journal"].tap()
            let search = app.textFields["Search journal"]
            XCTAssertTrue(search.waitForExistence(timeout: 15))
            search.tap()
            search.typeText(wording + "\n")
            let entry = environment["GAIA_QA_IDENTITY_ENTRY_ID"].map { app.buttons["identity.entry." + $0].firstMatch }
                ?? app.buttons.containing(NSPredicate(format: "label CONTAINS[c] %@", wording)).firstMatch
            XCTAssertTrue(entry.waitForExistence(timeout: 60))
            entry.tap()
            let edit = app.buttons["Correct wording…"]
            for _ in 0..<8 where !edit.isHittable { app.swipeUp() }
            edit.tap()
            let field = app.textViews.firstMatch
            XCTAssertTrue(field.waitForExistence(timeout: 8))
            XCTAssertFalse(app.buttons["Continue from this revision"].exists)
            XCTAssertFalse(app.buttons["Save"].isEnabled)
            field.tap()
            field.typeKey("a", modifierFlags: .command)
            field.typeText(correction)
            app.buttons["Save"].tap()
            let saved = app.staticTexts[correction].firstMatch
            for _ in 0..<6 where !saved.isHittable { app.swipeDown() }
            XCTAssertTrue(saved.waitForExistence(timeout: 10))
            let source = app.buttons["Open source conversation"]
            for _ in 0..<6 where !source.isHittable { app.swipeUp() }
            XCTAssertTrue(source.exists)
            source.tap()
            XCTAssertFalse(app.buttons["Correct wording…"].exists)
        }
        app.terminate()
        app.launch()
        XCTAssertTrue(app.buttons["Chats"].firstMatch.waitForExistence(timeout: 30), "The selected server and session must survive relaunch")
        if let project = environment["GAIA_QA_MEMORY_PROJECT"] {
            app.buttons["More"].firstMatch.tap()
            let memory = app.buttons.matching(NSPredicate(format:"label BEGINSWITH %@", "Memory")).firstMatch
            // SwiftUI creates offscreen list rows as the user scrolls.
            for _ in 0..<5 {
                if memory.exists && memory.isHittable { break }
                app.swipeUp()
            }
            XCTAssertTrue(memory.exists && memory.isHittable, "Memory must be reachable from More")
            memory.tap()
            let picker = app.buttons["organizeScope"]
            XCTAssertTrue(picker.waitForExistence(timeout: 12))
            if !picker.isHittable { app.swipeUp() }
            picker.tap()
            app.buttons[project].firstMatch.tap()
            app.buttons["Organize now"].tap()
            XCTAssertTrue(app.staticTexts[project + " · Nothing pending."].waitForExistence(timeout: 12))
            let image = XCTAttachment(screenshot: app.screenshot())
            image.name = "Memory settings on the preview server"
            image.lifetime = .keepAlways
            add(image)
        }
    }
}
