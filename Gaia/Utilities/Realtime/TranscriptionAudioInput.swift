import GaiaSDK
@preconcurrency import AVFoundation

/// Independent audio capture for STT. It never shares the voice-call engine or socket.
@MainActor
final class TranscriptionAudioInput {
    private var engine: AVAudioEngine?
    private var continuation: AsyncThrowingStream<Data, Error>.Continuation?
    private static let format = AVAudioFormat(commonFormat: .pcmFormatInt16, sampleRate: 24000, channels: 1, interleaved: true)!

    func microphone() async throws -> AsyncThrowingStream<Data, Error> {
        guard await AVAudioApplication.requestRecordPermission() else {
            throw TranscriptionError.message("Microphone access is disabled. Allow it in iPhone Settings to record speech.")
        }
        try Task.checkCancellation()
        let session = AVAudioSession.sharedInstance()
        try session.setCategory(.record, mode: .measurement, options: [.allowBluetoothHFP])
        try session.setActive(true)
        let engine = AVAudioEngine()
        self.engine = engine
        let input = engine.inputNode
        let source = input.outputFormat(forBus: 0)
        guard source.sampleRate > 0, source.channelCount > 0,
              let converter = AVAudioConverter(from: source, to: Self.format) else {
            stop(); throw TranscriptionError.message("No microphone input is available.")
        }
        converter.primeMethod = .none
        let pair = AsyncThrowingStream<Data, Error>.makeStream(bufferingPolicy: .bufferingOldest(32))
        continuation = pair.continuation
        let outputFormat = Self.format
        input.installTap(onBus: 0, bufferSize: 2048, format: source) { buffer, _ in
            do {
                let data = try Self.convert(buffer, converter: converter, outputFormat: outputFormat)
                if case .dropped = pair.continuation.yield(data) {
                    pair.continuation.finish(throwing: TranscriptionError.message("The connection cannot keep up with microphone audio. Try again on a stronger connection."))
                }
            } catch { pair.continuation.finish(throwing: error) }
        }
        do { try engine.start() } catch { stop(); throw error }
        return pair.stream
    }

    nonisolated private static func convert(_ buffer: AVAudioPCMBuffer, converter: AVAudioConverter, outputFormat: AVAudioFormat) throws -> Data {
        let capacity = AVAudioFrameCount(ceil(Double(buffer.frameLength) * outputFormat.sampleRate / buffer.format.sampleRate) + 32)
        guard let output = AVAudioPCMBuffer(pcmFormat: outputFormat, frameCapacity: capacity) else {
            throw TranscriptionError.message("Could not prepare microphone audio.")
        }
        var supplied = false
        var error: NSError?
        converter.convert(to: output, error: &error) { _, status in
            if supplied { status.pointee = .noDataNow; return nil }
            supplied = true; status.pointee = .haveData; return buffer
        }
        if let error { throw error }
        guard let samples = output.int16ChannelData else { return Data() }
        return Data(bytes: samples[0], count: Int(output.frameLength) * 2)
    }

    /// AVAudioFile/Converter reads incrementally, keeping long replay files out of memory.
    static func replay(_ url: URL, send: @escaping @MainActor (Data) async throws -> Void) async throws {
        let file = try AVAudioFile(forReading: url)
        guard let converter = AVAudioConverter(from: file.processingFormat, to: format),
              let input = AVAudioPCMBuffer(pcmFormat: file.processingFormat, frameCapacity: 4096) else {
            throw TranscriptionError.message("This audio cannot be replayed live. Try an M4A or WAV recording.")
        }
        converter.primeMethod = .none
        let clock = ContinuousClock()
        let start = clock.now
        var samplesSent = 0
        while file.framePosition < file.length {
            try Task.checkCancellation()
            try file.read(into: input)
            let data = try convert(input, converter: converter, outputFormat: format)
            for offset in stride(from: 0, to: data.count, by: 4800) {
                try Task.checkCancellation()
                let chunk = data.subdata(in: offset..<min(offset + 4800, data.count))
                try await send(chunk)
                samplesSent += chunk.count / 2
                try await clock.sleep(until: start.advanced(by: .seconds(Double(samplesSent) / 24000)))
            }
        }
    }

    func stop() {
        if let engine {
            engine.inputNode.removeTap(onBus: 0)
            engine.stop()
            self.engine = nil
            try? AVAudioSession.sharedInstance().setActive(false, options: .notifyOthersOnDeactivation)
        }
        continuation?.finish()
        continuation = nil
    }
}
