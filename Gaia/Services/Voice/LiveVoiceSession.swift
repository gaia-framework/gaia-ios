import GaiaSDK
import AVFoundation
import Combine
import Foundation
#if canImport(OSLog)
import OSLog
#endif

protocol VoiceConversationServing {
    func fetchChat(chatId: String) async throws -> Chat
    func createConversation(title: String, model: String, instructions: String?,
                            assistantId: String?, fresh: Bool?, delegation: DelegationSettings?) async throws -> Chat
}

extension ConversationService: VoiceConversationServing {}

/// The backend enforces destination and Fresh policies for default tool catalogs.
/// Never include personal Activity tools explicitly in an unverified or Fresh call.
enum ActivityCallPolicy {
    private static let privateTools: Set<String> = [
        "delegation", "list_activity", "find_work", "get_delegation", "propose_delegation", "control_tracking",
        "request_delegation_change", "explain_outcome", "get_briefing", "plan_next_steps", "use_routine",
        "propose_routine", "review_situations"
    ]

    static func selected(_ names: [String]?, fresh: Bool?) -> [String]? {
        guard fresh != false else { return names }
        return names?.filter { !privateTools.contains($0) }
    }
}

/// Bound to the admitted conversation, even for standalone calls outside the chat list.
struct VoiceConversationPolicy {
    private let id: String
    private let fresh: Bool?
    private let updates: WorkUpdates?
    private let version: Int?

    init(_ chat: Chat) {
        id = chat.id
        fresh = chat.fresh
        updates = chat.workUpdates
        version = chat.summaryVersion
    }

    func changed(in summary: Chat) -> Bool {
        guard id == summary.id else { return false }
        if let version, let incoming = summary.summaryVersion, incoming < version { return false }
        return (summary.fresh != nil && summary.fresh != fresh) ||
            (summary.workUpdates != nil && summary.workUpdates != updates)
    }

    func canResume(_ chat: Chat) -> Bool {
        chat.id == id && chat.fresh == fresh && chat.workUpdates == updates
    }
}

struct VoiceCallConfiguration {
    let model: VoiceModel
    let voice: String
    let conversationId: String?
    let reasoningModel: String
    let instructions: String?
    var toolNames: [String]? = nil
    var voiceInstructions: String? = nil
    var delegation: DelegationSettings? = nil
    var toolHandling: LiveToolHandling = .automatic

    func effectiveDelegation(for chat: Chat, assistants: AssistantPolicyServing) async -> DelegationSettings? {
        guard model.capabilities.delegatedWork == true else { return nil }
        if let explicit = chat.delegation { return explicit }
        if let id = chat.assistantId {
            guard let assistant = try? await assistants.getAssistant(id: id), assistant.id == id else { return nil }
            return assistant.delegation
        }
        return conversationId == nil ? delegation : nil
    }

    /// Existing chats retain their own policy; setup options apply only to a new call conversation.
    func resolveConversation(using service: any VoiceConversationServing) async throws -> Chat {
        if let conversationId {
            let chat = try await service.fetchChat(chatId: conversationId)
            guard chat.id == conversationId else { throw NetworkError.invalidResponse }
            return chat
        }
        return try await service.createConversation(
            title: "Voice conversation", model: reasoningModel, instructions: instructions,
            assistantId: nil, fresh: nil, delegation: delegation
        )
    }
}

extension LiveVoiceState {
    /// Preserve the call and mute preferences, but require fresh admission
    /// before presenting live media controls on the next connection.
    mutating func beginRecovery() {
        connection = .recovering
        cameraAvailable = false
        recordingActive = false
        inputLevel = 0
        outputLevel = 0
        error = "Restoring voice from GAIA’s saved context…"
    }
}

/// Application lifecycle. Capture, transport, projections and GAIA task review have independent owners.
@MainActor final class LiveVoiceSession: ObservableObject {
    @Published private(set) var state = LiveVoiceState()
    private func diagnostic(_ message: String) {
        #if canImport(OSLog)
        Logger(subsystem: "com.gaiaframework.gaia", category: "LiveVoice").notice("\(message, privacy: .public)")
        #endif
    }
    let tasks: VoiceTaskReview
    let subagents: SubagentActivityModel
    private let services: ServiceBundle
    private let insightOffer = InsightVoiceOffer()
    private(set) var conversationPolicy: VoiceConversationPolicy?
    let camera = LiveCamera()
    var videoStreamFps: Int? { wire.videoStreamFps }
    private var audio = LiveVoiceAudio()
    private var roomAudio: LiveKitVoiceAudio?
    private var mediaTask: Task<Void, Never>?
    private var mediaShutdown: Task<Void, Never>?
    private var recordingConfirmed = false
    private var providerReady = false
    private var workerReady = false
    private var localReady = false
    private var socket: LiveVoiceSocket?
    private var wire = LiveVoiceProtocol()
    private var configuration: VoiceCallConfiguration?
    private var call = UUID()
    private var connection = UUID()
    private var wanted = false
    private var retries = 0
    private var websocketFallback = false
    private var refreshedAuthorization = false
    private var startedAt: UInt64 = 0
    private var readyAt: UInt64 = 0
    private var receivedAudio = -1
    private var discardedAudio = 0
    private var startTask: Task<Void, Never>?
    private var captureTask: Task<Void, Never>?
    private var reportTask: Task<Void, Never>?
    private var readTask: Task<Void, Never>?
    private var retryTask: Task<Void, Never>?
    private var deadlineTask: Task<Void, Never>?
    private var mediaReadinessDeadline: Task<Void, Never>?
    private var pending: [String: CheckedContinuation<Void, Error>] = [:]

    init(services: ServiceBundle) {
        self.services = services
        tasks = VoiceTaskReview(runs: services.runsService)
        subagents = SubagentActivityModel(service: services.subagentsService)
    }

    /// Authenticated read-only history. This never requests a microphone or opens a provider session.
    func review(sessionId: String, conversationId: String) {
        dispose()
        state = LiveVoiceState(connection: .closed, sessionId: sessionId, conversationId: conversationId)
        beginReadModels(call)
    }

    func start(_ requested: VoiceCallConfiguration) {
        end()
        readTask?.cancel()
        readTask = nil
        startTask?.cancel()
        call = UUID()
        let expected = call
        wanted = true
        retries = 0
        websocketFallback = false
        refreshedAuthorization = false
        recordingConfirmed = false
        configuration = requested
        tasks.clear()
        subagents.reset()
        state = LiveVoiceState(connection: .connecting, textContext: requested.model.capabilities.textContext)
        startedAt = DispatchTime.now().uptimeNanoseconds
        Task(priority: .utility) { [reporter = services.runsService.experienceReporter] in
            _ = await reporter.discover()
        }
        startTask = Task {
            do {
                guard requested.model.isLive, requested.model.compatible, requested.model.availability.configured,
                      requested.model.voices.contains(where: { $0.id == requested.voice }) else { throw VoiceProtocolError.incompatible }
                let permitted = await withCheckedContinuation { completion in
                    AVAudioSession.sharedInstance().requestRecordPermission { completion.resume(returning: $0) }
                }
                guard current(expected) else { return }
                guard permitted else { fail("Microphone permission is required. Enable it in Settings."); return }
                let conversation = try await requested.resolveConversation(using: services.conversationService)
                guard current(expected) else { return }
                configuration?.toolNames = ActivityCallPolicy.selected(requested.toolNames, fresh: conversation.fresh)
                let saved = await requested.effectiveDelegation(for: conversation, assistants: services.assistantService)
                guard current(expected) else { return }
                if saved?.usesTeam == true {
                    let available = (try? await services.subagentsService.teams.catalog().enabled) == true
                    guard current(expected) else { return }
                    configuration?.delegation = available ? saved : nil
                } else {
                    configuration?.delegation = saved
                }
                conversationPolicy = VoiceConversationPolicy(conversation)
                state.conversationId = conversation.id
                insightOffer.prepare(for: conversation)
                try await connect(expected)
            } catch {
                if current(expected), !(error is CancellationError) { fail("Voice could not start. Check model access and conversation permissions.") }
            }
        }
    }

    private func connect(_ expected: UUID) async throws {
        guard current(expected), let configuration, let conversationId = state.conversationId else { return }
        await mediaShutdown?.value
        guard current(expected) else { return }
        providerReady = false; workerReady = false; localReady = false
        let request = try services.voiceService.makeWebSocketRequest(model: configuration.model, conversationId: conversationId)
        let recovering = state.sessionId
        let old = socket
        let driver = LiveVoiceSocket()
        socket = driver
        connection = UUID()
        let epoch = connection
        wire = LiveVoiceProtocol(
            conversationId: conversationId,
            recoverSessionId: recovering,
            supportsRtc: !websocketFallback,
            supportsSubagents: true,
            supportsAgentTeams: configuration.delegation?.usesTeam == true,
            selectedModel: configuration.model
        )
        receivedAudio = -1
        discardedAudio = 0
        state.connection = recovering == nil ? .connecting : .recovering
        state.recordingActive = false
        state.recordingStatus = "off"
        await old?.close()
        guard current(expected, epoch) else { return }
        try await driver.open(request: request, authorizationFactory: services.voiceService.authorizationFactory, onEvent: { [weak self] data in
            await self?.receive(data, call: expected, connection: epoch)
        }, onFailure: { [weak self] error in
            await self?.transportFailed(error, call: expected, connection: epoch)
        })
        guard current(expected, epoch) else { await driver.close(); return }
        try await driver.send(wire.configure(model: configuration.model, conversationId: conversationId,
            voice: configuration.voice, recoverSessionId: recovering, toolNames: recovering == nil ? configuration.toolNames : nil,
            voiceInstructions: recovering == nil ? configuration.voiceInstructions : nil, toolHandling: configuration.toolHandling))
        deadlineTask?.cancel()
        deadlineTask = Task { [weak self] in
            do { try await Task.sleep(nanoseconds: 25_000_000_000) } catch { return }
            guard let self, current(expected, epoch), state.connection != .active else { return }
            recover()
        }
    }

    private func receive(_ data: Data, call expected: UUID, connection epoch: UUID) async {
        guard current(expected, epoch, closing: true) else { return }
        do {
            guard let event = try wire.accept(data) else { return }
            if !wanted && ["voice.session.ready", "voice.session.media", "voice.session.media.state", "voice.audio.delta"].contains(event.type) { return }
            if ["voice.session.ready", "voice.session.media", "voice.session.media.state", "voice.session.closed"].contains(event.type) {
                diagnostic("Lifecycle event: \(event.type)")
            }
            switch event.type {
            case "voice.session.media": try prepareMedia(event, call: expected, connection: epoch)
            case "voice.session.media.state":
                guard event.payload["mediaGeneration"]?.voiceNumber == Double(wire.mediaGeneration) else { return }
                workerReady = event.payload["state"]?.stringValue == "connected"
                updateMediaReadiness()
                if event.payload["state"]?.stringValue == "disconnected" { recoverMedia() }
            case "voice.session.ready": try await ready(event, call: expected, connection: epoch)
            case "voice.audio.delta": try await output(event, call: expected, connection: epoch)
            case "voice.playback.clear":
                insightOffer.interrupt()
                audio.clearPlayback()
                roomAudio?.clearPlayback()
                state.outputLevel = 0
                state.captionPreviews.removeAll { $0.speaker == "assistant" }
                state.playbackInterruptions += 1
            case "voice.recording.updated":
                diagnostic("Recording confirmed: \(event.payload["fullCallActive"]?.boolValue ?? false)")
                let reasons = ["recording_storage_failed", "recording_state_overload", "recording_spool_overload", "worker_channel_overload"]
                if let reason = event.payload["reason"]?.stringValue, reasons.contains(reason) {
                    diagnostic("Recording interruption: \(reason)")
                }
                recordingConfirmed = event.payload["fullCallActive"]?.boolValue ?? recordingConfirmed
                try LiveVoiceProjection.apply(event, to: &state)
            case "voice.command.accepted": complete(event.commandId, result: .success(()))
            case "voice.error":
                complete(event.commandId, result: .failure(VoiceProtocolError.uncertainCommand))
                // An ended call still settles input, but late shutdown warnings cannot reopen its error UI.
                guard wanted else { return }
                if event.payload["code"]?.stringValue == "voice_session_owned" { recover() }
                else if event.payload["fatal"]?.boolValue == true { fail(event.payload["message"]?.stringValue ?? "Voice failed.") }
                else { state.error = event.payload["message"]?.stringValue ?? "The voice command was rejected." }
            case "voice.session.closed":
                if wanted && event.payload["state"]?.stringValue == "disconnected" { recover() }
                else { finish() }
            default:
                if let caption = try LiveVoiceProjection.apply(event, to: &state) {
                    insightOffer.caption(caption, in: state)
                }
                if ["conversation.entry.added", "conversation.entry.updated"].contains(event.type),
                   let entry = event.payload["entry"]?.objectValue, entry["voiceClip"] != nil,
                   let sessionId = event.sessionId, let entryId = entry["id"]?.stringValue {
                    NotificationCenter.default.post(name: VoiceClipUpdate.notification,
                        object: VoiceClipUpdate(sessionId: sessionId, entryId: entryId))
                }
            }
        } catch {
            let rejectedType = (try? JSONDecoder().decode(LiveVoiceEnvelope.self, from: data))?.type ?? "unknown"
            let reason = (error as? VoiceProtocolError).map { String(describing: $0) } ?? String(describing: type(of: error))
            diagnostic("Rejected Live event: \(rejectedType), \(reason)")
            if current(expected, epoch) {
                if let error = error as? VoiceProtocolError, (error == .overloaded || error == .notReady) { recover() }
                else { fail("The Live voice connection returned invalid data or unsupported audio.") }
            }
        }
    }

    private func prepareMedia(_ event: LiveVoiceEnvelope, call expected: UUID, connection epoch: UUID) throws {
        struct Media: Decodable { let grant: VoiceMediaGrant }
        let grant = try event.decodePayload(Media.self).grant
        mediaReadinessDeadline?.cancel()
        mediaReadinessDeadline = nil
        let previousShutdown = mediaShutdown
        let nativeShutdown = audio.stop()
        mediaTask?.cancel()
        let roomShutdown = roomAudio?.stop()
        mediaShutdown = Task {
            await previousShutdown?.value
            await nativeShutdown.value
            await roomShutdown?.value
        }
        localReady = false; workerReady = false
        state.captionPreviews.removeAll()
        state.sessionId = event.sessionId
        state.epoch = event.epoch ?? 0
        state.generation = event.generation ?? 0
        camera.stop()
        let adapter = LiveKitVoiceAudio()
        roomAudio = adapter
        // On a replacement grant, block sharing until the new room and worker are ready.
        if providerReady { updateMediaReadiness() }
        mediaTask = Task {
            await mediaShutdown?.value
            guard current(expected, epoch), roomAudio === adapter else { adapter.stop(); return }
            do {
                try await adapter.connect(grant, changed: { [weak self, weak adapter] connected in
                    guard let self, let adapter, current(expected, epoch), roomAudio === adapter else { return }
                    localReady = connected
                    updateMediaReadiness()
                }, failed: { [weak self, weak adapter] in
                    guard let self, let adapter, current(expected, epoch), roomAudio === adapter else { return }
                    recoverMedia()
                })
                guard current(expected, epoch), roomAudio === adapter, let driver = socket else { adapter.stop(); return }
                try await driver.send(wire.command("voice.media.ready", payload: ["mediaGeneration": .number(Double(grant.mediaGeneration))]))
            } catch {
                guard current(expected, epoch), roomAudio === adapter, !(error is CancellationError) else { return }
                diagnostic("Room startup failed: \(String(describing: type(of: error)))")
                if let protocolError = error as? VoiceProtocolError, protocolError == .incompatible || protocolError == .malformed {
                    fail("The voice media connection returned an invalid grant.")
                } else { recoverMedia(startupFailure: true) }
            }
        }
    }

    private func recoverMedia(startupFailure: Bool = false) {
        // An established room loss replaces its RTC epoch. Fallback is reserved
        // for a failed room startup, matching the React client’s recovery policy.
        if configuration?.model.appTransports?.permitsFallback(startupFailure: startupFailure) == true {
            websocketFallback = true
        }
        recover()
    }

    private func updateMediaReadiness() {
        guard wanted, let roomAudio else { return }
        let wasActive = state.connection == .active
        let ready = providerReady && workerReady && localReady
        roomAudio.setControls(active: ready, microphoneMuted: state.muted, outputMuted: state.outputMuted)
        if !ready { camera.stop() }
        state.connection = ready ? .active : .recovering
        state.recordingActive = ready && recordingConfirmed
        if ready {
            mediaReadinessDeadline?.cancel()
            mediaReadinessDeadline = nil
        } else if providerReady, mediaReadinessDeadline == nil {
            let expected = call
            let epoch = connection
            mediaReadinessDeadline = Task { [weak self] in
                do { try await Task.sleep(nanoseconds: 25_000_000_000) } catch { return }
                guard let self, current(expected, epoch), self.roomAudio === roomAudio, state.connection != .active else { return }
                mediaReadinessDeadline = nil
                diagnostic("Media readiness timeout; restoring the voice connection")
                recover()
            }
        }
        if ready && !wasActive {
            diagnostic("Room audio ready")
            synchronizeControls()
        }
    }

    private func ready(_ event: LiveVoiceEnvelope, call expected: UUID, connection epoch: UUID) async throws {
        struct Ready: Decodable {
            struct Recording: Decodable { let allowed: Bool; let fullCallActive: Bool }
            let model: VoiceModel
            let voice: String
            let recording: Recording
            let restoredContext: Bool
        }
        guard wanted else { return }
        let resolved = try event.decodePayload(Ready.self)
        guard resolved.model.id == configuration?.model.id, resolved.model.compatible,
              resolved.voice == configuration?.voice,
              (!resolved.recording.fullCallActive || (wire.isRecovery && resolved.recording.allowed)) else { throw VoiceProtocolError.incompatible }
        deadlineTask?.cancel()
        state.captionPreviews.removeAll()
        state.sessionId = event.sessionId
        state.epoch = event.epoch ?? 0
        state.generation = event.generation ?? 0
        state.cameraAvailable = wire.cameraEnabled && resolved.model.supportsCamera
        state.textContext = resolved.model.capabilities.textContext && configuration?.model.capabilities.textContext == true
        recordingConfirmed = resolved.recording.fullCallActive
        LiveVoiceProjection.readyRecording(allowed: resolved.recording.allowed, active: resolved.recording.fullCallActive, to: &state)
        state.restoredContext = resolved.restoredContext
        providerReady = true
        if roomAudio != nil {
            readyAt = DispatchTime.now().uptimeNanoseconds
            state.error = nil
            updateMediaReadiness()
            beginReporting(expected, epoch)
            beginReadModels(expected)
            return
        }
        let reporter = services.runsService.experienceReporter
        // RTC does not expose the local enqueue timestamp. Measure only native PCM playout.
        let activeAudio: LiveVoiceAudio
        if let scope = reporter.sample() {
            activeAudio = LiveVoiceAudio { [weak self] measurement in
                Task { @MainActor in
                    switch measurement {
                    case .queued:
                        reporter.count(.voicePlayback, .started, scope: scope)
                    case .discarded:
                        reporter.count(.voicePlayback, .discarded, scope: scope)
                    case .played(let start, let finish):
                        guard let self, self.current(expected, epoch), !self.state.outputMuted else {
                            reporter.count(.voicePlayback, .discarded, scope: scope)
                            return
                        }
                        reporter.record(.voicePlayback, since: start, scope: scope, now: finish)
                    }
                }
            }
        } else {
            activeAudio = LiveVoiceAudio()
        }
        audio = activeAudio
        let stream = try await activeAudio.start(muted: state.muted) { [weak self] error in
            Task { @MainActor in
                if let self, self.current(expected, epoch) {
                    let reason = if let failure = error as? VoiceProtocolError {
                        String(describing: failure)
                    } else {
                        String(describing: type(of: error))
                    }
                    self.diagnostic("Microphone capture failed: \(reason)")
                    self.recover()
                }
            }
        }
        guard current(expected, epoch) else { activeAudio.stop(); return }
        readyAt = DispatchTime.now().uptimeNanoseconds
        state.connection = .active
        state.recordingActive = recordingConfirmed
        state.error = nil
        synchronizeControls()
        guard let driver = socket else { activeAudio.stop(); return }
        let inputCodec = wire
        let inputStartedAt = readyAt
        captureTask = Task {
            do {
                try await driver.sendMicrophone(stream, codec: inputCodec, startedAt: inputStartedAt, audio: activeAudio)
            } catch {
                if current(expected, epoch), !(error is CancellationError) {
                    let reason = if let failure = error as? VoiceProtocolError {
                        String(describing: failure)
                    } else {
                        String(describing: type(of: error))
                    }
                    diagnostic("Microphone delivery failed: \(reason)")
                    recover()
                }
            }
        }
        beginReporting(expected, epoch)
        beginReadModels(expected)
    }

    private func output(_ event: LiveVoiceEnvelope, call expected: UUID, connection epoch: UUID) async throws {
        let (sequence, pcm) = try event.decodeOutputAudio()
        guard sequence > receivedAudio else { return }
        insightOffer.outputStarted()
        let accepted = state.outputMuted ? false : try await audio.play(pcm)
        // Never acknowledge a frame during a pending admission or to a replacement socket.
        guard current(expected, epoch) else { return }
        receivedAudio = sequence
        if !accepted { discardedAudio += pcm.count / 2 }
    }

    func shareCamera(position: AVCaptureDevice.Position) {
        guard wanted, state.connection == .active, state.cameraAvailable, let socket else { return }
        let codec = wire
        camera.start(position: position, streamFps: codec.videoStreamFps) { frame, grant in
            try await socket.sendVideo(frame, codec: codec, grant: grant)
        }
    }

    func answerInsightBriefing(accept: Bool) {
        insightOffer.answer(accept: accept, state: state)
    }

    func setMuted(_ muted: Bool) {
        if muted { insightOffer.interrupt() }
        audio.setMuted(muted)
        state.muted = muted
        roomAudio?.setControls(active: state.connection == .active, microphoneMuted: muted, outputMuted: state.outputMuted)
        if muted, let driver = socket { Task { await driver.discardQueuedAudio() } }
        if state.connection == .active { control("voice.microphone.mute", ["muted": .bool(muted)]) }
    }

    func setOutputMuted(_ muted: Bool) {
        if muted { insightOffer.interrupt() }
        state.outputMuted = muted
        roomAudio?.setControls(active: state.connection == .active, microphoneMuted: state.muted, outputMuted: muted)
        if muted {
            audio.clearPlayback()
            state.outputLevel = 0
        }
        if state.connection == .active { control("voice.output.control", ["muted": .bool(muted), "clear": .bool(muted)]) }
    }

    private func synchronizeControls() {
        control("voice.microphone.mute", ["muted": .bool(state.muted)])
        control("voice.output.control", ["muted": .bool(state.outputMuted), "clear": .bool(state.outputMuted)])
    }

    func setRecording(_ enabled: Bool) {
        diagnostic("Recording requested: \(enabled)")
        control("voice.recording.set", ["enabled": .bool(enabled)])
    }

    private func control(_ type: String, _ payload: [String: JSONValue]) {
        let expected = call
        Task {
            guard expected == call, wanted else { return }
            do { try await acknowledged(type, payload: payload) }
            catch { if current(expected) { state.error = "The voice control was not confirmed. Check the current session state." } }
        }
    }

    func sendText(_ text: String, imageDataUrls: [String] = [], imageMediaIds: [String] = []) async throws {
        guard state.textContext else { throw VoiceProtocolError.incompatible }
        guard (!text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty || !imageDataUrls.isEmpty || !imageMediaIds.isEmpty), !state.pendingText,
              state.connection == .active, let sessionId = state.sessionId else { throw VoiceProtocolError.notReady }
        guard imageDataUrls.count + imageMediaIds.count <= 4 else { throw VoiceProtocolError.invalidImage }
        let expected = call
        let expectedConnection = connection
        insightOffer.interrupt()
        state.pendingText = true
        defer { if call == expected { state.pendingText = false } }
        var ids = imageMediaIds
        for dataUrl in imageDataUrls {
            try Task.checkCancellation()
            guard current(expected, expectedConnection) else { throw VoiceProtocolError.notReady }
            ids.append(try await services.voiceService.uploadImage(sessionId, dataUrl: dataUrl))
        }
        try Task.checkCancellation()
        guard current(expected, expectedConnection) else { throw VoiceProtocolError.notReady }
        try await acknowledged("voice.input.text", payload: ["text": .string(text), "imageMediaIds": .array(ids.map(JSONValue.string))])
    }

    private func acknowledged(_ type: String, payload: [String: JSONValue]) async throws {
        guard wanted, state.connection == .active, let driver = socket, pending.count < 16 else { throw VoiceProtocolError.notReady }
        let id = UUID().uuidString
        let bytes = try wire.command(type, payload: payload, id: id)
        try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { completion in
                pending[id] = completion
                Task {
                    do { try await driver.send(bytes) }
                    catch { complete(id, result: .failure(error)) }
                }
                Task { [weak self] in
                    do { try await Task.sleep(nanoseconds: 10_000_000_000) } catch { return }
                    self?.complete(id, result: .failure(VoiceProtocolError.uncertainCommand))
                }
            }
        } onCancel: { Task { @MainActor [weak self] in self?.complete(id, result: .failure(CancellationError())) } }
    }

    private func complete(_ id: String?, result: Result<Void, Error>) {
        guard let id else { return }
        pending.removeValue(forKey: id)?.resume(with: result)
    }

    private func stopAudio() {
        camera.stop()
        state.cameraAvailable = false
        insightOffer.stop()
        state.offeredInsight = false
        state.offeredBriefingCount = nil
        mediaTask?.cancel(); mediaTask = nil
        let previousShutdown = mediaShutdown
        let roomShutdown = roomAudio?.stop()
        roomAudio = nil
        providerReady = false; workerReady = false; localReady = false
        captureTask?.cancel()
        reportTask?.cancel()
        deadlineTask?.cancel()
        mediaReadinessDeadline?.cancel()
        mediaReadinessDeadline = nil
        audio.setMuted(true)
        let nativeShutdown = audio.stop()
        mediaShutdown = Task {
            await previousShutdown?.value
            await nativeShutdown.value
            await roomShutdown?.value
        }
        let waiting = pending.values
        pending.removeAll()
        waiting.forEach { $0.resume(throwing: VoiceProtocolError.uncertainCommand) }
    }

    func end() {
        conversationPolicy = nil
        insightOffer.stop()
        diagnostic("Call end requested")
        wanted = false
        startTask?.cancel()
        retryTask?.cancel()
        retryTask = nil
        let report = playbackReport()
        stopAudio()
        state.recordingActive = false
        state.error = nil
        // Recovery releases the old socket before waiting for the saved session's owner.
        // End Call must still close locally and fence the cancelled recovery in that interval.
        guard let driver = socket else { state.connection = .closed; return }
        socket = nil
        let expected = call
        let close = try? wire.command("voice.session.close")
        state.connection = .closing
        Task {
            await driver.discardQueuedAudio()
            if let report { try? await driver.send(report) }
            if let close { try? await driver.send(close) }
            try? await Task.sleep(nanoseconds: 3_500_000_000)
            await driver.close()
            if call == expected && !wanted && state.connection == .closing { state.connection = .closed }
        }
    }

    private func finish() {
        conversationPolicy = nil
        wanted = false
        stopAudio()
        let driver = socket
        socket = nil
        Task { await driver?.close() }
        state.connection = .closed
        state.recordingActive = false
    }

    private func fail(_ message: String) { end(); state.connection = .failed; state.error = message }

    private func transportFailed(_ error: Error, call expected: UUID, connection epoch: UUID) {
        guard current(expected, epoch) else { return }
        diagnostic("Control transport failed: \(String(describing: type(of: error))), code \((error as NSError).code)")
        if case NetworkError.httpError(let status, _) = error, status == 401 || status == 403 {
            guard status == 401 && !refreshedAuthorization else {
                fail("Voice access was revoked. Sign in again.")
                return
            }
            refreshedAuthorization = true
            recover(refreshAuthorization: true)
        } else {
            recover()
        }
    }

    private func recover(refreshAuthorization: Bool = false) {
        guard wanted, retryTask == nil else { return }
        // Revoke the old camera grant, audio and socket before awaiting credentials.
        stopAudio()
        let driver = socket
        socket = nil
        connection = UUID()
        Task { await driver?.close() }
        if readyAt > 0 && DispatchTime.now().uptimeNanoseconds - readyAt >= 60_000_000_000 { retries = 0 }
        readyAt = 0
        guard retries < 4 else { fail("Voice recovery could not complete. Accepted tasks remain in GAIA."); return }
        let delay: UInt64 = [500_000_000, 1_500_000_000, 5_000_000_000, 25_000_000_000][retries]
        retries += 1
        state.beginRecovery()
        let expected = call
        retryTask = Task {
            guard current(expected) else { return }
            if refreshAuthorization {
                do { _ = try await services.authService.refreshTokenAsync() }
                catch {
                    if current(expected) { fail("Sign in again to use voice.") }
                    return
                }
                guard current(expected) else { return }
            }
            do {
                try await Task.sleep(nanoseconds: delay)
                try await prepareRecovery(expected)
            } catch {
                guard current(expected) else { return }
                retryTask = nil
                guard !(error is CancellationError) else { return }
                if error as? VoiceProtocolError == .incompatible {
                    fail("The saved voice session is no longer available for recovery. Accepted tasks remain in GAIA.")
                } else if case NetworkError.httpError(let status, _) = error, [401, 403, 404, 410].contains(status) {
                    fail("The call is no longer authorized or available. Accepted tasks remain in GAIA.")
                } else if case NetworkError.apiError(let status, _, _) = error, [401, 403, 404, 410].contains(status) {
                    fail("The call is no longer authorized or available. Accepted tasks remain in GAIA.")
                } else { recover() }
                return
            }
            guard current(expected) else { return }
            retryTask = nil
            do { try await connect(expected) }
            catch { if current(expected) { recover() } }
        }
    }

    private func prepareRecovery(_ expected: UUID) async throws {
        guard current(expected), let sessionId = state.sessionId,
              let conversationId = state.conversationId, let configuration else { return }
        try await withThrowingTaskGroup(of: Void.self) { group in
            defer { group.cancelAll() }
            group.addTask { @MainActor [weak self] in
                guard let self else { throw CancellationError() }
                var reportedWait = false
                while current(expected) {
                    try Task.checkCancellation()
                    let snapshot = try await services.voiceService.snapshot(sessionId)
                    guard current(expected) else { throw CancellationError() }
                    switch snapshot.session.recoveryAdmission(sessionId: sessionId, conversationId: conversationId,
                        modelId: configuration.model.id, voice: configuration.voice, nowMs: Date().timeIntervalSince1970 * 1000) {
                    case .available:
                        let latest = try await services.conversationService.fetchChat(chatId: conversationId)
                        guard current(expected) else { throw CancellationError() }
                        guard conversationPolicy?.canResume(latest) == true else { throw VoiceProtocolError.incompatible }
                        diagnostic("Recovery ownership released; reconnecting")
                        return
                    case .unavailable: throw VoiceProtocolError.incompatible
                    case .waiting:
                        if !reportedWait { diagnostic("Recovery waiting for previous audio owner"); reportedWait = true }
                        try await Task.sleep(nanoseconds: 500_000_000)
                    }
                }
                throw CancellationError()
            }
            group.addTask {
                try await Task.sleep(nanoseconds: 25_000_000_000)
                throw VoiceProtocolError.notReady
            }
            try await group.next()
        }
    }

    private func beginReporting(_ expected: UUID, _ epoch: UUID) {
        reportTask?.cancel()
        reportTask = Task {
            var reports = 0
            while current(expected, epoch) && !Task.isCancelled {
                do { try await Task.sleep(nanoseconds: 250_000_000) } catch { return }
                guard current(expected, epoch), let driver = socket else { return }
                let position = audio.position()
                state.inputLevel = roomAudio?.inputLevel ?? position.inputLevel
                state.outputLevel = roomAudio?.outputLevel ?? position.outputLevel
                state.duration = Double(DispatchTime.now().uptimeNanoseconds - startedAt) / 1_000_000_000
                insightOffer.tick(state, services: services) { [weak self] offered, count in
                    guard let self, self.current(expected, epoch) else { return }
                    self.state.offeredBriefingCount = count
                    self.state.offeredInsight = offered
                }
                if reports % 120 == 0 {
                    if let roomAudio, let progress = roomAudio.playback() {
                        diagnostic("RTC audio progress: received \(progress["receivedBytes"]?.voiceNumber ?? 0), sent \(progress["sentBytes"]?.voiceNumber ?? 0), playback seconds \(progress["playbackSeconds"]?.voiceNumber ?? 0)")
                    } else {
                        diagnostic("WebSocket audio progress: played \(position.playedSamples), queued \(position.queuedSamples), discarded \(position.discardedSamples)")
                    }
                }
                reports += 1
                if let bytes = playbackReport() { try? await driver.send(bytes) }
            }
        }
    }

    private func playbackReport() -> Data? {
        if let roomAudio {
            guard let payload = roomAudio.playback() else { return nil }
            return try? wire.command("voice.media.report", payload: payload)
        }
        guard receivedAudio >= 0 else { return nil }
        let position = audio.position()
        return try? wire.command("voice.playback.report", payload: ["receivedSequence": .number(Double(receivedAudio)),
            "playedSamples": .number(Double(position.playedSamples)), "queuedSamples": .number(Double(position.queuedSamples)),
            "discardedSamples": .number(Double(position.discardedSamples + discardedAudio))])
    }

    private var taskResultsReady: Bool {
        state.taskRunIds.allSatisfy { id in
            tasks.items.contains { $0.id == id && $0.terminal && $0.result != nil }
        }
    }

    private func beginReadModels(_ expected: UUID) {
        if readTask != nil { return }
        readTask = Task {
            var failures = 0
            defer { if call == expected { readTask = nil } }
            while call == expected && !Task.isCancelled {
                if let id = state.sessionId {
                    do {
                        let snapshot = try await services.voiceService.snapshot(id)
                        let recordings = try await services.voiceService.recordings(id)
                        guard call == expected, state.sessionId == id else { return }
                        guard snapshot.session.conversationId == state.conversationId else { throw VoiceProtocolError.incompatible }
                        failures = 0
                        LiveVoiceProjection.restore(snapshot, recordings: recordings, to: &state)
                        await tasks.refresh(runIds: state.taskRunIds, conversationId: snapshot.session.conversationId)
                        guard call == expected, !Task.isCancelled else { return }
                        await subagents.refresh(conversationId: snapshot.session.conversationId, parentRunIds: state.taskRunIds)
                        guard call == expected, !Task.isCancelled else { return }
                        tasks.setSubagentAttention(subagents.needsAttention)
                        if !wanted, taskResultsReady,
                           subagents.workers.allSatisfy({ $0.state == "closed" }), subagents.error == nil,
                           snapshot.session.status == "closed", !recordings.contains(where: { $0.status == "finalizing" }) { return }
                    } catch {
                        if error is CancellationError { return }
                        guard call == expected else { return }
                        failures += 1
                        if failures >= 3 {
                            state.error = "Saved voice state could not be refreshed. Reopen the conversation to retry."
                            if !wanted { return }
                        }
                    }
                }
                do { try await Task.sleep(nanoseconds: 2_000_000_000) } catch { return }
            }
        }
    }

    private func current(_ expected: UUID, _ epoch: UUID? = nil, closing: Bool = false) -> Bool {
        call == expected && (epoch == nil || connection == epoch) && (wanted || closing)
    }

    func dispose() {
        end()
        call = UUID()
        readTask?.cancel()
        readTask = nil
        tasks.clear()
        subagents.reset()
        state = LiveVoiceState()
    }
}
