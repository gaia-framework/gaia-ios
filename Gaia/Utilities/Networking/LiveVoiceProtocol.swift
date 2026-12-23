import GaiaSDK
import Foundation

struct LiveVoiceEnvelope: Codable, Sendable {
    let version: Int
    let type: String
    let sessionId: String?
    let conversationId: String?
    let epoch: Int?
    let generation: Int?
    let sequence: Int?
    let commandId: String?
    let payload: [String: JSONValue]

    func decodeOutputAudio() throws -> (sequence: Int, pcm: Data) {
        // Double(Int.max) rounds up on 64-bit platforms; a <= bounds check alone
        // can admit a value that traps during integer conversion.
        guard let number = payload["audioSequence"]?.voiceNumber,
              let sequence = Int(exactly: number), sequence >= 0,
              let base64 = payload["audio"]?.stringValue,
              payload["sampleRate"]?.voiceNumber == 24_000,
              let pcm = Data(base64Encoded: base64), !pcm.isEmpty, pcm.count % 2 == 0 else {
            throw VoiceProtocolError.malformed
        }
        return (sequence, pcm)
    }

    func decodePayload<T: Decodable>(_ type: T.Type) throws -> T {
        try JSONDecoder().decode(type, from: JSONEncoder().encode(payload))
    }
}

enum LiveCameraFrame: Sendable {
    case jpeg(Data)
    case h264(Data, timestampMs: Int, sequence: Int)
}

/// A fresh value per socket. Identity and ordering cannot migrate across replacement connections.
struct LiveVoiceProtocol: Sendable {
    private(set) var sessionId: String?
    private(set) var epoch = 0
    private(set) var generation = 0
    private(set) var mediaGeneration = 0
    private var established = false
    private(set) var cameraEnabled = false
    private(set) var videoStreamFps: Int?
    private let selectedCameraModelID: String?
    private let selectedStreamFps: Int?
    private var textContext = true
    private let expectedConversation: String?
    private let expectedSession: String?
    private let supportsRtc: Bool
    private let supportsSubagents: Bool
    private let supportsAgentTeams: Bool

    init(
        conversationId: String? = nil,
        recoverSessionId: String? = nil,
        supportsRtc: Bool = false,
        supportsSubagents: Bool = false,
        supportsAgentTeams: Bool = false,
        selectedModel: VoiceModel? = nil
    ) {
        expectedConversation = conversationId
        expectedSession = recoverSessionId
        selectedCameraModelID = selectedModel.flatMap { $0.canStartCall && $0.supportsCamera ? $0.id : nil }
        selectedStreamFps = selectedModel?.capabilities.videoStreamFps
        self.supportsRtc = supportsRtc
        self.supportsSubagents = supportsSubagents
        self.supportsAgentTeams = supportsSubagents && supportsAgentTeams
    }

    var isRecovery: Bool { expectedSession != nil }

    private var eventSequence = -1
    private var inputSequence: UInt32 = 0
    private var inputSamples: UInt64 = 0

    mutating func accept(_ data: Data) throws -> LiveVoiceEnvelope? {
        guard data.count <= 524_288 else { throw VoiceProtocolError.overloaded }
        let event = try JSONDecoder().decode(LiveVoiceEnvelope.self, from: data)
        guard event.version == 1 else { throw VoiceProtocolError.incompatible }
        if sessionId == nil && event.type == "voice.error" { return event }
        if sessionId != nil {
            guard event.sessionId == sessionId, event.epoch == epoch, event.generation == generation,
                  expectedConversation == nil || event.conversationId == nil || event.conversationId == expectedConversation
            else { return nil }
        } else if !["voice.session.ready", "voice.session.media"].contains(event.type) { return nil }
        guard let sequence = event.sequence, sequence >= 0 else { throw VoiceProtocolError.malformed }
        guard sequence > eventSequence else { return nil }
        if event.type == "voice.session.media" {
            guard supportsRtc else { throw VoiceProtocolError.incompatible }
            struct Media: Decodable { let grant: VoiceMediaGrant }
            let grant = try event.decodePayload(Media.self).grant
            try grant.validate()
            guard grant.mediaGeneration > mediaGeneration else { return nil }
            try admit(event)
            mediaGeneration = grant.mediaGeneration
        } else if event.type == "voice.session.ready" {
            guard !established else { return nil }
            try admit(event)
            established = true
            let model = event.payload["model"]?.objectValue
            let capabilities = model?["capabilities"]?.objectValue
            // A stale catalog or a different model on recovery must never enable frame delivery.
            if let selectedCameraModelID, model?["id"]?.stringValue == selectedCameraModelID,
               capabilities?["continuousVideo"]?.boolValue == true {
                admitCamera(rate: capabilities?["videoStreamFps"])
            }
            textContext = capabilities?["textContext"]?.boolValue ?? true
        } else if event.type == "voice.audio.delta" && (!established || mediaGeneration > 0) { return nil }
        eventSequence = sequence
        return event
    }

    private mutating func admit(_ event: LiveVoiceEnvelope) throws {
        guard let id = event.sessionId, !id.isEmpty, let epoch = event.epoch, epoch > 0,
              let generation = event.generation, generation > 0,
              expectedConversation == nil || event.conversationId == expectedConversation,
              expectedSession == nil || id == expectedSession else { throw VoiceProtocolError.malformed }
        sessionId = id
        self.epoch = epoch
        self.generation = generation
    }

    func configure(model: VoiceModel, conversationId: String, voice: String, recoverSessionId: String?,
                   toolNames: [String]? = nil, voiceInstructions: String? = nil,
                   toolHandling: LiveToolHandling = .automatic) throws -> Data {
        guard model.isLive, model.compatible, model.voices.contains(where: { $0.id == voice }) else {
            throw VoiceProtocolError.incompatible
        }
        var payload: [String: JSONValue] = ["modelId": .string(model.id), "conversationId": .string(conversationId), "voice": .string(voice)]
        var capabilities: [String: JSONValue] = ["transports": .array((supportsRtc ? ["webrtc", "websocket"] : ["websocket"]).map(JSONValue.string))]
        if supportsSubagents { capabilities["subagents"] = .bool(true) }
        if supportsAgentTeams { capabilities["agentTeams"] = .bool(true) }
        payload["clientCapabilities"] = .object(capabilities)
        // Single-mode providers must not inherit an incompatible assistant or deployment default.
        // On recovery the server restores the session's pinned mode.
        if recoverSessionId == nil, let mode = model.delegationMode(for: toolHandling) {
            payload["delegationMode"] = .string(mode)
        }
        if let recoverSessionId { payload["recoverSessionId"] = .string(recoverSessionId) }
        if let voiceInstructions {
            guard voiceInstructions.utf16.count <= 8_000 else { throw VoiceProtocolError.malformed }
            payload["voiceInstructions"] = .string(voiceInstructions)
        }
        if let toolNames {
            guard toolNames.count <= 128, Set(toolNames).count == toolNames.count,
                  toolNames.allSatisfy({ !$0.isEmpty && $0.count <= 128 }) else { throw VoiceProtocolError.malformed }
            payload["tools"] = .array(toolNames.map { .object(["name": .string($0)]) })
        }
        return try encodeCommand("voice.session.configure", payload: payload, id: UUID().uuidString)
    }

    func command(_ type: String, payload: [String: JSONValue] = [:], id: String = UUID().uuidString) throws -> Data {
        guard type != "voice.input.video", type != "voice.input.text" || textContext else { throw VoiceProtocolError.incompatible }
        guard sessionId != nil, type != "voice.input.text" || established else { throw VoiceProtocolError.notReady }
        return try encodeCommand(type, payload: payload, id: id)
    }

    private mutating func admitCamera(rate: JSONValue?) {
        if let selectedStreamFps {
            guard let value = rate?.voiceNumber, let fps = Int(exactly: value), (1...60).contains(fps) else { return }
            videoStreamFps = min(selectedStreamFps, fps)
            cameraEnabled = true
        } else {
            cameraEnabled = rate == nil
        }
    }

    static let maxVideoBytes = 131_072

    func video(_ frame: LiveCameraFrame) throws -> Data {
        switch frame {
        case .jpeg(let jpeg):
            return try video(jpeg)
        case .h264(let bytes, let timestampMs, let sequence):
            guard established, cameraEnabled, videoStreamFps != nil else { throw VoiceProtocolError.notReady }
            guard bytes.count <= Self.maxVideoBytes else { throw VoiceProtocolError.overloaded }
            guard bytes.count >= 6, bytes.starts(with: [0, 0, 0, 1]),
                  (0...9_007_199_254_740_991).contains(timestampMs),
                  (0...Int(Int32.max)).contains(sequence) else { throw VoiceProtocolError.malformed }
            return try encodeCommand("voice.input.video", payload: [
                "h264": .string(bytes.base64EncodedString()),
                "timestampMs": .number(Double(timestampMs)),
                "sequence": .number(Double(sequence))
            ], id: UUID().uuidString)
        }
    }

    func video(_ jpeg: Data) throws -> Data {
        guard established, cameraEnabled, videoStreamFps == nil else { throw VoiceProtocolError.notReady }
        guard jpeg.count <= Self.maxVideoBytes else { throw VoiceProtocolError.overloaded }
        guard jpeg.starts(with: [0xff, 0xd8, 0xff]), jpeg.suffix(2).elementsEqual([0xff, 0xd9]) else {
            throw VoiceProtocolError.malformed
        }
        return try encodeCommand("voice.input.video", payload: ["jpeg": .string(jpeg.base64EncodedString())],
                                 id: UUID().uuidString)
    }

    private func encodeCommand(_ type: String, payload: [String: JSONValue], id: String) throws -> Data {
        var root: [String: JSONValue] = ["version": .number(1), "id": .string(id), "type": .string(type), "payload": .object(payload)]
        if let sessionId {
            root["sessionId"] = .string(sessionId)
            root["epoch"] = .number(Double(epoch))
            root["generation"] = .number(Double(generation))
        }
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.withoutEscapingSlashes]
        let data = try encoder.encode(root)
        let limit = type == "voice.input.video" ? 180_224 : 16_384
        guard data.count <= limit else { throw VoiceProtocolError.overloaded }
        return data
    }

    mutating func audio(_ pcm: Data, capturedAtMs: Double) throws -> Data {
        guard established, mediaGeneration == 0 else { throw VoiceProtocolError.notReady }
        guard inputSequence < UInt32.max else { throw VoiceProtocolError.overloaded }
        let data = try VoiceAudioFrame(sequence: inputSequence, sampleOffset: inputSamples, capturedAtMs: capturedAtMs, pcm: pcm).encoded()
        inputSequence += 1
        inputSamples += UInt64(pcm.count / 2)
        return data
    }
}

// A quiet receiver still has inbound statistics; absence means media is not ready.
struct VoiceRtcReceiverHealth {
    enum State: Equatable { case ready, waiting, lost }
    private var missingSince: TimeInterval?

    mutating func observe(present: Bool, now: TimeInterval) -> State {
        if present { missingSince = nil; return .ready }
        if missingSince == nil { missingSince = now }
        return now - (missingSince ?? now) >= 25 ? .lost : .waiting
    }
}
