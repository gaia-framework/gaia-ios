import Foundation

public struct Model: Decodable, Sendable {
    public let id: String
    public let name: String
    public let provider: String
    public let supportsTools: Bool?
    public let supportsFastMode: Bool?
    public let supportsConversationalImageEditing: Bool?
    public let inputModalities: [String]?
    public let inputLimits: ModelInputLimits?
    public let videoUnderstanding: ModelVideoUnderstanding?
    public let outputModalities: [String]?
    public let type: String?
    public let capabilities: NativeImageModelCapabilities?

    enum CodingKeys: String, CodingKey {
        case id
        case name
        case displayName
        case provider
        case supportsTools, supportsFastMode, supportsConversationalImageEditing, inputModalities, inputLimits, videoUnderstanding
        case outputModalities, type, capabilities
    }

    public init(
        id: String, name: String, provider: String, supportsTools: Bool? = nil,
        supportsConversationalImageEditing: Bool? = nil, inputModalities: [String]? = nil,
        outputModalities: [String]? = nil, type: String? = nil, capabilities: NativeImageModelCapabilities? = nil,
        inputLimits: ModelInputLimits? = nil, videoUnderstanding: ModelVideoUnderstanding? = nil,
        supportsFastMode: Bool? = nil
    ) {
        self.id = id
        self.name = name
        self.provider = provider
        self.supportsTools = supportsTools
        self.supportsFastMode = supportsFastMode
        self.supportsConversationalImageEditing = supportsConversationalImageEditing
        self.inputModalities = inputModalities
        self.inputLimits = inputLimits
        self.videoUnderstanding = videoUnderstanding
        self.outputModalities = outputModalities
        self.type = type
        self.capabilities = capabilities
    }

    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        let id = try container.decode(String.self, forKey: .id)
        let provider = try container.decode(String.self, forKey: .provider)
        let name =
            try container.decodeIfPresent(String.self, forKey: .displayName)
            ?? container.decodeIfPresent(String.self, forKey: .name)
            ?? id

        self.init(
            id: id, name: name, provider: provider,
            supportsTools: try container.decodeIfPresent(Bool.self, forKey: .supportsTools),
            supportsConversationalImageEditing: try container.decodeIfPresent(
                Bool.self, forKey: .supportsConversationalImageEditing),
            inputModalities: try container.decodeIfPresent([String].self, forKey: .inputModalities),
            outputModalities: try container.decodeIfPresent([String].self, forKey: .outputModalities),
            type: try container.decodeIfPresent(String.self, forKey: .type),
            capabilities: try container.decodeIfPresent(NativeImageModelCapabilities.self, forKey: .capabilities),
            inputLimits: try? container.decode(ModelInputLimits.self, forKey: .inputLimits),
            videoUnderstanding: try? container.decode(ModelVideoUnderstanding.self, forKey: .videoUnderstanding),
            supportsFastMode: try? container.decode(Bool.self, forKey: .supportsFastMode))
    }
}

/// Optional catalog constraints for a chat model. An omitted field leaves the client fallback in effect.
public struct ModelInputLimits: Decodable, Sendable, Equatable {
    public let maxAttachments: Int?
    public let maxImages: Int?
    public let maxVideos: Int?
    public let maxAudioFiles: Int?
    public let maxInlineBytes: Int?
    public let maxVideoUploadBytes: Int?
    public let maxAudioUploadBytes: Int?
    public let uploadPartBytes: Int?
    public let maxAudioRecordingSeconds: Int?
    public let audioSegmentSeconds: Int?
    public let maxAudioDurationSeconds: Int?
    public let maxDecodedAudioBytes: Int?

    public init(
        maxAttachments: Int? = nil, maxImages: Int? = nil, maxVideos: Int? = nil,
        maxAudioFiles: Int? = nil, maxInlineBytes: Int? = nil, maxVideoUploadBytes: Int? = nil,
        maxAudioDurationSeconds: Int? = nil, maxDecodedAudioBytes: Int? = nil,
        maxAudioUploadBytes: Int? = nil, uploadPartBytes: Int? = nil,
        maxAudioRecordingSeconds: Int? = nil, audioSegmentSeconds: Int? = nil
    ) {
        func positive(_ value: Int?) -> Int? {
            guard let value, value > 0 else { return nil }
            return value
        }

        self.maxAttachments = positive(maxAttachments)
        self.maxImages = positive(maxImages)
        self.maxVideos = positive(maxVideos)
        self.maxAudioFiles = positive(maxAudioFiles)
        self.maxInlineBytes = positive(maxInlineBytes)
        self.maxVideoUploadBytes = positive(maxVideoUploadBytes)
        self.maxAudioUploadBytes = positive(maxAudioUploadBytes)
        self.uploadPartBytes = positive(uploadPartBytes)
        self.maxAudioRecordingSeconds = positive(maxAudioRecordingSeconds)
        self.audioSegmentSeconds = positive(audioSegmentSeconds)
        self.maxAudioDurationSeconds = positive(maxAudioDurationSeconds)
        self.maxDecodedAudioBytes = positive(maxDecodedAudioBytes)
    }

    private enum CodingKeys: String, CodingKey {
        case maxAttachments, maxImages, maxVideos, maxAudioFiles
        case maxAudioUploadBytes, uploadPartBytes, maxAudioRecordingSeconds, audioSegmentSeconds
        case maxInlineBytes, maxVideoUploadBytes, maxAudioDurationSeconds, maxDecodedAudioBytes
    }

    public init(from decoder: Decoder) throws {
        let fields = try decoder.container(keyedBy: CodingKeys.self)
        self.init(
            maxAttachments: try? fields.decode(Int.self, forKey: .maxAttachments),
            maxImages: try? fields.decode(Int.self, forKey: .maxImages),
            maxVideos: try? fields.decode(Int.self, forKey: .maxVideos),
            maxAudioFiles: try? fields.decode(Int.self, forKey: .maxAudioFiles),
            maxInlineBytes: try? fields.decode(Int.self, forKey: .maxInlineBytes),
            maxVideoUploadBytes: try? fields.decode(Int.self, forKey: .maxVideoUploadBytes),
            maxAudioDurationSeconds: try? fields.decode(Int.self, forKey: .maxAudioDurationSeconds),
            maxDecodedAudioBytes: try? fields.decode(Int.self, forKey: .maxDecodedAudioBytes),
            maxAudioUploadBytes: try? fields.decode(Int.self, forKey: .maxAudioUploadBytes),
            uploadPartBytes: try? fields.decode(Int.self, forKey: .uploadPartBytes),
            maxAudioRecordingSeconds: try? fields.decode(Int.self, forKey: .maxAudioRecordingSeconds),
            audioSegmentSeconds: try? fields.decode(Int.self, forKey: .audioSegmentSeconds)
        )
    }
}

public enum VideoExecutionMode: String, Codable, Sendable {
    case client, server
}

public enum VideoReviewMode: String, Codable, Sendable {
    case auto, full, range
}

/// Catalog capabilities are optional. Ignore unrecognized options without hiding a known model.
public struct ModelVideoUnderstanding: Decodable, Equatable, Sendable {
    public let allowedExecutionModes: [VideoExecutionMode]
    public let defaultExecutionMode: VideoExecutionMode
    public let reviewModes: [VideoReviewMode]
    public let hostedFileExpirySeconds: Int?
    public let maxHostedVideoBytes: Int?

    public init(
        allowedExecutionModes: [VideoExecutionMode], defaultExecutionMode: VideoExecutionMode,
        reviewModes: [VideoReviewMode], hostedFileExpirySeconds: Int? = nil, maxHostedVideoBytes: Int? = nil
    ) {
        // Each catalog value identifies a picker choice. Preserve the server's order.
        var seenExecution = Set<VideoExecutionMode>()
        var seenReviews = Set<VideoReviewMode>()
        self.allowedExecutionModes = allowedExecutionModes.filter { seenExecution.insert($0).inserted }
        self.defaultExecutionMode = defaultExecutionMode
        self.reviewModes = reviewModes.filter { seenReviews.insert($0).inserted }
        self.maxHostedVideoBytes = maxHostedVideoBytes.flatMap { $0 > 0 ? $0 : nil }
        self.hostedFileExpirySeconds = hostedFileExpirySeconds.flatMap { $0 > 0 ? $0 : nil }
    }

    private enum CodingKeys: String, CodingKey {
        case allowedExecutionModes, defaultExecutionMode, reviewModes, hostedFileExpirySeconds, maxHostedVideoBytes
    }

    public init(from decoder: Decoder) throws {
        let fields = try decoder.container(keyedBy: CodingKeys.self)
        let modes = try fields.decode([String].self, forKey: .allowedExecutionModes).compactMap(VideoExecutionMode.init)
        let fallback = try fields.decode(VideoExecutionMode.self, forKey: .defaultExecutionMode)
        guard modes.contains(fallback) else {
            throw DecodingError.dataCorruptedError(forKey: .defaultExecutionMode, in: fields,
                                                    debugDescription: "The default mode must be allowed.")
        }
        let reviews = try fields.decode([String].self, forKey: .reviewModes).compactMap(VideoReviewMode.init)
        self.init(allowedExecutionModes: modes, defaultExecutionMode: fallback, reviewModes: reviews,
                  hostedFileExpirySeconds: try? fields.decode(Int.self, forKey: .hostedFileExpirySeconds),
                  maxHostedVideoBytes: try? fields.decode(Int.self, forKey: .maxHostedVideoBytes))
    }
}

public struct NativeImageModelCapabilities: Decodable, Sendable {
    public let sizes: [String]?
    public let maxOutputImages: Int?
    public let qualities: [String]?
    public let backgrounds: [String]?
    public let outputFormats: [String]?
    public let outputCompression: Bool?
    public let customSize: CustomSize?
    public struct CustomSize: Decodable, Sendable {
        public let multiple: Int?
        public let maxEdge: Int?
        public let minPixels: Int?
        public let maxPixels: Int?
        public let maxAspectRatio: Double?

        public init(multiple: Int?, maxEdge: Int?, minPixels: Int?, maxPixels: Int?, maxAspectRatio: Double?) {
            self.multiple = multiple
            self.maxEdge = maxEdge
            self.minPixels = minPixels
            self.maxPixels = maxPixels
            self.maxAspectRatio = maxAspectRatio
        }
    }

    public init(
        sizes: [String]?,
        maxOutputImages: Int?,
        qualities: [String]?,
        backgrounds: [String]?,
        outputFormats: [String]?,
        outputCompression: Bool?,
        customSize: CustomSize?
    ) {
        self.sizes = sizes
        self.maxOutputImages = maxOutputImages
        self.qualities = qualities
        self.backgrounds = backgrounds
        self.outputFormats = outputFormats
        self.outputCompression = outputCompression
        self.customSize = customSize
    }
}
