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
            } catch NetworkError.invalidResponse {}
            do {
                _ = try await discussionClient("personal").sendDiscussion(review, message: "unsent",
                    regularChatConfirmed: true, providerStreamingEnabled: false)
                XCTFail("A different account or server cannot reuse a review")
            } catch NetworkError.invalidResponse {}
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
            } catch NetworkError.invalidResponse {}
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
            } catch NetworkError.invalidResponse {}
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
            } catch NetworkError.invalidResponse {}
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
        } catch NetworkError.invalidResponse {}
        do {
            _ = try await api.catchUp(scope: .init(projectId: "different"))
            XCTFail("A cross-scope item cannot be silently acknowledged")
        } catch NetworkError.invalidResponse {}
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
            } catch NetworkError.invalidResponse {}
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
            } catch NetworkError.invalidResponse {}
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

    func testObsoleteOrMalformedTargetsCannotFallThrough() async throws {
        for id in ["", ".", "..", "x/y", "x\\y"] {
            do {
                _ = try await api.detail(id)
                XCTFail("Invalid ID was accepted")
            } catch NetworkError.invalidURL {}
        }
        do {
            _ = try await api.detail("stale")
            XCTFail("Expected conflict")
        } catch NetworkError.httpError(statusCode: 409, message: _) {}
    }
}

private final class InsightTransport: URLProtocol {
    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
    override func stopLoading() {}

    override func startLoading() {
        guard let url = request.url else { return XCTFail("Expected URL") }
        if url.host?.hasSuffix(".test") == true { return discussion(url) }
        let root = "/api/v1/me/insights"
        XCTAssertTrue(url.path.hasPrefix(root))
        XCTAssertEqual(request.value(forHTTPHeaderField: "Authorization"), "Bearer owner")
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
            if let preview = body["preview"] as? [String: Any] {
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
            if body["shadow"] != nil {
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
            } else {
                XCTAssertEqual(Set(body.keys), ["revision", "enabled", "sources", "briefingTime"])
                XCTAssertTrue(body["briefingTime"] is NSNull)
                XCTAssertEqual(body["sources"] as? [String], ["memory"])
            }
            var saved = try! JSONSerialization.jsonObject(with: Data(settings.utf8)) as! [String: Any]
            saved.merge(body) { _, new in new }
            result = String(decoding: try! JSONSerialization.data(withJSONObject: saved), as: UTF8.self)
        case ("GET", ""):
            for (name, value) in [("history", "true"), ("assistantId", "atlas"), ("projectId", "project"), ("after", "next")] {
                XCTAssertTrue(query.contains(URLQueryItem(name: name, value: value)))
            }
            result = #"{"items":[\#(item)]}"#
        case ("GET", "/briefing"):
            XCTAssertEqual(query.map(\.name), ["limit"])
            result = #"{"items":[]}"#
        case ("GET", "/a"): result = item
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
        case ("POST", "/voice"):
            XCTAssertEqual(body["conversationId"] as? String, "call")
            XCTAssertEqual(body["sessionId"] as? String, "session")
            result = #"{"announcement":null}"#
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

    private func discussion(_ url: URL) {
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
        client?.urlProtocol(self, didLoad: try! JSONSerialization.data(withJSONObject: response))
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
