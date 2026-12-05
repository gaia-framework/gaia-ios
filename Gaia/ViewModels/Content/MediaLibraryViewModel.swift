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

    init(services: ServiceBundle) {
        self.mediaLibraryService = services.mediaLibraryService
    }

    func fetchMedia() async {
        guard !isLoading else { return }
        isLoading = true
        defer { isLoading = false }

        do {
            let page = try await mediaLibraryService.listMedia()
            items = page.items
            nextCursor = page.nextCursor
            errorMessage = nil
        } catch {
            errorMessage = error.localizedDescription
        }
    }

    func loadMore() async {
        guard !isLoading, let cursor = nextCursor else { return }
        isLoading = true
        defer { isLoading = false }
        do {
            let page = try await mediaLibraryService.listMedia(cursor: cursor)
            let existing = Set(items.map(\.id))
            items.append(contentsOf: page.items.filter { !existing.contains($0.id) })
            nextCursor = page.nextCursor
            errorMessage = nil
        } catch { errorMessage = "Could not load more media. Try again." }
    }

    func deleteMedia(id: String) async throws {
        try await mediaLibraryService.deleteMedia(id: id)
        items.removeAll { $0.id == id }
    }

    func prepareDownload(for item: MediaItem) async throws -> URL {
        activeDownloadID = item.id
        defer { activeDownloadID = nil }
        if item.type == .image {
            let original = try await mediaLibraryService.originalImage(id: item.id)
            try Task.checkCancellation()
            return try NativeImageExports.write(original)
        }
        return try await Self.prepareFileDownload(id: item.id, service: mediaLibraryService)
    }

    static func prepareFileDownload(id: String, service: MediaLibraryService) async throws -> URL {
        let currentItem = try await service.getMedia(id: id)
        guard let sourceURL = currentItem.temporaryURLValue else { throw NetworkError.invalidURL }
        let (temporaryFileURL, response) = try await URLSession.shared.download(from: sourceURL)
        guard let httpResponse = response as? HTTPURLResponse, (200..<300).contains(httpResponse.statusCode) else {
            try? FileManager.default.removeItem(at: temporaryFileURL)
            throw NetworkError.invalidResponse
        }
        try Task.checkCancellation()
        let fileManager = FileManager.default
        let documentsDirectory = fileManager.temporaryDirectory
        let fileExtension = currentItem.format ?? inferredPathExtension(from: sourceURL, type: currentItem.type)
        let destinationURL = documentsDirectory.appendingPathComponent("media-\(currentItem.id).\(fileExtension)")

        if fileManager.fileExists(atPath: destinationURL.path) {
            try fileManager.removeItem(at: destinationURL)
        }

        try fileManager.moveItem(at: temporaryFileURL, to: destinationURL)
        return destinationURL
    }

    private static func inferredPathExtension(from url: URL, type: MediaType) -> String {
        let pathExtension = url.pathExtension
        if !pathExtension.isEmpty {
            return pathExtension
        }

        switch type {
        case .image:
            return "png"
        case .audio:
            return "mp3"
        case .video:
            return "mp4"
        case .document, .file:
            return "txt"
        }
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

    func load(prepare: () async throws -> URL) async {
        close()
        let current = generation
        isLoading = true
        errorMessage = nil
        do {
            let url = try await prepare()
            try Task.checkCancellation()
            guard current == generation else { return }
            guard url.isFileURL else { throw NetworkError.invalidURL }
            let item = AVPlayerItem(url: url)
            observation = item.publisher(for: \.status).sink { [weak self, weak item] status in
                Task { @MainActor [weak self, weak item] in
                    guard let self, current == self.generation, self.player.currentItem === item else { return }
                    if status == .readyToPlay { self.isLoading = false }
                    if status == .failed {
                        self.isLoading = false
                        self.errorMessage = "This recording could not be played. Close the player, refresh the Media Library, and try again."
                        self.player.pause()
                    }
                }
            }
            player.replaceCurrentItem(with: item)
            if playbackAllowed { player.play() }
        } catch {
            guard current == generation, !Task.isCancelled else { return }
            isLoading = false
            errorMessage = "Could not load this recording. Refresh the Media Library and try again."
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
        isLoading = false
    }
}
