import Foundation
import UniformTypeIdentifiers

public enum MediaType: String, Codable, CaseIterable, Identifiable, Hashable, Sendable {
    case image
    case audio
    case video
    case document
    case file

    public var id: String { rawValue }

    public var title: String {
        rawValue.capitalized
    }

    public var systemImage: String {
        switch self {
        case .image:
            return "photo"
        case .audio:
            return "waveform"
        case .video:
            return "video"
        case .document, .file:
            return "doc.text"
        }
    }
}

public enum MediaStorageType: String, Codable, Hashable, Sendable {
    case blob
    case url
}

public enum MediaOrigin: String, Codable, Hashable, Sendable {
    case uploaded
    case generated
    case conversationAttachment = "conversation_attachment"
    case connectedDevice = "connected_device"
    case toolOutput = "tool_output"
    case realtimeAudio = "realtime_audio"
    case workspaceArtifact = "workspace_artifact"

    public var title: String {
        switch self {
        case .connectedDevice: return "Device capture"
        case .conversationAttachment: return "Attachment"
        case .toolOutput: return "Tool result"
        case .realtimeAudio: return "Voice recording"
        case .workspaceArtifact: return "Workspace file"
        default: return rawValue.capitalized
        }
    }
}

public struct MediaResolution: Codable, Hashable, Sendable {
    public let width: Int
    public let height: Int

    public var label: String {
        "\(width)x\(height)"
    }

    public init(width: Int, height: Int) {
        self.width = width
        self.height = height
    }
}

public struct MediaItem: Decodable, Identifiable, Sendable {
    public let id: String
    public let type: MediaType
    public let format: String?
    public let storageType: MediaStorageType
    public let temporaryUrl: String?
    public let signedUrlExpiresAt: String?
    public let fileName: String?
    public let mimeType: String?
    public let duration: Double?
    public let resolution: MediaResolution?
    public let fileSize: Int?
    public let metadata: [String: JSONValue]?
    public let messageId: String?
    public let origin: MediaOrigin
    public let timestamp: String
    public let prompt: String?
    public let generationModel: String?

    private enum CodingKeys: String, CodingKey {
        case id, type, format, storageType, temporaryUrl, duration, resolution, fileSize, metadata
        case messageId, origin, timestamp, prompt, generationModel
        case signedUrl, createdAt, mimeType, fileName
        case signedUrlExpiresAt
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = try c.decode(String.self, forKey: .id)
        type = try c.decode(MediaType.self, forKey: .type)
        mimeType = try c.decodeIfPresent(String.self, forKey: .mimeType)
        fileName = try c.decodeIfPresent(String.self, forKey: .fileName)
        signedUrlExpiresAt = try c.decodeIfPresent(String.self, forKey: .signedUrlExpiresAt)
        format =
            try c.decodeIfPresent(String.self, forKey: .format)
            ?? mimeType.flatMap { UTType(mimeType: $0)?.preferredFilenameExtension }
        storageType = try c.decodeIfPresent(MediaStorageType.self, forKey: .storageType) ?? .blob
        temporaryUrl =
            try c.decodeIfPresent(String.self, forKey: .signedUrl)
            ?? c.decodeIfPresent(String.self, forKey: .temporaryUrl)
        timestamp = try c.decodeIfPresent(String.self, forKey: .createdAt) ?? c.decode(String.self, forKey: .timestamp)
        origin = try c.decode(MediaOrigin.self, forKey: .origin)
        duration = try c.decodeIfPresent(Double.self, forKey: .duration)
        resolution = try c.decodeIfPresent(MediaResolution.self, forKey: .resolution)
        fileSize = try c.decodeIfPresent(Int.self, forKey: .fileSize)
        metadata = try c.decodeIfPresent([String: JSONValue].self, forKey: .metadata)
        messageId = try c.decodeIfPresent(String.self, forKey: .messageId)
        prompt = try c.decodeIfPresent(String.self, forKey: .prompt)
        generationModel = try c.decodeIfPresent(String.self, forKey: .generationModel)
    }

    public var timestampDate: Date? {
        MediaItem.iso8601WithFractionalSeconds.date(from: timestamp)
            ?? MediaItem.iso8601.date(from: timestamp)
    }

    public var temporaryURLValue: URL? {
        guard let temporaryUrl, !temporaryUrl.isEmpty else {
            return nil
        }

        return URL(string: temporaryUrl)
    }

    public var uppercaseFormat: String {
        (format ?? type.rawValue).uppercased()
    }

    private static let iso8601WithFractionalSeconds: ISO8601DateFormatter = {
        let formatter = ISO8601DateFormatter()
        formatter.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        return formatter
    }()

    private static let iso8601: ISO8601DateFormatter = {
        let formatter = ISO8601DateFormatter()
        formatter.formatOptions = [.withInternetDateTime]
        return formatter
    }()
}
public struct MediaLibraryPage: Decodable, Sendable {
    public let items: [MediaItem]
    public let nextCursor: String?

    private enum CodingKeys: String, CodingKey { case items, nextCursor }
    public init(from decoder: Decoder) throws {
        if let legacy = try? decoder.singleValueContainer().decode([MediaItem].self) {
            items = legacy
            nextCursor = nil
        } else {
            let c = try decoder.container(keyedBy: CodingKeys.self)
            items = try c.decode([MediaItem].self, forKey: .items)
            nextCursor = try c.decodeIfPresent(String.self, forKey: .nextCursor)
        }
    }
}
