import GaiaSDK
import SwiftUI

@MainActor
final class MediaRenderStore: ObservableObject {
    private enum Render {
        case video(MediaGenerationRequest)
        case music(MusicGenerationRequest)

        var prompt: String {
            switch self {
            case .video(let request): request.prompt
            case .music(let request): request.prompt
            }
        }

        var isMusic: Bool {
            if case .music = self { return true }
            return false
        }
    }

    struct Pending: Identifiable {
        let id: UUID
        let prompt: String
        let isMusic: Bool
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
        enqueue(.video(request), notifications: notifications)
    }

    func startMusic(_ request: MusicGenerationRequest) -> UUID {
        enqueue(.music(request), notifications: nil)
    }

    private func enqueue(_ request: Render, notifications: NotificationService?) -> UUID {
        let id = UUID()
        guard let service else { return id }
        let authority = service.authorizationGeneration
        pending.append(Pending(id: id, prompt: request.prompt, isMusic: request.isMusic))
        noticeOwner = nil
        notice = nil
        lastSaved = nil
        tasks[id] = Task {
            defer {
                if pending.contains(where: { $0.id == id }) { pending.removeAll { $0.id == id } }
                tasks[id] = nil
            }
            guard !Task.isCancelled, authority == service.authorizationGeneration else { return }
            let outcome = await Self.render(request, using: service)
            guard !Task.isCancelled, authority == service.authorizationGeneration else { return }
            lastSaved = outcome.item
            if outcome.item != nil { revision += 1 }
            notice = outcome.notice
            pending.removeAll { $0.id == id }
            noticeOwner = id
            guard let notifications, let preview = outcome.notificationPreview else { return }
            do { try await notifications.notifyVideoResult(mediaId: outcome.item?.id, preview: preview) }
            catch {
                guard !Task.isCancelled, authority == service.authorizationGeneration, noticeOwner == id else { return }
                notice = outcome.notice + " The notification could not be delivered."
            }
        }
        return id
    }

    private struct Outcome {
        let item: MediaItem?
        let notice: String
        let notificationPreview: String?
    }

    private static func render(_ request: Render, using service: MediaLibraryService) async -> Outcome {
        let guidance = "Check your library and notifications before generating again."
        let subject = request.isMusic ? "music" : "video"
        do {
            switch request {
            case .video(let video):
                let result = try await service.generateLibraryVideo(video)
                return Outcome(item: result.media.first, notice: "Video saved to your library.",
                               notificationPreview: result.completionNotified == true ? nil : request.prompt)
            case .music(let music):
                let result = try await service.generateLibraryMusic(music)
                let extra = result.completionNotified == false ? " The notification could not be delivered." : ""
                return Outcome(item: result.media.first, notice: "Music saved to your library." + extra,
                               notificationPreview: nil)
            }
        } catch let failure as LibraryGenerationFailure {
            let message = failure.uncertain ? "The \(subject) may still finish. " + guidance : failure.localizedDescription
            return Outcome(item: nil, notice: message,
                           notificationPreview: failure.completionNotified || failure.uncertain ? nil : message)
        } catch {
            // A transport or decoding failure does not establish that the provider failed.
            return Outcome(item: nil, notice: "Couldn’t confirm the \(subject) result. " + guidance, notificationPreview: nil)
        }
    }

    func waitForCompletion(_ id: UUID) async {
        await tasks[id]?.value
    }

    func forgetSavedItem(_ id: String) {
        guard lastSaved?.id == id else { return }
        clearNotice()
    }

    func clearNotice() {
        lastSaved = nil
        noticeOwner = nil
        notice = nil
    }

    func cancel(_ id: UUID) {
        guard let render = pending.first(where: { $0.id == id }) else { return }
        tasks[id]?.cancel()
        pending.removeAll { $0.id == id }
        noticeOwner = nil
        lastSaved = nil
        let subject = render.isMusic ? "music" : "video"
        notice = "Stopped waiting. The \(subject) may still finish. Check your library and notifications before generating again."
    }

    func reset() {
        for task in tasks.values { task.cancel() }
        pending = []
        noticeOwner = nil
        lastSaved = nil
        notice = nil
    }
}

struct MediaGenerationPrompt {
    let modelId: String
    let operation: String

    // The library saves the submitted prompt as metadata, even when the provider ignores it.
    private var fixedValue: String? {
        switch operation {
        case "upscale": "Upscale image"
        case "cutout" where modelId.hasPrefix("ideogram/"): ""
        default: nil
        }
    }

    var isEditable: Bool { fixedValue == nil }

    func value(for draft: String) -> String {
        fixedValue ?? draft.trimmingCharacters(in: .whitespacesAndNewlines)
    }
}

struct MediaGenerationComposer: View {
    let kind: GenerationKind
    let models: [GenerationModel]
    let services: ServiceBundle
    let onSaved: ([MediaItem]) -> Void
    @Environment(\.dismiss) private var dismiss
    @State private var modelId: String
    @State private var mode: String
    @State private var prompt = ""
    @State private var source: MediaItem?
    @State private var references: [VideoReferencePlan.Selection]
    @State private var choosingReference = false
    @State private var initialized = false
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

    init(kind: GenerationKind, models: [GenerationModel], services: ServiceBundle,
         initialImage: MediaItem? = nil, onSaved: @escaping ([MediaItem]) -> Void) {
        self.kind = kind
        self.models = models
        self.services = services
        self.onSaved = onSaved
        let firstProvider = models.first?.provider
        let preferred = kind == .video ? models.first { $0.provider == firstProvider && $0.capabilities?.referenceImages == true } : nil
        let seed = kind == .video ? initialImage.flatMap { VideoReferencePlan.initialSelection($0, models: models) } : nil
        _modelId = State(initialValue: seed?.model.id ?? preferred?.id ?? models.first?.id ?? "")
        _mode = State(initialValue: seed?.operation ?? "")
        _references = State(initialValue: seed.map { [$0.selection] } ?? [])
    }

    private var model: GenerationModel? { models.first { $0.id == modelId } }
    private var generationPrompt: MediaGenerationPrompt { .init(modelId: modelId, operation: mode) }
    private var modelTitle: String {
        guard let model else { return "Choose a model" }
        return kind == .image ? "\(model.displayName) · \(model.provider)" : model.displayName
    }

    private var selectedOperationTitle: String {
        guard !mode.isEmpty else { return "Generate" }
        return modes.contains(mode) ? operationTitle(mode) : "\(operationTitle(mode)) (unavailable)"
    }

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
    private var plan: VideoReferencePlan {
        .init(model: model, operation: mode, selections: references)
    }

    private var referenceProblem: String? { kind == .video ? plan.problem : nil }

    private var problem: String? {
        guard model != nil else { return "Choose an available model." }
        if let referenceProblem { return referenceProblem }
        if kind == .video, plan.durationUnavailable(duration) {
            return "Choose an available duration for this model and its references."
        }
        if kind == .image {
            if !mode.isEmpty { return source == nil ? "Choose a saved source image." : nil }
            if size == "custom", let message = caps?.customSize?.validationMessage(for: customSize) {
                return message
            }
        }
        if prompt.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty { return "Enter a prompt." }
        if kind == .video, prompt.utf16.count > promptLimit {
            return "Use a prompt of \(promptLimit) characters or fewer."
        }
        return nil
    }

    private var promptLimit: Int {
        if let limits = caps?.referenceLimits, limits.clipLimitPerReference != true {
            return limits.standaloneLastFrame == true ? 25000 : 20000
        }
        return modelId.hasPrefix("minimax/") ? 7000 : 32000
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
                    GenerationChoice("Model", value: modelTitle, selection: $modelId) {
                        ForEach(models.filter { kind != .video || $0.provider == model?.provider }) { option in
                            Text(kind == .image ? "\(option.displayName) · \(option.provider)" : option.displayName).tag(option.id)
                        }
                    }
                    if !modes.isEmpty || !mode.isEmpty {
                        GenerationChoice("Operation", value: selectedOperationTitle, selection: $mode) {
                            if !mode.isEmpty && !modes.contains(mode) {
                                Text(selectedOperationTitle).tag(mode).disabled(true)
                            }
                            Text("Generate").tag("")
                            ForEach(modes, id: \.self) { Text(operationTitle($0)).tag($0) }
                        }
                    }
                    if generationPrompt.isEditable {
                        let promptTitle: LocalizedStringKey = if mode == "cutout" {
                            "Subject to keep (optional)"
                        } else if mode == "layers" {
                            "Layer instructions (optional)"
                        } else {
                            "Prompt"
                        }
                        TextField(promptTitle,
                                  text: $prompt, axis: .vertical).lineLimit(3...8)
                    }
                }
                if kind == .image { imageControls } else { videoControls }
                if let error { Text(error).foregroundStyle(.red) }
                if let problem, referenceProblem == nil { Text(problem).foregroundStyle(.secondary) }
            }
            .gaiaReadableListContent()
            .scrollDismissesKeyboard(.interactively)
            .disabled(busy)
            .overlay {
                if busy && kind == .image {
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
            }
            .onChange(of: modelId) { _, _ in
                if !modes.contains(mode) && (kind == .image || references.isEmpty) { mode = "" }
                resetOptions()
            }
            .onChange(of: mode) { _, _ in resetOptions() }
            .onChange(of: background) { _, value in if value == "transparent" && format == "jpeg" { format = "png" } }
            .sheet(isPresented: $choosingReference) {
                ReferencePicker(service: services.mediaLibraryService, plan: kind == .video ? plan : nil, onChoose: add)
            }
            .sheet(isPresented: $uploading) {
                LibraryImageUpload(service: services.mediaLibraryService, maximumCount: kind == .image ? 1 : plan.remaining(.image)) { item in
                    onSaved([item])
                    add(item)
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
        size = ""; customSize = ""; quality = ""; background = ""; format = ""
        resolution = caps?.resolutions?.contains("480p") == true ? "480p" : ""
        ratio = caps?.aspectRatios?.contains("adaptive") == true ? "adaptive" : ""
        renderMode = caps?.renderModes?.contains("quality") == true ? "quality" : ""
        audio = true; error = nil
    }

    @ViewBuilder private var imageControls: some View {
        if !mode.isEmpty {
            Section("Source image") {
                if let source {
                    SavedImageView(reference: SavedImageReference(mediaId: source.id), service: services.mediaLibraryService,
                                   showActions: false, maximumHeight: 160)
                        .accessibilityLabel(source.libraryTitle)
                    Button("Remove source", systemImage: "minus.circle") { self.source = nil }
                }
                Button(source == nil ? "Choose from library" : "Replace from library", systemImage: "photo.stack") {
                    choosingReference = true
                }
                Button("Upload image", systemImage: "square.and.arrow.up") { uploading = true }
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
        if !plan.types.isEmpty || !references.isEmpty || referenceProblem != nil {
            Section {
                if let referenceProblem {
                    Label(referenceProblem, systemImage: "exclamationmark.triangle")
                        .font(.subheadline)
                }
                ForEach($references) { $entry in
                    referenceRow($entry)
                }
                .onMove { references.move(fromOffsets: $0, toOffset: $1) }
                if references.count > 1 { EditButton() }
                if plan.types.contains(where: { plan.remaining($0) > 0 }) {
                    Button("Add from library", systemImage: "photo.stack") { choosingReference = true }
                }
                if plan.remaining(.image) > 0 {
                    Button("Upload reference images", systemImage: "square.and.arrow.up") { uploading = true }
                }
            } header: {
                Text("References")
            } footer: {
                if let text = plan.guidance { Text(text) }
            }
        }
        Section {
            if !adaptive && !fixedFrameRatio { option("Aspect ratio", caps?.aspectRatios, $ratio) }
            option("Resolution", caps?.resolutions, $resolution)
            option("Render mode", caps?.renderModes, $renderMode)
            if !smartEdit, let selected = plan.selectedDuration(duration) {
                let unavailable = plan.durationUnavailable(duration)
                let label = durationTitle(selected) + (unavailable ? " (unavailable)" : "")
                GenerationChoice("Duration", value: label, selection: Binding(get: { selected }, set: { duration = $0 })) {
                    if unavailable { Text(label).tag(selected).disabled(true) }
                    ForEach(plan.availableDurations, id: \.self) { Text(durationTitle($0)).tag($0) }
                }
            }
            if caps?.outputAudio == true { Toggle("Generate soundtrack", isOn: $audio) }
            if sourceOnly { Text("A one-direction extension returns the new segment.").font(.caption) }
        }
    }

    private func durationTitle(_ seconds: Int) -> String {
        seconds == -1 ? "Automatic" : "\(seconds) s"
    }

    private func referenceRow(_ entry: Binding<VideoReferencePlan.Selection>) -> some View {
        let selection = entry.wrappedValue
        let item = selection.item
        return VStack(alignment: .leading) {
            HStack {
                ReferenceLabel(item: item, service: services.mediaLibraryService)
                Spacer()
                Button {
                    references.removeAll { $0.id == selection.id }
                } label: {
                    Image(systemName: "minus.circle")
                        .frame(minWidth: 44, minHeight: 44)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.borderless)
                .accessibilityLabel("Remove " + item.libraryTitle)
                .help("Remove reference")
            }
            if item.type == .image && (frameMode || selection.role != .reference) {
                let role = plan.imageRoles.contains(selection.role) ? selection.role.title : "\(selection.role.title) (unavailable)"
                GenerationChoice("Role", value: role, selection: entry.role) {
                    if !plan.imageRoles.contains(selection.role) {
                        Text(role).tag(selection.role).disabled(true)
                    }
                    ForEach(plan.imageRoles, id: \.self) { Text($0.title).tag($0) }
                }
                .accessibilityLabel("Role for " + item.libraryTitle)
                .accessibilityValue(role)
            }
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
        if kind == .image, VideoReferencePlan.isSupportedImage(item) {
            source = item
        } else if kind == .video, let entry = plan.addition(for: item) {
            references.append(entry)
        } else {
            error = "This item can’t be used here. Review the model’s reference limits."
        }
    }

    private func generate() async {
        guard !busy, problem == nil else { return }
        busy = true
        // Keep submission locked until dismissal, even when enqueuing a video is synchronous.
        var request = MediaGenerationRequest(model: modelId, prompt: generationPrompt.value(for: prompt))
        if kind == .video {
            request.operation = ["edit", "extend"].contains(mode) ? mode : nil
            request.references = references.isEmpty ? nil : references.map(\.request)
            request.aspectRatio = if fixedFrameRatio {
                nil
            } else if adaptive { "adaptive" } else { ratio.nonempty }
            request.resolution = resolution.nonempty
            request.renderMode = renderMode.nonempty
            request.audio = caps?.outputAudio == true ? audio : nil
            request.duration = plan.selectedDuration(duration)
            _ = services.mediaLibraryService.renders.start(request, notifications: services.notificationService)
            dismiss()
        } else {
            request.operation = mode.nonempty
            request.sourceMediaId = mode.isEmpty ? nil : source?.id
            if mode == "upscale" {
                request.size = size.nonempty ?? caps?.upscaleSizes?.first ?? "2048x2048"
            } else if mode.isEmpty {
                request.size = size == "custom" ? NativeImageModelCapabilities.CustomSize.normalized(customSize) : size.nonempty
                request.quality = quality.nonempty
                request.background = background.nonempty; request.outputFormat = format.nonempty
            }
            do { onSaved(try await services.mediaLibraryService.generate(.image, request: request)); dismiss() }
            catch {
                busy = false
                self.error = error.localizedDescription
            }
        }
    }
}

/// Form pickers truncate the selected value in the middle at accessibility sizes.
/// Keep a native checked menu and let the selection wrap to its full height.
struct GenerationChoice<Value: Hashable, Options: View>: View {
    @Environment(\.dynamicTypeSize) private var typeSize
    let title: String
    let value: String
    @Binding var selection: Value
    let options: Options

    init(_ title: String, value: String, selection: Binding<Value>, @ViewBuilder options: () -> Options) {
        self.title = title
        self.value = value
        _selection = selection
        self.options = options()
    }

    var body: some View {
        if typeSize.isAccessibilitySize {
            Menu {
                Picker(title, selection: $selection) { options }.pickerStyle(.inline)
            } label: {
                VStack(alignment: .leading, spacing: 4) {
                    Text(title).foregroundStyle(.primary)
                    HStack {
                        Text(value).fixedSize(horizontal: false, vertical: true)
                        Spacer(minLength: 4)
                        Image(systemName: "chevron.up.chevron.down").font(.footnote).accessibilityHidden(true)
                    }
                    .foregroundStyle(.secondary)
                }
                .multilineTextAlignment(.leading)
                .frame(maxWidth: .infinity, alignment: .leading)
                .contentShape(Rectangle())
            }
            .tint(.primary)
            .accessibilityLabel(title)
            .accessibilityValue(value)
        } else {
            Picker(title, selection: $selection) { options }
        }
    }
}

private struct ReferenceLabel: View {
    @Environment(\.dynamicTypeSize) private var typeSize
    let item: MediaItem
    let service: MediaLibraryService

    private var caption: String {
        guard item.type == .audio else { return item.uppercaseFormat }
        var details = [item.uppercaseFormat]
        if let duration = item.duration, duration > 0, duration < Double(Int32.max) {
            details.append(Duration.seconds(duration).formatted(.time(pattern: .minuteSecond)))
        }
        if item.isGeneratedMusic { details.append("Generated music") }
        return details.joined(separator: " · ")
    }

    var body: some View {
        let layout = typeSize.isAccessibilitySize ? AnyLayout(VStackLayout(alignment: .leading, spacing: 6))
                                                 : AnyLayout(HStackLayout(spacing: 12))
        layout {
            Group {
                if item.type == .image {
                    SavedImageView(reference: SavedImageReference(mediaId: item.id), service: service,
                                   showActions: false, maximumHeight: 50, squarePreview: true)
                } else {
                    Image(systemName: item.isGeneratedMusic ? "music.note" : item.type.systemImage)
                        .font(.title2)
                        .foregroundStyle(.tint)
                }
            }
            .frame(width: 50, height: 50)
            .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 3) {
                Text(item.libraryTitle).lineLimit(typeSize.isAccessibilitySize ? nil : 2)
                    .fixedSize(horizontal: false, vertical: true)
                Text(caption).font(.caption).foregroundStyle(.secondary)
            }
        }
        .accessibilityElement(children: .combine)
    }
}

struct ReferencePicker: View {
    let service: MediaLibraryService
    let plan: VideoReferencePlan?
    let audioFilter: ((MediaItem) -> Bool)?
    let onChoose: (MediaItem) -> Void
    @Environment(\.dismiss) private var dismiss
    @StateObject private var library: MediaLibraryViewModel
    @State private var search = ""

    init(service: MediaLibraryService, plan: VideoReferencePlan?, audioFilter: ((MediaItem) -> Bool)? = nil,
         onChoose: @escaping (MediaItem) -> Void) {
        self.audioFilter = audioFilter
        self.service = service
        self.plan = plan
        self.onChoose = onChoose
        _library = StateObject(wrappedValue: MediaLibraryViewModel(service: service))
    }

    private var query: MediaLibraryViewModel.Query {
        let types = plan?.types ?? [audioFilter == nil ? .image : .audio]
        return .init(type: types.count == 1 ? types.first : nil,
                     search: search.trimmingCharacters(in: .whitespacesAndNewlines))
    }

    private var candidates: [MediaItem] {
        if let audioFilter { return library.items.filter(audioFilter) }
        return library.items.filter { plan?.accepts($0) ?? VideoReferencePlan.isSupportedImage($0) }
    }

    var body: some View {
        NavigationStack {
            let pickerTitle: LocalizedStringKey = if audioFilter != nil {
                "Choose audio"
            } else if plan == nil { "Choose source image" } else { "Choose reference" }
            List {
                ForEach(candidates) { item in
                    Button {
                        onChoose(item)
                        dismiss()
                    } label: {
                        ReferenceLabel(item: item, service: service)
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .disabled(plan != nil && plan?.availableRole(for: item) == nil)
                }
                if let error = library.errorMessage { Text(error).foregroundStyle(.secondary) }
                if library.isLoading {
                    ProgressView("Loading media…")
                } else if library.nextCursor != nil {
                    Button("Load more media") { Task { await library.loadMore() } }
                } else if library.errorMessage != nil {
                    Button("Retry loading media") { Task { await library.fetchMedia(query) } }
                } else if candidates.isEmpty {
                    if audioFilter != nil {
                        ContentUnavailableView("No matching audio", systemImage: "music.note",
                                               description: Text("Try another search or upload an instrumental from the music composer."))
                    } else {
                        ContentUnavailableView("No compatible media", systemImage: "photo.stack",
                                               description: Text("Try a different search or add media to your library."))
                    }
                }
            }
            .gaiaReadableListContent()
            .navigationTitle(pickerTitle)
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Cancel") { dismiss() } }
            }
            .searchable(text: $search, prompt: "Search media")
            .scrollDismissesKeyboard(.interactively)
            .task(id: query) { await library.fetchMedia(query, debounceSearch: true) }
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
