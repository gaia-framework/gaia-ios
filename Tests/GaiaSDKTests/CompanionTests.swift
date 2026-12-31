import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif
import XCTest
@testable import GaiaSDK

private final class CompanionFixture: URLProtocol {
    override class func canInit(with _: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
    override func startLoading() {
        guard let url = request.url else { return XCTFail("Expected a URL") }
        XCTAssertEqual(request.httpMethod, "POST")
        XCTAssertEqual(request.value(forHTTPHeaderField: "Authorization"), "Bearer companion-test")
        XCTAssertTrue(["/api/v1/runs/run-1/companion/decisions", "/api/v1/voice/sessions/live-1/companion-direction",
                       "/api/v1/runs/bad/companion/decisions"].contains(url.path))
        let step = #"{"phase":"lead","face":"Focused","gesture":"listen","mood":"steady","style":"balanced","delivery":"natural"}"#
        let sequence = url.path.contains("/bad/") ? "\(step),\(step)" : step
        let json = #"{"face":"Happy","gesture":"quietCelebration","mood":"content","style":"calm","delivery":"light","sequence":[\#(sequence)]}"#
        let response = HTTPURLResponse(url: url, statusCode: 200, httpVersion: nil, headerFields: nil)!
        client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
        client?.urlProtocol(self, didLoad: Data(json.utf8))
        client?.urlProtocolDidFinishLoading(self)
    }
    override func stopLoading() { /* The fixture owns no transport to cancel. */ }
}

final class CompanionTests: XCTestCase {
    private func client() -> GaiaClient {
        let config = URLSessionConfiguration.ephemeral
        config.protocolClasses = [CompanionFixture.self]
        return GaiaClient(endpoint: URL(string: "https://example.test/api/v1")!,
                          session: URLSession(configuration: config), bearerToken: { _ in "companion-test" })
    }

    func testBoundedCaptionsAndHistory() throws {
        let text = String(repeating: "a", count: 479) + "🙂"
        let caption = CompanionLine(speaker: .user, text: text)
        XCTAssertEqual(caption.text.utf16.count, 479)
        let cue = CompanionDirection(gesture: .friendlyBob, face: .intrigued, mood: .engaged, style: .calm, delivery: .light)
        let payload = try CompanionPayload(event: .voice(session: "s", captions: Array(repeating: caption, count: 7),
                                                          personalize: false), style: .calm,
                                           history: Array(repeating: cue, count: 9))
        XCTAssertEqual(payload.lines?.count, 4)
        XCTAssertEqual(payload.recent?.count, 4)
        XCTAssertEqual(payload.personalize, false)
        XCTAssertThrowsError(try CompanionPayload(event: .voice(session: "s", captions: [.init(speaker: .assistant, text: "x")],
                                                                 personalize: true), style: .calm, history: []))
    }

    func testEventsNeverIncludeExtraContent() throws {
        let activities: [CompanionEvent] = [.voiceActivity(session: "s", activity: .approval),
                                            .runActivity(run: "r", activity: .tool)]
        for event in activities {
            let payload = try CompanionPayload(event: event, style: .balanced, history: [])
            XCTAssertTrue(payload.lines?.isEmpty ?? true)
            XCTAssertNil(payload.personalize)
            XCTAssertNil(payload.dialogue)
        }
        let payload = try CompanionPayload(event: .message(run: "r", personalize: true), style: .balanced, history: [])
        XCTAssertNil(payload.lines)
        XCTAssertNil(payload.activity)
        XCTAssertEqual(payload.dialogue, true)
        XCTAssertEqual(payload.personalize, true)
    }

    func testURLsAuthenticationAndTypedReaction() async throws {
        let api = client()
        let run = try await api.decideCompanion(.message(run: "run-1", personalize: false), style: .balanced)
        let voice = try await api.decideCompanion(.voiceActivity(session: "live-1", activity: .completed), style: .balanced)
        XCTAssertEqual(run, voice)
        XCTAssertEqual(voice.gesture, .quietCelebration)
        XCTAssertEqual(voice.sequence?.first?.phase, .lead)
        let payload = try CompanionPayload(event: .message(run: "run-1", personalize: false), style: .calm, history: [run])
        XCTAssertNil(payload.previous?.sequence)
        for id in ["bad", "../bad", ""] {
            do {
                _ = try await api.decideCompanion(.message(run: id, personalize: false), style: .balanced)
                XCTFail("Invalid sequence or path accepted")
            } catch { /* This test expects the operation to fail. */ }
        }
    }

    func testRendererVocabulary() {
        XCTAssertEqual(CompanionDirection.Gesture.allCases.count, 70)
        XCTAssertEqual(CompanionDirection.Face.allCases.count, 51)
        XCTAssertEqual(CompanionDirection.Mood.allCases.count, 31)
        XCTAssertThrowsError(try JSONDecoder().decode(CompanionDirection.Gesture.self, from: Data(#""unknown""#.utf8)))
    }
}
