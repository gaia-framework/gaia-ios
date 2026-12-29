import GaiaSDK
import SwiftUI
import UniformTypeIdentifiers

struct MusicGenerationComposer: View {
    let models: [MusicGenerationModel]
    let services: ServiceBundle
    let onUploaded: () -> Void

    @Environment(\.dismiss) private var dismiss
    @Environment(\.dynamicTypeSize) private var typeSize
    @State private var authority: UUID
    @State private var modelId: String
    @State private var format: String
    @State private var prompt = ""
    @State private var source: MediaItem?
    @State private var editing: Bool
    @State private var showingLibrary = false
    @State private var showingFiles = false
    @State private var submitted = false
    @State private var confirmingDiscard = false
    @State private var upload: Task<Void, Never>?
    @State private var uploadStatus = ""
    @State private var error: String?

    init(models: [MusicGenerationModel], services: ServiceBundle, initialItem: MediaItem?, onUploaded: @escaping () -> Void) {
        self.models = models
        self.services = services
        self.onUploaded = onUploaded
        _authority = State(initialValue: services.mediaLibraryService.authorizationGeneration)

        let editModel = initialItem.flatMap { item in models.first { $0.canEdit(item) } }
        let selected = editModel ?? initialItem.flatMap { item in models.first { $0.acceptsReference(item) } } ?? models.first
        _modelId = State(initialValue: selected?.id ?? "")
        let formats = selected?.capabilities.formats ?? []
        let original = editModel == nil ? nil : initialItem?.format?.lowercased()
        _format = State(initialValue: formats.first { $0 == original } ?? formats.first ?? "")
        _source = State(initialValue: initialItem)
        _editing = State(initialValue: editModel != nil)
    }

    private var model: MusicGenerationModel? { models.first { $0.id == modelId } }
    private var service: MediaLibraryService { services.mediaLibraryService }
    private var trimmedPrompt: String { prompt.trimmingCharacters(in: .whitespacesAndNewlines) }

    private var hasDraft: Bool { !trimmedPrompt.isEmpty || upload != nil }
    private var promptLength: Int { trimmedPrompt.utf16.count }
    private static let promptLimit = 8_000

    private var issue: String? {
        guard let model, model.capabilities.formats.contains(format) else { return "Choose a model and output format." }
        if let source {
            if editing && !model.canEdit(source) {
                return "Choose the original model to edit this song, or remove it to start a new track."
            }
            if !editing && !model.acceptsReference(source) {
                return "This model can’t use this reference. Choose another model or remove the audio."
            }
        }
        return nil
    }

    private var promptHint: String {
        if editing {
            return "Use timestamps to target a section, extend the song or isolate an instrument."
        }
        if source != nil {
            return "Borrow the clip’s style or request a new arrangement. You can include lyrics."
        }
        return "Include mood, instruments and length. Add lyrics or ask for an instrumental."
    }

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    if models.count == 1, let model {
                        LabeledContent("Model", value: modelLabel(model))
                    } else {
                        GenerationChoice("Model", value: model.map(modelLabel) ?? "Choose a model", selection: $modelId) {
                            ForEach(models) { option in Text(modelLabel(option)).tag(option.id) }
                        }
                    }
                    formatChoice
                }
                .disabled(upload != nil)

                Section {
                    TextField(editing ? "What should change?" : "Describe your music", text: $prompt, axis: .vertical)
                        .lineLimit(3...10)
                        .accessibilityIdentifier("music.prompt")
                } header: {
                    Text(editing ? "Edit instructions" : "Prompt")
                } footer: {
                    if promptLength > Self.promptLimit {
                        Label("\(promptLength.formatted()) characters. Shorten your prompt to \(Self.promptLimit.formatted()) or fewer.",
                              systemImage: "exclamationmark.triangle")
                            .foregroundStyle(.primary)
                    } else {
                        Text(promptHint)
                        if promptLength >= Self.promptLimit - 500 {
                            Text("\(promptLength.formatted()) of \(Self.promptLimit.formatted()) characters")
                                .accessibilityAddTraits(.updatesFrequently)
                        }
                    }
                }

                if let model {
                    audioSection(model)
                }

                if let issue {
                    Label(issue, systemImage: "exclamationmark.triangle")
                }

                Label("Follow progress in your Media Library.", systemImage: "clock")
                    .font(.footnote)
                    .foregroundStyle(.secondary)
                    .listRowBackground(Color.clear)
            }
            .gaiaReadableListContent()
            .scrollDismissesKeyboard(.interactively)
            .navigationTitle(editing ? "Edit music" : "Create music")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Close") {
                        if hasDraft { confirmingDiscard = true }
                        else { dismiss() }
                    }
                    .confirmationDialog("Discard music draft?", isPresented: $confirmingDiscard, titleVisibility: .visible) {
                        Button("Discard draft", role: .destructive) {
                            upload?.cancel()
                            dismiss()
                        }
                        Button(dismissing: "Keep editing", role: .cancel)
                    } message: {
                        Text(upload == nil ? "Your prompt will be lost. Saved audio stays in your library."
                                           : "Closing will stop the upload and discard this draft.")
                    }
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Generate", action: submit)
                        .disabled(!canSubmit)
                        .accessibilityLabel(editing ? "Save new version" : "Generate music")
                        .accessibilityIdentifier("music.generate")
                }
            }
            .interactiveDismissDisabled(hasDraft && !submitted)
            .onChange(of: modelId) { _, _ in
                if model?.capabilities.formats.contains(format) != true {
                    format = model?.capabilities.formats.first ?? ""
                }
                error = nil
            }
            .sheet(isPresented: $showingLibrary) {
                if let model {
                    ReferencePicker(service: service, plan: nil, audioFilter: { model.canEdit($0) || model.acceptsReference($0) }) {
                        select($0, for: model)
                    }
                }
            }
            .fileImporter(isPresented: $showingFiles, allowedContentTypes: [.wav, .mp3]) { result in
                do { try startUpload(result.get()) }
                catch CocoaError.userCancelled { /* The user dismissed the file picker. */ }
                catch { self.error = error.localizedDescription }
            }
            .onChange(of: service.authorizationGeneration) { _, _ in dismiss() }
            .onDisappear { upload?.cancel() }
        }
    }

    @ViewBuilder private var formatChoice: some View {
        let formats = model?.capabilities.formats ?? []
        if formats.count == 1 {
            LabeledContent("Format", value: format.uppercased())
        } else if formats.count == 2 && !typeSize.isAccessibilitySize {
            LabeledContent("Format") {
                Picker("Format", selection: $format) {
                    ForEach(formats, id: \.self) { value in Text(value.uppercased()).tag(value) }
                }
                .labelsHidden()
                .pickerStyle(.segmented)
                .frame(maxWidth: 180)
            }
        } else {
            GenerationChoice("Format", value: format.uppercased(), selection: $format) {
                ForEach(formats, id: \.self) { value in Text(value.uppercased()).tag(value) }
            }
        }
    }

    private func modelLabel(_ model: MusicGenerationModel) -> String {
        let provider = model.provider.prefix(1).uppercased() + model.provider.dropFirst()
        return "\(model.displayName) · \(provider)"
    }

    @ViewBuilder private func audioSection(_ model: MusicGenerationModel) -> some View {
        let caps = model.capabilities
        if source != nil || caps.editing || caps.audioReference {
            Section {
                if let source {
                    MusicPlaybackControls(id: source.id, name: source.libraryTitle, service: service)
                        .id(source.id)
                    if model.canEdit(source), model.acceptsReference(source) {
                        GenerationChoice("Use as", value: editing ? "Song to edit" : "Instrumental reference", selection: $editing) {
                            Text("Song to edit").tag(true)
                            Text("Instrumental reference").tag(false)
                        }
                    }
                    Button("Remove audio", systemImage: "minus.circle") {
                        self.source = nil
                        editing = false
                        error = nil
                    }
                } else if upload != nil {
                    ProgressView(uploadStatus)
                    Button("Cancel upload") { upload?.cancel() }
                } else {
                    if let error {
                        Label(error, systemImage: "exclamationmark.triangle")
                            .font(.footnote)
                            .accessibilityElement(children: .combine)
                    }
                    Button("Choose from library", systemImage: "music.note.list") { showingLibrary = true }
                    if caps.audioReference, caps.maxReferenceBytes != nil, caps.uploadPartBytes != nil {
                        Button("Upload instrumental", systemImage: "square.and.arrow.up") { showingFiles = true }
                    }
                }
            } header: {
                let audioLabel: LocalizedStringKey = if editing {
                    "Original song"
                } else if source == nil {
                    "Audio (optional)"
                } else {
                    "Instrumental reference"
                }
                Text(audioLabel)
            } footer: {
                if editing {
                    Text("Edits can include vocals. A new version is saved alongside the original.")
                } else if caps.audioReference {
                    Text(referenceHint(caps))
                } else {
                    Text("Choose a saved song from this model to edit it.")
                }
            }
        }
    }

    private func referenceHint(_ caps: MusicGenerationModel.Capabilities) -> String {
        var details = ["One MP3 or WAV"]
        if let low = caps.minReferenceSeconds, let high = caps.maxReferenceSeconds,
           low > 0, high >= low, high <= 86_400 {
            let pattern = Duration.TimeFormatStyle(pattern: .minuteSecond)
            details.append("\(Duration.seconds(low).formatted(pattern))–\(Duration.seconds(high).formatted(pattern))")
        }
        if let bytes = caps.maxReferenceBytes {
            details.append("up to \(Int64(bytes).formatted(.byteCount(style: .binary)))")
        }
        return details.joined(separator: ", ") + ". No vocals, speech or humming. Uploads stay in your library."
    }

    private func select(_ item: MediaItem, for model: MusicGenerationModel) {
        source = item
        editing = model.canEdit(item)
        error = nil
    }

    private var canSubmit: Bool {
        !trimmedPrompt.isEmpty && promptLength <= Self.promptLimit && issue == nil && upload == nil && !submitted
    }

    private func submit() {
        guard authority == service.authorizationGeneration else {
            dismiss()
            return
        }
        guard canSubmit else { return }
        submitted = true
        let input: MusicGenerationRequest.Source? = source.map {
            editing ? .edit(mediaId: $0.id) : .reference(mediaId: $0.id)
        }
        let request = MusicGenerationRequest(model: modelId, prompt: trimmedPrompt, format: format, source: input)
        _ = service.renders.startMusic(request)
        dismiss()
    }

    private func startUpload(_ url: URL) throws {
        guard let model, model.capabilities.audioReference, upload == nil,
              let limit = model.capabilities.maxReferenceBytes, let part = model.capabilities.uploadPartBytes
        else { throw PreparedMediaUpload.UploadError.partSize }

        error = nil
        uploadStatus = "Checking audio…"
        guard authority == service.authorizationGeneration else {
            dismiss()
            return
        }
        upload = Task { @MainActor in
            defer { upload = nil }
            do {
                let clip = try await ChatMediaAttachment.read(url, kind: .audio, uploadLimit: limit)
                try Task.checkCancellation()
                guard service.authorizationGeneration == authority else { return }
                guard ["audio/mpeg", "audio/wav"].contains(clip.mimeType),
                      model.capabilities.accepts(duration: clip.durationSeconds, byteCount: clip.byteCount) else {
                    error = "Choose an instrumental within this model’s format and duration limits."
                    return
                }
                let prepared = try await clip.preparedUpload(maximumBytes: limit)
                try Task.checkCancellation()
                guard service.authorizationGeneration == authority else { return }
                let saved = try await service.uploadMedia(prepared, partBytes: part) { progress in
                    await self.report(progress)
                }
                guard !Task.isCancelled, service.authorizationGeneration == authority else { return }
                onUploaded()
                select(saved, for: model)
            } catch {
                guard !Task.isCancelled, service.authorizationGeneration == authority else { return }
                self.error = error.localizedDescription
            }
        }
    }

    @MainActor private func report(_ progress: PreparedMediaUpload.Progress) {
        switch progress {
        case .preparing: uploadStatus = "Preparing audio…"
        case .uploading(let completed, let total): uploadStatus = "Uploading part \(completed + 1) of \(total)…"
        case .finishing: uploadStatus = "Saving audio…"
        }
    }
}
