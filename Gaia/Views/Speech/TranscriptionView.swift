import GaiaSDK
import SwiftUI
import UniformTypeIdentifiers

struct TranscriptionView: View {
    @StateObject private var model: TranscriptionViewModel
    @Environment(\.scenePhase) private var scenePhase
    @Environment(\.dynamicTypeSize) private var typeSize
    @State private var mode = "file"
    @State private var modelID = ""
    @State private var source = "microphone"
    @State private var showImporter = false
    @State private var stream = false
    @State private var prompt = ""
    @State private var keywords = ""
    @State private var languages = ""
    @State private var style = "verbatim"
    @State private var speakers = false
    @State private var timestamps = false
    @State private var showWordDetails = false
    @State private var delay = "low"
    @State private var turn = "server_vad"
    @State private var copied = false
    @State private var export: URL?
    @State private var resultTab = "final"
    init(service: TranscriptionService) { _model = StateObject(wrappedValue: TranscriptionViewModel(service: service)) }
    private var choices: [TranscriptionModel] { model.capabilities?.models(for: mode) ?? [] }
    private var selected: TranscriptionModel? { choices.first { $0.id == modelID } }
    private var locked: Bool { model.active || model.recording }
    private var transcript: String {
        if mode == "file" {
            model.result.text
        } else if resultTab == "final" { model.finalText } else { model.partialText }
    }

    var body: some View {
        ScrollViewReader { proxy in
        Form {
            Section {
                Picker("Input mode", selection: $mode) {
                    Text("File").tag("file"); Text("Live").tag("live")
                }.pickerStyle(.segmented).disabled(locked)
            } footer: { Text(mode == "file" ? "Choose a recording or capture a voice note." : "Transcribe your microphone or replay an audio file at its original pace.") }
            if model.loading {
                Section { ProgressView("Loading transcription models…") }
            } else if model.capabilities == nil {
                Section { Button("Retry Loading Models") { Task { await model.load(); chooseDefault() } } }
            } else if choices.isEmpty {
                Section { ContentUnavailableView("No Models Available", systemImage: "waveform", description: Text("No configured provider supports this input mode.")) }
            } else {
                setup
                if mode == "file" || source == "replay" { fileInput }
                if let selected { accuracySettings(selected) }
            }
            if let error = model.error {
                Section { Label(error, systemImage: "exclamationmark.triangle").foregroundStyle(.orange).textSelection(.enabled) }
            }
            if locked || model.status != "Ready" || !transcript.isEmpty { transcriptSection.id("transcript") }
        }
        .onChange(of: model.status) { _, status in
            if ["Transcribing", "Listening", "Completed"].contains(status) {
                withAnimation { proxy.scrollTo("transcript", anchor: .top) }
            }
        }
        }
        .gaiaReadableListContent()
        .background(Color(uiColor: .systemGroupedBackground))
        .navigationTitle("Transcribe")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar(.hidden, for: .tabBar)
        .scrollDismissesKeyboard(.interactively)
        .safeAreaInset(edge: .bottom, spacing: 0) { controls }
        .task { await model.load(); chooseDefault() }
        .onChange(of: mode) { _, _ in chooseDefault(); model.clear() }
        .onChange(of: modelID) { _, _ in resetOptions() }
        .onChange(of: scenePhase) { _, phase in
            if phase == .background, locked { model.cancel() }
        }
        .onDisappear { model.leave(); model.discardImportedFile() }
        .fileImporter(isPresented: $showImporter, allowedContentTypes: [.audio, .movie, .data]) { result in
            switch result {
            case .success(let url): model.selectFile(url, model: mode == "file" ? selected : nil)
            case .failure(let error): model.error = error.localizedDescription
            }
        }
        .sheet(item: Binding(get: { export.map(TranscriptExport.init) }, set: { export = $0?.url })) { file in
            SpeechShareSheet(url: file.url)
        }
    }

    private var modelPicker: some View {
        Picker("Model", selection: $modelID) {
            ForEach(choices) { Text($0.label).tag($0.id) }
        }
    }

    private var setup: some View {
        Section {
            if typeSize.isAccessibilitySize {
                Menu {
                    modelPicker
                } label: {
                    VStack(alignment: .leading, spacing: 8) {
                        Text("Model").font(.caption).foregroundStyle(.secondary)
                        HStack(alignment: .top, spacing: 12) {
                            Text(selected?.label ?? "Choose a model")
                                .fixedSize(horizontal: false, vertical: true)
                                .multilineTextAlignment(.leading)
                            Spacer(minLength: 0)
                            Image(systemName: "chevron.up.chevron.down")
                                .font(.caption)
                                .accessibilityHidden(true)
                        }
                    }
                    .foregroundStyle(.primary)
                    .frame(maxWidth: .infinity, minHeight: 44, alignment: .leading)
                    .contentShape(Rectangle())
                }
                .accessibilityLabel("Model")
                .accessibilityValue(selected?.label ?? "Choose a model")
                .disabled(locked)
            } else {
                modelPicker.disabled(locked)
            }
            if mode == "live" {
                Picker("Source", selection: $source) {
                    Text("Microphone").tag("microphone")
                    Text("Replay a file").tag("replay")
                }.disabled(locked)
            } else if selected?.modes.contains("file-stream") == true {
                let completedOnly = requiresCompletedFile(selected)
                Toggle("Show text as it processes", isOn: completedOnly ? .constant(false) : $stream)
                    .disabled(locked || completedOnly)
                if completedOnly { Text("Annotations are available with the completed file.").font(.caption) }
            }
        } header: { Text("Setup") } footer: {
            if mode == "live" {
                Text(selected?.liveBehavior == "committed-turn" ? "Text arrives after a phrase ends. Pauses or Finish Phrase mark a phrase boundary." : "Partial text appears as audio arrives. Stop & Finalize finishes the transcript.")
            } else { Text("Provider access is checked when you transcribe.") }
        }
    }

    private var fileInput: some View {
        Section {
            if model.file != nil {
                Label(model.fileName, systemImage: "waveform").lineLimit(2)
            }
            Button(model.file == nil ? "Choose Audio File" : "Replace Audio File", systemImage: "folder") { showImporter = true }.disabled(locked)
            if mode == "file" {
                Button(model.recording ? "Finish Recording (\(model.elapsed)s)" : "Record a Voice Note", systemImage: model.recording ? "stop.circle" : "mic") {
                    model.recording ? model.finishRecording() : model.record()
                }.disabled(model.active)
            }
        } header: { Text("Audio") } footer: {
            if mode == "file", let selected {
                Text("\(selected.formats.joined(separator: ", ").uppercased()) · Up to \((selected.maxUploadBytes ?? 26_214_400) / 1_048_576) MB. Voice notes record up to 60 seconds.")
            } else { Text("Sent at real-time pace without speaker playback. Finalizes automatically at the end.") }
        }
    }

    private func requiresCompletedFile(_ selected: TranscriptionModel?) -> Bool {
        selected?.annotationsRequireCompletedFile == true && (speakers || timestamps)
    }

    private func accuracySettings(_ selected: TranscriptionModel) -> some View {
        let excludesKeywords = selected.annotationExcludesKeywords == true
        let annotationsBlocked = (style == "smart" && selected.annotationsWithSmart != true)
            || (excludesKeywords && !split(keywords).isEmpty)
        return Section {
            DisclosureGroup("Options & Accuracy") {
                if mode == "live" {
                    Picker("Phrase boundaries", selection: $turn) {
                        ForEach(selected.turnDetections ?? ["manual"], id: \.self) {
                            Text($0 == "server_vad" ? "Automatic pauses" : "Manual").tag($0)
                        }
                    }
                    if let delays = selected.delays {
                        Picker("Delay", selection: $delay) { ForEach(delays, id: \.self) { Text($0.capitalized).tag($0) } }
                    }
                }
                if selected.settings.contains("prompt") { TextField("Topic or terminology (optional)", text: $prompt, axis: .vertical).lineLimit(2...4).onChange(of: prompt) { _, value in prompt = String(value.prefix(4096)) } }
                if selected.settings.contains("languages") {
                    TextField(selected.languageHintMode == "single" ? "Language code, e.g. en" : "Language codes, e.g. en, fr", text: $languages)
                        .textInputAutocapitalization(.never).autocorrectionDisabled()
                    Text(selected.languageHintFormat == "bcp47" ? "Use language tags such as en-US or fr-FR. Leave empty for detection." : "Leave language hints empty for automatic detection.").font(.caption).foregroundStyle(.secondary)
                }
                if selected.settings.contains("keywords") {
                    TextField("Keywords, separated by commas", text: $keywords)
                        .disabled(excludesKeywords && (speakers || timestamps))
                }
                if selected.settings.contains("mode") {
                    Picker("Transcript style", selection: $style) {
                        Text("Verbatim").tag("verbatim"); Text("Smart formatting").tag("smart")
                    }.onChange(of: style) { _, value in if value == "smart" && selected.annotationsWithSmart != true { speakers = false; timestamps = false } }
                }
                if selected.settings.contains("diarization") {
                    Toggle("Identify speakers", isOn: $speakers)
                        .disabled(annotationsBlocked)
                        .onChange(of: speakers) { _, value in if value && selected.diarizationRequiresTimestamps == true { timestamps = true } }
                }
                if selected.settings.contains("timestamps") {
                    Toggle(selected.timestampGranularity == "turn" ? "Include turn timestamps" : "Include word timestamps", isOn: $timestamps)
                        .disabled(annotationsBlocked || (speakers && selected.diarizationRequiresTimestamps == true))
                }
                if excludesKeywords && selected.settings.contains("diarization") {
                    Text("Speaker labels and timestamps require Verbatim with no keywords. Attribution for three or more speakers is experimental.")
                        .font(.caption).foregroundStyle(.secondary)
                }
                if mode == "live", let limits = model.capabilities?.limits {
                    Text("Session limit: \(min(selected.maxSessionMs ?? limits.sessionMs, limits.sessionMs) / 60000) min · Idle limit: \(limits.idleMs / 1000)s")
                        .font(.caption).foregroundStyle(.secondary)
                }
            }.disabled(locked)
        }
    }

    private var transcriptSection: some View {
        Section {
            HStack {
                Label(model.status, systemImage: model.active ? "waveform" : "text.alignleft")
                Spacer()
                if mode == "live" { Text(Duration.seconds(model.elapsed).formatted(.time(pattern: .minuteSecond))).monospacedDigit() }
            }.font(.subheadline)
            if mode == "live" {
                if model.status == "Listening" {
                    ProgressView(value: model.level).accessibilityLabel("Input audio level")
                    if model.elapsed >= 5 && model.level < 0.01 {
                        Text("Very little audio detected. Check your microphone or replay file.").font(.caption).foregroundStyle(.secondary)
                    }
                }
                Picker("Transcript portion", selection: $resultTab) {
                    Text("Finalized").tag("final"); Text("In Progress").tag("partial")
                }.pickerStyle(.segmented)
            }
            let displayedText: String = if transcript.isEmpty {
                if model.status == "Completed" {
                    "No speech detected."
                } else {
                    "Your transcript will appear here."
                }
            } else {
                transcript
            }
            Text(displayedText)
                .foregroundStyle(transcript.isEmpty ? .secondary : .primary)
                .textSelection(.enabled).frame(maxWidth: .infinity, minHeight: 90, alignment: .topLeading)
            if mode == "file", let languages = model.result.languages, !languages.isEmpty {
                Text("Detected languages: \(languages.map(\.code).joined(separator: ", "))").font(.caption).foregroundStyle(.secondary)
            }
            if mode == "file", let segments = model.result.segments {
                let timed = segments.filter { $0.startSeconds != nil || $0.endSeconds != nil }
                if !timed.isEmpty {
                    DisclosureGroup("Turn timings") {
                        ForEach(timed, id: \.id) { segment in
                            VStack(alignment: .leading) {
                                Text(segment.text)
                                Text(transcriptAnnotation(speaker: segment.speaker, start: segment.startSeconds, end: segment.endSeconds))
                                    .font(.caption).foregroundStyle(.secondary).monospacedDigit()
                            }.accessibilityElement(children: .combine)
                        }
                    }
                }
            }
            if mode == "file", let words = model.result.words {
                TranscriptWordDetails(words: words, expanded: $showWordDetails)
            }
            HStack {
                Button(copied ? "Copied" : "Copy", systemImage: copied ? "checkmark" : "doc.on.doc") {
                    UIPasteboard.general.string = transcript; copied = true
                    Task { try? await Task.sleep(for: .seconds(2)); copied = false }
                }.disabled(transcript.isEmpty)
                Spacer()
                Menu {
                    Button("Share Text File") { exportTranscript(json: false) }
                    Button("Share JSON") { exportTranscript(json: true) }
                } label: { Label("Share", systemImage: "square.and.arrow.up") }.disabled(transcript.isEmpty)
                Spacer()
                Button("Clear", role: .destructive) { model.clear() }.disabled(locked)
            }.buttonStyle(.borderless)
            if mode == "live" {
                DisclosureGroup("Session Diagnostics") {
                    ForEach(Array(model.events.enumerated()), id: \.offset) { _, event in Text(event).font(.caption) }
                }
            }
        } header: { Text("Transcript") } footer: {
            Text("Copy or share text you want to keep. Leaving stops capture; transcripts are not saved automatically.")
        }
    }

    private var controls: some View {
        VStack(spacing: 10) {
            if model.active {
                if mode == "live", model.status == "Listening" {
                    if turn == "manual" { Button("Finish Phrase") { model.commit() }.buttonStyle(.bordered).controlSize(.large) }
                    Button("Stop & Finalize", systemImage: "stop.fill") { model.finishLive() }
                        .buttonStyle(.borderedProminent).controlSize(.large)
                } else { ProgressView(model.status == "Finalizing" ? "Finishing transcript…" : model.status + "…") }
                Button("Cancel", role: .destructive) { model.cancel() }.buttonStyle(.bordered)
            } else if !model.recording {
                let transcribeAction: LocalizedStringKey = if typeSize.isAccessibilitySize {
                    if mode == "file" { "Transcribe" } else { "Start" }
                } else if mode == "file" {
                    "Transcribe Audio"
                } else {
                    "Start Transcribing"
                }
                Button(transcribeAction, systemImage: mode == "file" ? "text.badge.plus" : "mic.fill") {
                    guard let selected, validateOptions(selected) else { return }
                    if mode == "file" { model.transcribe(model: selected, options: options(selected), stream: stream && !requiresCompletedFile(selected)) }
                    else { model.startLive(options: options(selected), replay: source == "replay", model: selected) }
                }.buttonStyle(.borderedProminent).controlSize(.large)
                    .accessibilityLabel(mode == "file" ? "Transcribe Audio" : "Start Transcribing")
                    .disabled(selected == nil || ((mode == "file" || source == "replay") && model.file == nil))
            } else { Button("Finish Recording") { model.finishRecording() }.buttonStyle(.borderedProminent).controlSize(.large) }
        }
        .frame(maxWidth: .infinity).padding(12).background(.bar)
    }
    private func split(_ text: String) -> [String] { text.split(separator: ",").map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }.filter { !$0.isEmpty } }
    private func validateOptions(_ selected: TranscriptionModel) -> Bool {
        if selected.languageHintMode == "single", split(languages).count > 1 { model.error = "This model accepts one language hint."; return false }
        if split(keywords).count > (selected.maxKeywords ?? 100) { model.error = "This model accepts up to \(selected.maxKeywords ?? 100) keywords."; return false }
        return true
    }
    private func options(_ selected: TranscriptionModel) -> TranscriptionOptions {
        var value = TranscriptionOptions(model: modelID)
        if selected.settings.contains("prompt"), !prompt.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty { value.prompt = prompt }
        if selected.settings.contains("languages"), !split(languages).isEmpty { value.languages = split(languages) }
        if selected.settings.contains("keywords"), !split(keywords).isEmpty { value.keywords = split(keywords) }
        if selected.settings.contains("mode") { value.mode = style }
        if selected.settings.contains("diarization") { value.diarization = speakers }
        if selected.settings.contains("timestamps") { value.timestamps = timestamps }
        if mode == "live" { value.turnDetection = turn; if selected.delays != nil { value.delay = delay } }
        return value
    }
    private func chooseDefault() {
        let preferred = mode == "file" ? model.capabilities?.defaults.file : model.capabilities?.defaults.live
        modelID = choices.first { $0.id == preferred }?.id ?? choices.first?.id ?? ""
        resetOptions()
    }
    private func resetOptions() {
        prompt = ""; keywords = ""; languages = ""; style = "verbatim"; speakers = false; timestamps = false; stream = false
        turn = selected?.turnDetections?.contains("server_vad") == true ? "server_vad" : selected?.turnDetections?.first ?? "manual"
        delay = selected?.delays?.contains("low") == true ? "low" : selected?.delays?.first ?? "low"
    }
    private func exportTranscript(json: Bool) {
        do {
            let url = FileManager.default.temporaryDirectory.appendingPathComponent("transcript-\(UUID().uuidString).\(json ? "json" : "txt")")
            let encoder = JSONEncoder(); encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
            let data: Data = if json {
                if mode == "file" {
                    try encoder.encode(model.result)
                } else {
                    try encoder.encode(model.items)
                }
            } else {
                Data(transcript.utf8)
            }
            try data.write(to: url, options: .atomic); export = url
        } catch { model.error = error.localizedDescription }
    }
}
private struct TranscriptExport: Identifiable { let url: URL; var id: URL { url } }
private struct SpeechShareSheet: UIViewControllerRepresentable {
    let url: URL
    func makeUIViewController(context _: Context) -> UIActivityViewController { UIActivityViewController(activityItems: [url], applicationActivities: nil) }
    func updateUIViewController(_: UIActivityViewController, context _: Context) { /* Configuration is fixed for this presentation. */ }
}

private func transcriptAnnotation(speaker: String?, start: Double?, end: Double?) -> String {
    let timing: String?
    switch (start, end) {
    case let (start?, end?): timing = String(format: "%.2f–%.2f s", start, end)
    case let (start?, nil): timing = String(format: "From %.2f s", start)
    case let (nil, end?): timing = String(format: "Until %.2f s", end)
    default: timing = nil
    }
    return [speaker, timing].compactMap { $0 }.filter { !$0.isEmpty }.joined(separator: " · ")
}

struct TranscriptWordDetails: View {
    let words: [TranscriptionResult.Word]
    @Binding var expanded: Bool

    var title: String? {
        let timed = words.contains { $0.startSeconds != nil || $0.endSeconds != nil }
        let speakers = words.contains { $0.speaker?.isEmpty == false }
        if timed && speakers { return "Speakers and word timings" }
        if timed { return "Word timings" }
        return speakers ? "Speaker details" : nil
    }

    static func detail(for word: TranscriptionResult.Word) -> String {
        transcriptAnnotation(speaker: word.speaker, start: word.startSeconds, end: word.endSeconds)
    }

    var body: some View {
        if let title {
            DisclosureGroup(title, isExpanded: $expanded) {
                ForEach(Array(words.enumerated()), id: \.offset) { _, word in
                    let detail = Self.detail(for: word)
                    if !detail.isEmpty {
                        VStack(alignment: .leading) {
                            Text(word.text)
                            Text(detail).font(.caption).foregroundStyle(.secondary).monospacedDigit()
                        }.accessibilityElement(children: .combine)
                    }
                }
            }
        }
    }
}
