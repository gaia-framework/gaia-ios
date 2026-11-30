import Foundation

public struct RealtimeMediaProfile: Codable, Equatable, Identifiable, Sendable {
    public let id: String
    public let kind: String
    public let codec: String
    public let width: Int?
    public let height: Int?
    public let framesPerSecond: Int?
    public let bitrateBps: Int?
    public let sampleRate: Int?
    public let channels: Int?
    public var title: String {
        guard let width, let height, let framesPerSecond else { return id }
        return "\(width)x\(height) - \(framesPerSecond) FPS"
    }

    public init(
        id: String,
        kind: String,
        codec: String,
        width: Int?,
        height: Int?,
        framesPerSecond: Int?,
        bitrateBps: Int?,
        sampleRate: Int?,
        channels: Int?
    ) {
        self.id = id
        self.kind = kind
        self.codec = codec
        self.width = width
        self.height = height
        self.framesPerSecond = framesPerSecond
        self.bitrateBps = bitrateBps
        self.sampleRate = sampleRate
        self.channels = channels
    }
}

public struct RealtimeMediaSource: Codable, Equatable, Identifiable, Sendable {
    public let sourceId: String
    public let label: String?
    public let kinds: [String]
    public let profiles: [RealtimeMediaProfile]
    public let publisherModes: [String]
    public let interactive: Bool?
    public var id: String { sourceId }

    public init(
        sourceId: String,
        label: String?,
        kinds: [String],
        profiles: [RealtimeMediaProfile],
        publisherModes: [String],
        interactive: Bool?
    ) {
        self.sourceId = sourceId
        self.label = label
        self.kinds = kinds
        self.profiles = profiles
        self.publisherModes = publisherModes
        self.interactive = interactive
    }
}

public struct RealtimeMediaCapabilities: Codable, Equatable, Sendable {
    public let enabled: Bool
    public let ready: Bool
    public let provider: String
    public let visionEnabled: Bool
    public let reason: String?

    public init(enabled: Bool, ready: Bool, provider: String, visionEnabled: Bool, reason: String?) {
        self.enabled = enabled
        self.ready = ready
        self.provider = provider
        self.visionEnabled = visionEnabled
        self.reason = reason
    }
}

public struct RealtimeMediaSession: Codable, Equatable, Identifiable, Sendable {
    public let id: String
    public let userId: String
    public let deviceId: String
    public let sourceId: String
    public let profileId: String
    public let transport: String
    public let state: String
    public let revision: Int
    public let provider: String
    public let leaseExpiresAt: String
    public let maximumEndsAt: String
    public let failureCode: String?
    public let createdAt: String
    public let updatedAt: String
    public var active: Bool {
        ["requested", "provisioning", "starting", "live", "reconnecting", "stopping"].contains(state)
    }

    public init(
        id: String,
        userId: String,
        deviceId: String,
        sourceId: String,
        profileId: String,
        transport: String,
        state: String,
        revision: Int,
        provider: String,
        leaseExpiresAt: String,
        maximumEndsAt: String,
        failureCode: String?,
        createdAt: String,
        updatedAt: String
    ) {
        self.id = id
        self.userId = userId
        self.deviceId = deviceId
        self.sourceId = sourceId
        self.profileId = profileId
        self.transport = transport
        self.state = state
        self.revision = revision
        self.provider = provider
        self.leaseExpiresAt = leaseExpiresAt
        self.maximumEndsAt = maximumEndsAt
        self.failureCode = failureCode
        self.createdAt = createdAt
        self.updatedAt = updatedAt
    }
}

public struct RealtimeMediaRecording: Codable, Equatable, Identifiable, Sendable {
    public let id: String
    public let userId: String
    public let sessionId: String
    public let state: String
    public let revision: Int
    public let mediaId: String?
    public let interrupted: Bool
    public let expiresAt: String
    public let failureCode: String?
    public let createdAt: String
    public let updatedAt: String
    public var active: Bool { ["requested", "starting", "recording", "finalizing"].contains(state) }
    public var canFinish: Bool { ["requested", "starting", "recording"].contains(state) }

    public init(
        id: String,
        userId: String,
        sessionId: String,
        state: String,
        revision: Int,
        mediaId: String?,
        interrupted: Bool,
        expiresAt: String,
        failureCode: String?,
        createdAt: String,
        updatedAt: String
    ) {
        self.id = id
        self.userId = userId
        self.sessionId = sessionId
        self.state = state
        self.revision = revision
        self.mediaId = mediaId
        self.interrupted = interrupted
        self.expiresAt = expiresAt
        self.failureCode = failureCode
        self.createdAt = createdAt
        self.updatedAt = updatedAt
    }
}

public struct RealtimeMediaAnalysis: Codable, Equatable, Identifiable, Sendable {
    public let id: String
    public let userId: String
    public let sessionId: String
    public let state: String
    public let prompt: String
    public let frameCount: Int
    public let retainEvidence: Bool
    public let conversationId: String?
    public let runId: String?
    public let failureCode: String?
    public let createdAt: String
    public let updatedAt: String
    public var active: Bool { ["queued", "sampling", "running"].contains(state) }

    public init(
        id: String,
        userId: String,
        sessionId: String,
        state: String,
        prompt: String,
        frameCount: Int,
        retainEvidence: Bool,
        conversationId: String?,
        runId: String?,
        failureCode: String?,
        createdAt: String,
        updatedAt: String
    ) {
        self.id = id
        self.userId = userId
        self.sessionId = sessionId
        self.state = state
        self.prompt = prompt
        self.frameCount = frameCount
        self.retainEvidence = retainEvidence
        self.conversationId = conversationId
        self.runId = runId
        self.failureCode = failureCode
        self.createdAt = createdAt
        self.updatedAt = updatedAt
    }
}

// Deliberately not Encodable: short-lived subscription credentials never enter persisted state.
public struct RealtimeMediaViewerGrant: Decodable, Sendable {
    public let websocketUrl: String
    public let token: String
    public let expiresAt: String

    public init(websocketUrl: String, token: String, expiresAt: String) {
        self.websocketUrl = websocketUrl
        self.token = token
        self.expiresAt = expiresAt
    }
}

public struct RealtimeMediaSnapshot: Codable, Equatable, Sendable {
    public let mediaId: String
    public let mimeType: String
    public let fileSize: Int
    public let width: Int
    public let height: Int

    public init(mediaId: String, mimeType: String, fileSize: Int, width: Int, height: Int) {
        self.mediaId = mediaId
        self.mimeType = mimeType
        self.fileSize = fileSize
        self.width = width
        self.height = height
    }
}

public struct StartRealtimeMediaSession: Encodable, Sendable {
    public let deviceId: String
    public let sourceId: String
    public let profileId: String
    public let idempotencyKey: String
    public var maximumSeconds: Int? = nil

    public init(
        deviceId: String,
        sourceId: String,
        profileId: String,
        idempotencyKey: String,
        maximumSeconds: Int? = nil
    ) {
        self.deviceId = deviceId
        self.sourceId = sourceId
        self.profileId = profileId
        self.idempotencyKey = idempotencyKey
        self.maximumSeconds = maximumSeconds
    }
}

public struct AnalyzeRealtimeMedia: Encodable, Sendable {
    public let prompt: String
    public let frameCount: Int
    public let retainEvidence: Bool

    public init(prompt: String, frameCount: Int, retainEvidence: Bool) {
        self.prompt = prompt
        self.frameCount = frameCount
        self.retainEvidence = retainEvidence
    }
}

public struct StartRealtimeMediaRecording: Encodable, Sendable {
    public let durationSeconds: Int?
    public init(durationSeconds: Int?) {
        self.durationSeconds = durationSeconds
    }
}
public struct RealtimeMediaSessionsResponse: Decodable, Sendable {
    public let sessions: [RealtimeMediaSession]
    public init(sessions: [RealtimeMediaSession]) {
        self.sessions = sessions
    }
}
public struct RealtimeMediaRecordingsResponse: Decodable, Sendable {
    public let recordings: [RealtimeMediaRecording]
    public init(recordings: [RealtimeMediaRecording]) {
        self.recordings = recordings
    }
}
public struct RealtimeMediaAnalysesResponse: Decodable, Sendable {
    public let analyses: [RealtimeMediaAnalysis]
    public init(analyses: [RealtimeMediaAnalysis]) {
        self.analyses = analyses
    }
}
