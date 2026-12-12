import SwiftUI

/// Shared by the paged library and the chat viewer. Only the selected page
/// downloads the original or decodes frames.
struct SavedImageViewer: View {
    let id: String
    let service: MediaLibraryService
    var isActive = true
    @State private var image: UIImage?
    @State private var frames: SavedGIFFrames?
    @State private var failure: NativeImageError?
    @State private var attempt = 0

    var body: some View {
        ZStack {
            Color(uiColor: .systemBackground)
            if let image {
                if let frames {
                    AnimatedGIFView(poster: image, frames: frames, isActive: isActive)
                } else {
                    NativeZoomImage(image: image)
                }
            } else if let failure {
                ContentUnavailableView {
                    Label("Image unavailable", systemImage: "photo.badge.exclamationmark")
                } description: {
                    Text(failure.permitsRetry ? "Check your connection and try again." : "This file is too large, damaged or unsupported.")
                } actions: {
                    if failure.permitsRetry {
                        Button("Retry image") { attempt += 1 }.buttonStyle(.bordered)
                    }
                }
            } else {
                ProgressView("Loading image…")
            }
        }
        .task(id: "\(id):\(isActive):\(attempt)") {
            image = nil
            frames = nil
            failure = nil
            guard isActive else { return }
            do {
                let authority = service.authorizationGeneration
                let source = try await service.originalImage(id: id, allowingGIF: true)
                let preview = try await source.poster(maximumDimension: source.isGIF ? 2048 : 4096)
                let animation = try await SavedGIFFrames.animation(for: source)
                try Task.checkCancellation()
                guard authority == service.authorizationGeneration else { throw CancellationError() }
                frames = animation
                image = UIImage(cgImage: preview)
            } catch {
                if !Task.isCancelled { failure = (error as? NativeImageError) ?? .unavailable }
            }
        }
    }
}

private struct AnimatedGIFView: View {
    let poster: UIImage
    let frames: SavedGIFFrames
    let isActive: Bool
    @Environment(\.scenePhase) private var phase
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.accessibilityPlayAnimatedImages) private var autoPlay
    @State private var playing: Bool?
    @State private var failed = false
    @State private var current: UIImage?
    @State private var index = 0
    @State private var loops = 0

    private var isPlaying: Bool { playing ?? (autoPlay && !reduceMotion) }

    var body: some View {
        NativeZoomImage(image: current ?? poster)
            .safeAreaInset(edge: .bottom) {
                controls.padding(.bottom, 36)
            }
            .onChange(of: reduceMotion) { _, _ in playing = nil }
            .onChange(of: autoPlay) { _, _ in playing = nil }
            .task(id: isActive && isPlaying && phase == .active) {
                guard isActive, isPlaying, phase == .active else { return }
                await play()
            }
    }

    @ViewBuilder private var controls: some View {
        if failed {
            Text("This GIF can’t play. Showing the first frame.")
                .font(.callout).multilineTextAlignment(.center).padding(.horizontal)
        } else {
            Button {
                playing = !isPlaying
            } label: {
                Label(isPlaying ? "Pause GIF" : "Play GIF", systemImage: isPlaying ? "pause.fill" : "play.fill")
                    .frame(minHeight: 32)
            }
            .buttonStyle(.bordered)
        }
    }

    private func play() async {
        do {
            while !Task.isCancelled {
                let next = try await frames.frame(at: index)
                try Task.checkCancellation()
                current = UIImage(cgImage: next.image)
                try await Task.sleep(for: next.delay)
                try Task.checkCancellation()
                index = (index + 1) % frames.count
                if index == 0 { loops += 1 }
                if frames.loopCount > 0, loops == frames.loopCount {
                    loops = 0
                    playing = false
                    return
                }
            }
        } catch {
            guard !Task.isCancelled else { return }
            failed = true
            current = nil
            playing = false
        }
    }
}
