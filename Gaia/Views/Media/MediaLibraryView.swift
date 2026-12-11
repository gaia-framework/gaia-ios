import GaiaSDK
import SwiftUI
import UIKit
import AVKit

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
    @Environment(\.horizontalSizeClass) private var horizontalSizeClass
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
    @State private var composer: LibraryAction?
    @State private var catalogError: String?
    private enum LibraryAction: String, Identifiable {
        case upload, image, video
        var id: String { rawValue }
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

    private var availableTypes: [MediaType] {
        MediaType.allCases
    }

    private var libraryQuery: MediaLibraryViewModel.Query {
        .init(type: selectedType, search: searchText.trimmingCharacters(in: .whitespacesAndNewlines), sort: sortOrder.rawValue)
    }

    private var filteredItems: [MediaItem] {
        let normalizedQuery = searchText.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()

        return viewModel.items
            .filter { item in
                guard selectedType == nil || item.type == selectedType else {
                    return false
                }

                guard !normalizedQuery.isEmpty else {
                    return true
                }

                return [
                    item.prompt,
                    item.fileName,
                    item.generationModel,
                    item.format,
                    item.origin.rawValue,
                    item.type.rawValue,
                ]
                .compactMap { $0?.lowercased() }
                .contains(where: { $0.contains(normalizedQuery) })
            }
            .sorted { left, right in
                let leftDate = left.timestampDate ?? .distantPast
                let rightDate = right.timestampDate ?? .distantPast
                switch sortOrder {
                case .newest:
                    return leftDate > rightDate
                case .oldest:
                    return leftDate < rightDate
                }
            }
    }

    private var imageItems: [MediaItem] {
        filteredItems.filter { $0.type == .image }
    }

    private var nonImageItems: [MediaItem] {
        filteredItems.filter { $0.type != .image }
    }

    private var galleryColumns: [GridItem] {
        // Use the current window's size class, including iPad multitasking widths.
        [GridItem(.adaptive(minimum: horizontalSizeClass == .compact ? compactTileWidth : regularTileWidth), spacing: 12, alignment: .top)]
    }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 18) {
                summaryHeader
                creationActions
                toolbarSection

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
                } else if filteredItems.isEmpty {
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
                        Label(viewModel.isLoading ? "Loadingâ€¦" : "Load More Media", systemImage: "arrow.down.circle")
                            .frame(maxWidth: .infinity, minHeight: 44)
                    }.disabled(viewModel.isLoading)
                }
            }
            .padding(.horizontal, 16)
            .padding(.vertical, 18)
            .gaiaReadableContent(maxWidth: 1200)
        }
        .background(Color(uiColor: .systemGroupedBackground).ignoresSafeArea())
        .navigationTitle("Media Library")
        .navigationBarTitleDisplayMode(.inline)
        .searchable(text: $searchText, placement: .gaiaLibrary(horizontalSizeClass: horizontalSizeClass), prompt: "Prompt, model, format, origin")
        .task {
            guard !hasLoaded else { return }
            hasLoaded = true
            if let initialMediaId {
                do { selectedItem = try await services.mediaLibraryService.getMedia(id: initialMediaId) }
                catch { viewModel.errorMessage = "The requested media item could not be loaded." }
            }
        }
        .task(id: libraryQuery) {
            if !libraryQuery.search.isEmpty {
                do { try await Task.sleep(for: .milliseconds(250)) } catch { return }
            }
            await viewModel.fetchMedia(libraryQuery)
        }
        .refreshable {
            await viewModel.fetchMedia()
            await fetchModels()
        }
        .task { await fetchModels() }
        .onChange(of: renders.revision) { _, _ in Task { await viewModel.fetchMedia() } }
        .sheet(item: $composer) { action in
            if action == .upload {
                LibraryImageUpload(service: services.mediaLibraryService) { viewModel.receive([$0]) }
            } else {
                MediaGenerationComposer(kind: action == .image ? .image : .video, models: action == .image ? imageModels : videoModels,
                                       services: services, onSaved: viewModel.receive)
            }
        }
        .sheet(item: $selectedItem, onDismiss: {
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
                supportsLayerEditor: item.type == .image && imageModels.contains { $0.id == item.generationModel && $0.capabilities?.supportsLayerEditor == true },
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

    @ViewBuilder
    private var creationActions: some View {
        VStack(alignment: .leading) {
            ViewThatFits(in: .horizontal) {
                HStack { creationButtons }
                VStack(alignment: .leading) { creationButtons }
            }.buttonStyle(.bordered)
            if let catalogError {
                Button(catalogError + " Retry") { Task { await fetchModels() } }.font(.caption)
            }
            ForEach(renders.pending) { render in
                HStack {
                    ProgressView()
                    Text(render.prompt).lineLimit(1)
                    Spacer()
                    Button("Stop waiting") { renders.cancel(render.id) }
                }.font(.subheadline)
            }
            if let notice = renders.notice { Text(notice).font(.subheadline).accessibilityAddTraits(.updatesFrequently) }
            if let saved = renders.lastSaved {
                Button("View generated video", systemImage: "play.rectangle") { selectedItem = saved }
            }
        }
    }

    @ViewBuilder private var creationButtons: some View {
        Button("Upload images", systemImage: "square.and.arrow.up") { composer = .upload }
        if !imageModels.isEmpty { Button("Create image", systemImage: "photo") { composer = .image } }
        if !videoModels.isEmpty { Button("Create video", systemImage: "video") { composer = .video } }
    }

    private func fetchModels() async {
        async let images = services.mediaLibraryService.generationModels(.image)
        async let videos = services.mediaLibraryService.generationModels(.video)
        catalogError = nil
        do { imageModels = try await images } catch { catalogError = "Image models unavailable." }
        do { videoModels = try await videos } catch { catalogError = "Video models unavailable." }
    }

    @ViewBuilder
    private var libraryContent: some View {
        VStack(alignment: .leading, spacing: 18) {
            if imageItems.isEmpty == false {
                mediaSectionHeader(
                    title: selectedType == .image ? "Images" : "Gallery",
                    subtitle: "Tap an item to inspect details and actions."
                )

                LazyVGrid(columns: galleryColumns, spacing: 12) {
                    ForEach(imageItems) { item in
                        MediaGridTile(item: item, imageService: services.mediaLibraryService) {
                            selectedItem = item
                        }
                    }
                }
            }

            if nonImageItems.isEmpty == false {
                mediaSectionHeader(
                    title: imageItems.isEmpty ? "Media" : "Other media",
                    subtitle: "Audio, video, and documents stay compact for faster scanning."
                )

                LazyVStack(spacing: 12) {
                    ForEach(nonImageItems) { item in
                        MediaListRow(item: item) {
                            selectedItem = item
                        }
                    }
                }
            }
        }
    }

    private var summaryHeader: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("Your media archive")
                .font(.title2.weight(.bold))
                .foregroundStyle(.primary)

            Text(viewModel.items.isEmpty
                 ? "Generated images and uploaded assets will appear here."
                 : "Showing \(filteredItems.count) of \(viewModel.items.count) item\(viewModel.items.count == 1 ? "" : "s").")
                .font(.subheadline)
                .foregroundStyle(Color.gaiaMutedText)

            HStack(spacing: 12) {
                metricCard(title: "Items", value: "\(viewModel.items.count)", systemImage: "square.stack.3d.up")
                metricCard(title: "Images", value: "\(viewModel.items.filter { $0.type == .image }.count)", systemImage: "photo")
            }
        }
        .mediaPanelStyle(cornerRadius: 28)
    }

    private var toolbarSection: some View {
        VStack(alignment: .leading, spacing: 12) {
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 8) {
                    filterChip(title: "All", isSelected: selectedType == nil) {
                        selectedType = nil
                    }

                    ForEach(availableTypes) { type in
                        filterChip(title: type.title, isSelected: selectedType == type) {
                            selectedType = type
                        }
                    }
                }
            }

            Menu {
                Picker("Sort", selection: $sortOrder) {
                    ForEach(SortOrder.allCases) { order in
                        Text(order.title).tag(order)
                    }
                }
            } label: {
                Label(sortOrder.title, systemImage: "arrow.up.arrow.down")
                    .font(.subheadline.weight(.semibold))
                    .foregroundStyle(.primary)
                    .padding(.horizontal, 14)
                    .padding(.vertical, 10)
                    .background(
                        RoundedRectangle(cornerRadius: 14, style: .continuous)
                            .fill(Color(uiColor: .secondarySystemGroupedBackground))
                    )
                    .overlay {
                        RoundedRectangle(cornerRadius: 14, style: .continuous)
                            .stroke(Color.gaiaSurfaceBorder.opacity(0.6), lineWidth: 1)
                    }
            }
            .buttonStyle(.plain)
        }
        .mediaPanelStyle(cornerRadius: 24)
    }

    private func metricCard(title: String, value: String, systemImage: String) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            Image(systemName: systemImage)
                .font(.footnote.weight(.bold))
                .foregroundStyle(.secondary)
            Text(value)
                .font(.headline.weight(.semibold))
            Text(title)
                .font(.caption)
                .foregroundStyle(Color.gaiaMutedText)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(14)
        .background(
            RoundedRectangle(cornerRadius: 18, style: .continuous)
                .fill(Color(uiColor: .secondarySystemGroupedBackground))
        )
        .overlay {
            RoundedRectangle(cornerRadius: 18, style: .continuous)
                .stroke(Color.gaiaSurfaceBorder.opacity(0.6), lineWidth: 1)
        }
    }

    private func mediaSectionHeader(title: String, subtitle: String) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(title)
                .font(.headline.weight(.semibold))
                .foregroundStyle(.primary)
            Text(subtitle)
                .font(.caption)
                .foregroundStyle(Color.gaiaMutedText)
        }
    }

    private func filterChip(title: String, isSelected: Bool, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Text(title)
                .font(.subheadline.weight(.semibold))
                .foregroundStyle(isSelected ? .primary : .secondary)
                .padding(.horizontal, 14)
                .padding(.vertical, 10)
                .background(
                    Capsule(style: .continuous)
                        .fill(isSelected ? Color(uiColor: .tertiarySystemGroupedBackground) : Color(uiColor: .secondarySystemGroupedBackground))
                )
                .overlay {
                    Capsule(style: .continuous)
                        .stroke(Color.gaiaSurfaceBorder.opacity(isSelected ? 0.85 : 0.6), lineWidth: 1)
                }
        }
        .buttonStyle(.plain)
    }

    private func imageViewerContext(for item: MediaItem) -> MediaImageViewerContext? {
        guard item.type == .image else {
            return nil
        }

        let ids = filteredItems.filter { $0.type == .image }.map(\.id)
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
    var imageService: MediaLibraryService? = nil
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            VStack(alignment: .leading, spacing: 12) {
                if item.type == .image, let imageService {
                    SavedImageView(reference: SavedImageReference(mediaId: item.id, mimeType: item.mimeType), service: imageService,
                                   showActions: false, maximumHeight: 210, squarePreview: true)
                        .allowsHitTesting(false)
                        .accessibilityHidden(true)
                } else { tilePreview }

                VStack(alignment: .leading, spacing: 8) {
                    if let name = item.fileName { Text(name).font(.caption.weight(.semibold)).lineLimit(2) }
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
        .accessibilityIdentifier("media.item.\(item.id)")
    }

    @ViewBuilder
    private var tilePreview: some View {
        ZStack {
            RoundedRectangle(cornerRadius: 18, style: .continuous)
                .fill(Color(uiColor: .tertiarySystemGroupedBackground))

            GeometryReader { geometry in
                AsyncImage(url: item.temporaryURLValue) { phase in
                    switch phase {
                    case .empty:
                        ProgressView()
                            .tint(.secondary)
                    case .success(let image):
                        image
                            .resizable()
                            .scaledToFill()
                            .frame(width: geometry.size.width, height: geometry.size.height)
                            .clipped()
                    case .failure:
                        Image(systemName: "photo.badge.exclamationmark")
                            .font(.system(size: 28, weight: .semibold))
                            .foregroundStyle(.secondary)
                    @unknown default:
                        Image(systemName: item.type.systemImage)
                            .font(.system(size: 28, weight: .semibold))
                            .foregroundStyle(.secondary)
                    }
                }.frame(width: geometry.size.width, height: geometry.size.height)
            }
        }
        .frame(maxWidth: .infinity)
        .aspectRatio(1, contentMode: .fit)
        .clipShape(RoundedRectangle(cornerRadius: 18, style: .continuous))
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
}

private struct MediaListRow: View {
    let item: MediaItem
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            HStack(spacing: 14) {
                RoundedRectangle(cornerRadius: 16, style: .continuous)
                    .fill(Color(uiColor: .tertiarySystemGroupedBackground))
                    .frame(width: 54, height: 54)
                    .overlay {
                        Image(systemName: item.type.systemImage)
                            .font(.headline.weight(.semibold))
                            .foregroundStyle(.secondary)
                    }

                VStack(alignment: .leading, spacing: 6) {
                    HStack(spacing: 8) {
                        Text(item.type.title)
                            .font(.subheadline.weight(.semibold))
                            .foregroundStyle(.primary)
                        Text(item.uppercaseFormat)
                            .font(.caption.weight(.semibold))
                            .foregroundStyle(Color.gaiaMutedText)
                    }

                    Text(item.fileName ?? item.prompt ?? item.generationModel ?? item.origin.title)
                        .font(.caption)
                        .foregroundStyle(Color.gaiaMutedText)
                        .lineLimit(2)

                    if metadataText.isEmpty == false {
                        Text(metadataText)
                            .font(.caption2)
                            .foregroundStyle(Color.gaiaMutedText)
                            .lineLimit(1)
                    }
                }

                Spacer(minLength: 0)

                Image(systemName: "chevron.right")
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(.tertiary)
            }
            .padding(14)
            .background(
                RoundedRectangle(cornerRadius: 22, style: .continuous)
                    .fill(Color(uiColor: .secondarySystemGroupedBackground))
            )
            .overlay {
                RoundedRectangle(cornerRadius: 22, style: .continuous)
                    .stroke(Color(uiColor: .separator).opacity(0.22), lineWidth: 1)
            }
        }
        .buttonStyle(.plain)
    }

    private var metadataText: String {
        var entries: [String] = []
        if let fileSize = formatFileSize(item.fileSize) {
            entries.append(fileSize)
        }
        if let duration = item.duration, duration > 0 {
            entries.append(formatDuration(duration))
        }
        return entries.joined(separator: "  â€¢  ")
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
    var supportsLayerEditor = false
    var onUseForEdit: (() -> Void)? = nil

    @State private var imageViewerContext: MediaImageViewerContext?
    @State private var sharePreviewItem: MediaSharePreviewItem?
    @State private var feedbackMessage: String?
    @State private var isShowingDeleteConfirmation = false
    @State private var isShowingPlayback = false
    @State private var editingLayers = false

    var body: some View {
        NavigationStack {
            GeometryReader { geometry in
                let previewHeightCap = min(max(geometry.size.height * 0.3, 210), 290)

                ViewThatFits(in: .vertical) {
                    detailContent(previewHeightCap: previewHeightCap)
                        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)

                    ScrollView {
                        detailContent(previewHeightCap: previewHeightCap)
                    }
                }
            }
            .background(Color(uiColor: .systemGroupedBackground).ignoresSafeArea())
            .navigationTitle(item.type == .image ? "Media Details" : item.type.title)
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarTrailing) {
                    Menu {
                        if item.type == .image, let onUseForEdit { Button("Use for edit", action: onUseForEdit) }
                        Button("Remove from library") {
                            Task { do { try await onRemove() } catch { feedbackMessage = error.localizedDescription } }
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
            MediaPlaybackSheet {
                try await MediaLibraryViewModel.prepareVideoPlayback(id: item.id, service: imageService)
            }
        }
        .fullScreenCover(isPresented: $editingLayers) { NativeLayerEditor(item: item, service: imageService) }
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
            Button("Cancel", role: .cancel) {}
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
        VStack(alignment: .leading) {
        if supportsLayerEditor { Button("Edit layers", systemImage: "square.3.layers.3d") { editingLayers = true }.buttonStyle(.bordered) }
        MediaCard(
            item: item,
            isDownloading: isDownloading,
            previewHeightCap: previewHeightCap,
            onOpen: openMedia,
            onCopyPrompt: copyPrompt,
            onDownload: { Task { await handleDownload() } },
            onDelete: { isShowingDeleteConfirmation = true },
            imageService: imageService
        )
        }.padding(16)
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
                if model.isLoading { ProgressView("Loading videoâ€¦").tint(.white).foregroundStyle(.white) }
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
                                   showActions: false, maximumHeight: previewHeight).allowsHitTesting(false)
                }.buttonStyle(.plain).accessibilityLabel("View image")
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

                if item.type != .image || imageService == nil { Button(action: onOpen) {
                    Image(systemName: item.type == .image ? "arrow.up.right" : item.type == .video ? "play.fill" : "square.and.arrow.down")
                        .font(.footnote.weight(.bold))
                        .foregroundStyle(.secondary)
                        .frame(width: 32, height: 32)
                        .background(
                            Circle()
                                .fill(Color(uiColor: .secondarySystemGroupedBackground))
                        )
                }
                .buttonStyle(.plain)
                .accessibilityLabel(item.type == .image ? "View image" : item.type == .video ? "Play recording" : "Download media")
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
                        .lineLimit(isPromptExpanded ? nil : 3)

                    if shouldShowPromptToggle {
                        Button(isPromptExpanded ? "Show less" : "Show more") {
                            isPromptExpanded.toggle()
                        }
                        .font(.caption.weight(.semibold))
                        .buttonStyle(.plain)
                    }
                }
            }

            actionSection
        }
        .mediaPanelStyle(cornerRadius: 24)
    }

    @ViewBuilder
    private var actionSection: some View {
        let actionItems = mediaActionItems

        if actionItems.count == 3,
           let first = actionItems.first,
           let second = actionItems.dropFirst().first,
           let third = actionItems.last {
            VStack(spacing: 8) {
                HStack(spacing: 10) {
                    actionButton(
                        title: first.title,
                        systemImage: first.systemImage,
                        role: first.role,
                        isLoading: first.isLoading,
                        action: first.action
                    )

                    actionButton(
                        title: second.title,
                        systemImage: second.systemImage,
                        role: second.role,
                        isLoading: second.isLoading,
                        action: second.action
                    )
                }

                actionButton(
                    title: third.title,
                    systemImage: third.systemImage,
                    role: third.role,
                    isLoading: third.isLoading,
                    action: third.action
                )
            }
        } else {
            HStack(spacing: 10) {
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
    }

    private var mediaActionItems: [MediaActionItem] {
        var items: [MediaActionItem] = []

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
                .buttonStyle(.plain).accessibilityLabel("Play recording").disabled(isDownloading)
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
        if let duration = item.duration, duration > 0 {
            entries.append(formatDuration(duration))
        }
        return entries.joined(separator: "  â€¢  ")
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
        if #available(iOS 26.0, *) {
            if role == .destructive {
                Button(role: role, action: action) {
                    actionButtonLabel(title: title, systemImage: systemImage, isLoading: isLoading)
                }
                    .buttonStyle(GlassProminentButtonStyle())
                    .controlSize(.large)
            } else {
                Button(role: role, action: action) {
                    actionButtonLabel(title: title, systemImage: systemImage, isLoading: isLoading)
                }
                    .buttonStyle(GlassButtonStyle())
                    .controlSize(.large)
            }
        } else if role == .destructive {
            Button(role: role, action: action) {
                actionButtonLabel(title: title, systemImage: systemImage, isLoading: isLoading)
            }
                .buttonStyle(.borderedProminent)
                .controlSize(.large)
        } else {
            Button(role: role, action: action) {
                actionButtonLabel(title: title, systemImage: systemImage, isLoading: isLoading)
            }
                .buttonStyle(.bordered)
                .controlSize(.large)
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
                .lineLimit(1)
                .minimumScaleFactor(0.8)
        }
        .frame(maxWidth: .infinity)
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
    let id = UUID()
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
                    LibraryZoomImage(id: id, service: service).tag(index)
                }
            }
            .tabViewStyle(.page(indexDisplayMode: .always))
            .background(.black)
            .navigationTitle("Image \(selection + 1) of \(ids.count)")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Close") { dismiss() } }
            }
        }
    }
}

private struct LibraryZoomImage: View {
    let id: String
    let service: MediaLibraryService
    @State private var image: UIImage?
    @State private var failed = false
    @State private var attempt = 0

    var body: some View {
        ZStack {
            Color.black
            if let image { NativeZoomImage(image: image) }
            else if failed { Button("Retry image") { attempt += 1 } }
            else { ProgressView().tint(.white) }
        }.task(id: attempt) {
            do {
                failed = false
                let source = try await service.originalImage(id: id)
                let preview = try await Task.detached { try source.preview(maximumDimension: 4096) }.value
                try Task.checkCancellation()
                image = UIImage(cgImage: preview)
            } catch { if !Task.isCancelled { failed = true } }
        }
    }
}

struct LibraryShareSheet: UIViewControllerRepresentable {
    let items: [Any]

    func makeUIViewController(context: Context) -> UIActivityViewController {
        UIActivityViewController(activityItems: items, applicationActivities: nil)
    }

    func updateUIViewController(_ uiViewController: UIActivityViewController, context: Context) {}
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
                if playback.isLoading { ProgressView("Loading recordingâ€¦").tint(.white).foregroundStyle(.white) }
                if let error = playback.errorMessage {
                    VStack(spacing: 16) {
                        Text(error)
                        Button("Try Again") { attempt += 1 }.buttonStyle(.borderedProminent)
                    }.foregroundStyle(.white).padding().background(.black.opacity(0.8))
                }
            } else if let localURL, let image = UIImage(contentsOfFile: localURL.path) {
                Image(uiImage: image).resizable().scaledToFit().accessibilityLabel("Camera snapshot")
            } else { ProgressView("Loading mediaâ€¦").tint(.white).foregroundStyle(.white) }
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
