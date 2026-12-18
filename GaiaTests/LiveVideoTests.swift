import AVFoundation
import CoreImage
import GaiaSDK
import UIKit
import XCTest
@testable import Gaia

@MainActor final class LiveVideoTests: XCTestCase {
    private func model(duplex: Bool = false, video: Bool? = true) throws -> VoiceModel {
        let name = duplex ? "gemini-live-duplex-1" : "gemini-live-1"
        let json = """
        {
          "id":"google:\(name)", "displayName":"Gemini Live", "provider":"google", "providerModel":"\(name)",
          "runtime":"live", "protocolVersion":1, "websocketRoute":"/live",
          "voices":[{"id":"Fola","displayName":"Fola"}], "defaultVoice":"Fola", "defaultDelegationMode":"client",
          "audio":{"encoding":"pcm16le","sampleRate":24000,"channels":1},
          "capabilities":{
            "continuousAudio":true, "continuousVideo":\(video.map(String.init) ?? "null"),
            "delegatedWork":true, "textContext":\(!duplex), "delegationModes":["client"],
            "assistantRecording":true, "fullCallRecording":false
          },
          "availability":{"configured":true,"access":"unverified"}
        }
        """
        return try JSONDecoder().decode(VoiceModel.self, from: Data(json.utf8))
    }

    private func gptLive(_ name: String, video: Bool?) throws -> VoiceModel {
        let json = """
        {
          "id":"openai:\(name)", "displayName":"\(name)", "provider":"openai", "providerModel":"\(name)",
          "runtime":"live", "protocolVersion":1, "websocketRoute":"/live",
          "voices":[{"id":"marin","displayName":"Marin"}], "defaultVoice":"marin", "defaultDelegationMode":"client",
          "audio":{"encoding":"pcm16le","sampleRate":24000,"channels":1},
          "capabilities":{
            "continuousAudio":true, "continuousVideo":\(video.map(String.init) ?? "null"),
            "delegatedWork":true, "textContext":true, "delegationModes":["client","responses"],
            "assistantRecording":true, "fullCallRecording":false
          },
          "availability":{"configured":true,"access":"unverified"}
        }
        """
        return try JSONDecoder().decode(VoiceModel.self, from: Data(json.utf8))
    }

    private func readyEvent(_ model: VoiceModel) throws -> Data {
        let catalog = try JSONDecoder().decode(JSONValue.self, from: JSONEncoder().encode(model))
        let event = LiveVoiceEnvelope(version: 1, type: "voice.session.ready", sessionId: "test",
                                      conversationId: "chat", epoch: 2, generation: 3, sequence: 1,
                                      commandId: nil, payload: ["model": catalog])
        return try JSONEncoder().encode(event)
    }

    private func ready(_ model: VoiceModel) throws -> LiveVoiceProtocol {
        var wire = LiveVoiceProtocol(conversationId: "chat", supportsSubagents: true, selectedModel: model)
        _ = try wire.accept(readyEvent(model))
        return wire
    }

    private func syntheticJPEG() throws -> Data {
        let input = CIImage(color: .blue).cropped(to: CGRect(x: 0, y: 0, width: 1920, height: 1080))
        return try XCTUnwrap(LiveCameraCapture.encode(input, degrees: 90, context: CIContext()))
    }

    private func waitFor(_ condition: () -> Bool) async throws {
        let deadline = ContinuousClock.now + .seconds(5)
        while !condition() {
            guard ContinuousClock.now < deadline else { throw URLError(.timedOut) }
            try await Task.sleep(for: .milliseconds(20))
        }
    }

    func testLiveModelRequiresExplicitChoiceAndPreservesLegacyPreferences() throws {
        let live = try model()
        let duplex = try model(duplex: true)
        let legacy = try XCTUnwrap(VoiceModel.legacy(.init(name: "google", enabled: true, defaultModel: "regular",
                                                         models: ["regular"], defaultVoice: "Fola", voices: live.voices)).first)
        let models = [duplex, live, legacy]
        XCTAssertEqual(VoiceModel.selectedForCall(in: models, retaining: "", provider: "google", legacyModel: nil, preferredLive: ""), legacy)
        XCTAssertEqual(VoiceModel.selectedForCall(in: models, retaining: "", provider: "", legacyModel: nil, preferredLive: live.id), live)
        XCTAssertNil(VoiceModel.selectedForCall(in: [legacy], retaining: "", provider: "", legacyModel: nil, preferredLive: duplex.id))
        XCTAssertFalse(legacy.supportsCamera)
        XCTAssertEqual(duplex.callVoice(preferred: ""), "Fola")
        XCTAssertTrue(duplex.supportsCamera)
        XCTAssertTrue(live.supportsCamera)

        let name = UUID().uuidString
        let defaults = try XCTUnwrap(UserDefaults(suiteName: name))
        defer { defaults.removePersistentDomain(forName: name) }
        let settings = SettingsManager(defaults: defaults)
        settings.realtimeVoice = "existing"
        settings.preferredLiveModel = duplex.id
        settings.preferredLiveVoice = duplex.callVoice(preferred: "")
        let restored = SettingsManager(defaults: defaults)
        XCTAssertEqual(restored.preferredLiveVoice, "Fola")
        XCTAssertEqual(restored.preferredLiveModel, duplex.id)
        XCTAssertEqual(restored.realtimeVoice, "existing")
    }

    func testGPTLive12CameraWorksWithBothToolHandlingModes() throws {
        let selected = try gptLive("gpt-live-1.2", video: true)
        let image = try syntheticJPEG()

        for mode in [LiveToolHandling.client, .responses] {
            var wire = LiveVoiceProtocol(conversationId: "chat", selectedModel: selected)
            let configure = try wire.configure(
                model: selected, conversationId: "chat", voice: "marin", recoverSessionId: nil, toolHandling: mode
            )
            let request = try JSONDecoder().decode(LiveVoiceEnvelope.self, from: configure)
            XCTAssertEqual(request.payload["modelId"]?.stringValue, "openai:gpt-live-1.2")
            XCTAssertEqual(request.payload["delegationMode"]?.stringValue, mode.rawValue)
            XCTAssertThrowsError(try wire.video(image))

            _ = try wire.accept(readyEvent(selected))
            XCTAssertTrue(wire.cameraEnabled)
            let command = try JSONDecoder().decode(LiveVoiceEnvelope.self, from: wire.video(image))
            XCTAssertEqual(command.type, "voice.input.video")
            XCTAssertEqual(command.payload["jpeg"]?.stringValue, image.base64EncodedString())
        }
    }

    func testCameraRequiresMatchingCatalogAndSessionOnEveryConnection() throws {
        let image = try syntheticJPEG()
        let enabled = try gptLive("gpt-live-1.2", video: true)
        let disabled = try gptLive("gpt-live-1.2", video: false)
        let legacy = try gptLive("gpt-live-1.1", video: nil)
        let gemini = try model()

        for (selected, resolved) in [(legacy, legacy), (disabled, enabled), (enabled, disabled), (enabled, gemini)] {
            var wire = LiveVoiceProtocol(conversationId: "chat", recoverSessionId: "test", selectedModel: selected)
            _ = try wire.accept(readyEvent(resolved))
            XCTAssertFalse(wire.cameraEnabled)
            XCTAssertThrowsError(try wire.video(image))
        }
    }

    func testBothModesAcceptCameraButOnlyLiveOneAdmitsTextAndTaskImages() throws {
        let image = try syntheticJPEG()
        let size = try XCTUnwrap(UIImage(data: image)).size
        XCTAssertLessThanOrEqual(max(size.width, size.height), 768)
        XCTAssertGreaterThan(size.height, size.width)
        XCTAssertLessThanOrEqual(image.count, 131_072)
        XCTAssertThrowsError(try LiveVoiceProtocol().video(image))
        XCTAssertThrowsError(try ready(model(video: false)).video(image))
        XCTAssertThrowsError(try ready(model(video: nil)).video(image))

        for isDuplex in [false, true] {
            let selected = try model(duplex: isDuplex)
            let wire = try ready(selected)
            let command = try JSONDecoder().decode(JSONValue.self, from: wire.video(image))
            let root = try XCTUnwrap(command.objectValue)
            XCTAssertEqual(root["type"]?.stringValue, "voice.input.video")
            XCTAssertEqual(root["sessionId"]?.stringValue, "test")
            XCTAssertEqual(root["epoch"]?.voiceNumber, 2)
            XCTAssertEqual(root["generation"]?.voiceNumber, 3)
            let payload = try XCTUnwrap(root["payload"]?.objectValue)
            XCTAssertEqual(payload.count, 1)
            XCTAssertEqual(payload["jpeg"]?.stringValue, image.base64EncodedString())
            XCTAssertThrowsError(try wire.command("voice.input.video", payload: ["jpeg": .string("fake")]))
            XCTAssertThrowsError(try wire.video(Data(repeating: 1, count: 131_073)))
            XCTAssertThrowsError(try wire.video(Data("not a JPEG".utf8)))
            var large = Data([0xff, 0xd8, 0xff])
            large.append(Data(repeating: 255, count: 131_067))
            large.append(contentsOf: [0xff, 0xd9])
            XCTAssertNoThrow(try wire.video(large))
            let typed: [String: JSONValue] = ["text": .string("Describe."), "imageMediaIds": .array([.string("clip")])]
            if isDuplex {
                XCTAssertThrowsError(try wire.command("voice.input.text", payload: typed))
            } else {
                XCTAssertNoThrow(try wire.command("voice.input.text", payload: typed))
                XCTAssertThrowsError(try wire.command("voice.input.text", payload: ["text": .string(String(repeating: "x", count: 16_384))]))
            }
        }
    }

    func testDelegationUsesClientModeOnInitialConfigureOnly() throws {
        for selected in try [model(), model(duplex: true)] {
            for recovery in [nil, "test"] {
                let wire = LiveVoiceProtocol(conversationId: "chat", recoverSessionId: recovery,
                                             supportsRtc: true, supportsSubagents: true)
                let data = try wire.configure(model: selected, conversationId: "chat", voice: "Fola",
                                              recoverSessionId: recovery, toolNames: ["lookup"])
                let root = try JSONDecoder().decode(JSONValue.self, from: data)
                let payload = try XCTUnwrap(root.objectValue?["payload"]?.objectValue)
                XCTAssertEqual(payload["delegationMode"]?.stringValue, recovery == nil ? "client" : nil)
                XCTAssertEqual(payload["tools"]?.arrayValue?.first?.objectValue?["name"]?.stringValue, "lookup")
                XCTAssertEqual(payload["clientCapabilities"]?.objectValue?["subagents"]?.boolValue, true)
            }
        }
    }

    func testRollingCaptionsKeepOverlappingSpeakersSeparateAcrossRevisionsAndEpochs() {
        func line(_ speaker: String, _ revision: Int, _ text: String) -> VoiceCaption {
            .init(id: speaker, messageId: speaker, sessionId: "test", epoch: 2, speaker: speaker,
                  index: speaker == "user" ? 1 : 2, revision: revision, text: text, startMs: 1, endMs: 2, partial: true)
        }
        var state = LiveVoiceState(sessionId: "test", epoch: 2)
        state.captions = [line("user", 1, "I"), line("assistant", 1, "Hello")]
        state.captions = VoiceCaption.merge(state.captions, [line("user", 2, "I see"), line("assistant", 0, "Old")])
        XCTAssertEqual(state.rollingCaptions.map(\.text), ["I see", "Hello"])
        state.epoch += 1
        XCTAssertTrue(state.rollingCaptions.isEmpty)
        XCTAssertEqual(state.captionRows.count, 2)
    }

    func testCaptureDoesNotQueueWorkOrSurviveRevocation() {
        let token = LiveCameraGrant()
        XCTAssertTrue(token.begin(at: 0))
        XCTAssertFalse(token.begin(at: 1_000_000_000))
        token.finish()
        XCTAssertFalse(token.begin(at: 999_999_999))
        XCTAssertTrue(token.begin(at: 1_000_000_000))
        token.revoke()
        token.finish()
        XCTAssertFalse(token.begin(at: 2_000_000_000))
    }

    func testCameraPermissionDenialDoesNotOpenDevice() async throws {
        let source = FakeLiveCamera()
        let camera = LiveCamera(makeSource: { source }, permission: { false })
        camera.start(position: .back) { _, _ in XCTFail("Denied access"); return false }
        try await waitFor { camera.denied }
        XCTAssertNil(source.token)
        XCTAssertFalse(camera.running)
        XCTAssertNotNil(camera.message)
    }

    func testStopDuringPermissionDoesNotRestartSharing() async throws {
        let source = FakeLiveCamera()
        var response: CheckedContinuation<Bool, Never>?
        let camera = LiveCamera(makeSource: { source }, permission: {
            await withCheckedContinuation { response = $0 }
        })
        camera.start(position: .back) { _, _ in XCTFail("Stopped"); return false }
        try await waitFor { response != nil }
        camera.stop()
        response?.resume(returning: true)
        try await Task.sleep(for: .milliseconds(50))
        XCTAssertNil(source.token)
        XCTAssertFalse(camera.running)
        XCTAssertNil(camera.preview)
    }

    func testFlipCameraRevokesOldFramesAndDisplaysOnlyNewPreview() async throws {
        let rear = FakeLiveCamera()
        let front = FakeLiveCamera()
        var devices = [rear, front]
        let camera = LiveCamera(makeSource: { devices.removeFirst() }, permission: { true })
        defer { camera.stop() }

        camera.start(position: .back) { _, _ in XCTFail("A stale frame left the old camera"); return false }
        try await waitFor { rear.token != nil }
        XCTAssertEqual(rear.position, .back)
        let oldToken = try XCTUnwrap(rear.token)
        camera.start(position: .front) { _, token in token.valid }
        XCTAssertFalse(oldToken.valid)
        XCTAssertTrue(rear.stopped)
        XCTAssertNil(camera.preview)

        try await waitFor { front.token != nil }
        XCTAssertEqual(front.position, .front)
        let jpeg = try syntheticJPEG()
        rear.emit(jpeg)
        front.emit(jpeg)
        try await waitFor { camera.preview != nil }
        XCTAssertEqual(camera.position, .front)
        camera.stop()
        XCTAssertNil(camera.preview)
        XCTAssertTrue(front.stopped)
    }

    func testCameraOnRealSocketDropsBurstsAndBackgroundStopsPendingFrames() async throws {
        let server = try RealtimeLoopbackFixture()
        defer { server.stop() }
        try await waitFor { server.port != nil }
        let socket = LiveVoiceSocket()
        let wire = try ready(model(duplex: true))
        try await socket.open(request: server.request, onEvent: { _ in }, onFailure: { _ in })
        let frame = try syntheticJPEG()
        let source = FakeLiveCamera()
        let camera = LiveCamera(makeSource: { source }, permission: { true })
        defer { camera.stop() }
        camera.start(position: .unspecified) { data, grant in
            try await socket.sendVideo(data, codec: wire, grant: grant)
        }
        try await waitFor { source.token != nil }
        XCTAssertEqual(source.position, .unspecified)
        XCTAssertFalse(camera.canSwitch)
        let token = try XCTUnwrap(source.token)
        source.emit(frame)
        try await waitFor { server.videoFrames.count == 1 && camera.preview != nil }
        let burst = try await socket.sendVideo(frame, codec: wire, grant: token)
        XCTAssertFalse(burst)
        try await Task.sleep(for: .milliseconds(1_050))
        source.emit(frame)
        try await waitFor { server.videoFrames.count == 2 }
        NotificationCenter.default.post(name: UIApplication.didEnterBackgroundNotification, object: nil)
        XCTAssertFalse(token.valid)
        XCTAssertTrue(source.stopped)
        XCTAssertNil(camera.preview)
        source.emit(frame)
        try await Task.sleep(for: .milliseconds(1_050))
        let stale = try await socket.sendVideo(frame, codec: wire, grant: token)
        XCTAssertFalse(stale)
        XCTAssertEqual(server.videoFrames.count, 2)
        await socket.close()
    }
}

private final class FakeLiveCamera: LiveCameraSource {
    private(set) var position: AVCaptureDevice.Position?
    private(set) var token: LiveCameraGrant?
    private(set) var stopped = false
    private var receive: (@Sendable (Result<Data, LiveCameraFailure>) -> Void)?

    func start(position: AVCaptureDevice.Position, grant: LiveCameraGrant, receive: @escaping @Sendable (Result<Data, LiveCameraFailure>) -> Void) {
        self.position = position
        token = grant
        self.receive = receive
    }

    func emit(_ data: Data) { receive?(.success(data)) }
    func stop() { stopped = true }
}
