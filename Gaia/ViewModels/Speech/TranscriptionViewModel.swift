import GaiaSDK
import SwiftUI
import AVFoundation

/// Injectable transport keeps lifecycle ordering testable without a provider connection.
@MainActor
struct TranscriptionLiveConnection {
    var send: (URLSessionWebSocketTask.Message) async throws -> Void
    var receive: () async throws -> URLSessionWebSocketTask.Message
    var close: () -> Void
    var closeCode: () -> Int = { -1 }

    static func connect(_ request: URLRequest) -> Self {
        let socket = GaiaNetworkSession.current.webSocketTask(with: request)
        socket.resume()
        return Self(send: { try await socket.send($0) }, receive: { try await socket.receive() },
                    close: { socket.cancel(with: .goingAway, reason: nil) }, closeCode: { socket.closeCode.rawValue })
    }
}

@MainActor
final class TranscriptionViewModel: ObservableObject {
    @Published var capabilities: TranscriptionCapabilities?
    @Published var loading = false
    @Published var error: String?
    @Published var status = "Ready"
    @Published var result = TranscriptionResult()
    @Published var items: [TranscriptionItem] = []
    @Published var file: URL?
    @Published var fileName = ""
    @Published var level: Double = 0
    @Published var elapsed = 0
    @Published var recording = false
    @Published var events: [String] = []
    private let service: TranscriptionService
    private let input = TranscriptionAudioInput()
    private var operation: Task<Void, Never>?
    private var audioTask: Task<Void, Never>?
    private var timer: Task<Void, Never>?
    private var timeout: Task<Void, Never>?
    private var socket: TranscriptionLiveConnection?
    private var finalizationTask: Task<Void, Never>?
    private var commandTask: Task<Void, Never>?
    private let makeConnection: () throws -> TranscriptionLiveConnection
    private let microphone: () async throws -> AsyncThrowingStream<Data, Error>
    private let stopMicrophone: () -> Void
    private var generation = UUID()
    private var sequence = 0
    private var sessionID: String?
    private var frameLimit = 4800
    private var recorder: AVAudioRecorder?
    private var recordingURL: URL?
    private var ownsRecordingSession = false
    var active: Bool { ["Connecting", "Listening", "Finalizing", "Transcribing", "Requesting Microphone"].contains(status) }
    var finalText: String { items.filter(\.final).map(\.text).filter { !$0.isEmpty }.joined(separator: "\n") }
    var partialText: String { items.filter { !$0.final }.map(\.text).filter { !$0.isEmpty }.joined(separator: "\n") }
    init(service: TranscriptionService,
         makeConnection: (() throws -> TranscriptionLiveConnection)? = nil,
         microphone: (() async throws -> AsyncThrowingStream<Data, Error>)? = nil,
         stopMicrophone: (() -> Void)? = nil) {
        self.service = service
        self.makeConnection = makeConnection ?? { .connect(try service.socketRequest()) }
        let input = self.input
        self.microphone = microphone ?? { try await input.microphone() }
        self.stopMicrophone = stopMicrophone ?? { input.stop() }
    }

    func load() async {
        guard !loading, capabilities == nil else { return }
        loading = true; error = nil
        defer { loading = false }
        do { capabilities = try await service.capabilities() }
        catch { if !Task.isCancelled { self.error = error.localizedDescription } }
    }

    func selectFile(_ url: URL, model: TranscriptionModel?) {
        guard !active, !recording else { return }
        let access = url.startAccessingSecurityScopedResource()
        defer { if access { url.stopAccessingSecurityScopedResource() } }
        do {
            let size = try url.resourceValues(forKeys: [.fileSizeKey]).fileSize ?? 0
            guard size > 0, size <= (model?.maxUploadBytes ?? 26_214_400) else {
                throw TranscriptionError.message("Choose a nonempty audio file within the selected model’s upload limit.")
            }
            let destination = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString).appendingPathExtension(url.pathExtension)
            try FileManager.default.copyItem(at: url, to: destination)
            if let file { try? FileManager.default.removeItem(at: file) }
            file = destination; fileName = url.lastPathComponent; error = nil
        } catch { self.error = error.localizedDescription }
    }

    func transcribe(model: TranscriptionModel, options: TranscriptionOptions, stream: Bool) {
        guard !active, !recording, let file else { return }
        do { try validateFile(file, model: model) } catch { self.error = error.localizedDescription; return }
        cleanup(); generation = UUID(); let current = generation
        status = "Transcribing"; result = TranscriptionResult(); error = nil
        operation = Task {
            do {
                try await service.transcribe(file: file, options: options, stream: stream) { [weak self] result in
                    guard let self, self.generation == current else { return }; self.result = result
                }
                guard generation == current else { return }; status = "Completed"
            } catch {
                guard generation == current else { return }; fail(error)
            }
        }
    }

    func startLive(options: TranscriptionOptions, replay: Bool, model: TranscriptionModel) {
        guard !active, !recording else { return }
        if replay && file == nil { return }
        cleanup(); generation = UUID(); let current = generation
        status = "Connecting"; items = []; error = nil; events = []; elapsed = 0; sequence = 0; sessionID = nil
        frameLimit = max(2, min(4800, capabilities?.limits.maxFrameBytes ?? 4800) / 2 * 2)
        operation = Task {
            do {
                let ws = try makeConnection()
                guard generation == current else { ws.close(); return }
                socket = ws
                struct Configure: Encodable { let type = "transcription.configure"; let config: TranscriptionOptions }
                try await ws.send(.string(String(decoding: try JSONEncoder().encode(Configure(config: options)), as: UTF8.self)))
                timeout = Task {
                    try? await Task.sleep(for: .seconds(20))
                    guard !Task.isCancelled, generation == current, status == "Connecting" else { return }
                    fail(TranscriptionError.message("The transcription service did not connect. Please try again."))
                }
                while !Task.isCancelled {
                    let message = try await ws.receive()
                    guard generation == current else { return }
                    let data: Data
                    switch message { case .string(let text): data = Data(text.utf8); case .data(let bytes): data = bytes; @unknown default: continue }
                    let event = try JSONDecoder().decode(TranscriptionLiveEvent.self, from: data)
                    guard event.type.hasPrefix("transcription."), let eventSequence = event.sequence, eventSequence > sequence else { continue }
                    if let sessionID, event.sessionId != sessionID { continue }
                    sessionID = event.sessionId; sequence = eventSequence
                    events.append(event.type); events = Array(events.suffix(40))
                    if event.type == "transcription.failure" { throw TranscriptionError.message(event.message ?? "Live transcription failed.") }
                    items = TranscriptionItem.reconcile(items, event: event)
                    if event.type == "transcription.stopped" {
                        status = event.complete == true ? "Completed" : "Cancelled · incomplete"
                        generation = UUID() // Late send failures cannot overwrite a terminal event.
                        cleanup(); return
                    }
                    if event.type == "transcription.configured", status == "Connecting" {
                        timeout?.cancel(); status = replay ? "Listening" : "Requesting Microphone"
                        startTimer(current: current, model: model)
                        startAudio(current: current, replay: replay)
                    }
                }
            } catch { guard generation == current else { return }; fail(error) }
        }
    }

    private func startAudio(current: UUID, replay: Bool) {
        AudioService.shared.stopAudio()
        audioTask = Task {
            guard generation == current, active else { return }
            do {
                if replay, let file {
                    try await TranscriptionAudioInput.replay(file) { [weak self] data in
                        guard let self, self.generation == current, self.status == "Listening" else { throw CancellationError() }
                        try await self.sendAudio(data, current: current)
                    }
                    if generation == current, status == "Listening" { finishLive() }
                } else {
                    status = "Requesting Microphone"
                    let stream = try await microphone()
                    guard generation == current, status == "Requesting Microphone" else { return }
                    status = "Listening"
                    // Match React's ~100 ms audio batches. Sending every native tap
                    // separately can overwhelm the server's bounded per-frame work queue.
                    var pending = Data()
                    for try await data in stream {
                        try Task.checkCancellation()
                        pending.append(data)
                        while pending.count >= frameLimit {
                            try await sendAudio(Data(pending.prefix(frameLimit)), current: current)
                            pending = Data(pending.dropFirst(frameLimit))
                        }
                    }
                    if !pending.isEmpty { try await sendAudio(pending, current: current) }
                }
            } catch {
                if error is CancellationError, generation == current, status == "Finalizing" { return }
                if !Task.isCancelled, generation == current { fail(error) }
            }
        }
    }

    private func sendAudio(_ data: Data, current: UUID) async throws {
        guard generation == current, let socket, ["Listening", "Finalizing"].contains(status) else { throw CancellationError() }
        let samples = data.withUnsafeBytes { bytes in
            stride(from: 0, to: bytes.count - 1, by: 2).map { Double(Int16(littleEndian: bytes.loadUnaligned(fromByteOffset: $0, as: Int16.self))) / 32768 }
        }
        if !samples.isEmpty { level = min(1, sqrt(samples.reduce(0) { $0 + $1 * $1 } / Double(samples.count)) * 4) }
        for offset in stride(from: 0, to: data.count, by: frameLimit) {
            guard generation == current else { throw CancellationError() }
            try await socket.send(.data(data.subdata(in: offset..<min(data.count, offset + frameLimit))))
        }
    }

    func commit() {
        guard status == "Listening", let socket else { return }
        let current = generation
        let previous = commandTask
        commandTask = Task {
            await previous?.value
            guard generation == current, !Task.isCancelled else { return }
            do { try await socket.send(.string("{\"type\":\"transcription.commit\"}")) }
            catch { if generation == current { fail(error) } }
        }
    }
    func finishLive() {
        guard status == "Listening", let socket else { return }
        let current = generation
        let producer = audioTask
        let pendingCommand = commandTask
        status = "Finalizing"
        // Finish capture and drain its bounded queue. Cancelling an in-flight URLSession
        // send can tear down the socket before the server finalizes the transcript.
        stopMicrophone(); level = 0
        finalizationTask = Task {
            await producer?.value
            await pendingCommand?.value
            guard generation == current, !Task.isCancelled, status == "Finalizing" else { return }
            level = 0
            do { try await socket.send(.string("{\"type\":\"transcription.stop\"}")) }
            catch { if generation == current { fail(error) } }
        }
        timeout?.cancel()
        timeout = Task {
            try? await Task.sleep(for: .milliseconds((capabilities?.limits.finalizationMs ?? 15000) + 3000))
            guard !Task.isCancelled, generation == current, status == "Finalizing" else { return }
            fail(TranscriptionError.message("Finalization timed out. Received text is available to copy or share."))
        }
    }
    func cancel() {
        generation = UUID(); cleanup(); status = "Cancelled · incomplete"
    }
    private func fail(_ error: Error) {
        let networkError = error as NSError
        if let socket {
            events.append("Connection ended: \(networkError.domain) (\(networkError.code)), close \(socket.closeCode()), during \(status)")
            events = Array(events.suffix(40))
        }
        if socket?.closeCode() == 1009 {
            self.error = "The audio connection could not keep up. Received text is still available. Try again on a stable connection."
        } else if socket != nil && (networkError.domain == NSPOSIXErrorDomain || networkError.domain == NSURLErrorDomain) {
            self.error = "The connection ended before transcription finished. Any received text is still available to copy or share. Start a new session to try again."
        } else { self.error = error.localizedDescription }
        generation = UUID(); status = "Interrupted"; cleanup()
    }
    private func startTimer(current: UUID, model: TranscriptionModel) {
        let limit = min(model.maxSessionMs ?? Int.max, capabilities?.limits.sessionMs ?? 900000)
        timer = Task {
            while !Task.isCancelled {
                try? await Task.sleep(for: .seconds(1))
                guard !Task.isCancelled, generation == current else { return }
                elapsed += 1
                if elapsed * 1000 >= limit, status == "Listening" { finishLive() }
            }
        }
    }
    func record() {
        guard !active, !recording else { return }
        status = "Requesting Microphone"; error = nil
        let current = generation
        operation = Task {
            do {
                guard await AVAudioApplication.requestRecordPermission() else { throw TranscriptionError.message("Allow microphone access in iPhone Settings to record.") }
                try Task.checkCancellation()
                guard generation == current else { return }
                AudioService.shared.stopAudio()
                let session = AVAudioSession.sharedInstance()
                try session.setCategory(.record, mode: .default)
                try session.setActive(true)
                ownsRecordingSession = true
                let url = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString).appendingPathExtension("wav")
                recordingURL = url
                recorder = try AVAudioRecorder(url: url, settings: [AVFormatIDKey: kAudioFormatLinearPCM, AVSampleRateKey: 24000, AVNumberOfChannelsKey: 1, AVLinearPCMBitDepthKey: 16, AVLinearPCMIsFloatKey: false, AVLinearPCMIsBigEndianKey: false])
                guard recorder?.record() == true else { throw TranscriptionError.message("Recording could not start.") }
                recording = true; status = "Recording"; elapsed = 0
                timer = Task {
                    while !Task.isCancelled, recording {
                        try? await Task.sleep(for: .seconds(1))
                        guard !Task.isCancelled else { return }; elapsed += 1
                        if elapsed >= 60 { finishRecording() }
                    }
                }
            } catch { if generation == current { fail(error) } }
        }
    }
    func finishRecording() {
        guard recording else { return }
        recorder?.stop(); recorder = nil; recording = false; timer?.cancel(); ownsRecordingSession = false
        try? AVAudioSession.sharedInstance().setActive(false, options: .notifyOthersOnDeactivation)
        if let recordingURL {
            if let file { try? FileManager.default.removeItem(at: file) }
            file = recordingURL; fileName = "Voice Note.wav"; self.recordingURL = nil
        }
        status = "Ready"
    }
    private func validateFile(_ url: URL, model: TranscriptionModel) throws {
        let size = try url.resourceValues(forKeys: [.fileSizeKey]).fileSize ?? 0
        guard size > 0, size <= (model.maxUploadBytes ?? 26_214_400) else { throw TranscriptionError.message("This file exceeds the selected model’s upload limit.") }
        guard model.formats.contains(url.pathExtension.lowercased()) else { throw TranscriptionError.message("Choose one of these formats: \(model.formats.joined(separator: ", ")).") }
    }
    func clear() { guard !active, !recording else { return }; result = TranscriptionResult(); items = []; events = []; error = nil; status = "Ready" }
    func leave() { generation = UUID(); cleanup(); status = "Ready" }
    private func cleanup() {
        stopMicrophone(); audioTask?.cancel(); audioTask = nil
        finalizationTask?.cancel(); finalizationTask = nil
        commandTask?.cancel(); commandTask = nil
        operation?.cancel(); operation = nil
        timer?.cancel(); timer = nil; timeout?.cancel(); timeout = nil
        socket?.close(); socket = nil; level = 0
        if ownsRecordingSession {
            ownsRecordingSession = false
            recorder?.stop(); recorder = nil; recording = false
            try? AVAudioSession.sharedInstance().setActive(false, options: .notifyOthersOnDeactivation)
        }
        if let recordingURL { try? FileManager.default.removeItem(at: recordingURL); self.recordingURL = nil }
    }
    func discardImportedFile() { if let file { try? FileManager.default.removeItem(at: file); self.file = nil } }
}
