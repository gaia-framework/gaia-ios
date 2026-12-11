import GaiaSDK
import Foundation
import ImageIO
import UniformTypeIdentifiers

final class MediaLibraryService: MediaClient, @unchecked Sendable {
    private let apiClient: APIClient
    private let imageLoader: (@Sendable (String) async throws -> OriginalNativeImage)?

    init(apiClient: APIClient, imageLoader: (@Sendable (String) async throws -> OriginalNativeImage)? = nil) {
        self.apiClient = apiClient
        self.imageLoader = imageLoader
        super.init(apiClient: apiClient)
    }

    var authorizationGeneration: UUID { apiClient.authorizationGeneration }

    @MainActor lazy var renders = MediaRenderStore(service: self)
    @MainActor private var layerCatalog: (authority: UUID, expires: Date, task: Task<Set<String>, Error>)?

    @MainActor func supportsLayers(_ model: String) async -> Bool {
        let authority = authorizationGeneration
        if layerCatalog?.authority != authority || (layerCatalog?.expires ?? .distantPast) < Date() {
            let task = Task {
                Set(try await generationModels(.image).filter { $0.capabilities?.supportsLayerEditor == true }.map(\.id))
            }
            layerCatalog = (authority, Date().addingTimeInterval(60), task)
        }
        let ids = try? await layerCatalog?.task.value
        return authorizationGeneration == authority && ids?.contains(model) == true
    }

    func layerDraftScope() async throws -> [String] {
        let account = try await apiClient.users.currentAccountID()
        return [apiClient.apiRoot, account]
    }

    @MainActor private var imageReads: [String: ImageRead] = [:]
    @MainActor private var pendingImageReads: [String] = []
    private struct ImageRead {
        let identity = UUID()
        var task: Task<Void, Never>?
        var waiters: [UUID: CheckedContinuation<OriginalNativeImage, Error>] = [:]
    }

    @MainActor func originalImage(id: String) async throws -> OriginalNativeImage {
        let waiter = UUID()
        return try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { continuation in
                guard !Task.isCancelled else { continuation.resume(throwing: CancellationError()); return }
                if imageReads[id] != nil { imageReads[id]?.waiters[waiter] = continuation; return }
                imageReads[id] = ImageRead(waiters: [waiter: continuation])
                pendingImageReads.append(id)
                startPendingImageReads()
            }
        } onCancel: {
            Task { @MainActor in
                imageReads[id]?.waiters.removeValue(forKey: waiter)?.resume(throwing: CancellationError())
                if imageReads[id]?.waiters.isEmpty == true {
                    imageReads.removeValue(forKey: id)?.task?.cancel()
                    pendingImageReads.removeAll { $0 == id }
                    startPendingImageReads()
                }
            }
        }
    }

    @MainActor private func startPendingImageReads() {
        // Gallery prefetch can request more than eight images. Queue them instead of
        // reporting valid media as unavailable, while bounding concurrent downloads.
        while imageReads.values.filter({ $0.task != nil }).count < 8, !pendingImageReads.isEmpty {
            let id = pendingImageReads.removeFirst()
            guard let identity = imageReads[id]?.identity else { continue }
            imageReads[id]?.task = Task {
                let result: Result<OriginalNativeImage, Error>
                do {
                    if let imageLoader { result = .success(try await imageLoader(id)) }
                    else { result = .success(try await loadOriginalImage(id: id)) }
                } catch { result = .failure(error) }
                guard imageReads[id]?.identity == identity, let read = imageReads.removeValue(forKey: id) else { return }
                for completion in read.waiters.values { completion.resume(with: result) }
                startPendingImageReads()
            }
        }
    }

    @MainActor func cancelImageReads() {
        let reads = imageReads.values
        imageReads.removeAll()
        pendingImageReads.removeAll()
        for read in reads {
            read.task?.cancel()
            for waiter in read.waiters.values { waiter.resume(throwing: CancellationError()) }
        }
    }

    private func loadOriginalImage(id: String) async throws -> OriginalNativeImage {
        for attempt in 0..<2 {
            try Task.checkCancellation()
            let media = try await getMedia(id: id)
            guard media.id == id, media.type == .image, (0...OriginalNativeImage.maximumBytes).contains(media.fileSize ?? 0),
                  let url = media.temporaryURLValue,
                  url.scheme == "https" || (url.scheme == "http" && ["localhost", "127.0.0.1"].contains(url.host)) else { throw NativeImageError.unavailable }
            do { return try await OriginalNativeImage.download(url: url, mimeType: media.mimeType, fileName: media.fileName) }
            catch NativeImageError.expired where attempt == 0 { continue }
        }
        throw NativeImageError.unavailable
    }
}

enum NativeImageError: LocalizedError {
    case unavailable, expired, invalid, oversized
    var errorDescription: String? { "This image is unavailable or cannot be decoded safely. No image was regenerated." }
}

struct OriginalNativeImage: Sendable {
    static let maximumBytes = 32 * 1024 * 1024
    let data: Data
    let mimeType: String
    let fileName: String

    static func download(url: URL, mimeType: String?, fileName: String?) async throws -> OriginalNativeImage {
        guard url.user == nil, url.password == nil,
              url.scheme == "https" || (url.scheme == "http" && ["localhost", "127.0.0.1"].contains(url.host)) else { throw NativeImageError.unavailable }
        let configuration = URLSessionConfiguration.ephemeral
        configuration.urlCache = nil
        configuration.httpCookieStorage = nil
        configuration.httpShouldSetCookies = false
        configuration.timeoutIntervalForRequest = 30
        configuration.timeoutIntervalForResource = 45
        let session = URLSession(configuration: configuration, delegate: NativeImageNoRedirect(), delegateQueue: nil)
        defer { session.invalidateAndCancel() }
        // Object storage never receives GAIA headers, tokens or cookies.
        let (bytes, response) = try await session.bytes(from: url)
        guard let http = response as? HTTPURLResponse else { throw NativeImageError.unavailable }
        if [401, 403].contains(http.statusCode) { throw NativeImageError.expired }
        guard (200..<300).contains(http.statusCode), response.expectedContentLength <= maximumBytes else { throw NativeImageError.unavailable }
        var data = Data()
        for try await byte in bytes {
            guard data.count < maximumBytes else { throw NativeImageError.oversized }
            data.append(byte)
            if data.count % 8192 == 0 { try Task.checkCancellation() }
        }
        try Task.checkCancellation()
        let original = try validated(data: data, mimeType: mimeType, fileName: fileName)
        guard response.mimeType == nil || response.mimeType == original.mimeType else { throw NativeImageError.invalid }
        return original
    }

    /// Validate original bytes once without converting format or discarding alpha.
    static func validated(data: Data, mimeType: String?, fileName: String?) throws -> OriginalNativeImage {
        guard !data.isEmpty, data.count <= maximumBytes else { throw NativeImageError.oversized }
        guard let source = CGImageSourceCreateWithData(data as CFData, [kCGImageSourceShouldCache: false] as CFDictionary),
              CGImageSourceGetCount(source) == 1, let type = CGImageSourceGetType(source),
              let properties = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any],
              let width = properties[kCGImagePropertyPixelWidth] as? Int,
              let height = properties[kCGImagePropertyPixelHeight] as? Int,
              width > 0, height > 0, width <= 32768, height <= 32768, width * height <= 64_000_000,
              let format = UTType(type as String), let actualMime = format.preferredMIMEType,
              ["image/png", "image/jpeg", "image/webp"].contains(actualMime),
              mimeType == nil || mimeType == actualMime else { throw NativeImageError.invalid }
        guard CGImageSourceCreateThumbnailAtIndex(source, 0, [kCGImageSourceCreateThumbnailFromImageAlways: true, kCGImageSourceThumbnailMaxPixelSize: 16] as CFDictionary) != nil else { throw NativeImageError.invalid }
        let name = ((fileName ?? "gaia-image") as NSString).lastPathComponent
        let stem = (name as NSString).deletingPathExtension
        return OriginalNativeImage(data: data, mimeType: actualMime, fileName: (stem.isEmpty ? "gaia-image" : stem) + "." + (format.preferredFilenameExtension ?? "png"))
    }

    func preview(maximumDimension: Int = 1120) throws -> CGImage {
        guard let source = CGImageSourceCreateWithData(data as CFData, [kCGImageSourceShouldCache: false] as CFDictionary),
              let image = CGImageSourceCreateThumbnailAtIndex(source, 0, [kCGImageSourceCreateThumbnailFromImageAlways: true,
                  kCGImageSourceCreateThumbnailWithTransform: true, kCGImageSourceThumbnailMaxPixelSize: maximumDimension] as CFDictionary) else { throw NativeImageError.invalid }
        return image
    }
}

private final class NativeImageNoRedirect: NSObject, URLSessionTaskDelegate, @unchecked Sendable {
    func urlSession(_ session: URLSession, task: URLSessionTask, willPerformHTTPRedirection response: HTTPURLResponse,
                    newRequest request: URLRequest, completionHandler: @escaping (URLRequest?) -> Void) {
        completionHandler(nil)
    }
}
