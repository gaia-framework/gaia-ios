import GaiaSDK
import AVFoundation
import Foundation
import OSLog

struct LiveAudioPosition: Sendable {
    let playedSamples: Int
    let queuedSamples: Int
    let discardedSamples: Int
    let inputLevel: Float
    let outputLevel: Float
}

/// Route notifications from activating our own audio session can arrive after
/// the engine starts. Only coalesce them if the running graph still matches.
struct LiveAudioRoute: Equatable, Sendable {
    let inputs: [String]
    let outputs: [String]
    let sampleRate: Double
    let inputChannels: Int
    let outputChannels: Int
    let category: AVAudioSession.Category
    let mode: AVAudioSession.Mode

    static func current(_ session: AVAudioSession) -> Self {
        let route = session.currentRoute
        return Self(inputs: route.inputs.map(\.uid), outputs: route.outputs.map(\.uid),
                    sampleRate: session.sampleRate, inputChannels: session.inputNumberOfChannels,
                    outputChannels: session.outputNumberOfChannels, category: session.category, mode: session.mode)
    }

    func permitsReconfiguration(reason: AVAudioSession.RouteChangeReason?, current: Self) -> Bool {
        guard reason == .categoryChange || reason == .routeConfigurationChange else { return false }
        return !inputs.isEmpty && !outputs.isEmpty && current == self
    }
}

/// The tap can use a different PCM format from the hardware session.
private struct LiveTapFormat: Equatable, Sendable {
    let rate: Double
    let channels: AVAudioChannelCount
    let encoding: AVAudioCommonFormat
    let interleaved: Bool

    init(_ format: AVAudioFormat) {
        rate = format.sampleRate
        channels = format.channelCount
        encoding = format.commonFormat
        interleaved = format.isInterleaved
    }
}

struct LiveAudioStartup {
    private let deadline: ContinuousClock.Instant
    private var attempted = false

    init(now: ContinuousClock.Instant = .now) {
        deadline = now.advanced(by: .seconds(1))
    }

    mutating func allowRestart(now: ContinuousClock.Instant = .now) -> Bool {
        guard !attempted, now <= deadline else { return false }
        attempted = true
        return true
    }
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
    private var startup = LiveAudioStartup()

    enum PlaybackMeasurement: Sendable {
        case queued
        case discarded
        case played(TimeInterval, TimeInterval)
    }

    private var firstPlayback: (@Sendable (PlaybackMeasurement) -> Void)?
    private var queuedAt: TimeInterval?

    init(firstPlayback: (@Sendable (PlaybackMeasurement) -> Void)? = nil) {
        self.firstPlayback = firstPlayback
    }

    // Each connected session gets a new audio engine. Arm its microphone before
    // yielding so a concurrent mute or hang-up cannot be undone by startup.
    @MainActor func start(muted: Bool, onFailure: @escaping @Sendable (Error) -> Void) async throws -> AsyncStream<LiveAudioPacket> {
        let stream = AsyncStream<LiveAudioPacket>(bufferingPolicy: .bufferingOldest(4)) { packets = $0 }
        microphone.start(muted: muted)
        try await withCheckedThrowingContinuation { (completion: CheckedContinuation<Void, Error>) in
            queue.async { [self] in
                do {
                    guard microphone.isActive else { throw VoiceProtocolError.notReady }
                    failure = onFailure
                    try configureEngine()
                    beginPacing()
                    completion.resume()
                } catch {
                    microphone.stop()
                    failure = nil
                    completion.resume(throwing: error)
                }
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
        guard inputFormat.sampleRate.isFinite, inputFormat.sampleRate > 0, inputFormat.channelCount > 0,
              let converter = AVAudioConverter(from: inputFormat, to: format) else { throw VoiceProtocolError.incompatible }
        // Apple's tap API supports 100–400 ms buffers, independent of the 40 ms wire frames.
        let tapFrames = AVAudioFrameCount(ceil(inputFormat.sampleRate * 0.1))
        engine.inputNode.installTap(onBus: 0, bufferSize: tapFrames, format: inputFormat) { [weak self] buffer, _ in
            self?.capture(buffer, converter: converter, format: format)
        }
        engine.prepare()
        let activeRoute = LiveAudioRoute.current(session)
        let tapFormat = LiveTapFormat(inputFormat)
        let center = NotificationCenter.default
        // Enabling VoiceProcessingIO can stop a freshly started graph. A route
        // and an engine notification can describe the same transition.
        observations.append(center.addObserver(forName: .AVAudioEngineConfigurationChange, object: engine,
                                               queue: nil) { [weak self, weak engine] _ in
            self?.checkEngine(engine, route: activeRoute, tapFormat: tapFormat)
        })
        observations.append(center.addObserver(forName: AVAudioSession.routeChangeNotification,
                                               object: session, queue: nil) { [weak self, weak engine] note in
            let raw = note.userInfo?[AVAudioSessionRouteChangeReasonKey] as? UInt
            let reason = raw.flatMap(AVAudioSession.RouteChangeReason.init(rawValue:))
            guard let session = note.object as? AVAudioSession,
                  activeRoute.permitsReconfiguration(reason: reason, current: .current(session)) else {
                self?.invalidateCapture()
                return
            }
            self?.checkEngine(engine, route: activeRoute, tapFormat: tapFormat)
        })
        for name in [AVAudioSession.interruptionNotification,
                     AVAudioSession.mediaServicesWereResetNotification] {
            observations.append(center.addObserver(forName: name, object: session, queue: nil) { [weak self] _ in
                self?.invalidateCapture()
            })
        }
        try startEngine(engine)
        startup = LiveAudioStartup()
    }

    private func startEngine(_ engine: AVAudioEngine) throws {
        guard microphone.isActive else { throw VoiceProtocolError.notReady }
        try engine.start()
        // Stop may revoke capture while the native start call is blocking.
        guard microphone.isActive else {
            engine.stop()
            throw VoiceProtocolError.notReady
        }
        guard engine.isRunning else { throw VoiceProtocolError.notReady }
    }

    private func invalidateCapture(_ error: Error = VoiceProtocolError.notReady) {
        // Notifications and taps can arrive together, off the graph queue.
        // Revoke immediately, but only read the callback on its owning queue.
        guard microphone.stop() else { return }
        queue.async { [weak self] in self?.failure?(error) }
    }

    private func checkEngine(_ engine: AVAudioEngine?, route: LiveAudioRoute, tapFormat: LiveTapFormat) {
        // Do not restart an audio unit on its own configuration callback thread.
        queue.async { [weak self, weak engine] in
            guard let self, let engine, self.engine === engine, microphone.isActive else { return }
            func matchesGraph() -> Bool {
                LiveAudioRoute.current(.sharedInstance()) == route &&
                    LiveTapFormat(engine.inputNode.outputFormat(forBus: 0)) == tapFormat
            }
            guard matchesGraph() else { invalidateCapture(); return }
            guard !engine.isRunning else { return }
            guard startup.allowRestart() else { invalidateCapture(); return }
            do {
                try startEngine(engine)
                if !matchesGraph() { invalidateCapture() }
            } catch { invalidateCapture() }
        }
    }

    private func capture(_ input: AVAudioPCMBuffer, converter: AVAudioConverter, format: AVAudioFormat) {
        guard let token = microphone.token else { return }
        guard LiveTapFormat(input.format) == LiveTapFormat(converter.inputFormat) else {
            invalidateCapture()
            return
        }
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
        guard status != .error, error == nil else {
            invalidateCapture((error as Error?) ?? VoiceProtocolError.malformed)
            return
        }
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
        catch { invalidateCapture(error) }
    }

    private func beginPacing() {
        let started = DispatchTime.now().uptimeNanoseconds
        let timer = DispatchSource.makeTimerSource(queue: queue)
        timer.schedule(deadline: .now() + .milliseconds(40), repeating: .milliseconds(40), leeway: .milliseconds(2))
        timer.setEventHandler { [weak self] in
            guard let self, let chunk = microphone.takePacket() else { return }
            let packet = LiveAudioPacket(chunk: chunk, capturedAtMs: Double(DispatchTime.now().uptimeNanoseconds - started) / 1_000_000)
            if case .dropped(let dropped)? = packets?.yield(packet), !dropped.chunk.muted {
                invalidateCapture(VoiceProtocolError.overloaded)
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
            admit(pcm, identity: identity)
        }
    }

    private func admit(_ pcm: Data, identity: UUID) -> LivePlaybackAdmission {
        lock.withLock {
            guard generation == identity else { return .invalidated }
            guard queued + pcm.count / 2 <= LivePlaybackAdmission.maximumSamples else { return .busy }
            if let firstPlayback, queuedAt == nil {
                queuedAt = ProcessInfo.processInfo.systemUptime
                firstPlayback(.queued)
            }
            queued += pcm.count / 2
            queue.async { [weak self] in self?.schedule(pcm, identity: identity) }
            return .accepted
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
        let hasSignal = energy > 0
        player.scheduleBuffer(buffer, completionCallbackType: .dataPlayedBack) { [weak self] _ in
            guard let self else { return }
            lock.lock(); defer { lock.unlock() }
            guard identity == generation else { return }
            if hasSignal, let firstPlayback, let queuedAt {
                self.firstPlayback = nil
                firstPlayback(.played(queuedAt, ProcessInfo.processInfo.systemUptime))
            }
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
        if queuedAt != nil { firstPlayback?(.discarded) }
        queuedAt = nil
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
