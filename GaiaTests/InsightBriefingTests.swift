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
    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
    override func stopLoading() {}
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
