import Foundation

public struct MusicGenerationModel: Decodable, Identifiable, Sendable {
    public let id: String
    public let displayName: String
    public let provider: String
    public let capabilities: Capabilities

    public struct Capabilities: Decodable, Sendable {
        public let formats: [String]
        public let audioReference: Bool
        public let editing: Bool
        public let minReferenceSeconds: Double?
        public let maxReferenceSeconds: Double?
        public let maxReferenceBytes: Int?
        public let uploadPartBytes: Int?

        public func accepts(duration: Double?, byteCount: Int?) -> Bool {
            guard audioReference else { return false }

            if let duration {
                guard duration.isFinite, duration > 0 else { return false }
                if let minReferenceSeconds, duration < minReferenceSeconds { return false }
                if let maxReferenceSeconds, duration > maxReferenceSeconds { return false }
            }

            if let byteCount {
                guard byteCount > 0 else { return false }
                if let maxReferenceBytes, byteCount > maxReferenceBytes { return false }
            }
            return true
        }
    }

    public func acceptsReference(_ item: MediaItem) -> Bool {
        guard item.type == .audio, !item.id.isEmpty,
              ["audio/mpeg", "audio/wav"].contains(item.mimeType ?? "")
        else { return false }

        return capabilities.accepts(duration: item.duration, byteCount: item.fileSize)
    }

    public func canEdit(_ item: MediaItem) -> Bool {
        capabilities.editing && item.isGeneratedMusic && !item.id.isEmpty && item.generationModel == id
            && item.metadata?["editable"]?.boolValue == true
    }
}

public extension MediaItem {
    var isGeneratedMusic: Bool {
        type == .audio && origin == .generated && metadata?["music"]?.boolValue == true
    }

    var songTitle: String? {
        guard isGeneratedMusic, let title = metadata?["songTitle"]?.stringValue?.trimmingCharacters(in: .whitespacesAndNewlines),
              !title.isEmpty else { return nil }
        return title
    }

    var songText: String? {
        guard isGeneratedMusic else { return nil }
        return metadata?["songText"]?.stringValue?.trimmingCharacters(in: .whitespacesAndNewlines)
    }
}

public struct MusicGenerationRequest: Encodable, Sendable {
    public enum Source: Sendable {
        case reference(mediaId: String)
        case edit(mediaId: String)
    }

    public let model: String
    public let prompt: String
    public let format: String
    public let referenceMediaId: String?
    public let editMediaId: String?

    public init(model: String, prompt: String, format: String, source: Source? = nil) {
        self.model = model
        self.prompt = prompt
        self.format = format
        if case .reference(let id) = source { referenceMediaId = id } else { referenceMediaId = nil }
        if case .edit(let id) = source { editMediaId = id } else { editMediaId = nil }
    }
}

public enum MusicResultProjection {
    /// Resolve a fresh playback URL from each saved ID. Tool results never supply the player URL.
    public static func tracks(_ item: MessageContentItem) -> [String] {
        guard item.type == "tool_invocation", item.functionName == "generate_music",
              item.status == "completed", let outer = item.displayResult?.objectValue,
              let entries = (outer["value"]?.objectValue ?? outer)["audio"]?.arrayValue else { return [] }

        var seen = Set<String>()
        return entries.compactMap { entry in
            guard let audio = entry.objectValue, audio["type"]?.stringValue == "audio",
                  let id = audio["mediaId"]?.stringValue,
                  id.range(of: #"\A[a-zA-Z0-9_-]{1,200}\z"#, options: .regularExpression) != nil,
                  audio["mimeType"] == nil || audio["mimeType"]?.stringValue?.hasPrefix("audio/") == true,
                  seen.insert(id).inserted else { return nil }
            return id
        }
    }
}
