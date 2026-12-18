import GaiaSDK
import Foundation
#if canImport(OSLog)
import OSLog
#endif

/// One primary GAIA WebSocket, one ordered writer, bounded audio age. Recovery is owned by the session service.
actor LiveVoiceSocket {
    private struct Write {
        let data: Data
        let binary: Bool
        let muted: Bool
        let admittedAt: UInt64
        let authorize: (@Sendable () -> Data?)?
    }
    private var socket: URLSessionWebSocketTask?
    private var session: URLSession?
    private var authorization: WebSocketAuthorization?
    private var generation = UUID()
    private var reader: Task<Void, Never>?
    private var writer: Task<Void, Never>?
    private var pending: [Write] = []
    private var lastVideoAt: UInt64?
    private var queuedBytes = 0
    private var queuedAudioBytes = 0
    private var onFailure: (@Sendable (Error) async -> Void)?

    func open(request original: URLRequest, authorizationFactory: WebSocketAuthorizationFactory? = nil, onEvent: @escaping @Sendable (Data) async -> Void,
              onFailure: @escaping @Sendable (Error) async -> Void) throws {
        close()
        let request = try authorizationFactory?.negotiate(original) ?? original
        let identity = generation
        let configuration = ServerProfile.isSelectable ? GaiaNetworkSession.isolatedConfiguration : .ephemeral
        configuration.urlCache = nil
        configuration.requestCachePolicy = .reloadIgnoringLocalCacheData
        let session = URLSession(configuration: configuration, delegate: ServerProfile.isSelectable ? RefuseRedirects() : nil, delegateQueue: nil)
        let socket = session.webSocketTask(with: request)
        socket.maximumMessageSize = 524_288
        self.session = session
        self.socket = socket
        self.onFailure = onFailure
        do {
            authorization = try authorizationFactory?.make(request, send: { [weak self] data in
                guard let self else { throw VoiceProtocolError.notReady }
                try await self.sendRenewal(data, identity: identity)
            }, failed: { [weak self] _ in
                await self?.failed(NetworkError.httpError(statusCode: 401, message: "Voice authorization could not be renewed."), identity: identity)
            })
        } catch { close(); throw error }
        let authorization = self.authorization
        socket.resume()
        reader = Task { [weak self] in
            do {
                while !Task.isCancelled {
                    let message = try await socket.receive()
                    guard let self, await self.isCurrent(identity) else { return }
                    switch message {
                    case .string(let text):
                        let data = Data(text.utf8)
                        if await authorization?.consume(data) != true { await onEvent(data) }
                        else {
                            #if canImport(OSLog)
                            if let envelope = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
                               envelope["type"] as? String == "connection.auth.renewed" {
                                Logger(subsystem: "com.gaiaframework.gaia", category: "LiveVoice").notice("Authorization renewal acknowledged")
                            }
                            #endif
                        }
                    case .data: throw VoiceProtocolError.malformed
                    @unknown default: throw VoiceProtocolError.incompatible
                    }
                }
            } catch {
                await self?.failed(error, identity: identity)
            }
        }
    }

    private func sendRenewal(_ data: Data, identity: UUID) throws {
        guard isCurrent(identity) else { throw VoiceProtocolError.notReady }
        try send(data)
    }

    func send(_ data: Data, binary: Bool = false) throws {
        try enqueue(data, binary: binary)
    }

    /// Video has no backlog. Only use an idle writer and reserve its queue for voice and controls.
    func sendVideo(_ frame: LiveCameraFrame, codec: LiveVoiceProtocol, grant: LiveCameraGrant) async throws -> Bool {
        let now = DispatchTime.now().uptimeNanoseconds
        guard let socket, writer == nil, pending.isEmpty, grant.canSendFrame else { return false }
        guard grant.streamFps == codec.videoStreamFps else { return false }
        if case .jpeg = frame, let lastVideoAt, now - lastVideoAt < 1_000_000_000 { return false }

        let data = try codec.video(frame)
        let text = String(decoding: data, as: UTF8.self)
        guard grant.canSendFrame else { return false }
        lastVideoAt = now
        let identity = generation
        let send = Task {
            guard grant.canSendFrame, isCurrent(identity) else { return false }
            let timeout = writeTimeout(identity)
            defer { timeout.cancel() }
            try await socket.send(.string(text))
            return true
        }
        writer = Task {
            _ = await send.result
            await drain(identity)
        }
        return try await send.value
    }

    private func enqueue(_ data: Data, binary: Bool, muted: Bool = false, authorize: (@Sendable () -> Data?)? = nil) throws {
        guard socket != nil else { throw VoiceProtocolError.notReady }
        let limit = binary ? 4_832 : 16_384
        guard data.count <= limit, pending.count < 32, queuedBytes + data.count <= 32_768,
              !binary || queuedAudioBytes + data.count <= 7_808 else { throw VoiceProtocolError.overloaded }
        pending.append(Write(data: data, binary: binary, muted: muted, admittedAt: DispatchTime.now().uptimeNanoseconds, authorize: authorize))
        queuedBytes += data.count
        if binary { queuedAudioBytes += data.count }
        if writer == nil {
            let identity = generation
            writer = Task { await drain(identity) }
        }
    }

    /// Audio pacing and framing stay on the socket actor while SwiftUI uses MainActor.
    /// Capture ownership and mute are checked again before any packet is admitted.
    func sendMicrophone(_ stream: AsyncStream<LiveAudioPacket>, codec initialCodec: LiveVoiceProtocol,
                        startedAt: UInt64, audio: LiveVoiceAudio) async throws {
        let identity = generation
        var codec = initialCodec
        for await packet in stream {
            try Task.checkCancellation()
            guard isCurrent(identity), let pcm = audio.authorizedInput(packet) else { return }
            let elapsed = Double(DispatchTime.now().uptimeNanoseconds - startedAt) / 1_000_000
            guard try packet.shouldSend(elapsedMs: elapsed, writerBusy: writer != nil) else { continue }
            let frame = try codec.audio(pcm, capturedAtMs: packet.capturedAtMs)
            try enqueue(frame, binary: true, muted: packet.chunk.muted, authorize: {
                guard let allowed = audio.authorizedInput(packet) else { return nil }
                var current = frame
                current.replaceSubrange((current.count - allowed.count)..<current.count, with: allowed)
                return current
            })
        }
    }

    private func drain(_ identity: UUID) async {
        while isCurrent(identity), !Task.isCancelled, !pending.isEmpty {
            let write = pending.removeFirst()
            queuedBytes -= write.data.count
            if write.binary { queuedAudioBytes -= write.data.count }
            if write.binary && DispatchTime.now().uptimeNanoseconds - write.admittedAt > 160_000_000 {
                if write.muted { continue }
                await failed(VoiceProtocolError.overloaded, identity: identity)
                return
            }
            // Local mute can occur after queue admission. Fence the final write too.
            let data: Data
            if let authorize = write.authorize {
                guard let allowed = authorize() else { continue }
                data = allowed
            } else { data = write.data }
            guard let socket else { return }
            let timeout = writeTimeout(identity)
            do {
                if write.binary { try await socket.send(.data(data)) }
                else {
                    guard let text = String(data: data, encoding: .utf8) else { throw VoiceProtocolError.malformed }
                    try await socket.send(.string(text))
                }
                timeout.cancel()
            } catch {
                timeout.cancel()
                await failed(error, identity: identity)
                return
            }
        }
        if generation == identity { writer = nil }
    }

    private func writeTimeout(_ identity: UUID) -> Task<Void, Never> {
        Task { [weak self] in
            do { try await Task.sleep(for: .seconds(5)) } catch { return }
            await self?.failed(VoiceProtocolError.overloaded, identity: identity)
        }
    }

    private func isCurrent(_ identity: UUID) -> Bool { identity == generation && socket != nil }

    func discardQueuedAudio() {
        let removed = pending.filter(\.binary).reduce(0) { $0 + $1.data.count }
        pending.removeAll(where: \.binary)
        queuedBytes -= removed
        queuedAudioBytes = 0
    }

    private func failed(_ error: Error, identity: UUID) async {
        guard isCurrent(identity) else { return }
        let callback = onFailure
        let status = (socket?.response as? HTTPURLResponse)?.statusCode
        close()
        if let status, status == 401 || status == 403 {
            await callback?(NetworkError.httpError(statusCode: status, message: "Voice authorization is no longer valid."))
        } else { await callback?(error) }
    }

    func close() {
        generation = UUID()
        authorization?.dispose(); authorization = nil
        reader?.cancel()
        writer?.cancel()
        reader = nil
        writer = nil
        pending.removeAll()
        lastVideoAt = nil
        queuedBytes = 0
        queuedAudioBytes = 0
        socket?.cancel(with: .goingAway, reason: nil)
        socket = nil
        session?.invalidateAndCancel()
        session = nil
        onFailure = nil
    }
}
