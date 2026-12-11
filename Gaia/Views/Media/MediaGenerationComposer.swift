import GaiaSDK
import SwiftUI

@MainActor
final class MediaRenderStore: ObservableObject {
    struct Pending: Identifiable {
        let id: UUID
        let prompt: String
    }
    @Published private(set) var pending: [Pending] = []
    @Published private(set) var revision = 0
    @Published private(set) var lastSaved: MediaItem?
    @Published var notice: String?
    private var noticeOwner: UUID?
    private weak var service: MediaLibraryService?
    private var tasks: [UUID: Task<Void, Never>] = [:]

    init(service: MediaLibraryService) { self.service = service }

    func start(_ request: MediaGenerationRequest, notifications: NotificationService) -> UUID {
        let id = UUID()
        guard let service else { return id }
        let authority = service.authorizationGeneration
        pending.append(Pending(id: id, prompt: request.prompt))
        noticeOwner = nil
        notice = nil
        lastSaved = nil
        tasks[id] = Task {
            defer {
                if pending.contains(where: { $0.id == id }) { pending.removeAll { $0.id == id } }
                tasks[id] = nil
            }
            guard !Task.isCancelled, authority == service.authorizationGeneration else { return }
            var mediaId: String?
            var preview = request.prompt
            do {
                let saved = try await service.generate(.video, request: request)
                guard !Task.isCancelled, authority == service.authorizationGeneration else { return }
                mediaId = saved[0].id
                lastSaved = saved[0]
                revision += 1
                notice = "Video saved to your library."
            } catch {
                guard !Task.isCancelled, authority == service.authorizationGeneration else { return }
                lastSaved = nil
                preview = error.localizedDescription
                notice = preview
            }
            // The render is finished. A slow notification must not leave Stop waiting
            // enabled or replace a different render's status when it completes.
            pending.removeAll { $0.id == id }
            noticeOwner = id
            do { try await notifications.notifyVideoResult(mediaId: mediaId, preview: preview) }
            catch {
                guard !Task.isCancelled, authority == service.authorizationGeneration, noticeOwner == id else { return }
                notice = (notice ?? "") + " The notification could not be delivered."
            }
        }
        return id
    }

    func cancel(_ id: UUID) {
        guard pending.contains(where: { $0.id == id }) else { return }
        tasks[id]?.cancel()
        pending.removeAll { $0.id == id }
        noticeOwner = nil
        lastSaved = nil
        notice = "Stopped waiting. A submitted render may still finish at the provider."
    }

    func reset() {
        for task in tasks.values { task.cancel() }
        pending = []
        noticeOwner = nil
        lastSaved = nil
        notice = nil
    }
}

struct MediaGenerationComposer: View {
    struct Selection: Identifiable {
        let id = UUID()
        let item: MediaItem
        var role: String
    }

    let kind: GenerationKind
    let models: [GenerationModel]
    let services: ServiceBundle
    let onSaved: ([MediaItem]) -> Void
    @Environment(\.dismiss) private var dismiss
    @State private var modelId: String
    @State private var mode = ""
    @State private var prompt = ""
    @State private var sourceId = ""
    @State private var references: [Selection] = []
    @State private var library: [MediaItem] = []
    @State private var cursor: String?
    @State private var loading = false
    @State private var initialized = false
    @State private var libraryError: String?
    @State private var uploading = false
    @State private var busy = false
    @State private var error: String?
    @State private var size = ""
    @State private var customSize = ""
    @State private var quality = ""
    @State private var background = ""
    @State private var format = ""
    @State private var ratio = ""
    @State private var resolution = ""
    @State private var renderMode = ""
    @State private var duration: Int?
    @State private var audio = true

    init(kind: GenerationKind, models: [GenerationModel], services: ServiceBundle, onSaved: @escaping ([MediaItem]) -> Void) {
        self.kind = kind
        self.models = models
        self.services = services
        self.onSaved = onSaved
        let firstProvider = models.first?.provider
        let preferred = kind == .video ? models.first { $0.provider == firstProvider && $0.capabilities?.referenceImages == true } : nil
        _modelId = State(initialValue: preferred?.id ?? models.first?.id ?? "")
    }

    private var model: GenerationModel? { models.first { $0.id == modelId } }
    private var caps: GenerationCapabilities? { model?.capabilities }
    private var modes: [String] {
        if kind == .image { return caps?.sourceOperations ?? [] }
        var values: [String] = []
        if caps?.firstLastFrames == true || caps?.singleFrame == true { values.append("frames") }
        if caps?.videoEditing == true { values.append("edit") }
        if caps?.videoExtension == true { values.append("extend") }
        return values
    }
    private var frameMode: Bool { mode == "frames" }
    private var sourceOnly: Bool { mode == "extend" && caps?.extensionVideoOnly == true }
    private var smartEdit: Bool { mode == "edit" && caps?.editPreservesDuration == true }
    private var adaptive: Bool { smartEdit || sourceOnly || (frameMode && caps?.referenceLimits != nil && caps?.startFrameOnly != true) }
    private var fixedFrameRatio: Bool {
        frameMode && ((caps?.singleFrame == true && caps?.startFrameOnly != true) ||
                       ["minimax/", "vidu/", "ideogram/"].contains { modelId.hasPrefix($0) })
    }
    private var availableDurations: [Int] { caps?.durations(hasReferences: frameMode || !references.isEmpty) ?? [] }
    private var selectedDuration: Int? {
        if smartEdit { return -1 }
        if let duration, availableDurations.contains(duration) { return duration }
        if availableDurations.contains(-1) { return -1 }
        let preferred = caps?.durationSeconds?[frameMode || !references.isEmpty ? "imageToVideo" : "textToVideo"]?.preferred
        return preferred.flatMap { availableDurations.contains($0) ? $0 : nil } ?? availableDurations.first
    }
    private var referenceTypes: [MediaType] {
        if frameMode { return [.image] }
        if sourceOnly { return [.video] }
        guard caps?.referenceImages == true || mode == "edit" || mode == "extend" else { return [] }
        guard let limits = caps?.referenceLimits else { return [.image] }
        var types: [MediaType] = []
        if limits.maxImages > 0 { types.append(.image) }
        if limits.maxVideos > 0 { types.append(.video) }
        if limits.maxAudio > 0 { types.append(.audio) }
        return types
    }

    private func remaining(_ type: MediaType) -> Int {
        guard referenceTypes.contains(type) else { return 0 }
        let total = (caps?.maxReferences ?? 0) - references.count
        if frameMode { return max(0, min(total, (caps?.singleFrame == true ? 1 : 2) - references.count)) }
        guard let limits = caps?.referenceLimits else { return max(0, total) }
        let maxForType = type == .image ? limits.maxImages : type == .video ? limits.maxVideos : limits.maxAudio
        return max(0, min(total, maxForType - references.filter { $0.item.type == type }.count))
    }

    private var problem: String? {
        if model == nil { return "Choose an available model." }
        if kind == .image {
            if !mode.isEmpty && sourceId.isEmpty { return "Choose a saved source image." }
            if mode.isEmpty, size == "custom", let limits = caps?.customSize {
                if let message = limits.validationMessage(for: customSize) { return message }
            }
        } else {
            if frameMode {
                if references.isEmpty { return "Choose a frame." }
                if Set(references.map(\.role)).count != references.count { return "Choose one image per frame role." }
                if caps?.referenceLimits?.standaloneLastFrame != true && !references.contains(where: { $0.role == "firstFrame" }) {
                    return "Choose a start frame."
                }
            }
            if ["edit", "extend"].contains(mode) && !references.contains(where: { $0.item.type == .video }) { return "Choose a saved video." }
            if references.isEmpty, caps?.textToVideo == false { return "This model requires a saved reference." }
        }
        if kind == .video || mode.isEmpty {
            if prompt.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty { return "Enter a prompt." }
            if kind == .video {
                let limits = caps?.referenceLimits
                let maxLength = limits != nil && limits?.clipLimitPerReference != true
                    ? (limits?.standaloneLastFrame == true ? 25000 : 20000) : (modelId.hasPrefix("minimax/") ? 7000 : 32000)
                if prompt.utf16.count > maxLength { return "Use a prompt of \(maxLength) characters or fewer." }
            }
        }
        return nil
    }

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    if kind == .video, let provider = model?.provider {
                        Picker("Provider", selection: Binding(get: { provider }, set: { next in
                            let options = models.filter { $0.provider == next }
                            modelId = (options.first { $0.capabilities?.referenceImages == true } ?? options.first)?.id ?? ""
                        })) {
                            ForEach(Array(Set(models.map(\.provider))).sorted(), id: \.self) { Text($0).tag($0) }
                        }
                    }
                    Picker("Model", selection: $modelId) {
                        ForEach(models.filter { kind != .video || $0.provider == model?.provider }) { option in
                            Text(kind == .image ? "\(option.displayName) · \(option.provider)" : option.displayName).tag(option.id)
                        }
                    }
                    if !modes.isEmpty {
                        Picker("Operation", selection: $mode) {
                            Text("Generate").tag("")
                            ForEach(modes, id: \.self) { Text(operationTitle($0)).tag($0) }
                        }
                    }
                    if mode != "upscale" && !(mode == "cutout" && modelId.hasPrefix("ideogram/")) {
                        TextField(mode == "cutout" ? "Subject to keep (optional)" : mode == "layers" ? "Layer instructions (optional)" : "Prompt",
                                  text: $prompt, axis: .vertical).lineLimit(3...8)
                    }
                }
                if kind == .image { imageControls } else { videoControls }
                if let error { Text(error).foregroundStyle(.red) }
                if let problem { Text(problem).foregroundStyle(.secondary) }
            }
            .gaiaReadableListContent()
            .scrollDismissesKeyboard(.interactively)
            .disabled(busy)
            .overlay {
                if busy {
                    ProgressView("Generating image…")
                        .padding(24)
                        .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 20))
                }
            }
            .navigationBarTitleDisplayMode(.inline)
            .navigationTitle(kind == .image ? "Create image" : "Create video")
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Close") { dismiss() }.disabled(busy) }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Generate") { Task { await generate() } }.disabled(busy || problem != nil)
                }
            }
            .task {
                guard !initialized else { return }
                initialized = true
                resetOptions()
                await loadLibrary()
            }
            .onChange(of: modelId) { _, _ in mode = ""; resetOptions() }
            .onChange(of: mode) { _, _ in resetOptions() }
            .onChange(of: background) { _, value in if value == "transparent" && format == "jpeg" { format = "png" } }
            .sheet(isPresented: $uploading) {
                LibraryImageUpload(service: services.mediaLibraryService, maximumCount: kind == .image ? 1 : remaining(.image)) { item in
                    library.removeAll { $0.id == item.id }; library.insert(item, at: 0)
                    onSaved([item])
                    if kind == .image { sourceId = item.id } else { add(item) }
                }
            }
        }.interactiveDismissDisabled(busy)
    }

    private func operationTitle(_ key: String) -> String {
        switch key {
        case "frames": return caps?.singleFrame == true ? "Start frame" : "Start and end frames"
        case "layers": return "Separate raster layers"
        case "cutout": return modelId.hasPrefix("ideogram/") ? "Remove background" : "Isolate a subject"
        case "upscale": return "Upscale image"
        case "extend": return "Extend video"
        case "edit": return "Edit video"
        default: return key.capitalized
        }
    }

    private func resetOptions() {
        references = []; sourceId = ""; size = ""; customSize = ""; quality = ""; background = ""; format = ""
        resolution = caps?.resolutions?.contains("480p") == true ? "480p" : ""
        ratio = caps?.aspectRatios?.contains("adaptive") == true ? "adaptive" : ""
        renderMode = caps?.renderModes?.contains("quality") == true ? "quality" : ""
        duration = nil; audio = true; error = nil
    }

    @ViewBuilder private var imageControls: some View {
        if !mode.isEmpty {
            Section("Source image") {
                Picker("Saved image", selection: $sourceId) {
                    Text("Choose an image").tag("")
                    ForEach(library.filter { $0.type == .image }) { Text($0.libraryTitle).tag($0.id) }
                }
                if let source = library.first(where: { $0.id == sourceId }) {
                    SavedImageView(reference: SavedImageReference(mediaId: source.id), service: services.mediaLibraryService,
                                   showActions: false, maximumHeight: 160)
                        .accessibilityLabel(source.libraryTitle)
                }
                Button("Upload image", systemImage: "square.and.arrow.up") { uploading = true }
                moreButton
            }
        }
        Section {
            if mode == "upscale" {
                let sizes = caps?.upscaleSizes ?? ["2048x2048", "4096x4096", "8192x8192"]
                option("Target size", sizes, $size)
            } else if mode.isEmpty {
                if caps?.customSize != nil {
                    Picker("Size", selection: $size) {
                        Text("Model default").tag("")
                        ForEach(caps?.sizes ?? [], id: \.self) { Text($0).tag($0) }
                        Text("Custom dimensions").tag("custom")
                    }
                    if size == "custom" {
                        TextField("Width × height in pixels", text: $customSize, prompt: Text("1024 × 1024"))
                            .autocorrectionDisabled().textInputAutocapitalization(.never)
                    }
                } else {
                    option("Size", caps?.sizes, $size)
                }
                option("Quality", caps?.qualities, $quality)
                option("Background", caps?.backgrounds, $background)
                option("File format", caps?.outputFormats?.filter { background != "transparent" || $0 != "jpeg" }, $format)
            }
        }
    }

    @ViewBuilder private var videoControls: some View {
        if !referenceTypes.isEmpty {
            Section("References") {
                ForEach($references) { $entry in
                    HStack {
                        if entry.item.type == .image {
                            SavedImageView(reference: SavedImageReference(mediaId: entry.item.id), service: services.mediaLibraryService,
                                           showActions: false, maximumHeight: 50, squarePreview: true).frame(width: 50, height: 50)
                        }
                        Text(entry.item.libraryTitle).lineLimit(2)
                        Spacer()
                        if frameMode && caps?.singleFrame != true {
                            Picker("Frame", selection: $entry.role) {
                                Text("Start").tag("firstFrame"); Text("End").tag("lastFrame")
                            }.labelsHidden()
                        }
                        Button("Remove", systemImage: "minus.circle") { references.removeAll { $0.id == entry.id } }
                            .labelStyle(.iconOnly).buttonStyle(.borderless)
                            .accessibilityLabel("Remove " + entry.item.libraryTitle)
                    }
                }.onMove { references.move(fromOffsets: $0, toOffset: $1) }
                if references.count > 1 { EditButton() }
                let candidates = library.filter { referenceTypes.contains($0.type) }
                if !candidates.isEmpty {
                    Menu("Add from library", systemImage: "photo.stack") {
                        ForEach(candidates) { item in
                            Button(item.libraryTitle, systemImage: item.type.systemImage) { add(item) }
                                .disabled(remaining(item.type) == 0 || (!frameMode && references.contains { $0.item.id == item.id }))
                        }
                    }
                    .disabled(!referenceTypes.contains { remaining($0) > 0 })
                } else if !loading && cursor == nil && libraryError == nil {
                    Text("No compatible media in your library.").foregroundStyle(.secondary)
                }
                if remaining(.image) > 0 { Button("Upload reference images") { uploading = true } }
                moreButton
                if let limits = caps?.referenceLimits, let seconds = limits.maxClipSeconds {
                    Text(limits.clipLimitPerReference == true ? "Uses up to \(seconds.formatted()) seconds per clip."
                         : "Video and audio each allow \(seconds.formatted()) seconds combined.").font(.caption)
                }
            }
        }
        Section {
            if !adaptive && !fixedFrameRatio { option("Aspect ratio", caps?.aspectRatios, $ratio) }
            option("Resolution", caps?.resolutions, $resolution)
            option("Render mode", caps?.renderModes, $renderMode)
            if caps?.durationControl == true && !smartEdit, let selectedDuration {
                Picker("Duration", selection: Binding(get: { selectedDuration }, set: { duration = $0 })) {
                    ForEach(availableDurations, id: \.self) { Text($0 == -1 ? "Automatic" : "\($0) s").tag($0) }
                }
            }
            if caps?.outputAudio == true { Toggle("Generate soundtrack", isOn: $audio) }
            if sourceOnly { Text("A one-direction extension returns the new segment.").font(.caption) }
        }
    }

    @ViewBuilder private var moreButton: some View {
        if loading {
            ProgressView("Loading media…")
        } else if let libraryError {
            Text(libraryError).foregroundStyle(.secondary)
            Button("Retry loading media") { Task { await loadLibrary() } }
        } else if cursor != nil {
            Button("Load more media") { Task { await loadLibrary() } }
        }
    }

    @ViewBuilder private func option(_ label: String, _ values: [String]?, _ selection: Binding<String>) -> some View {
        if let values, !values.isEmpty {
            Picker(label, selection: selection) {
                Text("Model default").tag("")
                ForEach(values, id: \.self) { Text($0).tag($0) }
            }
        }
    }

    private func add(_ item: MediaItem) {
        guard remaining(item.type) > 0, frameMode || !references.contains(where: { $0.item.id == item.id }) else { return }
        let role = frameMode ? (references.contains { $0.role == "firstFrame" } ? "lastFrame" : "firstFrame") : "reference"
        references.append(Selection(item: item, role: role))
    }

    private func loadLibrary() async {
        guard !loading else { return }
        loading = true
        defer { loading = false }
        do {
            libraryError = nil
            let page = try await services.mediaLibraryService.listMedia(cursor: cursor, type: kind == .image ? .image : nil)
            let existing = Set(library.map(\.id))
            library += page.items.filter { !existing.contains($0.id) }
            cursor = page.nextCursor
        } catch {
            if Task.isCancelled { initialized = false }
            else { libraryError = error.localizedDescription }
        }
    }

    private func generate() async {
        guard !busy, problem == nil else { return }
        busy = true
        defer { busy = false }
        var request = MediaGenerationRequest(model: modelId, prompt: prompt.trimmingCharacters(in: .whitespacesAndNewlines))
        if kind == .video {
            request.operation = ["edit", "extend"].contains(mode) ? mode : nil
            request.references = references.isEmpty ? nil : references.map { .init(mediaId: $0.item.id, role: $0.role) }
            request.aspectRatio = fixedFrameRatio ? nil : adaptive ? "adaptive" : ratio.nonempty
            request.resolution = resolution.nonempty
            request.renderMode = renderMode.nonempty
            request.audio = caps?.outputAudio == true ? audio : nil
            request.duration = caps?.durationControl == true ? selectedDuration : nil
            _ = services.mediaLibraryService.renders.start(request, notifications: services.notificationService)
            dismiss()
        } else {
            request.operation = mode.nonempty
            request.sourceMediaId = sourceId.nonempty
            if mode == "upscale" {
                request.prompt = "Upscale image"
                request.size = size.nonempty ?? caps?.upscaleSizes?.first ?? "2048x2048"
            } else if mode.isEmpty {
                request.size = size == "custom" ? NativeImageModelCapabilities.CustomSize.normalized(customSize) : size.nonempty
                request.quality = quality.nonempty
                request.background = background.nonempty; request.outputFormat = format.nonempty
            }
            do { onSaved(try await services.mediaLibraryService.generate(.image, request: request)); dismiss() }
            catch { self.error = error.localizedDescription }
        }
    }
}

private extension String {
    var nonempty: String? { isEmpty ? nil : self }
}

extension NativeImageModelCapabilities.CustomSize {
    static func normalized(_ value: String) -> String {
        value.lowercased().replacingOccurrences(of: "×", with: "x")
            .components(separatedBy: .whitespacesAndNewlines).joined()
    }

    func validationMessage(for dimensions: String) -> String? {
        let parts = Self.normalized(dimensions).split(separator: "x", omittingEmptySubsequences: false)
        guard parts.count == 2, let width = Int(parts[0]), let height = Int(parts[1]),
              width > 0, height > 0 else { return "Enter a width and height in pixels, such as 1024 × 1024." }
        if let multiple, multiple > 1, !width.isMultiple(of: multiple) || !height.isMultiple(of: multiple) {
            return "Use multiples of \(multiple) pixels for both dimensions."
        }
        if let maxEdge, max(width, height) > maxEdge { return "Each side can be up to \(maxEdge.formatted()) pixels." }
        let (pixels, overflow) = width.multipliedReportingOverflow(by: height)
        if overflow { return "These dimensions are too large." }
        if let minPixels, pixels < minPixels { return "Use at least \(minPixels.formatted()) pixels in total." }
        if let maxPixels, pixels > maxPixels { return "Use at most \(maxPixels.formatted()) pixels in total." }
        if let maxAspectRatio, Double(max(width, height)) / Double(min(width, height)) > maxAspectRatio {
            return "The longer side can be up to \(maxAspectRatio.formatted()) times the shorter side."
        }
        return nil
    }
}
