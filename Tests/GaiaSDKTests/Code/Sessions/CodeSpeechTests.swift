import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif
import XCTest
@testable import GaiaSDK

final class CodeSpeechTests: XCTestCase {
    private func paired() throws -> CodeWorkspaceClient {
        let config = URLSessionConfiguration.ephemeral
        config.protocolClasses = [SpeechTransport.self]
        return try CodeWorkspaceClient(endpoint: CodeTestServer.endpoint("speech"),
                                       codeToken: "voice-test-only", expiresAt: nil, session: URLSession(configuration: config))
    }

    func testRevokedCaptureBlocksExchangeBeforeItReachesTransport() async throws {
        let client = try paired()
        await assertCodeFailure(.cancelled, "A muted frame must never reach transport") {
            _ = try await client.exchangeVoice(id: "stale", sequence: 1, pcm: Data(count: 4800)) {
                throw CancellationError()
            }
        }
    }

    func testLiveExchangeRespectsCaptureDeadlineAndRejectsExpiredAudio() async throws {
        let client = try paired()
        let pcm = Data(count: 4800)
        let reply = try await client.exchangeVoice(id: "call", sequence: 3, pcm: pcm,
                                                    deadline: .now + .milliseconds(1500)) { try Task.checkCancellation() }
        XCTAssertTrue(reply.ready)
        do {
            _ = try await client.exchangeVoice(id: "expired", sequence: 4, pcm: pcm, deadline: .now - .seconds(1)) { try Task.checkCancellation() }
            XCTFail("Expired samples must never reach transport")
        } catch let error as URLError {
            XCTAssertEqual(error.code, .timedOut)
        }
    }

    func testOnlyPairedAPIAndSelectedVoiceEndpointsAreUsed() async throws {
        let client = try paired()
        let catalog = try await client.speechCatalog()
        let speech = try XCTUnwrap(catalog.tts.first?.choice())
        let voice = try XCTUnwrap(catalog.calls.first?.choice())
        XCTAssertEqual(catalog.calls.first?.textInput, true)
        let answer = try await client.readAnswer(sessionID: "calendar", turn: 0, choice: speech, part: 1)
        XCTAssertEqual(answer.parts, 2)
        XCTAssertEqual(answer.audio, Data([0, 1, 2]))
        let call = try await client.startCall(destination: .existing("calendar"), choice: voice)
        let packet = try await client.exchangeVoice(id: call, sequence: 0)
        XCTAssertTrue(packet.ready)
        let sound = try await client.exchangeVoice(id: call, sequence: 1, pcm: Data(count: 4800))
        guard case .audio(let pcm) = sound.events.first else { return XCTFail("Expected audio") }
        XCTAssertEqual(pcm, Data(count: 4))
        let reply = try await client.exchangeVoice(id: call, sequence: 2, text: "Explain.")
        guard case .transcript(let text) = reply.events.last else { return XCTFail("Expected transcript") }
        XCTAssertTrue(text.clip == true)
        try await client.stopCall(id: call)
        let history = try await client.callHistory(sessionID: "calendar & team")
        XCTAssertEqual(history.first?.id, text.id)
        let clip = try await client.replayVoice(sessionID: "calendar", messageID: text.id)
        XCTAssertEqual(clip.mimeType, "audio/wav")
        XCTAssertEqual(clip.audio, Data([1, 2, 3]))
    }

    func testPageBoundariesRemainExclusiveForActivityAndVoice() async throws {
        let client = try paired()
        let previous = try await client.sessions.history(id: "calendar", before: 99_960)
        XCTAssertEqual(previous.historyStart, 99_920)
        XCTAssertEqual(previous.historyTotal, 100_000)
        let first = try await client.sessions.history(id: "calendar", start: 0)
        XCTAssertEqual(first.history.first?.prompt, "Task 0")
        let voice = try await client.callHistoryPage(sessionID: "paged")
        XCTAssertEqual(voice.before, "saved")
        let earlier = try await client.callHistoryPage(sessionID: "paged", before: voice.before)
        XCTAssertEqual(earlier.messages.first?.id, "first")
        let newer = try await client.callHistoryPage(sessionID: "paged", after: earlier.after)
        XCTAssertEqual(newer.messages.first?.id, "saved")
        let export = try await client.callHistory(sessionID: "paged")
        XCTAssertEqual(export.map(\.id), ["first", "saved"])
    }

    func testInvalidBoundariesAreRejected() async throws {
        let client = try paired()
        await assertCodeFailure(.invalidResponse, "Conflicting directions") {
            _ = try await client.sessions.history(id: "calendar", before: 20, start: 30)
        }
        await assertCodeFailure(.invalidResponse, "Unexpected offset") {
            _ = try await client.sessions.history(id: "calendar", before: 50)
        }
        await assertCodeFailure(.invalidResponse, "Conflicting voice cursors") {
            _ = try await client.callHistoryPage(sessionID: "paged", before: "a", after: "b")
        }
    }

    func testLegacyArchiveWithoutCursorsBrowsesBothWaysAndExportsAllRows() async throws {
        let client = try paired()
        let latest = try await client.callHistoryPage(sessionID: "legacy")
        XCTAssertEqual(latest.messages.map(\.id), (81...160).map(String.init))
        XCTAssertNil(latest.after)
        let earlier = try await client.callHistoryPage(sessionID: "legacy", before: latest.before)
        XCTAssertEqual(earlier.messages.map(\.id), (1...80).map(String.init))
        let first = try await client.callHistoryPage(sessionID: "legacy", before: earlier.before)
        XCTAssertEqual(first.messages.map(\.id), ["0"])
        XCTAssertNil(first.before)
        let next = try await client.callHistoryPage(sessionID: "legacy", after: earlier.after)
        XCTAssertEqual(next.messages.map(\.id), latest.messages.map(\.id))
        let export = try await client.callHistory(sessionID: "legacy")
        XCTAssertEqual(export.map(\.id), (0...160).map(String.init))
    }

    func testVoiceArchiveRejectsOversizedInitialPageAndInclusiveCursors() async throws {
        let client = try paired()
        await assertCodeFailure(.invalidResponse, "The first page must respect the requested memory bound") {
            _ = try await client.callHistoryPage(sessionID: "oversized")
        }
        for earlier in [true, false] {
            await assertCodeFailure(.invalidResponse, "The boundary message is already on the neighboring page") {
                _ = try await client.callHistoryPage(sessionID: "overlap", before: earlier ? "saved" : nil,
                                                     after: earlier ? nil : "saved")
            }
        }
    }

    func testVoiceTaskDelegatesOnlySelectedOptionsAndReceivesSession() async throws {
        let client = try paired()
        let catalog = try await client.speechCatalog()
        let voice = try XCTUnwrap(catalog.calls.first?.choice())
        let options = CodeSpeech.NewTask(
            targetId: "book", model: "code", reasoningEffort: "high", permissions: .init(debug: true), projectId: "team",
            workspace: .init(expectedBase: "confirmed")
        )
        let call = try await client.startCall(destination: .newTask(options), choice: voice)
        let packet = try await client.exchangeVoice(id: call, sequence: 0)
        XCTAssertEqual(packet.sessionId, "calendar")
        try await client.stopCall(id: call)
        XCTAssertNil(CodeSpeech.NewTask(targetId: "book", model: "code", permissions: .init()).permissions)
    }

    func testInvalidPacketsFailLocally() async throws {
        let client = try paired()
        for data in [Data(), Data(count: 4801), Data(count: 24_002)] {
            await assertCodeFailure(.invalidResponse, "Invalid audio reached the server") {
                _ = try await client.exchangeVoice(id: "call", sequence: 7, pcm: data)
            }
        }
        for text in [" ", String(repeating: "😀", count: 2001)] {
            await assertCodeFailure(.invalidResponse, "Invalid text reached the server") {
                _ = try await client.exchangeVoice(id: "call", sequence: 7, text: text)
            }
        }
        let event = Data(#"{"type":"audio","pcm":"AQID"}"#.utf8)
        XCTAssertThrowsError(try JSONDecoder().decode(CodeSpeech.Event.self, from: event))
    }
}

private final class SpeechTransport: URLProtocol {
    override class func canInit(with _: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
    override func stopLoading() { /* The fixture replies synchronously. */ }

    override func startLoading() {
        do {
            let url = try XCTUnwrap(request.url)
            XCTAssertEqual(url.host, "speech.invalid")
            XCTAssertEqual(request.value(forHTTPHeaderField: "Authorization"), "Bearer voice-test-only")
            XCTAssertFalse(url.absoluteString.contains("voice-test-only"))
            let result: [String: Any]
            let key = url.path
            if request.httpMethod == "GET" {
                switch key {
                case CodeTestServer.route("speech"):
                    let model: [String: Any] = [
                        "provider": "QA", "model": "voice", "label": "Voice", "textInput": true,
                        "defaultVoice": "sample", "voices": [["id": "sample", "label": "Sample"]]
                    ]
                    result = ["tts": [model], "calls": [model]]
                case CodeTestServer.route("sessions/calendar/history"):
                    let query = URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems
                    let start = query?.first?.name == "before" ? 99_920 : 0
                    let page = (start..<(start + 40)).map { ["prompt": "Task \($0)"] }
                    result = ["historyStart": start, "historyTotal": 100_000, "history": page]
                case CodeTestServer.route("voice/history"):
                    let query = URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems ?? []
                    XCTAssertTrue(query.contains(URLQueryItem(name: "limit", value: "80")))
                    let legacy = query.contains(URLQueryItem(name: "sessionId", value: "legacy"))
                    if legacy || query.contains(URLQueryItem(name: "sessionId", value: "oversized")) {
                        let messages = (0...160).map { index in
                            var message = transcript
                            message["id"] = String(index)
                            return message
                        }
                        result = legacy ? ["messages": messages] : ["messages": messages, "before": "0"]
                    } else if query.contains(URLQueryItem(name: "sessionId", value: "overlap")) {
                        let direction = query.contains { $0.name == "before" } ? "after" : "before"
                        result = ["messages": [transcript], direction: "saved"]
                    } else if query.contains(URLQueryItem(name: "sessionId", value: "paged")) {
                        if query.contains(URLQueryItem(name: "before", value: "saved")) {
                            var message = transcript
                            message["id"] = "first"
                            result = ["messages": [message], "after": "first"]
                        } else {
                            result = ["messages": [transcript], "before": "saved"]
                        }
                    } else {
                        XCTAssertTrue(query.contains(URLQueryItem(name: "sessionId", value: "calendar & team")))
                        result = ["messages": [transcript]]
                    }
                default: throw URLError(.unsupportedURL)
                }
            } else {
                XCTAssertEqual(request.httpMethod, "POST")
                let body: [String: Any]
                if let bytes = request.httpBody {
                    body = try XCTUnwrap(JSONSerialization.jsonObject(with: bytes) as? [String: Any])
                } else {
                    let reader = try XCTUnwrap(request.httpBodyStream)
                    reader.open()
                    defer { reader.close() }
                    body = try XCTUnwrap(JSONSerialization.jsonObject(with: reader, options: []) as? [String: Any])
                }
                XCTAssertNil(url.query)
                switch key {
                case CodeTestServer.route("speech/read"):
                    XCTAssertEqual(body["sessionId"] as? String, "calendar")
                    XCTAssertEqual(body["voice"] as? String, "sample")
                    XCTAssertEqual(body["turn"] as? Int, 0)
                    XCTAssertEqual(body["part"] as? Int, 1)
                    XCTAssertNil(body["text"])
                    result = ["audio": "AAEC", "parts": 2, "mimeType": "audio/mpeg"]
                case CodeTestServer.route("voice/start"):
                    XCTAssertEqual(body["delegate"] as? Bool, true)
                    if let options = body["newTask"] as? [String: Any] {
                        XCTAssertEqual(Set(body.keys), ["model", "provider", "voice", "newTask", "delegate"])
                        XCTAssertEqual(options["targetId"] as? String, "book")
                        XCTAssertEqual(options["model"] as? String, "code")
                        XCTAssertEqual(options["projectId"] as? String, "team")
                        XCTAssertEqual(options["expectedBase"] as? String, "confirmed")
                        XCTAssertEqual(options["reasoningEffort"] as? String, "high")
                        XCTAssertEqual(options["permissions"] as? [String: Bool], ["debug": true, "autoApprove": false])
                    } else {
                        XCTAssertEqual(Set(body.keys), ["model", "provider", "voice", "sessionId", "delegate"])
                        XCTAssertEqual(body["sessionId"] as? String, "calendar")
                    }
                    result = ["id": "call"]
                case CodeTestServer.route("voice/exchange"):
                    if body["sequence"] as? Int == 3 {
                        XCTAssertGreaterThan(request.timeoutInterval, 0)
                        XCTAssertLessThanOrEqual(request.timeoutInterval, 1.5)
                    } else {
                        XCTAssertEqual(request.timeoutInterval, 7.5)
                    }
                    XCTAssertEqual(body["id"] as? String, "call")
                    let events: [[String: Any]]
                    switch body["sequence"] as? Int {
                    case 0:
                        XCTAssertEqual(Set(body.keys), ["sequence", "id"])
                        events = []
                    case 1:
                        XCTAssertEqual(body["pcm"] as? String, Data(count: 4800).base64EncodedString())
                        events = [["type": "audio", "pcm": "AAAAAA=="]]
                    case 2:
                        XCTAssertEqual(body["text"] as? String, "Explain.")
                        events = [["type": "interrupted"], transcript]
                    case 3:
                        XCTAssertEqual(body["pcm"] as? String, Data(count: 4800).base64EncodedString())
                        events = []
                    default: throw URLError(.badServerResponse)
                    }
                    result = ["sessionId": "calendar", "ready": true, "closed": false, "events": events]
                case CodeTestServer.route("voice/stop"):
                    XCTAssertEqual(body["id"] as? String, "call")
                    result = ["closed": true]
                case CodeTestServer.route("voice/replay"):
                    XCTAssertEqual(body["id"] as? String, "saved")
                    result = ["audio": "AQID", "parts": 1, "mimeType": "audio/wav"]
                default: throw URLError(.unsupportedURL)
                }
            }
            let response = try XCTUnwrap(HTTPURLResponse(url: url, statusCode: 200, httpVersion: nil, headerFields: nil))
            client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
            client?.urlProtocol(self, didLoad: try JSONSerialization.data(withJSONObject: result))
            client?.urlProtocolDidFinishLoading(self)
        } catch {
            client?.urlProtocol(self, didFailWithError: error)
        }
    }

    private var transcript: [String: Any] {
        ["type": "transcript", "speaker": "assistant", "text": "Twelve tests passed.", "id": "saved", "clip": true]
    }
}
