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

    private func gptLive(_ name: String, video: Bool?, configured: Bool = true, fps: Int? = 30) throws -> VoiceModel {
        let json = """
        {
          "id":"openai:\(name)", "displayName":"\(name)", "provider":"openai", "providerModel":"\(name)",
          "runtime":"live", "protocolVersion":1, "websocketRoute":"/live",
          "voices":[{"id":"marin","displayName":"Marin"}], "defaultVoice":"marin", "defaultDelegationMode":"client",
          "audio":{"encoding":"pcm16le","sampleRate":24000,"channels":1},
          "capabilities":{
            "continuousAudio":true, "continuousVideo":\(video.map(String.init) ?? "null"),
            "videoStreamFps":\(fps.map(String.init) ?? "null"),
            "delegatedWork":true, "textContext":true, "delegationModes":["client","responses"],
            "assistantRecording":true, "fullCallRecording":false
          },
          "availability":{"configured":\(configured),"access":"unverified"}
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

    func testFreshOpenAICallsUseTheLiveDefaultWithinTheExistingProviderOrder() throws {
        var current = try gptLive("gpt-live-1.2", video: true)
        var previous = try gptLive("gpt-live-1.1", video: nil)
        let realtime = try XCTUnwrap(VoiceModel.legacy(.init(
            name: "openai", enabled: true, defaultModel: "regular",
            models: ["regular"], defaultVoice: "marin", voices: current.voices
        )).first)
        let azure = try XCTUnwrap(VoiceModel.legacy(.init(
            name: "azure", enabled: true, defaultModel: "deployment",
            models: ["deployment"], defaultVoice: "marin", voices: current.voices
        )).first)

        func initial(_ models: [VoiceModel]) -> VoiceModel? {
            VoiceModel.selectedForCall(in: models, retaining: "", provider: "", legacyModel: nil)
        }

        XCTAssertEqual(initial([realtime, previous]), realtime)
        let disabled = try gptLive("gpt-live-1.2", video: true, configured: false)
        XCTAssertEqual(initial([realtime, previous, disabled]), realtime)
        XCTAssertEqual(initial([realtime, previous, current]), current)
        previous.isDefault = true
        XCTAssertEqual(initial([realtime, previous, current]), previous)
        previous.isDefault = false
        current.isDefault = true
        XCTAssertEqual(initial([realtime, previous, current]), current)
        XCTAssertEqual(initial([previous, current]), current)
        XCTAssertEqual(initial([azure, realtime, current]), azure)
        XCTAssertEqual(VoiceModel.selectedForCall(
            in: [realtime, current, azure], retaining: "", provider: "azure", legacyModel: nil, preferredLive: ""
        ), azure)
        let gemini = try model()
        XCTAssertEqual(initial([gemini, current]), gemini)
    }

    func testOpenAILiveDefaultPreservesExplicitAndInSessionChoices() throws {
        var current = try gptLive("gpt-live-1.2", video: true)
        current.isDefault = true
        let previous = try gptLive("gpt-live-1.1", video: nil)
        let realtime = try XCTUnwrap(VoiceModel.legacy(.init(
            name: "openai", enabled: true, defaultModel: "regular",
            models: ["regular"], defaultVoice: "marin", voices: current.voices
        )).first)
        let models = [realtime, previous, current]
        let name = UUID().uuidString
        let defaults = try XCTUnwrap(UserDefaults(suiteName: name))
        defer { defaults.removePersistentDomain(forName: name) }

        func selected(retaining id: String = "") -> VoiceModel? {
            let saved = SettingsManager(defaults: defaults)
            return VoiceModel.selectedForCall(
                in: models, retaining: id, provider: saved.realtimeProvider, legacyModel: nil,
                preferredLive: saved.callModelPreference
            )
        }

        XCTAssertEqual(selected(), current)
        XCTAssertNil(defaults.object(forKey: "preferredLiveModel"))
        XCTAssertEqual(selected(retaining: previous.id), previous)
        XCTAssertEqual(selected(retaining: realtime.id), realtime)
        let settings = SettingsManager(defaults: defaults)
        settings.preferredLiveModel = ""
        XCTAssertEqual(selected(), realtime)
        settings.preferredLiveModel = previous.id
        XCTAssertEqual(selected(), previous)
        XCTAssertEqual(selected(retaining: current.id), current)
        settings.preferredLiveModel = "azure:unavailable"
        XCTAssertNil(selected())
        defaults.removeObject(forKey: "preferredLiveModel")
        settings.realtimeProvider = "openai"
        XCTAssertEqual(selected(), realtime)
        settings.realtimeProvider = "azure"
        XCTAssertNil(selected())
    }

    func testGPTLive12CameraWorksWithBothToolHandlingModes() throws {
        let selected = try gptLive("gpt-live-1.2", video: true)
        let image = try syntheticJPEG()
        let bytes = Data([0, 0, 0, 1, 0x41, 0x80])
        let frame = LiveCameraFrame.h264(bytes, timestampMs: 90_005, sequence: 7)

        for mode in [LiveToolHandling.client, .responses] {
            var wire = LiveVoiceProtocol(conversationId: "chat", selectedModel: selected)
            let configure = try wire.configure(
                model: selected, conversationId: "chat", voice: "marin", recoverSessionId: nil, toolHandling: mode
            )
            let request = try JSONDecoder().decode(LiveVoiceEnvelope.self, from: configure)
            XCTAssertEqual(request.payload["modelId"]?.stringValue, "openai:gpt-live-1.2")
            XCTAssertEqual(request.payload["delegationMode"]?.stringValue, mode.rawValue)
            XCTAssertThrowsError(try wire.video(image))
            XCTAssertThrowsError(try wire.video(frame))

            _ = try wire.accept(readyEvent(selected))
            XCTAssertTrue(wire.cameraEnabled)
            XCTAssertEqual(wire.videoStreamFps, 30)
            XCTAssertThrowsError(try wire.video(image))
            let command = try JSONDecoder().decode(LiveVoiceEnvelope.self, from: wire.video(frame))
            XCTAssertEqual(command.type, "voice.input.video")
            XCTAssertNil(command.payload["jpeg"])
            XCTAssertEqual(command.payload["h264"]?.stringValue, bytes.base64EncodedString())
            XCTAssertEqual(command.payload["timestampMs"]?.voiceNumber, 90_005)
            XCTAssertEqual(command.payload["sequence"]?.voiceNumber, 7)
        }
    }

    func testStreamingRequiresAgreementAndCannotFallBackToPictures() throws {
        let fast = try gptLive("gpt-live-1.2", video: true, fps: 60)
        let slow = try gptLive("gpt-live-1.2", video: true, fps: 15)
        var session = LiveVoiceProtocol(conversationId: "chat", selectedModel: fast)
        _ = try session.accept(readyEvent(slow))
        XCTAssertEqual(session.videoStreamFps, 15)
        XCTAssertThrowsError(try session.video(.h264(Data([1, 2]), timestampMs: 10, sequence: 0)))
        XCTAssertThrowsError(try session.video(.h264(Data(repeating: 0, count: 131_073), timestampMs: 10, sequence: 0)))
        let picture = Data([0, 0, 0, 1, 0x41, 0x80])
        XCTAssertThrowsError(try session.video(.h264(picture, timestampMs: -1, sequence: 0)))
        XCTAssertThrowsError(try session.video(.h264(picture, timestampMs: 0, sequence: -1)))
        XCTAssertThrowsError(try ready(model()).video(.h264(picture, timestampMs: 10, sequence: 0)))
        XCTAssertFalse(try gptLive("gpt-live-1.1", video: true).supportsCamera)
        for fps: Int? in [nil, 0, 61] {
            let unsupported = try gptLive("gpt-live-1.2", video: true, fps: fps)
            XCTAssertFalse(unsupported.supportsCamera)
            for (selected, resolved) in [(unsupported, fast), (fast, unsupported)] {
                var wire = LiveVoiceProtocol(conversationId: "chat", selectedModel: selected)
                _ = try wire.accept(readyEvent(resolved))
                XCTAssertFalse(wire.cameraEnabled)
                XCTAssertThrowsError(try wire.video(.h264(picture, timestampMs: 10, sequence: 0)))
            }
        }
    }

    func testStreamPacingDropsBusyFramesAndRequestsNewKeyAfterLoss() {
        let grant = LiveCameraGrant(streamFps: 30)
        let preview = UUID()
        grant.attachPreview(preview)
        grant.setVisibleRegion(CGRect(x: 0, y: 0, width: 1, height: 1), for: preview)
        XCTAssertNotNil(grant.begin(at: 0))
        XCTAssertTrue(grant.forceKeyFrame)
        XCTAssertNil(grant.begin(at: 40_000_000))
        grant.finish(delivered: true)
        XCTAssertNil(grant.begin(at: 16_666_666))
        XCTAssertNotNil(grant.begin(at: 33_333_333))
        XCTAssertFalse(grant.forceKeyFrame)
        grant.finish(delivered: false)
        XCTAssertNotNil(grant.begin(at: 66_666_666))
        XCTAssertTrue(grant.forceKeyFrame)
        grant.revoke()
        XCTAssertFalse(grant.canSendFrame)
    }

    func testVideoToolboxProducesBoundedStreamAndRestartsWithInlineParameters() async throws {
        let encoder = LiveCameraH264(fps: 30, context: CIContext())
        let crop = CIImage(color: .blue).cropped(to: CGRect(x: 150, y: 70, width: 720, height: 480))
        for index in 0...2 {
            let timestamp = 2_000 + index * 34
            let frame: LiveCameraFrame
            do {
                frame = try await withCheckedThrowingContinuation { continuation in
                    do {
                        try encoder.encode(crop, degrees: 90, timestampMs: timestamp, forceKeyFrame: index != 1) { result in
                            switch result {
                            case .success(let picture): continuation.resume(returning: picture)
                            case .failure(let error): continuation.resume(throwing: error)
                            case nil: continuation.resume(throwing: LiveCameraFailure.encoding)
                            }
                        }
                    } catch { continuation.resume(throwing: error) }
                }
            } catch LiveCameraFailure.unavailable {
                throw XCTSkip("This simulator has no H.264 encoder.")
            }
            guard case .h264(let bytes, let time, let sequence) = frame else {
                return XCTFail("A streaming session must never fall back to JPEG")
            }
            XCTAssertEqual(sequence, index)
            XCTAssertEqual(time, timestamp)
            XCTAssertLessThanOrEqual(bytes.count, 131_072)
            XCTAssertTrue(bytes.starts(with: [0, 0, 0, 1]))
            if index != 1 {
                XCTAssertEqual(bytes[4] & 31, 7)
                XCTAssertEqual(bytes[5], 66)
                XCTAssertLessThanOrEqual(bytes[7], 31)
            }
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

    func testRecoveryRequiresFreshCameraAdmissionAndPreservesMute() {
        var state = LiveVoiceState(connection: .active, sessionId: "call", cameraAvailable: true,
                                   muted: true, outputMuted: true, recordingActive: true)
        state.inputLevel = 0.6
        state.outputLevel = 0.3
        state.beginRecovery()
        XCTAssertEqual(state.connection, .recovering)
        XCTAssertFalse(state.cameraAvailable)
        XCTAssertFalse(state.recordingActive)
        XCTAssertEqual(state.inputLevel, 0)
        XCTAssertEqual(state.outputLevel, 0)
        XCTAssertTrue(state.muted)
        XCTAssertTrue(state.outputMuted)
        XCTAssertEqual(state.sessionId, "call")
        state.connection = .active
        XCTAssertFalse(state.cameraAvailable)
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
        XCTAssertEqual(state.currentCameraCaption?.text, "Hello")
        state.captionPreviews = [.init(id: "next", speaker: "user", text: "What changed?")]
        XCTAssertEqual(state.currentCameraCaption?.text, "What changed?")
        state.captionPreviews = []
        state.epoch += 1
        XCTAssertNil(state.currentCameraCaption)
        XCTAssertTrue(state.rollingCaptions.isEmpty)
        XCTAssertEqual(state.captionRows.count, 2)
    }

    func testAudioStartupNotificationsKeepOnlyAnUnchangedRunningRoute() {
        func route(_ mic: String = "mic", speaker: String = "speaker", rate: Double = 48000) -> LiveAudioRoute {
            LiveAudioRoute(inputs: [mic], outputs: [speaker], sampleRate: rate,
                           inputChannels: 1, outputChannels: 2, category: .playAndRecord, mode: .voiceChat)
        }
        let initial = route()
        for reason in [AVAudioSession.RouteChangeReason.categoryChange, .routeConfigurationChange] {
            XCTAssertTrue(initial.permitsReconfiguration(reason: reason, current: initial))
            for changed in [route("headset"), route(speaker: "airpods"), route(rate: 24000)] {
                XCTAssertFalse(initial.permitsReconfiguration(reason: reason, current: changed))
            }
        }
        for reason: AVAudioSession.RouteChangeReason? in [.oldDeviceUnavailable, .newDeviceAvailable,
                                                           .noSuitableRouteForCategory, .unknown, nil] {
            XCTAssertFalse(initial.permitsReconfiguration(reason: reason, current: initial))
        }
    }

    func testVoiceProcessingRestartIsBoundedAndStopRevokesAGraphEvenWhenMuted() {
        let start = ContinuousClock.now
        var engine = LiveAudioStartup(now: start)
        XCTAssertTrue(engine.allowRestart(now: start.advanced(by: .milliseconds(150))))
        XCTAssertFalse(engine.allowRestart(now: start.advanced(by: .milliseconds(200))))
        var settled = LiveAudioStartup(now: start)
        XCTAssertFalse(settled.allowRestart(now: start.advanced(by: .seconds(2))))
        let mic = LiveMicrophoneBuffer()
        mic.start(muted: true)
        XCTAssertTrue(mic.isActive)
        XCTAssertNil(mic.token)
        XCTAssertTrue(mic.stop())
        XCTAssertFalse(mic.stop())
        XCTAssertFalse(mic.isActive)
    }

    func testSharingOnlyIncludesTheVisiblePreviewAndStopsOnRevocation() throws {
        let grant = LiveCameraGrant()
        XCTAssertNil(grant.begin(at: 0))
        let image = CGRect(x: 0, y: 0, width: 1280, height: 720)
        let region = CGRect(x: 0.125, y: 0.25, width: 0.75, height: 0.5)
        let preview = UUID()
        grant.attachPreview(preview)
        grant.setVisibleRegion(region, for: preview)
        let admitted = try XCTUnwrap(grant.begin(at: 0))
        XCTAssertTrue(grant.canSendFrame)
        XCTAssertEqual(LiveCameraCapture.visibleBounds(of: image, region: admitted),
                       CGRect(x: 160, y: 180, width: 960, height: 360))
        let top = CGRect(x: -0.1, y: 0, width: 1.2, height: 0.25)
        XCTAssertEqual(LiveCameraCapture.visibleBounds(of: image, region: top),
                       CGRect(x: 0, y: 540, width: 1280, height: 180))
        XCTAssertNil(LiveCameraCapture.visibleBounds(of: image, region: .zero))
        XCTAssertNil(LiveCameraCapture.visibleBounds(of: image, region: .null))
        grant.revoke()
        grant.setVisibleRegion(region, for: preview)
        XCTAssertFalse(grant.canSendFrame)
    }

    func testFrameCannotSurviveDetachmentOrPreviewReplacement() {
        let grant = LiveCameraGrant()
        let original = UUID()
        let replacement = UUID()
        let region = CGRect(x: 0, y: 0, width: 1, height: 1)
        grant.attachPreview(original)
        grant.setVisibleRegion(region, for: original)
        XCTAssertEqual(grant.begin(at: 0), region)
        grant.setVisibleRegion(nil, for: original)
        grant.setVisibleRegion(region, for: original)
        XCTAssertFalse(grant.canSendFrame)
        grant.finish()
        XCTAssertEqual(grant.begin(at: 1_000_000_000), region)
        grant.attachPreview(replacement)
        XCTAssertFalse(grant.canSendFrame)
        grant.finish()
        grant.setVisibleRegion(region, for: original)
        XCTAssertNil(grant.begin(at: 2_000_000_000))
        grant.setVisibleRegion(region, for: replacement)
        grant.setVisibleRegion(nil, for: original)
        XCTAssertEqual(grant.begin(at: 2_000_000_000), region)
        XCTAssertTrue(grant.canSendFrame)
    }

    func testOffsetCameraCropIsBoundedAtEveryOrientation() throws {
        let image = CIImage(color: .red).cropped(to: CGRect(x: 160, y: 180, width: 960, height: 360))
        let context = CIContext()
        for degrees: CGFloat in [0, 90, 180, 270] {
            let jpeg = try XCTUnwrap(LiveCameraCapture.encode(image, degrees: degrees, context: context))
            let expected = degrees == 0 || degrees == 180 ? CGSize(width: 640, height: 240) : CGSize(width: 240, height: 640)
            XCTAssertEqual(UIImage(data: jpeg)?.size, expected)
        }
    }

    private func visibleGrant() -> LiveCameraGrant {
        let grant = LiveCameraGrant()
        let id = UUID()
        grant.attachPreview(id)
        grant.setVisibleRegion(CGRect(x: 0, y: 0, width: 1, height: 1), for: id)
        return grant
    }

    func testPreviewRatesRespectTheLensAndNeverIncreaseNetworkSampling() {
        XCTAssertEqual(LivePreviewRate.standard.resolved(in: [.standard, .smooth]), .standard)
        XCTAssertEqual(LivePreviewRate.smooth.resolved(in: [.standard, .smooth]), .smooth)
        XCTAssertEqual(LivePreviewRate.smooth.resolved(in: [.standard]), .standard)
        XCTAssertNil(LivePreviewRate.smooth.resolved(in: []))
        for rate in LivePreviewRate.allCases {
            let grant = visibleGrant()
            let samples = (0...rate.rawValue).filter { frame in
                guard grant.begin(at: UInt64(frame) * 1_000_000_000 / UInt64(rate.rawValue)) != nil else { return false }
                grant.finish()
                return true
            }
            XCTAssertEqual(samples, [0, rate.rawValue])
        }
    }

    func testCaptureDoesNotQueueWorkOrSurviveRevocation() {
        let token = visibleGrant()
        XCTAssertNotNil(token.begin(at: 0))
        XCTAssertNil(token.begin(at: 1_000_000_000))
        token.finish()
        XCTAssertNil(token.begin(at: 999_999_999))
        XCTAssertNotNil(token.begin(at: 1_000_000_000))
        token.revoke()
        token.finish()
        XCTAssertNil(token.begin(at: 2_000_000_000))
    }

    func testCameraPermissionDenialDoesNotOpenDevice() async throws {
        let source = FakeLiveCamera()
        let camera = LiveCamera(makeSource: { source }, permission: { false })
        camera.start(position: .back) { _, _ in XCTFail("Denied access"); return false }
        XCTAssertTrue(camera.coversCall)
        camera.previewPresented = true
        try await waitFor { camera.denied }
        XCTAssertTrue(camera.coversCall)
        camera.previewPresented = false
        XCTAssertFalse(camera.coversCall)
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
        XCTAssertNil(camera.feed)
        XCTAssertFalse(camera.hasSentFrame)
    }

    func testFlipCameraRevokesOldFramesAndKeepsPresentationWhileChangingLenses() async throws {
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
        XCTAssertTrue(camera.running)
        XCTAssertNil(camera.feed)
        XCTAssertFalse(camera.hasSentFrame)

        try await waitFor { front.token != nil }
        XCTAssertEqual(front.position, .front)
        let jpeg = try syntheticJPEG()
        rear.emit(jpeg)
        front.emit(jpeg)
        try await waitFor { camera.hasSentFrame }
        XCTAssertEqual(camera.position, .front)
        camera.stop()
        XCTAssertNil(camera.feed)
        XCTAssertFalse(camera.hasSentFrame)
        XCTAssertTrue(front.stopped)
    }

    func testStalledCameraStopsAfterFirstDeliveryEvenWhenWritesAreSkipped() async throws {
        let source = FakeLiveCamera()
        let deadlines = CameraDeadlines()
        let camera = LiveCamera(makeSource: { source }, sleepUntil: deadlines.sleep, permission: { true })
        defer { camera.stop(); deadlines.resumeAll() }
        let skipped = expectation(description: "Writer was busy")
        camera.start(position: .back) { data, _ in
            if case .jpeg(let bytes) = data, bytes.isEmpty { skipped.fulfill(); return false }
            return true
        }
        try await waitFor { deadlines.waiting == 1 }
        let token = try XCTUnwrap(source.token)
        source.emit(try syntheticJPEG())
        try await waitFor { camera.hasSentFrame }
        try deadlines.resumeNext()
        try await waitFor { deadlines.waiting == 1 }
        XCTAssertTrue(camera.running)

        source.emit(Data())
        await fulfillment(of: [skipped], timeout: 5)
        try deadlines.resumeNext()
        try await waitFor { !camera.running }
        XCTAssertFalse(token.valid)
        XCTAssertTrue(source.stopped)
        XCTAssertNil(camera.feed)
        XCTAssertFalse(camera.hasSentFrame)
        XCTAssertNotNil(camera.message)
    }

    func testExpiredBackCameraDeadlineCannotStopTheFrontCamera() async throws {
        let rear = FakeLiveCamera()
        let front = FakeLiveCamera()
        var devices = [rear, front]
        let deadlines = CameraDeadlines()
        let camera = LiveCamera(makeSource: { devices.removeFirst() }, sleepUntil: deadlines.sleep, permission: { true })
        defer { camera.stop(); deadlines.resumeAll() }
        camera.start(position: .back) { _, _ in true }
        try await waitFor { deadlines.waiting == 1 }
        camera.start(position: .front) { _, _ in true }
        try await waitFor { deadlines.waiting == 2 }
        try deadlines.resumeNext()
        front.emit(try syntheticJPEG())
        try await waitFor { camera.hasSentFrame }
        XCTAssertTrue(camera.running)
        XCTAssertNil(camera.message)
        XCTAssertFalse(front.stopped)
    }

    func testCameraOnRealSocketDropsBurstsAndBackgroundStopsPendingFrames() async throws {
        let server = try RealtimeLoopbackFixture()
        defer { server.stop() }
        try await waitFor { server.port != nil }
        let socket = LiveVoiceSocket()
        let wire = try ready(model(duplex: true))
        try await socket.open(request: server.request, onEvent: { _ in /* This fixture does not observe the callback. */ }, onFailure: { _ in /* This fixture does not observe the callback. */ })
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
        try await waitFor { server.videoFrames.count == 1 && camera.hasSentFrame }
        // Simulate a second encoder completion so the socket's own limit is tested.
        XCTAssertNotNil(token.begin(at: .max))
        let burst = try await socket.sendVideo(.jpeg(frame), codec: wire, grant: token)
        token.finish(at: DispatchTime.now().uptimeNanoseconds)
        XCTAssertFalse(burst)
        try await Task.sleep(for: .milliseconds(1_050))
        source.emit(frame)
        try await waitFor { server.videoFrames.count == 2 }
        NotificationCenter.default.post(name: UIApplication.didEnterBackgroundNotification, object: nil)
        XCTAssertFalse(token.valid)
        XCTAssertTrue(source.stopped)
        XCTAssertNil(camera.feed)
        XCTAssertFalse(camera.hasSentFrame)
        source.emit(frame)
        try await Task.sleep(for: .milliseconds(1_050))
        let stale = try await socket.sendVideo(.jpeg(frame), codec: wire, grant: token)
        XCTAssertFalse(stale)
        XCTAssertEqual(server.videoFrames.count, 2)
        await socket.close()
    }
}

/// Deliberately wake cancelled timers too, so stale grants have to be fenced.
@MainActor private final class CameraDeadlines {
    private var pending: [CheckedContinuation<Void, Never>] = []
    var waiting: Int { pending.count }

    func sleep(until _: ContinuousClock.Instant) async {
        await withCheckedContinuation { pending.append($0) }
    }

    func resumeNext() throws {
        let next = try XCTUnwrap(pending.first)
        pending.removeFirst()
        next.resume()
    }

    func resumeAll() {
        pending.forEach { $0.resume() }
        pending.removeAll()
    }
}

private final class FakeLiveCamera: LiveCameraSource {
    private(set) var position: AVCaptureDevice.Position?
    private(set) var token: LiveCameraGrant?
    private(set) var stopped = false
    private var receive: (@Sendable (Result<LiveCameraFrame, LiveCameraFailure>) -> Void)?

    func start(position: AVCaptureDevice.Position, grant: LiveCameraGrant, rate _: LivePreviewRate,
               preview _: @escaping @MainActor @Sendable (LiveCameraFeed) -> Void,
               receive: @escaping @Sendable (Result<LiveCameraFrame, LiveCameraFailure>) -> Void) {
        self.position = position
        token = grant
        let id = UUID()
        grant.attachPreview(id)
        grant.setVisibleRegion(CGRect(x: 0, y: 0, width: 1, height: 1), for: id)
        self.receive = receive
    }

    func emit(_ data: Data) {
        // Let tests exercise back-to-back captures independently of wall time.
        guard token?.begin(at: .max) != nil else { return }
        receive?(.success(.jpeg(data)))
    }
    func stop() { stopped = true }
}
