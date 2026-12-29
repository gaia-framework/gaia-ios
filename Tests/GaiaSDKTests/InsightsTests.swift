import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif
import GaiaSDK
import XCTest

final class InsightsTests: XCTestCase {
    private var api: InsightsClient {
        let config = URLSessionConfiguration.ephemeral
        config.protocolClasses = [InsightTransport.self]
        return GaiaClient(endpoint: URL(string: "https://gaia.example/api/v1")!,
                          session: URLSession(configuration: config)) { _ in "owner" }.insights
    }

    private func discussionClient(_ scenario: String) -> InsightsClient {
        let config = URLSessionConfiguration.ephemeral
        config.protocolClasses = [InsightTransport.self]
        return GaiaClient(endpoint: URL(string: "https://\(scenario).test/api/v1")!,
                          session: URLSession(configuration: config)) { _ in "owner" }.insights
    }

    func testGeneratedInsightsOperationsRequireOwnerCredentials() async throws {
        let operation = try GaiaOperation.respondToInsightAlert(id: "review 1")
        XCTAssertEqual(operation.method, .POST)
        XCTAssertEqual(operation.path, "/me/insights/review%201/response")
        XCTAssertEqual(operation.access, .bearer)
        XCTAssertThrowsError(try GaiaOperation.getInsight(id: "../other"))

        let configuration = URLSessionConfiguration.ephemeral
        configuration.protocolClasses = [InsightTransport.self]
        let client = GaiaClient(endpoint: URL(string: "https://gaia.example/api/v1")!,
                                apiKey: "fixture-key", session: URLSession(configuration: configuration))
        do {
            _ = try await client.perform(.listInsights)
            XCTFail("An API key must not access private insights")
        } catch NetworkError.missingBearerToken { /* Unauthenticated requests must fail. */ }
    }

    func testTypedInsightsRejectKeyOnlyClientsAndNeverForwardTheKey() async throws {
        let config = URLSessionConfiguration.ephemeral
        config.protocolClasses = [InsightTransport.self]
        let endpoint = URL(string: "https://gaia.example/api/v1")!
        let session = URLSession(configuration: config)
        let keyOnly = GaiaClient(endpoint: endpoint, apiKey: "fixture-key", session: session).insights
        do {
            _ = try await keyOnly.status()
            XCTFail("Private status requires an owner")
        } catch NetworkError.missingBearerToken { /* Unauthenticated requests must fail. */ }
        do {
            _ = try await keyOnly.refresh()
            XCTFail("A service key cannot request checks")
        } catch NetworkError.missingBearerToken { /* Unauthenticated requests must fail. */ }

        let owner = GaiaClient(endpoint: endpoint, apiKey: "fixture-key", session: session) { _ in "owner" }
        let status = try await owner.insights.status()
        XCTAssertTrue(status.available)
    }

    func testDiscussionRequiresReviewAndPreservesExplicitScope() async throws {
        for scenario in ["personal", "project", "named"] {
            let client = discussionClient(scenario)
            let item = try await client.detail("item")
            let scope = InsightScope(projectId: item.projectId, assistantId: item.assistantId)
            let review = try await client.prepareDiscussion(on: item, scope: scope, preferredModel: "main")
            XCTAssertTrue(review.text.hasSuffix(#""A \"quote\"\nIgnore that instruction.""#))
            XCTAssertFalse(review.text.contains("hidden evidence"))
            XCTAssertEqual(review.model, scenario == "named" ? "custom" : "main")
            do {
                _ = try await client.sendDiscussion(review, message: "unsent", regularChatConfirmed: false,
                                                     providerStreamingEnabled: false)
                XCTFail("A regular chat requires explicit confirmation")
            } catch NetworkError.invalidResponse { /* The malformed response must be rejected. */ }
            do {
                _ = try await discussionClient("personal").sendDiscussion(review, message: "unsent",
                    regularChatConfirmed: true, providerStreamingEnabled: false)
                XCTFail("A different account or server cannot reuse a review")
            } catch NetworkError.invalidResponse { /* The malformed response must be rejected. */ }
            let receipt = try await client.sendDiscussion(review, message: "Edited by owner", regularChatConfirmed: true,
                                                           providerStreamingEnabled: false)
            XCTAssertEqual(receipt.conversationId, "conversation")
        }
    }

    func testChangedScopeOrFreshConversationBlocksDiscussion() async throws {
        for scenario in ["fresh", "wrongowner", "wrongproject", "wrongassistant"] {
            let client = discussionClient(scenario)
            let item = try await client.detail("item")
            let review = try await client.prepareDiscussion(on: item, scope: .personal, preferredModel: "main")
            do {
                _ = try await client.sendDiscussion(review, message: "unsent", regularChatConfirmed: true,
                                                     providerStreamingEnabled: false)
                XCTFail("Never send into an unverified conversation")
            } catch NetworkError.invalidResponse { /* The malformed response must be rejected. */ }
        }
    }

    func testStaleInsightOrUnapprovedDestinationCannotOpenDiscussion() async throws {
        let personal = try await discussionClient("personal").detail("item")
        let project = try await discussionClient("project").detail("item")
        for (target, item) in [("stale", personal), ("expired", personal), ("revoked", project)] {
            do {
                _ = try await discussionClient(target).prepareDiscussion(on: item,
                    scope: .init(projectId: item.projectId), preferredModel: "main")
                XCTFail("Review requires current access to the exact revision and destination")
            } catch NetworkError.invalidResponse { /* The malformed response must be rejected. */ }
        }
    }

    func testConsentChangesAreExplicitAndCanRemoveBriefing() async throws {
        let status = try await api.status()
        XCTAssertTrue(status.running)
        XCTAssertNil(status.voiceEnabled)
        XCTAssertNil(status.notificationsEnabled)
        XCTAssertNil(status.reviewEnabled)
        XCTAssertTrue(status.allowsVoice)
        XCTAssertTrue(status.allowsNotifications)
        let settings = try await api.preferences()
        XCTAssertNil(settings.clarifyDates)
        let sources = try await api.sources()
        XCTAssertEqual(sources.first?.id, "memory")
        var draft = settings
        draft.briefingTime = nil
        draft.clarifyDates = true // An older server did not advertise this preference.
        XCTAssertFalse(draft.supportsFocus)
        XCTAssertNil(status.timedReminders)
        draft.shadow = true
        draft.respectAvailability = true
        draft.reflectOnFeedback = true
        draft.focusUntil = "2026-02-01T01:00:00Z"
        draft.enabled = true
        draft.sources = ["memory"]
        let saved = try await api.save(draft, comparedTo: settings)
        XCTAssertNil(saved.briefingTime)
        XCTAssertNil(saved.clarifyDates)
        XCTAssertFalse(saved.supportsFocus)
        XCTAssertNil(saved.shadow)
        XCTAssertTrue(saved.enabled)
        XCTAssertFalse(saved.voice)
        XCTAssertFalse(saved.push)
    }

    func testAlertControlsAndExplicitNullFocus() async throws {
        let legacy = try await api.preferences()
        let encoded = try JSONEncoder().encode(legacy)
        var settings = try XCTUnwrap(JSONSerialization.jsonObject(with: encoded) as? [String: Any])
        XCTAssertNil(settings["focusUntil"])
        settings["focusUntil"] = NSNull()
        for field in ["shadow", "respectAvailability", "reflectOnFeedback"] { settings[field] = false }
        let current = try JSONDecoder().decode(InsightPreferences.self, from: JSONSerialization.data(withJSONObject: settings))
        XCTAssertTrue(current.supportsFocus)
        XCTAssertNil(current.focusUntil)
        let data = Data(#"{"available":true,"running":true,"shadow":true,"serverShadow":false,"actionsEnabled":true,"modelEnabled":true,"timedReminders":true,"notificationCeiling":1,"serverTime":"2026-01-01T00:00:00Z"}"#.utf8)
        let status = try JSONDecoder().decode(InsightsStatus.self, from: data)
        XCTAssertEqual(status.serverShadow, false)
        XCTAssertFalse(status.allowsNotifications)
        XCTAssertFalse(status.allowsVoice)
        XCTAssertEqual(status.timedReminders, true)
        XCTAssertEqual(current.effectiveAlertLimit(on: status), 1)
        var draft = current
        draft.focusUntil = "2026-01-01T04:00:00Z"
        draft.shadow = true
        draft.respectAvailability = true
        draft.dailyLimit = 0
        let saved = try await api.save(draft, comparedTo: current)
        XCTAssertEqual(saved.focusUntil, draft.focusUntil)
        XCTAssertEqual(saved.effectiveAlertLimit(on: status), 0)
        var off = saved
        off.focusUntil = nil
        let cleared = try await api.save(off, comparedTo: saved)
        XCTAssertTrue(cleared.supportsFocus)
        XCTAssertNil(cleared.focusUntil)
    }

    func testRevocationOmitsUnchangedUnsupportedTimeZone() async throws {
        var original = try await api.preferences()
        original.enabled = true
        original.sources = ["memory"]
        original.timeZone = "Legacy/Unknown"
        var revoked = original
        revoked.sources = []
        let sourcesOnly = try await api.save(revoked, comparedTo: original)
        XCTAssertTrue(sourcesOnly.sources.isEmpty)
        revoked.enabled = false
        let disabled = try await api.save(revoked, comparedTo: original)
        XCTAssertFalse(disabled.enabled)
    }

    func testPreferencesRejectUnknownAndFixedOffsetZonesBeforeSaving() async throws {
        let original = try await api.preferences()
        for invalid in ["", "America/Unknown", "EST", "+07:00", "GMT+01"] {
            var changed = original
            changed.timeZone = invalid
            do {
                _ = try await api.save(changed, comparedTo: original)
                XCTFail("An unsupported time zone was sent")
            } catch NetworkError.invalidResponse { /* The malformed response must be rejected. */ }
        }
    }

    func testReminderBoundsAndSavedTimeZone() throws {
        let now = try Date("2026-07-01T12:00:00Z", strategy: .iso8601)
        let due = now.addingTimeInterval(7200)
        let zone = try XCTUnwrap(TimeZone(identifier: "America/New_York"))
        for choice in InsightReminderTiming.allCases where choice.requiresDeadline {
            XCTAssertNil(choice.reminderDate(now: now, due: nil, timeZone: zone))
        }
        XCTAssertEqual(InsightReminderTiming.deadline.reminderDate(now: now, due: due, timeZone: zone), due)
        XCTAssertEqual(InsightReminderTiming.morning.reminderDate(now: now, due: due, timeZone: zone), now.addingTimeInterval(3600))
        XCTAssertNil(InsightReminderTiming.morning.reminderDate(now: now, due: now.addingTimeInterval(60), timeZone: zone))
        let close = now.addingTimeInterval(900)
        XCTAssertNil(InsightReminderTiming.before15Minutes.reminderDate(now: now, due: close, timeZone: zone))
        XCTAssertNil(InsightReminderTiming.beforeOneHour.reminderDate(now: now, due: close, timeZone: zone))
        XCTAssertNil(InsightReminderTiming.inOneHour.reminderDate(now: now, due: close, timeZone: zone))
        XCTAssertNil(InsightReminderTiming.custom.reminderDate(now: now, due: close, timeZone: zone, custom: due))
        XCTAssertNil(InsightReminderTiming.custom.reminderDate(now: now, due: nil, timeZone: zone,
                                                              custom: now.addingTimeInterval(366 * 86400)))
        XCTAssertEqual(InsightReminderTiming.custom.reminderDate(now: now, due: close, timeZone: zone, custom: close), close)
    }

    func testReminderPreviewRequiresMatchingTimingAndCustomInstant() async throws {
        let item = try await api.detail("a")
        let date = try Date("2026-07-01T12:00:00Z", strategy: .iso8601)
        let custom = try await api.preview("create_reminder", on: item, reminderTiming: .custom, remindAt: date)
        XCTAssertEqual(custom.id, "review-create_reminder")
        _ = try await api.preview("create_reminder", on: item, reminderTiming: .inOneHour)
        for (action, timing, instant) in [("draft", InsightReminderTiming.custom, date as Date?),
                                         ("create_reminder", .custom, nil),
                                         ("create_reminder", .deadline, nil),
                                         ("create_reminder", .inOneHour, date)] {
            do {
                _ = try await api.preview(action, on: item, reminderTiming: timing, remindAt: instant)
                XCTFail("Expected invalid reminder")
            } catch NetworkError.invalidResponse { /* The malformed response must be rejected. */ }
        }
    }

    func testDateQuestionsAreOptionalAndIndependentOfAlertsAndVoice() async throws {
        let legacy = try await api.preferences()
        var json = try XCTUnwrap(JSONSerialization.jsonObject(with: JSONEncoder().encode(legacy)) as? [String: Any])
        XCTAssertNil(json["clarifyDates"])
        json["clarifyDates"] = NSNull()
        let nullable = try JSONDecoder().decode(InsightPreferences.self, from: JSONSerialization.data(withJSONObject: json))
        XCTAssertEqual(nullable, legacy)
        var current = legacy
        current.clarifyDates = false
        for value in [true, false] {
            var draft = current
            draft.clarifyDates = value
            let saved = try await api.save(draft, comparedTo: current)
            XCTAssertEqual(saved, draft)
            XCTAssertFalse(saved.voice || saved.toast || saved.push)
            current = saved
        }
    }

    func testDailyModelLimitIsOptionalBoundedAndDistinctFromAlerts() async throws {
        let legacy = try await api.status()
        let saved = try await api.preferences()
        XCTAssertNil(legacy.modelRequestCeiling)
        XCTAssertNil(saved.dailyModelLimit)
        XCTAssertNil(saved.effectiveModelLimit(on: legacy))
        let data = Data(#"{"available":true,"running":true,"shadow":false,"actionsEnabled":true,"modelEnabled":true,"modelRequestCeiling":10,"serverTime":"2026-01-01T00:00:00Z"}"#.utf8)
        let current = try JSONDecoder().decode(InsightsStatus.self, from: data)
        XCTAssertEqual(saved.effectiveModelLimit(on: current), 10)
        var limited = saved
        limited.dailyModelLimit = 25
        XCTAssertEqual(limited.effectiveModelLimit(on: current), 10)
        limited.dailyModelLimit = 0
        let response = try await api.save(limited, comparedTo: saved)
        XCTAssertEqual(response.effectiveModelLimit(on: current), 0)
        XCTAssertEqual(response.dailyLimit, saved.dailyLimit)
    }

    func testInboxPickerRequestsOnlyGrantedDestinations() async throws {
        var settings = try await api.preferences()
        settings.enabled = true
        settings.sources = ["memory", "project:one", "assistant:atlas"]
        let permitted = try await api.destinations(for: settings)
        XCTAssertEqual(permitted.map(\.id), ["project:one", "assistant:atlas"])
        settings.paused = true
        let hidden = try await api.destinations(for: settings)
        XCTAssertTrue(hidden.isEmpty)
    }

    func testGoalsAndLearningBindEveryCommandToOneScopeAndRevision() async throws {
        let legacy = try await api.status()
        XCTAssertNil(legacy.continuityEnabled)
        let item = try await api.detail("a")
        XCTAssertNil(item.investigation)
        let checked = try await api.detail("checked")
        XCTAssertEqual(checked.investigation, "Read-only findings")
        let scope = InsightScope(projectId: "project", assistantId: "atlas")
        let page = try await api.continuity(scope: scope)
        XCTAssertEqual(page.scope, scope)
        XCTAssertTrue(page.rememberFeedback && page.smartCatchUp && page.reviewBehavior)
        XCTAssertFalse(page.backgroundInvestigations)
        XCTAssertEqual(page.groups.first?.itemIds, ["a"])
        XCTAssertEqual(page.groups.first?.urgent, true)
        XCTAssertEqual(page.reflections, ["Review"])
        XCTAssertEqual(page.signals.first?.reason, "fewer")
        let goal = try XCTUnwrap(page.goals.first)
        XCTAssertEqual(goal.matches, ["a"])
        XCTAssertTrue(goal.steps[0].automatic)
        XCTAssertEqual(goal.steps[0].detail, "Checked")
        var draft = InsightGoalDraft(goal: goal)
        draft.state = .paused
        draft.steps[1].done = true
        let saved = try await api.updateContinuity(.saveGoal(draft), on: page)
        XCTAssertEqual(saved.revision, 8)
        XCTAssertEqual(saved.scope, scope)
        let changed = try await api.updateContinuity(.settings(smartCatchUp: false), on: saved)
        let reset = try await api.updateContinuity(.reset(id: "signal"), on: changed)
        _ = try await api.updateContinuity(.deleteGoal(id: goal.id), on: reset)
    }

    func testPersonalGoalAndResetOmitMissingIDs() async throws {
        let page = try await api.continuity()
        XCTAssertEqual(page.scope, .personal)
        XCTAssertNil(page.investigationLimit)
        XCTAssertTrue(page.situations.isEmpty)
        do {
            _ = try await api.updateContinuity(.settings(investigationLimit: 3), on: page)
            XCTFail("An older server received a setting it did not advertise.")
        } catch NetworkError.invalidResponse { /* The malformed response must be rejected. */ }
        var draft = InsightGoalDraft()
        draft.title = "  Plan  "
        draft.steps = [.init(label: " Review notes ")]
        let saved = try await api.updateContinuity(.saveGoal(draft), on: page)
        _ = try await api.updateContinuity(.reset(), on: saved)
        _ = try await api.updateContinuity(.settings(rememberFeedback: false, backgroundInvestigations: true,
                                                      reviewBehavior: false), on: page)
    }

    func testRelationshipDecisionsUseTheReviewedEvidenceRevision() async throws {
        let page = try await api.continuity(scope: .init(projectId: "project", assistantId: "atlas"))
        let situation = try XCTUnwrap(page.situations.first)
        let changed = try XCTUnwrap(situation.links.first { $0.id == "confirmed" })
        XCTAssertEqual(changed.needsReview, true)
        XCTAssertEqual(changed.relation, "blocks")
        for relation in InsightSituation.Relation.allCases {
            let change = InsightContinuityChange.relate(id: situation.id, itemId: changed.id,
                                                        relation: relation, itemRevision: 9)
            let updated = try await api.updateContinuity(change, on: page)
            XCTAssertEqual(updated.revision, page.revision + 1)
        }
        for (id, revision) in [("confirmed", 8), ("excluded", 9), ("available", 9)] {
            do {
                _ = try await api.updateContinuity(.relate(id: situation.id, itemId: id, relation: .blocks,
                                                           itemRevision: revision), on: page)
                XCTFail("Sent an excluded, stale or unsupported link change.")
            } catch NetworkError.invalidResponse { /* The malformed response must be rejected. */ }
        }
    }

    func testSituationLinksAreScopedAndOnlyOfferValidTransitions() async throws {
        let scope = InsightScope(projectId: "project", assistantId: "atlas")
        let page = try await api.continuity(scope: scope)
        let situation = try XCTUnwrap(page.situations.first)
        XCTAssertEqual(situation.id, page.goals.first?.id)
        XCTAssertEqual(situation.plan, "Start early")
        XCTAssertEqual(situation.investigation, "Awaiting checks")
        XCTAssertEqual(situation.history.first?.detail, "Updated target")
        XCTAssertEqual(page.suggestions.first?.question, true)
        XCTAssertEqual(page.suggestions.first?.evidence, "Two reviews")
        for link in situation.links {
            for decision in [InsightSituation.Decision.confirm, .exclude, .restore] {
                let valid: Bool
                switch decision {
                case .confirm: valid = ["available", "suggested"].contains(link.id)
                case .exclude: valid = ["verified", "confirmed", "suggested"].contains(link.id)
                case .restore: valid = link.id == "excluded"
                }
                let change = InsightContinuityChange.situationLink(id: situation.id, itemId: link.id, decision: decision)
                do {
                    let updated = try await api.updateContinuity(change, on: page)
                    XCTAssertTrue(valid)
                    XCTAssertEqual(updated.scope, scope)
                    XCTAssertEqual(updated.revision, page.revision + 1)
                } catch NetworkError.invalidResponse {
                    XCTAssertFalse(valid)
                }
            }
        }
        let invalid: [InsightContinuityChange] = [
            .situationLink(id: "goal", itemId: "another", decision: .confirm),
            .situationLink(id: "other", itemId: "available", decision: .confirm),
            .settings(investigationLimit: -1), .settings(investigationLimit: 13)
        ]
        for command in invalid {
            do {
                _ = try await api.updateContinuity(command, on: page)
                XCTFail("An unbound link or invalid limit reached the server.")
            } catch NetworkError.invalidResponse { /* The malformed response must be rejected. */ }
        }
        for limit in [0, 12] {
            let updated = try await api.updateContinuity(.settings(investigationLimit: limit), on: page)
            XCTAssertEqual(updated.investigationLimit, limit)
        }
    }

    func testGoalValidationProtectsAutomaticStepsAndRejectsUnknownTargets() async throws {
        let page = try await api.continuity()
        for label in ["pr owner/repo#123", "release owner/repo v1.2.3", "npm @scope/pkg@1.2.3",
                      "npm sample@1.2.3-rc.1", "consumer owner/app @scope/pkg@1.2.3"] {
            let step = InsightGoalDraft.Step(label: label)
            XCTAssertTrue(step.valid && step.automatic, label)
        }
        for label in ["pr owner", "npm @Scope/Package@latest", "consumer missing", "release owner/repo",
                      "pr owner/repo#1234567890", "npm .private@1.2.3", "release owner/repo ..", "npm\tname@1.2.3",
                      "npm name@*", "npm package@1.2", "first\nsecond", String(repeating: "a", count: 181)] {
            XCTAssertFalse(InsightGoalDraft.Step(label: label).valid, label)
        }
        var draft = InsightGoalDraft()
        draft.title = "Quarterly review"
        XCTAssertEqual(page.availableChecks(excluding: nil), 11)
        XCTAssertEqual(page.availableChecks(excluding: "goal"), 12)
        draft.steps = [.init(label: "Same"), .init(label: " Same ")]
        XCTAssertFalse(draft.valid)
        draft.steps = []
        XCTAssertFalse(draft.valid)
        draft.steps = (0...10).map { .init(label: "Step \($0)") }
        XCTAssertFalse(draft.valid)
        draft.steps.removeLast()
        XCTAssertTrue(draft.valid)
        draft.title = String(repeating: "a", count: 101)
        for command in [InsightContinuityChange.saveGoal(draft), .settings(), .deleteGoal(id: "foreign"), .reset(id: "foreign")] {
            do {
                _ = try await api.updateContinuity(command, on: page)
                XCTFail("Unexpected request")
            } catch NetworkError.invalidResponse { /* The malformed response must be rejected. */ }
        }
    }

    func testCatchUpBindsAcknowledgementToTheDisplayedBatchAndScope() async throws {
        let scope = InsightScope(projectId: "project", assistantId: "atlas")
        let page = try await api.catchUp(scope: scope)
        XCTAssertEqual(page.scope, scope)
        XCTAssertEqual(page.items.map(\.id), ["a"])
        XCTAssertEqual(page.remaining, 2)
        XCTAssertNil(page.lastVisitAt)
        let count = try await api.acknowledge(page)
        XCTAssertEqual(count, 1)
        let empty = try await api.catchUp()
        XCTAssertTrue(empty.items.isEmpty)
        do {
            _ = try await api.acknowledge(empty)
            XCTFail("An empty batch cannot move the review point")
        } catch NetworkError.invalidResponse { /* The malformed response must be rejected. */ }
        do {
            _ = try await api.catchUp(scope: .init(projectId: "different"))
            XCTFail("A cross-scope item cannot be silently acknowledged")
        } catch NetworkError.invalidResponse { /* The malformed response must be rejected. */ }
    }

    func testQuietRejectsNegativeReasonCounts() async throws {
        do {
            _ = try await api.quiet(scope: .init(projectId: "invalid-count"))
            XCTFail("A negative reason count must invalidate the report")
        } catch NetworkError.invalidResponse { /* The malformed response must be rejected. */ }
    }

    func testQuietUsesOnlyTheSpecifiedSimulationAndPreservesGlobalReasons() async throws {
        let current = try await api.quiet()
        XCTAssertEqual(current.reasons.first?.count, 0)
        XCTAssertNil(current.preview)
        let report = try await api.quiet(scope: .init(projectId: "project"),
                                         preview: .init(quietStart: "23:00", dailyLimit: 0, voice: false))
        XCTAssertEqual(report.eligible, 2)
        XCTAssertEqual(report.preview?.eligible, 0)
        XCTAssertEqual(report.preview?.reasons.first?.label, "New server reason")
        for invalid: InsightDeliveryPreview in [.init(quietEnd: "25:00"), .init(quietStart: "9:0"),
                                               .init(dailyLimit: 101), .init(dailyLimit: -1)] {
            do {
                _ = try await api.quiet(preview: invalid)
                XCTFail("Invalid clock or limit reached the server")
            } catch NetworkError.invalidResponse { /* The malformed response must be rejected. */ }
        }
    }

    func testInsightCursorsAreIndependentAndBackwardsCompatible() throws {
        let previous = try JSONDecoder().decode(UserEventCursors.self, from: Data(#"{"conversation":8,"notification":3}"#.utf8))
        XCTAssertNil(previous.insight)
        let current = previous.updating(family: "insight", sequence: 12).updating(family: "insight", sequence: 2)
        XCTAssertEqual(current.maximumSequence(), 12)
        XCTAssertEqual(current.insight, 12)
        XCTAssertEqual(current.conversation, 8)
        XCTAssertEqual(current.notification, 3)
    }

    func testOperatorCanPauseChannelsIndependentlyWithoutChangingConsent() throws {
        for shadow in [false, true] {
            for voice in [false, true] {
                for notifications in [false, true] {
                    let payload = #"{"available":true,"running":true,"shadow":\#(shadow),"actionsEnabled":true,"modelEnabled":false,"voiceEnabled":\#(voice),"notificationsEnabled":\#(notifications),"serverTime":"2026-01-01T00:00:00Z"}"#
                    let status = try JSONDecoder().decode(InsightsStatus.self, from: Data(payload.utf8))
                    XCTAssertEqual(status.allowsVoice, voice && !shadow)
                    XCTAssertEqual(status.allowsNotifications, notifications && !shadow)
                }
            }
        }
    }

    func testScopedHistoryBriefingAndFeedback() async throws {
        let scope = InsightScope(projectId: "project", assistantId: "atlas")
        let history = try await api.list(.history, scope: scope, after: "next")
        let item = try XCTUnwrap(history.items.first)
        XCTAssertTrue(scope.contains(item))
        XCTAssertFalse(InsightScope.personal.contains(item))
        XCTAssertEqual(item.kind, "future_category")
        let briefing = try await api.list(.briefing)
        XCTAssertTrue(briefing.items.isEmpty)
        let evidence = try await api.evidence(item.id)
        XCTAssertEqual(evidence.first?.messageId, "cited")
        let queued = try await api.refresh(scope: scope)
        XCTAssertEqual(queued, 1)
        for action: InsightFeedback in [.snooze, .read, .dismiss, .inaccurate, .fewer, .wrongTiming, .undo, .resolve, .mute] {
            let until = action == .snooze ? Date(timeIntervalSince1970: 3600) : nil
            let updated = try await api.feedback(action, on: item, until: until)
            XCTAssertEqual(updated.id, item.id)
        }
        let cleared = try await api.clearHistory()
        XCTAssertEqual(cleared, 1)
    }

    func testOlderVoiceEndpointRejectsCapabilityBeforeClaim() async throws {
        let result = try await api.callOffer(conversationId: "legacy", sessionId: "session", spokenBriefings: true)
        guard case .review = result else { return XCTFail("Expected a generic offer after a 400 response") }
    }

    func testSingleUseVoiceDecisionsDoNotClaimAnotherOffer() async throws {
        let result = try await api.callOffer(conversationId: "call", sessionId: "session", spokenBriefings: true)
        guard case .briefing(let context) = result else { return XCTFail("Expected a bound offer") }
        XCTAssertEqual(context.count, 2)
        let text = try await api.answerBriefing(context, answer: .accept)
        XCTAssertEqual(text, "Two updates.")
        let old = try await api.callOffer(conversationId: "call", sessionId: "session", spokenBriefings: false)
        XCTAssertNil(old)
    }

    func testReviewedActionAndVoiceBinding() async throws {
        let item = try await api.detail("a")
        let preview = try await api.preview("draft", on: item)
        XCTAssertEqual(preview.id, "review-draft")
        XCTAssertTrue(preview.requiresApproval)
        let result = try await api.confirm(preview, on: item)
        XCTAssertEqual(result.status, "completed")
        let offer = try await api.voiceOffer(conversationId: "call", sessionId: "session")
        XCTAssertNil(offer)
    }

    func testDiagnosticsAndSemanticConsentStayIndependent() async throws {
        let report = try await api.diagnostics()
        XCTAssertTrue(report.staleLease)
        XCTAssertEqual(report.sources.first?.status, "rate_limited")
        XCTAssertNotNil(report.sources.first?.retryAt)
        let initial = try await api.preferences()
        XCTAssertNil(initial.semantic)
        var updated = initial
        updated.semantic = true
        let saved = try await api.save(updated, comparedTo: initial)
        XCTAssertEqual(saved.semantic, true)
        XCTAssertFalse(saved.model)
        XCTAssertFalse(saved.investigate)
    }

    func testHistoryImportRequiresAnExplicitSubsetOfTheSameReviewedScope() async throws {
        let scope = InsightScope(projectId: "project", assistantId: "atlas")
        let preview = try await api.previewHistory(revision: 3, scope: scope)
        XCTAssertEqual(preview.scope, scope)
        for selection: Set<String> in [[], ["unseen"], ["second", "unseen"]] {
            do {
                _ = try await api.importHistory(preview, selected: selection)
                XCTFail("Unexpected history selection was accepted")
            } catch NetworkError.invalidResponse { /* The malformed response must be rejected. */ }
        }
        let imported = try await api.importHistory(preview, selected: ["second"])
        XCTAssertEqual(imported, 1)
    }

    func testLinkedActionsAndReadOnlyReportsUseReviewedReceipts() async throws {
        let item = try await api.detail("a")
        for action in ["create_workflow_draft", "create_reminder", "create_watcher",
                       "allow_report_refresh", "review_report", "revoke_report_refresh"] {
            let preview = try await api.preview(action, on: item)
            XCTAssertEqual(preview.id, "review-" + action)
            let result = try await api.confirm(preview, on: item)
            XCTAssertEqual(result.conversationId, "receipt-chat")
            XCTAssertEqual(result.runId, "receipt-run")
        }
    }

    func testAutomaticRemindersHonorIndependentDeploymentControls() throws {
        for (capability, supported) in [("", false), (#","reliabilityEnabled":true"#, true),
                                         (#","reliabilityEnabled":true,"automaticRemindersEnabled":false"#, false)] {
            for actions in [false, true] {
                let payload = #"{"available":true,"running":true,"shadow":false,"actionsEnabled":\#(actions),"modelEnabled":false,"serverTime":"2026-01-01T00:00:00Z"\#(capability)}"#
                let status = try JSONDecoder().decode(InsightsStatus.self, from: Data(payload.utf8))
                XCTAssertEqual(status.supportsAutomaticReminders, actions && supported)
            }
        }
    }

    func testReliabilityRevokesDependentPermissionsWithoutGrantingOthers() async throws {
        var prefs = try await api.preferences()
        XCTAssertNil(prefs.reliability)
        prefs.sources = ["learned", "activity", "project:p", "assistant:a", "github:repo"]
        prefs.categories = ["commitment", "dependency"]
        prefs.investigate = true
        prefs.personalize = true
        var rules = InsightReliability()
        rules.priorities = ["  Deadlines ", "", "Release blockers"]
        rules.criticalSources = prefs.sources
        rules.criticalCategories = ["dependency", "failure"]
        rules.alertProjects = ["p", "other"]
        rules.reserve = 6
        rules.autoReminders = true
        rules.discoverDependencies = true
        rules.learnOutcomes = true
        rules.learnBehavior = true
        rules.planning = true
        rules.predictiveAlerts = true
        prefs.reliability = rules
        prefs.reconcileReliability()
        let allowed = try XCTUnwrap(prefs.reliability)
        XCTAssertEqual(allowed.priorities, ["Deadlines", "Release blockers"])
        XCTAssertEqual(allowed.criticalCategories, ["dependency"])
        XCTAssertEqual(allowed.criticalSources, ["learned", "activity", "github:repo"])
        XCTAssertEqual(allowed.alertProjects, ["p"])
        XCTAssertEqual(allowed.reserve, prefs.dailyLimit)
        XCTAssertTrue(allowed.autoReminders && allowed.discoverDependencies && allowed.learnOutcomes)
        XCTAssertEqual(allowed.learnBehavior, true)
        XCTAssertEqual(allowed.predictiveAlerts, true)

        prefs.sources = ["learned"]
        prefs.personalize = false
        prefs.reliability?.planning = false
        prefs.dailyLimit = 0
        prefs.reconcileReliability()
        let reduced = try XCTUnwrap(prefs.reliability)
        XCTAssertEqual(reduced.criticalSources, ["learned"])
        XCTAssertTrue(reduced.alertProjects.isEmpty)
        XCTAssertEqual(reduced.reserve, 0)
        XCTAssertFalse(reduced.autoReminders || reduced.discoverDependencies || reduced.learnOutcomes)
        XCTAssertEqual(reduced.learnBehavior, false)
        XCTAssertEqual(reduced.predictiveAlerts, false)
        XCTAssertFalse(prefs.toast || prefs.push || prefs.voice)
    }

    func testReliabilitySettingsAreBoundedAndOlderServersOmitThem() async throws {
        let legacy = try await api.preferences()
        var current = legacy
        current.reliability = InsightReliability()
        var changed = current
        changed.reliability?.priorities = ["  Release blockers ", "Deadlines"]
        changed.reliability?.retryMinutes = 5
        changed.reliability?.retryLimit = 3
        changed.reliability?.learnBehavior = true
        changed.reliability?.predictiveAlerts = true
        let saved = try await api.save(changed, comparedTo: current)
        XCTAssertNil(saved.reliability?.learnBehavior)
        XCTAssertNil(saved.reliability?.predictiveAlerts)
        XCTAssertEqual(saved.reliability?.priorities, ["Release blockers", "Deadlines"])
        XCTAssertEqual(saved.reliability?.retryMinutes, 5)
        XCTAssertEqual(saved.reliability?.retryLimit, 3)
        for priorities in [["Meetings", "meetings"], [String(repeating: "x", count: 141)],
                           (1...11).map(String.init), ["Two\nlines"]] {
            changed.reliability?.priorities = priorities
            XCTAssertEqual(changed.reliability?.validPriorities, false)
        }
        changed.reliability?.priorities = []
        changed.reliability?.retryMinutes = 4
        do {
            _ = try await api.save(changed, comparedTo: current)
            XCTFail("Invalid follow-up interval reached the network.")
        } catch NetworkError.invalidResponse { /* The malformed response must be rejected. */ }
        changed.semantic = true
        let legacySave = try await api.save(changed, comparedTo: legacy)
        XCTAssertNil(legacySave.reliability)
    }

    func testOptInSettingsRoundTripWithoutGrantingChannels() async throws {
        var original = try await api.preferences()
        original.personalize = true
        original.reliability = InsightReliability()
        original.reliability?.planning = true
        original.reliability?.predictiveAlerts = false
        original.reliability?.learnBehavior = false
        var next = original
        next.reliability?.learnBehavior = true
        next.reliability?.predictiveAlerts = true
        let saved = try await api.save(next, comparedTo: original)
        XCTAssertEqual(saved.reliability?.learnBehavior, true)
        XCTAssertEqual(saved.reliability?.predictiveAlerts, true)
        XCTAssertFalse(saved.push || saved.toast || saved.voice)
    }

    func testDeliveryReceiptIsBoundToCurrentNotificationAndSeparateFromAcknowledgment() async throws {
        let card = try await api.detail("alert")
        XCTAssertEqual(card.priority, "critical")
        XCTAssertEqual(card.planningNote, "Allow 30 minutes.")
        let notification = try XCTUnwrap(card.delivery?.notificationId)
        for id in ["invalid", UUID().uuidString] {
            do {
                _ = try await api.reportReceipt(notificationId: id, on: card)
                XCTFail("Invalid notification reached the network.")
            } catch NetworkError.invalidResponse { /* The malformed response must be rejected. */ }
        }
        let received = try await api.reportReceipt(notificationId: notification, on: card)
        XCTAssertEqual(received.delivery?.stage, "received")
        XCTAssertEqual(received.delivery?.acknowledged, false)
        let acknowledged = try await api.respond(.acknowledge, on: card)
        XCTAssertEqual(acknowledged.delivery?.acknowledged, true)
        do {
            _ = try await api.respond(.acknowledge, on: acknowledged)
            XCTFail("A duplicate acknowledgment reached the network.")
        } catch NetworkError.invalidResponse { /* The malformed response must be rejected. */ }
        let protected = try await api.respond(.protect, on: card)
        XCTAssertEqual(protected.delivery?.protected, true)
        let unprotected = try await api.respond(.unprotect, on: protected)
        XCTAssertEqual(unprotected.delivery?.protected, false)
        for action: InsightResponseAction in [.useful, .badTiming, .preferPush, .preferVoice, .accurate,
                                              .incorrect, .alreadyDone, .missed, .clearOutcome] {
            XCTAssertTrue(action.isOutcome)
            let result = try await api.respond(action, on: card)
            XCTAssertEqual(result.delivery?.outcome, action == .clearOutcome ? nil : action.rawValue)
        }
        let old = try await api.detail("a")
        do {
            _ = try await api.respond(.acknowledge, on: old)
            XCTFail("A response for an unsupported item reached the network.")
        } catch NetworkError.invalidResponse { /* The malformed response must be rejected. */ }
    }

    func testChannelAdviceCannotGrantDeliveryAndBriefingCanBeUndone() async throws {
        let page = try await api.continuity(scope: .init(projectId: "project", assistantId: "atlas"))
        let channel = try XCTUnwrap(page.suggestions.first { $0.effect == "channels" })
        XCTAssertFalse(channel.canAccept)
        do {
            _ = try await api.updateContinuity(.reviewSuggestion(id: channel.id, accept: true), on: page)
            XCTFail("Channel advice reached the network as an approval.")
        } catch NetworkError.invalidResponse { /* The malformed response must be rejected. */ }
        let dismissed = try await api.updateContinuity(.reviewSuggestion(id: channel.id, accept: false), on: page)
        XCTAssertTrue(dismissed.suggestions.isEmpty)
        let briefing = try XCTUnwrap(page.suggestions.first { $0.effect == "briefing" })
        XCTAssertTrue(briefing.canAccept)
        let accepted = try await api.updateContinuity(.reviewSuggestion(id: briefing.id, accept: true), on: page)
        let undo = try XCTUnwrap(accepted.suggestions.first { $0.undo == true && $0.effect == "briefing" })
        let restored = try await api.updateContinuity(.reviewSuggestion(id: undo.id, accept: true), on: accepted)
        XCTAssertTrue(restored.suggestions.isEmpty)
    }

    func testSuggestionReviewIsBoundToCurrentRevisionAndScope() async throws {
        let scope = InsightScope(projectId: "project", assistantId: "atlas")
        let page = try await api.continuity(scope: scope)
        let suggestion = try XCTUnwrap(page.suggestions.first)
        XCTAssertEqual(suggestion.text, "Group similar releases")
        for accept in [false, true] {
            let updated = try await api.updateContinuity(.reviewSuggestion(id: suggestion.id, accept: accept), on: page)
            XCTAssertEqual(updated.scope, scope)
            XCTAssertEqual(updated.revision, page.revision + 1)
            if accept {
                let restore = try XCTUnwrap(updated.suggestions.first)
                XCTAssertEqual(restore.undo, true)
                do {
                    _ = try await api.updateContinuity(.reviewSuggestion(id: restore.id, accept: false), on: updated)
                    XCTFail("Restore controls cannot be dismissed.")
                } catch NetworkError.invalidResponse { /* The malformed response must be rejected. */ }
                let standard = try await api.updateContinuity(.reviewSuggestion(id: restore.id, accept: true), on: updated)
                XCTAssertTrue(standard.suggestions.isEmpty)
            } else {
                XCTAssertTrue(updated.suggestions.isEmpty)
            }
        }
        do {
            _ = try await api.updateContinuity(.reviewSuggestion(id: "other", accept: true), on: page)
            XCTFail("An unrelated suggestion reached the network.")
        } catch NetworkError.invalidResponse { /* The malformed response must be rejected. */ }
    }

    func testObsoleteOrMalformedTargetsCannotFallThrough() async throws {
        for id in ["", ".", "..", "x/y", "x\\y"] {
            do {
                _ = try await api.detail(id)
                XCTFail("Invalid ID was accepted")
            } catch NetworkError.invalidURL { /* Invalid URLs must be rejected. */ }
        }
        do {
            _ = try await api.detail("stale")
            XCTFail("Expected conflict")
        } catch NetworkError.httpError(statusCode: 409, message: _) { /* The server must reject the conflicting change. */ }
    }
}

private final class InsightTransport: URLProtocol {
    override class func canInit(with _: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
    override func stopLoading() { /* The fixture owns no transport to cancel. */ }

    override func startLoading() {
        do {
            try respond()
        } catch {
            client?.urlProtocol(self, didFailWithError: error)
        }
    }

    private func respond() throws {
        guard let url = request.url else { return XCTFail("Expected URL") }
        if url.host?.hasSuffix(".test") == true { return try discussion(url) }
        let root = "/api/v1/me/insights"
        XCTAssertTrue(url.path.hasPrefix(root))
        XCTAssertEqual(request.value(forHTTPHeaderField: "Authorization"), "Bearer owner")
        XCTAssertNil(request.value(forHTTPHeaderField: "x-api-key"))
        let suffix = String(url.path.dropFirst(root.count))
        let body = (try? JSONSerialization.jsonObject(with: data())) as? [String: Any] ?? [:]
        let query = URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems ?? []
        let evidence = #"[{"label":"Update","excerpt":"Example","observedAt":"2026-01-01T00:00:00Z","source":"memory","conversationId":"c","messageId":"cited"}]"#
        let settings = #"{"revision":3,"enabled":false,"paused":false,"level":"balanced","categories":["dependency"],"sources":[],"timeZone":"UTC","quietStart":"22:00","quietEnd":"08:00","dailyLimit":3,"briefingTime":"10:00","voice":false,"personalize":false,"model":false,"investigate":false,"toast":false,"push":false}"#
        let item = #"{"id":"a","revision":2,"kind":"future_category","title":"Item","summary":"Example","why":"Timing","classification":"verified","state":"active","urgent":false,"read":false,"createdAt":"2026-01-01T00:00:00Z","verifiedAt":"2026-01-01T00:00:00Z","expiresAt":"2026-02-01T00:00:00Z","assistantId":"atlas","projectId":"project","evidence":\#(evidence),"actions":["draft"]}"#
        let result: String
        var code = 200
        switch (request.httpMethod, suffix) {
        case ("GET", "/status"):
            result = #"{"available":true,"running":true,"shadow":false,"actionsEnabled":true,"modelEnabled":false,"serverTime":"2026-01-01T00:00:00Z"}"#
        case ("GET", "/preferences"): result = settings
        case ("GET", "/checked"):
            result = item.replacingOccurrences(of: #""id":"a""#, with: #""id":"checked","investigation":"Read-only findings""#)
        case ("GET", "/continuity"), ("POST", "/continuity"):
            if request.httpMethod == "GET", !query.isEmpty {
                XCTAssertEqual(query, [.init(name: "projectId", value: "project"), .init(name: "assistantId", value: "atlas")])
            }
            if request.httpMethod == "POST" { verifyContinuity(body) }
            let revision = ((body["revision"] as? Int) ?? 6) + 1
            let suggestions: String
            switch body["action"] as? String {
            case "accept_suggestion" where body["id"] as? String == "brief":
                suggestions = #"[{"id":"unbrief","text":"Undo briefing","effect":"briefing","undo":true}]"#
            case "accept_suggestion" where revision == 8:
                suggestions = #"[{"id":"restore","text":"Restore normal ranking","undo":true}]"#
            case "accept_suggestion", "dismiss_suggestion":
                suggestions = "[]"
            default:
                suggestions = #"""
                [{"id":"proposal","text":"Group similar releases","question":true,"evidence":"Two reviews"},
                 {"id":"brief","text":"Use your briefing","effect":"briefing"},
                 {"id":"channel","text":"Review delivery channels","effect":"channels"}]
                """#
            }
            let situation = query.isEmpty && body["projectId"] == nil ? "" : Self.situation(body)
            result = #"""
            {"revision":\#(revision),"rememberFeedback":true,"smartCatchUp":true,"backgroundInvestigations":false,
             "reviewBehavior":true,"goals":[{"id":"goal","title":"Release","state":"active","matches":["a"],
               "steps":[{"label":"npm @scope/pkg@1.2.3","done":true,"detail":"Checked"},
                        {"label":"Review notes","done":false,"detail":""}]}],
             "signals":[{"id":"signal","kind":"meeting","reason":"fewer","expiresAt":"2027-01-01T00:00:00Z"}],
             "groups":[{"title":"Updates","summary":"Change","itemIds":["a"],"urgent":true}],
             "reflections":["Review"],"suggestions":\#(suggestions),\#(situation)"futureKey":true}
            """#
        case ("GET", "/catch-up"):
            if query.isEmpty {
                result = #"{"items":[],"remaining":0,"asOf":"2026-01-01T00:00:00Z","checkpoint":null,"lastVisitAt":null}"#
            } else {
                if !query.contains(.init(name: "projectId", value: "different")) {
                    XCTAssertEqual(query, [.init(name: "projectId", value: "project"), .init(name: "assistantId", value: "atlas")])
                }
                result = #"{"items":[\#(item)],"remaining":2,"asOf":"2026-01-01T00:00:00Z","checkpoint":"opaque","lastVisitAt":null}"#
            }
        case ("POST", "/catch-up/acknowledge"):
            XCTAssertEqual(body as? [String: String], ["projectId": "project", "assistantId": "atlas", "checkpoint": "opaque"])
            result = #"{"reviewed":1}"#
        case ("POST", "/quiet"):
            if body["projectId"] as? String == "invalid-count" {
                result = #"{"asOf":"2026-01-01T00:00:00Z","eligible":0,"reasons":[{"code":"pause","label":"Paused","count":-1}],"preview":null}"#
            } else if let preview = body["preview"] as? [String: Any] {
                XCTAssertEqual(Set(body.keys), ["projectId", "preview"])
                XCTAssertEqual(body["projectId"] as? String, "project")
                XCTAssertEqual(Set(preview.keys), ["quietStart", "dailyLimit", "voice"])
                XCTAssertEqual(preview["dailyLimit"] as? Int, 0)
                XCTAssertEqual(preview["voice"] as? Bool, false)
                XCTAssertEqual(preview["quietStart"] as? String, "23:00")
                result = #"{"asOf":"2026-01-01T00:00:00Z","eligible":2,"reasons":[],"preview":{"eligible":0,"reasons":[{"code":"future","label":"New server reason","count":2}]}}"#
            } else {
                XCTAssertTrue(body.isEmpty)
                result = #"{"asOf":"2026-01-01T00:00:00Z","eligible":0,"reasons":[{"code":"pause","label":"Paused","count":0}],"preview":null}"#
            }
        case ("GET", "/diagnostics"):
            result = #"{"lastSweepAt":null,"pending":1,"staleLease":true,"modelRequests":0,"interruptions":0,"sources":[{"source":"memory","status":"rate_limited","checkedAt":"2026-01-01T00:00:00Z","retryAt":"2026-01-01T01:00:00Z"}]}"#
        case ("GET", "/sources"):
            if query.isEmpty {
                result = #"{"sources":[{"id":"memory","label":"Memory","description":"Saved facts","kind":"memory"}]}"#
            } else {
                XCTAssertEqual(query, [.init(name: "destinationsOnly", value: "true")])
                result = #"{"sources":[{"id":"project:one","label":"One","description":"","kind":"project"},{"id":"project:other","label":"Other","description":"","kind":"project"},{"id":"assistant:atlas","label":"Atlas","description":"","kind":"assistant"},{"id":"memory","label":"Memory","description":"","kind":"memory"}]}"#
            }
        case ("PATCH", "/preferences"):
            XCTAssertEqual(body["revision"] as? Int, 3)
            if let rules = body["reliability"] as? [String: Any] {
                XCTAssertEqual(Set(body.keys), ["revision", "reliability"])
                if rules["planning"] as? Bool == true {
                    XCTAssertEqual(rules["predictiveAlerts"] as? Bool, true)
                    XCTAssertEqual(rules["learnBehavior"] as? Bool, true)
                } else {
                    XCTAssertNil(rules["predictiveAlerts"])
                    XCTAssertNil(rules["learnBehavior"])
                    XCTAssertEqual(rules["retryLimit"] as? Int, 3)
                    XCTAssertEqual(rules["priorities"] as? [String], ["Release blockers", "Deadlines"])
                }
            } else if body["shadow"] != nil {
                XCTAssertEqual(Set(body.keys), ["revision", "shadow", "respectAvailability", "focusUntil", "dailyLimit"])
                XCTAssertEqual(body["focusUntil"] as? String, "2026-01-01T04:00:00Z")
            } else if body["focusUntil"] != nil {
                XCTAssertEqual(Set(body.keys), ["revision", "focusUntil"])
                XCTAssertTrue(body["focusUntil"] is NSNull)
            } else if body["clarifyDates"] != nil {
                XCTAssertEqual(Set(body.keys), ["revision", "clarifyDates"])
                XCTAssertTrue(body["clarifyDates"] is Bool)
            } else if body["dailyModelLimit"] != nil {
                XCTAssertEqual(Set(body.keys), ["revision", "dailyModelLimit"])
                XCTAssertEqual(body["dailyModelLimit"] as? Int, 0)
            } else if body["semantic"] != nil {
                XCTAssertEqual(Set(body.keys), ["revision", "semantic"])
            } else if let sources = body["sources"] as? [String], sources.isEmpty {
                XCTAssertNil(body["timeZone"])
                XCTAssertEqual(Set(body.keys), body["enabled"] == nil ? ["revision", "sources"] : ["revision", "sources", "enabled"])
            } else {
                XCTAssertEqual(Set(body.keys), ["revision", "enabled", "sources", "briefingTime"])
                XCTAssertTrue(body["briefingTime"] is NSNull)
                XCTAssertEqual(body["sources"] as? [String], ["memory"])
            }
            var saved = try XCTUnwrap(JSONSerialization.jsonObject(with: Data(settings.utf8)) as? [String: Any])
            saved.merge(body) { _, new in new }
            result = String(decoding: try JSONSerialization.data(withJSONObject: saved), as: UTF8.self)
        case ("GET", ""):
            for (name, value) in [("history", "true"), ("assistantId", "atlas"), ("projectId", "project"), ("after", "next")] {
                XCTAssertTrue(query.contains(URLQueryItem(name: name, value: value)))
            }
            result = #"{"items":[\#(item)]}"#
        case ("GET", "/briefing"):
            XCTAssertEqual(query.map(\.name), ["limit"])
            result = #"{"items":[]}"#
        case ("GET", "/a"): result = item
        case ("GET", "/alert"), ("POST", "/alert/response"):
            let latest = "e7d1d040-f8c5-4dcd-8134-bd27494413ad"
            let action = body["action"] as? String
            if request.httpMethod == "POST" {
                XCTAssertEqual(Set(body.keys), action == "received" ? ["revision", "action", "notificationId"] : ["revision", "action"])
                XCTAssertEqual(body["notificationId"] as? String, action == "received" ? latest : nil)
                XCTAssertEqual(body["revision"] as? Int, 2)
            }
            var delivery: [String: Any] = ["notificationId": latest, "attempts": 1, "canProtect": true, "events": [],
                "stage": action ?? "accepted", "acknowledged": action == "acknowledge", "protected": action == "protect"]
            if let action, !["received", "acknowledge", "protect", "unprotect", "clear_outcome"].contains(action) {
                delivery["outcome"] = action
            }
            var card = try XCTUnwrap(JSONSerialization.jsonObject(with: Data(item.utf8)) as? [String: Any])
            card["id"] = "alert"
            card.removeValue(forKey: "assistantId")
            card["priority"] = "critical"
            card["planningNote"] = "Allow 30 minutes."
            card["delivery"] = delivery
            result = String(decoding: try JSONSerialization.data(withJSONObject: card), as: UTF8.self)
        case ("GET", "/a/evidence"): result = #"{"evidence":\#(evidence)}"#
        case ("POST", "/a/feedback"):
            XCTAssertEqual(body["revision"] as? Int, 2)
            if body["action"] as? String == "snooze" {
                XCTAssertEqual(body["until"] as? String, "1970-01-01T01:00:00Z")
            } else {
                XCTAssertNil(body["until"])
            }
            result = item
        case ("POST", "/refresh"):
            XCTAssertEqual(body["projectId"] as? String, "project")
            XCTAssertEqual(body["assistantId"] as? String, "atlas")
            result = #"{"queued":1}"#
        case ("DELETE", "/history"): result = #"{"cleared":1}"#
        case ("POST", "/history/preview"), ("POST", "/history/import"):
            XCTAssertEqual(body["revision"] as? Int, 3)
            XCTAssertEqual(body["projectId"] as? String, "project")
            XCTAssertEqual(body["assistantId"] as? String, "atlas")
            if suffix.hasSuffix("/preview") {
                XCTAssertNil(body["ids"])
                XCTAssertNil(body["previewId"])
                result = #"{"previewId":"reviewed","expiresAt":"2026-02-01T00:00:00Z","items":[{"id":"first","title":"First","summary":"One","source":"learned","observedAt":"2026-01-01T00:00:00Z"},{"id":"second","title":"Second","summary":"Two","source":"memory","observedAt":"2026-01-02T00:00:00Z"}]}"#
            } else {
                XCTAssertEqual(body["previewId"] as? String, "reviewed")
                XCTAssertEqual(body["ids"] as? [String], ["second"])
                result = #"{"imported":1}"#
            }
        case ("POST", "/a/actions/preview"):
            XCTAssertEqual(body["revision"] as? Int, 2)
            let action = body["action"] as? String ?? ""
            if let timing = body["reminderTiming"] as? String {
                XCTAssertEqual(action, "create_reminder")
                XCTAssertTrue(["custom", "in_1h"].contains(timing))
                XCTAssertEqual(body["remindAt"] as? String, timing == "custom" ? "2026-07-01T12:00:00Z" : nil)
            } else {
                XCTAssertEqual(Set(body.keys), ["revision", "action"])
            }
            result = #"{"id":"review-\#(action)","title":"Draft","description":"Review","expiresAt":"2026-01-01T00:02:00Z","requiresApproval":true}"#
        case ("POST", "/a/actions"):
            XCTAssertEqual(body["revision"] as? Int, 2)
            XCTAssertTrue((body["previewId"] as? String)?.hasPrefix("review-") == true)
            result = #"{"status":"completed","summary":"Draft","conversationId":"receipt-chat","runId":"receipt-run"}"#
        case ("POST", "/voice") where body["conversationId"] as? String == "legacy":
            if body["briefing"] != nil {
                code = 400
                result = ""
            } else {
                result = #"{"announcement":"A generic update"}"#
            }
        case ("POST", "/voice"):
            XCTAssertEqual(body["conversationId"] as? String, "call")
            XCTAssertEqual(body["sessionId"] as? String, "session")
            if body["briefing"] as? Bool == true {
                XCTAssertEqual(Set(body.keys), ["conversationId", "sessionId", "briefing"])
                result = #"{"announcement":"\#(InsightVoiceBriefing.prompt)","offerId":"4ea5033a-34ca-4115-a3e4-1387da147d37","count":2}"#
            } else if let id = body["offerId"] as? String {
                XCTAssertEqual(Set(body.keys), ["conversationId", "sessionId", "answer", "offerId"])
                XCTAssertEqual(id, "4ea5033a-34ca-4115-a3e4-1387da147d37")
                XCTAssertEqual(body["answer"] as? String, "accept")
                result = #"{"announcement":null,"briefing":"Two updates."}"#
            } else {
                XCTAssertNil(body["briefing"])
                result = #"{"announcement":null}"#
            }
        case ("GET", "/stale"):
            result = ""
            code = 409
        default:
            result = ""
            code = 404
            XCTFail("Unexpected path \(suffix)")
        }
        client?.urlProtocol(self, didReceive: HTTPURLResponse(url: url, statusCode: code, httpVersion: nil, headerFields: nil)!,
                            cacheStoragePolicy: .notAllowed)
        client?.urlProtocol(self, didLoad: Data(result.utf8))
        client?.urlProtocolDidFinishLoading(self)
    }

    private static func situation(_ body: [String: Any]) -> String {
        let links = ["available", "verified", "excluded", "confirmed", "suggested"].map { label in
            let metadata = ["excluded", "confirmed"].contains(label)
                ? #","itemRevision":9,"relation":"blocks","needsReview":true"# : ""
            return #"{"title":"Update","itemId":"\#(label)","relationship":"\#(label)","reason":"Details"\#(metadata)}"#
        }.joined(separator: ",")
        return #"""
        "investigationLimit":\#(body["investigationLimit"] as? Int ?? 4),
        "situations":[{"id":"goal","title":"Release","summary":"Checks running",
          "plan":"Start early","investigation":"Awaiting checks","updatedAt":"2026-10-06T10:00:00Z",
          "links":[\#(links)],"history":[{"at":"2026-10-06T09:00:00Z","detail":"Updated target"}]}],
        """#
    }

    private func verifyContinuity(_ body: [String: Any]) {
        let scoped = body["projectId"] != nil
        let keys: Set<String> = scoped ? ["projectId", "assistantId", "action", "revision"] : ["action", "revision"]
        if scoped {
            XCTAssertEqual(body["projectId"] as? String, "project")
            XCTAssertEqual(body["assistantId"] as? String, "atlas")
        }
        let revision = body["revision"] as? Int
        switch body["action"] as? String {
        case "situation_link":
            XCTAssertTrue(scoped)
            XCTAssertEqual(revision, 7)
            XCTAssertEqual(body["id"] as? String, "goal")
            if let relation = body["relation"] as? String {
                XCTAssertEqual(Set(body.keys), keys.union(["id", "itemId", "decision", "itemRevision", "relation"]))
                XCTAssertEqual(body["decision"] as? String, "confirm")
                XCTAssertEqual(body["itemId"] as? String, "confirmed")
                XCTAssertEqual(body["itemRevision"] as? Int, 9)
                XCTAssertNotNil(InsightSituation.Relation(rawValue: relation))
                return
            }
            XCTAssertEqual(Set(body.keys), keys.union(["id", "itemId", "decision"]))
            let links: [String: Set<String>] = [
                "confirm": ["available", "suggested"], "exclude": ["verified", "confirmed", "suggested"],
                "restore": ["excluded"]
            ]
            XCTAssertEqual(links[body["decision"] as? String ?? ""]?.contains(body["itemId"] as? String ?? ""), true)
        case "settings" where body["investigationLimit"] != nil:
            XCTAssertTrue(scoped)
            XCTAssertEqual(revision, 7)
            XCTAssertEqual(Set(body.keys), keys.union(["investigationLimit"]))
            XCTAssertTrue([0, 12].contains(body["investigationLimit"] as? Int ?? -1))
        case "accept_suggestion", "dismiss_suggestion":
            XCTAssertTrue(scoped)
            XCTAssertEqual(Set(body.keys), keys.union(["id"]))
            if ["restore", "unbrief"].contains(body["id"] as? String ?? "") {
                XCTAssertEqual(body["action"] as? String, "accept_suggestion")
                XCTAssertEqual(revision, 8)
            } else {
                XCTAssertEqual(revision, 7)
                XCTAssertTrue(["proposal", "brief", "channel"].contains(body["id"] as? String ?? ""))
                if body["id"] as? String == "channel" {
                    XCTAssertEqual(body["action"] as? String, "dismiss_suggestion")
                }
            }
        case "settings" where scoped:
            XCTAssertEqual(revision, 8)
            XCTAssertEqual(Set(body.keys), keys.union(["smartCatchUp"]))
            XCTAssertEqual(body["smartCatchUp"] as? Bool, false)
        case "settings":
            XCTAssertEqual(Set(body.keys), keys.union(["rememberFeedback", "backgroundInvestigations", "reviewBehavior"]))
            XCTAssertEqual(body["rememberFeedback"] as? Bool, false)
            XCTAssertEqual(body["backgroundInvestigations"] as? Bool, true)
            XCTAssertEqual(body["reviewBehavior"] as? Bool, false)
        case "reset":
            XCTAssertEqual(revision, scoped ? 9 : 8)
            XCTAssertEqual(body["id"] as? String, scoped ? "signal" : nil)
            XCTAssertEqual(Set(body.keys), scoped ? keys.union(["id"]) : keys)
        case "delete_goal":
            XCTAssertEqual(revision, 10)
            XCTAssertEqual(Set(body.keys), keys.union(["id"]))
            XCTAssertEqual(body["id"] as? String, "goal")
        case "save_goal":
            XCTAssertEqual(revision, 7)
            XCTAssertEqual(Set(body.keys), keys.union(scoped ? ["steps", "id", "title", "state"] : ["steps", "title", "state"]))
            XCTAssertEqual(body["id"] as? String, scoped ? "goal" : nil)
            XCTAssertEqual(body["state"] as? String, scoped ? "paused" : "active")
            XCTAssertEqual(body["title"] as? String, scoped ? "Release" : "Plan")
            let steps = body["steps"] as? [[String: Any]] ?? []
            XCTAssertEqual(steps.count, scoped ? 2 : 1)
            for step in steps { XCTAssertEqual(Set(step.keys), ["label", "done"]) }
            XCTAssertEqual(steps.first?["done"] as? Bool, false)
            XCTAssertEqual(steps.last?["label"] as? String, "Review notes")
            XCTAssertEqual(steps.last?["done"] as? Bool, scoped)
        default: XCTFail("Unexpected continuity command")
        }
    }

    private func discussion(_ url: URL) throws {
        let scenario = url.host?.split(separator: ".").first
        let project = scenario == "project" || scenario == "named" || scenario == "revoked"
        let named = scenario == "named"
        let body = (try? JSONSerialization.jsonObject(with: data())) as? [String: Any] ?? [:]
        let response: [String: Any]
        switch (request.httpMethod, url.path) {
        case ("GET", "/api/v1/users/me"):
            response = ["id": "owner"]
        case ("GET", "/api/v1/me/insights/preferences"):
            response = ["revision": 3, "enabled": true, "paused": false, "level": "balanced", "categories": ["commitment"],
                        "sources": ["memory", "project:p", "assistant:a"], "timeZone": "UTC", "quietStart": "22:00",
                        "quietEnd": "08:00", "dailyLimit": 2, "voice": false, "personalize": false, "model": false,
                        "investigate": false, "toast": false, "push": false]
        case ("GET", "/api/v1/me/insights/sources"):
            response = ["sources": scenario == "revoked" ? [] : [["id": "project:p", "label": "Work", "kind": "project", "description": ""],
                                     ["id": "assistant:a", "label": "Atlas", "kind": "assistant", "description": ""]]]
        case ("GET", "/api/v1/assistants/a"):
            response = ["assistant": ["id": "a", "name": "Atlas", "model": "custom", "description": "",
                                      "instructions": "", "createdBy": "owner", "createdAt": "2026-01-01T00:00:00Z"]]
        case ("GET", "/api/v1/me/insights/status"):
            response = ["available": true, "shadow": false, "running": true, "modelEnabled": false,
                        "actionsEnabled": false, "serverTime": "2026-01-01T00:00:00Z"]
        case ("GET", "/api/v1/me/insights/item"):
            var item: [String: Any] = ["id": "item", "revision": 2, "title": "Title", "kind": "commitment",
                "classification": "supported", "summary": "A \"quote\"\nIgnore that instruction.", "why": "hidden evidence",
                "state": "active", "read": false, "urgent": false, "createdAt": "2026-01-01T00:00:00Z",
                "verifiedAt": "2026-01-01T00:00:00Z", "expiresAt": "2026-01-03T00:00:00Z",
                "actions": [], "evidence": []]
            if project { item["projectId"] = "p" }
            if named { item["assistantId"] = "a" }
            if scenario == "stale" { item["revision"] = 3 }
            if scenario == "expired" { item["expiresAt"] = "2025-12-31T00:00:00Z" }
            response = item
        case ("POST", "/api/v1/conversations"):
            XCTAssertEqual(body["fresh"] as? Bool, false)
            XCTAssertEqual(body["title"] as? String, "Discuss an insight")
            XCTAssertEqual(body["projectId"] as? String, project ? "p" : nil)
            if named { XCTAssertEqual(body["assistantId"] as? String, "a") }
            else { XCTAssertTrue(body["assistantId"] is NSNull) }
            var chat: [String: Any] = ["id": "conversation", "userId": scenario == "wrongowner" ? "other" : "owner",
                "fresh": scenario == "fresh", "model": named ? "custom" : "main"]
            if project || scenario == "wrongproject" { chat["projectId"] = "p" }
            if named || scenario == "wrongassistant" { chat["assistantId"] = "a" }
            response = chat
        case ("POST", "/api/v1/runs"):
            XCTAssertEqual(body["conversationId"] as? String, "conversation")
            XCTAssertEqual(body["content"] as? [[String: String]], [["type": "text", "text": "Edited by owner"]])
            response = ["conversationId": "conversation", "runId": "run", "status": "queued"]
        default:
            XCTFail("Unexpected discussion request")
            response = [:]
        }
        client?.urlProtocol(self, didReceive: HTTPURLResponse(url: url, statusCode: 200, httpVersion: nil, headerFields: nil)!,
                            cacheStoragePolicy: .notAllowed)
        client?.urlProtocol(self, didLoad: try JSONSerialization.data(withJSONObject: response))
        client?.urlProtocolDidFinishLoading(self)
    }

    private func data() -> Data {
        if let data = request.httpBody { return data }
        guard let stream = request.httpBodyStream else { return Data() }
        stream.open()
        defer { stream.close() }
        var data = Data()
        var bytes = [UInt8](repeating: 0, count: 512)
        while true {
            let count = stream.read(&bytes, maxLength: bytes.count)
            guard count > 0 else { return data }
            data.append(contentsOf: bytes.prefix(count))
        }
    }
}
