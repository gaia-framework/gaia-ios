import GaiaSDK
import Foundation
import LiveKit
import OSLog

/// Call-owned room audio; UI presentation never owns or suspends this connection.
@MainActor final class LiveKitVoiceAudio {
    private var room: Room?
    private var microphone: LocalAudioTrack?
    private var assistant: RemoteAudioTrack?
    private var monitor: Task<Void, Never>?
    private var control: Task<Void, Never>?
    private var shutdown: Task<Void, Never>?
    private var stopped = false
    private var ownsLocalRecording = false
    private var active = false
    private var muted = true
    private var outputMuted = true
    private var clearing: Task<Void, Never>?
    private var audible: Bool { active && !outputMuted && clearing == nil && !stopped }
    private var revision = 0
    private var mediaGeneration = 0
    private var roomName = ""
    private var assistantIdentity = ""
    private var assistantName = ""
    private var receiverHealth = VoiceRtcReceiverHealth()
    private var changed: (Bool) -> Void = { _ in /* Ignore events until a listener is attached. */ }
    private var failed: () -> Void = { /* Ignore events until a listener is attached. */ }

    func connect(_ grant: VoiceMediaGrant, changed: @escaping (Bool) -> Void, failed: @escaping () -> Void) async throws {
        try grant.validate()
        guard room == nil, !stopped else { throw VoiceProtocolError.notReady }
        self.changed = changed
        self.failed = failed
        mediaGeneration = grant.mediaGeneration
        roomName = grant.room
        assistantIdentity = grant.assistantIdentity
        assistantName = grant.assistantTrack
        #if targetEnvironment(simulator)
        // Automatic processing resolves to WebRTC software echo cancellation when the
        // simulator cannot run Apple's full-duplex VoiceProcessingIO graph.
        try AudioManager.shared.setPlatformVoiceProcessingAllowed(false)
        #endif
        AudioManager.shared.isMicrophoneMuted = true
        let current = Room(roomOptions: RoomOptions(reportRemoteTrackStatistics: true))
        room = current
        do {
            // Prepare muted input before subscribing to output. The first remote track
            // must not start a playback-only engine that later switches to voice I/O.
            try AudioManager.shared.startLocalRecording()
            ownsLocalRecording = true
            guard !stopped else { throw CancellationError() }
            // The primary transport can wait for a subscription, so process admitted publications during connect.
            try await withThrowingTaskGroup(of: Void.self) { group in
                defer { group.cancelAll() }
                group.addTask {
                    try await current.connect(url: grant.url, token: grant.token,
                        connectOptions: ConnectOptions(autoSubscribe: false, reconnectAttempts: 3,
                            socketConnectTimeoutInterval: 10, primaryTransportConnectTimeout: 10, enableMicrophone: false))
                }
                group.addTask { @MainActor [weak self] in
                    while !Task.isCancelled {
                        guard let self, !stopped else { throw CancellationError() }
                        try await subscribe(current)
                        try await Task.sleep(nanoseconds: 100_000_000)
                    }
                }
                group.addTask {
                    try await Task.sleep(nanoseconds: 25_000_000_000)
                    throw VoiceProtocolError.notReady
                }
                try await group.next()
            }
            Logger(subsystem: "com.gaiaframework.gaia", category: "LiveVoice").notice("Room joined")
            guard !stopped, room === current, current.name == grant.room,
                  current.localParticipant.identity?.stringValue == grant.identity else { throw VoiceProtocolError.incompatible }
            #if targetEnvironment(simulator)
            // Resolve the admitted output track before restarting the simulator input graph.
            try await waitForAssistant(in: current)
            #endif
            let local = LocalAudioTrack.createTrack(name: grant.microphoneTrack, reportStatistics: true)
            microphone = local
            try await local.mute()
            guard !stopped else { throw CancellationError() }
            Logger(subsystem: "com.gaiaframework.gaia", category: "LiveVoice").notice("Room publishing muted microphone")
            try await publishMuted(local, in: current)
            AudioManager.shared.isMicrophoneMuted = true
            Logger(subsystem: "com.gaiaframework.gaia", category: "LiveVoice").notice("Room microphone published")
            #if !targetEnvironment(simulator)
            try await waitForAssistant(in: current)
            #endif
            guard !stopped else { throw CancellationError() }
            changed(true)
            monitor = Task { [weak self] in
                var wasReady = true
                while !Task.isCancelled {
                    do {
                        try await Task.sleep(nanoseconds: 250_000_000)
                        guard let self, !stopped, room === current else { return }
                        if current.connectionState == .disconnected { throw VoiceProtocolError.notReady }
                        try await subscribe(current)
                        let receiver = receiverHealth.observe(
                            present: current.connectionState == .connected && assistant?.statistics?.inboundRtpStream.first != nil,
                            now: ProcessInfo.processInfo.systemUptime)
                        if receiver == .lost { throw VoiceProtocolError.notReady }
                        let ready = receiver == .ready
                        if !ready { setControls(active: false, microphoneMuted: muted, outputMuted: outputMuted) }
                        if wasReady != ready { changed(ready); wasReady = ready }
                        if current.connectionState == .connected && assistant == nil { throw VoiceProtocolError.notReady }
                    } catch {
                        guard let self, !stopped, !Task.isCancelled else { return }
                        _ = stop()
                        failed()
                        return
                    }
                }
            }
        } catch {
            if let error = error as? LiveKitError {
                Logger(subsystem: "com.gaiaframework.gaia", category: "LiveVoice").notice("Room failure code: \(error.type.rawValue)")
                if let message = error.message, message.hasPrefix("Audio engine returned error code:"),
                   let code = Int(message.dropFirst("Audio engine returned error code:".count).trimmingCharacters(in: .whitespaces)) {
                    Logger(subsystem: "com.gaiaframework.gaia", category: "LiveVoice").notice("Room audio engine code: \(code)")
                }
            }
            await stop().value
            throw error
        }
    }

    private func waitForAssistant(in current: Room) async throws {
        let deadline = ProcessInfo.processInfo.systemUptime + 15
        while assistant?.statistics?.inboundRtpStream.first == nil {
            try Task.checkCancellation()
            guard !stopped, ProcessInfo.processInfo.systemUptime < deadline else { throw VoiceProtocolError.notReady }
            try await subscribe(current)
            try await Task.sleep(nanoseconds: 100_000_000)
        }
    }

    private func publishMuted(_ track: LocalAudioTrack, in room: Room) async throws {
        // LiveKit's no-device mixer supplies its own frames. Reconfiguring input
        // while its render thread is running can tear down an active buffer.
        if AudioManager.shared.isManualRenderingMode {
            _ = try await room.localParticipant.publish(audioTrack: track)
            return
        }
        // Do not ask the SDK to wait for an input frame while startup input is
        // intentionally muted. This applies to physical devices too. Restore
        // input availability before declaring ready; voice processing stays enabled.
        let availability = AudioManager.shared.engineAvailability
        try AudioManager.shared.setEngineAvailability(AudioEngineAvailability(
            isInputAvailable: false, isOutputAvailable: availability.isOutputAvailable))
        do {
            _ = try await room.localParticipant.publish(audioTrack: track)
        } catch {
            try? AudioManager.shared.setEngineAvailability(availability)
            throw error
        }
        try AudioManager.shared.setEngineAvailability(availability)
    }

    private func subscribe(_ current: Room) async throws {
        var found: RemoteAudioTrack?
        for participant in current.remoteParticipants.values {
            for case let publication as RemoteTrackPublication in participant.trackPublications.values {
                let admitted = participant.identity?.stringValue == assistantIdentity &&
                    publication.name == assistantName && publication.kind == .audio
                if admitted {
                    if !publication.isSubscribed { try await publication.set(subscribed: true) }
                    if let track = publication.track as? RemoteAudioTrack {
                        track.volume = audible ? 1 : 0
                        found = track
                    }
                } else if publication.isSubscribed { try await publication.set(subscribed: false) }
            }
        }
        assistant = found
    }

    func setControls(active: Bool, microphoneMuted: Bool, outputMuted: Bool) {
        guard !stopped else { return }
        self.active = active
        muted = microphoneMuted
        self.outputMuted = outputMuted
        revision += 1
        let expected = revision
        // Stop local capture immediately; track signaling remains serialized.
        if !active || microphoneMuted { AudioManager.shared.isMicrophoneMuted = true }
        assistant?.volume = audible ? 1 : 0
        let previous = control
        control = Task { [weak self] in
            await previous?.value
            guard let self, !stopped, expected == revision, let microphone else { return }
            do {
                if active && !microphoneMuted { try await microphone.unmute() } else { try await microphone.mute() }
                guard !stopped, expected == revision else {
                    AudioManager.shared.isMicrophoneMuted = true
                    return
                }
                AudioManager.shared.isMicrophoneMuted = !active || microphoneMuted
            } catch {
                guard !stopped else { return }
                _ = stop()
                failed()
            }
        }
    }

    /// The worker clears queued media. Silence the receiver briefly while already
    /// buffered RTP packets drain. There is no per-response position on this track.
    func clearPlayback() {
        guard !stopped else { return }
        assistant?.volume = 0
        clearing?.cancel()
        clearing = Task { [weak self] in
            do { try await Task.sleep(for: .milliseconds(120)) } catch { return }
            guard let self, !Task.isCancelled, !stopped else { return }
            clearing = nil
            assistant?.volume = audible ? 1 : 0
        }
    }

    var inputLevel: Float { active && !muted ? (room?.localParticipant.audioLevel ?? 0) : 0 }
    var outputLevel: Float {
        guard audible, let room else { return 0 }
        return room.remoteParticipants.values.first { $0.identity?.stringValue == assistantIdentity }?.audioLevel ?? 0
    }

    func playback() -> [String: JSONValue]? {
        guard !stopped, let assistant, let microphone, let remoteId = assistant.sid?.stringValue,
              let localId = microphone.sid?.stringValue else { return nil }
        guard let inbound = assistant.statistics?.inboundRtpStream.first else { return nil }
        let outbound = microphone.statistics?.outboundRtpStream.first
        var result: [String: JSONValue] = [
            "mediaGeneration": .number(Double(mediaGeneration)), "room": .string(roomName),
            "assistantTrackId": .string(remoteId), "microphoneTrackId": .string(localId),
            "provenance": .string("rtc_track_statistics"),
            "playbackSeconds": .number(max(0, inbound.totalSamplesDuration ?? 0)),
            "playing": .bool(audible && !assistant.isMuted)
        ]
        if let value = inbound.bytesReceived { result["receivedBytes"] = .number(Double(value)) }
        if let value = outbound?.bytesSent { result["sentBytes"] = .number(Double(value)) }
        if let value = inbound.concealedSamples { result["concealedSamples"] = .number(Double(value)) }
        return result
    }

    @discardableResult func stop() -> Task<Void, Never> {
        if let shutdown { return shutdown }
        stopped = true
        clearing?.cancel()
        clearing = nil
        revision += 1
        AudioManager.shared.isMicrophoneMuted = true
        assistant?.volume = 0
        monitor?.cancel()
        let previous = room
        let pendingControl = control
        let releaseLocalRecording = ownsLocalRecording
        ownsLocalRecording = false
        room = nil
        microphone = nil
        assistant = nil
        let task = Task {
            await pendingControl?.value
            AudioManager.shared.isMicrophoneMuted = true
            await previous?.disconnect()
            if releaseLocalRecording { try? AudioManager.shared.stopLocalRecording() }
        }
        shutdown = task
        return task
    }
}
