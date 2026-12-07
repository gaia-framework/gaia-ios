import Foundation

public struct TranscriptionCapabilities: Decodable, Sendable {
    public struct Provider: Decodable, Sendable {
        public let id: String
        public let configured: Bool
        public let models: [TranscriptionModel]
    }
    public struct Defaults: Decodable, Sendable {
        public let file: String?
        public let live: String?
    }
    public struct Limits: Decodable, Sendable {
        public let sessionMs: Int
        public let idleMs: Int
        public let finalizationMs: Int
        public let maxFrameBytes: Int
    }
    public let providers: [Provider]
    public let defaults: Defaults
    public let limits: Limits
    public func models(for mode: String) -> [TranscriptionModel] {
        providers.filter(\.configured).flatMap(\.models).filter { $0.modes.contains(mode) }
    }
}

public struct TranscriptionModel: Decodable, Identifiable, Hashable, Sendable {
    public let id: String
    public let displayName: String
    public let modes: [String]
    public let settings: [String]
    public let formats: [String]
    public let languageHintMode: String?
    public let languageHintFormat: String?
    public let maxKeywords: Int?
    public let maxUploadBytes: Int?
    public let maxAudioSeconds: Int?
    public let maxAnnotatedAudioSeconds: Int?
    public let maxSessionMs: Int?
    public let diarizationRequiresTimestamps: Bool?
    public let timestampGranularity: String?
    public let annotationsWithSmart: Bool?
    public let annotationExcludesKeywords: Bool?
    public let annotationsRequireCompletedFile: Bool?
    public let delays: [String]?
    public let liveBehavior: String?
    public let turnDetections: [String]?
    public var provider: String { String(id.split(separator: "/").first ?? "") }
}

public struct TranscriptionOptions: Encodable, Sendable {
    public init(model: String) { self.model = model }
    public var model: String
    public var prompt: String?
    public var keywords: [String]?
    public var languages: [String]?
    public var mode: String?
    public var diarization: Bool?
    public var timestamps: Bool?
    public var delay: String?
    public var turnDetection: String?
}

public struct TranscriptionResult: Codable, Sendable {
    public init() {}
    public struct Language: Codable, Sendable {
        public let code: String
    }
    public struct Word: Codable, Sendable {
        public let text: String
        public let speaker: String?
        public let startSeconds: Double?
        public let endSeconds: Double?
    }
    public var text = ""
    public var languages: [Language]?
    public struct Segment: Codable, Sendable {
        public let id: String
        public let text: String
        public let speaker: String?
        public let startSeconds: Double?
        public let endSeconds: Double?
    }

    public var segments: [Segment]?
    public var words: [Word]?
}

public struct TranscriptionLiveEvent: Decodable, Sendable {
    public let type: String
    public let sessionId: String?
    public let sequence: Int?
    public let itemId: String?
    public let previousItemId: String?
    public let text: String?
    public let complete: Bool?
    public let code: String?
    public let message: String?
}

public struct SpeechModelInfo: Decodable, Identifiable, Equatable, Sendable {
    public let id: String
    public let provider: String
    public let displayName: String
    public let type: String
    public let supportsInstructions: Bool?
}
