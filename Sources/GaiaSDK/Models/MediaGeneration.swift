import Foundation

public enum GenerationKind: String, Sendable { case image, video }

public struct GenerationModel: Decodable, Identifiable, Sendable {
    public let id: String
    public let displayName: String
    public let provider: String
    public let capabilities: GenerationCapabilities?
}

public struct GenerationCapabilities: Decodable, Sendable {
    public let sizes, qualities, backgrounds, outputFormats, sourceOperations, upscaleSizes: [String]?
    public let customSize: NativeImageModelCapabilities.CustomSize?
    public let supportsLayerEditor: Bool?
    public let textToVideo, imageToVideo, referenceImages, firstLastFrames, startFrameOnly: Bool?
    public let aspectRatios, resolutions, renderModes: [String]?
    public let maxReferences, maxDuration: Int?
    public let videoEditing, videoExtension, outputAudio, durationControl, automaticDuration: Bool?
    public let editPreservesDuration, extensionVideoOnly: Bool?
    public let referenceLimits: ReferenceLimits?
    public let durationSeconds: [String: DurationRange]?

    public struct ReferenceLimits: Decodable, Sendable {
        public let maxImages, maxVideos, maxAudio: Int
        public let maxClipSeconds: Double?
        public let clipLimitPerReference, standaloneLastFrame: Bool?
    }

    public struct DurationRange: Decodable, Sendable {
        public let min, max: Int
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

public struct MediaGenerationRequest: Encodable, Sendable {
    public var model: String
    public var prompt: String
    public var operation, sourceMediaId, size, quality, background, outputFormat: String?
    public var aspectRatio, resolution, renderMode: String?
    public var duration: Int?
    public var audio: Bool?
    public var references: [Reference]?

    public init(model: String, prompt: String) {
        self.model = model
        self.prompt = prompt
    }

    public struct Reference: Codable, Sendable {
        public let mediaId, role: String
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
