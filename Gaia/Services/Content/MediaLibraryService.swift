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

    @MainActor lazy var modelPreferences = ChatModelPreferences()
    @MainActor lazy var renders = MediaRenderStore(service: self)
    @MainActor private var layerCatalog: (authority: UUID, expires: Date, task: Task<Set<String>, Error>)?
    @MainActor private var draftAccount: (authority: UUID, task: Task<String, Error>)?

    func availableMusicModels() async throws -> [MusicGenerationModel] {
        do {
            return try await musicModels()
        } catch let error as NetworkError {
            // Earlier servers reject the optional music catalog at the shared models endpoint.
            switch error {
            case .apiError(let status, _, _), .httpError(let status, _):
                if [400, 404, 422].contains(status) { return [] }
            default:
                break
            }
            throw error
        }
    }

    @MainActor func supportsLayers(_ model: String?) async -> Bool {
        guard let model, !model.isEmpty else { return false }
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

    // Chat rows, the detail sheet and the editor share one account lookup per
    // signed-in session. The API root is fixed for this service instance.
    @MainActor func layerDraftScope() async throws -> [String] {
        let authority = authorizationGeneration
        if draftAccount?.authority != authority {
            draftAccount = (authority, Task { [apiClient] in try await apiClient.users.currentAccountID() })
        }
        guard let task = draftAccount?.task else { throw NativeImageError.unavailable }
        let account: String
        do {
            account = try await task.value
            guard !account.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { throw NativeImageError.invalid }
        } catch {
            if draftAccount?.task == task { draftAccount = nil }
            throw error
        }
        try Task.checkCancellation()
        guard authorizationGeneration == authority else { throw CancellationError() }
        return [apiClient.apiRoot, account]
    }

    func hasLayerDraft(for mediaID: String) async -> Bool {
        let authority = authorizationGeneration
        guard let scope = try? await layerDraftScope(),
              let file = try? LayerDraft.location(scope + [mediaID]) else { return false }
        return FileManager.default.fileExists(atPath: file.path) && authorizationGeneration == authority
    }

    @MainActor private var imageAuthority: UUID?
    @MainActor private var imageReads: [String: ImageRead] = [:]
    @MainActor private var pendingImageReads: [String] = []
    private struct ImageRead {
        let identity = UUID()
        var task: Task<Void, Never>?
        var waiters: [UUID: CheckedContinuation<OriginalNativeImage, Error>] = [:]
    }

    // Coalesce the download, then enforce each consumer's format policy independently.
    @MainActor func originalImage(id: String, allowingGIF: Bool = false) async throws -> OriginalNativeImage {
        let authority = authorizationGeneration
        if imageAuthority != authority {
            cancelImageReads()
            imageAuthority = authority
        }
        let image = try await readImage(id: id)
        try Task.checkCancellation()
        guard authority == authorizationGeneration else { throw CancellationError() }
        guard allowingGIF || !image.isGIF else { throw NativeImageError.invalid }
        return image
    }

    @MainActor private func readImage(id: String) async throws -> OriginalNativeImage {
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
            guard (0...OriginalNativeImage.maximumBytes).contains(media.fileSize ?? 0) else { throw NativeImageError.oversized }
            guard media.id == id, media.type == .image,
                  let url = media.temporaryURLValue,
                  url.scheme == "https" || (url.scheme == "http" && ["localhost", "127.0.0.1"].contains(url.host)) else { throw NativeImageError.unavailable }
            do { return try await OriginalNativeImage.download(url: url, mimeType: media.mimeType, fileName: media.fileName, allowingGIF: true) }
            catch NativeImageError.expired where attempt == 0 { continue }
        }
        throw NativeImageError.unavailable
    }
}

enum NativeImageError: LocalizedError {
    case unavailable, expired, invalid, oversized
    var permitsRetry: Bool { self == .unavailable || self == .expired }
    var errorDescription: String? { "This image is unavailable or cannot be decoded safely. No image was regenerated." }
}

struct OriginalNativeImage: Sendable {
    static let maximumBytes = 32 * 1024 * 1024
    let data: Data
    let mimeType: String
    let fileName: String

    var isGIF: Bool { mimeType == "image/gif" }

    static func download(url: URL, mimeType: String?, fileName: String?, allowingGIF: Bool = false) async throws -> OriginalNativeImage {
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
        guard (200..<300).contains(http.statusCode) else { throw NativeImageError.unavailable }
        guard response.expectedContentLength <= maximumBytes else { throw NativeImageError.oversized }
        var data = Data()
        for try await byte in bytes {
            guard data.count < maximumBytes else { throw NativeImageError.oversized }
            data.append(byte)
            if data.count % 8192 == 0 { try Task.checkCancellation() }
        }
        try Task.checkCancellation()
        let original = try validated(data: data, mimeType: mimeType, fileName: fileName, allowingGIF: allowingGIF)
        guard response.mimeType == nil || response.mimeType == original.mimeType else { throw NativeImageError.invalid }
        return original
    }

    /// Validate original bytes once without converting format or discarding alpha.
    static func validated(data: Data, mimeType: String?, fileName: String?, allowingGIF: Bool = false) throws -> OriginalNativeImage {
        guard !data.isEmpty, data.count <= maximumBytes else { throw NativeImageError.oversized }
        guard let source = CGImageSourceCreateWithData(data as CFData, [kCGImageSourceShouldCache: false] as CFDictionary),
              let type = CGImageSourceGetType(source),
              let properties = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any],
              let width = properties[kCGImagePropertyPixelWidth] as? Int,
              let height = properties[kCGImagePropertyPixelHeight] as? Int,
              width > 0, height > 0, width <= 32768, height <= 32768, width * height <= 64_000_000,
              let format = UTType(type as String), let actualMime = format.preferredMIMEType,
              supports(source: source, format: format, allowingGIF: allowingGIF),
              mimeType == nil || mimeType?.lowercased() == actualMime else { throw NativeImageError.invalid }
        guard CGImageSourceCreateThumbnailAtIndex(source, 0, [kCGImageSourceCreateThumbnailFromImageAlways: true, kCGImageSourceThumbnailMaxPixelSize: 16] as CFDictionary) != nil else { throw NativeImageError.invalid }
        let name = ((fileName ?? "gaia-image") as NSString).lastPathComponent
        let stem = (name as NSString).deletingPathExtension
        return OriginalNativeImage(data: data, mimeType: actualMime, fileName: (stem.isEmpty ? "gaia-image" : stem) + "." + (format.preferredFilenameExtension ?? "png"))
    }

    private static func supports(source: CGImageSource, format: UTType, allowingGIF: Bool) -> Bool {
        if format == .gif {
            return allowingGIF && SavedGIFFrames.canDisplay(source)
        }
        return CGImageSourceGetCount(source) == 1 && [.png, .jpeg, .webP].contains(format)
    }

    nonisolated func poster(maximumDimension: Int) async throws -> CGImage {
        try Task.checkCancellation()
        return try preview(maximumDimension: maximumDimension)
    }

    func preview(maximumDimension: Int = 1120) throws -> CGImage {
        guard let source = CGImageSourceCreateWithData(data as CFData, [kCGImageSourceShouldCache: false] as CFDictionary),
              let image = CGImageSourceCreateThumbnailAtIndex(source, 0, [kCGImageSourceCreateThumbnailFromImageAlways: true,
                  kCGImageSourceShouldCacheImmediately: true, kCGImageSourceCreateThumbnailWithTransform: true,
                  kCGImageSourceThumbnailMaxPixelSize: maximumDimension] as CFDictionary) else { throw NativeImageError.invalid }
        return image
    }
}

private final class NativeImageNoRedirect: NSObject, URLSessionTaskDelegate, @unchecked Sendable {
    func urlSession(_ session: URLSession, task: URLSessionTask, willPerformHTTPRedirection response: HTTPURLResponse,
                    newRequest request: URLRequest, completionHandler: @escaping (URLRequest?) -> Void) {
        completionHandler(nil)
    }
}

extension MediaItem {
    var isGIF: Bool {
        type == .image && (mimeType?.lowercased() == "image/gif" || format?.lowercased() == "gif"
            || (mimeType == nil && fileName?.lowercased().hasSuffix(".gif") == true))
    }
}

extension SavedImageReference {
    var isGIF: Bool {
        mimeType?.lowercased() == "image/gif" || (mimeType == nil && fileName?.lowercased().hasSuffix(".gif") == true)
    }
}

/// Keep one ImageIO source and decode one frame at a time, off the UI thread.
/// Neither the gallery nor the player retains an array of expanded bitmaps.
actor SavedGIFFrames {
    struct Frame: Sendable {
        let image: CGImage
        let delay: Duration
    }

    private let source: CGImageSource
    nonisolated let count: Int
    nonisolated let loopCount: Int

    static func canDisplay(_ source: CGImageSource) -> Bool {
        // Bound the logical canvas as well as individual frames. A small compressed
        // GIF can describe a canvas much larger than its first changed rectangle.
        guard CGImageSourceGetStatus(source) == .statusComplete,
              (1...2048).contains(CGImageSourceGetCount(source)),
              let properties = CGImageSourceCopyProperties(source, nil) as? [CFString: Any],
              let gif = properties[kCGImagePropertyGIFDictionary] as? [CFString: Any],
              let width = gif[kCGImagePropertyGIFCanvasPixelWidth] as? Int,
              let height = gif[kCGImagePropertyGIFCanvasPixelHeight] as? Int else { return false }
        return safeSize(width, height)
    }

    private static func safeSize(_ width: Int, _ height: Int) -> Bool {
        (1...8192).contains(width) && (1...8192).contains(height) && width * height <= 8_388_608
    }

    static func animation(for image: OriginalNativeImage) async throws -> SavedGIFFrames? {
        try Task.checkCancellation()
        guard image.isGIF else { return nil }
        let gif = try SavedGIFFrames(image)
        return gif.count > 1 ? gif : nil
    }

    init(_ image: OriginalNativeImage) throws {
        guard image.isGIF, let source = CGImageSourceCreateWithData(image.data as CFData,
            [kCGImageSourceShouldCache: false] as CFDictionary), Self.canDisplay(source) else {
            throw NativeImageError.invalid
        }
        self.source = source
        count = CGImageSourceGetCount(source)
        let properties = CGImageSourceCopyProperties(source, nil) as? [CFString: Any]
        let gif = properties?[kCGImagePropertyGIFDictionary] as? [CFString: Any]
        loopCount = gif?[kCGImagePropertyGIFLoopCount] as? Int ?? 1
    }

    func frame(at index: Int) throws -> Frame {
        try Task.checkCancellation()
        guard (0..<count).contains(index),
              let properties = CGImageSourceCopyPropertiesAtIndex(source, index, nil) as? [CFString: Any],
              let width = properties[kCGImagePropertyPixelWidth] as? Int,
              let height = properties[kCGImagePropertyPixelHeight] as? Int, Self.safeSize(width, height),
              let image = CGImageSourceCreateThumbnailAtIndex(source, index, [
                kCGImageSourceCreateThumbnailFromImageAlways: true,
                kCGImageSourceShouldCacheImmediately: true,
                kCGImageSourceThumbnailMaxPixelSize: 2048
              ] as CFDictionary) else { throw NativeImageError.invalid }
        let gif = properties[kCGImagePropertyGIFDictionary] as? [CFString: Any]
        let delay = gif?[kCGImagePropertyGIFUnclampedDelayTime] as? Double
            ?? gif?[kCGImagePropertyGIFDelayTime] as? Double ?? 0.1
        return Frame(image: image, delay: .seconds(delay >= 0.02 ? delay : 0.1))
    }
}
