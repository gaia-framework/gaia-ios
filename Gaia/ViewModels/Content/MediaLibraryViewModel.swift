import GaiaSDK
import Foundation
import AVFoundation
import Combine

@MainActor
final class MediaLibraryViewModel: ObservableObject {
    @Published private(set) var items: [MediaItem] = []
    @Published private(set) var isLoading = false
    @Published private(set) var activeDownloadID: String?
    @Published var errorMessage: String?
    @Published private(set) var nextCursor: String?

    private let mediaLibraryService: MediaLibraryService
    private var filter = Query()
    private var generation = UUID()
    struct Query: Hashable {
        var type: MediaType?
        var search = ""
        var sort = "newest"
    }

    private var loadedCursors = Set<String>()

    convenience init(services: ServiceBundle) {
        self.init(service: services.mediaLibraryService)
    }

    init(service: MediaLibraryService) {
        self.mediaLibraryService = service
    }

    func fetchMedia(_ query: Query? = nil, debounceSearch: Bool = false) async {
        guard !Task.isCancelled else { return }
        let current = UUID()
        generation = current
        let searchChanged = query.map { $0.search != filter.search } ?? false
        if let query, query != filter {
            filter = query
            items = []
            nextCursor = nil
            errorMessage = nil
        }
        isLoading = true
        defer { if generation == current { isLoading = false } }

        do {
            if debounceSearch, searchChanged, !filter.search.isEmpty {
                try await Task.sleep(for: .milliseconds(250))
                guard generation == current else { return }
            }
            let page = try await mediaLibraryService.listMedia(type: filter.type, search: filter.search, sort: filter.sort)
            guard generation == current, !Task.isCancelled else { return }
            loadedCursors.removeAll()
            var seen = Set<String>()
            items = page.items.filter { seen.insert($0.id).inserted }
            nextCursor = page.nextCursor
            errorMessage = nil
        } catch {
            if generation == current, !Task.isCancelled { errorMessage = error.localizedDescription }
        }
    }

    func loadMore() async {
        guard !isLoading, let cursor = nextCursor else { return }
        let current = generation
        isLoading = true
        defer { if generation == current { isLoading = false } }
        do {
            let page = try await mediaLibraryService.listMedia(cursor: cursor, type: filter.type, search: filter.search, sort: filter.sort)
            guard generation == current, !Task.isCancelled else { return }
            var seen = Set(items.map(\.id))
            items.append(contentsOf: page.items.filter { seen.insert($0.id).inserted })
            loadedCursors.insert(cursor)
            nextCursor = page.nextCursor.flatMap { loadedCursors.contains($0) ? nil : $0 }
            errorMessage = nil
        } catch { if generation == current, !Task.isCancelled { errorMessage = "Could not load more media. Try again." } }
    }

    func deleteMedia(id: String) async throws {
        try await mediaLibraryService.deleteMedia(id: id)
        forget(id)
    }

    func removeFromLibrary(id: String) async throws {
        try await mediaLibraryService.removeFromLibrary(id: id)
        forget(id)
    }

    private func forget(_ id: String) {
        // An in-flight page can still contain the item that was just removed.
        generation = UUID()
        isLoading = false
        items.removeAll { $0.id == id }
        mediaLibraryService.renders.forgetSavedItem(id)
    }

    func prepareDownload(for item: MediaItem) async throws -> URL {
        activeDownloadID = item.id
        defer { activeDownloadID = nil }
        if item.type == .image {
            let original = try await mediaLibraryService.originalImage(id: item.id, allowingGIF: true)
            try Task.checkCancellation()
            return try NativeImageExports.write(original)
        }
        return try await Self.prepareFileDownload(id: item.id, type: item.type, service: mediaLibraryService, forPlayback: false)
    }

    static func prepareVideoPlayback(id: String, service: MediaLibraryService) async throws -> URL {
        try await prepareFileDownload(id: id, type: .video, service: service, forPlayback: true)
    }

    private static let downloadSession = URLSession(configuration: GaiaNetworkSession.isolatedConfiguration)

    private static func prepareFileDownload(id: String, type: MediaType, service: MediaLibraryService, forPlayback: Bool) async throws -> URL {
        let authority = service.authorizationGeneration
        let item = try await service.getMedia(id: id)
        let source = try deliveryURL(for: item, expectedID: id, expectedType: type)
        let (download, response) = try await downloadSession.download(from: source)
        defer { try? FileManager.default.removeItem(at: download) }
        guard let http = response as? HTTPURLResponse, (200..<300).contains(http.statusCode) else {
            throw NetworkError.invalidResponse
        }
        try Task.checkCancellation()
        guard authority == service.authorizationGeneration else { throw CancellationError() }

        let ext = downloadExtension(for: item, source: source)
        if forPlayback { return try MediaPlaybackFiles.store(download, extension: ext) }
        let fileManager = FileManager.default
        let safeID = id.range(of: #"^[a-zA-Z0-9_-]{1,128}$"#, options: .regularExpression) == nil ? UUID().uuidString : id
        let destination = fileManager.temporaryDirectory.appendingPathComponent("media-\(safeID)").appendingPathExtension(ext)
        if fileManager.fileExists(atPath: destination.path) { try fileManager.removeItem(at: destination) }
        try fileManager.moveItem(at: download, to: destination)
        return destination
    }

    static func deliveryURL(for item: MediaItem, expectedID: String, expectedType: MediaType) throws -> URL {
        guard item.id == expectedID, item.type == expectedType else { throw NetworkError.invalidResponse }
        guard let url = item.temporaryURLValue, let host = url.host, !host.isEmpty, url.user == nil, url.password == nil,
              url.scheme == "https" || (url.scheme == "http" && ["localhost", "127.0.0.1", "[::1]"].contains(host))
        else { throw NetworkError.invalidURL }
        return url
    }

    static func downloadExtension(for item: MediaItem, source: URL) -> String {
        for ext in [item.format, source.pathExtension].compactMap({ $0 }) {
            if ext.range(of: #"^[a-zA-Z0-9]{1,12}$"#, options: .regularExpression) != nil { return ext }
        }
        switch item.type {
        case .image: return "png"
        case .audio: return "mp3"
        case .video: return "mp4"
        case .document, .file: return "txt"
        }
    }
}

/// Each player owns a different file, including when two windows open the same clip.
enum MediaPlaybackFiles {
    private static var directory: URL {
        FileManager.default.temporaryDirectory.appendingPathComponent("gaia-video-playback", isDirectory: true)
    }

    static func store(_ download: URL, extension fileExtension: String) throws -> URL {
        let manager = FileManager.default
        try manager.createDirectory(at: directory, withIntermediateDirectories: true)
        let url = directory.appendingPathComponent(UUID().uuidString).appendingPathExtension(fileExtension)
        try manager.moveItem(at: download, to: url)
        return url
    }

    static func clear() {
        try? FileManager.default.removeItem(at: directory)
    }

    static func remove(_ url: URL) {
        guard url.isFileURL, url.deletingLastPathComponent().standardizedFileURL == directory.standardizedFileURL,
              UUID(uuidString: url.deletingPathExtension().lastPathComponent) != nil else { return }
        try? FileManager.default.removeItem(at: url)
    }
}

@MainActor
final class MediaPlaybackModel: ObservableObject {
    let player = AVPlayer()
    @Published private(set) var isLoading = false
    @Published private(set) var errorMessage: String?
    private var generation = UUID()
    private var observation: AnyCancellable?
    private var playbackAllowed = true
    private var preparedFile: URL?

    func load(prepare: () async throws -> URL) async {
        close()
        let current = generation
        isLoading = true
        errorMessage = nil
        do {
            let url = try await prepare()
            guard !Task.isCancelled, current == generation else {
                MediaPlaybackFiles.remove(url)
                if current == generation { isLoading = false }
                return
            }
            guard url.isFileURL else { throw NetworkError.invalidURL }
            preparedFile = url
            let item = AVPlayerItem(url: url)
            observation = item.publisher(for: \.status).sink { [weak self, weak item] status in
                Task { @MainActor [weak self, weak item] in
                    guard let self, current == self.generation, self.player.currentItem === item else { return }
                    if status == .readyToPlay { self.isLoading = false }
                    if status == .failed {
                        self.isLoading = false
                        self.errorMessage = "This video could not be played."
                        self.player.pause()
                    }
                }
            }
            player.replaceCurrentItem(with: item)
            if playbackAllowed { player.play() }
        } catch {
            guard current == generation, !Task.isCancelled else { return }
            isLoading = false
            errorMessage = "Could not load this video."
        }
    }

    func pause() { player.pause() }

    func setActive(_ active: Bool) {
        playbackAllowed = active
        if !active { player.pause() }
    }

    func close() {
        generation = UUID()
        observation = nil
        player.pause()
        player.replaceCurrentItem(with: nil)
        if let preparedFile { MediaPlaybackFiles.remove(preparedFile) }
        preparedFile = nil
        isLoading = false
    }
}
