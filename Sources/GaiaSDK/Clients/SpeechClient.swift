import Foundation

public struct SpeechClient: Sendable {
    let apiClient: GaiaClient

    public func models() async throws -> [SpeechModelInfo] {
        struct Catalog: Decodable { let models: [SpeechModelInfo] }
        let result: Catalog = try await apiClient.requestJSON("/models", queryItems: [URLQueryItem(name: "type", value: "text_to_speech")])
        return result.models.filter { $0.type == "text_to_speech" }
    }

    public func voices() async throws -> [Voice] {
        struct Catalog: Decodable { let platforms: [VoicePlatform] }
        let catalog: Catalog = try await apiClient.requestJSON("/voices")
        return catalog.platforms.flatMap { platform in
            platform.voices.map { voice in
                var result = voice
                result.provider = platform.name
                return result
            }
        }
    }

    public func synthesisStream(text: String, voiceName: String, platform: String, model: String?, instructions: String?) async throws -> (URLSession.AsyncBytes, HTTPURLResponse) {
        var body: [String: Any] = [
            "text": text,
            "voiceName": voiceName,
            "platform": platform
        ]

        if let model, !model.isEmpty { body["model"] = model }
        if let instructions, !instructions.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            body["instructions"] = instructions
        }
        return try await apiClient.openStream(
            "/speech/tts/synthesize", headers: ["Accept": "audio/*"], method: .POST,
            body: JSONSerialization.data(withJSONObject: body), timeoutInterval: 120
        )
    }

    public func transcriptionCapabilities() async throws -> TranscriptionCapabilities {
        try await apiClient.requestJSON("/audio/speech/stt/capabilities")
    }

    public func transcribe(body: Data, boundary: String, stream: Bool,
                           update: (TranscriptionResult) async -> Void) async throws {
        let verify = apiClient.captureSession()
        let headers = ["Content-Type": "multipart/form-data; boundary=\(boundary)", "Accept": stream ? "text/event-stream" : "application/json"]
        if !stream {
            let result: TranscriptionResult = try await apiClient.requestJSON("/audio/speech/stt/recognize", method: .POST, body: body, headers: headers)
            try Task.checkCancellation()
            try verify?()
            await update(result)
            return
        }
        let (bytes, _) = try await apiClient.openStream("/audio/speech/stt/recognize", headers: headers, method: .POST, body: body)
        defer { bytes.task.cancel() }
        var parser = TranscriptionEventParser()
        var result = TranscriptionResult()
        var completed = false
        for try await byte in bytes {
            try Task.checkCancellation()
            if let eventData = try parser.append(byte) {
                try verify?()
                struct Event: Decodable { let type: String; let delta: String?; let result: TranscriptionResult?; let message: String? }
                let event = try JSONDecoder().decode(Event.self, from: eventData)
                if event.type == "transcript.failure" { throw TranscriptionError.message(event.message ?? "Transcription failed.") }
                if event.type == "transcript.delta" { result.text += event.delta ?? ""; await update(result) }
                if event.type == "transcript.completed", let final = event.result { result = final; completed = true; await update(final) }
            }
        }
        try verify?()
        if !completed { throw TranscriptionError.message("Connection ended before the transcript was complete. Received text is still available.") }
    }
}

/// AsyncBytes.lines omits blank lines, so preserve SSE event boundaries explicitly.
public struct TranscriptionEventParser: Sendable {
    public init() {}
    private var line = Data()
    private var event = Data()
    public mutating func append(_ byte: UInt8) throws -> Data? {
        guard line.count + event.count < 1_048_576 else { throw TranscriptionError.message("Transcript response exceeded the event limit.") }
        if byte != 10 { line.append(byte); return nil }
        if line.last == 13 { line.removeLast() }
        defer { line.removeAll(keepingCapacity: true) }
        if line.isEmpty {
            guard !event.isEmpty else { return nil }
            let value = event; event.removeAll(keepingCapacity: true); return value
        }
        if line.starts(with: Data("data:".utf8)) {
            var value = line.dropFirst(5)
            if value.first == 32 { value = value.dropFirst() }
            if !event.isEmpty { event.append(10) }
            event.append(contentsOf: value)
        }
        return nil
    }
}

public enum TranscriptionError: LocalizedError {
    case message(String)
    public var errorDescription: String? { if case .message(let message) = self { return message }; return nil }
}
