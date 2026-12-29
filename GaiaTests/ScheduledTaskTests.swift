import GaiaSDK
import XCTest

@testable import Gaia

final class ScheduledTaskTests: XCTestCase {
    private func task(
        dueAt: String = "2030-11-03T05:30:00Z", status: String = "active",
        routing: String = "dedicated_conversation", hasTarget: Bool = false
    ) throws -> ScheduledTask {
        let json = """
            {"id":"task","status":"\(status)","executionMode":"run",
             "schedule":{"timezone":"America/New_York","dueAt":"\(dueAt)"},
             "nextTriggerAt":"\(dueAt)","conversationRoutingPolicy":"\(routing)",
             "originConversationId":"origin","targetConversationId":\(hasTarget ? #""delivery""# : "null"),
             "payload":{"kind":"run","content":[{"type":"text","text":"Original"}],
                        "instructions":"Keep","maxSteps":12}}
            """
        return try JSONDecoder().decode(ScheduledTask.self, from: Data(json.utf8))
    }

    func testOnlyInFlightExecutionsOpenASpecificRun() {
        for status in ["running", "awaiting_run", "completed", "cancelled", "failed", "skipped"] {
            let execution = ScheduledTaskExecution(id: "execution", status: status, runId: "run",
                                                  startedAt: "2030-01-01T00:00:00Z", errorMessage: nil, skipReason: nil)
            XCTAssertEqual(execution.pendingRunId, status == "awaiting_run" ? "run" : nil)
        }
    }

    func testTimeZoneOnlyEditPreservesDeliveryInstant() throws {
        let original = try task(dueAt: "2030-11-03T06:30:19.123Z")
        var draft = ScheduledTaskDraft(task: original)
        draft.timezone = "UTC"
        let updated = try draft.updateBody(original: original, latest: original)
        XCTAssertEqual(updated["schedule"]?.objectValue?["dueAt"], .string(original.nextTriggerAt))
    }

    func testConversationLinkUsesScheduledDeliveryPolicy() throws {
        XCTAssertNil(try task().conversationId)
        XCTAssertEqual(try task(hasTarget: true).conversationId, "delivery")
        XCTAssertEqual(try task(routing: "reply_to_origin", hasTarget: true).conversationId, "origin")
    }

    @MainActor func testUpcomingUsesChronologicalOrderAcrossTimeZones() throws {
        let sooner = try task(dueAt: "2030-11-04T09:00:00+05:00")
        let later = try task(dueAt: "2030-11-04T05:00:00Z")
        let paused = try task(status: "paused")
        XCTAssertEqual(ScheduledTasksViewModel.upcomingTasks(in: [later, paused, sooner]), [sooner, later])
    }

    func testUnrecognizedContentCanBeRescheduledWithoutReplacingThePayload() throws {
        let original = try task()
        var object = try XCTUnwrap(JSONSerialization.jsonObject(with: JSONEncoder().encode(original)) as? [String: Any])
        let image = ["type": "image", "url": "attachment"]
        for items in [[image], [["type": "text", "text": original.text], image]] {
            object["payload"] = ["kind": "run", "content": items]
            let latest = try JSONDecoder().decode(ScheduledTask.self, from: JSONSerialization.data(withJSONObject: object))
            XCTAssertFalse(latest.supportsTextEditing)
            var draft = ScheduledTaskDraft(task: latest)
            draft.date.addTimeInterval(3600)
            XCTAssertEqual(Set(try draft.updateBody(original: latest, latest: latest).keys), ["schedule"])

            var concurrent = ScheduledTaskDraft(task: original)
            concurrent.text = "Edited after opening"
            XCTAssertThrowsError(try concurrent.updateBody(original: original, latest: latest))
        }
    }

    func testMatchingRemoteTextEditPreservesSeparateContentItems() throws {
        let original = try task()
        var object = try XCTUnwrap(JSONSerialization.jsonObject(with: JSONEncoder().encode(original)) as? [String: Any])
        object["payload"] = ["kind": "run", "content": [
            ["type": "text", "text": "First"], ["type": "text", "text": "Second"]
        ]]
        let latest = try JSONDecoder().decode(ScheduledTask.self, from: JSONSerialization.data(withJSONObject: object))
        var draft = ScheduledTaskDraft(task: original)
        draft.text = "First\n\nSecond\n"
        XCTAssertTrue(try draft.updateBody(original: original, latest: latest).isEmpty)
        draft.model = "other-model"
        let payload = try draft.updateBody(original: original, latest: latest)["payload"]?.objectValue
        XCTAssertEqual(payload?["content"], latest.payload["content"])
    }

    func testIdenticalConcurrentRescheduleDoesNotConflictOrWriteAgain() throws {
        let original = try task()
        let latest = try task(dueAt: "2030-11-04T05:30:00.000Z")
        var draft = ScheduledTaskDraft(task: original)
        draft.date = try XCTUnwrap(ScheduledTaskFormatting.date(latest.nextTriggerAt))
        XCTAssertTrue(try draft.updateBody(original: original, latest: latest).isEmpty)
    }

    func testCreateSeparatesDestinationAndOmitsDefaultModel() throws {
        var draft = ScheduledTaskDraft()
        draft.text = "Reminder"
        draft.timezone = "UTC"
        let dedicated = try draft.createBody()

        XCTAssertNil(dedicated["conversationId"])
        XCTAssertNil(dedicated["payload"]?.objectValue?["model"])

        draft.existingConversation = true
        XCTAssertThrowsError(try draft.createBody())
        draft.conversationId = "conversation"
        let existing = try draft.createBody()
        XCTAssertEqual(existing["conversationId"], .string("conversation"))
        XCTAssertEqual(existing["conversationRoutingPolicy"], .string("reply_to_origin"))
    }

    func testTextEditPreservesAdvancedSettingsAndConcurrentSchedule() throws {
        let original = try task()
        let latest = try task(dueAt: "2030-11-03T06:30:00Z")
        var draft = ScheduledTaskDraft(task: original)
        draft.text = "Edited"

        let body = try draft.updateBody(original: original, latest: latest)

        XCTAssertNil(body["schedule"])
        XCTAssertEqual(body["payload"]?.objectValue?["instructions"], .string("Keep"))
        XCTAssertEqual(body["payload"]?.objectValue?["maxSteps"], original.payload["maxSteps"])
    }

    func testScheduleEditRejectsHiddenDSTAndSubsecondChanges() throws {
        let original = try task()
        var draft = ScheduledTaskDraft(task: original)
        draft.date = draft.date.addingTimeInterval(86400)

        for instant in ["2030-11-03T06:30:00Z", "2030-11-03T05:30:00.001Z"] {
            let latest = try task(dueAt: instant)
            XCTAssertThrowsError(try draft.updateBody(original: original, latest: latest))
        }
    }

    func testUnchangedDraftDoesNotRewritePersistedSchedule() throws {
        let original = try task(dueAt: "2030-11-03T06:30:00.123Z")
        let draft = ScheduledTaskDraft(task: original)

        XCTAssertTrue(try draft.updateBody(original: original, latest: original).isEmpty)
    }

    func testCompletedTaskCannotBeUpdated() throws {
        let original = try task()
        var draft = ScheduledTaskDraft(task: original)
        draft.text = "Edited"

        XCTAssertThrowsError(try draft.updateBody(original: original, latest: task(status: "completed")))
    }

    func testReopeningNativeRepeatRulesPreservesCron() throws {
        for (cron, expected) in [("0 15 9 * * *", ScheduledTaskRepeat.daily),
                                 ("0 0 8 * * 1-5", .weekdays), ("0 30 1 * * 0", .weekly),
                                 ("0 */15 * * * *", .custom), ("0 05 9 * * *", .custom)] {
            let json = """
                {"id":"repeat","status":"active","executionMode":"message","schedule":{"timezone":"America/Detroit",
                 "recurrenceRule":"\(cron)"},"nextTriggerAt":"2030-11-03T06:30:00Z","conversationRoutingPolicy":"dedicated_conversation",
                 "payload":{"content":[{"type":"text","text":"Reminder"}]}}
                """
            let task = try JSONDecoder().decode(ScheduledTask.self, from: Data(json.utf8))
            let draft = ScheduledTaskDraft(task: task)
            XCTAssertEqual(draft.repeatRule, expected)
            XCTAssertEqual(try draft.schedule()["recurrenceRule"], .string(cron))
            XCTAssertTrue(try draft.updateBody(original: task, latest: task).isEmpty)
        }
    }

    func testRecurrenceUsesSelectedTimezoneAndValidatesIt() throws {
        var draft = ScheduledTaskDraft()
        draft.text = "Morning"
        draft.date = try XCTUnwrap(ScheduledTaskFormatting.date("2030-02-01T14:15:00Z"))
        draft.timezone = "America/New_York"
        draft.repeatRule = .weekdays

        XCTAssertEqual(try draft.schedule()["recurrenceRule"], .string("0 15 9 * * 1-5"))

        draft.timezone = "invalid"
        XCTAssertThrowsError(try draft.schedule())
    }
}

@MainActor final class ScheduledTaskMarinTests: XCTestCase {
    private var services: ServiceBundle!
    private var taskIDs = Set<String>()
    private var chatIDs = Set<String>()

    override func setUp() async throws {
        try XCTSkipUnless(ProcessInfo.processInfo.environment["GAIA_TASKS_LIVE"] == "1")
        _ = try requireLiveTestServer()
        for _ in 0..<30 {
            if KeychainHelper.getFromKeychain(key: "BEARER_TOKEN") != nil { break }
            try await Task.sleep(for: .milliseconds(500))
        }
        guard KeychainHelper.getFromKeychain(key: "BEARER_TOKEN") != nil else {
            throw XCTSkip("Sign in on the QA simulator first")
        }
        services = try ServiceHelper.setupServices()
    }

    override func tearDown() async throws {
        for id in taskIDs {
            do { try await services.scheduledTasksService.operate(id: id, action: .delete) }
            catch { XCTFail("Could not remove test task \(id): \(error.localizedDescription)") }
        }
        for id in chatIDs {
            do {
                let runs = try await services.runsService.listRuns(conversationId: id)
                for run in runs where [.running, .queued].contains(run.status) {
                    try await services.runsService.cancelRun(run.id)
                }
                _ = try await services.integrationService.apiClient.request("/conversations/\(id)", method: .DELETE)
            } catch { XCTFail("Could not clean up test conversation \(id): \(error.localizedDescription)") }
        }
    }

    func testScheduledDeliveriesAndLifecycle() async throws {
        let service = services.scheduledTasksService
        _ = try await service.list()
        let label = "Native Tasks QA " + String(UUID().uuidString.prefix(8))
        var draft = ScheduledTaskDraft()
        draft.text = label + " dedicated"
        draft.date = Date().addingTimeInterval(65)
        let dedicated = try await service.save(original: nil, draft: draft)
        taskIDs.insert(dedicated.id)
        let chat = try await services.conversationService.createConversation(title: label, model: "openai/gpt-6.1-sol")
        chatIDs.insert(chat.id)
        draft.existingConversation = true
        draft.conversationId = chat.id
        draft.text = label + " existing"
        let existing = try await service.save(original: nil, draft: draft)
        taskIDs.insert(existing.id)
        draft.text = label + " recurring"
        draft.repeatRule = .custom
        draft.cron = "0 0 3 1 1 *"
        let recurrent = try await service.save(original: nil, draft: draft)
        taskIDs.insert(recurrent.id)
        try await service.operate(id: recurrent.id, action: .pause)
        var edit = ScheduledTaskDraft(task: recurrent)
        edit.cron = "0 0 4 1 1 *"
        let retimed = try await service.save(original: recurrent, draft: edit)
        XCTAssertEqual(retimed.status, "paused")
        var stale = ScheduledTaskDraft(task: recurrent)
        stale.text += " revised"
        let merged = try await service.save(original: recurrent, draft: stale)
        XCTAssertEqual(merged.schedule, retimed.schedule)
        stale.text += " conflicting"
        do {
            _ = try await service.save(original: recurrent, draft: stale)
            XCTFail("Concurrent text edits must conflict")
        } catch ScheduledTaskFailure.conflict("text") { /* The server must reject the conflicting change. */ }
        try await service.operate(id: recurrent.id, action: .resume)
        try await service.operate(id: recurrent.id, action: .cancel)
        let afterCancel = try await service.list()
        XCTAssertEqual(afterCancel.first { $0.id == recurrent.id }?.status, "cancelled")
        var delivered = [ScheduledTask]()
        for _ in 0..<45 {
            let tasks = try await service.list()
            if let conversation = tasks.first(where: { $0.id == dedicated.id })?.targetConversationId {
                chatIDs.insert(conversation)
            }
            delivered = tasks.filter { $0.id == dedicated.id || $0.id == existing.id }
            if delivered.count == 2 && delivered.allSatisfy({ $0.status == "completed" }) { break }
            try await Task.sleep(for: .seconds(4))
        }
        XCTAssertEqual(delivered.count, 2)
        for task in delivered {
            XCTAssertEqual(task.status, "completed", task.lastErrorMessage ?? "")
            let history = try await service.executions(id: task.id)
            XCTAssertEqual(history.count, 1)
            let destination = try XCTUnwrap(task.conversationId)
            if task.id == existing.id { XCTAssertEqual(destination, chat.id) } else { XCTAssertNotEqual(destination, chat.id) }
            try await service.operate(id: task.id, action: .delete)
            taskIDs.remove(task.id)
            let messages = try await services.messageService.fetchMessages(chatId: destination)
            XCTAssertEqual(messages.filter { $0.content.contains { $0.text == task.text } }.count, 1)
        }
    }

    func testScheduledAIRun() async throws {
        let service = services.scheduledTasksService
        let chat = try await services.conversationService.createConversation(title: "Native scheduled Run QA " + UUID().uuidString, model: "openai/gpt-6.1-sol")
        chatIDs.insert(chat.id)
        var draft = ScheduledTaskDraft()
        draft.ai = true
        draft.existingConversation = true
        draft.conversationId = chat.id
        draft.date = Date().addingTimeInterval(65)
        draft.text = "Use approval_required_calculator to add 2 and 3. Wait for approval. Do nothing else."
        let task = try await service.save(original: nil, draft: draft)
        taskIDs.insert(task.id)
        for _ in 0..<60 {
            if let run = try await services.runsService.listRuns(conversationId: chat.id).first {
                let state = try await services.runsService.getRunRecovery(run.id)
                if state.pendingApproval != nil {
                    try await services.runsService.cancelRun(run.id)
                    for _ in 0..<10 {
                        if try await services.runsService.getRun(run.id).status == .cancelled { return }
                        try await Task.sleep(for: .seconds(1))
                    }
                    XCTFail("Scheduled Run did not cancel")
                    return
                }
                if [.completed, .failed, .cancelled].contains(state.status) {
                    XCTFail("Scheduled Run finished without a pending calculator approval: \(state.status)")
                    return
                }
            }
            try await Task.sleep(for: .seconds(3))
        }
        XCTFail("No scheduled Run reached approval")
    }
}

/// Uses a local URL protocol to deliver a transport error on demand, including during account changes.
@MainActor final class ScheduledTaskFailureTests: ConfiguredServerTestCase {
    override var fixtureHost: String { "tasks.invalid" }
    func testOfflineSaveRetainsDraftAndCoalescesDoubleTap() async throws {
        let model = makeModel()
        var draft = ScheduledTaskDraft()
        draft.text = "Unsaved draft"
        let started = expectation(description: "First save reached transport")
        var pending: TasksOfflineProtocol?
        TasksOfflineProtocol.receive = { request in
            pending = request
            started.fulfill()
        }
        defer { TasksOfflineProtocol.receive = nil }
        let first = Task { await model.save(original: nil, draft: draft) }
        await fulfillment(of: [started], timeout: 5)
        let second = await model.save(original: nil, draft: draft)
        XCTAssertFalse(second)
        let request = try XCTUnwrap(pending)
        request.client?.urlProtocol(request, didFailWithError: URLError(.notConnectedToInternet))
        let saved = await first.value
        XCTAssertFalse(saved)
        XCTAssertFalse(model.busy)
        XCTAssertNotNil(model.error)
        XCTAssertEqual(draft.text, "Unsaved draft")
    }

    func testPlainUnauthorizedResponsePromptsSignIn() async {
        let model = makeModel()
        var draft = ScheduledTaskDraft()
        draft.text = "Reminder"
        TasksOfflineProtocol.receive = { request in
            let response = HTTPURLResponse(url: request.request.url!, statusCode: 401, httpVersion: nil, headerFields: nil)!
            request.client?.urlProtocol(request, didReceive: response, cacheStoragePolicy: .notAllowed)
            request.client?.urlProtocolDidFinishLoading(request)
        }
        defer { TasksOfflineProtocol.receive = nil }
        let saved = await model.save(original: nil, draft: draft)
        XCTAssertFalse(saved)
        XCTAssertEqual(model.error, NetworkError.httpError(statusCode: 401, message: nil).localizedDescription)
    }

    func testOfflineListAndLatePreviousAccountResponse() async throws {
        let credentials = OAuthCredentialState(read: { _ in nil }, write: { _, _ in true }, remove: { _ in /* The fixture has no persistent credentials. */ })
        let model = makeModel(credentials)
        TasksOfflineProtocol.receive = { request in
            request.client?.urlProtocol(request, didFailWithError: URLError(.notConnectedToInternet))
        }
        defer { TasksOfflineProtocol.receive = nil }
        await model.refresh()
        XCTAssertFalse(model.loading)
        XCTAssertNotNil(model.loadError)
        let started = expectation(description: "Original account list is in flight")
        var pending: TasksOfflineProtocol?
        TasksOfflineProtocol.receive = { request in
            pending = request
            started.fulfill()
        }
        let refresh = Task { await model.refresh() }
        await fulfillment(of: [started], timeout: 5)
        credentials.clear()
        try credentials.commitSignIn(.init(accessToken: "other-test-account", refreshToken: "offline", expiresIn: 60),
                                     attempt: credentials.beginSignIn())
        if let request = pending {
            let json = #" [{"id":"old","status":"active","executionMode":"message","schedule":{"timezone":"UTC"},"nextTriggerAt":"2030","conversationRoutingPolicy":"dedicated_conversation","payload":{}}] "#
            request.client?.urlProtocol(request, didReceive: HTTPURLResponse(url: request.request.url!, statusCode: 200, httpVersion: nil, headerFields: nil)!, cacheStoragePolicy: .notAllowed)
            request.client?.urlProtocol(request, didLoad: Data(json.utf8))
            request.client?.urlProtocolDidFinishLoading(request)
        }
        await refresh.value
        XCTAssertTrue(model.tasks.isEmpty)
    }

    private func makeModel(_ credentials: OAuthCredentialState = .shared) -> ScheduledTasksViewModel {
        let original = KeychainHelper.getFromKeychain(key: "BEARER_TOKEN")
        if original == nil {
            KeychainHelper.storeInKeychain(key: "BEARER_TOKEN", value: "offline-task-test")
            addTeardownBlock { KeychainHelper.deleteFromKeychain(key: "BEARER_TOKEN") }
        }
        let config = URLSessionConfiguration.ephemeral
        config.protocolClasses = [TasksOfflineProtocol.self]
        let base = "https://tasks.invalid/api"
        let api = APIClient(session: URLSession(configuration: config), configuration: .init(baseURL: base, apiVersion: "v1", apiKey: ""))
        return ScheduledTasksViewModel(service: ScheduledTasksService(apiClient: api),
            conversations: ConversationService(baseURL: base, apiVersion: "v1", apiKey: "", bearerToken: ""), credentials: credentials)
    }
}

private final class TasksOfflineProtocol: URLProtocol {
    @MainActor static var receive: ((TasksOfflineProtocol) -> Void)?
    override class func canInit(with _: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
    override func startLoading() { Task { @MainActor in Self.receive?(self) } }
    override func stopLoading() { /* The fixture owns no transport to cancel. */ }
}

final class DeskMailTimeTests: XCTestCase {
    func testCheckAndDueTimesRespectTheSavedZoneAcrossMidnight() throws {
        let utc = "2030-03-10T23:15:00.000Z"
        let instant = try XCTUnwrap(InsightClock.date(utc))
        let tokyo = try XCTUnwrap(TimeZone(identifier: "Asia/Tokyo"))
        let expected = DeskItem.localTimestamp(instant, zone: tokyo) + " · Asia/Tokyo"
        XCTAssertEqual(DeskMailTime.timestamp(utc, in: "Asia/Tokyo"), expected)
        XCTAssertEqual(DeskMailTime.timestamp("2030-03-10T23:15:00Z", in: "Asia/Tokyo"), expected)
        XCTAssertNotEqual(DeskMailTime.timestamp(utc, in: "UTC"), expected)
        XCTAssertTrue(DeskMailTime.timestamp(utc, in: "invalid").hasSuffix(" · UTC"))
        XCTAssertEqual(DeskMailTime.timestamp("invalid", in: "Asia/Tokyo"), "Time unavailable")
    }

    func testFollowUpDeadlineDistinguishesRepeatedHour() {
        let first = DeskMailTime.timestamp("2026-11-01T05:30:00Z", in: "America/New_York")
        let second = DeskMailTime.timestamp("2026-11-01T06:30:00Z", in: "America/New_York")
        XCTAssertNotEqual(first, second)
        XCTAssertTrue(first.hasSuffix(" · America/New_York"))
    }

    func testBriefingUsesLocalWallTimeEvenWhenDeviceZoneDiffers() throws {
        var clock = Date.FormatStyle(date: .omitted, time: .shortened)
        clock.timeZone = try XCTUnwrap(TimeZone(identifier: "Asia/Tokyo"))
        let instant = try XCTUnwrap(InsightClock.date("2030-03-10T23:15:00Z"))
        XCTAssertEqual(DeskMailTime.clock("08:15"), instant.formatted(clock))
        XCTAssertEqual(DeskMailTime.clock("25:00"), "25:00")
    }
}
