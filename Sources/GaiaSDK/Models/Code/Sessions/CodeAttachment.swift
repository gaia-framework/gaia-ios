import Foundation

/// Code history carries metadata. The bytes are available only via a task-scoped read.
public struct CodeAttachment: Decodable, Identifiable, Hashable, Sendable {
    public enum Kind: String, Sendable, CaseIterable {
        case image, audio, video

        public var maximumBytes: Int {
            switch self {
            case .image: 20 * 1024 * 1024
            case .audio: 32 * 1024 * 1024
            case .video: 128 * 1024 * 1024
            }
        }
    }

    public static let maximumCount = 20
    public static let maximumTotalBytes = 128 * 1024 * 1024

    public let id: String
    public let name: String
    public let mimeType: String
    public let size: Int

    public var kind: Kind? {
        switch mimeType {
        case "image/jpeg", "image/png", "image/webp": .image
        case "audio/mpeg", "audio/wav", "audio/mp4", "audio/ogg", "audio/webm": .audio
        case "video/mp4": .video
        default: nil
        }
    }

    var fileExtension: String? {
        switch mimeType {
        case "image/jpeg": "jpg"
        case "image/png": "png"
        case "image/webp": "webp"
        case "audio/mpeg": "mp3"
        case "audio/wav": "wav"
        case "audio/mp4": "m4a"
        case "audio/ogg": "ogg"
        case "audio/webm": "webm"
        case "video/mp4": "mp4"
        default: nil
        }
    }

    func validate() throws {
        guard let uuid = UUID(uuidString: id), uuid.uuidString.lowercased() == id,
              uuid.uuid.6 >> 4 == 4, uuid.uuid.8 >> 6 == 2,
              !name.isEmpty, name.utf16.count <= 180,
              name == name.trimmingCharacters(in: .whitespacesAndNewlines),
              name != ".", name != "..", !name.contains("/"), !name.contains("\\"),
              name.rangeOfCharacter(from: .controlCharacters) == nil,
              let kind, size > 0 else { throw CodeAttachmentError.invalidFile }
        guard size <= kind.maximumBytes else { throw CodeAttachmentError.tooLarge(kind) }
    }

    public static func validate(_ files: [Self], supported: Set<Kind>) throws {
        guard files.count <= maximumCount else { throw CodeAttachmentError.tooMany }
        var ids = Set<String>()
        var bytes = 0
        for file in files {
            try file.validate()
            guard ids.insert(file.id).inserted else { throw CodeAttachmentError.invalidFile }
            guard let kind = file.kind, supported.contains(kind) else {
                throw CodeAttachmentError.unsupportedModel
            }
            bytes += file.size
            guard bytes <= maximumTotalBytes else { throw CodeAttachmentError.totalTooLarge }
        }
    }
}

extension CodeCapabilities {
    public var offersMedia: Bool {
        available && canCreate && mediaInputs?.keys.contains { !attachmentKinds(for: $0).isEmpty } == true
    }

    public func attachmentKinds(for model: String?) -> Set<CodeAttachment.Kind> {
        guard available, canCreate, let model, !model.isEmpty, let inputs = mediaInputs?[model] else {
            return []
        }
        return Set(inputs.compactMap(CodeAttachment.Kind.init(rawValue:)))
    }
}

public enum CodeAttachmentError: LocalizedError, Sendable {
    case invalidFile
    case unsupportedModel
    case tooMany
    case tooLarge(CodeAttachment.Kind)
    case totalTooLarge
    case uploadFailed
    case refused

    public var errorDescription: String? {
        switch self {
        case .invalidFile:
            "Choose an image, MP3, WAV, M4A, Ogg or WebM audio, or MP4 video."
        case .unsupportedModel:
            "Choose a model that supports these files or remove the unsupported attachments."
        case .tooMany:
            "Attach up to \(CodeAttachment.maximumCount) files per message."
        case .tooLarge(let kind):
            "Choose a smaller \(kind.rawValue) file, up to \(kind.maximumBytes / 1_048_576) MiB."
        case .totalTooLarge:
            "Choose files totaling 128 MiB or less."
        case .uploadFailed:
            "Couldn’t upload the attachment. Your draft is still here. Try again."
        case .refused:
            "The server couldn’t accept this media. Check the format and size or choose another model."
        }
    }
}
