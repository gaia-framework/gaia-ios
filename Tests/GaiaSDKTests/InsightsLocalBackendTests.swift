import Foundation
import GaiaSDK
import XCTest

/// The owner and its memory grant are disposable. Never run against an existing account.
final class InsightsLocalBackendTests: XCTestCase {
    private func fixture() throws -> InsightsClient {
        let environment = ProcessInfo.processInfo.environment
        guard let address = environment["GAIA_INSIGHTS_FIXTURE_API"] else {
            throw XCTSkip("Run the Framework Insights.local.mts fixture with a disposable owner.")
        }
        let url = try XCTUnwrap(URL(string: address))
        guard url.scheme == "http", url.host == "127.0.0.1", url.port != nil,
              url.path == "/api/v1", url.user == nil, url.password == nil else {
            throw NetworkError.invalidURL
        }
        let token = try XCTUnwrap(environment["GAIA_INSIGHTS_FIXTURE_TOKEN"])
        return GaiaClient(endpoint: url) { _ in token }.insights
    }

    func testWorkingHoursOnDisposableOwner() async throws {
        try XCTSkipUnless(ProcessInfo.processInfo.environment["GAIA_INSIGHTS_HOURS_SAVE"] == "1")
        let api = try fixture()
        let original = try await api.continuity()
        let defaults = try XCTUnwrap(original.workSchedule)
        let originalZone = try await api.preferences().timeZone
        let target = [InsightWorkday(day: 1, start: "22:00", end: "06:00"), .init(day: 5)]
        let targetZone = originalZone == "America/Los_Angeles" ? "Europe/Paris" : "America/Los_Angeles"
        let zone = original.timeZone == nil ? nil : targetZone
        if let initial = original.timeZone { XCTAssertEqual(initial, originalZone) }
        let saved = try await api.updateContinuity(.settings(workSchedule: target, timeZone: zone), on: original)
        XCTAssertEqual(saved.timeZone, zone)
        XCTAssertEqual(saved.workSchedule, target)
        let refreshed = try await api.continuity()
        XCTAssertEqual(refreshed.workSchedule, target)
        XCTAssertEqual(refreshed.timeZone, zone)
        let newPreferences = try await api.preferences()
        XCTAssertEqual(newPreferences.timeZone, zone ?? originalZone)
        do {
            _ = try await api.updateContinuity(.settings(workSchedule: defaults), on: original)
            XCTFail("A stale schedule overwrote the current workweek")
        } catch NetworkError.httpError(statusCode: 409, message: _),
                NetworkError.apiError(statusCode: 409, message: _, code: _) { /* The server must reject the conflicting change. */ }
        let restored = try await api.updateContinuity(.settings(workSchedule: defaults, timeZone: original.timeZone), on: refreshed)
        XCTAssertEqual(restored.timeZone, original.timeZone)
        XCTAssertEqual(restored.workSchedule, defaults)
        let finalZone = try await api.preferences().timeZone
        XCTAssertEqual(finalZone, originalZone)
    }

    func testReadOnlyInboxAgainstLocalBackend() async throws {
        let api = try fixture()
        let status = try await api.status()
        XCTAssertTrue(status.available)
        XCTAssertFalse(status.shadow)
        let settings = try await api.preferences()
        XCTAssertTrue(settings.enabled)
        XCTAssertTrue(settings.sources.contains("memory"))
        let inbox = try await api.list()
        let card = try XCTUnwrap(inbox.items.first)
        let detail = try await api.detail(card.id)
        XCTAssertEqual(detail.revision, card.revision)
        if status.reviewEnabled == true {
            let change = try XCTUnwrap(detail.revisions?.first)
            XCTAssertEqual(change.revision, detail.revision)
            XCTAssertFalse(change.reason.isEmpty)
        }
        XCTAssertTrue(InsightScope.personal.contains(detail))
        let evidence = try await api.evidence(card.id)
        XCTAssertEqual(evidence.first?.source, "memory")
        XCTAssertEqual(evidence.first?.excerpt, detail.summary)
        let history = try await api.list(.history)
        XCTAssertFalse(history.items.contains { $0.id == card.id })
        let offer = try await api.voiceOffer(conversationId: UUID().uuidString, sessionId: UUID().uuidString)
        XCTAssertNil(offer)
    }

    func testReviewPreviewDoesNotChangeAVisitOrDeliveryPreferences() async throws {
        let api = try fixture()
        let status = try await api.status()
        XCTAssertEqual(status.reviewEnabled, true)
        let before = try await api.preferences()
        let page = try await api.catchUp()
        let quiet = try await api.quiet()
        XCTAssertNil(quiet.preview)
        let result = try await api.quiet(preview: .init(dailyLimit: 0))
        XCTAssertEqual(result.preview?.eligible, 0)
        let after = try await api.preferences()
        let unchanged = try await api.catchUp()
        XCTAssertEqual(after, before)
        XCTAssertEqual(page.lastVisitAt, unchanged.lastVisitAt)
        XCTAssertEqual(page.checkpoint, unchanged.checkpoint)
        XCTAssertEqual(page.items.map(\.id), unchanged.items.map(\.id))
    }

    func testBehaviorAndTimingOnDisposableOwner() async throws {
        try XCTSkipUnless(ProcessInfo.processInfo.environment["GAIA_INSIGHTS_BEHAVIOR_SAVE"] == "1",
                          "Requires two confirmed Personal deadlines from saved memory and an empty history")
        let api = try fixture()
        let original = try await api.preferences()
        XCTAssertEqual(original.reliability?.learnBehavior, false)
        XCTAssertEqual(original.reliability?.predictiveAlerts, false)
        XCTAssertFalse(original.push || original.toast || original.voice)
        var desired = original
        desired.personalize = true
        desired.briefingTime = "09:00"
        desired.reliability?.planning = true
        desired.reliability?.predictiveAlerts = true
        desired.reliability?.learnBehavior = true
        desired.reliability?.learnOutcomes = true
        let saved = try await api.save(desired, comparedTo: original)
        XCTAssertEqual(saved.reliability, desired.reliability)
        let page = try await api.list()
        let pair = page.items.filter { $0.confirmedDueAt != nil && $0.evidence.first?.source == "memory" }.prefix(2)
        XCTAssertEqual(pair.count, 2)
        XCTAssertTrue(pair.allSatisfy { $0.planningNote != nil && $0.delivery?.attempts == 0 })
        let item = try XCTUnwrap(pair.first)
        let snoozed = try await api.feedback(.snooze, on: item, until: Date().addingTimeInterval(1800))
        let learning = try await api.continuity()
        let signal = try XCTUnwrap(learning.signals.first { $0.reason == "behavior_snoozed" })
        let forgotten = try await api.updateContinuity(.reset(id: signal.id), on: learning)
        XCTAssertFalse(forgotten.signals.contains { $0.id == signal.id })
        _ = try await api.feedback(.undo, on: snoozed)

        for item in pair {
            let fresh = try await api.detail(item.id)
            _ = try await api.respond(.badTiming, on: fresh)
        }
        let advice = try await api.continuity()
        let briefing = try XCTUnwrap(advice.suggestions.first { $0.effect == "briefing" })
        let accepted = try await api.updateContinuity(.reviewSuggestion(id: briefing.id, accept: true), on: advice)
        let undo = try XCTUnwrap(accepted.suggestions.first { $0.effect == "briefing" && $0.undo == true })
        _ = try await api.updateContinuity(.reviewSuggestion(id: undo.id, accept: true), on: accepted)
        for item in pair {
            let fresh = try await api.detail(item.id)
            _ = try await api.respond(.preferPush, on: fresh)
        }
        let delivery = try await api.continuity()
        let settings = try XCTUnwrap(delivery.suggestions.first { $0.effect == "channels" })
        XCTAssertFalse(settings.canAccept)
        let dismissed = try await api.updateContinuity(.reviewSuggestion(id: settings.id, accept: false), on: delivery)
        let reset = try await api.updateContinuity(.reset(), on: dismissed)
        XCTAssertTrue(reset.signals.isEmpty)
        let check = try await api.preferences()
        XCTAssertFalse(check.toast || check.push || check.voice)
        XCTAssertEqual(check.sources, original.sources)
        var restore = check
        restore.personalize = original.personalize
        restore.briefingTime = original.briefingTime
        restore.reliability = original.reliability
        let restored = try await api.save(restore, comparedTo: check)
        XCTAssertEqual(restored.reliability, original.reliability)
    }

    func testGoalReplanningAndBriefingConsentOnDisposableOwner() async throws {
        try XCTSkipUnless(ProcessInfo.processInfo.environment["GAIA_INSIGHTS_HORIZON_SAVE"] == "1",
                          "Requires an isolated goal, linked evidence, enabled voice offers and outcome learning")
        let api = try fixture()
        let start = try await api.continuity()
        let goal = try XCTUnwrap(start.goals.first)
        let first = try XCTUnwrap(start.situations.first { $0.id == goal.id }?.outlook)
        let previousStart = try XCTUnwrap(first.startBy)
        XCTAssertFalse(first.evidenceIds.isEmpty)
        XCTAssertNotNil(start.evaluation)
        let source = try await api.detail(try XCTUnwrap(first.evidenceIds.first))
        XCTAssertTrue(start.scope.contains(source))
        let original = InsightGoalDraft(goal: goal)
        var draft = original
        draft.steps[0].minutes = 960
        draft.targetAt = try XCTUnwrap(draft.targetAt).addingTimeInterval(7 * 86400)
        let updated = try await api.updateContinuity(.saveGoal(draft), on: start)
        let plan = try XCTUnwrap(updated.situations.first { $0.id == goal.id }?.outlook)
        XCTAssertNotEqual(plan.startBy, previousStart)
        XCTAssertEqual(plan.milestones.first?.minutes, 960)
        let readBack = try await api.continuity()
        XCTAssertEqual(InsightGoalDraft(goal: readBack.goals.first).targetAt, draft.targetAt)
        draft.targetAt = nil
        draft.steps[0].minutes = nil
        let cleared = try await api.updateContinuity(.saveGoal(draft), on: readBack)
        XCTAssertNil(cleared.goals.first?.targetAt)
        XCTAssertNil(cleared.goals.first?.steps.first?.minutes)
        let restored = try await api.updateContinuity(.saveGoal(original), on: cleared)
        XCTAssertEqual(restored.situations.first { $0.id == goal.id }?.outlook?.startBy, previousStart)
        let enable = InsightContinuityChange.settings(spokenBriefings: true, briefingLength: .detailed)
        let approved = try await api.updateContinuity(enable, on: restored)
        XCTAssertEqual(approved.spokenBriefings, true)
        XCTAssertEqual(approved.briefingLength, .detailed)
        let absent = try await api.callOffer(conversationId: UUID().uuidString, sessionId: UUID().uuidString, spokenBriefings: true)
        XCTAssertNil(absent, "A nonexistent call must never have a briefing.")
        let restore = InsightContinuityChange.settings(spokenBriefings: start.spokenBriefings, briefingLength: start.briefingLength)
        let after = try await api.updateContinuity(restore, on: approved)
        XCTAssertEqual(after.spokenBriefings, start.spokenBriefings)
        XCTAssertEqual(after.briefingLength, start.briefingLength)

        let observed = try await api.detail(source.id)
        guard let baseline = after.evaluation, observed.delivery?.outcome == nil else {
            return XCTFail("Use a disposable unrated update for feedback checks")
        }
        let rated = try await api.respond(.useful, on: observed)
        let feedback = try await api.continuity()
        XCTAssertEqual(feedback.evaluation?.helpful, baseline.helpful + 1)
        XCTAssertEqual(feedback.evaluation?.rated, baseline.rated + 1)
        _ = try await api.respond(.clearOutcome, on: rated)
        let reset = try await api.continuity()
        XCTAssertEqual(reset.evaluation?.rated, baseline.rated)
        XCTAssertEqual(reset.evaluation?.helpful, baseline.helpful)
    }

    func testSituationsOnDisposableOwner() async throws {
        try XCTSkipUnless(ProcessInfo.processInfo.environment["GAIA_INSIGHTS_SITUATIONS_SAVE"] == "1",
                          "Requires an isolated Personal goal with a suggested or available update")
        let api = try fixture()
        let original = try await api.continuity()
        let limit = try XCTUnwrap(original.investigationLimit)
        let goal = try XCTUnwrap(original.situations.first { $0.links.contains { $0.allows(.confirm) } })
        let link = try XCTUnwrap(goal.links.first { $0.allows(.confirm) })
        let detail = try await api.detail(link.itemId)
        XCTAssertTrue(original.scope.contains(detail))
        let before = try await api.preferences()

        func relationship(_ current: InsightContinuity) throws -> InsightSituation.Relationship {
            let fresh = try XCTUnwrap(current.situations.first { $0.id == goal.id })
            return try XCTUnwrap(fresh.links.first { $0.id == link.id }).relationship
        }

        func review(_ decision: InsightSituation.Decision, on page: InsightContinuity) async throws -> InsightContinuity {
            let change = InsightContinuityChange.situationLink(id: goal.id, itemId: link.id, decision: decision)
            let updated = try await api.updateContinuity(change, on: page)
            XCTAssertGreaterThan(updated.revision, page.revision)
            let fresh = try await api.continuity()
            XCTAssertEqual(try relationship(fresh), try relationship(updated))
            return fresh
        }

        let confirmed: InsightContinuity
        if let itemRevision = link.itemRevision {
            confirmed = try await api.updateContinuity(.relate(id: goal.id, itemId: link.id, relation: .supports,
                                                              itemRevision: itemRevision), on: original)
            let situation = try XCTUnwrap(confirmed.situations.first { $0.id == goal.id })
            XCTAssertEqual(situation.links.first { $0.id == link.id }?.relation, "supports")
        } else {
            confirmed = try await review(.confirm, on: original)
        }
        XCTAssertEqual(try relationship(confirmed), .confirmed)
        do {
            _ = try await api.updateContinuity(.settings(investigationLimit: limit), on: original)
            XCTFail("Stale revision accepted.")
        } catch NetworkError.httpError(statusCode: 409, message: _),
                NetworkError.apiError(statusCode: 409, message: _, code: _) { /* The server must reject the conflicting change. */ }
        let removed = try await review(.exclude, on: confirmed)
        XCTAssertEqual(try relationship(removed), .excluded)
        let restored = try await review(.restore, on: removed)
        XCTAssertEqual(try relationship(restored), link.relationship)

        let testLimit = limit == 0 ? 1 : 0
        let edited = try await api.updateContinuity(.settings(investigationLimit: testLimit), on: restored)
        XCTAssertEqual(edited.investigationLimit, testLimit)
        XCTAssertEqual(edited.backgroundInvestigations, original.backgroundInvestigations)
        let result = try await api.updateContinuity(.settings(investigationLimit: limit), on: edited)
        XCTAssertEqual(result.investigationLimit, limit)
        let after = try await api.preferences()
        XCTAssertEqual(after.sources, before.sources)
        XCTAssertEqual(after.push, before.push)
        XCTAssertEqual(after.voice, before.voice)
        XCTAssertEqual(after.toast, before.toast)
    }

    func testClarificationOnDisposableOwner() async throws {
        try XCTSkipUnless(ProcessInfo.processInfo.environment["GAIA_INSIGHTS_CLARIFY_SAVE"] == "1",
                          "Requires four active Personal commitments and a fresh disposable owner")
        let api = try fixture()
        let original = try await api.preferences()
        XCTAssertFalse(original.personalize || original.toast || original.push || original.voice)
        let page = try await api.list()
        let items = page.items.filter { $0.kind == "commitment" && $0.delivery != nil }.prefix(4)
        XCTAssertEqual(items.count, 4)
        var prefs = original
        prefs.personalize = true
        prefs.reliability?.learnOutcomes = true
        _ = try await api.save(prefs, comparedTo: original)
        for (index, item) in items.enumerated() {
            let current = try await api.detail(item.id)
            _ = try await api.respond(index.isMultiple(of: 2) ? .useful : .incorrect, on: current)
        }
        let review = try await api.continuity()
        let question = try XCTUnwrap(review.suggestions.first { $0.question == true })
        XCTAssertFalse(try XCTUnwrap(question.evidence).isEmpty)
        let applied = try await api.updateContinuity(.reviewSuggestion(id: question.id, accept: true), on: review)
        let undo = try XCTUnwrap(applied.suggestions.first { $0.undo == true })
        let restored = try await api.updateContinuity(.reviewSuggestion(id: undo.id, accept: true), on: applied)
        XCTAssertFalse(restored.suggestions.contains { $0.undo == true })
        let prompt = try XCTUnwrap(restored.suggestions.first { $0.question == true })
        let dismissed = try await api.updateContinuity(.reviewSuggestion(id: prompt.id, accept: false), on: restored)
        XCTAssertTrue(dismissed.suggestions.isEmpty, "Mixed ratings became an ordinary suggestion after dismissal.")
        let reloaded = try await api.continuity()
        XCTAssertTrue(reloaded.suggestions.isEmpty)
        let cleaned = try await api.updateContinuity(.reset(), on: reloaded)
        XCTAssertTrue(cleaned.signals.isEmpty)
        let after = try await api.preferences()
        XCTAssertEqual(after.sources, original.sources)
        XCTAssertFalse(after.toast || after.push || after.voice)
        var restore = after
        restore.personalize = original.personalize
        restore.reliability = original.reliability
        _ = try await api.save(restore, comparedTo: after)
    }

    func testContinuityOnDisposableOwner() async throws {
        try XCTSkipUnless(ProcessInfo.processInfo.environment["GAIA_INSIGHTS_CONTINUITY_SAVE"] == "1",
                          "Requires an isolated owner for goal and grouped update changes")
        let api = try fixture()
        let health = try await api.status()
        XCTAssertEqual(health.continuityEnabled, true)
        let before = try await api.preferences()
        let original = try await api.continuity()
        let originalIDs = Set(original.goals.map(\.id))
        let title = "Review the observatory briefing"
        var draft = InsightGoalDraft()
        draft.title = title
        draft.steps = [.init(label: "Check the agenda"), .init(label: "Rehearse")]
        let created = try await api.updateContinuity(.saveGoal(draft), on: original)
        let goal = try XCTUnwrap(created.goals.first(where: { !originalIDs.contains($0.id) }))
        XCTAssertEqual(goal.title, title)
        XCTAssertEqual(goal.steps.count, 2)
        XCTAssertGreaterThan(created.revision, original.revision)
        do {
            _ = try await api.updateContinuity(.settings(smartCatchUp: !original.smartCatchUp), on: original)
            XCTFail("A stale edit was accepted.")
        } catch NetworkError.httpError(statusCode: 409, message: _),
                NetworkError.apiError(statusCode: 409, message: _, code: _) { /* The server must reject the conflicting change. */ }
        var current = try await api.continuity()
        XCTAssertEqual(current.smartCatchUp, original.smartCatchUp)
        var edit = InsightGoalDraft(goal: goal)
        edit.title = "Review the briefing"
        edit.steps[0].done = true
        for state in [InsightGoal.State.paused, .active, .completed] {
            edit.state = state
            edit.steps[1].done = state == .completed
            current = try await api.updateContinuity(.saveGoal(edit), on: current)
            let saved = try XCTUnwrap(current.goals.first(where: { $0.id == goal.id }))
            XCTAssertEqual(saved.title, edit.title)
            XCTAssertEqual(saved.state, state)
            XCTAssertTrue(saved.steps[0].done)
        }
        current = try await api.updateContinuity(.deleteGoal(id: goal.id), on: current)
        for value in [!original.smartCatchUp, original.smartCatchUp] {
            current = try await api.updateContinuity(.settings(smartCatchUp: value), on: current)
            XCTAssertEqual(current.smartCatchUp, value)
            XCTAssertEqual(current.rememberFeedback, original.rememberFeedback)
            XCTAssertEqual(current.backgroundInvestigations, original.backgroundInvestigations)
            XCTAssertEqual(current.reviewBehavior, original.reviewBehavior)
        }
        let refreshed = try await api.continuity()
        XCTAssertEqual(Set(refreshed.goals.map(\.id)), originalIDs)
        XCTAssertEqual(refreshed.smartCatchUp, original.smartCatchUp)
        let after = try await api.preferences()
        XCTAssertEqual(after.sources, before.sources)
        XCTAssertEqual(after.push, before.push)
        XCTAssertEqual(after.voice, before.voice)
        XCTAssertEqual(after.investigate, before.investigate)
    }

    func testReliabilityOnDisposableOwner() async throws {
        try XCTSkipUnless(ProcessInfo.processInfo.environment["GAIA_INSIGHTS_RELIABILITY_SAVE"] == "1",
                          "Requires a disposable owner with an uncovered exact deadline, actions and personalization")
        let api = try fixture()
        let status = try await api.status()
        XCTAssertEqual(status.reliabilityEnabled, true)
        let before = try await api.preferences()
        var rules = try XCTUnwrap(before.reliability)
        XCTAssertTrue(before.hasReminderAccess)
        rules.priorities = ["Release blockers", "Deadlines"]
        rules.reserve = min(2, before.dailyLimit)
        rules.criticalSources = ["memory"]
        rules.bypassCooldown = true
        rules.criticalQuiet = true
        rules.allowBusy = true
        rules.planning = true
        rules.travelMinutes = 10
        rules.effortMinutes = 45
        rules.autoReminders = true
        rules.leadMinutes = 30
        rules.retryLimit = 1
        rules.retryMinutes = 10
        rules.learnOutcomes = true
        var desired = before
        desired.reliability = rules
        desired.personalize = true
        let saved = try await api.save(desired, comparedTo: before)
        XCTAssertEqual(saved.reliability, rules)
        XCTAssertEqual(saved.sources, before.sources)
        XCTAssertEqual(saved.push, before.push)
        XCTAssertEqual(saved.toast, before.toast)
        XCTAssertEqual(saved.voice, before.voice)
        do {
            _ = try await api.save(desired, comparedTo: before)
            XCTFail("An older preference revision was accepted.")
        } catch NetworkError.httpError(statusCode: 409, message: _),
                NetworkError.apiError(statusCode: 409, message: _, code: _) { /* The server must reject the conflicting change. */ }

        let page = try await api.list()
        let item = try XCTUnwrap(page.items.first { $0.delivery?.canProtect == true })
        let detail = try await api.detail(item.id)
        var current = try await api.respond(.protect, on: detail)
        XCTAssertEqual(current.delivery?.protected, true)
        XCTAssertEqual(current.priority, "critical")
        current = try await api.respond(.unprotect, on: current)
        XCTAssertEqual(current.delivery?.protected, false)
        for action: InsightResponseAction in [.useful, .badTiming, .preferPush, .preferVoice, .accurate,
                                              .incorrect, .alreadyDone, .missed, .clearOutcome] {
            current = try await api.respond(action, on: current)
            XCTAssertEqual(current.delivery?.outcome, action == .clearOutcome ? nil : action.rawValue)
        }
        current = try await api.respond(.acknowledge, on: current)
        let reloaded = try await api.detail(current.id)
        XCTAssertEqual(reloaded.delivery?.acknowledged, true)
        XCTAssertTrue(reloaded.delivery?.events.contains(where: { $0.stage == "acknowledged" }) == true)
        XCTAssertEqual(reloaded.delivery?.attempts, 0)
        XCTAssertEqual(reloaded.state, "active")

        let latest = try await api.preferences()
        var restore = latest
        restore.reliability = before.reliability
        restore.personalize = before.personalize
        let restored = try await api.save(restore, comparedTo: latest)
        XCTAssertEqual(restored.reliability, before.reliability)
        XCTAssertEqual(restored.sources, before.sources)
        XCTAssertEqual(restored.personalize, before.personalize)
    }

    func testSuggestionsOnDisposableOwner() async throws {
        try XCTSkipUnless(ProcessInfo.processInfo.environment["GAIA_INSIGHTS_SUGGESTIONS_SAVE"] == "1",
                          "Requires a fresh disposable owner with two active Personal commitments and no previous feedback")
        let api = try fixture()
        let before = try await api.preferences()
        var settings = before
        settings.personalize = true
        settings.reliability?.learnOutcomes = true
        let saved = try await api.save(settings, comparedTo: before)
        XCTAssertEqual(saved.reliability?.learnOutcomes, true)
        let page = try await api.list()
        let pair = page.items.filter { $0.kind == "commitment" && $0.delivery != nil }.prefix(2)
        XCTAssertEqual(pair.count, 2)
        for item in pair {
            let latest = try await api.detail(item.id)
            let rated = try await api.respond(.useful, on: latest)
            XCTAssertEqual(rated.delivery?.outcome, "useful")
        }
        let proposed = try await api.continuity()
        let change = try XCTUnwrap(proposed.suggestions.first)
        XCTAssertNotEqual(change.undo, true)
        let ranked = try await api.updateContinuity(.reviewSuggestion(id: change.id, accept: true), on: proposed)
        let reverse = try XCTUnwrap(ranked.suggestions.first { $0.undo == true })
        let restored = try await api.updateContinuity(.reviewSuggestion(id: reverse.id, accept: true), on: ranked)
        XCTAssertFalse(restored.suggestions.contains { $0.undo == true })
        let next = try XCTUnwrap(restored.suggestions.first)
        let dismissed = try await api.updateContinuity(.reviewSuggestion(id: next.id, accept: false), on: restored)
        XCTAssertFalse(dismissed.suggestions.contains { $0.id == next.id })
        let check = try await api.preferences()
        XCTAssertEqual(check.sources, before.sources)
        XCTAssertEqual(check.toast, before.toast)
        XCTAssertEqual(check.push, before.push)
        XCTAssertEqual(check.voice, before.voice)
        var restore = check
        restore.reliability = before.reliability
        restore.personalize = before.personalize
        _ = try await api.save(restore, comparedTo: check)
        let cleaned = try await api.continuity()
        XCTAssertTrue(cleaned.suggestions.isEmpty)
        XCTAssertTrue(cleaned.signals.isEmpty)
    }

    func testAlertControlsOnDisposableOwner() async throws {
        try XCTSkipUnless(ProcessInfo.processInfo.environment["GAIA_INSIGHTS_ALERTS_SAVE"] == "1",
                          "Requires a disposable owner with a future deadline learned from chat and create_reminder access")
        let api = try fixture()
        let status = try await api.status()
        let before = try await api.preferences()
        guard status.timedReminders == true, status.serverShadow == false, before.shadow == false,
              before.supportsFocus, before.focusUntil == nil, before.respectAvailability == false else {
            return XCTFail("Expected a fresh owner on a server with availability controls")
        }
        let inbox = try await api.list()
        let item = try XCTUnwrap(inbox.items.first { $0.confirmedDueAt != nil && $0.actions.contains("create_reminder") })
        let due = try Date(try XCTUnwrap(item.confirmedDueAt), strategy: .iso8601)
        for timing in InsightReminderTiming.allCases {
            let date = timing == .custom ? due.addingTimeInterval(-1800) : nil
            let preview = try await api.preview("create_reminder", on: item, reminderTiming: timing, remindAt: date)
            XCTAssertTrue(preview.requiresApproval)
        }
        var active = before
        active.shadow = true
        active.respectAvailability = true
        active.focusUntil = Date().addingTimeInterval(3600).ISO8601Format()
        active.dailyLimit = 0
        let saved = try await api.save(active, comparedTo: before)
        let check = try await api.preferences()
        XCTAssertEqual(saved, check)
        XCTAssertEqual(check.sources, before.sources)
        XCTAssertEqual(check.respectAvailability, true)
        XCTAssertNotNil(check.focusUntil)
        XCTAssertEqual(check.dailyLimit, 0)
        let paused = try await api.status()
        XCTAssertTrue(paused.shadow)
        XCTAssertFalse(paused.allowsNotifications)
        var restore = check
        restore.shadow = before.shadow
        restore.respectAvailability = before.respectAvailability
        restore.focusUntil = nil
        restore.dailyLimit = before.dailyLimit
        let restored = try await api.save(restore, comparedTo: check)
        let after = try await api.status()
        XCTAssertFalse(after.shadow)
        XCTAssertNil(restored.focusUntil)
        XCTAssertEqual(restored.dailyLimit, before.dailyLimit)
        XCTAssertEqual(restored.sources, before.sources)
    }

    func testDateQuestionsOnDisposableOwner() async throws {
        try XCTSkipUnless(ProcessInfo.processInfo.environment["GAIA_INSIGHTS_DATES_SAVE"] == "1",
                          "Requires a disposable owner with Learned memory and Commitments enabled")
        let api = try fixture()
        let before = try await api.preferences()
        guard before.clarifyDates == false, before.enabled, !before.paused,
              before.sources.contains("learned"), before.categories.contains("commitment") else {
            return XCTFail("Expected a disposable owner with date questions off")
        }
        var current = before
        for enabled in [true, false] {
            var draft = current
            draft.clarifyDates = enabled
            let saved = try await api.save(draft, comparedTo: current)
            current = try await api.preferences()
            XCTAssertEqual(current, saved)
            XCTAssertEqual(current.clarifyDates, enabled)
            XCTAssertEqual(current.sources, before.sources)
            XCTAssertEqual(current.categories, before.categories)
            XCTAssertEqual(current.voice, before.voice)
            XCTAssertEqual(current.toast, before.toast)
            XCTAssertEqual(current.push, before.push)
            XCTAssertEqual(current.dailyModelLimit, before.dailyModelLimit)
        }
    }

    func testDailyModelLimitOnDisposableOwner() async throws {
        try XCTSkipUnless(ProcessInfo.processInfo.environment["GAIA_INSIGHTS_BUDGET_SAVE"] == "1",
                          "Requires an isolated owner whose model limit can be changed")
        let api = try fixture()
        let health = try await api.status()
        let original = try await api.preferences()
        let ceiling = try XCTUnwrap(health.modelRequestCeiling)
        XCTAssertGreaterThan(ceiling, 0)
        let previousLimit = try XCTUnwrap(original.dailyModelLimit)
        XCTAssertEqual(original.effectiveModelLimit(on: health), min(ceiling, previousLimit))
        var draft = original
        draft.dailyModelLimit = 0
        let saved = try await api.save(draft, comparedTo: original)
        let current = try await api.preferences()
        XCTAssertEqual(saved, current)
        XCTAssertEqual(current.dailyModelLimit, 0)
        XCTAssertEqual(current.dailyLimit, original.dailyLimit)
        XCTAssertEqual(current.sources, original.sources)
        var maximum = current
        maximum.dailyModelLimit = ceiling
        let atLimit = try await api.save(maximum, comparedTo: current)
        XCTAssertEqual(atLimit.effectiveModelLimit(on: health), ceiling)
        var restore = atLimit
        restore.dailyModelLimit = previousLimit
        let restored = try await api.save(restore, comparedTo: atLimit)
        XCTAssertEqual(restored.dailyModelLimit, original.dailyModelLimit)
        XCTAssertEqual(restored.dailyLimit, original.dailyLimit)
        XCTAssertEqual(restored.sources, original.sources)
    }

    func testExplicitRegularDiscussionOnDisposableOwner() async throws {
        let env = ProcessInfo.processInfo.environment
        guard let model = env["GAIA_INSIGHTS_DISCUSSION_MODEL"], !model.isEmpty else {
            throw XCTSkip("Requires a disposable owner and explicit authorization for a synthetic model request")
        }
        let api = try fixture()
        let inbox = try await api.list()
        guard inbox.items.count == 1, let item = inbox.items.first,
              item.summary == "I will rehearse the observatory briefing tomorrow." else {
            return XCTFail("Only the seeded synthetic commitment is supported")
        }
        let draft = try await api.prepareDiscussion(on: item, scope: .personal, preferredModel: model)
        XCTAssertTrue(draft.text.contains(item.summary))
        let sent = try await api.sendDiscussion(draft, message: "Reply only with OK. No tools.",
                                                 regularChatConfirmed: true, providerStreamingEnabled: false)
        XCTAssertFalse(sent.conversationId.isEmpty)
        XCTAssertFalse(sent.runId.isEmpty)
    }

    func testFeedbackAndPastCommitmentsAgainstLocalBackend() async throws {
        let api = try fixture()
        let inbox = try await api.list()
        let card = try XCTUnwrap(inbox.items.first)
        guard inbox.items.count == 1, card.summary == "I will rehearse the observatory briefing tomorrow.",
              card.actions.contains("draft"), InsightScope.personal.contains(card) else {
            return XCTFail("The disposable fixture must be freshly seeded.")
        }

        let preferences = try await api.preferences()
        let diagnostics = try await api.diagnostics()
        XCTAssertNotNil(diagnostics.lastSweepAt)
        XCTAssertFalse(diagnostics.staleLease)
        XCTAssertTrue(diagnostics.sources.allSatisfy { preferences.sources.contains($0.source) })

        let evidence = try await api.evidence(card.id)
        XCTAssertEqual(evidence.first?.source, "memory")
        let review = try await api.preview("draft", on: card)
        XCTAssertTrue(review.requiresApproval)
        let result = try await api.confirm(review, on: card)
        XCTAssertEqual(result.status, "completed")
        XCTAssertTrue(result.summary.contains(card.summary))

        try await checkFeedback(api, card)
        try await checkPastCommitments(api, preferences)
    }

    private func checkFeedback(_ api: InsightsClient, _ initial: Insight) async throws {
        var card = initial
        let steps: [(InsightFeedback, String)] = [
            (.snooze, "snoozed"), (.undo, "active"), (.dismiss, "dismissed"), (.undo, "active")
        ]
        for (action, state) in steps {
            let revision = card.revision
            let until = action == .snooze ? Date().addingTimeInterval(1800) : nil
            card = try await api.feedback(action, on: card, until: until)
            XCTAssertGreaterThan(card.revision, revision)
            XCTAssertEqual(card.state, state)
            let inbox = try await api.list()
            let history = try await api.list(.history)
            XCTAssertEqual(inbox.items.contains { $0.id == initial.id }, state == "active")
            XCTAssertEqual(history.items.contains { $0.id == initial.id }, state != "active")
        }
    }

    private func checkPastCommitments(_ api: InsightsClient, _ current: InsightPreferences) async throws {
        var removing = current
        removing.sources.removeAll { $0 == "memory" }
        let removed = try await api.save(removing, comparedTo: current)
        let hidden = try await api.list()
        XCTAssertTrue(hidden.items.isEmpty)
        var authorizing = removed
        authorizing.sources.append("memory")
        let restored = try await api.save(authorizing, comparedTo: removed)
        let before = try await api.list()
        XCTAssertTrue(before.items.isEmpty)

        let preview = try await api.previewHistory(revision: restored.revision)
        let historical = try XCTUnwrap(preview.items.first)
        let count = try await api.importHistory(preview, selected: [historical.id])
        XCTAssertEqual(count, 1)
        do {
            _ = try await api.importHistory(preview, selected: [historical.id])
            XCTFail("A history preview was replayed.")
        } catch NetworkError.httpError(statusCode: 409, message: _),
                NetworkError.apiError(statusCode: 409, message: _, code: _) { /* The server must reject the conflicting change. */ }

        var after = try await api.list()
        for _ in 0..<16 where after.items.isEmpty {
            try await Task.sleep(for: .milliseconds(800))
            after = try await api.list()
        }
        let imported = try XCTUnwrap(after.items.first)
        XCTAssertEqual(imported.summary, historical.summary)
        XCTAssertFalse(imported.urgent)
        XCTAssertTrue(imported.actions.isEmpty)
        let briefing = try await api.list(.briefing)
        XCTAssertTrue(briefing.items.isEmpty)
    }
}
