import GaiaSDK
import CoreImage
import SwiftUI
import UIKit

struct FullScreenImageView: View {
    @Binding var isPresented: Bool
    let images: [UIImage]
    let initialIndex: Int

    @State private var currentIndex: Int

    init(isPresented: Binding<Bool>, images: [UIImage], initialIndex: Int) {
        self._isPresented = isPresented
        self.images = images
        self.initialIndex = initialIndex
        self._currentIndex = State(initialValue: initialIndex)
    }

    var body: some View {
        NavigationStack {
            TabView(selection: $currentIndex) {
                ForEach(0..<images.count, id: \.self) { index in
                    Image(uiImage: images[index])
                        .resizable()
                        .scaledToFit()
                        .tag(index)
                }
            }
            .tabViewStyle(PageTabViewStyle())
            .navigationBarItems(trailing: Button("Close") {
                isPresented = false
            })
            .navigationTitle("Image \(currentIndex + 1) of \(images.count)")
            .navigationBarTitleDisplayMode(.inline)
        }

    }
}

struct SavedImageView: View {
    let reference: SavedImageReference
    let service: MediaLibraryService?
    var onUseForEdit: ((SavedImageReference) -> Void)? = nil
    var showActions = true
    var maximumHeight: CGFloat = 440
    var squarePreview = false
    var centersPreview = false
    var showsSentSelection = false
    var loadWhenVisible = false
    @State private var isVisibleInScroll = false
    @State private var bitmap: UIImage?
    @State private var isGIF = false
    @State private var selectedBitmap: UIImage?
    @State private var selectionUnavailable = false
    @State private var showPaint = true
    @State private var loadedKey: String?
    @State private var failure: NativeImageError?
    @State private var showingViewer = false
    @State private var export: NativeImageExport?
    @State private var exportFile: URL?
    @State private var exportTask: Task<Void, Never>?
    @State private var isExporting = false
    @State private var exportError = false
    @State private var loadAttempt = 0

    private var maskID: String? { showsSentSelection ? reference.editSelection?.maskMediaId : nil }
    private var thumbnail: UIImage? { selectedBitmap ?? bitmap }
    private nonisolated static let previewContext = CIContext(options: [.cacheIntermediates: false])

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            if squarePreview {
                GeometryReader { geometry in
                    ZStack {
                        Color(uiColor: .tertiarySystemGroupedBackground)
                        if let bitmap {
                            Image(uiImage: bitmap)
                                .resizable()
                                .scaledToFit()
                                .frame(width: geometry.size.width, height: geometry.size.height)
                        } else if failure != nil {
                            Label("Image unavailable", systemImage: "photo.badge.exclamationmark")
                                .font(.caption)
                                .foregroundStyle(.secondary)
                                .padding(8)
                        } else {
                            ProgressView().accessibilityLabel("Loading image")
                        }
                    }
                    .frame(width: geometry.size.width, height: geometry.size.height)
                }
                .aspectRatio(1, contentMode: .fit)
                .clipShape(RoundedRectangle(cornerRadius: 16, style: .continuous))
            } else {
                if let bitmap = thumbnail {
                    Button {
                        showPaint = true
                        showingViewer = true
                    } label: {
                        Image(uiImage: bitmap).resizable().scaledToFit()
                            .frame(maxWidth: 560, maxHeight: maximumHeight, alignment: centersPreview ? .center : .leading)
                            .clipShape(RoundedRectangle(cornerRadius: 12))
                            .overlay(alignment: .bottomLeading) {
                                if isGIF {
                                    Text("GIF").font(.caption.bold())
                                        .padding(.horizontal, 8).padding(.vertical, 4)
                                        .background(.regularMaterial, in: Capsule()).padding(6)
                                }
                            }
                    }
                    .frame(maxWidth: .infinity, alignment: centersPreview ? .center : .leading)
                    .buttonStyle(.plain).accessibilityLabel(isGIF ? "Open GIF" : "Enlarge image")
                } else if let failure {
                    Label("Image unavailable", systemImage: "photo.badge.exclamationmark").font(.caption).foregroundStyle(.secondary)
                    if failure.permitsRetry {
                        Button("Retry loading image") { loadAttempt += 1 }.font(.caption).frame(minHeight: 44)
                    }
                } else {
                    ProgressView("Loading image…").frame(minHeight: min(maximumHeight, 100)).accessibilityLabel("Loading image")
                }
            }
            if maskID != nil {
                if selectionUnavailable {
                    Button("Retry loading selection") { loadAttempt += 1 }.font(.caption)
                } else {
                    Label("Painted selection", systemImage: "paintbrush.pointed").font(.caption).foregroundStyle(.secondary)
                }
            }
            if showActions {
                ViewThatFits(in: .horizontal) {
                    HStack(spacing: 12) { actions }
                    VStack(alignment: .leading, spacing: 4) { actions }
                }
                if let mime = reference.mimeType { Text(mime).font(.caption2).foregroundStyle(.secondary) }
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .onScrollVisibilityChange(threshold: 0.01) { visible in
            if loadWhenVisible { isVisibleInScroll = visible }
        }
        .task(id: "\(reference.mediaId):\(maskID ?? ""):\(loadAttempt):\(isVisibleInScroll)") {
            guard !loadWhenVisible || isVisibleInScroll else { return }
            let key = "\(reference.mediaId):\(maskID ?? ""):\(loadAttempt)"
            guard loadedKey != key else { return }
            loadedKey = nil
            bitmap = nil; selectedBitmap = nil; failure = nil; selectionUnavailable = false; showPaint = true
            isGIF = false
            do {
                guard let service else { throw NativeImageError.unavailable }
                let authority = service.authorizationGeneration
                let original = try await service.originalImage(id: reference.mediaId, allowingGIF: true)
                let preview = try await original.poster(maximumDimension: squarePreview ? 640 : 1120)
                try Task.checkCancellation()
                guard authority == service.authorizationGeneration else { throw CancellationError() }
                isGIF = original.isGIF
                bitmap = UIImage(cgImage: preview)
                if let maskID {
                    do {
                        let bytes = try await service.downloadImage(id: maskID)
                        let tinted = try await Self.loadPaintedPreview(preview, maskData: bytes)
                        try Task.checkCancellation()
                        selectedBitmap = UIImage(cgImage: tinted)
                    } catch {
                        guard !Task.isCancelled, !(error is CancellationError) else { return }
                        selectionUnavailable = true
                    }
                }
                if !Task.isCancelled { loadedKey = key }
            } catch {
                guard !Task.isCancelled else { return }
                failure = (error as? NativeImageError) ?? .unavailable
            }
        }
        .coversInlineVoiceCall(showingViewer || export != nil)
        .fullScreenCover(isPresented: $showingViewer) {
            NavigationStack {
                if isGIF, let service {
                    SavedImageViewer(id: reference.mediaId, service: service)
                        .navigationTitle("GIF").navigationBarTitleDisplayMode(.inline)
                        .toolbar {
                            ToolbarItem(placement: .confirmationAction) { Button("Done") { showingViewer = false } }
                        }
                } else if let bitmap = showPaint ? thumbnail : bitmap {
                    NativeZoomImage(image: bitmap).ignoresSafeArea(edges: .bottom).navigationTitle("Image").navigationBarTitleDisplayMode(.inline)
                        .toolbar {
                            if selectedBitmap != nil {
                                ToolbarItem(placement: .bottomBar) {
                                    Button {
                                        showPaint.toggle()
                                    } label: {
                                        HStack {
                                            Image(systemName: showPaint ? "photo" : "paintbrush")
                                            Text(showPaint ? "View original" : "Show selection")
                                        }
                                        .foregroundStyle(.primary)
                                    }
                                    .accessibilityLabel(showPaint ? "View original" : "Show selection")
                                    .accessibilityValue(showPaint ? "Painted selection visible" : "Original image visible")
                                }
                            }
                            ToolbarItem(placement: .confirmationAction) { Button("Done") { showingViewer = false } }
                        }
                }
            }
        }
        .sheet(item: $export, onDismiss: {
            if let exportFile { NativeImageExports.remove(exportFile) }
            exportFile = nil
            NativeImageExports.cleanupExpired()
        }) { item in
            NativeImageShareSheet(url: item.url) { NativeImageExports.remove(item.url); export = nil }
        }
        .alert("Could not export image", isPresented: $exportError) {
            Button(dismissing: "OK", role: .cancel)
        } message: { Text("The original image could not be prepared. No image was regenerated or converted.") }
        .onDisappear { exportTask?.cancel(); exportTask = nil }
    }

    private nonisolated static func loadPaintedPreview(_ source: CGImage, maskData: Data) async throws -> CGImage {
        try Task.checkCancellation()
        let mask = try OriginalNativeImage.validated(data: maskData, mimeType: "image/png", fileName: nil)
        return try paintedPreview(source, mask: mask.preview())
    }

    nonisolated static func paintedPreview(_ source: CGImage, mask: CGImage) throws -> CGImage {
        guard source.width == mask.width, source.height == mask.height else { throw NativeImageError.invalid }
        let base = CIImage(cgImage: source)
        let tint = CIImage(color: CIColor(red: 0, green: 0.72, blue: 1, alpha: 0.5)).cropped(to: base.extent)
        let result = tint.composited(over: base).applyingFilter("CIBlendWithMask",
            parameters: [kCIInputBackgroundImageKey: base, kCIInputMaskImageKey: CIImage(cgImage: mask)])
        guard let image = previewContext.createCGImage(result, from: base.extent) else { throw NativeImageError.invalid }
        return image
    }

    @ViewBuilder private var actions: some View {
        if let onUseForEdit, !isGIF, !reference.isGIF {
            Button { onUseForEdit(reference) } label: { Label("Use for edit", systemImage: "pencil") }
                .buttonStyle(.bordered).disabled(bitmap == nil).frame(minHeight: 44)
        }
        Button {
            guard !isExporting else { return }
            isExporting = true
            exportTask = Task { @MainActor in
                defer { isExporting = false; exportTask = nil }
                do {
                    guard let service else { throw NativeImageError.unavailable }
                    let original = try await service.originalImage(id: reference.mediaId, allowingGIF: true)
                    try Task.checkCancellation()
                    let file = try NativeImageExports.write(original)
                    exportFile = file
                    export = NativeImageExport(url: file)
                } catch is CancellationError { /* Cancellation needs no error message. */ }
                catch { exportError = true }
            }
        } label: { Label(isExporting ? "Preparing…" : "Share", systemImage: "square.and.arrow.up") }
        .disabled(bitmap == nil || isExporting).frame(minHeight: 44)
        .accessibilityHint("Share or save the original image file without converting its format")
    }
}

struct NativeZoomImage: UIViewRepresentable {
    let image: UIImage
    func makeCoordinator() -> Coordinator { Coordinator() }
    func makeUIView(context: Context) -> UIScrollView {
        let scroll = UIScrollView()
        scroll.minimumZoomScale = 1; scroll.maximumZoomScale = 8; scroll.delegate = context.coordinator
        scroll.backgroundColor = .systemBackground
        let imageView = UIImageView(image: image)
        imageView.contentMode = .scaleAspectFit
        imageView.autoresizingMask = [.flexibleWidth, .flexibleHeight]
        imageView.frame = scroll.bounds
        imageView.isAccessibilityElement = true; imageView.accessibilityLabel = "Image preview. Pinch to zoom."
        scroll.addSubview(imageView); context.coordinator.imageView = imageView
        return scroll
    }
    func updateUIView(_ scroll: UIScrollView, context: Context) {
        context.coordinator.imageView?.image = image
        if scroll.zoomScale == 1, context.coordinator.imageView?.frame != scroll.bounds { context.coordinator.imageView?.frame = scroll.bounds }
    }
    final class Coordinator: NSObject, UIScrollViewDelegate {
        weak var imageView: UIImageView?
        func viewForZooming(in _: UIScrollView) -> UIView? { imageView }
    }
}

private struct NativeImageExport: Identifiable { let id = UUID(); let url: URL }
private struct NativeImageShareSheet: UIViewControllerRepresentable {
    let url: URL
    let completion: () -> Void
    func makeUIViewController(context _: Context) -> UIActivityViewController {
        let controller = UIActivityViewController(activityItems: [url], applicationActivities: nil)
        controller.completionWithItemsHandler = { _, _, _, _ in completion() }
        return controller
    }
    func updateUIViewController(_: UIActivityViewController, context _: Context) { /* Configuration is fixed for this presentation. */ }
}

enum NativeImageExports {
    private static var directory: URL { FileManager.default.temporaryDirectory.appendingPathComponent("gaia-image-exports", isDirectory: true) }
    static func write(_ image: OriginalNativeImage) throws -> URL {
        cleanupExpired()
        let owned = directory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: owned, withIntermediateDirectories: true)
        let file = owned.appendingPathComponent(image.fileName)
        do { try image.data.write(to: file, options: [.atomic, .completeFileProtection]) }
        catch { remove(file); throw error }
        Task { @MainActor in
            try? await Task.sleep(for: .seconds(600))
            remove(file)
        }
        return file
    }
    static func remove(_ file: URL) {
        let parent = file.deletingLastPathComponent().standardizedFileURL
        guard parent.deletingLastPathComponent() == directory.standardizedFileURL,
              UUID(uuidString: parent.lastPathComponent) != nil else { return }
        try? FileManager.default.removeItem(at: parent)
    }
    static func cleanupExpired(all: Bool = false) {
        let files = (try? FileManager.default.contentsOfDirectory(at: directory, includingPropertiesForKeys: [.creationDateKey])) ?? []
        for owned in files where UUID(uuidString: owned.lastPathComponent) != nil {
            let date = (try? owned.resourceValues(forKeys: [.creationDateKey]).creationDate) ?? .distantPast
            if all || Date().timeIntervalSince(date) > 600 {
                guard owned.deletingLastPathComponent().standardizedFileURL == directory.standardizedFileURL else { continue }
                try? FileManager.default.removeItem(at: owned)
            }
        }
    }
}

struct NativeImageDraftChat: View {
    let reference: SavedImageReference
    let services: ServiceBundle
    @StateObject private var viewModel: ChatViewModel
    @Environment(\.dismiss) private var dismiss
    init(reference: SavedImageReference, services: ServiceBundle) {
        self.reference = reference; self.services = services
        _viewModel = StateObject(wrappedValue: ChatViewModel(services: services, id: nil))
    }
    var body: some View {
        NavigationStack {
            ChatView(viewModel: viewModel, services: services)
                .toolbar { ToolbarItem(placement: .cancellationAction) { Button("Close") { dismiss() } } }
        }
        .task { viewModel.useImageForEdit(reference) }
    }
}
