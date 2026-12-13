import GaiaSDK
import AVFoundation
import Foundation
import OSLog

struct LiveAudioPacket: Sendable {
    let chunk: LiveMicrophoneChunk
    let capturedAtMs: Double

    // Muted frames keep the server session alive. They have no speech to
    // preserve, so skip a tick instead of queueing silence behind a slow write.
    func shouldSend(elapsedMs: Double, writerBusy: Bool) throws -> Bool {
        let fresh = elapsedMs - capturedAtMs <= 160
        if chunk.muted { return fresh && !writerBusy }
        guard fresh else { throw VoiceProtocolError.overloaded }
        return true
    }
}
struct LiveAudioPosition: Sendable {
    let playedSamples: Int
    let queuedSamples: Int
    let discardedSamples: Int
    let inputLevel: Float
    let outputLevel: Float
}

/// Apple voice processing captures both speakers continuously. It never gates the microphone on speaker volume.
final class LiveVoiceAudio: @unchecked Sendable {
    private let queue = DispatchQueue(label: "gaia.live.audio", qos: .userInteractive)
    private let lock = NSLock()
    private let microphone = LiveMicrophoneBuffer()
    private var engine: AVAudioEngine?
    private var player: AVAudioPlayerNode?
    private var timer: DispatchSourceTimer?
    private var packets: AsyncStream<LiveAudioPacket>.Continuation?
    private var generation = UUID()
    private var played = 0
    private var queued = 0
    private var discarded = 0
    private var outputLevel: Float = 0
    private var startupPending = false
    private var failure: (@Sendable (Error) -> Void)?
    private var observations: [NSObjectProtocol] = []
    private var ownsSession = false

    func start(muted: Bool, onFailure: @escaping @Sendable (Error) -> Void) async throws -> AsyncStream<LiveAudioPacket> {
        await stop().value
        lock.withLock { played = 0; discarded = 0 }
        let stream = AsyncStream<LiveAudioPacket>(bufferingPolicy: .bufferingOldest(4)) { packets = $0 }
        failure = onFailure
        microphone.start(muted: muted)
        try await withCheckedThrowingContinuation { (completion: CheckedContinuation<Void, Error>) in
            queue.async { [self] in
                do {
                    try configureEngine()
                    beginPacing()
                    completion.resume()
                } catch { completion.resume(throwing: error) }
            }
        }
        return stream
    }

    private func configureEngine() throws {
        let session = AVAudioSession.sharedInstance()
        #if targetEnvironment(simulator)
        // Simulator VoiceProcessingIO stops when a playback graph is attached. Use its
        // host audio device for development; physical devices keep Apple echo cancellation.
        try session.setCategory(.playAndRecord, mode: .default, options: [.defaultToSpeaker, .allowBluetoothHFP])
        #else
        try session.setCategory(.playAndRecord, mode: .voiceChat, options: [.defaultToSpeaker, .allowBluetoothHFP])
        #endif
        try session.setPreferredSampleRate(24_000)
        try session.setPreferredIOBufferDuration(0.02)
        try session.setActive(true)
        ownsSession = true
        let engine = AVAudioEngine()
        let player = AVAudioPlayerNode()
        self.engine = engine
        self.player = player
        // Enable before connecting nodes; iOS may select a hardware rate other than the preferred rate.
        #if !targetEnvironment(simulator)
        try engine.inputNode.setVoiceProcessingEnabled(true)
        #endif
        engine.attach(player)
        guard let format = AVAudioFormat(commonFormat: .pcmFormatFloat32, sampleRate: 24_000, channels: 1, interleaved: false) else {
            throw VoiceProtocolError.incompatible
        }
        engine.connect(player, to: engine.mainMixerNode, format: format)
        let inputFormat = engine.inputNode.outputFormat(forBus: 0)
        guard inputFormat.sampleRate > 0, inputFormat.channelCount > 0,
              let converter = AVAudioConverter(from: inputFormat, to: format) else { throw VoiceProtocolError.incompatible }
        // Apple's tap API supports 100–400 ms buffers, independent of the 40 ms wire frames.
        let tapFrames = AVAudioFrameCount(ceil(inputFormat.sampleRate * 0.1))
        engine.inputNode.installTap(onBus: 0, bufferSize: tapFrames, format: inputFormat) { [weak self] buffer, _ in
            self?.capture(buffer, converter: converter, format: format)
        }
        engine.prepare()
        try engine.start()
        guard engine.isRunning else { throw VoiceProtocolError.notReady }
        Logger(subsystem: "com.gaiaframework.gaia", category: "LiveVoice").notice("Apple audio started: running \(engine.isRunning), input rate \(inputFormat.sampleRate), session rate \(session.sampleRate)")
        let center = NotificationCenter.default
        observations.append(center.addObserver(forName: .AVAudioEngineConfigurationChange, object: engine, queue: nil) { [weak self] _ in
            self?.microphone.stop()
            Logger(subsystem: "com.gaiaframework.gaia", category: "LiveVoice").notice("Apple audio configuration changed")
            self?.failure?(VoiceProtocolError.notReady)
        })
        for name in [AVAudioSession.interruptionNotification, AVAudioSession.routeChangeNotification,
                     AVAudioSession.mediaServicesWereResetNotification] {
            observations.append(center.addObserver(forName: name, object: session, queue: nil) { [weak self] _ in
                // Session ownership decides whether to recover. Old-device audio is discarded immediately.
                self?.microphone.stop()
                self?.failure?(VoiceProtocolError.notReady)
            })
        }
    }

    private func capture(_ input: AVAudioPCMBuffer, converter: AVAudioConverter, format: AVAudioFormat) {
        guard let token = microphone.token else { return }
        let capacity = AVAudioFrameCount(ceil(Double(input.frameLength) * 24_000 / input.format.sampleRate) + 64)
        guard let output = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: capacity) else { return }
        var consumed = false
        var error: NSError?
        let status = converter.convert(to: output, error: &error) { _, result in
            if consumed { result.pointee = .noDataNow; return nil }
            consumed = true
            result.pointee = .haveData
            return input
        }
        guard status != .error, error == nil else { failure?((error as Error?) ?? VoiceProtocolError.malformed); return }
        let count = Int(output.frameLength)
        guard count > 0, let samples = output.floatChannelData?[0] else { return }
        var pcm = Data(count: count * 2)
        var energy: Float = 0
        pcm.withUnsafeMutableBytes { (raw: UnsafeMutableRawBufferPointer) in
            for index in 0..<count {
                let value = min(1, max(-1, samples[index]))
                energy += value * value
                let sample = UInt16(bitPattern: Int16(value * 32_767))
                raw[index * 2] = UInt8(truncatingIfNeeded: sample)
                raw[index * 2 + 1] = UInt8(truncatingIfNeeded: sample >> 8)
            }
        }
        do { try microphone.append(pcm, token: token, level: min(1, sqrt(energy / Float(count)) / 0.12)) }
        catch { failure?(error) }
    }

    private func beginPacing() {
        let started = DispatchTime.now().uptimeNanoseconds
        let timer = DispatchSource.makeTimerSource(queue: queue)
        timer.schedule(deadline: .now() + .milliseconds(40), repeating: .milliseconds(40), leeway: .milliseconds(2))
        timer.setEventHandler { [weak self] in
            guard let self, let chunk = microphone.takePacket() else { return }
            let packet = LiveAudioPacket(chunk: chunk, capturedAtMs: Double(DispatchTime.now().uptimeNanoseconds - started) / 1_000_000)
            if case .dropped(let dropped)? = packets?.yield(packet), !dropped.chunk.muted {
                microphone.stop()
                failure?(VoiceProtocolError.overloaded)
            }
        }
        self.timer = timer
        timer.resume()
    }

    func setMuted(_ value: Bool) { microphone.setMuted(value) }

    func authorizedInput(_ packet: LiveAudioPacket) -> Data? {
        microphone.authorize(packet.chunk.pcm, token: packet.chunk.token)
    }

    @MainActor
    func play(_ pcm: Data) async throws -> Bool {
        guard !pcm.isEmpty, pcm.count % 2 == 0, pcm.count / 2 <= LivePlaybackAdmission.maximumSamples else {
            throw VoiceProtocolError.malformed
        }
        let identity = lock.withLock { generation }
        return try await LivePlaybackAdmission.submit {
            lock.withLock {
                guard generation == identity else { return .invalidated }
                guard queued + pcm.count / 2 <= LivePlaybackAdmission.maximumSamples else { return .busy }
                queued += pcm.count / 2
                queue.async { [weak self] in self?.schedule(pcm, identity: identity) }
                return .accepted
            }
        }
    }

    private func schedule(_ pcm: Data, identity: UUID) {
        lock.lock(); defer { lock.unlock() }
        guard identity == generation, let player,
              let format = AVAudioFormat(commonFormat: .pcmFormatFloat32, sampleRate: 24_000, channels: 1, interleaved: false),
              let buffer = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: AVAudioFrameCount(pcm.count / 2)) else { return }
        buffer.frameLength = buffer.frameCapacity
        var energy: Float = 0
        pcm.withUnsafeBytes { raw in
            for index in 0..<pcm.count / 2 {
                let value = Float(Int16(littleEndian: raw.loadUnaligned(fromByteOffset: index * 2, as: Int16.self))) / 32_768
                buffer.floatChannelData![0][index] = value
                energy += value * value
            }
        }
        outputLevel = min(1, sqrt(energy / Float(pcm.count / 2)) / 0.12)
        player.scheduleBuffer(buffer, completionCallbackType: .dataPlayedBack) { [weak self] _ in
            guard let self else { return }
            lock.lock(); defer { lock.unlock() }
            guard identity == generation else { return }
            played += pcm.count / 2
            queued -= pcm.count / 2
            if queued == 0 { outputLevel = 0 }
        }
        if queued >= 3_600 { player.play() }
        if !startupPending {
            startupPending = true
            queue.asyncAfter(deadline: .now() + .milliseconds(150)) { [weak self] in
                guard let self else { return }
                lock.lock(); defer { lock.unlock() }
                if identity == generation { self.player?.play() }
            }
        }
    }

    func position() -> LiveAudioPosition {
        lock.lock(); defer { lock.unlock() }
        return LiveAudioPosition(playedSamples: played, queuedSamples: queued, discardedSamples: discarded,
            inputLevel: microphone.inputLevel, outputLevel: outputLevel)
    }

    func clearPlayback() {
        lock.lock()
        generation = UUID()
        discarded += queued
        queued = 0
        outputLevel = 0
        startupPending = false
        lock.unlock()
        // Dispatch asynchronously: sync may execute inline on the UI thread, where
        // AVAudioPlayerNode.stop can wait for its playback timer and freeze End Call.
        queue.async { [self] in player?.stop() }
    }

    @discardableResult func stop() -> Task<Void, Never> {
        // Fence capture and queued playback immediately, before asynchronous native teardown.
        microphone.stop()
        clearPlayback()
        return Task {
            await withCheckedContinuation { (completion: CheckedContinuation<Void, Never>) in
                queue.async { [self] in
                    timer?.cancel()
                    timer = nil
                    packets?.finish()
                    packets = nil
                    observations.forEach(NotificationCenter.default.removeObserver)
                    observations.removeAll()
                    engine?.inputNode.removeTap(onBus: 0)
                    engine?.stop()
                    engine = nil
                    player = nil
                    if ownsSession { try? AVAudioSession.sharedInstance().setActive(false, options: .notifyOthersOnDeactivation) }
                    ownsSession = false
                    failure = nil
                    completion.resume()
                }
            }
        }
    }
}
