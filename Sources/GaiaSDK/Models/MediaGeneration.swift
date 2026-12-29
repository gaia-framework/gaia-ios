import Foundation

public enum GenerationKind: String, Sendable { case image, video }

public struct GenerationModel: Decodable, Identifiable, Sendable {
    public let id: String
    public let displayName: String
    public let provider: String
    public let capabilities: GenerationCapabilities?
}

public struct GenerationCapabilities: Decodable, Sendable {
    public let sizes: [String]?
    public let qualities: [String]?
    public let backgrounds: [String]?
    public let outputFormats: [String]?
    public let sourceOperations: [String]?
    public let upscaleSizes: [String]?
    public let customSize: NativeImageModelCapabilities.CustomSize?
    public let supportsLayerEditor: Bool?
    public let layerization: String?
    public let textToVideo: Bool?
    public let imageToVideo: Bool?
    public let referenceImages: Bool?
    public let firstLastFrames: Bool?
    public let startFrameOnly: Bool?
    public let aspectRatios: [String]?
    public let resolutions: [String]?
    public let renderModes: [String]?
    public let maxReferences: Int?
    public let maxDuration: Int?
    public let videoEditing: Bool?
    public let videoExtension: Bool?
    public let outputAudio: Bool?
    public let durationControl: Bool?
    public let automaticDuration: Bool?
    public let editPreservesDuration: Bool?
    public let extensionVideoOnly: Bool?
    public let referenceLimits: ReferenceLimits?
    public let durationSeconds: [String: DurationRange]?

    public struct ReferenceLimits: Decodable, Sendable {
        public let maxImages: Int
        public let maxVideos: Int
        public let maxAudio: Int
        public let maxClipSeconds: Double?
        public let clipLimitPerReference: Bool?
        public let standaloneLastFrame: Bool?
    }

    public struct DurationRange: Decodable, Sendable {
        public let min: Int
        public let max: Int
        public let allowedValues: [Int]?
        public let preferred: Int
        enum CodingKeys: String, CodingKey { case min, max, allowedValues, preferred = "default" }
    }

    public var singleFrame: Bool {
        startFrameOnly == true || (imageToVideo == true && firstLastFrames != true && referenceImages != true)
    }

    public func durations(hasReferences: Bool) -> [Int] {
        guard durationControl == true else { return [] }
        let range = durationSeconds?[hasReferences ? "imageToVideo" : "textToVideo"]
        let minimum = range?.min ?? 2
        let maximum = range?.max ?? maxDuration ?? minimum
        let values = range?.allowedValues ?? (minimum > 0 && maximum >= minimum && maximum <= 600 ? Array(minimum...maximum) : [])
        return (automaticDuration == true || range == nil ? [-1] : []) + values
    }
}

/// Only design models support extraction instructions and optional editable text.
/// Prepared documents are retrieved by ID without submitting a generation.
public enum ImageLayerRequest: Sendable, Equatable {
    case original
    case design(model: String, prompt: String? = nil, editableText: Bool = true)
    case text(model: String)
    case prepared(layerDocumentId: String)

    public static let promptLimit = 1000

    struct Body: Encodable {
        let sourceMediaId: String
        var model: String?
        var prompt: String?
        var editableText: Bool?
        var layerDocumentId: String?
    }

    func body(sourceMediaId: String) throws -> Body {
        var request = Body(sourceMediaId: sourceMediaId)
        switch self {
        case .original:
            break
        case .design(let model, let prompt, let editableText):
            request.model = model
            request.editableText = editableText
            if let guidance = prompt?.trimmingCharacters(in: .whitespacesAndNewlines), !guidance.isEmpty {
                guard guidance.utf16.count <= Self.promptLimit else {
                    throw NetworkError.invalidResponse
                }
                request.prompt = guidance
            }
        case .text(let model):
            request.model = model
        case .prepared(let id):
            request.layerDocumentId = id
        }

        for value in [sourceMediaId, request.model, request.layerDocumentId].compactMap({ $0 }) {
            guard !value.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
                throw NetworkError.invalidResponse
            }
        }
        return request
    }
}

public struct MediaGenerationRequest: Encodable, Sendable {
    public var model: String
    public var prompt: String
    public var operation: String?
    public var sourceMediaId: String?
    public var size: String?
    public var quality: String?
    public var background: String?
    public var outputFormat: String?
    public var aspectRatio: String?
    public var resolution: String?
    public var renderMode: String?
    public var duration: Int?
    public var audio: Bool?
    public var references: [Reference]?

    public init(model: String, prompt: String) {
        self.model = model
        self.prompt = prompt
    }

    public struct Reference: Codable, Sendable {
        public let mediaId: String
        public let role: String
        public init(mediaId: String, role: String) {
            self.mediaId = mediaId
            self.role = role
        }
    }
}

public typealias LibraryVideoResult = LibraryGenerationResult
public typealias LibraryVideoFailure = LibraryGenerationFailure

public struct LibraryGenerationResult: Decodable, Sendable {
    public let media: [MediaItem]
    public let completionNotified: Bool?
}

public struct LibraryGenerationFailure: LocalizedError {
    public let reason: NetworkError
    public let completionNotified: Bool
    public let uncertain: Bool
    public var errorDescription: String? { reason.localizedDescription }
}

public enum VideoResultProjection {
    public static func videos(_ item: MessageContentItem) -> [MessageContentItem] {
        guard item.type == "tool_invocation", item.functionName == "generate_video", item.status == "completed",
              let outer = item.displayResult?.objectValue,
              let entries = (outer["value"]?.objectValue ?? outer)["videos"]?.arrayValue else { return [] }
        var seen = Set<String>()
        return entries.compactMap { entry in
            guard let video = entry.objectValue, let id = video["mediaId"]?.stringValue,
                  !id.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
                  video["type"] == nil || video["type"]?.stringValue == "video",
                  video["mimeType"] == nil || video["mimeType"]?.stringValue?.hasPrefix("video/") == true,
                  seen.insert(id).inserted else { return nil }
            return MessageContentItem(type: "video", text: nil, url: nil, mediaId: id,
                                      fileName: video["fileName"]?.stringValue ?? "Generated video")
        }
    }
}
