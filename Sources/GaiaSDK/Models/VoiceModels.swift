import Foundation

public struct VoiceSessionSummary: Codable, Identifiable, Sendable, Equatable {
    public let sessionId: String
    public let conversationId: String
    public let modelId: String
    public let voice: String
    public let status: String
    public let startedAt: Double
    public let updatedAt: Double
    public let recordingStatus: String
    public var id: String { sessionId }

    public init(
        sessionId: String,
        conversationId: String,
        modelId: String,
        voice: String,
        status: String,
        startedAt: Double,
        updatedAt: Double,
        recordingStatus: String
    ) {
        self.sessionId = sessionId
        self.conversationId = conversationId
        self.modelId = modelId
        self.voice = voice
        self.status = status
        self.startedAt = startedAt
        self.updatedAt = updatedAt
        self.recordingStatus = recordingStatus
    }
}

public struct VoiceSessionPage: Codable, Sendable {
    public let sessions: [VoiceSessionSummary]
    public let nextCursor: String?

    public init(sessions: [VoiceSessionSummary], nextCursor: String?) {
        self.sessions = sessions
        self.nextCursor = nextCursor
    }
}

public struct VoiceModel: Codable, Identifiable, Sendable, Equatable {
    public struct Audio: Codable, Sendable, Equatable {
        public let encoding: String
        public let sampleRate: Int
        public let channels: Int

        public init(encoding: String, sampleRate: Int, channels: Int) {
            self.encoding = encoding
            self.sampleRate = sampleRate
            self.channels = channels
        }
    }
    public struct Capabilities: Codable, Sendable, Equatable {
        public let continuousAudio: Bool
        public let delegatedWork: Bool
        public let textContext: Bool
        public let assistantRecording: Bool
        public let fullCallRecording: Bool
        public var alignedAssistantRecording: Bool? = nil
        public let continuousVideo: Bool?
        public let videoStreamFps: Int?
        public let delegationModes: [String]?

        public init(
            continuousAudio: Bool,
            delegatedWork: Bool,
            textContext: Bool,
            assistantRecording: Bool,
            fullCallRecording: Bool,
            alignedAssistantRecording: Bool? = nil,
            continuousVideo: Bool? = nil,
            videoStreamFps: Int? = nil,
            delegationModes: [String]? = nil
        ) {
            self.continuousAudio = continuousAudio
            self.delegatedWork = delegatedWork
            self.textContext = textContext
            self.assistantRecording = assistantRecording
            self.fullCallRecording = fullCallRecording
            self.alignedAssistantRecording = alignedAssistantRecording
            self.continuousVideo = continuousVideo
            self.videoStreamFps = videoStreamFps
            self.delegationModes = delegationModes
        }
    }
    public struct Availability: Codable, Sendable, Equatable {
        public let configured: Bool
        public let access: String

        public init(configured: Bool, access: String) {
            self.configured = configured
            self.access = access
        }
    }
    public let id: String
    public let displayName: String
    public let provider: String
    public let providerModel: String
    public let runtime: String
    public let protocolVersion: Int
    public let websocketRoute: String
    public let voices: [RealtimeVoiceInfo]
    public let defaultVoice: String
    public let defaultDelegationMode: String?
    public let audio: Audio
    public let capabilities: Capabilities
    public let availability: Availability
    public var isDefault: Bool? = nil
    public var appTransports: VoiceAppTransports? = nil

    public var isLive: Bool { runtime == "live" && protocolVersion == 1 && websocketRoute == "/live" }
    public var supportsCamera: Bool {
        guard isLive, compatible, capabilities.continuousVideo == true else { return false }
        if provider == "openai" && (providerModel != "gpt-live-1.2" || capabilities.videoStreamFps == nil) {
            return false
        }
        if let fps = capabilities.videoStreamFps { return (1...60).contains(fps) }
        return true
    }

    public var compatible: Bool {
        if isLive { return audio.encoding == "pcm16le" && audio.sampleRate == 24_000 && audio.channels == 1 }
        return runtime == "realtime" && protocolVersion == 0 && websocketRoute == "/realtime"
    }

    public static func legacy(_ provider: RealtimeProviderInfo) -> [VoiceModel] {
        let models = provider.models.isEmpty ? [provider.defaultModel] : provider.models
        return models.map { model in
            VoiceModel(
                id: "\(provider.name):\(model)", displayName: model, provider: provider.name,
                providerModel: model, runtime: "realtime", protocolVersion: 0, websocketRoute: "/realtime",
                voices: provider.voices, defaultVoice: provider.defaultVoice,
                audio: Audio(encoding: "pcm16le", sampleRate: 24_000, channels: 1),
                capabilities: Capabilities(
                    continuousAudio: false, delegatedWork: false, textContext: true,
                    assistantRecording: true, fullCallRecording: false),
                availability: Availability(configured: provider.enabled, access: "unverified"),
                isDefault: model == provider.defaultModel)
        }
    }

    public init(
        id: String,
        displayName: String,
        provider: String,
        providerModel: String,
        runtime: String,
        protocolVersion: Int,
        websocketRoute: String,
        voices: [RealtimeVoiceInfo],
        defaultVoice: String,
        audio: Audio,
        capabilities: Capabilities,
        availability: Availability,
        isDefault: Bool? = nil,
        appTransports: VoiceAppTransports? = nil,
        defaultDelegationMode: String? = nil
    ) {
        self.id = id
        self.displayName = displayName
        self.provider = provider
        self.providerModel = providerModel
        self.runtime = runtime
        self.protocolVersion = protocolVersion
        self.websocketRoute = websocketRoute
        self.voices = voices
        self.defaultVoice = defaultVoice
        self.audio = audio
        self.capabilities = capabilities
        self.availability = availability
        self.isDefault = isDefault
        self.appTransports = appTransports
        self.defaultDelegationMode = defaultDelegationMode
    }
}

public struct VoiceAppTransports: Codable, Sendable, Equatable {
    public let supported: [String]
    public let preferred: String
    public let websocketFallbackEnabled: Bool

    public func permitsFallback(startupFailure: Bool) -> Bool {
        startupFailure && websocketFallbackEnabled && supported.contains("websocket")
    }

    public init(supported: [String], preferred: String, websocketFallbackEnabled: Bool) {
        self.supported = supported
        self.preferred = preferred
        self.websocketFallbackEnabled = websocketFallbackEnabled
    }
}

public struct VoiceMediaGrant: Codable, Sendable, Equatable {
    public let transport: String
    public let mediaGeneration: Int
    public let url: String
    public let token: String
    public let room: String
    public let identity: String
    public let assistantIdentity: String
    public let assistantTrack: String
    public let microphoneTrack: String

    public func validate() throws {
        guard transport == "webrtc", mediaGeneration > 0,
            let address = URLComponents(string: url), ["ws", "wss"].contains(address.scheme ?? ""),
            !(address.host ?? "").isEmpty, address.user == nil, address.password == nil, address.fragment == nil,
            [token, room, identity, assistantIdentity, assistantTrack, microphoneTrack].allSatisfy({ !$0.isEmpty })
        else { throw VoiceProtocolError.malformed }
    }

    public init(
        transport: String,
        mediaGeneration: Int,
        url: String,
        token: String,
        room: String,
        identity: String,
        assistantIdentity: String,
        assistantTrack: String,
        microphoneTrack: String
    ) {
        self.transport = transport
        self.mediaGeneration = mediaGeneration
        self.url = url
        self.token = token
        self.room = room
        self.identity = identity
        self.assistantIdentity = assistantIdentity
        self.assistantTrack = assistantTrack
        self.microphoneTrack = microphoneTrack
    }
}

public struct VoiceCatalog: Decodable, Sendable {
    public let protocolVersions: [Int]
    public let models: [VoiceModel]

    public init(protocolVersions: [Int], models: [VoiceModel]) {
        self.protocolVersions = protocolVersions
        self.models = models
    }
}

public struct VoiceCaption: Codable, Identifiable, Sendable, Equatable {
    public let id: String
    public let messageId: String
    public let sessionId: String
    public let epoch: Int
    public let speaker: String
    public let index: Int
    public let revision: Int
    public let text: String
    public let startMs: Double
    public let endMs: Double
    public let partial: Bool

    public static func merge(_ current: [VoiceCaption], _ updates: [VoiceCaption]) -> [VoiceCaption] {
        var entries = Dictionary(
            current.map { ($0.id, $0) },
            uniquingKeysWith: { first, last in
                first.revision >= last.revision ? first : last
            })
        for entry in updates where entry.revision > (entries[entry.id]?.revision ?? -1) { entries[entry.id] = entry }
        return entries.values.sorted { $0.index == $1.index ? $0.id < $1.id : $0.index < $1.index }
    }

    public init(
        id: String,
        messageId: String,
        sessionId: String,
        epoch: Int,
        speaker: String,
        index: Int,
        revision: Int,
        text: String,
        startMs: Double,
        endMs: Double,
        partial: Bool
    ) {
        self.id = id
        self.messageId = messageId
        self.sessionId = sessionId
        self.epoch = epoch
        self.speaker = speaker
        self.index = index
        self.revision = revision
        self.text = text
        self.startMs = startMs
        self.endMs = endMs
        self.partial = partial
    }
}

/// Durable identity excludes expiring media URLs. Resolve mediaId again for each playback.
public struct VoiceRecording: Codable, Identifiable, Sendable, Equatable {
    public struct Gap: Codable, Sendable, Equatable {
        public let startMs: Double
        public let endMs: Double
        public let track: String
        public let reason: String

        public init(startMs: Double, endMs: Double, track: String, reason: String) {
            self.startMs = startMs
            self.endMs = endMs
            self.track = track
            self.reason = reason
        }
    }
    public let id: String
    public let sessionId: String
    public let epoch: Int
    public let index: Int
    public let kind: String
    public let status: String
    public let startMs: Double
    public let endMs: Double
    public let mediaId: String?
    public let sampleRate: Int
    public let channels: Int
    public let timing: String
    public let outputProvenance: String
    public let gaps: [Gap]

    public init(
        id: String,
        sessionId: String,
        epoch: Int,
        index: Int,
        kind: String,
        status: String,
        startMs: Double,
        endMs: Double,
        mediaId: String?,
        sampleRate: Int,
        channels: Int,
        timing: String,
        outputProvenance: String,
        gaps: [Gap]
    ) {
        self.id = id
        self.sessionId = sessionId
        self.epoch = epoch
        self.index = index
        self.kind = kind
        self.status = status
        self.startMs = startMs
        self.endMs = endMs
        self.mediaId = mediaId
        self.sampleRate = sampleRate
        self.channels = channels
        self.timing = timing
        self.outputProvenance = outputProvenance
        self.gaps = gaps
    }
}

public struct VoiceEntryReplay: Decodable, Sendable {
    public struct Coverage: Decodable, Sendable {
        public struct Gap: Decodable, Sendable {
            public let startSample: Int
            public let endSample: Int
            public init(startSample: Int, endSample: Int) {
                self.startSample = startSample
                self.endSample = endSample
            }
        }
        public let startSample: Int
        public let endSample: Int
        public let sampleRate: Int
        public let gaps: [Gap]

        public init(startSample: Int, endSample: Int, sampleRate: Int, gaps: [Gap]) {
            self.startSample = startSample
            self.endSample = endSample
            self.sampleRate = sampleRate
            self.gaps = gaps
        }
    }
    public let sessionId: String
    public let entryId: String
    public let scope: String
    public let revision: Int?
    public let status: String?
    public let reason: String?
    public let mediaId: String?
    public let coverage: Coverage?

    public enum Disposition: Equatable, Sendable {
        case preparing(revision: Int)
        case ready(mediaId: String, partial: Bool)
        case callRecording
        case unavailable(disabled: Bool)
    }

    public func disposition(session: String, entry: String, minimumRevision: Int) throws -> Disposition {
        guard sessionId == session, entryId == entry else { throw VoiceProtocolError.incompatible }
        if scope == "session" { return .callRecording }
        guard scope == "message", let revision, revision >= 0, revision >= minimumRevision else {
            throw VoiceProtocolError.incompatible
        }
        if status == "preparing" { return .preparing(revision: revision) }
        guard ["available", "partial"].contains(status ?? ""), let mediaId, !mediaId.isEmpty else {
            return .unavailable(disabled: status == "disabled")
        }
        return .ready(mediaId: mediaId, partial: status == "partial")
    }

    public init(
        sessionId: String,
        entryId: String,
        scope: String,
        revision: Int?,
        status: String?,
        reason: String?,
        mediaId: String?,
        coverage: Coverage?
    ) {
        self.sessionId = sessionId
        self.entryId = entryId
        self.scope = scope
        self.revision = revision
        self.status = status
        self.reason = reason
        self.mediaId = mediaId
        self.coverage = coverage
    }
}

public struct VoiceSessionSnapshot: Decodable, Sendable {
    public struct Session: Decodable, Sendable {
        public let sessionId: String
        public let conversationId: String
        public let modelId: String
        public let voice: String
        public let epoch: Int
        public let generation: Int
        public let status: String
        public let leaseExpiresAt: Double?
        public let usageSeconds: Double?
        public let usageComplete: Bool
        public let recordingStatus: String

        public enum RecoveryAdmission: Sendable { case available, waiting, unavailable }

        public func recoveryAdmission(
            sessionId: String, conversationId: String, modelId: String,
            voice: String, nowMs: Double
        ) -> RecoveryAdmission {
            guard self.sessionId == sessionId, self.conversationId == conversationId,
                self.modelId == modelId, self.voice == voice, status != "closed"
            else { return .unavailable }
            return (leaseExpiresAt ?? 0) > nowMs ? .waiting : .available
        }

        public init(
            sessionId: String,
            conversationId: String,
            modelId: String,
            voice: String,
            epoch: Int,
            generation: Int,
            status: String,
            leaseExpiresAt: Double?,
            usageSeconds: Double?,
            usageComplete: Bool,
            recordingStatus: String
        ) {
            self.sessionId = sessionId
            self.conversationId = conversationId
            self.modelId = modelId
            self.voice = voice
            self.epoch = epoch
            self.generation = generation
            self.status = status
            self.leaseExpiresAt = leaseExpiresAt
            self.usageSeconds = usageSeconds
            self.usageComplete = usageComplete
            self.recordingStatus = recordingStatus
        }
    }
    public struct TaskAssociation: Decodable, Sendable {
        public let taskId: String
        public let runId: String
        public let status: String
        public let contextRevision: Int

        public init(taskId: String, runId: String, status: String, contextRevision: Int) {
            self.taskId = taskId
            self.runId = runId
            self.status = status
            self.contextRevision = contextRevision
        }
    }
    public let session: Session
    public let entries: [VoiceCaption]
    public let recordings: [VoiceRecording]
    public let tasks: [TaskAssociation]

    public init(
        session: Session,
        entries: [VoiceCaption],
        recordings: [VoiceRecording],
        tasks: [TaskAssociation]
    ) {
        self.session = session
        self.entries = entries
        self.recordings = recordings
        self.tasks = tasks
    }
}
