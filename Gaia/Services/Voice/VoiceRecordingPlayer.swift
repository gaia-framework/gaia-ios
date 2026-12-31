import GaiaSDK
import AVFoundation
import Combine
import Foundation

protocol VoiceAudioMediaResolving {
    func getMedia(id: String) async throws -> MediaItem
}
extension MediaLibraryService: VoiceAudioMediaResolving {}

@MainActor protocol VoiceRecordingPlayback: AnyObject {
    func play()
    func stop()
}
enum VoiceRecordingPlaybackFailure { case expiredAccess, unavailable }

/// Streams a bounded playlist; resolve each segment again when it starts.
@MainActor final class VoiceRecordingPlayer: ObservableObject {
    @Published private(set) var mediaId: String?
    @Published private(set) var error: String?
    @Published private(set) var preparing = false
    @Published private(set) var notice: String?
    private var preparation: Task<Void, Never>?
    private var clipWait: Task<Void, Never>?
    private var clipObserver: NSObjectProtocol?
    private var player: VoiceRecordingPlayback?

    // Music controls share the signed-URL refresh and single-player lifecycle with saved voice clips.
    var streamingPlayer: AVPlayer? { (player as? NativeVoiceRecordingPlayback)?.player }

    private var segmentGeneration = UUID()
    typealias PlaybackFactory = @MainActor (URL, @escaping () -> Void, @escaping (VoiceRecordingPlaybackFailure) -> Void) -> VoiceRecordingPlayback
    private let makePlayback: PlaybackFactory
    private var generation = UUID()
    private var remaining: [String] = []
    private var sessionEnding: AnyCancellable?
    private static weak var active: VoiceRecordingPlayer?

    init(makePlayback: @escaping PlaybackFactory = { url, finished, failed in
        NativeVoiceRecordingPlayback(url: url, finished: finished, failed: failed)
    }) {
        self.makePlayback = makePlayback
        sessionEnding = NotificationCenter.default.publisher(for: .gaiaSessionEnding).sink { [weak self] _ in
            MainActor.assumeIsolated { self?.stop() }
        }
    }

    static func stopCurrent() { active?.stop() }

    func playEntry(sessionId: String, entryId: String, voice: VoiceService, media: MediaLibraryService) {
        stop()
        guard !VoiceSessionManager.hasActiveCall else {
            notice = "End the active voice call before replaying saved audio."
            return
        }
        Self.active?.stop()
        Self.active = self
        let expected = generation
        preparing = true
        clipObserver = NotificationCenter.default.addObserver(forName: VoiceClipUpdate.notification, object: nil, queue: .main) { [weak self] event in
            guard let update = event.object as? VoiceClipUpdate,
                  update.sessionId == sessionId, update.entryId == entryId else { return }
            MainActor.assumeIsolated {
                guard let self, self.generation == expected else { return }
                self.clipWait?.cancel()
            }
        }
        preparation = Task {
            defer { if generation == expected { preparing = false; preparation = nil; clearClipWait() } }
            do {
                let deadline = ContinuousClock.now.advanced(by: .seconds(30))
                var revision = -1
                while ContinuousClock.now < deadline {
                    let clip = try await voice.entryReplay(sessionId: sessionId, entryId: entryId)
                    try Task.checkCancellation()
                    guard generation == expected, !VoiceSessionManager.hasActiveCall else { return }
                    switch try clip.disposition(session: sessionId, entry: entryId, minimumRevision: revision) {
                    case .callRecording:
                        notice = "No separate recording is available. Open call recordings to listen to the call."
                        return
                    case .preparing(let currentRevision):
                        revision = currentRevision
                        notice = "Preparing message audio…"
                        let waiting = Task<Void, Never> { try? await Task.sleep(nanoseconds: 750_000_000) }
                        clipWait = waiting
                        await waiting.value
                        try Task.checkCancellation()
                    case .unavailable(let disabled):
                        notice = disabled ? "Message recording is disabled." : "This message recording is unavailable."
                        return
                    case .ready(let id, let partial):
                        notice = partial ? "Original audio · Partial coverage" : "Original audio"
                        remaining = [id]
                        await next(service: media, expected: expected)
                        return
                    }
                }
                notice = "The recording is still preparing. Try again shortly."
            } catch is CancellationError {
                // Cancellation needs no error message.
            } catch {
                if generation == expected { self.error = "The original recording is unavailable. Open call recordings to refresh or export saved audio." }
            }
        }
    }

    func play(_ id: String, service: VoiceAudioMediaResolving) async {
        await play([id], service: service)
    }

    func play(_ ids: [String], service: VoiceAudioMediaResolving) async {
        stop()
        guard !VoiceSessionManager.hasActiveCall else {
            notice = "End the active voice call before replaying saved audio."
            return
        }
        Self.active?.stop()
        Self.active = self
        remaining = Array(ids.prefix(10_000))
        await next(service: service, expected: generation)
    }

    private func next(service: VoiceAudioMediaResolving, expected: UUID) async {
        guard generation == expected else { return }
        clearPlayer()
        guard !remaining.isEmpty else { stop(); return }
        let id = remaining.removeFirst()
        await load(id, service: service, expected: expected, mayRefresh: true)
    }

    private func load(_ id: String, service: VoiceAudioMediaResolving, expected: UUID, mayRefresh: Bool) async {
        guard generation == expected else { return }
        clearPlayer()
        let segment = segmentGeneration
        mediaId = id
        preparing = true
        defer { if generation == expected, segmentGeneration == segment { preparing = false } }
        do {
            let media = try await service.getMedia(id: id)
            guard generation == expected, segmentGeneration == segment else { return }
            if Task.isCancelled { stop(); return }
            guard !VoiceSessionManager.hasActiveCall else { stop(); return }
            guard media.id == id, media.type == .audio, let url = media.temporaryURLValue,
                  url.scheme == "https", url.user == nil, url.password == nil else { throw VoiceProtocolError.incompatible }
            player = makePlayback(url, { [weak self] in
                Task { @MainActor in
                    guard let self, self.generation == expected, self.segmentGeneration == segment else { return }
                    await self.next(service: service, expected: expected)
                }
            }, { [weak self] failure in
                Task { @MainActor in
                    guard let self, self.generation == expected, self.segmentGeneration == segment else { return }
                    if case .expiredAccess = failure, mayRefresh {
                        await self.load(id, service: service, expected: expected, mayRefresh: false)
                    } else {
                        self.stop()
                        self.error = "Recording playback failed. Play again to refresh its access URL."
                    }
                }
            })
            player?.play()
        } catch {
            if generation == expected, segmentGeneration == segment {
                stop()
                if !(error is CancellationError) { self.error = "The recording is unavailable. Try refreshing its media access." }
            }
        }
    }

    func stop() {
        generation = UUID()
        preparation?.cancel(); preparation = nil; preparing = false; notice = nil
        clearClipWait()
        remaining = []
        clearPlayer()
        mediaId = nil; error = nil
        if Self.active === self { Self.active = nil }
    }

    private func clearClipWait() {
        clipWait?.cancel(); clipWait = nil
        if let clipObserver { NotificationCenter.default.removeObserver(clipObserver) }
        clipObserver = nil
    }

    private func clearPlayer() {
        segmentGeneration = UUID()
        player?.stop()
        player = nil
    }
}

@MainActor final class NativeVoiceRecordingPlayback: VoiceRecordingPlayback {
    fileprivate let player: AVPlayer
    private var status: NSKeyValueObservation?
    private var ended: NSObjectProtocol?
    private var failedToFinish: NSObjectProtocol?
    private var stopped = false
    private var reportingFailure = false
    private var failureProbe: Task<Void, Never>?
    init(url: URL, finished: @escaping () -> Void, failed: @escaping (VoiceRecordingPlaybackFailure) -> Void) {
        let item = AVPlayerItem(url: url)
        player = AVPlayer(playerItem: item)
        status = item.observe(\.status, options: [.new]) { [weak self] item, _ in
            Task { @MainActor in
                guard self?.stopped == false, item.status == .failed else { return }
                self?.reportFailure(item, url: url, failed: failed)
            }
        }
        failedToFinish = NotificationCenter.default.addObserver(forName: .AVPlayerItemFailedToPlayToEndTime, object: item, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated {
                guard self?.stopped == false else { return }
                self?.reportFailure(item, url: url, failed: failed)
            }
        }
        ended = NotificationCenter.default.addObserver(forName: .AVPlayerItemDidPlayToEndTime, object: item, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated {
                guard self?.stopped == false else { return }
                finished()
            }
        }
    }
    private func reportFailure(_ item: AVPlayerItem, url: URL, failed: @escaping (VoiceRecordingPlaybackFailure) -> Void) {
        guard !stopped, !reportingFailure else { return }
        reportingFailure = true
        let status = item.errorLog()?.events.last?.errorStatusCode
        let error = item.error as NSError?
        let authenticationRequired = error?.domain == NSURLErrorDomain && error?.code == NSURLErrorUserAuthenticationRequired
        if status == 401 || status == 403 || authenticationRequired {
            failed(.expiredAccess)
            return
        }
        // AVPlayer can hide the HTTP status inside a platform-specific media error.
        // Check the original signed GET, then cancel its body as soon as headers arrive.
        failureProbe = Task { [weak self] in
            let configuration = URLSessionConfiguration.ephemeral
            configuration.urlCache = nil
            configuration.requestCachePolicy = .reloadIgnoringLocalCacheData
            configuration.timeoutIntervalForRequest = 5
            configuration.timeoutIntervalForResource = 5
            let session = URLSession(configuration: configuration)
            defer { session.invalidateAndCancel() }
            var request = URLRequest(url: url)
            request.setValue("bytes=0-0", forHTTPHeaderField: "Range")
            do {
                let (_, response) = try await session.bytes(for: request)
                guard let self, !stopped, !Task.isCancelled else { return }
                let code = (response as? HTTPURLResponse)?.statusCode
                failed(code == 401 || code == 403 ? .expiredAccess : .unavailable)
            } catch {
                guard let self, !stopped, !Task.isCancelled else { return }
                failed(.unavailable)
            }
        }
    }
    func play() { player.play() }
    func stop() {
        stopped = true
        failureProbe?.cancel()
        failureProbe = nil
        status = nil
        if let ended { NotificationCenter.default.removeObserver(ended) }
        ended = nil
        if let failedToFinish { NotificationCenter.default.removeObserver(failedToFinish) }
        failedToFinish = nil
        player.pause()
        player.replaceCurrentItem(with: nil)
    }
}
