import GaiaSDK
import Foundation

class SpeechService {
    let transcription: TranscriptionService
    private let apiClient: APIClient

    init(baseURL: String, apiVersion: String, bearerToken _: String, apiClient: APIClient? = nil) {
        let client = apiClient ?? APIClient(configuration: APIClientConfiguration(baseURL: baseURL, apiVersion: apiVersion, apiKey: ""))
        self.apiClient = client
        transcription = TranscriptionService(apiClient: client)
    }

    func fetchSpeech(
        from text: String,
        voiceName: String,
        platform: String,
        model: String? = nil,
        instructions: String? = nil
    ) async throws -> Data {
        try await fetchSpeechResult(from: text, voiceName: voiceName, platform: platform, model: model, instructions: instructions).data
    }

    func fetchSpeechModels() async throws -> [SpeechModelInfo] {
        try await apiClient.speech.models()
    }

    func fetchSpeechResult(
        from text: String, voiceName: String, platform: String,
        model: String? = nil, instructions: String? = nil
    ) async throws -> SpeechAudioResult {
        var selectedModel = model
        let authority = ServerProfile.isSelectable ? OAuthCredentialState.shared.snapshot() : nil
        if model == nil, let preferred = SpeechModelPreferences.selected(for: platform) {
            // Read-aloud can run before Create Speech opens, including after a server change.
            let available = try? await fetchSpeechModels()
            if available?.contains(where: { $0.provider == platform && $0.id == preferred }) == true {
                selectedModel = preferred
            }
        }

        try Task.checkCancellation()
        if let authority, !OAuthCredentialState.shared.isCurrent(authority) { throw OAuthCredentialState.Failure.obsolete }
        let (bytes, response) = try await apiClient.speech.synthesisStream(
            text: text, voiceName: voiceName, platform: platform, model: selectedModel, instructions: instructions)
        let transfer = bytes.task
        return try await withTaskCancellationHandler {
            defer { transfer.cancel() }
            guard response.expectedContentLength <= SpeechAudioResult.maximumBytes else { throw SpeechAudioError.invalidAudio }
            var data = Data()
            for try await byte in bytes {
                guard data.count < SpeechAudioResult.maximumBytes else { throw SpeechAudioError.invalidAudio }
                data.append(byte)
            }
            try Task.checkCancellation()
            if let authority, !OAuthCredentialState.shared.isCurrent(authority) { throw OAuthCredentialState.Failure.obsolete }
            let audio = try SpeechAudioResult(data: data, declaredType: response.mimeType)
            guard audio.fileExtension != "bin" else { throw SpeechAudioError.invalidAudio }
            return audio
        } onCancel: {
            transfer.cancel()
        }
    }

    func fetchVoices() async throws -> [Voice] {
        try await apiClient.speech.voices()
    }
}

final class RealtimeService {
    private let apiClient: APIClient

    init(apiClient: APIClient) {
        self.apiClient = apiClient
    }

    func listProviders() async throws -> GetRealtimeProvidersResponse {
        try await apiClient.voice.realtimeProviders()
    }

    func makeVoiceWebSocketRequest(platform: String = "openai", conversationId: String? = nil) throws -> URLRequest {
        var queryItems = [URLQueryItem(name: "platform", value: platform)]
        if let conversationId, !conversationId.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            queryItems.append(URLQueryItem(name: "conversationId", value: conversationId))
        }

        return try apiClient.makeWebSocketRequest(
            route: "realtime",
            queryItems: queryItems
        )
    }

    func makeTranslationWebSocketRequest(platform: String = "openai") throws -> URLRequest {
        try apiClient.makeWebSocketRequest(
            route: "realtime/translations",
            queryItems: [URLQueryItem(name: "platform", value: platform)]
        )
    }
}
