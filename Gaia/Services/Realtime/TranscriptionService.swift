import Foundation
import GaiaSDK
import UniformTypeIdentifiers

extension TranscriptionModel {
    var label: String { "\(speechProviderLabel(provider)) · \(displayName)" }
}

struct TranscriptionItem: Identifiable, Codable, Equatable {
    let id: String
    var previous: String?
    var text: String
    var final: Bool

    static func reconcile(_ items: [Self], event: TranscriptionLiveEvent) -> [Self] {
        guard let id = event.itemId else { return items }
        var result = items
        let old = result.first { $0.id == id }
        let item = Self(id: id, previous: event.previousItemId ?? old?.previous,
            text: old?.final == true && event.type == "transcription.partial" ? old!.text : event.text ?? old?.text ?? "",
            final: old?.final == true || event.type == "transcription.final")
        if let index = result.firstIndex(where: { $0.id == id }) { result[index] = item }
        else { result.append(item) }
        var ordered: [Self] = []
        var remaining = result
        while !remaining.isEmpty {
            let index = remaining.firstIndex { item in
                guard let previous = item.previous else { return true }
                return ordered.contains { $0.id == previous } || !result.contains { $0.id == previous }
            } ?? 0
            ordered.append(remaining.remove(at: index))
        }
        return ordered
    }
}

final class TranscriptionService {
    private let apiClient: APIClient
    init(apiClient: APIClient) { self.apiClient = apiClient }
    func capabilities() async throws -> TranscriptionCapabilities {
        try await apiClient.speech.transcriptionCapabilities()
    }
    func socketRequest() throws -> URLRequest {
        try apiClient.makeWebSocketRequest(route: "realtime/transcriptions")
    }

    static func multipart(file: URL, options: TranscriptionOptions, stream: Bool, boundary: String) throws -> Data {
        var data = Data()
        func append(_ text: String) { data.append(contentsOf: text.utf8) }
        let object = try JSONSerialization.jsonObject(with: JSONEncoder().encode(options)) as? [String: Any] ?? [:]
        var fields = object
        fields["platform"] = options.model.split(separator: "/").first.map(String.init)
        if stream { fields["stream"] = "true" }
        for key in fields.keys.sorted() {
            guard let value = fields[key] else { continue }
            let text: String
            if let array = value as? [String] { text = String(data: try JSONEncoder().encode(array), encoding: .utf8)! }
            else if key == "diarization" || key == "timestamps" { text = (value as? Bool) == true ? "true" : "false" }
            else { text = String(describing: value) }
            append("--\(boundary)\r\nContent-Disposition: form-data; name=\"\(key)\"\r\n\r\n\(text)\r\n")
        }
        let ext = file.pathExtension.lowercased().filter { $0.isLetter || $0.isNumber }
        let mime = UTType(filenameExtension: ext)?.preferredMIMEType ?? "application/octet-stream"
        append("--\(boundary)\r\nContent-Disposition: form-data; name=\"file\"; filename=\"audio.\(ext)\"\r\nContent-Type: \(mime)\r\n\r\n")
        data.append(try Data(contentsOf: file))
        append("\r\n--\(boundary)--\r\n")
        return data
    }

    func transcribe(file: URL, options: TranscriptionOptions, stream: Bool,
                    update: @escaping @MainActor (TranscriptionResult) -> Void) async throws {
        let boundary = "Gaia-\(UUID().uuidString)"
        let body = try Self.multipart(file: file, options: options, stream: stream, boundary: boundary)
        try await apiClient.speech.transcribe(body: body, boundary: boundary, stream: stream, update: update)
    }
}

func speechProviderLabel(_ provider: String) -> String {
    ["openai": "OpenAI", "google": "Google", "amazon": "Amazon", "azure": "Azure", "deepgram": "Deepgram", "elevenlabs": "ElevenLabs", "groq": "Groq"][provider] ?? provider.capitalized
}
