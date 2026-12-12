import CryptoKit
import Foundation

/// A private snapshot of a picked file. Take it off the main actor while the picker grant is valid.
/// Each attempt uses the same name and bytes so the server can recover confirmed parts.
public final class PreparedMediaUpload: Sendable {
    private static let playbackExtensions = [
        "video/mp4": "mp4", "audio/mp4": "m4a", "audio/wav": "wav",
        "audio/mpeg": "mp3", "audio/webm": "webm", "audio/ogg": "ogg",
    ]

    public let name: String
    public let mimeType: String
    public let byteCount: Int
    let fileURL: URL

    public convenience init(file: URL, mimeType: String, maximumBytes: Int) throws {
        let source = try FileHandle(forReadingFrom: file)
        defer { try? source.close() }
        try self.init(name: file.lastPathComponent, mimeType: mimeType, maximumBytes: maximumBytes) {
            try source.read(upToCount: 256 * 1024)
        }
    }

    /// For a small inline draft moved to a model with uploads.
    public convenience init(name: String, mimeType: String, data: Data, maximumBytes: Int) throws {
        var remaining: Data? = data
        try self.init(name: name, mimeType: mimeType, maximumBytes: maximumBytes) {
            defer { remaining = nil }
            return remaining
        }
    }

    private init(name: String, mimeType: String, maximumBytes: Int, read: () throws -> Data?) throws {
        guard Self.playbackExtensions[mimeType] != nil,
              maximumBytes > 0 else { throw UploadError.invalidFile }
        let file = FileManager.default.temporaryDirectory.appendingPathComponent("gaia-media-" + UUID().uuidString)
        try Data().write(to: file, options: .withoutOverwriting)
        do {
            let handle = try FileHandle(forWritingTo: file)
            defer { try? handle.close() }
            var size = 0
            while let bytes = try read(), !bytes.isEmpty {
                try Task.checkCancellation()
                guard bytes.count <= maximumBytes - size else { throw UploadError.tooLarge(maximumBytes) }
                try handle.write(contentsOf: bytes)
                size += bytes.count
            }
            guard size > 0 else { throw UploadError.invalidFile }
            try handle.close()

            let source = URL(fileURLWithPath: name)
            let stem = source.deletingPathExtension().lastPathComponent
                .replacingOccurrences(of: #"[\p{Cc}"\\/:]"#, with: "_", options: .regularExpression)
            let suffix = source.pathExtension
            self.name = String(stem.prefix(96)) + (suffix.isEmpty ? "" : "." + suffix)
            self.mimeType = mimeType
            self.byteCount = size
            self.fileURL = file
        } catch {
            try? FileManager.default.removeItem(at: file)
            throw error
        }
    }

    deinit {
        try? FileManager.default.removeItem(at: fileURL)
    }

    /// Make a separate temporary file for local playback, with its extension chosen from the MIME type.
    /// Call off the main actor. The caller owns this copy and must remove it when playback ends.
    public func makePlaybackCopy() throws -> URL {
        guard let ext = Self.playbackExtensions[mimeType] else { throw UploadError.invalidFile }
        try Task.checkCancellation()
        let copy = FileManager.default.temporaryDirectory
            .appendingPathComponent("gaia-playback-" + UUID().uuidString).appendingPathExtension(ext)
        do {
            try FileManager.default.copyItem(at: fileURL, to: copy)
            try Task.checkCancellation()
            return copy
        } catch {
            try? FileManager.default.removeItem(at: copy)
            throw error
        }
    }

    public enum UploadError: LocalizedError {
        case invalidFile
        case tooLarge(Int)
        case partSize

        public var errorDescription: String? {
            switch self {
            case .invalidFile: return "This file is unavailable or invalid. Choose the original file again."
            case .tooLarge(let maximum):
                return "Choose a file no larger than \(Int64(maximum).formatted(.byteCount(style: .binary)))."
            case .partSize: return "This upload configuration is unsupported. Refresh the model catalog."
            }
        }
    }

    public enum Progress: Sendable, Equatable {
        case preparing(completed: Int, total: Int)
        case uploading(completed: Int, total: Int)
        case finishing
    }

    private struct Manifest: Encodable {
        let fileName: String
        let mimeType: String
        let size: Int
        let partHashes: [String]
    }

    private struct Receipt: Decodable {
        let uploadId: String
        let missingParts: [Int]

        func validate(partCount: Int) throws {
            guard uploadId.range(of: #"\A[a-zA-Z0-9_-]{1,256}\z"#, options: .regularExpression) != nil,
                  missingParts.count <= partCount, Set(missingParts).count == missingParts.count,
                  missingParts.allSatisfy({ (0..<partCount).contains($0) }) else {
                throw NetworkError.invalidResponse
            }
        }
    }

    private func readPart(_ index: Int, bytes: Int, handle: FileHandle) throws -> Data {
        let offset = index * bytes
        try handle.seek(toOffset: UInt64(offset))
        let count = min(byteCount - offset, bytes)
        guard let data = try handle.read(upToCount: count), data.count == count else {
            throw UploadError.invalidFile
        }
        return data
    }

    private func hash(_ data: Data) -> String {
        SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined()
    }

    func send(using api: GaiaClient, partBytes: Int, progress: @Sendable (Progress) async -> Void) async throws -> MediaItem {
        // The v1 upload endpoint accepts 8 MiB parts and at most 128 hashes per manifest.
        guard (1...8 * 1024 * 1024).contains(partBytes) else { throw UploadError.partSize }
        let count = (byteCount - 1) / partBytes + 1
        guard count <= 128 else { throw UploadError.partSize }
        let verify = api.cancellationCheck()
        @Sendable func check() throws {
            try Task.checkCancellation()
            try verify()
        }

        func request(_ path: String, method: HTTPMethod, body: Data,
                     headers: [String: String] = [:]) async throws -> (Data, HTTPURLResponse) {
            var request = try api.buildRequest(path, method: method, queryItems: [], body: body,
                                               headers: headers, requiresAuth: true)
            request.timeoutInterval = 300
            // Recheck the original session after resolving the bearer token for each request.
            try check()
            let (data, response) = try await api.loadData(request, verify: check)
            return (data, try api.validate(response: response, data: data))
        }

        try check()
        let handle = try FileHandle(forReadingFrom: fileURL)
        defer { try? handle.close() }
        var hashes: [String] = []
        for index in 0..<count {
            await progress(.preparing(completed: index, total: count))
            try check()
            hashes.append(hash(try readPart(index, bytes: partBytes, handle: handle)))
        }

        try check()
        let manifest = Manifest(fileName: name, mimeType: mimeType, size: byteCount, partHashes: hashes)
        let (data, _) = try await request("/media/uploads", method: .POST, body: api.encode(manifest))
        let receipt = try api.decode(Receipt.self, from: data)
        try receipt.validate(partCount: count)
        let path = "/media/uploads/\(receipt.uploadId)"
        var completed = count - receipt.missingParts.count
        for index in receipt.missingParts {
            await progress(.uploading(completed: completed, total: count))
            try check()
            let part = try readPart(index, bytes: partBytes, handle: handle)
            guard hash(part) == hashes[index] else { throw UploadError.invalidFile }
            try check()
            let (_, response) = try await request(
                "\(path)/parts/\(index)", method: .PUT, body: part, headers: ["Content-Type": "application/octet-stream"]
            )
            guard response.statusCode == 204 else { throw NetworkError.invalidResponse }
            completed += 1
        }

        await progress(.finishing)
        try check()
        let (body, _) = try await request("\(path)/complete", method: .POST, body: Data("{}".utf8))
        let item = try api.decode(MediaItem.self, from: body)
        guard item.type == (mimeType == "video/mp4" ? .video : .audio),
              !item.id.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            throw NetworkError.invalidResponse
        }
        return item
    }
}
