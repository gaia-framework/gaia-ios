import Foundation

/// Keep a stable snapshot after picker access ends. The UUID and bytes stay unchanged on retries.
/// Create files off the main actor. The last owner releases the private temporary copy.
public final class CodeAttachmentFile: Identifiable, Sendable {
    public let metadata: CodeAttachment
    public var id: String { metadata.id }

    /// Valid only while this handle is retained. Never persist this URL as a task reference.
    public let previewURL: URL
    private let directory: URL

    public convenience init(copying url: URL, mimeType: String, name: String? = nil) throws {
        guard url.isFileURL else { throw CodeAttachmentError.invalidFile }
        let values = try url.resourceValues(forKeys: [.fileSizeKey, .isRegularFileKey])
        guard values.isRegularFile == true, let length = values.fileSize else {
            throw CodeAttachmentError.invalidFile
        }
        let metadata = try Self.describe(name ?? url.lastPathComponent, mimeType, length)
        try self.init(metadata: metadata) { output in
            let input = try FileHandle(forReadingFrom: url)
            defer { try? input.close() }

            var copied = 0
            while let data = try input.read(upToCount: 196_608), !data.isEmpty {
                try Task.checkCancellation()
                guard data.count <= length - copied else { throw CodeAttachmentError.invalidFile }
                try output.write(contentsOf: data)
                copied += data.count
            }
            guard copied == length else { throw CodeAttachmentError.invalidFile }
        }
    }

    public convenience init(name: String, mimeType: String, data: Data) throws {
        let metadata = try Self.describe(name, mimeType, data.count)
        try self.init(metadata: metadata) { try $0.write(contentsOf: data) }
    }

    private static func describe(_ name: String, _ mimeType: String, _ size: Int) throws -> CodeAttachment {
        let clean = name.trimmingCharacters(in: .whitespacesAndNewlines)
        let metadata = CodeAttachment(
            id: UUID().uuidString.lowercased(), name: clean, mimeType: mimeType, size: size
        )
        try metadata.validate()
        return metadata
    }

    private convenience init(metadata: CodeAttachment, write: (FileHandle) throws -> Void) throws {
        try self.init(empty: metadata)
        let output = try FileHandle(forWritingTo: previewURL)
        defer { try? output.close() }
        try write(output)
        try output.synchronize()
        try Task.checkCancellation()
    }

    init(empty metadata: CodeAttachment) throws {
        try metadata.validate()
        guard let ext = metadata.fileExtension, let kind = metadata.kind else {
            throw CodeAttachmentError.invalidFile
        }

        // Quick Look uses the filename as its title. Keep the UUID in the private
        // directory and derive the suffix only from the supported media type.
        let stem = (metadata.name as NSString).deletingPathExtension
        let safe = !stem.isEmpty && !stem.hasPrefix(".") && !stem.contains(":") && stem.utf8.count <= 220
        let filename = (safe ? stem : kind.rawValue.capitalized) + "." + ext
        let manager = FileManager.default
        directory = manager.temporaryDirectory.appending(component: "code-media-" + UUID().uuidString,
                                                         directoryHint: .isDirectory)
        previewURL = directory.appending(component: filename, directoryHint: .notDirectory)
        self.metadata = metadata
        try manager.createDirectory(at: directory, withIntermediateDirectories: false,
                                    attributes: [.posixPermissions: 0o700])
        do {
            try Data().write(to: previewURL, options: .withoutOverwriting)
        } catch {
            try? manager.removeItem(at: directory)
            throw error
        }
    }

    deinit {
        try? FileManager.default.removeItem(at: directory)
    }
}
