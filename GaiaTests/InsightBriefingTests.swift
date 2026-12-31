import Combine
import AVFoundation
import GaiaSDK
import XCTest
@testable import Gaia

final class InsightBriefingTests: XCTestCase {
    @MainActor
    func testPrivateBriefingNeedsPromptAndIdleConsentBeforePlayback() async throws {
        let fixture = BriefingFixture()
        fixture.start(fresh: false, workUpdates: .onRequest)
        try await Task.sleep(for: .milliseconds(100))
        XCTAssertTrue(fixture.speaker.phrases.isEmpty)
        fixture.start(fresh: true)
        try await Task.sleep(for: .milliseconds(100))
        XCTAssertTrue(fixture.speaker.phrases.isEmpty)
        fixture.start(fresh: false)
        try await fixture.wait(for: 1)
        XCTAssertEqual(fixture.speaker.phrases, [InsightVoiceBriefing.prompt])
        fixture.offer.answer(accept: true, state: fixture.state)
        XCTAssertFalse(fixture.ready)
        fixture.speaker.finish?()
        XCTAssertTrue(fixture.ready)
        fixture.sendApproval()
        fixture.poll(7)
        XCTAssertTrue(fixture.ready, "Wait at least two seconds after the reply")
        fixture.poll(1)
        XCTAssertFalse(fixture.ready)
        try await fixture.wait(for: 2)
        XCTAssertEqual(fixture.speaker.phrases.last, "Release ready for review.")
        fixture.offer.stop()
    }

    @MainActor
    func testBriefingDeclineAndRouteChangeWithholdDetails() async throws {
        let fixture = BriefingFixture()
        fixture.start(fresh: false)
        try await fixture.wait(for: 1)
        fixture.speaker.finish?()
        fixture.offer.answer(accept: false, state: fixture.state)
        for _ in 0..<100 where fixture.speaker.finish != nil { try await Task.sleep(for: .milliseconds(20)) }
        XCTAssertEqual(fixture.speaker.phrases.count, 1)
        XCTAssertNil(fixture.speaker.finish, "Declining must release the active offer")
        fixture.start(fresh: false)
        try await fixture.wait(for: 2)
        fixture.speaker.finish?()
        fixture.speaker.privateRoute = false
        fixture.offer.answer(accept: true, state: fixture.state)
        try await Task.sleep(for: .milliseconds(100))
        XCTAssertEqual(fixture.speaker.phrases.count, 2)
        XCTAssertFalse(fixture.ready)
    }

    @MainActor
    func testAcceptedBriefingSynthesizesSpeech() async throws {
        try XCTSkipUnless(ProcessInfo.processInfo.environment["GAIA_INSIGHTS_PCM"] == "1", "Requires an installed English voice")
        let fixture = BriefingFixture()
        fixture.start(fresh: false)
        try await fixture.wait(for: 1)
        fixture.speaker.finish?()
        fixture.offer.answer(accept: true, state: fixture.state)
        try await fixture.wait(for: 2)
        let synth = AVSpeechSynthesizer()
        for text in fixture.speaker.phrases {
            let ready = expectation(description: "Synthesized speech")
            let utterance = AVSpeechUtterance(string: text)
            utterance.voice = try XCTUnwrap(AVSpeechSynthesisVoice(language: "en-US"))
            let probe = BriefingAudioProbe(ready)
            synth.write(utterance) { buffer in probe.collect(buffer) }
            await fulfillment(of: [ready], timeout: 20)
            XCTAssertTrue(probe.hasSpeech)
        }
        fixture.offer.stop()
    }

    @MainActor
    func testLateApprovalFragmentRestartsQuietWindow() async throws {
        let fixture = BriefingFixture()
        fixture.start(fresh: false)
        try await fixture.wait(for: 1)
        fixture.speaker.finish?()
        fixture.sendApproval("Read my")
        fixture.poll(4)
        fixture.extendApproval()
        fixture.poll(7)
        XCTAssertTrue(fixture.ready)
        XCTAssertEqual(fixture.speaker.phrases.count, 1)
        fixture.poll(1)
        try await fixture.wait(for: 2)
        XCTAssertEqual(fixture.speaker.phrases.last, "Release ready for review.")
        fixture.offer.stop()
    }

    @MainActor
    func testPollingImmediatelyAfterApprovalDoesNotShortenQuietTime() async throws {
        let fixture = BriefingFixture()
        fixture.start(fresh: false)
        try await fixture.wait(for: 1)
        fixture.speaker.finish?()
        fixture.sendApproval("Read my")
        fixture.poll(3)
        fixture.extendApproval()
        fixture.poll(1, step: .zero)
        fixture.poll(7)
        XCTAssertTrue(fixture.ready, "Eight samples can arrive in only 1.75 seconds")
        fixture.poll(1, step: .milliseconds(249))
        XCTAssertTrue(fixture.ready)
        fixture.poll(1, step: .milliseconds(1))
        try await fixture.wait(for: 2)
        XCTAssertFalse(fixture.ready)
        fixture.offer.stop()
    }

    @MainActor
    func testExpiredInterruptedOrReplayedFragmentsCannotTriggerSpeech() async throws {
        for rejection in ["expired", "mic", "replay", "other", "withdrawn"] {
            let fixture = BriefingFixture()
            fixture.start(fresh: false)
            try await fixture.wait(for: 1)
            fixture.speaker.finish?()
            fixture.sendApproval("Read my")
            switch rejection {
            case "expired": fixture.poll(8)
            case "mic":
                fixture.state.inputLevel = 0.3
                fixture.poll(1)
                fixture.state.inputLevel = 0
            case "replay": fixture.extendApproval(revision: 1)
            case "other": fixture.extendApproval(id: "another")
            default:
                fixture.extendApproval()
                fixture.extendApproval(revision: 3, text: "Read my briefing. Wait!")
            }
            XCTAssertFalse(fixture.ready, rejection)
            fixture.extendApproval()
            fixture.poll(8)
            XCTAssertEqual(fixture.speaker.phrases.count, 1, rejection)
        }
    }

    func testBriefingNeedsExplicitCallerTurnAfterPromptInCurrentSession() {
        let state = LiveVoiceState(sessionId: "call", epoch: 2)
        func caption(_ text: String, _ speaker: String, _ index: Int, epoch: Int = 2,
                     revision: Int = 1, partial: Bool = true) -> VoiceCaption {
            VoiceCaption(id: "turn-\(index)", messageId: "message-\(index)", sessionId: "call",
                         epoch: epoch, speaker: speaker, index: index, revision: revision,
                         text: text, startMs: 120, endMs: 200, partial: partial)
        }
        let reply = caption("All right.", "assistant", 6)
        for words in ["Yes, go ahead but not here", "Tell me something else", "Do not read my briefing."] {
            var turn = InsightBriefingTurn(after: 4)
            turn.observe(caption(words, "user", 5), in: state)
            turn.observe(reply, in: state)
            XCTAssertTrue(turn.cancelled)
            XCTAssertNil(turn.decision)
        }
        var incomplete = InsightBriefingTurn(after: 4)
        incomplete.observe(caption("Yes", "user", 5), in: state)
        incomplete.observe(reply, in: state)
        XCTAssertNil(incomplete.decision)
        for old in [caption("Read my briefing", "user", 4), caption("Read my briefing", "user", 5, epoch: 1),
                    caption("Read my briefing", "assistant", 5)] {
            var turn = InsightBriefingTurn(after: 4)
            turn.observe(old, in: state)
            XCTAssertTrue(turn.cancelled)
            XCTAssertNil(turn.decision)
        }
        var yes = InsightBriefingTurn(after: 4)
        yes.observe(caption("Yes", "user", 5), in: state)
        yes.observe(caption("Yes, go ahead.", "user", 5, revision: 2), in: state)
        XCTAssertNil(yes.decision)
        yes.observe(reply, in: state)
        XCTAssertEqual(yes.decision, .accept)
        yes.observe(caption("Yes, go ahead. Wait!", "user", 5, revision: 3), in: state)
        XCTAssertTrue(yes.cancelled)
        XCTAssertNil(yes.decision)
        var no = InsightBriefingTurn(after: 4)
        no.observe(caption("No thanks.", "user", 5), in: state)
        no.observe(reply, in: state)
        XCTAssertEqual(no.decision, .decline)
    }
}

private final class BriefingAudioProbe: @unchecked Sendable {
    private let lock = NSLock()
    private let complete: XCTestExpectation
    private var audible = false
    private var ended = false
    init(_ complete: XCTestExpectation) { self.complete = complete }
    var hasSpeech: Bool { lock.withLock { audible } }

    func collect(_ buffer: AVAudioBuffer) {
        guard let pcm = buffer as? AVAudioPCMBuffer else { return }
        guard pcm.frameLength > 0 else {
            // Some voices deliver more than one terminal buffer per utterance.
            let first = lock.withLock {
                guard !ended else { return false }
                ended = true
                return true
            }
            if first { complete.fulfill() }
            return
        }
        if let data = pcm.floatChannelData?[0] {
            let samples = UnsafeBufferPointer(start: data, count: Int(pcm.frameLength))
            if samples.contains(where: { abs($0) > 0.001 }) { lock.withLock { audible = true } }
        }
    }
}

@MainActor
private final class BriefingFixture {
    final class Speaker: InsightSpeechOutput {
        var privateRoute = true
        var phrases = [String]()
        var finish: (@MainActor () -> Void)?
        func speak(_ text: String, finished: @escaping @MainActor () -> Void) {
            phrases.append(text)
            finish = finished
        }
        func stop() { finish = nil }
    }

    let speaker = Speaker()
    private var now = ContinuousClock.Instant.now
    lazy var offer = InsightVoiceOffer(output: speaker, now: { [weak self] in self?.now ?? .now })
    var state = LiveVoiceState(connection: .active, sessionId: "live", conversationId: "existing", epoch: 3)
    var ready = false
    private let conversations = VoiceConversationFixture()
    private lazy var source: InsightVoiceOffer.Source = {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.protocolClasses = [BriefingTransport.self]
        let client = GaiaClient(endpoint: URL(string: "https://gaia.example/api/v1")!,
                                session: URLSession(configuration: configuration)) { _ in "test" }
        return .init(insights: client.insights, conversationService: conversations)
    }()

    func start(fresh: Bool, workUpdates: WorkUpdates? = nil) {
        conversations.existing = Chat(id: "existing", title: "Call", model: "voice", fresh: fresh, workUpdates: workUpdates)
        offer.prepare(for: conversations.existing)
        poll(8)
    }

    func poll(_ times: Int, step: Duration = .milliseconds(250)) {
        for _ in 0..<times {
            now = now.advanced(by: step)
            offer.tick(state, source: source) { [weak self] offered, count in
                if offered { XCTAssertEqual(count, 2) }
                self?.ready = offered
            }
        }
    }

    func wait(for count: Int) async throws {
        for _ in 0..<100 where speaker.phrases.count < count { try await Task.sleep(for: .milliseconds(20)) }
        XCTAssertEqual(speaker.phrases.count, count)
    }

    func extendApproval(id: String = "1", revision: Int = 2, text: String = "Read my briefing.") {
        let caption = VoiceCaption(id: id, messageId: "m", sessionId: "live", epoch: 3, speaker: "user",
                                   index: 1, revision: revision, text: text, startMs: 100, endMs: 200, partial: true)
        offer.caption(caption, in: state)
    }

    func sendApproval(_ words: String = "Yeah, go ahead.") {
        state.inputLevel = 0.3
        poll(1)
        state.inputLevel = 0
        for (index, speaker, text) in [(1, "user", words), (2, "assistant", "Okay.")] {
            let caption = VoiceCaption(id: "\(index)", messageId: "m", sessionId: "live", epoch: 3, speaker: speaker,
                                       index: index, revision: 1, text: text, startMs: 100, endMs: 200, partial: true)
            offer.caption(caption, in: state)
        }
    }
}

private final class BriefingTransport: URLProtocol, @unchecked Sendable {
    override class func canInit(with _: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
    override func stopLoading() { /* The fixture owns no transport to cancel. */ }
    override func startLoading() {
        guard let url = request.url else { return XCTFail("Missing URL") }
        let output: String
        switch url.lastPathComponent {
        case "preferences":
            output = #"""
            {"revision":3,"enabled":true,"paused":false,"level":"balanced","categories":["dependency"],"sources":["memory"],
            "timeZone":"UTC","quietStart":"22:00","quietEnd":"08:00","dailyLimit":3,"voice":true,
            "personalize":false,"model":false,"investigate":false,"toast":false,"push":false}
            """#
        case "status":
            output = #"{"available":true,"running":true,"voiceEnabled":true,"shadow":false,"actionsEnabled":false,"modelEnabled":false,"serverTime":"2026-12-14T12:00:00Z"}"#
        case "voice":
            var data = request.httpBody ?? Data()
            if let stream = request.httpBodyStream {
                stream.open()
                defer { stream.close() }
                var bytes = [UInt8](repeating: 0, count: 512)
                let length = stream.read(&bytes, maxLength: bytes.count)
                if length > 0 { data = Data(bytes.prefix(length)) }
            }
            let payload = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any]
            XCTAssertEqual(payload?["sessionId"] as? String, "live")
            if payload?["briefing"] as? Bool == true {
                output = #"{"announcement":"\#(InsightVoiceBriefing.prompt)","offerId":"4ea5033a-34ca-4115-a3e4-1387da147d37","count":2}"#
            } else if payload?["answer"] as? String == "accept" {
                output = #"{"announcement":null,"briefing":"Release ready for review."}"#
            } else {
                XCTAssertEqual(payload?["answer"] as? String, "decline")
                output = #"{"announcement":null}"#
            }
        default: return XCTFail("Unexpected connection")
        }
        client?.urlProtocol(self, didReceive: HTTPURLResponse(url: url, statusCode: 200, httpVersion: nil, headerFields: nil)!,
                            cacheStoragePolicy: .notAllowed)
        client?.urlProtocol(self, didLoad: Data(output.utf8))
        client?.urlProtocolDidFinishLoading(self)
    }
}

final class InsightsLoadingTests: XCTestCase {
    @MainActor
    private func api(host: String = "gaia.example") -> InsightsClient {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.protocolClasses = [InboxTransport.self]
        let client = GaiaClient(endpoint: URL(string: "https://\(host)/api/v1")!,
                                session: URLSession(configuration: configuration)) { _ in "test" }
        return client.insights
    }

    @MainActor
    func testTabChangeClearsResultsButKeepsAuthorizedDestinations() async {
        let model = InsightsViewModel(api: api(), scope: .personal)
        await model.load()
        await model.loadScopes()
        XCTAssertNil(model.error)
        XCTAssertEqual(model.items.map(\.id), ["first"])
        XCTAssertEqual(model.next, "page2")
        XCTAssertEqual(model.projects.map(\.name), ["Orchid"])
        XCTAssertEqual(model.assistants.map(\.name), ["Research"])

        model.query.tab = .history
        XCTAssertTrue(model.items.isEmpty)
        XCTAssertNil(model.next)
        XCTAssertFalse(model.canReviewHistory)
        XCTAssertFalse(model.canRefresh)
        XCTAssertEqual(model.preferences?.revision, 1)
        XCTAssertEqual(model.projects.map(\.id), ["p"])
        await model.load()
        XCTAssertEqual(model.items.map(\.id), ["history"])
        XCTAssertTrue(model.canReviewHistory)
    }

    @MainActor
    func testScopeChangeAndInvalidationNeverReusePrivateRows() async {
        let model = InsightsViewModel(api: api(), scope: .personal)
        await model.load()
        await model.loadScopes()
        await model.load(more: true)
        XCTAssertEqual(model.items.map(\.id), ["first", "second"])
        XCTAssertNil(model.next)

        model.query.scope = .init(projectId: "p")
        XCTAssertTrue(model.items.isEmpty)
        XCTAssertEqual(model.destinationName, "Orchid · GAIA")
        await model.load()
        XCTAssertEqual(model.items.map(\.id), ["project"])
        model.query.scope = .init(projectId: "ungranted")
        await model.load()
        XCTAssertFalse(model.mayOpenDetail)
        XCTAssertTrue(model.items.isEmpty)
        model.invalidate()
        XCTAssertTrue(model.projects.isEmpty)
        XCTAssertTrue(model.assistants.isEmpty)
        XCTAssertNil(model.preferences)
        XCTAssertNil(model.status)
    }

    @MainActor
    func testDetailVerifiesReminderZoneAndWithdrawsOnRevokedAccess() async {
        let model = InsightDetailModel(api: api(), id: "reminder", scope: .personal)
        await model.load()
        XCTAssertEqual(model.item?.id, "reminder")
        XCTAssertEqual(model.reminderZone, TimeZone(identifier: "UTC"))
        XCTAssertFalse(model.busy)

        let revoked = InsightDetailModel(api: api(host: "revoked.example"), id: "reminder", scope: .personal)
        await revoked.load()
        XCTAssertNil(revoked.item)
        XCTAssertNil(revoked.reminderZone)
        XCTAssertNotNil(revoked.error)
    }

    @MainActor
    func testPlanningWithdrawsMeetingWhenAccessIsLostOrItemIsNotPersonal() async {
        let meeting = InsightDetailModel(api: api(), id: "meeting", scope: .personal)
        await meeting.load()
        XCTAssertEqual(meeting.plannableAppointment?.revision, 3)
        meeting.invalidate()
        XCTAssertNil(meeting.plannableAppointment)

        let project = InsightDetailModel(api: api(host: "project.example"), id: "meeting", scope: .init(projectId: "p"))
        await project.load()
        XCTAssertEqual(project.item?.id, "meeting")
        XCTAssertNil(project.plannableAppointment)
    }

    @MainActor
    func testDelegationRequiresCurrentRemainingMilestones() async throws {
        let model = InsightContinuityModel(api: api(host: "goals.example"), scope: .personal)
        await model.load()
        let goal = try XCTUnwrap(model.page?.goals.first)
        XCTAssertTrue(model.allowsDelegation(of: goal))
        let changed = try JSONDecoder().decode(InsightGoal.self, from: Data(#"""
        {"id":"goal","title":"Launch","state":"active","matches":[],
         "steps":[{"label":"Release","done":true,"detail":""}]}
        """#.utf8))
        XCTAssertFalse(model.allowsDelegation(of: changed))
        model.clear()
        XCTAssertFalse(model.allowsDelegation(of: goal))
    }

    @MainActor
    func testFailedQuietComparisonRemainsRetryableAndEditingClearsNotice() async {
        let model = InsightReviewModel(api: api(), scope: .personal, kind: .quiet)
        await model.load()
        model.draft?.dailyLimit = 1
        XCTAssertTrue(model.canCompare)
        await model.compare() // The fixture omits the requested preview.
        XCTAssertNotNil(model.notice)
        XCTAssertTrue(model.canCompare)
        model.draft = model.saved
        XCTAssertNil(model.notice)
        XCTAssertFalse(model.canCompare)
    }

    @MainActor
    func testPreferencesAreEditableBeforeDiagnosticsAppear() async {
        let model = InsightPreferencesModel(api: api())
        var formWasReady = false
        let observer = model.$diagnostics.sink { report in
            if report != nil { formWasReady = !model.busy && model.draft != nil && !model.sources.isEmpty }
        }
        defer { observer.cancel() }
        await model.load()
        XCTAssertTrue(formWasReady)
        XCTAssertFalse(model.loadingDiagnostics)
        XCTAssertEqual(model.sources.map(\.id), ["project:p", "project:ungranted", "assistant:a"])
        XCTAssertEqual(model.diagnostics?.pending, 1)
        XCTAssertNil(model.error)
    }

    @MainActor
    func testMissingCatalogKeepsGrantsAndRetryPreservesUnsavedChanges() async {
        let model = InsightPreferencesModel(api: api(host: "missing-catalog.example"))
        await model.load()
        XCTAssertTrue(model.sourcesUnavailable)
        XCTAssertNil(model.error)
        XCTAssertEqual(model.original?.sources, ["memory", "project:p", "assistant:a"])
        model.draft?.dailyLimit = 2
        await model.retrySources()
        XCTAssertTrue(model.sourcesUnavailable)
        XCTAssertFalse(model.loadingSources)
        XCTAssertEqual(model.draft?.dailyLimit, 2)
        XCTAssertEqual(model.draft?.sources, model.original?.sources)
        model.clear()
        XCTAssertFalse(model.sourcesUnavailable)
    }

    @MainActor
    func testGoalsAreUsableBeforeLabelsArriveAndHideExpiredOrOutOfScopeLabels() async {
        let model = InsightContinuityModel(api: api(), scope: .personal)
        var pageWasReady = false
        let observer = model.$titles.sink { labels in
            if !labels.isEmpty { pageWasReady = !model.busy && model.page?.revision == 2 }
        }
        defer { observer.cancel() }
        await model.load()
        XCTAssertTrue(pageWasReady)
        XCTAssertEqual(model.titles, ["first": "Check deadline"])
    }
}

private final class InboxTransport: URLProtocol, @unchecked Sendable {
    override class func canInit(with _: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
    override func stopLoading() { /* The fixture owns no transport to cancel. */ }
    override func startLoading() {
        guard let url = request.url else { return XCTFail("Missing URL") }
        let output: String
        switch url.lastPathComponent {
        case "status":
            output = #"""
            {"available":true,"running":true,"shadow":false,"actionsEnabled":true,"timedReminders":true,"continuityEnabled":true,
            "modelEnabled":false,"reviewEnabled":true,"serverTime":"2026-12-14T00:00:00Z"}
            """#
        case "preferences":
            output = #"""
            {"revision":1,"enabled":true,"paused":false,"level":"balanced","categories":["commitment"],
            "sources":["memory","project:p","assistant:a"],"timeZone":"UTC","quietStart":"22:00","quietEnd":"08:00",
            "dailyLimit":3,"voice":false,"personalize":false,"model":false,"investigate":false,"toast":false,"push":false}
            """#
        case "quiet":
            output = #"{"eligible":0,"asOf":"2026-12-14T00:00:00Z","reasons":[]}"#
        case "meeting":
            output = card("meeting", project: url.host == "project.example", kind: "meeting")
        case "continuity" where url.host == "goals.example":
            output = #"""
            {"revision":2,"rememberFeedback":false,"smartCatchUp":false,"backgroundInvestigations":false,
            "reviewBehavior":false,"signals":[],"reflections":[],"groups":[],
            "goals":[{"id":"goal","title":"Launch","state":"active","matches":[],
                      "steps":[{"label":"Release","done":false,"detail":""}]}]}
            """#
        case "continuity":
            output = #"""
            {"revision":2,"rememberFeedback":false,"smartCatchUp":true,"backgroundInvestigations":false,
            "reviewBehavior":false,"goals":[],"signals":[],"reflections":[],
            "groups":[{"title":"Today","summary":"Updates","urgent":false,"itemIds":["first","project","expired"]}]}
            """#
        case "reminder":
            output = card("reminder")
        case "diagnostics":
            output = #"{"pending":1,"staleLease":false,"modelRequests":0,"interruptions":0,"sources":[]}"#
        case "sources" where url.host == "missing-catalog.example":
            client?.urlProtocol(self, didFailWithError: URLError(.notConnectedToInternet))
            return
        case "sources":
            output = #"""
            {"sources":[{"id":"project:p","kind":"project","label":"Orchid","description":""},
            {"id":"project:p","kind":"project","label":"Duplicate","description":""},
            {"id":"project:ungranted","kind":"project","label":"Not shared","description":""},
            {"id":"assistant:a","kind":"assistant","label":"Research","description":""}]}
            """#
        case "insights":
            let query = url.query ?? ""
            XCTAssertFalse(query.contains("ungranted"))
            let id = if query.contains("history=true") {
                "history"
            } else if query.contains("after=page2") { "second" } else { "first" }
            var cards = [card(id), card("project", project: true)]
            if !query.contains("history=true") { cards.append(card("expired")) }
            output = #"{"items":[\#(cards.joined(separator: ","))],"nextCursor":"page2"}"#
        default:
            XCTFail("Unexpected request")
            client?.urlProtocol(self, didFailWithError: URLError(.badURL))
            return
        }
        let status = url.host == "revoked.example" && url.lastPathComponent == "preferences" ? 403 : 200
        client?.urlProtocol(self, didReceive: HTTPURLResponse(url: url, statusCode: status, httpVersion: nil, headerFields: nil)!,
                            cacheStoragePolicy: .notAllowed)
        client?.urlProtocol(self, didLoad: Data(output.utf8))
        client?.urlProtocolDidFinishLoading(self)
    }

    private func card(_ id: String, project: Bool = false, kind: String = "commitment") -> String {
        let scope = project ? #""projectId":"p","# : ""
        let expiry = id == "expired" ? "2026-12-13T00:00:00Z" : "2026-12-15T00:00:00Z"
        return #"""
        {\#(scope)"id":"\#(id)","revision":3,"title":"Check deadline","summary":"Tomorrow","why":"Deadline approaching",
        "kind":"\#(kind)","classification":"verified","state":"active","urgent":false,"read":false,
        "createdAt":"2026-12-14T00:00:00Z","verifiedAt":"2026-12-14T00:00:00Z",
        "expiresAt":"\#(expiry)","actions":["create_reminder"],"evidence":[]}
        """#
    }
}
