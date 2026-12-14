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

    func testAlertControlsOnDisposableOwner() async throws {
        try XCTSkipUnless(ProcessInfo.processInfo.environment["GAIA_INSIGHTS_ALERTS_SAVE"] == "1",
                          "Requires a disposable owner with a confirmed future deadline")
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
        XCTAssertEqual(original.effectiveModelLimit(on: health), ceiling)
        var draft = original
        draft.dailyModelLimit = 0
        let saved = try await api.save(draft, comparedTo: original)
        let current = try await api.preferences()
        XCTAssertEqual(saved, current)
        XCTAssertEqual(current.dailyModelLimit, 0)
        XCTAssertEqual(current.dailyLimit, original.dailyLimit)
        XCTAssertEqual(current.sources, original.sources)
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
                NetworkError.apiError(statusCode: 409, message: _, code: _) {}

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
