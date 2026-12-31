import GaiaSDK
import SwiftUI

struct SpeechView: View {
    private enum FocusedField: Hashable {
        case message
        case voiceSearch
        case instructions
    }

    private struct DeliveryPreset: Identifiable {
        let id: String
        let title: String
        let subtitle: String
        let instructions: String
    }

    @StateObject private var viewModel: SpeechViewModel
    @Environment(\.dynamicTypeSize) private var typeSize
    @EnvironmentObject private var settingsManager: SettingsManager
    @ObservedObject private var audioService = AudioService.shared

    @State private var text = ""
    @State private var showVoices = false
    @State private var favoritesOnly = false
    @State private var confirmClearHistory = false
    @State private var instructions = ""
    @State private var searchText = ""
    @State private var selectedLanguage: String?
    @State private var selectedDeliveryPresetID: String?
    @State private var selectedExportURL: URL?
    @State private var clipBeingRenamed: SpeechClipHistoryItem?
    @State private var clipRenameDraft = ""
    @State private var isPlaybackDockExpanded = false
    @State private var scrubPreviewTime: Double?
    @FocusState private var focusedField: FocusedField?
    
    init(services: ServiceBundle) {
        _viewModel = StateObject(wrappedValue: SpeechViewModel(services: services))
    }

    var body: some View {
        Form {
            Section {
                TextEditor(text: $text)
                    .frame(minHeight: 150)
                    .focused($focusedField, equals: .message)
                    .accessibilityLabel("Text to speak")
                    .overlay(alignment: .topLeading) {
                        if text.isEmpty {
                            Text("What would you like GAIA to say?")
                                .foregroundStyle(.secondary).padding(.top, 8)
                                .allowsHitTesting(false)
                        }
                    }
                let layout = typeSize.isAccessibilitySize
                    ? AnyLayout(VStackLayout(alignment: .leading, spacing: 12))
                    : AnyLayout(HStackLayout(spacing: 12))
                layout {
                    Text("\(wordCount) words · \(text.count) characters")
                        .font(.caption).foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                    if !typeSize.isAccessibilitySize { Spacer() }
                    HStack(spacing: 16) {
                        PasteButton(payloadType: String.self) { values in
                            if let value = values.first { text = value }
                        }.labelStyle(.iconOnly)
                        Button("Clear", role: .destructive) { text = "" }
                            .disabled(text.isEmpty).buttonStyle(.borderless)
                    }
                }
            } header: { Text("Message") }
            Section {
                Button { showVoices = true } label: {
                    HStack(spacing: 12) {
                        let layout = typeSize.isAccessibilitySize
                            ? AnyLayout(VStackLayout(alignment: .leading, spacing: 6))
                            : AnyLayout(HStackLayout(spacing: 12))
                        layout {
                            Text("Voice")
                            if !typeSize.isAccessibilitySize { Spacer() }
                            VStack(alignment: typeSize.isAccessibilitySize ? .leading : .trailing) {
                                Text(selectedVoice?.name ?? "Choose a voice")
                                Text(selectedVoice.map { speechProviderLabel($0.provider) } ?? "")
                                    .font(.caption).foregroundStyle(Color.secondary)
                            }
                        }
                        .fixedSize(horizontal: false, vertical: true)
                        Image(systemName: "chevron.right").font(.caption).foregroundStyle(Color.secondary)
                    }.foregroundStyle(Color.primary)
                }
                .accessibilityIdentifier("speech.voicePicker")
                NavigationLink {
                    deliverySettings
                } label: {
                    LabeledContent("Delivery", value: instructions.isEmpty ? "Default" : "Custom")
                }
                Picker("Speech model", selection: Binding(
                    get: { viewModel.selectedModel(for: settingsManager.selectedVoicePlatform) },
                    set: { viewModel.selectModel($0, for: settingsManager.selectedVoicePlatform) }
                )) {
                    Text("Provider default").tag("")
                    ForEach(viewModel.speechModels.filter { $0.provider == settingsManager.selectedVoicePlatform }) { model in
                        Text(model.displayName).tag(model.id)
                    }
                }
                .disabled(viewModel.isGenerating)
            } footer: {
                Text("Choose a voice and optional speaking style before generating.")
            }
            Section {
                Button {
                    dismissKeyboard()
                    guard let selectedVoice else { return }
                    viewModel.synthesizeSpeech(from: text, voiceName: selectedVoice.name,
                        platform: selectedVoice.provider, model: viewModel.selectedModel(for: selectedVoice.provider), instructions: instructions)
                } label: {
                    HStack {
                        if viewModel.isGenerating { ProgressView() }
                        else { Image(systemName: "speaker.wave.2.fill") }
                        Text(viewModel.isGenerating ? "Generating…" : "Generate Speech").fontWeight(.semibold)
                    }.frame(maxWidth: .infinity, minHeight: 32)
                }
                .disabled(selectedVoice == nil || text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty || viewModel.isGenerating)
                if viewModel.isGenerating {
                    Button("Cancel generation", role: .cancel) { viewModel.cancelGeneration() }
                }
            } footer: {
                Text(viewModel.statusMessage ?? "Audio plays when ready and is saved to Recent Clips on this device.")
            }
            Section {
                NavigationLink {
                    clipHistoryList
                } label: {
                    Label("Recent Clips (\(viewModel.clipHistory.count))", systemImage: "clock.arrow.circlepath")
                }
            }
        }
        .gaiaReadableListContent()
        .background(Color(uiColor: .systemGroupedBackground))
        .scrollDismissesKeyboard(.interactively)
        .toolbar(.hidden, for: .tabBar)
        .navigationTitle("Create Speech")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItemGroup(placement: .keyboard) {
                Spacer()
                Button("Done") { dismissKeyboard() }
            }
        }
        .safeAreaInset(edge: .bottom, spacing: 0) {
            if focusedField == nil, currentPlaybackDisplay != nil { playbackDock }
        }
        .sheet(isPresented: $showVoices) {
            NavigationStack { voicePicker }
        }
        .onAppear {
            normalizeVoiceSelection()
        }
        .onDisappear { viewModel.cancelGeneration() }
        .onChange(of: viewModel.voices) { _, _ in
            normalizeVoiceSelection()
        }
        .onChange(of: settingsManager.selectedVoicePlatform) { _, _ in
            selectedLanguage = nil
            normalizeVoiceSelection(resetVoiceIfNeeded: true)
        }
        .alert("Speech Error", isPresented: errorBinding) {
            Button("OK", role: .cancel) {
                viewModel.errorMessage = nil
            }
        } message: {
            Text(viewModel.errorMessage ?? "Unknown error")
        }
        .sheet(isPresented: exportSheetBinding) {
            if let exportURL = selectedExportURL {
                ActivityViewController(items: [exportURL])
            }
        }
        .sheet(item: $clipBeingRenamed) { clip in
            NavigationStack {
                VStack(alignment: .leading, spacing: 18) {
                    VStack(alignment: .leading, spacing: 6) {
                        Text("Clip Name")
                            .font(.headline)
                        Text("Give this saved clip a more personal label without changing the original audio.")
                            .font(.subheadline)
                            .foregroundStyle(Color.gaiaMutedText)
                    }

                    TextField("Morning reminder", text: $clipRenameDraft)
                        .textInputAutocapitalization(.words)
                        .padding(.horizontal, 14)
                        .padding(.vertical, 12)
                        .background(
                            RoundedRectangle(cornerRadius: 18, style: .continuous)
                                .fill(Color(uiColor: .tertiarySystemGroupedBackground))
                        )

                    Spacer()
                }
                .padding(20)
                .background(Color(uiColor: .systemGroupedBackground).ignoresSafeArea())
                .navigationTitle("Rename Clip")
                .navigationBarTitleDisplayMode(.inline)
                .toolbar {
                    ToolbarItem(placement: .topBarLeading) {
                        Button("Cancel") {
                            clipBeingRenamed = nil
                        }
                    }

                    ToolbarItem(placement: .topBarTrailing) {
                        Button("Save") {
                            viewModel.renameClip(clip, to: clipRenameDraft)
                            clipBeingRenamed = nil
                        }
                    }
                }
            }
            .presentationDetents([.height(240)])
        }
    }

    private var voicePicker: some View {
        List {
            Section {
                Picker("Provider", selection: $settingsManager.selectedVoicePlatform) {
                    ForEach(availableProviders, id: \.self) { Text(speechProviderLabel($0)).tag($0) }
                }
                Picker("Language", selection: $selectedLanguage) {
                    Text("All languages").tag(String?.none)
                    ForEach(availableLanguages, id: \.self) { Text($0).tag(Optional($0)) }
                }
                Toggle("Pinned voices only", isOn: $favoritesOnly)
            }
            Section {
                if viewModel.isLoadingVoices { loadingRow }
                else if viewModel.voices.isEmpty {
                    Button("Retry Loading Voices") { viewModel.fetchAvailableVoices() }
                } else if visibleVoices.isEmpty {
                    ContentUnavailableView.search(text: searchText)
                }
                ForEach(visibleVoices) { voice in
                    HStack {
                        Button {
                            settingsManager.selectedVoice = voice.name
                            showVoices = false
                        } label: {
                            HStack {
                                VStack(alignment: .leading, spacing: 4) {
                                    Text(voice.name).foregroundStyle(.primary)
                                    Text(selectedVoiceMetadata(for: voice)).font(.caption).foregroundStyle(.secondary)
                                }
                                Spacer()
                                if voice.name == settingsManager.selectedVoice {
                                    Image(systemName: "checkmark").foregroundStyle(.tint)
                                }
                            }.frame(minHeight: 44)
                        }.buttonStyle(.plain)
                        Button { settingsManager.toggleFavoriteVoice(voice) } label: {
                            Image(systemName: settingsManager.isFavoriteVoice(voice) ? "star.fill" : "star")
                                .frame(minWidth: 44, minHeight: 44)
                        }
                        .buttonStyle(.borderless)
                        .accessibilityLabel("\(settingsManager.isFavoriteVoice(voice) ? "Unpin" : "Pin") \(voice.name)")
                    }
                }
            } header: { Text("\(visibleVoices.count) voices") }
        }
        .searchable(text: $searchText, prompt: "Name, language, or gender")
        .navigationTitle("Choose Voice")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar { ToolbarItem(placement: .cancellationAction) { Button("Done") { showVoices = false } } }
    }

    private var visibleVoices: [Voice] {
        filteredAndSearchedVoices.filter { !favoritesOnly || settingsManager.isFavoriteVoice($0) }
    }

    private var deliverySettings: some View {
        Form {
            Section("Speaking style") {
                Button("Provider Default") { instructions = ""; selectedDeliveryPresetID = nil }
                ForEach(deliveryPresets) { preset in
                    Button {
                        selectedDeliveryPresetID = preset.id
                        instructions = preset.instructions
                    } label: {
                        HStack {
                            VStack(alignment: .leading) {
                                Text(preset.title).foregroundStyle(Color.primary)
                                Text(preset.subtitle).font(.caption).foregroundStyle(Color.secondary)
                            }
                            Spacer()
                            if instructions == preset.instructions { Image(systemName: "checkmark") }
                        }
                    }
                }
            }
            Section {
                TextEditor(text: $instructions).frame(minHeight: 130)
                    .accessibilityLabel("Delivery instructions")
            } header: { Text("Custom instructions") } footer: {
                Text("Optional tone, pacing, and emphasis. Support varies by provider and voice.")
            }
        }
        .gaiaReadableListContent()
        .background(Color(uiColor: .systemGroupedBackground))
        .navigationTitle("Delivery").navigationBarTitleDisplayMode(.inline)
    }

    private var playbackDock: some View {
        VStack(spacing: 0) {
            Divider()

            if let currentPlaybackDisplay {
                VStack(alignment: .leading, spacing: isPlaybackDockExpanded ? 12 : 0) {
                    HStack(alignment: .center, spacing: 12) {
                        Button {
                            withAnimation(.spring(response: 0.3, dampingFraction: 0.82)) {
                                isPlaybackDockExpanded.toggle()
                            }
                        } label: {
                            HStack(alignment: .center, spacing: 12) {
                                ZStack {
                                    RoundedRectangle(cornerRadius: 14, style: .continuous)
                                        .fill(Color.gaiaAccentAmber.opacity(0.14))

                                    Image(systemName: audioService.isPlaying ? "speaker.wave.2.fill" : "waveform")
                                        .foregroundStyle(Color.gaiaAccentAmber)
                                }
                                .frame(width: 42, height: 42)

                                VStack(alignment: .leading, spacing: 4) {
                                    Text(currentPlaybackDisplay.title)
                                        .font(.subheadline.weight(.semibold))
                                        .foregroundStyle(.primary)
                                        .lineLimit(1)

                                    Text(isPlaybackDockExpanded ? currentPlaybackDisplay.subtitle : compactPlaybackStatusText)
                                        .font(.caption)
                                        .foregroundStyle(Color.gaiaMutedText)
                                        .lineLimit(1)
                                }
                            }
                        }
                        .buttonStyle(.plain)

                        Spacer(minLength: 0)

                        if !isPlaybackDockExpanded {
                            Button {
                                handlePlaybackPrimaryAction()
                            } label: {
                                Image(systemName: playbackPrimaryActionIcon)
                                    .font(.headline)
                                    .foregroundStyle(.primary)
                                    .frame(width: 36, height: 36)
                                    .background(
                                        Circle()
                                            .fill(Color(uiColor: .secondarySystemGroupedBackground))
                                    )
                            }
                            .buttonStyle(.plain)
                        }

                        if audioService.duration > 0 && isPlaybackDockExpanded {
                            Text(audioService.isPaused ? "Paused" : audioService.currentTimeString)
                                .font(.caption.weight(.semibold))
                                .foregroundStyle(.secondary)
                        }

                        Button {
                            withAnimation(.spring(response: 0.3, dampingFraction: 0.82)) {
                                isPlaybackDockExpanded.toggle()
                            }
                        } label: {
                            Image(systemName: isPlaybackDockExpanded ? "chevron.down" : "chevron.up")
                                .font(.caption.weight(.semibold))
                                .foregroundStyle(.secondary)
                                .frame(width: 30, height: 30)
                        }
                        .buttonStyle(.plain)
                    }

                    if isPlaybackDockExpanded {
                        if audioService.duration > 0 {
                            VStack(alignment: .leading, spacing: 6) {
                                playbackProgressBar(height: 6)

                                HStack {
                                    Text(displayedCurrentTimeString)
                                    Spacer()
                                    Text(audioService.formatTime(audioService.duration))
                                }
                                .font(.caption2)
                                .foregroundStyle(.secondary)
                            }
                        }

                        HStack(spacing: 10) {
                            outputActionButton(title: playbackPrimaryActionTitle, icon: playbackPrimaryActionIcon) {
                                handlePlaybackPrimaryAction()
                            }

                            outputActionButton(title: "Stop", icon: "stop.fill") {
                                viewModel.stopAudio()
                            }
                            .disabled(!audioService.isPlaying && !audioService.isPaused)

                            outputActionButton(title: "Share", icon: "square.and.arrow.up") {
                                selectedExportURL = viewModel.prepareExport(viewModel.generatedAudioURL)
                            }
                        }
                    }
                }
                .padding(.horizontal, 16)
                .padding(.top, 14)
                .padding(.bottom, 10)
                .background(.ultraThinMaterial)
            }
        }
    }

    private var clipHistoryList: some View {
        List {
            if viewModel.clipHistory.isEmpty {
                ContentUnavailableView("No Clips Yet", systemImage: "waveform",
                    description: Text("Your generated speech will appear here."))
            }
            ForEach(viewModel.clipHistory) { clip in
                HStack {
                    Button { viewModel.playClip(clip) } label: {
                        HStack(spacing: 12) {
                            Image(systemName: "play.circle.fill").font(.title2)
                            VStack(alignment: .leading, spacing: 5) {
                                Text(clip.resolvedDisplayName).font(.headline).foregroundStyle(.primary)
                                Text(clip.textPreview).lineLimit(2).foregroundStyle(.secondary)
                                Text(clip.createdAt.formatted(date: .abbreviated, time: .shortened))
                                    .font(.caption).foregroundStyle(.secondary)
                            }
                        }
                    }.buttonStyle(.borderless)
                    Spacer()
                    Menu {
                        Button("Share", systemImage: "square.and.arrow.up") { selectedExportURL = viewModel.prepareExport(clip.fileURL) }
                        Button("Rename", systemImage: "pencil") {
                            clipRenameDraft = clip.resolvedDisplayName; clipBeingRenamed = clip
                        }
                        Button("Delete", systemImage: "trash", role: .destructive) { viewModel.deleteClip(clip) }
                    } label: {
                        Image(systemName: "ellipsis").frame(minWidth: 44, minHeight: 44)
                    }.accessibilityLabel("Actions for \(clip.resolvedDisplayName)")
                }
            }
        }
        .gaiaReadableListContent()
        .background(Color(uiColor: .systemGroupedBackground))
        .navigationTitle("Recent Clips")
        .toolbar {
            Button("Clear All", role: .destructive) { confirmClearHistory = true }
                .disabled(viewModel.clipHistory.isEmpty)
        }
        .confirmationDialog("Delete all saved speech clips from this iPhone?", isPresented: $confirmClearHistory, titleVisibility: .visible) {
            Button("Delete All Clips", role: .destructive) { viewModel.clearClipHistory() }
        }
    }

    private var availableProviders: [String] {
        Array(Set(viewModel.voices.map(\.provider)))
            .sorted { $0.localizedCaseInsensitiveCompare($1) == .orderedAscending }
    }

    private var providerVoices: [Voice] {
        viewModel.voices.filter { $0.provider == settingsManager.selectedVoicePlatform }
    }

    private var availableLanguages: [String] {
        Array(Set(providerVoices.compactMap(\.language).filter { !$0.isEmpty }))
            .sorted { $0.localizedCaseInsensitiveCompare($1) == .orderedAscending }
    }

    private var filteredAndSearchedVoices: [Voice] {
        let normalizedQuery = searchText.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()

        return providerVoices.filter { voice in
            let languageMatches = selectedLanguage == nil || voice.language == selectedLanguage
            guard languageMatches else { return false }

            guard !normalizedQuery.isEmpty else { return true }

            return [voice.name, voice.language, voice.gender, voice.provider]
                .compactMap { $0?.lowercased() }
                .contains { $0.contains(normalizedQuery) }
        }
        .sorted { left, right in
            let leftFavorite = settingsManager.isFavoriteVoice(left)
            let rightFavorite = settingsManager.isFavoriteVoice(right)

            if leftFavorite != rightFavorite {
                return leftFavorite && !rightFavorite
            }

            return left.name.localizedCaseInsensitiveCompare(right.name) == .orderedAscending
        }
    }

    private var selectedVoice: Voice? {
        providerVoices.first { $0.name == settingsManager.selectedVoice }
    }

    private var currentPlaybackDisplay: (title: String, subtitle: String)? {
        if let currentClip = currentGeneratedClip {
            return (
                currentClip.resolvedDisplayName,
                "\(currentClip.voiceName) • \(currentClip.platform)"
            )
        }

        if let generatedVoiceSummary = viewModel.generatedVoiceSummary {
            return (
                audioService.isPlaying || audioService.isPaused ? "Current Playback" : "Latest Clip",
                generatedVoiceSummary
            )
        }

        return nil
    }

    private var currentGeneratedClip: SpeechClipHistoryItem? {
        guard let generatedAudioURL = viewModel.generatedAudioURL else {
            return nil
        }

        return viewModel.clipHistory.first { $0.fileURL == generatedAudioURL }
    }

    private var playbackPrimaryActionTitle: String {
        if audioService.isPlaying {
            return "Pause"
        }

        if audioService.isPaused {
            return "Resume"
        }

        return "Replay"
    }

    private var playbackPrimaryActionIcon: String {
        if audioService.isPlaying {
            return "pause.fill"
        }

        return "play.fill"
    }

    private var displayedCurrentTime: Double {
        scrubPreviewTime ?? audioService.currentTime
    }

    private var displayedCurrentTimeString: String {
        audioService.formatTime(displayedCurrentTime)
    }

    private var compactPlaybackStatusText: String {
        if audioService.isPlaying {
            return "Playing now"
        }

        if audioService.isPaused {
            return "Paused"
        }

        return "Tap to expand"
    }

    private var wordCount: Int {
        text.split { $0.isWhitespace || $0.isNewline }.count
    }

    private var deliveryPresets: [DeliveryPreset] {
        [
            DeliveryPreset(id: "natural", title: "Natural", subtitle: "Balanced everyday tone", instructions: "Speak naturally with clear pacing and a warm, conversational tone."),
            DeliveryPreset(id: "assistive", title: "Assistive", subtitle: "Extra clarity and articulation", instructions: "Speak very clearly at a steady pace with strong articulation and minimal dramatic inflection."),
            DeliveryPreset(id: "presentation", title: "Presentation", subtitle: "Confident and polished", instructions: "Use a confident, polished tone with slightly slower pacing and crisp emphasis on important phrases."),
            DeliveryPreset(id: "urgent", title: "Urgent", subtitle: "Direct and immediate", instructions: "Sound urgent and direct while staying intelligible and controlled.")
        ]
    }

    private var loadingRow: some View {
        HStack(spacing: 10) {
            ProgressView()
            Text("Loading voices...")
                .foregroundStyle(.secondary)
        }
    }

    private var errorBinding: Binding<Bool> {
        Binding(
            get: { viewModel.errorMessage != nil },
            set: { newValue in
                if !newValue {
                    viewModel.errorMessage = nil
                }
            }
        )
    }

    private var exportSheetBinding: Binding<Bool> {
        Binding(
            get: { selectedExportURL != nil },
            set: { newValue in
                if !newValue {
                    selectedExportURL = nil
                    viewModel.clearTemporaryExports()
                }
            }
        )
    }

    private func normalizeVoiceSelection(resetVoiceIfNeeded: Bool = false) {
        guard !availableProviders.isEmpty else {
            return
        }

        if !availableProviders.contains(settingsManager.selectedVoicePlatform) {
            settingsManager.selectedVoicePlatform = availableProviders[0]
        }

        if resetVoiceIfNeeded || selectedVoice == nil, let firstVoice = providerVoices.first {
            settingsManager.selectedVoice = firstVoice.name
        }

        if let selectedLanguage, !availableLanguages.contains(selectedLanguage) {
            self.selectedLanguage = nil
        }
    }

    private func selectedVoiceMetadata(for voice: Voice) -> String {
        let parts = [voice.provider, voice.language, voice.gender]
            .compactMap { value -> String? in
                guard let value, !value.isEmpty else { return nil }
                return value
            }

        return parts.joined(separator: " • ")
    }

    private func handlePlaybackPrimaryAction() {
        if audioService.isPlaying {
            audioService.pauseAudio()
            return
        }

        if audioService.isPaused {
            audioService.resumeAudio()
            return
        }

        viewModel.replayGeneratedAudio()
    }

    private func dismissKeyboard() {
        focusedField = nil
        UIApplication.shared.sendAction(#selector(UIResponder.resignFirstResponder), to: nil, from: nil, for: nil)
    }

    private func playbackProgressBar(height: CGFloat) -> some View {
        GeometryReader { geometry in
            let progress = max(0, min(1, audioService.duration == 0 ? 0 : displayedCurrentTime / audioService.duration))

            ZStack(alignment: .leading) {
                Capsule(style: .continuous)
                    .fill(Color(uiColor: .systemFill))

                Capsule(style: .continuous)
                    .fill(Color.gaiaAccentAmber)
                    .frame(width: max(10, geometry.size.width * progress))

                Circle()
                    .fill(Color.white)
                    .frame(width: height + 8, height: height + 8)
                    .shadow(color: .black.opacity(0.12), radius: 4, y: 1)
                    .offset(x: knobOffset(for: geometry.size.width, height: height, progress: progress))
            }
            .contentShape(Rectangle())
            .gesture(
                DragGesture(minimumDistance: 0)
                    .onChanged { value in
                        guard audioService.duration > 0 else { return }

                        let ratio = max(0, min(1, value.location.x / max(geometry.size.width, 1)))
                        let time = audioService.duration * ratio
                        scrubPreviewTime = time
                        audioService.seek(to: time)
                    }
                    .onEnded { value in
                        guard audioService.duration > 0 else { return }

                        let ratio = max(0, min(1, value.location.x / max(geometry.size.width, 1)))
                        let time = audioService.duration * ratio
                        audioService.seek(to: time)
                        scrubPreviewTime = nil
                    }
            )
        }
        .frame(height: max(height, 20))
    }

    private func knobOffset(for width: CGFloat, height: CGFloat, progress: Double) -> CGFloat {
        let knobSize = height + 8
        let travel = max(width - knobSize, 0)
        return travel * progress
    }

    private func outputActionButton(title: String, icon: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            VStack(spacing: 8) {
                Image(systemName: icon)
                    .font(.headline)
                    .frame(width: 20, height: 20)
                Text(title)
                    .font(.caption.weight(.semibold))
                    .lineLimit(1)
                    .minimumScaleFactor(0.85)
            }
            .frame(maxWidth: .infinity, minHeight: 56)
            .padding(.vertical, 10)
        }
        .buttonStyle(.plain)
        .gaiaComposerGlass(in: RoundedRectangle(cornerRadius: 18, style: .continuous))
    }
}

private struct ActivityViewController: UIViewControllerRepresentable {
    let items: [Any]

    func makeUIViewController(context _: Context) -> UIActivityViewController {
        UIActivityViewController(activityItems: items, applicationActivities: nil)
    }

    func updateUIViewController(_: UIActivityViewController, context _: Context) { /* Configuration is fixed for this presentation. */ }
}
