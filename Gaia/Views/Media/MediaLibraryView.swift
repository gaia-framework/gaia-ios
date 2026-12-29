import GaiaSDK
import SwiftUI
import UIKit
import AVKit

extension MediaItem {
    var libraryTitle: String {
        if let songTitle { return songTitle }
        let candidates = origin == .generated ? [prompt, fileName] : [fileName, prompt]
        for candidate in candidates {
            if let title = candidate?.trimmingCharacters(in: .whitespacesAndNewlines), !title.isEmpty {
                return title
            }
        }
        return type.title
    }
}

private struct MediaImageViewerContext: Identifiable, Hashable {
    let id = UUID()
    let ids: [String]
    let startIndex: Int
}

private struct MediaSharePreviewItem: Identifiable {
    let id = UUID()
    let url: URL
}

struct MediaLibraryView: View {
    @Environment(\.dynamicTypeSize) private var typeSize
    @Environment(\.horizontalSizeClass) private var horizontalSizeClass
    @Environment(\.verticalSizeClass) private var verticalSizeClass
    @ScaledMetric(relativeTo: .body) private var compactTileWidth: CGFloat = 148
    @ScaledMetric(relativeTo: .body) private var regularTileWidth: CGFloat = 200
    private enum SortOrder: String, CaseIterable, Identifiable {
        case newest
        case oldest

        var id: String { rawValue }

        var title: String {
            switch self {
            case .newest:
                return "Newest first"
            case .oldest:
                return "Oldest first"
            }
        }
    }

    let services: ServiceBundle
    let initialMediaId: String?
    @State private var pendingImageEdit: SavedImageReference?
    @State private var imageEditDraft: SavedImageReference?

    @StateObject private var viewModel: MediaLibraryViewModel
    @ObservedObject private var renders: MediaRenderStore
    @State private var imageModels: [GenerationModel] = []
    @State private var videoModels: [GenerationModel] = []
    @State private var musicModels: [MusicGenerationModel] = []
    @State private var composer: LibraryAction?
    @State private var pendingComposer: LibraryAction?
    @State private var savedMediaChanged = false
    @State private var modelRequest = UUID()
    @State private var catalogError: String?
    private enum LibraryAction: Identifiable {
        case upload, image, video(MediaItem?), music(MediaItem?)

        var id: String {
            switch self {
            case .upload: "upload"
            case .image: "image"
            case .video(let seed): "video-" + (seed?.id ?? "")
            case .music(let seed): "music-" + (seed?.id ?? "")
            }
        }
    }
    @State private var searchText = ""
    @State private var selectedType: MediaType?
    @State private var sortOrder: SortOrder = .newest
    @State private var selectedItem: MediaItem?
    @State private var hasLoaded = false

    init(services: ServiceBundle, initialMediaId: String? = nil) {
        self.services = services
        self.initialMediaId = initialMediaId
        _viewModel = StateObject(wrappedValue: MediaLibraryViewModel(services: services))
        _renders = ObservedObject(wrappedValue: services.mediaLibraryService.renders)
    }

    private var libraryQuery: MediaLibraryViewModel.Query {
        .init(type: selectedType, search: searchText.trimmingCharacters(in: .whitespacesAndNewlines), sort: sortOrder.rawValue)
    }

    private var galleryColumns: [GridItem] {
        // Use the current window's size class, including iPad multitasking widths.
        [GridItem(.adaptive(minimum: horizontalSizeClass == .compact ? compactTileWidth : regularTileWidth), spacing: 12, alignment: .top)]
    }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 12) {
                creationActions

                if viewModel.isLoading && viewModel.items.isEmpty {
                    ProgressView()
                        .frame(maxWidth: .infinity, minHeight: 240)
                } else if viewModel.items.isEmpty && libraryQuery.type == nil && libraryQuery.search.isEmpty {
                    ContentUnavailableView(
                        "No Media Yet",
                        systemImage: "photo.stack",
                        description: Text("Generated and uploaded media will appear here.")
                    )
                    .frame(maxWidth: .infinity, minHeight: 260)
                } else if viewModel.items.isEmpty {
                    ContentUnavailableView(
                        "No Matching Media",
                        systemImage: "line.3.horizontal.decrease.circle",
                        description: Text("Try a different search term or clear the current type filter.")
                    )
                    .frame(maxWidth: .infinity, minHeight: 260)
                } else {
                    libraryContent
                }
                if viewModel.nextCursor != nil {
                    Button { Task { await viewModel.loadMore() } } label: {
                        Label(viewModel.isLoading ? "Loading…" : "Load More Media", systemImage: "arrow.down.circle")
                            .frame(maxWidth: .infinity, minHeight: 44)
                    }.disabled(viewModel.isLoading)
                }
            }
            .padding(.horizontal, 16)
            .padding(.vertical, verticalSizeClass == .compact ? 6 : 18)
            .gaiaReadableContent(maxWidth: 1200)
        }
        .background(Color(uiColor: .systemGroupedBackground).ignoresSafeArea())
        .navigationTitle("Media Library")
        .navigationBarTitleDisplayMode(.inline)
        .scrollDismissesKeyboard(.interactively)
        .searchable(text: $searchText, placement: .gaiaLibrary(horizontalSizeClass: horizontalSizeClass), prompt: "Search media")
        .task {
            guard !hasLoaded else { return }
            hasLoaded = true
            if let initialMediaId {
                do { selectedItem = try await services.mediaLibraryService.getMedia(id: initialMediaId) }
                catch { viewModel.errorMessage = "The requested media item could not be loaded." }
            }
        }
        .task(id: libraryQuery) {
            await viewModel.fetchMedia(libraryQuery, debounceSearch: true)
        }
        .refreshable {
            await viewModel.fetchMedia(libraryQuery)
            await fetchModels()
        }
        .task { await fetchModels() }
        .onChange(of: renders.revision) { _, _ in Task { await viewModel.fetchMedia() } }
        .sheet(item: $composer, onDismiss: {
            guard savedMediaChanged else { return }
            savedMediaChanged = false
            // Only the server knows whether a new item belongs in this search and page.
            Task { await viewModel.fetchMedia() }
        }) { action in
            switch action {
            case .upload:
                LibraryImageUpload(service: services.mediaLibraryService) { _ in savedMediaChanged = true }
            case .image:
                MediaGenerationComposer(kind: .image, models: imageModels, services: services) { _ in savedMediaChanged = true }
            case .music(let seed):
                MusicGenerationComposer(models: musicModels, services: services, initialItem: seed) {
                    savedMediaChanged = true
                }
            case .video(let seed):
                MediaGenerationComposer(kind: .video, models: videoModels, services: services, initialImage: seed) { _ in
                    savedMediaChanged = true
                }
            }
        }
        .sheet(item: $selectedItem, onDismiss: {
            if let pendingComposer {
                self.pendingComposer = nil
                composer = pendingComposer
                return
            }
            imageEditDraft = pendingImageEdit
            pendingImageEdit = nil
        }) { item in
            MediaDetailSheet(
                item: item,
                isDownloading: viewModel.activeDownloadID == item.id,
                viewerContext: imageViewerContext(for: item),
                onClose: { selectedItem = nil },
                onPrepareDownload: {
                    try await viewModel.prepareDownload(for: item)
                },
                onDelete: {
                    try await viewModel.deleteMedia(id: item.id)
                    selectedItem = nil
                },
                onRemove: {
                    try await viewModel.removeFromLibrary(id: item.id)
                    selectedItem = nil
                },
                imageService: services.mediaLibraryService,
                layerChoices: LayerChoice.available(for: item, models: imageModels),
                onUseInVideo: VideoReferencePlan.canUseInVideo(item, models: videoModels) ? {
                    pendingComposer = .video(item)
                    selectedItem = nil
                } : nil,
                musicAction: musicAction(for: item),
                onUseForEdit: {
                    guard item.type == .image else { return }
                    pendingImageEdit = SavedImageReference(mediaId: item.id, url: item.temporaryUrl, fileName: item.fileName,
                        mimeType: item.mimeType, fileSize: item.fileSize, urlExpiresAt: item.signedUrlExpiresAt)
                    selectedItem = nil
                }
            )
        }
        .fullScreenCover(item: $imageEditDraft) { reference in
            NativeImageDraftChat(reference: reference, services: services)
        }
        .alert("Media Library", isPresented: libraryErrorBinding) {
            Button("OK", role: .cancel) {
                viewModel.errorMessage = nil
            }
        } message: {
            Text(viewModel.errorMessage ?? "An unknown media error occurred.")
        }
    }

    private func musicAction(for item: MediaItem) -> MediaActionItem? {
        let editable = musicModels.contains { $0.canEdit(item) }
        guard editable || musicModels.contains(where: { $0.acceptsReference(item) }) else { return nil }

        return MediaActionItem(title: editable ? "Edit music" : "Use in music", systemImage: "music.note",
                               role: nil, isLoading: false) {
            pendingComposer = .music(item)
            selectedItem = nil
        }
    }

    @ViewBuilder
    private var creationActions: some View {
        VStack(alignment: .leading) {
            ViewThatFits(in: .horizontal) {
                if verticalSizeClass == .compact {
                    HStack(spacing: 16) {
                        creationButtons(compact: true)
                            .buttonStyle(.bordered)
                        Spacer(minLength: 4)
                        filterMenu
                        sortMenu
                    }
                    .font(.subheadline.weight(.medium))
                }
                VStack(alignment: .leading, spacing: 12) {
                    ViewThatFits(in: .horizontal) {
                        HStack { creationButtons(compact: false) }
                            .controlSize(.large)
                        HStack { creationButtons(compact: true) }
                            .font(.subheadline.weight(.medium))
                        if !typeSize.isAccessibilitySize && !imageModels.isEmpty && !videoModels.isEmpty && !musicModels.isEmpty {
                            LazyVGrid(columns: [.init(.flexible()), .init(.flexible())], spacing: 8) {
                                creationButtons(compact: false)
                                    .labelStyle(CreationLabelStyle())
                                    .font(.subheadline.weight(.medium))
                            }
                        }
                        Menu("Add media", systemImage: "plus") {
                            creationButtons(compact: false)
                        }
                        .controlSize(.large)
                    }
                    .buttonStyle(.bordered)
                    toolbarSection
                }
            }
            if let catalogError {
                Button(catalogError + " Retry") { Task { await fetchModels() } }.font(.caption)
            }
            ForEach(renders.pending) { render in
                VStack(alignment: .leading, spacing: 4) {
                    HStack(spacing: 10) {
                        ProgressView().accessibilityHidden(true)
                        Text(render.isMusic ? "Generating music" : "Generating video").font(.subheadline.weight(.semibold))
                        Spacer(minLength: 0)
                    }
                    Text(render.prompt).font(.subheadline).foregroundStyle(.secondary).lineLimit(2)
                    Button("Stop waiting") { renders.cancel(render.id) }
                        .accessibilityHint("The result may still appear in your library.")
                }
                .accessibilityElement(children: .contain)
            }
            if let notice = renders.notice {
                renderNotice(notice)
            }
        }
    }

    private func renderNotice(_ notice: String) -> some View {
        HStack(alignment: .top, spacing: 10) {
            Image(systemName: renders.lastSaved == nil ? "info.circle" : "checkmark.circle.fill")
                .foregroundStyle(.tint)
                .padding(.top, 10)
                .accessibilityHidden(true)

            VStack(alignment: .leading, spacing: 0) {
                Text(notice)
                    .font(.subheadline)
                    .accessibilityAddTraits(.updatesFrequently)
                    .padding(.top, 10)

                if let saved = renders.lastSaved {
                    let title = saved.type == .audio ? "View generated music" : "View generated video"
                    Button { selectedItem = saved } label: {
                        Text(title)
                            .font(.subheadline.weight(.medium))
                            .frame(minHeight: 44)
                    }
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)

            Button { renders.clearNotice() } label: {
                Image(systemName: "xmark")
                    .font(.subheadline.weight(.medium))
                    .foregroundStyle(.secondary)
                    .frame(width: 44, height: 44)
                    .contentShape(Rectangle())
            }
            .accessibilityLabel("Dismiss message")
        }
        .padding(.leading, 14)
        .padding(.vertical, 4)
        .background(Color(uiColor: .secondarySystemGroupedBackground), in: RoundedRectangle(cornerRadius: 16))
    }

    private struct CreationLabelStyle: LabelStyle {
        func makeBody(configuration: Configuration) -> some View {
            HStack(spacing: 6) {
                configuration.icon
                configuration.title
            }
            .frame(maxWidth: .infinity, minHeight: 32)
        }
    }

    @ViewBuilder
    private func creationButtons(compact: Bool) -> some View {
        Button(compact ? "Upload" : "Upload images", systemImage: "square.and.arrow.up") { composer = .upload }
            .accessibilityLabel("Upload images")
        if !imageModels.isEmpty {
            Button(compact ? "Image" : "Create image", systemImage: "photo") { composer = .image }
                .accessibilityLabel("Create image")
        }
        if !videoModels.isEmpty {
            Button(compact ? "Video" : "Create video", systemImage: "video") { composer = .video(nil) }
                .accessibilityLabel("Create video")
        }
        if !musicModels.isEmpty {
            Button(compact ? "Music" : "Create music", systemImage: "music.note") { composer = .music(nil) }
                .accessibilityLabel("Create music")
                .accessibilityIdentifier("library.createMusic")
        }
    }

    private func fetchModels() async {
        let id = UUID()
        modelRequest = id
        async let images = try? services.mediaLibraryService.generationModels(.image)
        async let videos = try? services.mediaLibraryService.generationModels(.video)
        async let music = try? services.mediaLibraryService.availableMusicModels()
        let (imageList, videoList, musicList) = await (images, videos, music)
        guard modelRequest == id, !Task.isCancelled else { return }
        imageModels = imageList ?? []
        videoModels = videoList ?? []
        musicModels = musicList ?? []
        switch (imageList, videoList, musicList) {
        case (nil, .some, .some): catalogError = "Image models unavailable."
        case (.some, nil, .some): catalogError = "Video models unavailable."
        case (.some, .some, nil): catalogError = "Music models unavailable."
        case (.some, .some, .some): catalogError = nil
        default: catalogError = "Generation models unavailable."
        }
    }

    private var libraryContent: some View {
        LazyVGrid(columns: galleryColumns, spacing: 12) {
            ForEach(viewModel.items) { item in
                MediaGridTile(item: item, imageService: services.mediaLibraryService) {
                    selectedItem = item
                }
            }
        }
    }

    private var toolbarSection: some View {
        ViewThatFits(in: .horizontal) {
            HStack {
                filterMenu
                Spacer()
                sortMenu
            }
            VStack(alignment: .leading) {
                filterMenu
                sortMenu
            }
        }
        .font(.subheadline.weight(.medium))
    }

    private var filterMenu: some View {
        Menu {
            Picker("Media type", selection: $selectedType) {
                Text("All media").tag(nil as MediaType?)
                ForEach(MediaType.allCases) { type in
                    Label(type.title, systemImage: type.systemImage).tag(Optional(type))
                }
            }
        } label: {
            Label(selectedType?.title ?? "All media", systemImage: "line.3.horizontal.decrease.circle")
                .frame(minHeight: 44)
        }
        .foregroundStyle(.primary)
        .accessibilityHint("Filter by media type")
    }

    private var sortMenu: some View {
        Menu {
            Picker("Sort", selection: $sortOrder) {
                ForEach(SortOrder.allCases) { order in
                    Text(order.title).tag(order)
                }
            }
        } label: {
            Label(sortOrder.title, systemImage: "arrow.up.arrow.down")
                .frame(minHeight: 44)
        }
        .foregroundStyle(.primary)
    }

    private func imageViewerContext(for item: MediaItem) -> MediaImageViewerContext? {
        guard item.type == .image else {
            return nil
        }

        let ids = viewModel.items.filter { $0.type == .image }.map(\.id)
        guard let index = ids.firstIndex(of: item.id) else {
            return MediaImageViewerContext(ids: [item.id], startIndex: 0)
        }
        return MediaImageViewerContext(ids: ids, startIndex: index)
    }

    private var libraryErrorBinding: Binding<Bool> {
        Binding(
            get: { viewModel.errorMessage != nil },
            set: { isPresented in
                if !isPresented {
                    viewModel.errorMessage = nil
                }
            }
        )
    }
}

private struct MediaGridTile: View {
    let item: MediaItem
    let imageService: MediaLibraryService
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            VStack(alignment: .leading, spacing: 12) {
                if item.type == .image {
                    SavedImageView(reference: SavedImageReference(mediaId: item.id, mimeType: item.mimeType), service: imageService,
                                   showActions: false, maximumHeight: 210, squarePreview: true)
                        .allowsHitTesting(false)
                        .accessibilityHidden(true)
                } else { tilePreview }

                VStack(alignment: .leading, spacing: 8) {
                    Text(item.libraryTitle).font(.caption.weight(.semibold)).lineLimit(2, reservesSpace: true)
                    ViewThatFits(in: .horizontal) {
                        HStack(spacing: 6) {
                            tileBadge(item.uppercaseFormat)
                            tileBadge(item.origin.title)
                        }
                        Text(item.origin.title).font(.caption2).foregroundStyle(.secondary).lineLimit(1)
                    }

                    HStack(spacing: 8) {
                        Text(item.timestampDate?.formatted(date: .abbreviated, time: .omitted) ?? item.timestamp)
                            .font(.caption)
                            .foregroundStyle(Color.gaiaMutedText)
                            .lineLimit(2)
                            .fixedSize(horizontal: false, vertical: true)

                        Spacer(minLength: 0)

                        Image(systemName: "chevron.right")
                            .font(.caption.weight(.semibold))
                            .foregroundStyle(.tertiary)
                    }
                }
            }
            .padding(10)
            .background(
                RoundedRectangle(cornerRadius: 24, style: .continuous)
                    .fill(Color(uiColor: .secondarySystemGroupedBackground))
            )
            .overlay {
                RoundedRectangle(cornerRadius: 24, style: .continuous)
                    .stroke(Color(uiColor: .separator).opacity(0.22), lineWidth: 1)
            }
        }
        .buttonStyle(.plain)
        .accessibilityHint("Show media details")
        .accessibilityIdentifier("media.item.\(item.id)")
    }

    private var tilePreview: some View {
        RoundedRectangle(cornerRadius: 18, style: .continuous)
            .fill(Color(uiColor: .tertiarySystemGroupedBackground))
            .aspectRatio(1, contentMode: .fit)
            .overlay {
                VStack(spacing: 6) {
                    Image(systemName: item.isGeneratedMusic ? "music.note" : item.type.systemImage)
                        .font(.largeTitle)
                        .foregroundStyle(.tint)
                        .accessibilityHidden(true)
                    Text(item.isGeneratedMusic ? "Music" : item.type.title).font(.subheadline.weight(.medium))
                    if !metadataText.isEmpty {
                        Text(metadataText).font(.caption).foregroundStyle(.secondary)
                    }
                }
                .multilineTextAlignment(.center)
                .padding(8)
            }
    }

    private func tileBadge(_ text: String) -> some View {
        Text(text)
            .font(.caption2.weight(.semibold))
            .foregroundStyle(.secondary)
            .padding(.horizontal, 8)
            .padding(.vertical, 5)
            .background(
                Capsule(style: .continuous)
                    .fill(Color(uiColor: .tertiarySystemGroupedBackground))
            )
            .overlay {
                Capsule(style: .continuous)
                    .stroke(Color(uiColor: .separator).opacity(0.22), lineWidth: 1)
            }
    }
    private var metadataText: String {
        var entries: [String] = []
        if let fileSize = formatFileSize(item.fileSize) {
            entries.append(fileSize)
        }
        if let duration = item.duration, duration > 0, duration < Double(Int32.max) {
            entries.append(formatDuration(duration))
        }
        return entries.joined(separator: "  ·  ")
    }

    private func formatFileSize(_ fileSize: Int?) -> String? {
        guard let fileSize, fileSize > 0 else {
            return nil
        }

        let formatter = ByteCountFormatter()
        formatter.countStyle = .file
        return formatter.string(fromByteCount: Int64(fileSize))
    }

    private func formatDuration(_ duration: Double) -> String {
        let totalSeconds = Int(duration.rounded())
        let minutes = totalSeconds / 60
        let seconds = totalSeconds % 60
        return String(format: "%d:%02d", minutes, seconds)
    }
}

private struct MediaDetailSheet: View {
    let item: MediaItem
    let isDownloading: Bool
    let viewerContext: MediaImageViewerContext?
    let onClose: () -> Void
    let onPrepareDownload: () async throws -> URL
    let onDelete: () async throws -> Void
    let onRemove: () async throws -> Void
    let imageService: MediaLibraryService
    let layerChoices: [LayerChoice]
    var onUseInVideo: (() -> Void)? = nil
    var musicAction: MediaActionItem? = nil
    var onUseForEdit: (() -> Void)? = nil

    @State private var imageViewerContext: MediaImageViewerContext?
    @State private var sharePreviewItem: MediaSharePreviewItem?
    @State private var feedbackMessage: String?
    @State private var isShowingDeleteConfirmation = false
    @State private var isShowingRemoveConfirmation = false
    @State private var isShowingPlayback = false
    @State private var editingLayers = false
    @State private var hasLayerDraft = false

    var body: some View {
        NavigationStack {
            let detailTitle: String = if item.isGeneratedMusic {
                "Music"
            } else if item.type == .image { "Media Details" } else { item.type.title }
            GeometryReader { geometry in
                let previewHeightCap = min(max(geometry.size.height * 0.3, 210), 290)

                ScrollView {
                    detailContent(previewHeightCap: previewHeightCap)
                        .gaiaReadableContent(maxWidth: 820)
                }
                .scrollBounceBehavior(.basedOnSize)
            }
            .background(Color(uiColor: .systemGroupedBackground).ignoresSafeArea())
            .navigationTitle(detailTitle)
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarTrailing) {
                    Menu {
                        if item.type == .image, !item.isGIF, let onUseForEdit { Button("Use for edit", systemImage: "pencil", action: onUseForEdit) }
                        Button("Remove from library", systemImage: "minus.circle", role: .destructive) {
                            isShowingRemoveConfirmation = true
                        }
                    } label: { Label("Media actions", systemImage: "ellipsis.circle") }
                }
                ToolbarItem(placement: .topBarLeading) {
                    Button("Close") {
                        onClose()
                    }
                }
            }
        }
        .sheet(item: $imageViewerContext) { context in
            MediaImageViewer(ids: context.ids, startIndex: context.startIndex, service: imageService)
        }
        .sheet(item: $sharePreviewItem) { item in
            LibraryShareSheet(items: [item.url])
        }
        .sheet(isPresented: $isShowingPlayback) {
            MediaPlaybackSheet(title: item.type.title) {
                try await MediaLibraryViewModel.prepareVideoPlayback(id: item.id, service: imageService)
            }
        }
        .task(id: layerChoices) {
            guard item.type == .image, !item.isGIF, layerChoices.isEmpty else { return }
            let saved = await imageService.hasLayerDraft(for: item.id)
            guard !Task.isCancelled else { return }
            hasLayerDraft = saved
        }
        .fullScreenCover(isPresented: $editingLayers) {
            NativeLayerEditor(item: item, service: imageService, choices: layerChoices)
        }
        .alert("Remove from library?", isPresented: $isShowingRemoveConfirmation) {
            Button("Remove", role: .destructive) {
                Task {
                    do { try await onRemove() }
                    catch { feedbackMessage = error.localizedDescription }
                }
            }
            Button(dismissing: "Cancel", role: .cancel)
        } message: {
            Text("This item will disappear from your media library.")
        }
        .alert("Delete Media", isPresented: $isShowingDeleteConfirmation) {
            Button("Delete", role: .destructive) {
                Task {
                    do {
                        try await onDelete()
                    } catch {
                        feedbackMessage = error.localizedDescription
                    }
                }
            }
            Button(dismissing: "Cancel", role: .cancel)
        } message: {
            Text("Are you sure you want to delete this media item?")
        }
        .alert("Media Library", isPresented: feedbackAlertBinding) {
            Button("OK", role: .cancel) {
                feedbackMessage = nil
            }
        } message: {
            Text(feedbackMessage ?? "An unknown media error occurred.")
        }
        .presentationDetents([.large])
        .presentationDragIndicator(.visible)
    }

    private func detailContent(previewHeightCap: CGFloat) -> some View {
        MediaCard(
            item: item,
            isDownloading: isDownloading,
            previewHeightCap: previewHeightCap,
            onOpen: openMedia,
            onCopyPrompt: copyPrompt,
            onDownload: { Task { await handleDownload() } },
            onDelete: { isShowingDeleteConfirmation = true },
            imageService: imageService,
            onEditLayers: !layerChoices.isEmpty || hasLayerDraft ? { editingLayers = true } : nil,
            onUseInVideo: onUseInVideo,
            musicAction: musicAction
        )
        .padding(16)
    }

    private func openMedia() {
        if item.type == .video { isShowingPlayback = true; return }
        guard let viewerContext else {
            Task { await handleDownload() }
            return
        }

        imageViewerContext = viewerContext
    }

    private func copyPrompt() {
        guard let prompt = item.prompt?.trimmingCharacters(in: .whitespacesAndNewlines),
              !prompt.isEmpty else {
            return
        }

        UIPasteboard.general.string = prompt
        feedbackMessage = "Prompt copied to clipboard."
    }

    private func handleDownload() async {
        do {
            let localURL = try await onPrepareDownload()
            sharePreviewItem = MediaSharePreviewItem(url: localURL)
        } catch {
            feedbackMessage = error.localizedDescription
        }
    }

    private var feedbackAlertBinding: Binding<Bool> {
        Binding(
            get: { feedbackMessage != nil },
            set: { isPresented in
                if !isPresented {
                    feedbackMessage = nil
                }
            }
        )
    }
}

struct MediaPlaybackSheet: View {
    var title = "Recording"
    let prepare: () async throws -> URL
    @State private var attempt = 0
    @StateObject private var model = MediaPlaybackModel()
    @Environment(\.dismiss) private var dismiss
    @Environment(\.scenePhase) private var scenePhase

    var body: some View {
        NavigationStack {
            ZStack {
                Color.black
                VideoPlayer(player: model.player)
                if model.isLoading { ProgressView("Loading video…").tint(.white).foregroundStyle(.white) }
                if let message = model.errorMessage {
                    VStack(spacing: 12) {
                        Text(message).foregroundStyle(.white)
                        Button("Retry") { attempt += 1 }.buttonStyle(.borderedProminent)
                    }
                    .padding().background(.black.opacity(0.8))
                }
            }
            .navigationTitle(title)
            .navigationBarTitleDisplayMode(.inline)
            .toolbar { ToolbarItem(placement: .cancellationAction) { Button("Close") { dismiss() } } }
            .task(id: attempt) {
                model.setActive(scenePhase == .active)
                await model.load(prepare: prepare)
            }
            .onChange(of: scenePhase) { _, phase in model.setActive(phase == .active) }
            .onDisappear { model.close() }
        }
        .presentationDetents([.large])
    }
}

private struct MediaCard: View {
    let item: MediaItem
    let isDownloading: Bool
    let previewHeightCap: CGFloat?
    let onOpen: () -> Void
    let onCopyPrompt: () -> Void
    let onDownload: () -> Void
    let onDelete: () -> Void
    var imageService: MediaLibraryService? = nil

    var onEditLayers: (() -> Void)? = nil
    var onUseInVideo: (() -> Void)? = nil
    var musicAction: MediaActionItem? = nil
    @State private var isPromptExpanded = false

    private var shouldShowPromptToggle: Bool {
        (item.prompt?.count ?? 0) > 160
    }

    private var promptText: String? {
        item.prompt?.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private var previewHeight: CGFloat {
        guard let resolution = item.resolution,
              resolution.width > 0,
              resolution.height > 0 else {
            return previewHeightCap ?? 280
        }

        let portraitRatio = CGFloat(resolution.height) / CGFloat(resolution.width)
        let intrinsicHeight: CGFloat

        switch portraitRatio {
        case ..<0.85:
            intrinsicHeight = 230
        case ..<1.2:
            intrinsicHeight = 280
        default:
            intrinsicHeight = 360
        }

        guard let previewHeightCap else {
            return intrinsicHeight
        }

        return min(intrinsicHeight, previewHeightCap)
    }

    private var previewAspectRatio: CGFloat? {
        guard let resolution = item.resolution,
              resolution.width > 0,
              resolution.height > 0 else {
            return nil
        }

        return CGFloat(resolution.width) / CGFloat(resolution.height)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            if item.type == .image, let imageService {
                Button(action: onOpen) {
                    SavedImageView(reference: SavedImageReference(mediaId: item.id, mimeType: item.mimeType), service: imageService,
                                   showActions: false, maximumHeight: previewHeight, centersPreview: true)
                        .allowsHitTesting(false)
                        .accessibilityHidden(true)
                }.buttonStyle(.plain).accessibilityLabel("View image")
            } else if item.type == .audio, let imageService {
                MusicPlaybackControls(id: item.id, name: item.songTitle ?? item.fileName ?? "Audio track", service: imageService)
            } else { mediaPreview }

            HStack(alignment: .top) {
                VStack(alignment: .leading, spacing: 8) {
                    HStack(spacing: 8) {
                        badge(item.uppercaseFormat)
                        badge(item.origin.title)
                    }

                    Text(item.timestampDate?.formatted(date: .abbreviated, time: .shortened) ?? item.timestamp)
                        .font(.caption)
                        .foregroundStyle(Color.gaiaMutedText)
                }

                Spacer(minLength: 0)

                let actionLabel: LocalizedStringKey = if item.type == .image {
                    "View image"
                } else if item.type == .video { "Play video" } else { "Download media" }
                if (item.type != .image && item.type != .audio) || imageService == nil { Button(action: onOpen) {
                    let actionSymbol: String = if item.type == .image {
                        "arrow.up.right"
                    } else if item.type == .video {
                        "play.fill"
                    } else {
                        "square.and.arrow.down"
                    }
                    Image(systemName: actionSymbol)
                        .font(.footnote.weight(.bold))
                        .foregroundStyle(.secondary)
                        .frame(width: 32, height: 32)
                        .background(
                            Circle()
                                .fill(Color(uiColor: .secondarySystemGroupedBackground))
                        )
                }
                .buttonStyle(.plain)
                .accessibilityLabel(actionLabel)
                .disabled(isDownloading)
                }
            }

            if metadataText.isEmpty == false {
                Text(metadataText)
                    .font(.caption)
                    .foregroundStyle(Color.gaiaMutedText)
            }

            if let generationModel = item.generationModel, !generationModel.isEmpty {
                LabeledContent("Model") {
                    Text(generationModel)
                        .foregroundStyle(.primary)
                }
                .font(.subheadline)
            }
            if let fileName = item.fileName {
                LabeledContent("Filename") {
                    Text(fileName).textSelection(.enabled)
                    Button("Copy filename", systemImage: "doc.on.doc") { UIPasteboard.general.string = fileName }.labelStyle(.iconOnly)
                }.font(.subheadline)
            }
            if let mime = item.mimeType { LabeledContent("Type", value: mime).font(.subheadline) }

            if let promptText, !promptText.isEmpty {
                VStack(alignment: .leading, spacing: 6) {
                    Text("Prompt")
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(Color.gaiaMutedText)

                    Text(promptText)
                        .font(.subheadline)
                        .foregroundStyle(.primary)
                        .lineLimit(isPromptExpanded || !shouldShowPromptToggle ? nil : 3)
                        .textSelection(.enabled)

                    if shouldShowPromptToggle {
                        Button(isPromptExpanded ? "Show less" : "Show more") {
                            isPromptExpanded.toggle()
                        }
                        .font(.caption.weight(.semibold))
                        .buttonStyle(.plain)
                    }
                }
            }

            if let songText = item.songText, !songText.isEmpty {
                DisclosureGroup("Song details") {
                    Text(songText)
                        .font(.subheadline)
                        .textSelection(.enabled)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .padding(.vertical, 8)
                }
            }

            actionSection
        }
        .mediaPanelStyle(cornerRadius: 24)
    }

    @ViewBuilder
    private var actionSection: some View {
        let actionItems = mediaActionItems

        let columns = item.type == .audio && actionItems.count == 4 && !typeSize.isAccessibilitySize
            ? Array(repeating: GridItem(.flexible(), spacing: 10), count: 2)
            : [GridItem(.adaptive(minimum: actionWidth), spacing: 10)]

        LazyVGrid(columns: columns, spacing: 8) {
            ForEach(actionItems) { item in
                actionButton(
                    title: item.title,
                    systemImage: item.systemImage,
                    role: item.role,
                    isLoading: item.isLoading,
                    action: item.action
                )
            }
        }
    }

    @Environment(\.dynamicTypeSize) private var typeSize
    @ScaledMetric(relativeTo: .body) private var actionWidth: CGFloat = 132

    private var mediaActionItems: [MediaActionItem] {
        var items: [MediaActionItem] = []

        if let musicAction { items.append(musicAction) }
        if let onUseInVideo {
            items.append(MediaActionItem(title: "Use in video", systemImage: "video.badge.plus", role: nil,
                                         isLoading: false, action: onUseInVideo))
        }
        if let onEditLayers {
            items.append(MediaActionItem(title: "Edit layers", systemImage: "square.3.layers.3d", role: nil,
                                         isLoading: false, action: onEditLayers))
        }
        if item.type == .video {
            items.append(MediaActionItem(title: "Play", systemImage: "play.fill", role: nil,
                isLoading: isDownloading, action: onOpen))
        }

        if promptText?.isEmpty == false {
            items.append(
                MediaActionItem(
                    title: "Copy Prompt",
                    systemImage: "doc.on.doc",
                    role: nil,
                    isLoading: false,
                    action: onCopyPrompt
                )
            )
        }

        items.append(
            MediaActionItem(
                title: item.type == .image ? "Save" : "Download",
                systemImage: "square.and.arrow.down",
                role: nil,
                isLoading: isDownloading,
                action: onDownload
            )
        )

        items.append(
            MediaActionItem(
                title: "Delete",
                systemImage: "trash",
                role: .destructive,
                isLoading: false,
                action: onDelete
            )
        )

        return items
    }

    @ViewBuilder
    private var mediaPreview: some View {
        switch item.type {
        case .image:
            Button(action: onOpen) {
                AsyncImage(url: item.temporaryURLValue) { phase in
                    switch phase {
                    case .empty:
                        previewPlaceholder(systemImage: item.type.systemImage)
                    case .success(let image):
                        image
                            .resizable()
                            .scaledToFit()
                            .frame(maxWidth: .infinity)
                            .aspectRatio(previewAspectRatio, contentMode: .fit)
                            .clipShape(RoundedRectangle(cornerRadius: 20, style: .continuous))
                            .overlay {
                                RoundedRectangle(cornerRadius: 20, style: .continuous)
                                    .stroke(Color(uiColor: .separator).opacity(0.18), lineWidth: 1)
                            }
                    case .failure:
                        previewPlaceholder(systemImage: "photo.badge.exclamationmark")
                    @unknown default:
                        previewPlaceholder(systemImage: item.type.systemImage)
                    }
                }
            }
            .buttonStyle(.plain)
        case .video:
            Button(action: onOpen) { previewPlaceholder(systemImage: "play.circle.fill") }
                .buttonStyle(.plain).accessibilityLabel("Play video").disabled(isDownloading)
        default:
            previewPlaceholder(systemImage: item.type.systemImage)
        }
    }

    private func previewPlaceholder(systemImage: String) -> some View {
        RoundedRectangle(cornerRadius: 18, style: .continuous)
            .fill(Color(uiColor: .secondarySystemGroupedBackground))
            .frame(maxWidth: .infinity)
            .aspectRatio(previewAspectRatio, contentMode: .fit)
            .frame(height: previewAspectRatio == nil ? previewHeight : nil)
            .overlay {
                previewPlaceholderContent(systemImage: systemImage)
            }
    }

    private func previewPlaceholderContent(systemImage: String) -> some View {
        VStack(spacing: 10) {
            Image(systemName: systemImage)
                .font(.system(size: 28, weight: .semibold))
                .foregroundStyle(.secondary)
            Text(item.type.title)
                .font(.subheadline.weight(.semibold))
                .foregroundStyle(.secondary)
        }
    }

    private var metadataText: String {
        var entries: [String] = []
        if let resolution = item.resolution?.label {
            entries.append(resolution)
        }
        if let fileSize = formatFileSize(item.fileSize) {
            entries.append(fileSize)
        }
        if let duration = item.duration, duration > 0, duration < Double(Int32.max) {
            entries.append(formatDuration(duration))
        }
        return entries.joined(separator: "  ·  ")
    }

    private func badge(_ text: String) -> some View {
        Text(text)
            .font(.caption.weight(.semibold))
            .foregroundStyle(.secondary)
            .padding(.horizontal, 10)
            .padding(.vertical, 6)
            .background(
                Capsule(style: .continuous)
                    .fill(Color(uiColor: .secondarySystemGroupedBackground))
            )
            .overlay {
                Capsule(style: .continuous)
                    .stroke(Color.gaiaSurfaceBorder.opacity(0.65), lineWidth: 1)
            }
    }

    @ViewBuilder
    private func actionButton(title: String, systemImage: String, role: ButtonRole?, isLoading: Bool, action: @escaping () -> Void) -> some View {
        let button = Button(role: role, action: action) {
            actionButtonLabel(title: title, systemImage: systemImage, isLoading: isLoading)
        }
        .controlSize(item.type == .audio ? .regular : .large)
        .disabled(isLoading)
        .foregroundStyle(role == .destructive ? Color.red : Color.primary)
        if #available(iOS 26.0, *) {
            button.buttonStyle(.glass)
        } else {
            button.buttonStyle(.bordered)
        }
    }

    private func actionButtonLabel(title: String, systemImage: String, isLoading: Bool) -> some View {
        HStack(spacing: 6) {
            if isLoading {
                ProgressView()
                    .controlSize(.small)
            } else {
                Image(systemName: systemImage)
            }
            Text(title)
                .multilineTextAlignment(.center)
                .fixedSize(horizontal: false, vertical: true)
        }
        .font(item.type == .audio ? .subheadline.weight(.medium) : nil)
        .frame(maxWidth: .infinity, minHeight: item.type == .audio ? 32 : nil)
    }

    private func formatFileSize(_ fileSize: Int?) -> String? {
        guard let fileSize, fileSize > 0 else {
            return nil
        }

        let formatter = ByteCountFormatter()
        formatter.countStyle = .file
        return formatter.string(fromByteCount: Int64(fileSize))
    }

    private func formatDuration(_ duration: Double) -> String {
        let totalSeconds = Int(duration.rounded())
        let minutes = totalSeconds / 60
        let seconds = totalSeconds % 60
        return String(format: "%d:%02d", minutes, seconds)
    }
}

private struct MediaActionItem: Identifiable {
    var id: String { title }
    let title: String
    let systemImage: String
    let role: ButtonRole?
    let isLoading: Bool
    let action: () -> Void
}

private struct MediaImageViewer: View {
    let ids: [String]
    let service: MediaLibraryService
    @Environment(\.dismiss) private var dismiss
    @State private var selection: Int

    init(ids: [String], startIndex: Int, service: MediaLibraryService) {
        self.ids = ids
        self.service = service
        _selection = State(initialValue: startIndex)
    }

    var body: some View {
        NavigationStack {
            TabView(selection: $selection) {
                ForEach(Array(ids.enumerated()), id: \.element) { index, id in
                    SavedImageViewer(id: id, service: service, isActive: selection == index).tag(index)
                }
            }
            .tabViewStyle(.page(indexDisplayMode: .automatic))
            .background(Color(uiColor: .systemBackground))
            .navigationTitle("Image \(selection + 1) of \(ids.count)")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Close") { dismiss() } }
            }
        }
    }
}

struct LibraryShareSheet: UIViewControllerRepresentable {
    let items: [Any]

    func makeUIViewController(context _: Context) -> UIActivityViewController {
        UIActivityViewController(activityItems: items, applicationActivities: nil)
    }

    func updateUIViewController(_: UIActivityViewController, context _: Context) { /* Configuration is fixed for this presentation. */ }
}

private extension View {
    func mediaPanelStyle(cornerRadius: CGFloat) -> some View {
        padding(18)
            .background(
                RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
                    .fill(Color(uiColor: .secondarySystemGroupedBackground))
            )
            .overlay {
                RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
                    .stroke(Color(uiColor: .separator).opacity(0.28), lineWidth: 1)
            }
    }
}

/// A focused destination for a camera result; avoids loading the entire library first.
struct CameraMediaResultView: View {
    let mediaId: String
    let services: ServiceBundle
    @StateObject private var downloads: MediaLibraryViewModel
    @StateObject private var playback = MediaPlaybackModel()
    @State private var item: MediaItem?
    @State private var localURL: URL?
    @State private var failed = false
    @State private var attempt = 0
    @Environment(\.scenePhase) private var scenePhase

    init(mediaId: String, services: ServiceBundle) {
        self.mediaId = mediaId; self.services = services
        _downloads = StateObject(wrappedValue: MediaLibraryViewModel(services: services))
    }

    var body: some View {
        ZStack {
            Color.black.ignoresSafeArea()
            if failed {
                VStack(spacing: 16) {
                    Label("This media could not be loaded.", systemImage: "exclamationmark.triangle")
                    Button("Try Again") { attempt += 1 }.buttonStyle(.borderedProminent)
                }.foregroundStyle(.white).padding()
            } else if item?.type == .video {
                VideoPlayer(player: playback.player)
                if playback.isLoading { ProgressView("Loading recording…").tint(.white).foregroundStyle(.white) }
                if let error = playback.errorMessage {
                    VStack(spacing: 16) {
                        Text(error)
                        Button("Try Again") { attempt += 1 }.buttonStyle(.borderedProminent)
                    }.foregroundStyle(.white).padding().background(.black.opacity(0.8))
                }
            } else if let localURL, let image = UIImage(contentsOfFile: localURL.path) {
                Image(uiImage: image).resizable().scaledToFit().accessibilityLabel("Camera snapshot")
            } else { ProgressView("Loading media…").tint(.white).foregroundStyle(.white) }
        }
        .toolbar(.hidden, for: .tabBar)
        .navigationTitle(item?.type == .video ? "Recording" : "Snapshot")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            if let localURL { ToolbarItem(placement: .primaryAction) { ShareLink(item: localURL) { Image(systemName: "square.and.arrow.up") }.accessibilityLabel("Share media") } }
        }
        .task(id: attempt) {
            failed = false
            localURL = nil
            do {
                let result = try await services.mediaLibraryService.getMedia(id: mediaId)
                try Task.checkCancellation()
                item = result
                if result.type == .video {
                    playback.setActive(scenePhase == .active)
                    await playback.load {
                        let url = try await downloads.prepareDownload(for: result)
                        try Task.checkCancellation()
                        localURL = url
                        return url
                    }
                } else {
                    let url = try await downloads.prepareDownload(for: result)
                    try Task.checkCancellation()
                    guard UIImage(contentsOfFile: url.path) != nil else { throw NetworkError.invalidResponse }
                    localURL = url
                }
            } catch { if !Task.isCancelled { failed = true } }
        }
        .onChange(of: scenePhase) { _, phase in playback.setActive(phase == .active) }
        .onDisappear { playback.close() }
    }
}
