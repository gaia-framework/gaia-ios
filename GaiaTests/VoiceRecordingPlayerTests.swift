import GaiaSDK
import Foundation
import Network
import XCTest
@testable import Gaia

@MainActor final class VoiceRecordingEdgeTests: ConfiguredServerTestCase {
    override var fixtureHost: String { "export.invalid" }
    private func settle() async { for _ in 0..<12 { await Task.yield() } }

    func testPlaylistResolvesEachSegmentAndIgnoresDuplicateCompletion() async throws {
        let media = PlaybackMediaFixture(); let output = PlaybackOutputFixture()
        let player = VoiceRecordingPlayer(makePlayback: output.make)
        await player.play(["first", "second", "third"], service: media)
        XCTAssertEqual(media.requests, ["first"])
        let first = try XCTUnwrap(output.players.first)
        first.finished(); first.finished()
        await settle()
        XCTAssertEqual(media.requests, ["first", "second"])
        XCTAssertEqual(player.mediaId, "second")
        output.players[1].finished(); await settle()
        XCTAssertEqual(media.requests, ["first", "second", "third"])
        output.players[2].finished(); await settle()
        XCTAssertNil(player.mediaId)
        XCTAssertFalse(player.preparing)
        XCTAssertNil(player.error)
        XCTAssertTrue(output.players.allSatisfy(\.stopped))
    }

    func testExpiredAccessRefreshesOnlyCurrentSegmentOnce() async throws {
        let media = PlaybackMediaFixture(); let output = PlaybackOutputFixture()
        let player = VoiceRecordingPlayer(makePlayback: output.make)
        await player.play(["first", "second"], service: media)
        output.players[0].failed(.expiredAccess); await settle()
        XCTAssertEqual(media.requests, ["first", "first"])
        XCTAssertNotEqual(output.urls[0], output.urls[1])
        XCTAssertEqual(player.mediaId, "first")
        output.players[0].finished(); await settle()
        XCTAssertEqual(media.requests.count, 2, "A retired URL must not advance the playlist")
        output.players[1].failed(.expiredAccess); await settle()
        XCTAssertEqual(media.requests.count, 2, "Refresh must be bounded")
        XCTAssertNil(player.mediaId)
        XCTAssertNotNil(player.error)
        await player.play("first", service: media)
        XCTAssertEqual(media.requests, ["first", "first", "first"])
        XCTAssertNil(player.error)
        player.stop()
    }

    func testStopWhileResolvingCannotStartLatePlayback() async throws {
        let media = PlaybackMediaFixture(); let output = PlaybackOutputFixture()
        media.suspend = true
        let player = VoiceRecordingPlayer(makePlayback: output.make)
        let loading = Task { await player.play("first", service: media) }
        await settle()
        XCTAssertTrue(player.preparing)
        player.stop()
        media.resume()
        await loading.value
        XCTAssertTrue(output.players.isEmpty)
        XCTAssertNil(player.mediaId)
        XCTAssertFalse(player.preparing)
        XCTAssertNil(player.error)
    }

    func testCallerCancellationClearsLoadingAndFencesUncooperativeResolution() async throws {
        let media = PlaybackMediaFixture(); let output = PlaybackOutputFixture()
        media.suspend = true
        let player = VoiceRecordingPlayer(makePlayback: output.make)
        let loading = Task { await player.play("first", service: media) }
        await settle()
        loading.cancel()
        media.resume()
        await loading.value
        XCTAssertTrue(output.players.isEmpty)
        XCTAssertNil(player.mediaId)
        XCTAssertFalse(player.preparing)
        XCTAssertNil(player.error)
    }

    func testReplacingPlayerFencesPreviousResolutionAndCallbacks() async throws {
        let media = PlaybackMediaFixture(); let output = PlaybackOutputFixture()
        let player = VoiceRecordingPlayer(makePlayback: output.make)
        await player.play("first", service: media)
        media.suspend = true
        let loading = Task { await player.play("second", service: media) }
        await settle()
        media.suspend = false
        await player.play("third", service: media)
        media.resume(); await loading.value
        output.players[0].finished(); output.players[0].failed(.expiredAccess)
        await settle()
        XCTAssertEqual(player.mediaId, "third")
        XCTAssertEqual(output.players.count, 2)
        XCTAssertEqual(media.requests, ["first", "second", "third"])
        XCTAssertNil(player.error)
        player.stop()
    }

    func testRejectsForeignMediaAndInsecureAccessBeforePlayback() async throws {
        for variant in ["foreign", "http", "userinfo", "image"] {
            let media = PlaybackMediaFixture(); let output = PlaybackOutputFixture()
            media.variant = variant
            let player = VoiceRecordingPlayer(makePlayback: output.make)
            await player.play("first", service: media)
            XCTAssertTrue(output.players.isEmpty, variant)
            XCTAssertNotNil(player.error, variant)
        }
    }

    func testCancelledExportStopsNetworkPreparationWithoutCreatingZip() async throws {
        let old = KeychainHelper.getFromKeychain(key: "BEARER_TOKEN")
        KeychainHelper.storeInKeychain(key: "BEARER_TOKEN", value: "isolated-test-authority")
        defer {
            if let old { KeychainHelper.storeInKeychain(key: "BEARER_TOKEN", value: old) }
            else { KeychainHelper.deleteFromKeychain(key: "BEARER_TOKEN") }
        }
        let started = expectation(description: "Export request started")
        let cancelled = expectation(description: "Export transport cancelled")
        DelayedVoiceExportProtocol.started = { _ in started.fulfill() }
        DelayedVoiceExportProtocol.cancelled = { cancelled.fulfill() }
        defer { DelayedVoiceExportProtocol.started = nil; DelayedVoiceExportProtocol.cancelled = nil }
        let config = URLSessionConfiguration.ephemeral
        config.protocolClasses = [DelayedVoiceExportProtocol.self]
        let transport = URLSession(configuration: config)
        defer { transport.invalidateAndCancel() }
        let service = VoiceService(apiClient: APIClient(session: transport, configuration: .init(baseURL: "https://export.invalid/api", apiVersion: "v1", apiKey: "")))
        let before = exportFiles()
        let request = Task { try await service.exportRecordings("session", kind: "full_call") }
        await fulfillment(of: [started], timeout: 3)
        request.cancel()
        await fulfillment(of: [cancelled], timeout: 3)
        do { _ = try await request.value; XCTFail("Cancelled preparation must not produce a shareable export") }
        catch { XCTAssertTrue(error is CancellationError || (error as? URLError)?.code == .cancelled) }
        XCTAssertEqual(exportFiles(), before)
    }

    func testExportFinishingAfterSignOutDiscardsTheRecording() async throws {
        let original = OAuthCredentialState.shared.snapshot()
        try XCTSkipUnless(original.refreshToken == nil && (ServerProfile.isSelectable || original.accessToken == nil),
                          "Use a signed-out test installation or isolated server fixture")
        let originalExpiry = KeychainHelper.getFromKeychain(key: "BEARER_TOKEN_EXPIRY")
        KeychainHelper.storeInKeychain(key: "BEARER_TOKEN", value: "export-test-session")
        defer {
            DelayedVoiceExportProtocol.started = nil
            if let token = original.accessToken { KeychainHelper.storeInKeychain(key: "BEARER_TOKEN", value: token) }
            else { KeychainHelper.deleteFromKeychain(key: "BEARER_TOKEN") }
            if let originalExpiry { KeychainHelper.storeInKeychain(key: "BEARER_TOKEN_EXPIRY", value: originalExpiry) }
        }

        let config = URLSessionConfiguration.ephemeral
        config.protocolClasses = [DelayedVoiceExportProtocol.self]
        let session = URLSession(configuration: config)
        defer { session.invalidateAndCancel() }
        let service = VoiceService(apiClient: APIClient(session: session, configuration: .init(
            baseURL: "https://export.invalid/api", apiVersion: "v1", apiKey: "")))
        DelayedVoiceExportProtocol.started = { transport in
            OAuthCredentialState.shared.clear()
            let response = HTTPURLResponse(url: transport.request.url!, statusCode: 200, httpVersion: nil, headerFields: nil)!
            transport.client?.urlProtocol(transport, didReceive: response, cacheStoragePolicy: .notAllowed)
            transport.client?.urlProtocol(transport, didLoad: Data("disposable recording".utf8))
            transport.client?.urlProtocolDidFinishLoading(transport)
        }
        let before = exportFiles()
        do {
            let file = try await service.exportRecordings("session", kind: "full_call")
            try FileManager.default.removeItem(at: file)
            XCTFail("Expected an obsolete session error")
        } catch OAuthCredentialState.Failure.obsolete { /* The old session must be rejected. */ }
        XCTAssertEqual(exportFiles(), before)
    }

    private func exportFiles() -> Set<String> {
        Set(((try? FileManager.default.contentsOfDirectory(atPath: FileManager.default.temporaryDirectory.path)) ?? []).filter { $0.hasPrefix("gaia-voice-export-") })
    }
}

@MainActor private final class PlaybackMediaFixture: VoiceAudioMediaResolving {
    var requests: [String] = []
    var suspend = false
    var variant = "valid"
    private var continuation: CheckedContinuation<Void, Never>?
    func resume() { continuation?.resume(); continuation = nil }
    func getMedia(id: String) async throws -> MediaItem {
        requests.append(id)
        if suspend { await withCheckedContinuation { continuation = $0 } }
        var location = URLComponents()
        location.scheme = variant == "http" ? "http" : "https"
        location.host = "storage.invalid"
        if variant == "userinfo" {
            location.user = "user"
            location.password = "password"
        } else if variant != "http" {
            location.queryItems = [URLQueryItem(name: "access", value: String(requests.count))]
        }
        let url = try XCTUnwrap(location.url).appendingPathComponent("audio").absoluteString
        let data = try JSONSerialization.data(withJSONObject: ["id": variant == "foreign" ? "other" : id,
            "type": variant == "image" ? "image" : "audio", "origin": "realtime_audio", "timestamp": "2026-10-01T00:00:00Z", "signedUrl": url])
        return try JSONDecoder().decode(MediaItem.self, from: data)
    }
}

@MainActor private final class PlaybackOutputFixture {
    var players: [PlaybackFixture] = []
    var urls: [URL] = []
    func make(_ url: URL, finished: @escaping () -> Void, failed: @escaping (VoiceRecordingPlaybackFailure) -> Void) -> VoiceRecordingPlayback {
        let player = PlaybackFixture(finished: finished, failed: failed)
        players.append(player); urls.append(url)
        return player
    }
}
@MainActor private final class PlaybackFixture: VoiceRecordingPlayback {
    let finished: () -> Void
    let failed: (VoiceRecordingPlaybackFailure) -> Void
    var stopped = false
    init(finished: @escaping () -> Void, failed: @escaping (VoiceRecordingPlaybackFailure) -> Void) { self.finished = finished; self.failed = failed }
    func play() { /* The test controls playback without audio output. */ }
    func stop() { stopped = true }
}
private final class DelayedVoiceExportProtocol: URLProtocol, @unchecked Sendable {
    static var started: ((DelayedVoiceExportProtocol) -> Void)?
    static var cancelled: (() -> Void)?
    override class func canInit(with request: URLRequest) -> Bool { request.url?.host == "export.invalid" }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
    override func startLoading() { Self.started?(self) }
    override func stopLoading() { Self.cancelled?() }
}

final class VoiceMessageAudioTests: XCTestCase {
    func testSavedLiveCaptionKeepsOriginalAudioRoutingWhenClipIsMissing() {
        let voice = MessageVoiceMetadata(sessionId: "call", kind: "spoken", taskId: nil, runId: nil)
        var message = ChatMessage(message: "Original spoken reply", isUser: false, voice: voice)
        XCTAssertEqual(message.messageAudioSource, .original(sessionId: "call", entryId: nil))
        message.realtime = MessageRealtimeMetadata(source: MessageRealtimeSource(sessionId: "call", entryId: "caption"))
        XCTAssertEqual(message.messageAudioSource, .original(sessionId: "call", entryId: "caption"))
    }

    func testAttachedRealtimeAudioTakesPrecedenceOverSynthesisAndCaptionReplay() {
        let source = MessageRealtimeMetadata(source: MessageRealtimeSource(sessionId: "call", entryId: "caption"))
        let audio = MessageContentItem(type: "audio", text: nil, url: nil, mediaId: "original-recording")
        var message = ChatMessage(message: "", isUser: false,
            content: [MessageContentItem(type: "text", text: "Spoken reply", url: nil), audio], realtime: source)
        XCTAssertEqual(message.messageAudioSource, .saved("original-recording"))
        message.voice = MessageVoiceMetadata(sessionId: "call", kind: "spoken", taskId: nil, runId: nil)
        XCTAssertEqual(message.messageAudioSource, .saved("original-recording"))
    }

    func testReadAloudOnlySynthesizesTextOutsideSpokenCaptionRouting() {
        let text = ChatMessage(message: "Normal reply", isUser: false)
        XCTAssertEqual(text.messageAudioSource, .speech)
        let task = ChatMessage(message: "Task result", isUser: false,
            voice: MessageVoiceMetadata(sessionId: "call", kind: "task_result", taskId: "task", runId: "run"))
        XCTAssertEqual(task.messageAudioSource, .none)
        var taskWithAudio = task
        taskWithAudio.content.append(MessageContentItem(type: "audio", text: nil, url: nil, mediaId: "task-attachment"))
        XCTAssertEqual(taskWithAudio.messageAudioSource, .none)
        XCTAssertEqual(ChatMessage(message: "", isUser: false).messageAudioSource, .none)
        XCTAssertEqual(ChatMessage(message: "User speech", isUser: true).messageAudioSource, .none)
    }
}

@MainActor final class NativeVoicePlaybackAccessTests: XCTestCase {
    func testActualHTTPAccessDenialIsRecognizedForRefresh() async throws {
        for code in [401, 403, 404, 500] {
            let ready = expectation(description: "local HTTP ready \(code)")
            let requested = expectation(description: "AVPlayer requested real HTTP audio \(code)")
            let server = try PlaybackHTTPStatusFixture(code: code, ready: ready, requested: requested)
            server.start()
            await fulfillment(of: [ready], timeout: 5)
            defer { server.stop() }
            let failed = expectation(description: "native playback failure \(code)")
            var expired = false
            let player = NativeVoiceRecordingPlayback(url: server.url, finished: { XCTFail("Denied audio cannot finish") }, failed: { failure in
                if case .expiredAccess = failure { expired = true }
                failed.fulfill()
            })
            player.play()
            await fulfillment(of: [requested, failed], timeout: 20)
            player.stop()
            XCTAssertEqual(expired, code == 401 || code == 403, "Only actual access denial should request fresh media access")
        }
    }
    func testStopCancelsAccessProbeWithoutLateFailure() async throws {
        let ready = expectation(description: "local HTTP ready")
        let requested = expectation(description: "AVPlayer denied audio")
        let probing = expectation(description: "native header probe started")
        let server = try PlaybackHTTPStatusFixture(code: 403, ready: ready, requested: requested, probeStarted: probing)
        server.start(); await fulfillment(of: [ready], timeout: 5)
        defer { server.stop() }
        var callback = false
        let player = NativeVoiceRecordingPlayback(url: server.url, finished: { callback = true }, failed: { _ in callback = true })
        player.play()
        await fulfillment(of: [requested, probing], timeout: 10)
        player.stop()
        try await Task.sleep(nanoseconds: 1_250_000_000)
        XCTAssertFalse(callback, "Stop must fence a late access probe result")
    }
}
private final class PlaybackHTTPStatusFixture: @unchecked Sendable {
    private let listener: NWListener
    private let queue = DispatchQueue(label: "gaia.voice.playback.http.fixture")
    private let lock = NSLock()
    private var first = true
    var url: URL { URL(string: "http://127.0.0.1:\(listener.port!.rawValue)/audio.wav")! }
    init(code: Int, ready: XCTestExpectation, requested: XCTestExpectation, probeStarted: XCTestExpectation? = nil) throws {
        listener = try NWListener(using: .tcp, on: .any)
        listener.stateUpdateHandler = { state in if case .ready = state { ready.fulfill() } }
        listener.newConnectionHandler = { [weak self] connection in
            guard let self else { return }
            connection.start(queue: self.queue)
            connection.receive(minimumIncompleteLength: 1, maximumLength: 8192) { [weak self] _, _, _, _ in
                guard let self else { return }
                self.lock.lock(); let first = self.first; self.first = false; self.lock.unlock()
                if first { requested.fulfill() }
                let response = Data("HTTP/1.1 \(code) Denied\r\nContent-Length: 0\r\nConnection: close\r\n\r\n".utf8)
                self.send(response, to: connection, afterProbe: first ? nil : probeStarted)
            }
        }
    }
    private func send(_ response: Data, to connection: NWConnection, afterProbe probe: XCTestExpectation?) {
        @Sendable func finish() {
            connection.send(content: response, completion: .contentProcessed { _ in connection.cancel() })
        }
        if let probe {
            probe.fulfill()
            queue.asyncAfter(deadline: .now() + 1, execute: finish)
        } else {
            finish()
        }
    }
    func start() { listener.start(queue: queue) }
    func stop() { listener.cancel() }
}
