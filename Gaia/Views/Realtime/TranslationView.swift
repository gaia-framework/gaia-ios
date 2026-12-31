import SwiftUI
import UIKit

private struct TranslationLanguage: Identifiable, Hashable {
    let code: String
    let label: String

    var id: String { code }
}

struct TranslationView: View {
    private let languages: [TranslationLanguage] = [
        .init(code: "zh", label: "Chinese"),
        .init(code: "en", label: "English"),
        .init(code: "fr", label: "French"),
        .init(code: "de", label: "German"),
        .init(code: "hi", label: "Hindi"),
        .init(code: "id", label: "Indonesian"),
        .init(code: "it", label: "Italian"),
        .init(code: "ja", label: "Japanese"),
        .init(code: "ko", label: "Korean"),
        .init(code: "pt", label: "Portuguese"),
        .init(code: "ru", label: "Russian"),
        .init(code: "es", label: "Spanish"),
        .init(code: "vi", label: "Vietnamese")
    ]

    @StateObject private var translationManager = RealtimeTranslationManager()
    @State private var targetLanguage = "es"
    @State private var model = "gpt-realtime-translate"
    @State private var noiseReductionEnabled = true
    @State private var playTranslatedAudio = true
    @State private var copiedTranslatedText = false
    @State private var exportURL: URL?
    @State private var showClearConfirmation = false
    @State private var copyResetTask: Task<Void, Never>?

    private let services: ServiceBundle

    init(services: ServiceBundle) {
        self.services = services
    }

    var body: some View {
        Form {
            Section {
                Picker("Translate to", selection: $targetLanguage) {
                    ForEach(languages) { Text($0.label).tag($0.code) }
                }.disabled(isSessionActive)
                Toggle("Play translated audio", isOn: $playTranslatedAudio)
            } footer: {
                Text("Live microphone translation with OpenAI. Headphones help prevent feedback.")
            }
            Section {
                HStack {
                    let microphoneStatus: String = if isSessionActive {
                        if translationManager.isMuted {
                            "Microphone muted"
                        } else {
                            translationManager.connectionStatus
                        }
                    } else {
                        "Ready to translate"
                    }
                    Label(microphoneStatus, systemImage: "waveform")
                    Spacer()
                    if isSessionActive { Text(formattedDuration).monospacedDigit() }
                }.font(.subheadline)
            }
            Section("Original speech") {
                Text(translationManager.sourceTranscript.isEmpty ? "Your words appear here when you start speaking." : translationManager.sourceTranscript)
                    .foregroundStyle(translationManager.sourceTranscript.isEmpty ? .secondary : .primary)
                    .textSelection(.enabled)
                    .frame(maxWidth: .infinity, minHeight: 70, alignment: .topLeading)
            }
            Section(selectedLanguage.label) {
                Text(translationManager.translatedTranscript.isEmpty ? "The translation appears here." : translationManager.translatedTranscript)
                    .foregroundStyle(translationManager.translatedTranscript.isEmpty ? .secondary : .primary)
                    .textSelection(.enabled)
                    .frame(maxWidth: .infinity, minHeight: 90, alignment: .topLeading)
                HStack {
                    Button(copiedTranslatedText ? "Copied" : "Copy", systemImage: "doc.on.doc") { copyTranslatedText() }
                        .disabled(translationManager.translatedTranscript.isEmpty)
                    Spacer()
                    ShareLink(item: translationManager.translatedTranscript)
                        .disabled(translationManager.translatedTranscript.isEmpty)
                }.buttonStyle(.borderless)
            }
            if hasTranslatedAudio {
                Section("Translated audio") {
                    Button("Share Audio", systemImage: "square.and.arrow.up") { saveAudioForSharing(showShareSheet: true) }
                    Button("Save Audio on This Device", systemImage: "square.and.arrow.down") { saveAudioForSharing(showShareSheet: false) }
                    if let url = translationManager.savedAudioURL { Text(url.lastPathComponent).font(.caption).foregroundStyle(.secondary) }
                }
            }
            Section {
                DisclosureGroup("Options & Diagnostics") {
                    Toggle("Noise reduction", isOn: $noiseReductionEnabled).disabled(isSessionActive)
                    TextField("Translation model", text: $model)
                        .textInputAutocapitalization(.never).autocorrectionDisabled()
                        .disabled(isSessionActive)
                        .accessibilityLabel("Translation model")
                    recentEvents
                }
            } footer: {
                Text("Leaving stops translation. Copy or share anything you want to keep before leaving.")
            }
        }
        .gaiaReadableListContent()
        .background(Color(uiColor: .systemGroupedBackground))
        .navigationTitle("Translate")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar(.hidden, for: .tabBar)
        .safeAreaInset(edge: .bottom, spacing: 0) {
            controlDock.padding(.horizontal, 20).padding(.vertical, 12)
                .gaiaReadableContent(maxWidth: 680).background(.bar)
        }
        .toolbar {
            ToolbarItem(placement: .topBarTrailing) {
                if hasTranscriptContent && !isSessionActive {
                    Menu("Translation actions", systemImage: "ellipsis") {
                        Button("Clear Transcript & Audio", systemImage: "trash", role: .destructive) {
                            showClearConfirmation = true
                        }
                    }
                }
            }
        }
        .confirmationDialog("Clear this translation?", isPresented: $showClearConfirmation, titleVisibility: .visible) {
            Button("Clear Transcript & Audio", role: .destructive) { translationManager.clearTranscripts() }
        } message: { Text("Copy or share anything you want to keep first.") }
        .onDisappear {
            translationManager.disconnect()
            UIApplication.shared.isIdleTimerDisabled = false
            copyResetTask?.cancel()
        }
        .onChange(of: playTranslatedAudio) { _, newValue in
            translationManager.setPlayTranslatedAudio(newValue)
        }
        .onChange(of: translationManager.connectionStatus) { _, _ in
            UIApplication.shared.isIdleTimerDisabled = isSessionActive
        }
        .alert("Translation Error", isPresented: errorBinding) {
            Button("OK", role: .cancel) {
                translationManager.errorMessage = nil
            }
        } message: {
            Text(translationManager.errorMessage ?? "Unknown error")
        }
        .sheet(isPresented: exportSheetBinding) {
            if let exportURL {
                TranslationActivityViewController(items: [exportURL])
            }
        }
    }

    private var recentEvents: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text("Recent events")
                .font(.caption.weight(.semibold))
                .foregroundStyle(Color.gaiaMutedText)

            if translationManager.events.isEmpty {
                Text("No session events yet.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(.vertical, 8)
            } else {
                ForEach(Array(translationManager.events.suffix(6).enumerated()), id: \.offset) { _, event in
                    Text(event)
                        .font(.caption)
                        .foregroundStyle(Color.gaiaMutedText)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .padding(.horizontal, 12)
                        .padding(.vertical, 8)
                        .background(
                            RoundedRectangle(cornerRadius: 12, style: .continuous)
                                .fill(Color.gaiaSurfaceSecondary)
                        )
                }
            }
        }
    }

    @Environment(\.dynamicTypeSize) private var typeSize
    private var controlDock: some View {
        let layout = typeSize.isAccessibilitySize ? AnyLayout(VStackLayout(spacing: 10)) : AnyLayout(HStackLayout(spacing: 12))
        return layout {
            if isSessionActive {
                Button {
                    translationManager.isMuted.toggle()
                } label: {
                    Label(translationManager.isMuted ? "Unmute" : "Mute", systemImage: translationManager.isMuted ? "mic.slash.fill" : "mic.fill")
                        .frame(maxWidth: .infinity, minHeight: 28)
                }
                .buttonStyle(.bordered)
                .accessibilityLabel(translationManager.isMuted ? "Unmute microphone" : "Mute microphone")
            }
            Button {
                isSessionActive ? stopSession() : startSession()
            } label: {
                let translationAction: LocalizedStringKey = if isSessionActive {
                    "Stop"
                } else if typeSize.isAccessibilitySize {
                    "Start"
                } else {
                    "Start Translation"
                }
                Label(translationAction, systemImage: isSessionActive ? "stop.fill" : "mic.fill")
                    .frame(maxWidth: .infinity, minHeight: 28)
            }
            .buttonStyle(.borderedProminent)
            .tint(isSessionActive ? .red : .accentColor)
            .accessibilityLabel(isSessionActive ? "Stop Translation" : "Start Translation")
        }
        .font(.body.weight(.semibold))
        .controlSize(.large)
        .buttonBorderShape(.roundedRectangle(radius: 16))
    }

    private var errorBinding: Binding<Bool> {
        Binding(
            get: { translationManager.errorMessage != nil },
            set: { newValue in
                if !newValue {
                    translationManager.errorMessage = nil
                }
            }
        )
    }

    private var exportSheetBinding: Binding<Bool> {
        Binding(
            get: { exportURL != nil },
            set: { newValue in
                if !newValue {
                    exportURL = nil
                }
            }
        )
    }

    private var selectedLanguage: TranslationLanguage {
        languages.first { $0.code == targetLanguage } ?? languages[0]
    }

    private var isSessionActive: Bool {
        translationManager.connectionStatus != "Disconnected" && translationManager.connectionStatus != "Error"
    }

    private var hasTranslatedAudio: Bool {
        translationManager.translatedAudioByteCount > 0
    }

    private var hasTranscriptContent: Bool {
        !translationManager.sourceTranscript.isEmpty || !translationManager.translatedTranscript.isEmpty || hasTranslatedAudio
    }

    private var formattedDuration: String {
        let totalSeconds = Int(translationManager.sessionDuration)
        return String(format: "%02d:%02d", totalSeconds / 60, totalSeconds % 60)
    }

    private func startSession() {
        do {
            let request = try services.realtimeService.makeTranslationWebSocketRequest(platform: "openai")
            let trimmedModel = model.trimmingCharacters(in: .whitespacesAndNewlines)
            translationManager.connect(
                with: request,
                configuration: RealtimeTranslationClientConfiguration(
                    targetLanguage: targetLanguage,
                    model: trimmedModel.isEmpty ? nil : trimmedModel,
                    noiseReductionEnabled: noiseReductionEnabled,
                    playTranslatedAudio: playTranslatedAudio
                )
            )
        } catch {
            translationManager.errorMessage = error.localizedDescription
            translationManager.connectionStatus = "Error"
        }
    }

    private func stopSession() {
        translationManager.disconnect()
    }

    private func copyTranslatedText() {
        guard !translationManager.translatedTranscript.isEmpty else { return }
        UIPasteboard.general.string = translationManager.translatedTranscript
        copiedTranslatedText = true
        copyResetTask?.cancel()
        copyResetTask = Task {
            try? await Task.sleep(nanoseconds: 1_600_000_000)
            await MainActor.run {
                copiedTranslatedText = false
            }
        }
    }

    private func saveAudioForSharing(showShareSheet: Bool) {
        do {
            let url = try translationManager.saveTranslatedAudio(targetLanguage: targetLanguage)
            if showShareSheet {
                exportURL = url
            }
        } catch {
            translationManager.errorMessage = error.localizedDescription
        }
    }

}

private struct TranslationActivityViewController: UIViewControllerRepresentable {
    let items: [Any]

    func makeUIViewController(context _: Context) -> UIActivityViewController {
        UIActivityViewController(activityItems: items, applicationActivities: nil)
    }

    func updateUIViewController(_: UIActivityViewController, context _: Context) { /* Configuration is fixed for this presentation. */ }
}
