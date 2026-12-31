import Foundation

open class MediaClient: @unchecked Sendable {
    private let apiClient: GaiaClient

    public init(apiClient: GaiaClient) { self.apiClient = apiClient }

    public func listMedia(cursor: String? = nil, type: MediaType? = nil, search: String? = nil, sort: String? = nil) async throws -> MediaLibraryPage {
        var query = [URLQueryItem(name: "limit", value: "50")]
        if let cursor { query.append(URLQueryItem(name: "cursor", value: cursor)) }
        if let type { query.append(URLQueryItem(name: "type", value: type.rawValue)) }
        if let search, !search.isEmpty { query.append(URLQueryItem(name: "query", value: search)) }
        if let sort { query.append(URLQueryItem(name: "sort", value: sort)) }
        return try await apiClient.requestJSON("/media", queryItems: query)
    }

    public func uploadVideo(_ upload: PreparedVideoUpload) async throws -> MediaItem {
        defer { withExtendedLifetime(upload) { /* Keep the resource alive through this point. */ } }
        let data = try await apiClient.upload("/media/videos", file: upload.fileURL,
                                              contentType: "multipart/form-data; boundary=" + upload.boundary)
        let video = try apiClient.decode(MediaItem.self, from: data)
        guard video.type == .video, !video.id.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            throw NetworkError.invalidResponse
        }
        return video
    }

    /// Call again with the same source after an interruption to upload only the missing parts.
    public func uploadMedia(
        _ upload: PreparedMediaUpload,
        partBytes: Int,
        progress: @Sendable (PreparedMediaUpload.Progress) async -> Void = { _ in /* Progress reporting is optional. */ }
    ) async throws -> MediaItem {
        try await upload.send(using: apiClient, partBytes: partBytes, progress: progress)
    }

    public func getMedia(id: String) async throws -> MediaItem {
        try await apiClient.requestJSON(GaiaOperation.getMedia(id: id).path)
    }

    public func generationModels(_ kind: GenerationKind) async throws -> [GenerationModel] {
        struct Catalog: Decodable { let models: [GenerationModel] }
        let catalog: Catalog = try await apiClient.requestJSON("/models", queryItems: [.init(name: "type", value: kind.rawValue)])
        return catalog.models
    }

    public func generate(_ kind: GenerationKind, request: MediaGenerationRequest) async throws -> [MediaItem] {
        struct Response: Decodable { let media: [MediaItem] }
        let result: Response = try await providerRequest(kind == .image ? "/images" : "/videos", request)
        guard !result.media.isEmpty else {
            throw NetworkError.apiError(statusCode: 200, message: "No saved media was returned. Check the library before trying again.", code: nil)
        }
        return result.media
    }

    public func musicModels() async throws -> [MusicGenerationModel] {
        struct Catalog: Decodable { let models: [MusicGenerationModel] }
        let result: Catalog = try await apiClient.requestJSON(GaiaOperation.listMusicModels.path)
        return result.models.filter { !$0.capabilities.formats.isEmpty }
    }

    public func generateLibraryMusic(_ request: MusicGenerationRequest) async throws -> LibraryGenerationResult {
        try await libraryGeneration(GaiaOperation.generateMusic.path, request, expected: .audio, failureCode: "music_generation_failed")
    }

    /// Ask the server to keep saving a library render if the client disconnects.
    /// Only an explicit server outcome permits a fallback notification.
    public func generateLibraryVideo(_ request: MediaGenerationRequest) async throws -> LibraryVideoResult {
        try await libraryGeneration("/videos", request, expected: .video, failureCode: "video_generation_failed")
    }

    private func libraryGeneration<Input: Encodable>(
        _ path: String, _ request: Input, expected: MediaType, failureCode: String
    ) async throws -> LibraryGenerationResult {
        let (data, response) = try await providerResponse(path, request, query: [.init(name: "delivery", value: "library")])
        do {
            _ = try apiClient.validate(response: response, data: data)
        } catch let error as NetworkError {
            guard case .apiError(let status, _, let code) = error, status != 401, status != 403 else { throw error }
            let flags = try JSONDecoder().decode(DeliveryFlags.self, from: data)
            // A proxy can time out after the provider accepts the request. Treat a
            // gateway response without GAIA's failure contract like a lost connection.
            let mayBeGateway = status == 408 || status >= 500
            let unconfirmed = flags.uncertain ?? (mayBeGateway && code != failureCode)
            throw LibraryGenerationFailure(reason: error, completionNotified: flags.completionNotified == true,
                                           uncertain: unconfirmed)
        }
        let result = try JSONDecoder().decode(LibraryGenerationResult.self, from: data)
        guard let first = result.media.first, first.type == expected, !first.id.isEmpty else {
            throw NetworkError.invalidResponse
        }
        return result
    }

    private struct DeliveryFlags: Decodable {
        let completionNotified: Bool?
        let uncertain: Bool?
    }

    public func createLayerDocument(sourceMediaId: String) async throws -> String {
        try await createLayerDocument(sourceMediaId: sourceMediaId, request: .original)
    }

    public func createLayerDocument(sourceMediaId: String, request: ImageLayerRequest) async throws -> String {
        struct Response: Decodable { let svg: String }
        let body = try request.body(sourceMediaId: sourceMediaId)
        let result: Response = try await providerRequest("/images/layer-documents", body)
        return result.svg
    }

    private func providerRequest<Input: Encodable, Output: Decodable>(_ path: String, _ input: Input) async throws -> Output {
        let (data, response) = try await providerResponse(path, input, query: [])
        _ = try apiClient.validate(response: response, data: data)
        return try JSONDecoder().decode(Output.self, from: data)
    }

    private func providerResponse<Input: Encodable>(_ path: String, _ input: Input,
                                                    query: [URLQueryItem]) async throws -> (Data, URLResponse) {
        let verify = apiClient.captureSession()
        var request = try apiClient.buildRequest(path, method: .POST, queryItems: query, body: try JSONEncoder().encode(input),
                                                 headers: [:], requiresAuth: true)
        request.timeoutInterval = 1800
        return try await apiClient.loadData(request, verify: verify)
    }

    public func uploadImage(data: Data, mimeType: String, fileName: String) async throws -> MediaItem {
        guard ["image/png", "image/jpeg", "image/webp"].contains(mimeType),
              !data.isEmpty, data.count <= 20 * 1024 * 1024 else { throw NetworkError.invalidResponse }
        let forbidden = CharacterSet.controlCharacters.union(CharacterSet(charactersIn: "\"/\\"))
        let name = fileName.components(separatedBy: forbidden).joined(separator: "_")
        let boundary = "gaia-\(UUID().uuidString)"
        var body = Data("--\(boundary)\r\nContent-Disposition: form-data; name=\"image\"; filename=\"\(name)\"\r\nContent-Type: \(mimeType)\r\n\r\n".utf8)
        body.append(data)
        body.append(Data("\r\n--\(boundary)--\r\n".utf8))
        return try await apiClient.requestJSON("/media/images", method: .POST, body: body,
                                               headers: ["Content-Type": "multipart/form-data; boundary=\(boundary)"])
    }

    public func deleteMedia(id: String) async throws {
        _ = try await apiClient.request("/media/\(id)", method: .DELETE)
    }

    public func removeFromLibrary(id: String) async throws {
        let path = try GaiaOperation.getMedia(id: id).path + "/library"
        _ = try await apiClient.request(path, method: .DELETE)
    }

    public func editingCapabilities() async throws -> NativeImageEditingCapabilities {
        try await apiClient.requestJSON("/images/edits/capabilities")
    }

    public func uploadEditMask(sourceMediaId: String, png: Data) async throws -> String {
        struct MaskReceipt: Decodable { let mediaId: String }
        let receipt: MaskReceipt = try await apiClient.requestJSON(GaiaOperation.uploadImageEditMask.path, method: .POST,
            payload: ["maskSourceMediaId": sourceMediaId, "dataUrl": "data:image/png;base64," + png.base64EncodedString()])
        return receipt.mediaId
    }

    /// An original or a private mask can be downloaded by its owner even after its delivery URL expires.
    public func downloadImage(id: String) async throws -> Data {
        try await apiClient.perform(.downloadMediaImage(id: id)).0
    }
}

/// A bounded, disk-backed multipart body. Create it off the main actor while the picker URL is accessible.
/// Dropping the last reference removes the local copy, including after cancellation or a failed upload.
public final class PreparedVideoUpload: Sendable {
    public let byteCount: Int
    let fileURL: URL
    let boundary: String

    public convenience init(file: URL, maximumBytes: Int) throws {
        let source = try FileHandle(forReadingFrom: file)
        defer { try? source.close() }
        try self.init(name: file.lastPathComponent, maximumBytes: maximumBytes) {
            try source.read(upToCount: 256 * 1024)
        }
    }

    public convenience init(video: PreparedMediaUpload, maximumBytes: Int) throws {
        guard video.mimeType == "video/mp4" else { throw PreparedMediaUpload.UploadError.invalidFile }
        let source = try FileHandle(forReadingFrom: video.fileURL)
        defer { try? source.close() }
        try self.init(name: video.name, maximumBytes: maximumBytes) {
            try source.read(upToCount: 256 * 1024)
        }
    }

    /// Use for inline clips already in a draft when switching to a model with video uploads.
    public convenience init(name: String, data: Data, maximumBytes: Int) throws {
        var sent = false
        try self.init(name: name, maximumBytes: maximumBytes) {
            defer { sent = true }
            return sent ? nil : data
        }
    }

    private init(name: String, maximumBytes: Int, read: () throws -> Data?) throws {
        guard maximumBytes > 0 else { throw ValidationError.tooLarge(maximumBytes) }
        let boundary = "GAIA-" + UUID().uuidString
        let file = FileManager.default.temporaryDirectory.appendingPathComponent(boundary + ".multipart")
        let stem = URL(fileURLWithPath: name).deletingPathExtension().lastPathComponent
            .replacingOccurrences(of: #"[\p{Cc}"\\/:]"#, with: "_", options: .regularExpression)
        let safeName = (stem.isEmpty ? "video" : String(stem.prefix(96))) + ".mp4"
        let header = "--\(boundary)\r\nContent-Disposition: form-data; name=\"video\"; filename=\"\(safeName)\"\r\n"
            + "Content-Type: video/mp4\r\n\r\n"
        try Data(header.utf8).write(to: file, options: .withoutOverwriting)
        do {
            let output = try FileHandle(forWritingTo: file)
            defer { try? output.close() }
            try output.seekToEnd()
            var count = 0
            while let chunk = try read(), !chunk.isEmpty {
                try Task.checkCancellation()
                guard chunk.count <= maximumBytes - count else { throw ValidationError.tooLarge(maximumBytes) }
                try output.write(contentsOf: chunk)
                count += chunk.count
            }
            guard count > 0 else { throw ValidationError.empty }
            try output.write(contentsOf: Data("\r\n--\(boundary)--\r\n".utf8))
            try output.close()
            self.fileURL = file
            self.boundary = boundary
            self.byteCount = count
        } catch {
            try? FileManager.default.removeItem(at: file)
            throw error
        }
    }

    deinit {
        try? FileManager.default.removeItem(at: fileURL)
    }

    public enum ValidationError: LocalizedError {
        case empty
        case tooLarge(Int)

        public var errorDescription: String? {
            switch self {
            case .empty: return "Choose an MP4 containing video."
            case .tooLarge(let maximum):
                let size = Int64(maximum).formatted(.byteCount(style: .binary))
                return "Choose an MP4 no larger than \(size) for this model."
            }
        }
    }
}
