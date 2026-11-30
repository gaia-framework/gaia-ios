import GaiaSDK
import SwiftUI
import AVFoundation

struct SpeechClipHistoryItem: Identifiable, Codable, Equatable {
    let id: UUID
    let filePath: String
    let voiceName: String
    let platform: String
    let textPreview: String
    let createdAt: Date
    let duration: TimeInterval
    var displayName: String?

    var fileURL: URL {
        // iOS may change the sandbox directory during installation or restore.
        // Resolve legacy absolute paths by filename inside the current app container.
        Self.resolveFileURL(filePath, applicationSupport: FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0])
    }

    static func resolveFileURL(_ storedPath: String, applicationSupport: URL) -> URL {
        let filename = URL(fileURLWithPath: storedPath).lastPathComponent
        let current = applicationSupport.appendingPathComponent("Gaia/SpeechClips", isDirectory: true)
            .appendingPathComponent(filename)
        // Preserve access to clips saved before the source/product rename.
        let legacy = applicationSupport.appendingPathComponent("GaiaAI/SpeechClips", isDirectory: true)
            .appendingPathComponent(filename)
        if !FileManager.default.fileExists(atPath: current.path),
           FileManager.default.fileExists(atPath: legacy.path) {
            return legacy
        }
        return current
    }

    var resolvedDisplayName: String {
        let trimmedName = displayName?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        return trimmedName.isEmpty ? voiceName : trimmedName
    }
}

@MainActor
class SpeechViewModel: ObservableObject {
    private let audioService = AudioService.shared
    private let clipHistoryKey = "speechClipHistory"
    private let maxClipHistoryCount = 12
    
    private var authService: AuthService?
    private let speechService: SpeechService
    private var generationTask: Task<Void, Never>?
    private var generationID = UUID()
    private var temporaryExports: [URL] = []
    @Published var speechModels: [SpeechModelInfo] = []
    @Published private var modelSelectionRevision = 0
    @Published var errorMessage: String?
    @Published var statusMessage: String?
    @Published var voices: [Voice] = []
    @Published var isLoadingVoices = false
    @Published var isGenerating = false
    @Published var generatedAudioURL: URL?
    @Published var generatedVoiceSummary: String?
    @Published var clipHistory: [SpeechClipHistoryItem] = []
    
    init(services: ServiceBundle) {
        self.authService = services.authService
        self.speechService = services.speechService
        loadClipHistory()
        
        fetchAvailableVoices()
    }
    
    func synthesizeSpeech(
        from text: String,
        voiceName: String,
        platform: String,
        model: String? = nil,
        instructions: String = ""
    ) {
        guard !isGenerating else { return }
        isGenerating = true
        let requestID = UUID()
        generationID = requestID
        generationTask = Task {
            defer { if generationID == requestID { isGenerating = false } }
            let trimmedText = text.trimmingCharacters(in: .whitespacesAndNewlines)

            guard !trimmedText.isEmpty else {
                errorMessage = "Enter text before generating speech."
                return
            }

            isGenerating = true
            errorMessage = nil
            statusMessage = nil

            do {
                let audio = try await speechService.fetchSpeechResult(
                    from: text,
                    voiceName: voiceName,
                    platform: platform,
                    model: model,
                    instructions: instructions
                )

                try Task.checkCancellation()
                guard generationID == requestID else { return }
                let clip = try persistGeneratedAudio(audio, voiceName: voiceName, platform: platform, sourceText: trimmedText)

                generatedAudioURL = clip.fileURL
                generatedVoiceSummary = "\(voiceName) on \(platform)"
                statusMessage = "Ready to replay, share, or save to Files."
                audioService.playAudio(from: audio.data)
            } catch {
                guard !Task.isCancelled, generationID == requestID else { return }
                errorMessage = error.localizedDescription
                statusMessage = nil
            }

            isGenerating = false
        }
    }

    func cancelGeneration() {
        generationTask?.cancel()
        generationTask = nil
        generationID = UUID()
        isGenerating = false
    }

    func selectedModel(for provider: String) -> String {
        let selected = SpeechModelPreferences.selected(for: provider)
        return speechModels.first { $0.provider == provider && $0.id == selected }?.id ?? ""
    }

    func selectModel(_ model: String, for provider: String) {
        guard model.isEmpty || speechModels.contains(where: { $0.provider == provider && $0.id == model }) else { return }
        SpeechModelPreferences.select(model, for: provider)
        modelSelectionRevision += 1
    }

    func prepareExport(_ source: URL?) -> URL? {
        guard let source else { return nil }
        do {
            let destination = try SpeechAudioResult.exportURL(for: source)
            if destination != source { temporaryExports.append(destination) }
            return destination
        } catch { errorMessage = "This speech clip could not be exported."; return nil }
    }

    func clearTemporaryExports() {
        temporaryExports.forEach { try? FileManager.default.removeItem(at: $0) }
        temporaryExports.removeAll()
    }

    func replayGeneratedAudio() {
        guard let generatedAudioURL else {
            errorMessage = "Generate speech first."
            return
        }

        do {
            let data = try Data(contentsOf: generatedAudioURL)
            audioService.playAudio(from: data)
            errorMessage = nil
        } catch {
            errorMessage = "Failed to replay audio: \(error.localizedDescription)"
        }
    }

    func stopAudio() {
        audioService.stopAudio()
    }

    func playClip(_ clip: SpeechClipHistoryItem) {
        do {
            let data = try Data(contentsOf: clip.fileURL)
            audioService.playAudio(from: data)
            generatedAudioURL = clip.fileURL
            generatedVoiceSummary = "\(clip.voiceName) on \(clip.platform)"
            statusMessage = "Replaying a saved clip from your recent history."
            errorMessage = nil
        } catch {
            errorMessage = "Failed to open saved clip: \(error.localizedDescription)"
            deleteClip(clip, removeFileOnlyIfMissing: true)
        }
    }

    func deleteClip(_ clip: SpeechClipHistoryItem, removeFileOnlyIfMissing: Bool = false) {
        if !removeFileOnlyIfMissing {
            try? FileManager.default.removeItem(at: clip.fileURL)
        }

        clipHistory.removeAll { $0.id == clip.id }
        saveClipHistory()

        if generatedAudioURL == clip.fileURL {
            generatedAudioURL = clipHistory.first?.fileURL
            generatedVoiceSummary = clipHistory.first.map { "\($0.voiceName) on \($0.platform)" }
            if clipHistory.isEmpty {
                statusMessage = "Generate speech to prepare a reusable audio clip."
            }
        }
    }

    func clearClipHistory() {
        for clip in clipHistory {
            try? FileManager.default.removeItem(at: clip.fileURL)
        }

        clipHistory = []
        generatedAudioURL = nil
        generatedVoiceSummary = nil
        statusMessage = "Clip history cleared."
        saveClipHistory()
    }

    func renameClip(_ clip: SpeechClipHistoryItem, to newName: String) {
        let trimmedName = newName.trimmingCharacters(in: .whitespacesAndNewlines)

        guard let clipIndex = clipHistory.firstIndex(where: { $0.id == clip.id }) else {
            return
        }

        clipHistory[clipIndex].displayName = trimmedName.isEmpty ? nil : trimmedName
        saveClipHistory()

        if generatedAudioURL == clip.fileURL {
            statusMessage = "Updated clip name saved on this device."
        }
    }
    
    func fetchAvailableVoices() {
        guard !isLoadingVoices else { return }
        isLoadingVoices = true
        Task {

            do {
                let fetchedVoices = try await speechService.fetchVoices()
                speechModels = (try? await speechService.fetchSpeechModels()) ?? []
                voices = fetchedVoices.sorted {
                    if $0.provider == $1.provider {
                        return $0.name.localizedCaseInsensitiveCompare($1.name) == .orderedAscending
                    }

                    return $0.provider.localizedCaseInsensitiveCompare($1.provider) == .orderedAscending
                }
                errorMessage = nil
                isLoadingVoices = false
                

            } catch {
                isLoadingVoices = false
                errorMessage = "Failed to fetch voices: \(error.localizedDescription)"
                print(errorMessage ?? "Error fetching voices")
            }
        }
    }

    private func persistGeneratedAudio(_ audio: SpeechAudioResult, voiceName: String, platform: String, sourceText: String) throws -> SpeechClipHistoryItem {
        let data = audio.data
        let sanitizedVoice = voiceName.replacingOccurrences(of: "[^A-Za-z0-9_-]+", with: "-", options: .regularExpression)
        let sanitizedPlatform = platform.replacingOccurrences(of: "[^A-Za-z0-9_-]+", with: "-", options: .regularExpression)
        let formatter = DateFormatter()
        formatter.dateFormat = "yyyyMMdd-HHmmss"

        let fileName = "gaia-tts-\(sanitizedPlatform)-\(sanitizedVoice)-\(formatter.string(from: Date()))-\(UUID().uuidString).\(audio.fileExtension)"
        let destinationURL = try clipsDirectory().appendingPathComponent(fileName)

        try data.write(to: destinationURL, options: [.atomic])

        let clip = SpeechClipHistoryItem(
            id: UUID(),
            filePath: destinationURL.lastPathComponent,
            voiceName: voiceName,
            platform: platform,
            textPreview: String(sourceText.prefix(140)),
            createdAt: Date(),
            duration: audioDuration(for: data),
            displayName: nil
        )

        clipHistory.insert(clip, at: 0)

        if clipHistory.count > maxClipHistoryCount {
            let overflow = clipHistory.dropFirst(maxClipHistoryCount)
            for oldClip in overflow {
                try? FileManager.default.removeItem(at: oldClip.fileURL)
            }
            clipHistory = Array(clipHistory.prefix(maxClipHistoryCount))
        }

        saveClipHistory()
        return clip
    }

    private func clipsDirectory() throws -> URL {
        let baseDirectory = try FileManager.default.url(
            for: .applicationSupportDirectory,
            in: .userDomainMask,
            appropriateFor: nil,
            create: true
        )

        let clipsDirectory = baseDirectory
            .appendingPathComponent("Gaia", isDirectory: true)
            .appendingPathComponent("SpeechClips", isDirectory: true)

        try FileManager.default.createDirectory(at: clipsDirectory, withIntermediateDirectories: true)
        return clipsDirectory
    }

    private func audioDuration(for data: Data) -> TimeInterval {
        (try? AVAudioPlayer(data: data))?.duration ?? 0
    }

    private func loadClipHistory() {
        guard let data = UserDefaults.standard.data(forKey: clipHistoryKey) else {
            return
        }

        let decoded = (try? JSONDecoder().decode([SpeechClipHistoryItem].self, from: data)) ?? []
        let existingClips = decoded.filter { FileManager.default.fileExists(atPath: $0.fileURL.path) }
        clipHistory = existingClips.sorted { $0.createdAt > $1.createdAt }

        if existingClips.count != decoded.count {
            saveClipHistory()
        }

        if let latestClip = clipHistory.first {
            generatedAudioURL = latestClip.fileURL
            generatedVoiceSummary = "\(latestClip.voiceName) on \(latestClip.platform)"
        }
    }

    private func saveClipHistory() {
        guard let data = try? JSONEncoder().encode(clipHistory) else {
            return
        }

        UserDefaults.standard.set(data, forKey: clipHistoryKey)
    }
}
