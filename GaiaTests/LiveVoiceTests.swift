import GaiaSDK
import Foundation
import XCTest
@testable import Gaia

#if targetEnvironment(simulator)
struct IdentityVoiceFixture: Decodable {
    let assistant: String
    let expectedActivity: String?
    let regular: String
    let fresh: String
    let pcm: Data
    let model: VoiceModel

    static func load(port: UInt16) async throws -> Self {
        let base = try XCTUnwrap(URL(string: "http://127.0.0.1:\(port)/fixture"))
        var request = URLRequest(url: base)
        request.setValue("Bearer simulator-fixture", forHTTPHeaderField: "Authorization")
        let (data, response) = try await URLSession.shared.data(for: request)
        XCTAssertEqual((response as? HTTPURLResponse)?.statusCode, 200)
        let fixture = try JSONDecoder().decode(Self.self, from: data)
        XCTAssertGreaterThan(fixture.pcm.count, 48_000)
        XCTAssertLessThanOrEqual(fixture.pcm.count, 30 * 48_000)
        return fixture
    }

    func verifyJournal(port: UInt16, startedAt: Date) async throws {
        let api = try XCTUnwrap(URL(string: "http://127.0.0.1:\(port)/api/v1"))
        let identity = GaiaClient(endpoint: api) { _ in "simulator-fixture" }.adaptiveIdentity
        let deadline = Date().addingTimeInterval(90)
        while Date() < deadline {
            let page = try await identity.journal(for: .assistant(assistant), limit: 100)
            let recorded = page.entries.filter {
                let when = try? Date.ISO8601FormatStyle(includingFractionalSeconds: true).parse($0.recordedAt)
                return $0.conversationId == regular && (when ?? .distantPast) >= startedAt.addingTimeInterval(-1)
            }
            XCTAssertFalse(page.entries.contains { $0.conversationId == fresh })
            if !recorded.isEmpty {
                XCTAssertTrue(recorded.allSatisfy { !$0.evidence.isEmpty })
                return
            }
            try await Task.sleep(for: .seconds(1))
        }
        XCTFail("No new grounded journal entry for the regular voice chat")
    }
}

private actor VoiceIdentityReceiver {
    private let conversation: String
    private var wire: LiveVoiceProtocol
    private var ready = false
    private var closed = false
    private var caller = false
    private var replies = [String: String]()
    private var receivedSamples = 0
    private var lastAudio: Date?
    private var failure: Error?

    init(conversation: String) {
        self.conversation = conversation
        wire = LiveVoiceProtocol(conversationId: conversation)
    }

    func configure(_ model: VoiceModel, briefing: Bool = false, fresh: Bool = false) throws -> Data {
        let tools = briefing ? ActivityCallPolicy.selected(["get_briefing", "find_work"], fresh: fresh) : []
        let instructions = briefing
            ? "Answer briefly. When available use find_work for a specific assignment or get_briefing for the latest update. Read exact titles without adding any words. Never make changes."
            : "Acknowledge the caller briefly."
        return try wire.configure(model: model, conversationId: conversation, voice: "marin", recoverSessionId: nil,
                                  toolNames: tools, voiceInstructions: instructions)
    }

    func heard(_ text: String) -> Bool {
        replies.values.contains { $0.localizedCaseInsensitiveContains(text) }
    }

    func unmute() throws -> Data { try wire.command("voice.microphone.mute", payload: ["muted": .bool(false)]) }
    func frame(_ pcm: Data, offset: Int) throws -> Data { try wire.audio(pcm, capturedAtMs: Double(offset) / 48) }
    func end() throws -> Data { try wire.command("voice.session.close") }

    func receive(_ data: Data) {
        do {
            guard let event = try wire.accept(data) else { return }
            switch event.type {
            case "voice.session.ready": ready = true
            case "voice.session.closed": closed = true
            case "voice.audio.delta":
                let pcm = try event.decodeOutputAudio().pcm
                receivedSamples += pcm.count / 2
                let audible = pcm.withUnsafeBytes { bytes in
                    stride(from: 0, to: bytes.count, by: 2).contains {
                        abs(Int(Int16(littleEndian: bytes.loadUnaligned(fromByteOffset: $0, as: Int16.self)))) > 64
                    }
                }
                if audible { lastAudio = Date() }
            case "conversation.entry.added", "conversation.entry.updated":
                if let entry = event.payload["entry"]?.objectValue, let text = entry["text"]?.stringValue, !text.isEmpty {
                    let role = entry["speaker"]?.stringValue ?? entry["role"]?.stringValue
                    if role == "user" { caller = true }
                    if role == "assistant", let id = entry["id"]?.stringValue { replies[id] = text }
                }
            case "voice.error":
                failure = NSError(domain: "ManagedVoiceFixture", code: 1, userInfo: [
                    NSLocalizedDescriptionKey: event.payload["code"]?.stringValue ?? "Unknown voice error"
                ])
            default: break
            }
        } catch { failure = error }
    }

    func fail(_ error: Error) { if !closed { failure = error } }
    func waitForReady() async throws { try await wait { ready } }
    func waitForClose() async throws { try await wait { closed } }

    func receivedReply() throws -> Bool {
        if let failure { throw failure }
        return caller && receivedSamples > 12_000 && (lastAudio?.timeIntervalSinceNow ?? 0) < -1.5
    }

    private func wait(_ condition: () -> Bool) async throws {
        for _ in 0..<450 {
            if condition() { return }
            if let failure { throw failure }
            try await Task.sleep(for: .milliseconds(100))
        }
        throw URLError(.timedOut)
    }
}
#endif

final class LiveVoiceTests: XCTestCase {
    func testH264ConvertsLengthPrefixedSamplesAndRestoresParametersOnlyOnKeyFrames() throws {
        let sps = Data([0x67, 66, 0xc0, 31, 0x80])
        let pps = Data([0x68, 0x80])
        let prefix = Data([0, 0, 0, 1])
        func convert(_ sample: [UInt8], requireIDR: Bool = false) throws -> Data {
            try LiveH264AccessUnit.annexB(Data(sample), lengthSize: 4, sps: sps, pps: pps, requireIDR: requireIDR)
        }
        let key = try convert([0, 0, 0, 2, 0x65, 0x80], requireIDR: true)
        XCTAssertEqual(key, prefix + sps + prefix + pps + prefix + Data([0x65, 0x80]))
        let delta: [UInt8] = [0, 0, 0, 2, 0x41, 0x80]
        XCTAssertEqual(try convert(delta), prefix + Data([0x41, 0x80]))
        XCTAssertThrowsError(try convert(delta, requireIDR: true))
        XCTAssertThrowsError(try convert([0, 0, 0, 3, 0x41, 0x80]))
        XCTAssertThrowsError(try convert([0, 0, 0, 2, 0x7f, 0x80]))
        XCTAssertThrowsError(try convert([0, 0, 0, 2, 0x65, 0x80] + delta))
    }

    func testCompanionCaptionDelayTracksLateCorrectionsAndReply() {
        func line(_ index: Int, _ speaker: String, partial: Bool = false) -> VoiceCaption {
            VoiceCaption(id: String(index), messageId: "message", sessionId: "call", epoch: 1,
                         speaker: speaker, index: index, revision: 1, text: "text",
                         startMs: 10, endMs: 20, partial: partial)
        }
        var state = LiveVoiceState(sessionId: "call", epoch: 1)
        let draft = line(1, "user", partial: true)
        let final = line(1, "user")
        state.captions = [draft]
        XCTAssertNil(state.companionDelay(for: draft, after: nil))
        XCTAssertEqual(state.companionDelay(for: final, after: nil), 350)
        state.captions.append(line(2, "assistant"))
        XCTAssertEqual(state.companionDelay(for: draft, after: nil), 250)
        XCTAssertEqual(state.companionDelay(for: final, after: nil), 0)
        XCTAssertNil(state.companionDelay(for: final, after: 1))
        state.captions.append(line(3, "user"))
        XCTAssertNil(state.companionDelay(for: final, after: nil))
    }

    func testCompanionUsesOnlyNewCaptionsFromCurrentCallAndEpoch() {
        func caption(_ session: String, _ epoch: Int, _ index: Int) -> VoiceCaption {
            VoiceCaption(id: "\(session)-\(epoch)-\(index)", messageId: "message", sessionId: session,
                         epoch: epoch, speaker: "user", index: index, revision: 1,
                         text: "hello", startMs: 100, endMs: 200, partial: false)
        }
        var state = LiveVoiceState(sessionId: "live", epoch: 2)
        state.captions = [caption("live", 1, Int.max), caption("other", 2, Int.max)]
        XCTAssertNil(state.companionCaptionBoundary)
        XCTAssertTrue(state.acceptsCompanionCaption(caption("live", 2, 0), after: nil))
        state.captions.insert(caption("live", 2, 1), at: 0)
        let boundary = state.companionCaptionBoundary
        XCTAssertEqual(boundary, 1)
        XCTAssertFalse(state.acceptsCompanionCaption(caption("other", 2, 2), after: boundary))
        XCTAssertFalse(state.acceptsCompanionCaption(caption("live", 1, 2), after: boundary))
        XCTAssertFalse(state.acceptsCompanionCaption(caption("live", 2, 1), after: boundary))
        XCTAssertTrue(state.acceptsCompanionCaption(caption("live", 2, 2), after: boundary))
        XCTAssertFalse(state.acceptsCompanionCaption(caption("live", 2, Int.max), after: .max))
    }

    func testOnlyAnEstablishedLiveCallCanMinimizeDuringRecovery() {
        var state = LiveVoiceState()
        XCTAssertFalse(state.canMinimize)
        state.connection = .recovering
        XCTAssertFalse(state.canMinimize)
        state.sessionId = "established"
        XCTAssertTrue(state.canMinimize)
        state.connection = .active
        XCTAssertTrue(state.canMinimize)
        state.connection = .closing
        XCTAssertFalse(state.canMinimize)
        state.connection = .closed
        XCTAssertFalse(state.canMinimize)
    }

    /// The opt-in fixture supplies a synthetic microphone clip and authorizes two disposable chats.
    func testAdaptiveIdentityVoiceInRegularAndFreshChats() async throws {
        #if targetEnvironment(simulator)
        try await exerciseVoice(briefing: false)
        #else
        throw XCTSkip("Requires an isolated iOS Simulator")
        #endif
    }

    func testActivityBriefingVoiceInRegularAndFreshChats() async throws {
        #if targetEnvironment(simulator)
        try await exerciseVoice(briefing: true)
        #else
        throw XCTSkip("Requires an isolated iOS Simulator")
        #endif
    }

    #if targetEnvironment(simulator)
    private func exerciseVoice(briefing: Bool) async throws {
        let env = ProcessInfo.processInfo.environment
        let key = briefing ? "GAIA_CONTINUITY_VOICE_PORT" : "GAIA_IDENTITY_VOICE_PORT"
        guard let rawPort = env[key], let port = UInt16(rawPort) else {
            throw XCTSkip("Requires a disposable managed voice backend on loopback")
        }
        let startedAt = Date()
        let fixture = try await IdentityVoiceFixture.load(port: port)
        let marker = briefing ? try XCTUnwrap(fixture.expectedActivity) : nil
        if let marker { XCTAssertFalse(marker.isEmpty) }
        XCTAssertNotEqual(fixture.fresh, fixture.regular)
        for conversation in [fixture.fresh, fixture.regular] {
            let fresh = conversation == fixture.fresh
            let socket = LiveVoiceSocket()
            let receiver = VoiceIdentityReceiver(conversation: conversation)
            var request = URLRequest(url: try XCTUnwrap(URL(string: "ws://127.0.0.1:\(port)/live")))
            request.setValue("Bearer simulator-fixture", forHTTPHeaderField: "Authorization")
            try await socket.open(request: request, onEvent: { await receiver.receive($0) },
                                  onFailure: { await receiver.fail($0) })
            do {
                try await socket.send(receiver.configure(fixture.model, briefing: briefing, fresh: fresh))
                try await receiver.waitForReady()
                try await socket.send(receiver.unmute())
                var complete = false
                // Silence after the speech lets turn detection finish without disconnecting the microphone.
                let silence = Data(repeating: 0, count: 960)
                for offset in stride(from: 0, to: fixture.pcm.count + 48_000 * 45, by: 960) {
                    let input = offset < fixture.pcm.count
                        ? fixture.pcm.subdata(in: offset..<min(offset + 960, fixture.pcm.count)) : silence
                    try await socket.send(receiver.frame(input, offset: offset), binary: true)
                    try await Task.sleep(for: .milliseconds(20))
                    if offset >= fixture.pcm.count, try await receiver.receivedReply() {
                        if let marker {
                            // A greeting can arrive before the delegated result. Allow a full turn
                            // to settle in the Fresh session before checking for leaked content.
                            if fresh && offset < fixture.pcm.count + 48_000 * 10 { continue }
                            if !fresh, await !receiver.heard(marker) { continue }
                        }
                        complete = true
                        break
                    }
                }
                XCTAssertTrue(complete, "Expected a spoken reply and a caller transcript")
                try await socket.send(receiver.end())
                try await receiver.waitForClose()
                if let marker {
                    let heard = await receiver.heard(marker)
                    XCTAssertEqual(heard, !fresh, "Only the regular chat may include the private assignment.")
                }
            } catch {
                await socket.close()
                throw error
            }
            await socket.close()
        }
        if !briefing { try await fixture.verifyJournal(port: port, startedAt: startedAt) }
    }
    #endif

    func testPlaybackRetriesOnlyUntilSpaceIsAvailable() async throws {
        var attempts = 0
        let accepted = try await LivePlaybackAdmission.submit {
            attempts += 1
            return attempts == 1 ? .busy : .accepted
        }
        XCTAssertTrue(accepted)
        XCTAssertEqual(attempts, 2)
        XCTAssertEqual(LivePlaybackAdmission.maximumSamples, 24_000)
    }

    func testPlaybackClearDuringWaitDiscardsPendingFrame() async throws {
        var attempts = 0
        let accepted = try await LivePlaybackAdmission.submit {
            attempts += 1
            return attempts == 1 ? .busy : .invalidated
        }
        XCTAssertFalse(accepted)
        XCTAssertEqual(attempts, 2)
    }

    func testPlaybackStalledDeviceStillRecovers() async throws {
        do {
            _ = try await LivePlaybackAdmission.submit { .busy }
            XCTFail("A permanently full device queue must trigger normal voice recovery")
        } catch {
            XCTAssertEqual(error as? VoiceProtocolError, .overloaded)
        }
    }

    func testReturnedConfirmationFinishesNativePlayback() async throws {
        #if targetEnvironment(simulator)
        guard let raw = ProcessInfo.processInfo.environment["GAIA_MEMORY_UI_PORT"], let port = UInt16(raw) else {
            throw XCTSkip("Requires the loopback voice confirmation fixture")
        }
        let url = try XCTUnwrap(URL(string: "http://127.0.0.1:\(port)/fixture/confirmation.pcm"))
        let (pcm, response) = try await URLSession.shared.data(from: url)
        XCTAssertEqual((response as? HTTPURLResponse)?.statusCode, 200)
        XCTAssertGreaterThan(pcm.count, 48_000)
        let audio = LiveVoiceAudio()
        _ = try await audio.start(muted: true) { _ in /* This fixture does not observe the callback. */ }
        do {
            for offset in stride(from: 0, to: pcm.count, by: 1920) {
                let accepted = try await audio.play(pcm.subdata(in: offset..<min(offset + 1920, pcm.count)))
                XCTAssertTrue(accepted)
                try await Task.sleep(nanoseconds: 35_000_000)
            }
            for _ in 0..<120 where audio.position().playedSamples < pcm.count / 2 {
                try await Task.sleep(nanoseconds: 50_000_000)
            }
            XCTAssertEqual(audio.position().playedSamples, pcm.count / 2)
            XCTAssertEqual(audio.position().discardedSamples, 0)
        } catch {
            await audio.stop().value
            throw error
        }
        await audio.stop().value
        #else
        throw XCTSkip("This fixture runs only on an isolated iOS Simulator")
        #endif
    }
    func testStandaloneCallPersistsExplicitDelegationChoiceAndTaskSettings() async throws {
        for enabled in [false, true] {
            let service = VoiceConversationFixture()
            let configuration = try standaloneConfiguration(delegation: DelegationSettings(enabled: enabled))
            let chat = try await configuration.resolveConversation(using: service)
            XCTAssertEqual(service.created.count, 1)
            XCTAssertTrue(service.fetched.isEmpty)
            XCTAssertEqual(chat.delegation?.enabled, enabled)
            XCTAssertEqual(chat.model, "openai/gpt-6.1-sol")
            XCTAssertEqual(chat.instructions, "Keep replies concise.")
            XCTAssertNil(chat.assistantId)
        }
    }

    func testLiveTeamUsesAssistantPresetAndExplicitOffWins() async throws {
        let fixture = VoiceConversationFixture()
        let team = DelegationSettings(enabled: true, mode: "team", teamId: "research")
        let configuration = try standaloneConfiguration(delegation: team)
        let saved = try await configuration.resolveConversation(using: fixture)
        XCTAssertEqual(saved.delegation, team)
        let inherited = Chat(id: "chat", title: "Chat", model: "model", assistantId: "assistant")
        let expected = await configuration.effectiveDelegation(for: inherited, assistants: fixture)
        XCTAssertEqual(expected, team)
        let off = Chat(id: "chat", title: "Chat", model: "model", assistantId: "assistant",
                       delegation: DelegationSettings(enabled: false))
        let explicit = await configuration.effectiveDelegation(for: off, assistants: fixture)
        XCTAssertEqual(explicit?.enabled, false)
    }

    func testInlineCallKeepsExistingConversationDelegationEvenWithDifferentSetupChoice() async throws {
        let service = VoiceConversationFixture()
        service.existing = Chat(id: "existing", title: "Existing", model: "chat-model",
                                assistantId: "assistant", delegation: DelegationSettings(enabled: false))
        var configuration = try standaloneConfiguration(delegation: DelegationSettings(enabled: true))
        configuration = VoiceCallConfiguration(model: configuration.model, voice: configuration.voice,
            conversationId: "existing", reasoningModel: configuration.reasoningModel,
            instructions: configuration.instructions, delegation: configuration.delegation)
        let chat = try await configuration.resolveConversation(using: service)
        XCTAssertEqual(service.fetched, ["existing"])
        XCTAssertTrue(service.created.isEmpty)
        XCTAssertEqual(chat.delegation?.enabled, false)
        XCTAssertEqual(chat.assistantId, "assistant")
        XCTAssertEqual(chat.model, "chat-model")
    }

    func testUnspecifiedCallDelegationPreservesServerDefaultAndCreationFailurePropagates() async throws {
        let service = VoiceConversationFixture()
        let configuration = try standaloneConfiguration(delegation: nil)
        let chat = try await configuration.resolveConversation(using: service)
        XCTAssertNil(chat.delegation)
        service.failCreation = true
        do {
            _ = try await configuration.resolveConversation(using: service)
            XCTFail("Creation failure must stop setup instead of starting an unconfigured call")
        } catch {
            XCTAssertEqual((error as? URLError)?.code, .cannotConnectToHost)
        }
    }

    private func standaloneConfiguration(delegation: DelegationSettings?) throws -> VoiceCallConfiguration {
        let json = #"{"id":"openai:gpt-live-1","displayName":"GPT Live 1","provider":"openai","providerModel":"gpt-live-1","runtime":"live","protocolVersion":1,"websocketRoute":"/live","voices":[{"id":"marin","displayName":"Marin"}],"defaultVoice":"marin","audio":{"encoding":"pcm16le","sampleRate":24000,"channels":1},"capabilities":{"continuousAudio":true,"delegatedWork":true,"textContext":true,"assistantRecording":true,"fullCallRecording":false},"availability":{"configured":true,"access":"unverified"}}"#
        let model = try JSONDecoder().decode(VoiceModel.self, from: Data(json.utf8))
        return VoiceCallConfiguration(model: model, voice: "marin", conversationId: nil,
            reasoningModel: "openai/gpt-6.1-sol", instructions: "Keep replies concise.", delegation: delegation)
    }

    func testEstablishedRoomLossKeepsRtcAndOnlyStartupCanUseAdvertisedFallback() {
        let enabled = VoiceAppTransports(supported: ["websocket", "webrtc"], preferred: "webrtc", websocketFallbackEnabled: true)
        XCTAssertFalse(enabled.permitsFallback(startupFailure: false))
        XCTAssertTrue(enabled.permitsFallback(startupFailure: true))
        XCTAssertFalse(VoiceAppTransports(supported: ["webrtc"], preferred: "webrtc", websocketFallbackEnabled: true).permitsFallback(startupFailure: true))
        XCTAssertFalse(VoiceAppTransports(supported: ["websocket", "webrtc"], preferred: "webrtc", websocketFallbackEnabled: false).permitsFallback(startupFailure: true))
    }

    func testRecoveryWaitsForAnUnexpiredOwnerEvenWhenTheSessionIsDisconnected() throws {
        let session = try recoverySession(status: "disconnected", lease: 2_000)
        XCTAssertEqual(session.recoveryAdmission(sessionId: "call", conversationId: "chat", modelId: "openai:gpt-live-1", voice: "marin", nowMs: 1_000), .waiting)
        XCTAssertEqual(session.recoveryAdmission(sessionId: "call", conversationId: "chat", modelId: "openai:gpt-live-1", voice: "marin", nowMs: 2_000), .available)
    }

    func testRecoveryRejectsEndedOrMismatchedSessionInsteadOfCreatingAnotherCall() throws {
        for status in ["connecting", "active", "closing", "disconnected", "closed"] {
            let session = try recoverySession(status: status, lease: 0)
            XCTAssertEqual(session.recoveryAdmission(sessionId: "call", conversationId: "chat", modelId: "openai:gpt-live-1", voice: "marin", nowMs: 1_000), status == "closed" ? .unavailable : .available)
            XCTAssertEqual(session.recoveryAdmission(sessionId: "other", conversationId: "chat", modelId: "openai:gpt-live-1", voice: "marin", nowMs: 1_000), .unavailable)
            XCTAssertEqual(session.recoveryAdmission(sessionId: "call", conversationId: "other", modelId: "openai:gpt-live-1", voice: "marin", nowMs: 1_000), .unavailable)
            XCTAssertEqual(session.recoveryAdmission(sessionId: "call", conversationId: "chat", modelId: "other", voice: "marin", nowMs: 1_000), .unavailable)
            XCTAssertEqual(session.recoveryAdmission(sessionId: "call", conversationId: "chat", modelId: "openai:gpt-live-1", voice: "other", nowMs: 1_000), .unavailable)
        }
    }

    func testOlderSnapshotsWithoutLeaseRemainDecodable() throws {
        let session = try recoverySession(status: "disconnected", lease: nil)
        XCTAssertNil(session.leaseExpiresAt)
        XCTAssertEqual(session.recoveryAdmission(sessionId: "call", conversationId: "chat", modelId: "openai:gpt-live-1", voice: "marin", nowMs: 1_000), .available)
    }

    private func recoverySession(status: String, lease: Double?) throws -> VoiceSessionSnapshot.Session {
        let owner = lease.map { ",\"leaseExpiresAt\":\($0)" } ?? ""
        let payload = Data(#"{"sessionId":"call","conversationId":"chat","modelId":"openai:gpt-live-1","voice":"marin","epoch":2,"generation":2,"status":"\#(status)","usageComplete":false,"recordingStatus":"off"\#(owner)}"#.utf8)
        return try JSONDecoder().decode(VoiceSessionSnapshot.Session.self, from: payload)
    }

    func testCallHistoryDecodesAudioOnlySessionsWithoutInventingCaptionEntries() throws {
        let payload = Data(#"{"sessions":[{"sessionId":"silent","conversationId":"chat","modelId":"openai:gpt-live-1","voice":"marin","status":"closed","startedAt":1789110000123,"updatedAt":1789110001123,"recordingStatus":"available"}],"nextCursor":"silent"}"#.utf8)
        let page = try JSONDecoder().decode(VoiceSessionPage.self, from: payload)
        XCTAssertEqual(page.sessions.first?.id, "silent")
        XCTAssertEqual(page.sessions.first?.startedAt, 1789110000123)
        XCTAssertEqual(page.nextCursor, "silent")
        let empty = try JSONDecoder().decode(VoiceSessionPage.self, from: Data(#"{"sessions":[]}"#.utf8))
        XCTAssertNil(empty.nextCursor)
    }

    func testImageInputCarriesMediaIdentityAndCommandCorrelationWithoutImageBytes() throws {
        var codec = LiveVoiceProtocol()
        _ = try codec.accept(event("voice.session.ready", sequence: 1))
        let bytes = try codec.command("voice.input.text", payload: [
            "text": .string("Read the image"), "imageMediaIds": .array([.string("gaia-media")])
        ], id: "image-command")
        let command = try JSONDecoder().decode([String: JSONValue].self, from: bytes)
        XCTAssertEqual(command["payload"]?.objectValue?["imageMediaIds"], .array([.string("gaia-media")]))
        XCTAssertEqual(command["id"], .string("image-command"))
        XCTAssertEqual(command["epoch"], .number(1))
        XCTAssertFalse(String(decoding: bytes, as: UTF8.self).contains("data:image"))
    }

    func testMutedTicksSkipSlowWriterAndResumeWithoutReplayingSilence() throws {
        let input = LiveMicrophoneBuffer()
        input.start(muted: true)
        XCTAssertNil(input.token, "A muted tap should skip capture and conversion")
        // A 400 ms stall produces ten ticks, more than the four-frame queue.
        for tick in 1...10 {
            let time = Double(tick * 40)
            let packet = LiveAudioPacket(chunk: try XCTUnwrap(input.takePacket()), capturedAtMs: time)
            XCTAssertTrue(packet.chunk.muted)
            XCTAssertFalse(try packet.shouldSend(elapsedMs: time, writerBusy: true))
            XCTAssertFalse(try packet.shouldSend(elapsedMs: time + 161, writerBusy: false))
        }
        let resumed = LiveAudioPacket(chunk: try XCTUnwrap(input.takePacket()), capturedAtMs: 440)
        XCTAssertTrue(try resumed.shouldSend(elapsedMs: 440, writerBusy: false))
        XCTAssertEqual(resumed.chunk.pcm, Data(repeating: 0, count: 1_920))

        input.setMuted(false)
        let empty = try XCTUnwrap(input.takePacket())
        XCTAssertFalse(empty.muted, "A gap in active capture is not a muted heartbeat")
        let speech = Data(repeating: 7, count: 1_920)
        try input.append(speech, token: XCTUnwrap(input.token), level: 0.5)
        let packet = LiveAudioPacket(chunk: try XCTUnwrap(input.takePacket()), capturedAtMs: 480)
        XCTAssertEqual(packet.chunk.pcm, speech)
        XCTAssertTrue(try packet.shouldSend(elapsedMs: 640, writerBusy: true))
        XCTAssertThrowsError(try packet.shouldSend(elapsedMs: 641, writerBusy: false)) { error in
            XCTAssertEqual(error as? VoiceProtocolError, .overloaded)
        }
    }

    func testLocalMuteDiscardsBufferedAndLateMicrophoneData() throws {
        let input = LiveMicrophoneBuffer()
        input.start(muted: false)
        let old = try XCTUnwrap(input.token)
        try input.append(Data(repeating: 7, count: 1_920), token: old, level: 1)
        input.setMuted(true)
        try input.append(Data(repeating: 9, count: 1_920), token: old, level: 1)
        XCTAssertEqual(input.takeChunk(), Data(repeating: 0, count: 1_920))
        XCTAssertEqual(input.inputLevel, 0)
        input.setMuted(false)
        try input.append(Data(repeating: 9, count: 1_920), token: old, level: 1)
        XCTAssertEqual(input.takeChunk(), Data(repeating: 0, count: 1_920))
        try input.append(Data(repeating: 3, count: 1_920), token: XCTUnwrap(input.token), level: 1)
        XCTAssertEqual(input.takeChunk(), Data(repeating: 3, count: 1_920))
        input.stop()
        XCTAssertNil(input.takeChunk())
    }

    func testNativeTapBatchAndPacingRemainderStayWithinCaptureBound() throws {
        let input = LiveMicrophoneBuffer()
        input.start(muted: false)
        let token = try XCTUnwrap(input.token)
        // Actual failing simulator batch: 1,472 queued samples plus 2,464 converted samples.
        let remainder = Data(repeating: 7, count: 2_944)
        let nativeTap = Data(repeating: 9, count: 4_928)
        try input.append(remainder, token: token, level: 0.5)
        try input.append(nativeTap, token: token, level: 0.5)
        var delivered = Data()
        for _ in 0..<4 { delivered.append(try XCTUnwrap(input.takeChunk())) }
        XCTAssertEqual(delivered, (remainder + nativeTap).prefix(7_680))
        XCTAssertEqual(input.inputLevel, 0.5)
        input.setMuted(true)
        XCTAssertEqual(input.takeChunk(), Data(repeating: 0, count: 1_920))
    }

    func testMicrophoneBacklogRemainsBounded() throws {
        let input = LiveMicrophoneBuffer()
        input.start(muted: false)
        let token = try XCTUnwrap(input.token)
        try input.append(Data(repeating: 0, count: 9_600), token: token, level: 0)
        XCTAssertThrowsError(try input.append(Data([0, 0]), token: token, level: 0))
        XCTAssertEqual(input.takeChunk(), Data(repeating: 0, count: 1_920))
    }

    func testSharedAudioFrameGoldenAndCompleteSamples() throws {
        let frame = VoiceAudioFrame(sequence: 7, sampleOffset: 960, capturedAtMs: 40, pcm: Data([0, 128, 255, 127]))
        let bytes = try frame.encoded()
        XCTAssertEqual(bytes.map { String(format: "%02x", $0) }.joined(),
            "4741495601002000070000000000000000008e400000000000004440040000000080ff7f")
        XCTAssertEqual(try VoiceAudioFrame.decode(bytes), frame)
        XCTAssertThrowsError(try VoiceAudioFrame(sequence: 0, sampleOffset: 0, capturedAtMs: 0, pcm: Data([1])).encoded())
        XCTAssertThrowsError(try VoiceAudioFrame(sequence: 0, sampleOffset: 0, capturedAtMs: .nan, pcm: Data([0, 0])).encoded())
        var malformed = bytes
        malformed[5] = 1
        XCTAssertThrowsError(try VoiceAudioFrame.decode(malformed))
        XCTAssertThrowsError(try VoiceAudioFrame.decode(Data(bytes.dropLast())))
    }

    func testStartupRequiresReadyAndFencesOldConnections() throws {
        var codec = LiveVoiceProtocol()
        XCTAssertNil(try codec.accept(event("voice.audio.delta", sequence: 0)))
        XCTAssertThrowsError(try codec.audio(Data([0, 0]), capturedAtMs: 0))
        XCTAssertNotNil(try codec.accept(event("voice.session.ready", sequence: 1)))
        XCTAssertNil(try codec.accept(event("voice.session.ready", sequence: 2)))
        XCTAssertNil(try codec.accept(event("voice.audio.delta", sequence: 3, generation: 2)))
        XCTAssertNotNil(try codec.accept(event("voice.audio.delta", sequence: 3)))
        XCTAssertNil(try codec.accept(event("voice.audio.delta", sequence: 3)))
        XCTAssertNotNil(try codec.accept(event("future.extension", sequence: 4)))
        XCTAssertThrowsError(try codec.accept(event("voice.audio.delta", sequence: 5, version: 2)))
    }

    func testNestedPayloadCommandCorrelationAndAudioOffsets() throws {
        var codec = LiveVoiceProtocol()
        _ = try codec.accept(event("voice.session.ready", sequence: 1))
        let accepted = try XCTUnwrap(codec.accept(event("voice.command.accepted", sequence: 2,
            commandId: "typed-1", payload: ["accepted": .bool(true)])))
        XCTAssertEqual(accepted.commandId, "typed-1")
        XCTAssertEqual(accepted.payload["accepted"], .bool(true))
        let command = try JSONDecoder().decode([String: JSONValue].self,
            from: codec.command("voice.input.text", payload: ["text": .string("hello")], id: "typed-1"))
        XCTAssertEqual(command["id"], .string("typed-1"))
        XCTAssertEqual(command["sessionId"], .string("session"))
        XCTAssertEqual(command["payload"]?.objectValue?["text"], .string("hello"))
        let first = try VoiceAudioFrame.decode(codec.audio(Data(repeating: 0, count: 1_920), capturedAtMs: 0))
        let second = try VoiceAudioFrame.decode(codec.audio(Data(repeating: 0, count: 1_920), capturedAtMs: 40))
        XCTAssertEqual(first.sampleOffset, 0)
        XCTAssertEqual(second.sampleOffset, 960)
        XCTAssertEqual(second.sequence, 1)
        XCTAssertThrowsError(try codec.command("voice.input.text", payload: ["text": .string(String(repeating: "\n", count: 12_000))]))
    }

    func testPreviewCaptionsAreTransientIndependentAndNeverAuthorizeSpeech() throws {
        var state = LiveVoiceState(connection: .active, sessionId: "s", conversationId: "c", epoch: 2, generation: 1)
        func preview(_ id: String, _ speaker: String, _ text: String, generation: Int = 1) -> LiveVoiceEnvelope {
            LiveVoiceEnvelope(version: 1, type: "voice.caption.preview", sessionId: "s", conversationId: "c",
                              epoch: 2, generation: generation, sequence: 1, commandId: nil,
                              payload: ["id": .string(id), "speaker": .string(speaker), "text": .string(text)])
        }

        XCTAssertNil(try LiveVoiceProjection.apply(preview("1", "user", "go"), to: &state))
        XCTAssertNil(try LiveVoiceProjection.apply(preview("2", "assistant", "I"), to: &state))
        try LiveVoiceProjection.apply(preview("1", "user", "go on"), to: &state)
        XCTAssertEqual(state.currentCameraCaption?.text, "go on")
        try LiveVoiceProjection.apply(preview("3", "assistant", "I hear you"), to: &state)
        XCTAssertEqual(state.currentCameraCaption?.text, "I hear you")
        try LiveVoiceProjection.apply(preview("2", "assistant", ""), to: &state)
        try LiveVoiceProjection.apply(preview("3", "assistant", "", generation: 2), to: &state)
        try LiveVoiceProjection.apply(preview("4", "system", "invalid"), to: &state)
        XCTAssertEqual(state.captionRows.map(\.text), ["go on", "I hear you"])
        XCTAssertEqual(state.rollingCaptions.map(\.text), ["go on", "I hear you"])
        XCTAssertTrue(state.captionRows.allSatisfy(\.isPreview))
        XCTAssertTrue(state.captions.isEmpty)
        XCTAssertNil(state.companionCaptionBoundary)

        try LiveVoiceProjection.apply(preview("1", "user", ""), to: &state)
        let final = VoiceCaption(id: "line", messageId: "m", sessionId: "s", epoch: 2, speaker: "user",
                                 index: 0, revision: 1, text: "Go on.", startMs: 10, endMs: 30, partial: false)
        let saved = try JSONDecoder().decode(JSONValue.self, from: JSONEncoder().encode(final))
        let event = LiveVoiceEnvelope(version: 1, type: "conversation.entry.added", sessionId: "s", conversationId: "c",
                                      epoch: 2, generation: 1, sequence: 2, commandId: nil, payload: ["entry": saved])
        XCTAssertEqual(try LiveVoiceProjection.apply(event, to: &state)?.id, "line")
        XCTAssertEqual(state.captionRows.map(\.text), ["Go on.", "I hear you"])
        XCTAssertEqual(state.rollingCaptions.map(\.text), ["Go on.", "I hear you"])

        state.connection = .recovering
        try LiveVoiceProjection.apply(preview("late", "assistant", "late"), to: &state)
        state.connection = .active
        XCTAssertEqual(state.captionRows.map(\.text), ["Go on."])
    }

    func testForeignAndRetargetedCaptionUpdatesNeverDriveSpeech() throws {
        var state = LiveVoiceState(sessionId: "s", conversationId: "c", epoch: 2, generation: 1)
        func entry(_ session: String, _ speaker: String, _ revision: Int, epoch: Int = 2) throws -> LiveVoiceEnvelope {
            let caption = VoiceCaption(id: "line", messageId: "m", sessionId: session, epoch: epoch, speaker: speaker,
                                       index: 0, revision: revision, text: "go on", startMs: 10, endMs: 30, partial: true)
            let data = try JSONDecoder().decode(JSONValue.self, from: JSONEncoder().encode(caption))
            return LiveVoiceEnvelope(version: 1, type: "conversation.entry.updated", sessionId: "s", conversationId: "c",
                                     epoch: 2, generation: 1, sequence: revision, commandId: nil, payload: ["entry": data])
        }
        XCTAssertNotNil(try LiveVoiceProjection.apply(entry("s", "assistant", 1), to: &state))
        XCTAssertNil(try LiveVoiceProjection.apply(entry("other", "assistant", 2), to: &state))
        XCTAssertNil(try LiveVoiceProjection.apply(entry("s", "assistant", 3, epoch: 1), to: &state))
        XCTAssertNil(try LiveVoiceProjection.apply(entry("s", "user", 4), to: &state))
        XCTAssertEqual(state.captions.map(\.revision), [1])
    }

    func testCaptionRevisionsKeepOverlapAndStableRows() {
        func caption(_ id: String, _ speaker: String, _ index: Int, _ revision: Int, _ text: String) -> VoiceCaption {
            VoiceCaption(id: id, messageId: "message-\(id)", sessionId: "session", epoch: 1, speaker: speaker,
                index: index, revision: revision, text: text, startMs: 100, endMs: 300, partial: true)
        }
        let input = caption("user", "user", 0, 1, " wait")
        let output = caption("assistant", "assistant", 1, 1, "Hello")
        let revised = caption("user", "user", 0, 3, " wait  please")
        let result = VoiceCaption.merge([input, output], [revised, input])
        XCTAssertEqual(result.map(\.id), ["user", "assistant"])
        XCTAssertEqual(result.map(\.text), [" wait  please", "Hello"])
        XCTAssertEqual(result[0].messageId, input.messageId)
    }

    func testCaptionReplayAndSnapshotDoNotDuplicateCanonicalEntries() throws {
        func event(_ id: String, revision: Int, index: Int, text: String) throws -> LiveVoiceEnvelope {
            let entry = VoiceCaption(id: id, messageId: "message-\(id)", sessionId: "session", epoch: 1,
                speaker: "assistant", index: index, revision: revision, text: text,
                startMs: Double(index * 5_000), endMs: Double(index * 5_000 + 1_000), partial: false)
            let payload = try JSONDecoder().decode(JSONValue.self, from: JSONEncoder().encode(entry))
            let data = try JSONEncoder().encode(JSONValue.object([
                "version": .number(1), "type": .string("conversation.entry.updated"),
                "sessionId": .string("session"), "epoch": .number(1), "generation": .number(1),
                "sequence": .number(Double(revision)), "payload": .object(["entry": payload])
            ]))
            return try JSONDecoder().decode(LiveVoiceEnvelope.self, from: data)
        }
        var state = LiveVoiceState()
        state.sessionId = "session"
        let first = try event("first", revision: 2, index: 0, text: "Copper lantern ready.")
        XCTAssertEqual(try LiveVoiceProjection.apply(first, to: &state)?.id, "first")
        XCTAssertNil(try LiveVoiceProjection.apply(first, to: &state), "Replays must not authorize speech twice")
        // Equal words from a distinct backend entry must not be silently discarded.
        try LiveVoiceProjection.apply(event("second", revision: 3, index: 1, text: "Copper lantern ready."), to: &state)
        let saved = state.captions
        try LiveVoiceProjection.apply(event("first", revision: 1, index: 0, text: "Copper"), to: &state)
        let entries = try JSONDecoder().decode(JSONValue.self, from: JSONEncoder().encode(saved))
        let snapshotData = try JSONEncoder().encode(JSONValue.object([
            "session": .object(["sessionId": .string("session"), "conversationId": .string("chat"),
                "modelId": .string("openai:gpt-live-1"), "voice": .string("marin"),
                "epoch": .number(1), "generation": .number(1), "status": .string("closed"),
                "usageComplete": .bool(true), "recordingStatus": .string("ready")]),
            "entries": entries, "recordings": .array([]), "tasks": .array([])
        ]))
        let snapshot = try JSONDecoder().decode(VoiceSessionSnapshot.self, from: snapshotData)
        LiveVoiceProjection.restore(snapshot, recordings: [], to: &state)
        LiveVoiceProjection.restore(snapshot, recordings: [], to: &state)
        XCTAssertEqual(state.captions.map(\.id), ["first", "second"])
        XCTAssertEqual(state.captions.map(\.text), ["Copper lantern ready.", "Copper lantern ready."])
        XCTAssertEqual(state.captions.map(\.revision), [2, 3])
    }

    func testVoiceCatalogDistinguishesUnavailableModelsFromPendingAndFailedLoads() {
        let voice = RealtimeVoiceInfo(id: "marin", displayName: "Marin", type: nil, tone: nil, description: nil)
        let models = VoiceModel.legacy(RealtimeProviderInfo(
            name: "openai", enabled: true, defaultModel: "realtime", models: ["realtime"],
            defaultVoice: voice.id, voices: [voice]
        ))
        let available = VoiceModelCatalog.loaded(models)
        XCTAssertFalse(available.models.isEmpty)
        XCTAssertNil(available.unavailableReason)
        XCTAssertTrue(VoiceModelCatalog.loading.isLoading)
        XCTAssertNil(VoiceModelCatalog.loading.unavailableReason)
        XCTAssertTrue(VoiceModelCatalog.loading.models.isEmpty)
        XCTAssertTrue(VoiceModelCatalog.failed.models.isEmpty)
        XCTAssertNotNil(VoiceModelCatalog.failed.unavailableReason)
        XCTAssertNotNil(VoiceModelCatalog.loaded([]).unavailableReason)
        XCTAssertNotEqual(VoiceModelCatalog.failed.unavailableReason, VoiceModelCatalog.loaded([]).unavailableReason)
    }

    func testCallPolicyIgnoresOtherChatsAndOlderEventsAndRevalidatesOnRecovery() {
        func chat(_ id: String = "a", version: Int = 4, fresh: Bool? = false,
                  updates: WorkUpdates? = .inherit) -> Chat {
            Chat(id: id, title: "Call", model: "model", summaryVersion: version, fresh: fresh, workUpdates: updates)
        }
        let policy = VoiceConversationPolicy(chat())
        XCTAssertFalse(policy.changed(in: chat("b", fresh: true)))
        XCTAssertFalse(policy.changed(in: chat(version: 3, fresh: true)))
        XCTAssertFalse(policy.changed(in: chat(fresh: nil, updates: nil)))
        XCTAssertTrue(policy.changed(in: chat(fresh: true)))
        XCTAssertTrue(policy.changed(in: chat(updates: .onRequest)))
        XCTAssertTrue(policy.canResume(chat(version: 5)))
        XCTAssertFalse(policy.canResume(chat(fresh: nil)))
        XCTAssertFalse(policy.canResume(chat(updates: .onRequest)))
        XCTAssertFalse(policy.canResume(chat("b")))
    }

    func testMuseToolHandlingUsesAdvertisedModesAndPreservesRecovery() throws {
        let json = #"""
        {
            "id":"meta:muse-realtime-voice-1.0", "displayName":"Muse Realtime Voice", "provider":"meta",
            "providerModel":"muse-realtime-voice-1.0", "runtime":"live", "protocolVersion":1, "websocketRoute":"/live",
            "voices":[{"id":"jade","displayName":"Jade · English (US)","tone":"Rounded, smooth"}], "defaultVoice":"jade",
            "audio":{"encoding":"pcm16le","sampleRate":24000,"channels":1},
            "capabilities":{"continuousAudio":true,"delegatedWork":true,"textContext":true,
                            "assistantRecording":true,"fullCallRecording":false,"delegationModes":["client","responses"]},
            "availability":{"configured":true,"access":"unverified"}
        }
        """#
        func decode(_ input: String) throws -> VoiceModel {
            try JSONDecoder().decode(VoiceModel.self, from: Data(input.utf8))
        }
        let muse = try decode(json)
        XCTAssertEqual(muse.callLabel, "Muse Realtime Voice · Meta")
        XCTAssertFalse(muse.supportsCamera)
        XCTAssertEqual(muse.matchingVoices("ENGLISH").first?.id, "jade")
        XCTAssertEqual(muse.matchingVoices(" smooth ").first?.id, "jade")
        XCTAssertTrue(muse.matchingVoices("unknown").isEmpty)
        XCTAssertEqual(muse.toolHandlingModes, [.client, .responses])

        for choice in LiveToolHandling.allCases {
            for recover in [nil, "session"] as [String?] {
                let data = try LiveVoiceProtocol().configure(model: muse, conversationId: "chat", voice: "jade",
                    recoverSessionId: recover, toolHandling: choice)
                let request = try JSONDecoder().decode([String: JSONValue].self, from: data)
                let expected: JSONValue? = recover == nil && choice != .automatic ? .string(choice.rawValue) : nil
                XCTAssertEqual(request["payload"]?.objectValue?["delegationMode"], expected)
            }
        }

        let single = try decode(json.replacingOccurrences(of: #""client","responses""#, with: #""client""#))
        XCTAssertEqual(single.delegationMode(for: .responses), "client")
        let unavailable = try decode(json.replacingOccurrences(of: #""delegatedWork":true"#, with: #""delegatedWork":false"#))
        XCTAssertNil(unavailable.delegationMode(for: .client))
    }

    func testManagedAzureModelUsesCatalogIdentityAndHonorsRefreshedAccess() throws {
        let json = #"""
        {
            "id":"azure:gpt-live-1.1", "displayName":"GPT Live 1.1", "provider":"azure",
            "providerModel":"gpt-live-1.1", "runtime":"live", "protocolVersion":1, "websocketRoute":"/live",
            "voices":[{"id":"marin","displayName":"Marin"}], "defaultVoice":"marin",
            "audio":{"encoding":"pcm16le","sampleRate":24000,"channels":1},
            "capabilities":{"continuousAudio":true,"delegatedWork":true,"textContext":true,
                            "assistantRecording":true,"fullCallRecording":false},
            "availability":{"configured":true,"access":"unverified"}
        }
        """#
        func decode(_ source: String) throws -> VoiceModel {
            try JSONDecoder().decode(VoiceModel.self, from: Data(source.utf8))
        }
        func select(_ models: [VoiceModel], retaining id: String = "") -> VoiceModel? {
            VoiceModel.selectedForCall(in: models, retaining: id, provider: "openai", legacyModel: nil)
        }
        let azure = try decode(json)
        let model = try XCTUnwrap(select([azure]))
        XCTAssertEqual(model.callLabel, "GPT Live 1.1 · Azure")
        let branded = try decode(json.replacingOccurrences(of: "GPT Live 1.1", with: "GPT Live 1.1 (Azure)"))
        XCTAssertEqual(branded.callLabel, "GPT Live 1.1 (Azure)")
        XCTAssertTrue(model.isLive)
        XCTAssertEqual(model.callVoice(preferred: "removed"), "marin")
        let data = try LiveVoiceProtocol().configure(
            model: model, conversationId: "chat", voice: "marin", recoverSessionId: nil,
            toolNames: ActivityCallPolicy.selected(["find_work", "search"], fresh: true)
        )
        let request = try JSONDecoder().decode([String: JSONValue].self, from: data)
        XCTAssertEqual(request["payload"]?.objectValue?["modelId"], .string("azure:gpt-live-1.1"))
        XCTAssertEqual(request["payload"]?.objectValue?["tools"], .array([.object(["name": .string("search")])]))
        XCTAssertNil(request["payload"]?.objectValue?["delegationMode"])
        XCTAssertFalse(azure.supportsCamera)

        let openAI = try decode(json.replacingOccurrences(of: "azure", with: "openai"))
        func liveChoice(_ models: [VoiceModel], retaining id: String = "") -> VoiceModel? {
            VoiceModel.selectedForCall(in: models, retaining: id, provider: "openai", legacyModel: nil,
                                       preferredLive: azure.id)
        }
        XCTAssertEqual(liveChoice([openAI, azure])?.id, azure.id)
        XCTAssertEqual(liveChoice([openAI, azure], retaining: openAI.id)?.id, openAI.id)
        XCTAssertNil(liveChoice([openAI]))
        XCTAssertNil(liveChoice([azure], retaining: openAI.id))

        let legacy = VoiceModel.legacy(RealtimeProviderInfo(
            name: "openai", enabled: true, defaultModel: "realtime", models: ["realtime"],
            defaultVoice: "marin", voices: azure.voices
        ))
        let mixed = [azure] + legacy
        XCTAssertEqual(select(mixed)?.id, "openai:realtime")
        XCTAssertEqual(liveChoice(mixed)?.id, azure.id)
        XCTAssertEqual(select(mixed, retaining: azure.id)?.id, azure.id)
        XCTAssertNil(select(legacy, retaining: azure.id))
        let disabled = try decode(json.replacingOccurrences(of: #""configured":true"#, with: #""configured":false"#))
        XCTAssertNil(liveChoice([disabled, openAI] + legacy))
        XCTAssertNil(select([disabled] + legacy, retaining: azure.id))
        XCTAssertNil(select([disabled]))
        XCTAssertNotNil(VoiceModelCatalog.loaded([disabled]).unavailableReason)
        XCTAssertNil(VoiceModelCatalog.loaded([disabled] + legacy).unavailableReason)
        XCTAssertNil(select([], retaining: azure.id))
        XCTAssertEqual(select(mixed, retaining: azure.id)?.id, azure.id)
        let noVoices = try decode(json.replacingOccurrences(of: #"[{"id":"marin","displayName":"Marin"}]"#, with: "[]"))
        XCTAssertNil(select([noVoices] + legacy, retaining: azure.id))
    }

    func testRuntimeRoutingNeverUsesModelNameSubstrings() throws {
        let objectCatalog = #"{"name":"google","enabled":true,"defaultModel":"gemini-live","models":[{"id":"gemini-live","displayName":"Gemini"}],"defaultVoice":"voice","voices":[]}"#
        XCTAssertEqual(try JSONDecoder().decode(RealtimeProviderInfo.self, from: Data(objectCatalog.utf8)).models, ["gemini-live"])
        let legacy = RealtimeProviderInfo(name: "google", enabled: true, defaultModel: "gemini-live",
            models: ["gemini-live", "gpt-live-looking-name"], defaultVoice: "voice", voices: [])
        for model in VoiceModel.legacy(legacy) {
            XCTAssertEqual(model.callLabel, model.displayName + " · Google")
            XCTAssertTrue(model.compatible)
            XCTAssertFalse(model.isLive)
            XCTAssertEqual(model.websocketRoute, "/realtime")
        }
        let json = #"{"id":"openai:gpt-live-1","displayName":"GPT Live 1","provider":"openai","providerModel":"gpt-live-1","runtime":"live","protocolVersion":1,"websocketRoute":"/live","voices":[{"id":"marin","displayName":"Marin"}],"defaultVoice":"marin","audio":{"encoding":"pcm16le","sampleRate":24000,"channels":1},"capabilities":{"continuousAudio":true,"delegatedWork":true,"textContext":true,"assistantRecording":true,"fullCallRecording":false},"availability":{"configured":true,"access":"unverified"}}"#
        let model = try JSONDecoder().decode(VoiceModel.self, from: Data(json.utf8))
        XCTAssertTrue(model.isLive && model.compatible)
        for names in [nil, [], ["memory"]] as [[String]?] {
            let bytes = try LiveVoiceProtocol().configure(model: model, conversationId: "conversation", voice: "marin",
                recoverSessionId: nil, toolNames: names, voiceInstructions: "Speak Spanish.")
            let command = try JSONDecoder().decode([String: JSONValue].self, from: bytes)
            XCTAssertEqual(command["payload"]?.objectValue?["voiceInstructions"], .string("Speak Spanish."))
            XCTAssertEqual(command["payload"]?.objectValue?["tools"],
                names.map { .array($0.map { .object(["name": .string($0)]) }) })
        }
        for recovery in [nil, "previous-call"] as [String?] {
            for enabled in [false, true] {
                let codec = LiveVoiceProtocol(conversationId: "conversation", recoverSessionId: recovery,
                    supportsRtc: true, supportsSubagents: enabled)
                let bytes = try codec.configure(model: model, conversationId: "conversation", voice: "marin", recoverSessionId: recovery)
                let command = try JSONDecoder().decode([String: JSONValue].self, from: bytes)
                let capabilities = command["payload"]?.objectValue?["clientCapabilities"]?.objectValue
                XCTAssertEqual(capabilities?["subagents"], enabled ? .bool(true) : nil)
                XCTAssertNil(capabilities?["agentTeams"])
                let negotiated = LiveVoiceProtocol(conversationId: "conversation", recoverSessionId: recovery,
                    supportsSubagents: enabled, supportsAgentTeams: true)
                let encoded = try negotiated.configure(model: model, conversationId: "conversation", voice: "marin",
                                                       recoverSessionId: recovery)
                let envelope = try JSONDecoder().decode([String: JSONValue].self, from: encoded)
                let teams = envelope["payload"]?.objectValue?["clientCapabilities"]?.objectValue?["agentTeams"]
                XCTAssertEqual(teams, enabled ? .bool(true) : nil)
                XCTAssertEqual(capabilities?["transports"], .array([.string("webrtc"), .string("websocket")]))
            }
        }
        XCTAssertThrowsError(try LiveVoiceProtocol().configure(model: model, conversationId: "conversation", voice: "marin",
            recoverSessionId: nil, toolNames: ["memory", "memory"]))
        XCTAssertThrowsError(try LiveVoiceProtocol().configure(model: model, conversationId: "conversation", voice: "marin",
            recoverSessionId: nil, voiceInstructions: String(repeating: "x", count: 8_001)))
        XCTAssertFalse(model.capabilities.fullCallRecording)
        let incompatible = try JSONDecoder().decode(VoiceModel.self, from: Data(json.replacingOccurrences(of: "24000", with: "16000").utf8))
        XCTAssertFalse(incompatible.compatible)
        XCTAssertThrowsError(try LiveVoiceProtocol().configure(model: incompatible, conversationId: "conversation", voice: "marin", recoverSessionId: nil))
    }

    func testMediaAdmissionDoesNotEnableInputAndFencesStaleGrants() throws {
        var codec = LiveVoiceProtocol(conversationId: "conversation", supportsRtc: true)
        let grant: [String: JSONValue] = ["grant": .object([
            "transport": .string("webrtc"), "mediaGeneration": .number(1), "url": .string("wss://rtc.example"),
            "token": .string("fixture"), "room": .string("room"), "identity": .string("client"),
            "assistantIdentity": .string("worker"), "assistantTrack": .string("assistant"), "microphoneTrack": .string("microphone")
        ])]
        XCTAssertNotNil(try codec.accept(event("voice.session.media", sequence: 2, payload: grant)))
        XCTAssertEqual(codec.sessionId, "session")
        XCTAssertThrowsError(try codec.audio(Data([0, 0]), capturedAtMs: 0))
        XCTAssertThrowsError(try codec.command("voice.input.text"))
        XCTAssertNoThrow(try codec.command("voice.media.ready", payload: ["mediaGeneration": .number(1)]))
        var newer = grant["grant"]!.objectValue!
        newer["mediaGeneration"] = .number(2)
        XCTAssertNil(try codec.accept(event("voice.session.media", sequence: 1, payload: ["grant": .object(newer)])))
        XCTAssertEqual(codec.mediaGeneration, 1)
        XCTAssertNotNil(try codec.accept(event("voice.session.ready", sequence: 3)))
        XCTAssertThrowsError(try codec.audio(Data([0, 0]), capturedAtMs: 0))
        XCTAssertNoThrow(try codec.command("voice.input.text", payload: ["text": .string("hello")]))
        var websocket = LiveVoiceProtocol()
        XCTAssertThrowsError(try websocket.accept(event("voice.session.media", sequence: 1, payload: grant)))
        var foreign = LiveVoiceProtocol(conversationId: "elsewhere", supportsRtc: true)
        XCTAssertThrowsError(try foreign.accept(event("voice.session.media", sequence: 1, payload: grant)))
        XCTAssertNil(foreign.sessionId)
    }

    func testOriginalReplayFencesOwnershipAndRevisionWithoutSynthesisFallback() throws {
        func clip(_ revision: String, status: String = "partial", media: String = #""media-id""#) throws -> VoiceEntryReplay {
            let json = """
            {"sessionId":"session","entryId":"entry","scope":"message","revision":\(revision),"status":"\(status)","mediaId":\(media)}
            """
            return try JSONDecoder().decode(VoiceEntryReplay.self, from: Data(json.utf8))
        }
        let partial = try clip("3")
        XCTAssertEqual(try partial.disposition(session: "session", entry: "entry", minimumRevision: 2),
                       .ready(mediaId: "media-id", partial: true))
        XCTAssertThrowsError(try partial.disposition(session: "another", entry: "entry", minimumRevision: 2))
        XCTAssertThrowsError(try partial.disposition(session: "session", entry: "another", minimumRevision: 2))
        XCTAssertThrowsError(try partial.disposition(session: "session", entry: "entry", minimumRevision: 4))
        for revision in ["null", "-1"] {
            XCTAssertThrowsError(try clip(revision).disposition(session: "session", entry: "entry", minimumRevision: -1))
        }
        XCTAssertEqual(try clip("4", status: "preparing", media: "null")
            .disposition(session: "session", entry: "entry", minimumRevision: 3), .preparing(revision: 4))
        XCTAssertEqual(try clip("4", status: "available", media: "null")
            .disposition(session: "session", entry: "entry", minimumRevision: 3), .unavailable(disabled: false))
        XCTAssertEqual(try clip("4", status: "disabled", media: "null")
            .disposition(session: "session", entry: "entry", minimumRevision: 3), .unavailable(disabled: true))
    }

    func testQueuedMicrophonePacketCannotEscapeMuteOrCallTeardown() throws {
        let microphone = LiveMicrophoneBuffer()
        microphone.start(muted: false)
        let bytes = Data(repeating: 42, count: 1_920)
        try microphone.append(bytes, token: XCTUnwrap(microphone.token), level: 1)
        let captured = try XCTUnwrap(microphone.takePacket())
        XCTAssertEqual(microphone.authorize(captured.pcm, token: captured.token), bytes)
        microphone.setMuted(true)
        XCTAssertEqual(microphone.authorize(captured.pcm, token: captured.token), Data(repeating: 0, count: bytes.count))
        microphone.setMuted(false)
        XCTAssertEqual(microphone.authorize(captured.pcm, token: captured.token), Data(repeating: 0, count: bytes.count))
        microphone.stop()
        XCTAssertNil(microphone.authorize(captured.pcm, token: captured.token))
    }

    func testLateRecordingStatusCannotReactivateEndedCapture() throws {
        let update = try JSONDecoder().decode(LiveVoiceEnvelope.self, from:
            event("voice.recording.updated", sequence: 1,
                  payload: ["fullCallActive": .bool(true), "status": .string("finalizing")]))
        for connection: VoiceConnectionState in [.idle, .connecting, .active, .recovering, .closing, .closed, .failed] {
            var state = LiveVoiceState()
            state.connection = connection
            try LiveVoiceProjection.apply(update, to: &state)
            XCTAssertEqual(state.recordingActive, connection == .active)
            XCTAssertEqual(state.recordingStatus, "finalizing")
        }
    }

    func testReadyRestoresSameCallRecordingOptIn() {
        var state = LiveVoiceState()
        LiveVoiceProjection.readyRecording(allowed: true, active: true, to: &state)
        XCTAssertTrue(state.recordingAllowed)
        XCTAssertTrue(state.recordingActive)
        XCTAssertEqual(state.recordingStatus, "active")
    }

    func testFreshReadyDoesNotInventRecordingConsent() {
        var state = LiveVoiceState()
        LiveVoiceProjection.readyRecording(allowed: true, active: false, to: &state)
        XCTAssertTrue(state.recordingAllowed)
        XCTAssertFalse(state.recordingActive)
        XCTAssertEqual(state.recordingStatus, "off")
    }

    func testMissingRtcReceiverUsesFiniteRecoveryBudget() {
        var health = VoiceRtcReceiverHealth()
        XCTAssertEqual(health.observe(present: false, now: 0), .waiting)
        XCTAssertEqual(health.observe(present: false, now: 24.99), .waiting)
        XCTAssertEqual(health.observe(present: false, now: 25), .lost)
    }

    func testQuietRtcReceiverRemainsReady() {
        var health = VoiceRtcReceiverHealth()
        XCTAssertEqual(health.observe(present: true, now: 0), .ready)
        XCTAssertEqual(health.observe(present: true, now: 900), .ready)
    }

    func testRestoredRtcReceiverStartsAFreshMissingBudget() {
        var health = VoiceRtcReceiverHealth()
        XCTAssertEqual(health.observe(present: false, now: 0), .waiting)
        XCTAssertEqual(health.observe(present: true, now: 20), .ready)
        XCTAssertEqual(health.observe(present: false, now: 30), .waiting)
        XCTAssertEqual(health.observe(present: false, now: 54), .waiting)
        XCTAssertEqual(health.observe(present: false, now: 55), .lost)
    }

    func testSavedTypedCaptionKeepsMessageIdentityAndPositionWithoutChangingSpeechEvidence() throws {
        var state = LiveVoiceState()
        state.sessionId = "session"; state.conversationId = "conversation"; state.epoch = 1; state.generation = 1
        state.pendingText = true
        let payload: [String: JSONValue] = ["messageId": .string("typed-message"), "role": .string("user"),
            "provenance": .string("typed"), "content": .array([.object(["type": .string("text"), "text": .string("My correction")])])]
        let saved = try JSONDecoder().decode(LiveVoiceEnvelope.self, from: event("message.persisted", sequence: 2, payload: payload))
        try LiveVoiceProjection.apply(saved, to: &state)
        state.captions = [VoiceCaption(id: "spoken", messageId: "spoken-message", sessionId: "session", epoch: 1,
            speaker: "assistant", index: 9, revision: 3, text: "Answer", startMs: 100, endMs: 300, partial: false)]
        try LiveVoiceProjection.apply(saved, to: &state)
        XCTAssertEqual(state.captionRows.map(\.id), ["typed:typed-message", "spoken"])
        XCTAssertEqual(state.typedInputs.count, 1)
        XCTAssertEqual(state.typedInputs.first?.messageId, "typed-message")
        XCTAssertTrue(state.pendingText, "Only command acknowledgment clears pending input")
        XCTAssertEqual(state.captions.first?.index, 9)
        XCTAssertEqual(state.captions.first?.revision, 3)
    }

    func testTypedImageOnlyCaptionKeepsDistinctMediaIdentities() throws {
        var state = LiveVoiceState()
        state.sessionId = "session"; state.conversationId = "conversation"; state.epoch = 1; state.generation = 1
        let payload: [String: JSONValue] = ["messageId": .string("images"), "role": .string("user"),
            "provenance": .string("typed"), "content": .array(["one", "two", "one"].map {
                .object(["type": .string("image"), "mediaId": .string($0)])
            })]
        let saved = try JSONDecoder().decode(LiveVoiceEnvelope.self, from: event("message.persisted", sequence: 2, payload: payload))
        try LiveVoiceProjection.apply(saved, to: &state)
        XCTAssertEqual(state.typedInputs.first?.imageMediaIds, ["one", "two"])
        XCTAssertEqual(state.captionRows.first?.text, "2 images attached")
        XCTAssertEqual(state.captionRows.first?.speaker, "user")
        XCTAssertTrue(state.captions.isEmpty, "Typed images do not invent speech evidence")
    }

    func testTypedCaptionRejectsForeignIdentityAndNonTypedMessages() throws {
        var state = LiveVoiceState()
        state.sessionId = "session"; state.conversationId = "conversation"; state.epoch = 1; state.generation = 1
        let payload: [String: JSONValue] = ["messageId": .string("message"), "role": .string("user"),
            "provenance": .string("typed"), "content": .array([.object(["type": .string("text"), "text": .string("Input")])])]
        for envelope in [
            LiveVoiceEnvelope(version: 1, type: "message.persisted", sessionId: "other", conversationId: "conversation",
                epoch: 1, generation: 1, sequence: 2, commandId: nil, payload: payload),
            LiveVoiceEnvelope(version: 1, type: "message.persisted", sessionId: "session", conversationId: "other",
                epoch: 1, generation: 1, sequence: 2, commandId: nil, payload: payload),
            LiveVoiceEnvelope(version: 1, type: "message.persisted", sessionId: "session", conversationId: "conversation",
                epoch: 2, generation: 1, sequence: 2, commandId: nil, payload: payload),
            LiveVoiceEnvelope(version: 1, type: "message.persisted", sessionId: "session", conversationId: "conversation",
                epoch: 1, generation: 2, sequence: 2, commandId: nil, payload: payload)
        ] { try LiveVoiceProjection.apply(envelope, to: &state) }
        for invalid in [payload.merging(["role": .string("assistant")]) { _, new in new },
                        payload.merging(["provenance": .string("voice")]) { _, new in new },
                        payload.merging(["content": .array([])]) { _, new in new }] {
            try LiveVoiceProjection.apply(JSONDecoder().decode(LiveVoiceEnvelope.self,
                from: event("message.persisted", sequence: 3, payload: invalid)), to: &state)
        }
        XCTAssertTrue(state.typedInputs.isEmpty)
        XCTAssertTrue(state.captionRows.isEmpty)
    }

    func testRecordingLossRemainsVisibleAfterLaterSegmentAndOffUpdates() throws {
        var state = LiveVoiceState(connection: .active)
        state.recordingActive = true
        for status in ["partial", "available", "off"] {
            let update = try JSONDecoder().decode(LiveVoiceEnvelope.self, from:
                event("voice.recording.updated", sequence: 1,
                      payload: ["fullCallActive": .bool(false), "status": .string(status)]))
            try LiveVoiceProjection.apply(update, to: &state)
            XCTAssertFalse(state.recordingActive)
            XCTAssertNotNil(state.recordingWarning)
        }
        var newCall = LiveVoiceState(connection: .active)
        let healthy = try JSONDecoder().decode(LiveVoiceEnvelope.self, from:
            event("voice.recording.updated", sequence: 1,
                  payload: ["fullCallActive": .bool(true), "status": .string("active")]))
        try LiveVoiceProjection.apply(healthy, to: &newCall)
        XCTAssertTrue(newCall.recordingActive)
        XCTAssertNil(newCall.recordingWarning)
    }

    func testOutputAudioRejectsUnrepresentableAndInvalidSequences() throws {
        for number in [Double(Int.max), Double.greatestFiniteMagnitude, -1, 0.5] {
            let bytes = try event("voice.audio.delta", sequence: 1, payload: [
                "audioSequence": .number(number), "sampleRate": .number(24_000), "audio": .string("AAA=")
            ])
            let envelope = try JSONDecoder().decode(LiveVoiceEnvelope.self, from: bytes)
            XCTAssertThrowsError(try envelope.decodeOutputAudio()) { error in
                XCTAssertEqual(error as? VoiceProtocolError, .malformed)
            }
        }
    }

    func testOutputAudioPreservesValidSequenceAndPcm() throws {
        let pcm = Data([0, 0, 255, 127])
        for number in [0, 1, 9_007_199_254_740_991] as [Double] {
            let bytes = try event("voice.audio.delta", sequence: 1, payload: [
                "audioSequence": .number(number), "sampleRate": .number(24_000),
                "audio": .string(pcm.base64EncodedString())
            ])
            let envelope = try JSONDecoder().decode(LiveVoiceEnvelope.self, from: bytes)
            let output = try envelope.decodeOutputAudio()
            XCTAssertEqual(Double(output.sequence), number)
            XCTAssertEqual(output.pcm, pcm)
        }
    }

    private func event(_ type: String, sequence: Int, generation: Int = 1, version: Int = 1,
                       commandId: String? = nil, payload: [String: JSONValue] = [:]) throws -> Data {
        try JSONEncoder().encode(LiveVoiceEnvelope(version: version, type: type, sessionId: "session",
            conversationId: "conversation", epoch: 1, generation: generation, sequence: sequence,
            commandId: commandId, payload: payload))
    }
}

final class VoiceConversationFixture: VoiceConversationServing, AssistantPolicyServing {
    func getAssistant(id: String) async throws -> Assistant {
        Assistant(id: id, name: "Research", description: "", model: "model", instructions: "", instructionsId: nil,
                  createdAt: "", externalId: nil, createdBy: "owner", tools: nil,
                  delegation: DelegationSettings(enabled: true, mode: "team", teamId: "research"))
    }

    var existing = Chat(id: "existing", title: "Existing", model: "model")
    var fetched: [String] = []
    var created: [Chat] = []
    var failCreation = false

    func fetchChat(chatId: String) async throws -> Chat {
        fetched.append(chatId)
        return existing
    }

    func createConversation(title: String, model: String, instructions: String?,
                            assistantId: String?, fresh: Bool?, delegation: DelegationSettings?) async throws -> Chat {
        XCTAssertNil(fresh, "Standalone voice chat must inherit the account memory default")
        if failCreation { throw URLError(.cannotConnectToHost) }
        let chat = Chat(id: "new", title: title, model: model, instructions: instructions,
                        assistantId: assistantId, delegation: delegation)
        created.append(chat)
        return chat
    }
}
