import AVFoundation
import CoreTransferable
import Foundation
import GaiaSDK
import ImageIO
import UniformTypeIdentifiers

/// A Photos picker URL is valid only while its transfer is in progress.
struct CodePickedMedia: Transferable {
    let file: CodeAttachmentFile

    static var transferRepresentation: some TransferRepresentation {
        FileRepresentation(importedContentType: .image) { received in
            try await Self(file: CodeMediaImporter.image(at: received.file))
        }
        FileRepresentation(importedContentType: .movie) { received in
            try await Self(file: CodeMediaImporter.movie(at: received.file))
        }
    }
}

enum CodeMediaImporter {
    static func pick(_ url: URL) async throws -> CodeAttachmentFile {
        guard url.isFileURL else { throw CodeAttachmentError.invalidFile }
        let granted = url.startAccessingSecurityScopedResource()
        defer { if granted { url.stopAccessingSecurityScopedResource() } }

        let mime: String
        switch url.pathExtension.lowercased() {
        case "mp3": mime = "audio/mpeg"
        case "wav": mime = "audio/wav"
        case "m4a": mime = "audio/mp4"
        case "ogg", "oga": mime = "audio/ogg"
        case "webm":
            let asset = AVURLAsset(url: url)
            guard try await asset.loadTracks(withMediaType: .video).isEmpty else {
                throw CodeAttachmentError.invalidFile
            }
            mime = "audio/webm"
        default:
            guard let type = UTType(filenameExtension: url.pathExtension) else {
                throw CodeAttachmentError.invalidFile
            }
            if type.conforms(to: .image) { return try await image(at: url) }
            if type.conforms(to: .movie) { return try await movie(at: url) }
            throw CodeAttachmentError.invalidFile
        }
        return try CodeAttachmentFile(copying: url, mimeType: mime)
    }

    static func movie(at url: URL) async throws -> CodeAttachmentFile {
        if url.pathExtension.lowercased() == "mp4" {
            return try CodeAttachmentFile(copying: url, mimeType: "video/mp4")
        }

        // Camera clips often arrive in a QuickTime container. Only rewrap
        // compatible tracks, without re-encoding or changing the duration.
        let bytes = try url.resourceValues(forKeys: [.fileSizeKey]).fileSize ?? 0
        guard bytes <= CodeAttachment.Kind.video.maximumBytes else { throw CodeAttachmentError.tooLarge(.video) }
        let asset = AVURLAsset(url: url)
        guard let export = AVAssetExportSession(asset: asset, presetName: AVAssetExportPresetPassthrough),
              export.supportedFileTypes.contains(.mp4) else { throw CodeAttachmentError.invalidFile }
        let destination = FileManager.default.temporaryDirectory
            .appendingPathComponent(UUID().uuidString).appendingPathExtension("mp4")
        defer { try? FileManager.default.removeItem(at: destination) }

        if #available(macOS 15, iOS 18, *) {
            try await export.export(to: destination, as: .mp4)
        } else {
            export.outputURL = destination
            export.outputFileType = .mp4
            await export.export()
            guard export.status == .completed else { throw CodeAttachmentError.invalidFile }
        }
        try Task.checkCancellation()
        let name = url.deletingPathExtension().lastPathComponent + ".mp4"
        return try CodeAttachmentFile(copying: destination, mimeType: "video/mp4", name: name)
    }

    static func image(at url: URL) async throws -> CodeAttachmentFile {
        guard let source = CGImageSourceCreateWithURL(url as CFURL, nil) else {
            throw CodeAttachmentError.invalidFile
        }
        if let type = imageMIME(source) {
            return try CodeAttachmentFile(copying: url, mimeType: type)
        }
        return try converted(source, name: url.deletingPathExtension().lastPathComponent)
    }

    static func paste(_ data: Data) async throws -> CodeAttachmentFile {
        guard let source = CGImageSourceCreateWithData(data as CFData, nil) else {
            throw CodeAttachmentError.invalidFile
        }
        if let type = imageMIME(source) {
            let ext = type == "image/jpeg" ? "jpg" : String(type.dropFirst("image/".count))
            return try CodeAttachmentFile(name: "Clipboard." + ext, mimeType: type, data: data)
        }
        return try converted(source, name: "Clipboard")
    }

    private static func imageMIME(_ source: CGImageSource) -> String? {
        guard let type = CGImageSourceGetType(source) else { return nil }
        switch type as String {
        case UTType.png.identifier: return "image/png"
        case UTType.jpeg.identifier: return "image/jpeg"
        case UTType.webP.identifier: return "image/webp"
        default: return nil
        }
    }

    private static func converted(_ source: CGImageSource, name: String) throws -> CodeAttachmentFile {
        // System screenshots, HEIF photos and pasteboard TIFFs may not have
        // an uploadable representation. Respect orientation without allocating
        // a full-size decoded camera image or copying location metadata.
        guard let image = scaled(source, maximum: 4096) else { throw CodeAttachmentError.invalidFile }
        let data = NSMutableData()
        let alpha = [.first, .last, .premultipliedFirst, .premultipliedLast] as [CGImageAlphaInfo]
        let png = alpha.contains(image.alphaInfo)
        let type: UTType = png ? .png : .jpeg
        guard let destination = CGImageDestinationCreateWithData(data, type.identifier as CFString, 1, nil) else {
            throw CodeAttachmentError.invalidFile
        }
        CGImageDestinationAddImage(destination, image, nil)
        guard CGImageDestinationFinalize(destination) else { throw CodeAttachmentError.invalidFile }
        return try CodeAttachmentFile(name: name + (png ? ".png" : ".jpg"),
                                      mimeType: png ? "image/png" : "image/jpeg", data: data as Data)
    }

    static func thumbnail(_ file: CodeAttachmentFile, maximum: Int = 300) async -> CGImage? {
        guard !Task.isCancelled,
              let source = CGImageSourceCreateWithURL(file.previewURL as CFURL, nil) else { return nil }
        return scaled(source, maximum: maximum)
    }

    private static func scaled(_ source: CGImageSource, maximum: Int) -> CGImage? {
        let options: [CFString: Any] = [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceShouldCacheImmediately: true,
            kCGImageSourceThumbnailMaxPixelSize: maximum
        ]
        return CGImageSourceCreateThumbnailAtIndex(source, 0, options as CFDictionary)
    }
}
