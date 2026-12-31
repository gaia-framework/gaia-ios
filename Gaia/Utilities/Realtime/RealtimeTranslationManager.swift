import Foundation
import AVFoundation
import Combine
import UIKit

struct RealtimeTranslationClientConfiguration: Sendable {
    let targetLanguage: String
    let model: String?
    let noiseReductionEnabled: Bool
    let playTranslatedAudio: Bool
}

private struct RealtimeTranslationConfigureEnvelope: Encodable {
    struct Payload: Encodable {
        let targetLanguage: String
        let model: String?
        let noiseReductionEnabled: Bool
    }

    let type = "realtime.translation.configure"
    let payload: Payload
}

final class RealtimeTranslationManager: GaiaWebSocketDelegate, ObservableObject, @unchecked Sendable {
    @Published var connectionStatus: String = "Disconnected"
    @Published var sourceTranscript: String = ""
    @Published var translatedTranscript: String = ""
    @Published var events: [String] = []
    @Published var isConnected = false
    @Published var isListening = false
    @Published var isMuted = false
    @Published var audioLevel: CGFloat = 0
    @Published var translatedAudioLevel: CGFloat = 0
    @Published var translatedAudioByteCount = 0
    @Published var sessionDuration: TimeInterval = 0
    @Published var errorMessage: String?
    @Published var savedAudioURL: URL?

    private var webSocketTask: URLSessionWebSocketTask?
    private lazy var urlSession: URLSession = {
        let configuration = ServerProfile.isSelectable ? GaiaNetworkSession.isolatedConfiguration : .default
        return URLSession(configuration: configuration, delegate: self, delegateQueue: nil)
    }()

    private var configuration: RealtimeTranslationClientConfiguration?
    private var hasSentConfigure = false
    private var isDisconnecting = false
    private var isRecording = false
    private var sessionTimer: DispatchSourceTimer?

    private let audioEngine = AVAudioEngine()
    private let player = AVAudioPlayerNode()
    private var playerFormat: AVAudioFormat?
    private var translatedAudioData = Data()
    private let audioSampleRate: Double = 24000
    private let smoothingFactor: CGFloat = 0.28

    func connect(with request: URLRequest, configuration: RealtimeTranslationClientConfiguration) {
        disconnect(resetTranscripts: false)

        self.configuration = configuration
        hasSentConfigure = false
        isDisconnecting = false
        translatedAudioData.removeAll(keepingCapacity: true)

        DispatchQueue.main.async {
            self.connectionStatus = "Connecting"
            self.isConnected = true
            self.errorMessage = nil
            self.savedAudioURL = nil
            self.events = []
            self.appendEvent("Opening realtime translation socket.")
        }

        webSocketTask = urlSession.webSocketTask(with: request)
        webSocketTask?.resume()
        listenForMessages()
    }

    func disconnect(resetTranscripts: Bool = false) {
        isDisconnecting = true
        stopTimer()
        stopRecording()
        stopPlayback()
        webSocketTask?.cancel(with: .goingAway, reason: nil)
        webSocketTask = nil
        hasSentConfigure = false

        DispatchQueue.main.async {
            self.connectionStatus = "Disconnected"
            self.isConnected = false
            self.isListening = false
            self.audioLevel = 0
            self.translatedAudioLevel = 0
            self.sessionDuration = 0
            if resetTranscripts {
                self.clearTranscripts()
            }
        }
    }

    func clearTranscripts() {
        sourceTranscript = ""
        translatedTranscript = ""
        translatedAudioData.removeAll(keepingCapacity: true)
        savedAudioURL = nil
        translatedAudioByteCount = 0
        appendEvent("Cleared translation transcript and audio.")
    }

    func setPlayTranslatedAudio(_ isEnabled: Bool) {
        configuration = configuration.map {
            RealtimeTranslationClientConfiguration(
                targetLanguage: $0.targetLanguage,
                model: $0.model,
                noiseReductionEnabled: $0.noiseReductionEnabled,
                playTranslatedAudio: isEnabled
            )
        }

        if !isEnabled {
            stopPlayback()
        }
    }

    func saveTranslatedAudio(targetLanguage: String) throws -> URL {
        guard !translatedAudioData.isEmpty else {
            throw NSError(domain: "RealtimeTranslation", code: 0, userInfo: [NSLocalizedDescriptionKey: "No translated audio has been received yet."])
        }

        let formatter = DateFormatter()
        formatter.dateFormat = "yyyyMMdd-HHmmss"
        let sanitizedLanguage = targetLanguage.replacingOccurrences(of: "[^A-Za-z0-9_-]+", with: "-", options: .regularExpression)
        let fileName = "gaia-translation-\(sanitizedLanguage)-\(formatter.string(from: Date())).wav"
        let destinationURL = try clipsDirectory().appendingPathComponent(fileName)
        let wavData = makeWAVData(fromPCM16LE: translatedAudioData, sampleRate: Int(audioSampleRate), channels: 1)
        try wavData.write(to: destinationURL, options: [.atomic])

        DispatchQueue.main.async {
            self.savedAudioURL = destinationURL
            self.appendEvent("Saved translated audio.")
        }

        return destinationURL
    }

    private func listenForMessages() {
        webSocketTask?.receive { [weak self] result in
            guard let self else { return }

            switch result {
            case .failure(let error):
                self.stopTimer()
                self.stopRecording()
                self.stopPlayback()
                DispatchQueue.main.async {
                    self.isConnected = false
                    self.isListening = false
                    self.connectionStatus = self.isDisconnecting ? "Disconnected" : "Error"
                    if !self.isDisconnecting {
                        self.errorMessage = error.localizedDescription
                        self.appendEvent("WebSocket error: \(error.localizedDescription)")
                    }
                }
            case .success(.string(let message)):
                self.handleTextMessage(message)
                self.listenForMessages()
            case .success(.data(let data)):
                DispatchQueue.main.async {
                    self.appendEvent("Received binary data (\(data.count) bytes).")
                }
                self.listenForMessages()
            @unknown default:
                self.listenForMessages()
            }
        }
    }

    private func handleTextMessage(_ message: String) {
        guard let jsonData = message.data(using: .utf8),
              let object = try? JSONSerialization.jsonObject(with: jsonData) as? [String: Any],
              let type = object["type"] as? String else {
            DispatchQueue.main.async {
                self.appendEvent("Received invalid websocket JSON.")
            }
            return
        }

        switch type {
        case "realtime.translation.configured":
            DispatchQueue.main.async {
                self.connectionStatus = "Ready"
                self.appendEvent("Configured for \(self.configuration?.targetLanguage ?? "translation").")
            }
            startTimer()
            startRecording()

        case "session.created":
            DispatchQueue.main.async { self.appendEvent("Provider session created.") }

        case "session.updated":
            DispatchQueue.main.async { self.appendEvent("Provider session updated.") }

        case "realtime.translation.input_transcript.delta", "session.input_transcript.delta":
            if let delta = object["delta"] as? String {
                DispatchQueue.main.async { self.sourceTranscript += delta }
            }

        case "realtime.translation.input_transcript.done", "session.input_transcript.done":
            let transcript = object["transcript"] as? String
            DispatchQueue.main.async {
                if let transcript, !transcript.isEmpty {
                    self.sourceTranscript = self.sourceTranscript.isEmpty ? transcript : "\(self.sourceTranscript)\n\(transcript)"
                }
                self.appendEvent("Source transcript segment completed.")
            }

        case "realtime.translation.output_transcript.delta", "session.output_transcript.delta":
            if let delta = object["delta"] as? String {
                DispatchQueue.main.async { self.translatedTranscript += delta }
            }

        case "realtime.translation.output_transcript.done", "session.output_transcript.done":
            let transcript = object["transcript"] as? String
            DispatchQueue.main.async {
                if let transcript, !transcript.isEmpty {
                    self.translatedTranscript = self.translatedTranscript.isEmpty ? transcript : "\(self.translatedTranscript)\n\(transcript)"
                }
                self.appendEvent("Translated transcript segment completed.")
            }

        case "realtime.translation.output_audio.delta", "session.output_audio.delta":
            guard let base64Audio = object["delta"] as? String,
                  let audioData = Data(base64Encoded: base64Audio) else { return }
            translatedAudioData.append(audioData)
            updateTranslatedAudioLevel(from: audioData)
            DispatchQueue.main.async {
                self.translatedAudioByteCount = self.translatedAudioData.count
            }
            if configuration?.playTranslatedAudio != false {
                playTranslatedAudio(audioData)
            }

        case "realtime.translation.output_audio.done", "session.output_audio.done":
            DispatchQueue.main.async { self.appendEvent("Translated audio segment completed.") }

        case "realtime.translation.unhandled_provider_event":
            let eventType = object["providerEventType"] as? String ?? "Provider event"
            DispatchQueue.main.async { self.appendEvent(eventType) }

        case "error":
            let errorText = object["data"] as? String ?? object["message"] as? String ?? "Realtime translation error."
            stopRecording()
            DispatchQueue.main.async {
                self.connectionStatus = "Error"
                self.errorMessage = errorText
                self.appendEvent(errorText)
            }

        default:
            DispatchQueue.main.async { self.appendEvent(type) }
        }
    }

    private func sendConfigureIfNeeded() {
        guard let webSocketTask, let configuration, !hasSentConfigure else { return }
        hasSentConfigure = true

        let trimmedModel = configuration.model?.trimmingCharacters(in: .whitespacesAndNewlines)
        let envelope = RealtimeTranslationConfigureEnvelope(
            payload: .init(
                targetLanguage: configuration.targetLanguage,
                model: trimmedModel?.isEmpty == false ? trimmedModel : nil,
                noiseReductionEnabled: configuration.noiseReductionEnabled
            )
        )

        do {
            let data = try JSONEncoder().encode(envelope)
            guard let message = String(data: data, encoding: .utf8) else { return }
            webSocketTask.send(.string(message)) { [weak self] error in
                if let error {
                    DispatchQueue.main.async {
                        self?.hasSentConfigure = false
                        self?.connectionStatus = "Error"
                        self?.errorMessage = error.localizedDescription
                    }
                } else {
                    DispatchQueue.main.async {
                        self?.connectionStatus = "Configuring"
                        self?.appendEvent("Sent realtime.translation.configure.")
                    }
                }
            }
        } catch {
            DispatchQueue.main.async {
                self.connectionStatus = "Error"
                self.errorMessage = error.localizedDescription
            }
        }
    }

    func urlSession(_: URLSession, webSocketTask _: URLSessionWebSocketTask, didOpenWithProtocol _: String?) {
        sendConfigureIfNeeded()
    }

    func urlSession(_: URLSession, webSocketTask _: URLSessionWebSocketTask, didCloseWith closeCode: URLSessionWebSocketTask.CloseCode, reason _: Data?) {
        DispatchQueue.main.async {
            if !self.isDisconnecting {
                self.appendEvent("WebSocket closed: \(closeCode.rawValue)")
            }
        }
    }

    private func startRecording() {
        guard !isRecording else { return }
        isRecording = true

        let audioSession = AVAudioSession.sharedInstance()
        do {
            try audioSession.setCategory(.playAndRecord, mode: .voiceChat, options: [.defaultToSpeaker, .allowBluetoothHFP])
            try audioSession.setPreferredSampleRate(audioSampleRate)
            try audioSession.setPreferredInputNumberOfChannels(1)
            try audioSession.setPreferredOutputNumberOfChannels(1)
            try audioSession.setPreferredIOBufferDuration(0.01)
            try audioSession.setActive(true, options: .notifyOthersOnDeactivation)
        } catch {
            DispatchQueue.main.async {
                self.connectionStatus = "Error"
                self.errorMessage = "Microphone setup failed: \(error.localizedDescription)"
            }
            return
        }

        if !audioEngine.attachedNodes.contains(player) {
            audioEngine.attach(player)
        }

        let outputFormat = AVAudioFormat(commonFormat: .pcmFormatFloat32, sampleRate: audioSampleRate, channels: 1, interleaved: false)!
        audioEngine.disconnectNodeOutput(player)
        audioEngine.connect(player, to: audioEngine.mainMixerNode, format: outputFormat)
        playerFormat = outputFormat
        audioEngine.mainMixerNode.outputVolume = 0.9

        let inputNode = audioEngine.inputNode
        let bus = 0
        let inputFormat = inputNode.inputFormat(forBus: bus)
        guard let desiredFormat = AVAudioFormat(commonFormat: .pcmFormatFloat32, sampleRate: audioSampleRate, channels: 1, interleaved: false) else { return }

        inputNode.removeTap(onBus: bus)
        inputNode.installTap(onBus: bus, bufferSize: 1024, format: inputFormat) { [weak self] buffer, _ in
            guard let self else { return }
            guard let convertedBuffer = AVAudioPCMBuffer(
                pcmFormat: desiredFormat,
                frameCapacity: AVAudioFrameCount(ceil(self.audioSampleRate * Double(buffer.frameLength) / inputFormat.sampleRate))
            ), let converter = AVAudioConverter(from: inputFormat, to: desiredFormat) else { return }

            var conversionError: NSError?
            let inputBlock: AVAudioConverterInputBlock = { _, outStatus in
                outStatus.pointee = .haveData
                return buffer
            }
            converter.convert(to: convertedBuffer, error: &conversionError, withInputFrom: inputBlock)
            guard conversionError == nil else { return }

            let samples = self.convertToPCM16(buffer: convertedBuffer)
            self.sendAudio(samples)
        }

        do {
            audioEngine.prepare()
            try audioEngine.start()
            if !player.isPlaying { player.play() }
            DispatchQueue.main.async {
                self.isListening = true
                self.appendEvent("Microphone streaming started.")
            }
        } catch {
            DispatchQueue.main.async {
                self.connectionStatus = "Error"
                self.errorMessage = "Audio engine failed: \(error.localizedDescription)"
            }
        }
    }

    private func stopRecording() {
        guard isRecording || audioEngine.isRunning else { return }
        audioEngine.inputNode.removeTap(onBus: 0)
        audioEngine.stop()
        if player.isPlaying { player.stop() }
        isRecording = false
        DispatchQueue.main.async {
            self.isListening = false
            self.audioLevel = 0
            self.translatedAudioLevel = 0
        }
    }

    private func stopPlayback() {
        if player.isPlaying { player.stop() }
        DispatchQueue.main.async {
            self.translatedAudioLevel = 0
        }
    }

    private func convertToPCM16(buffer: AVAudioPCMBuffer) -> [Int16] {
        guard let floatChannelData = buffer.floatChannelData else { return [] }
        let channelData = floatChannelData[0]
        let frameLength = Int(buffer.frameLength)
        var samples: [Int16] = []
        samples.reserveCapacity(frameLength)

        for index in 0..<frameLength {
            let clampedSample = max(-1, min(channelData[index], 1))
            samples.append(Int16(clampedSample * Float(Int16.max)))
        }

        return samples
    }

    private func sendAudio(_ samples: [Int16]) {
        guard !samples.isEmpty, isConnected else { return }

        let outgoingSamples = isMuted ? Array(repeating: Int16(0), count: samples.count) : samples
        updateInputAudioLevel(from: outgoingSamples)

        var data = Data()
        let littleEndianSamples = outgoingSamples.map { $0.littleEndian }
        littleEndianSamples.withUnsafeBytes { data.append(contentsOf: $0) }
        webSocketTask?.send(.data(data)) { _ in /* Best effort; do not retry stale realtime data. */ }
    }

    private func playTranslatedAudio(_ data: Data) {
        guard let playerFormat, let buffer = makeFloat32Buffer(fromPCM16LE: data, format: playerFormat) else { return }
        if !player.isPlaying { player.play() }
        player.scheduleBuffer(buffer, completionHandler: nil)
    }

    private func makeFloat32Buffer(fromPCM16LE data: Data, format: AVAudioFormat) -> AVAudioPCMBuffer? {
        let sampleCount = data.count / MemoryLayout<Int16>.size
        guard sampleCount > 0,
              let buffer = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: AVAudioFrameCount(sampleCount)) else { return nil }
        buffer.frameLength = AVAudioFrameCount(sampleCount)

        data.withUnsafeBytes { rawPointer in
            guard let source = rawPointer.bindMemory(to: Int16.self).baseAddress else { return }
            let destination = buffer.floatChannelData![0]
            let scale: Float = 1.0 / Float(Int16.max)
            for index in 0..<sampleCount {
                destination[index] = Float(source[index]) * scale
            }
        }

        return buffer
    }

    private func updateInputAudioLevel(from samples: [Int16]) {
        guard !samples.isEmpty else { return }
        let sum = samples.map { Float($0) * Float($0) }.reduce(0, +)
        let rms = sqrt(sum / Float(samples.count))
        let normalizedLevel = CGFloat(min((rms / Float(Int16.max)) * 10, 1))
        DispatchQueue.main.async {
            self.audioLevel = (self.audioLevel * (1 - self.smoothingFactor)) + (normalizedLevel * self.smoothingFactor)
        }
    }

    private func updateTranslatedAudioLevel(from data: Data) {
        let sampleCount = data.count / MemoryLayout<Int16>.size
        guard sampleCount > 0 else { return }

        var sum: Float = 0
        data.withUnsafeBytes { rawPointer in
            guard let samples = rawPointer.bindMemory(to: Int16.self).baseAddress else { return }
            for index in 0..<sampleCount {
                let value = Float(samples[index]) / Float(Int16.max)
                sum += value * value
            }
        }

        let rms = sqrt(sum / Float(sampleCount))
        let normalizedLevel = CGFloat(min(rms * 8, 1))
        DispatchQueue.main.async {
            self.translatedAudioLevel = max(normalizedLevel, self.translatedAudioLevel * 0.82)
        }
    }

    private func startTimer() {
        guard sessionTimer == nil else { return }
        DispatchQueue.main.async { self.sessionDuration = 0 }
        let timer = DispatchSource.makeTimerSource(queue: DispatchQueue.main)
        timer.schedule(deadline: .now() + 1, repeating: 1)
        timer.setEventHandler { [weak self] in
            self?.sessionDuration += 1
        }
        timer.resume()
        sessionTimer = timer
    }

    private func stopTimer() {
        sessionTimer?.cancel()
        sessionTimer = nil
    }

    private func appendEvent(_ event: String) {
        events.append(event)
        if events.count > 40 {
            events.removeFirst(events.count - 40)
        }
    }

    private func clipsDirectory() throws -> URL {
        let baseDirectory = try FileManager.default.url(
            for: .applicationSupportDirectory,
            in: .userDomainMask,
            appropriateFor: nil,
            create: true
        )
        let directory = baseDirectory
            .appendingPathComponent("Gaia", isDirectory: true)
            .appendingPathComponent("Translations", isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        return directory
    }

    private func makeWAVData(fromPCM16LE pcmData: Data, sampleRate: Int, channels: Int) -> Data {
        var data = Data()
        let byteRate = sampleRate * channels * MemoryLayout<Int16>.size
        let blockAlign = channels * MemoryLayout<Int16>.size
        let fileSize = UInt32(36 + pcmData.count)
        let subchunkSize = UInt32(pcmData.count)

        data.append(contentsOf: "RIFF".utf8)
        data.appendUInt32LE(fileSize)
        data.append(contentsOf: "WAVE".utf8)
        data.append(contentsOf: "fmt ".utf8)
        data.appendUInt32LE(16)
        data.appendUInt16LE(1)
        data.appendUInt16LE(UInt16(channels))
        data.appendUInt32LE(UInt32(sampleRate))
        data.appendUInt32LE(UInt32(byteRate))
        data.appendUInt16LE(UInt16(blockAlign))
        data.appendUInt16LE(16)
        data.append(contentsOf: "data".utf8)
        data.appendUInt32LE(subchunkSize)
        data.append(pcmData)
        return data
    }
}

private extension Data {
    mutating func appendUInt16LE(_ value: UInt16) {
        var littleEndianValue = value.littleEndian
        Swift.withUnsafeBytes(of: &littleEndianValue) { append(contentsOf: $0) }
    }

    mutating func appendUInt32LE(_ value: UInt32) {
        var littleEndianValue = value.littleEndian
        Swift.withUnsafeBytes(of: &littleEndianValue) { append(contentsOf: $0) }
    }
}
