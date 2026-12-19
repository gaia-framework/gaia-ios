import GaiaSDK
import Foundation

struct LiveMicrophoneChunk: Sendable {
    let pcm: Data
    let token: UUID
    let muted: Bool
}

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

/// Bounded PCM handoff from the native tap. Local mute changes the generation before any queued audio can leave.
final class LiveMicrophoneBuffer: @unchecked Sendable {
    private let lock = NSLock()
    private var bytes = Data()
    private var identity: UUID?
    private var muted = false
    private var level: Float = 0
    // Native taps arrive in batches of at least 100 ms. Reserve one 40 ms frame
    // for conversion padding and pacing jitter, while keeping capture bounded to 200 ms.
    private static let maximumBufferedBytes = 9_600

    var isActive: Bool { lock.withLock { identity != nil } }
    var token: UUID? { lock.lock(); defer { lock.unlock() }; return muted ? nil : identity }
    var inputLevel: Float { lock.lock(); defer { lock.unlock() }; return muted ? 0 : level }

    func start(muted: Bool) {
        lock.lock(); defer { lock.unlock() }
        erase()
        identity = UUID()
        self.muted = muted
    }

    func setMuted(_ value: Bool) {
        lock.lock(); defer { lock.unlock() }
        muted = value
        if identity != nil { identity = UUID() }
        erase()
    }

    func append(_ pcm: Data, token: UUID, level: Float) throws {
        lock.lock(); defer { lock.unlock() }
        guard identity == token, !muted else { return }
        guard !pcm.isEmpty, pcm.count % 2 == 0, bytes.count + pcm.count <= Self.maximumBufferedBytes else {
            erase()
            throw VoiceProtocolError.overloaded
        }
        bytes.append(pcm)
        self.level = level
    }

    func takeChunk() -> Data? { takePacket()?.pcm }

    func takePacket() -> LiveMicrophoneChunk? {
        lock.lock(); defer { lock.unlock() }
        guard let identity else { return nil }
        guard !muted, bytes.count >= 1_920 else {
            return LiveMicrophoneChunk(pcm: Data(repeating: 0, count: 1_920), token: identity, muted: muted)
        }
        let packetRange = bytes.startIndex..<bytes.index(bytes.startIndex, offsetBy: 1_920)
        let chunk = Data(bytes[packetRange])
        bytes.resetBytes(in: packetRange)
        bytes.removeFirst(1_920)
        return LiveMicrophoneChunk(pcm: chunk, token: identity, muted: false)
    }

    /// Recheck privacy at the transport boundary, including packets queued before mute.
    func authorize(_ pcm: Data, token: UUID) -> Data? {
        lock.lock(); defer { lock.unlock() }
        guard identity != nil else { return nil }
        return !muted && identity == token ? pcm : Data(repeating: 0, count: pcm.count)
    }

    /// Only the first observer of a failure should initiate recovery.
    @discardableResult func stop() -> Bool {
        lock.lock(); defer { lock.unlock() }
        guard identity != nil else { return false }
        identity = nil
        erase()
        return true
    }

    private func erase() {
        if !bytes.isEmpty { bytes.resetBytes(in: bytes.indices) }
        bytes.removeAll(keepingCapacity: false)
        level = 0
    }
}
